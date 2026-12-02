package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"malva/backend/internal/clock"
)

type CareRescheduleOffer struct {
	ID                    string    `json:"id"`
	Status                string    `json:"status"`
	OriginalScheduledAt   time.Time `json:"original_scheduled_at"`
	ProposedScheduledAt   time.Time `json:"proposed_scheduled_at"`
	ExpiresAt             time.Time `json:"expires_at"`
	Note                  string    `json:"note"`
	FollowUpRequired      bool      `json:"follow_up_required"`
	ExpiryReason          string    `json:"expiry_reason"`
	UnavailableAtOriginal bool      `json:"unavailable_at_original"`
}

type CareRescheduleChange struct {
	Session         CareSession
	Messages        []ChatMessage
	ChangedSchedule bool
	Cancelled       bool
}

func professionalOfferTiming(now time.Time, cs CareSession, proposed time.Time) error {
	if cs.Status != "scheduled" || now.After(cs.ScheduledAt.Add(-time.Hour)) {
		return rescheduleRule("Tawaran dapat dikirim paling lambat 1 jam sebelum jadwal semula.")
	}
	if proposed.Before(now.Add(2 * time.Hour)) {
		return rescheduleRule("Waktu pengganti minimal 2 jam dari waktu pengajuan.")
	}
	return nil
}

func (s *Store) CreateCareRescheduleOffer(ctx context.Context, sessionID string, at time.Time, note string, unavailable bool) (CareRescheduleChange, error) {
	note = strings.TrimSpace(note)
	if utf8.RuneCountInString(note) > 1000 {
		return CareRescheduleChange{}, rescheduleRule("Catatan tawaran maksimal 1.000 karakter.")
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	defer func() { _ = tx.Rollback() }()
	cs, err := lockCareReschedule(ctx, tx, sessionID)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	now := clock.Now()
	if err := professionalOfferTiming(now, cs, at); err != nil {
		return CareRescheduleChange{}, err
	}
	if cs.RescheduleOffer != nil && cs.RescheduleOffer.Status == "pending" {
		return CareRescheduleChange{}, rescheduleRule("Selesaikan tawaran sebelumnya terlebih dahulu.")
	}
	if err := validateRescheduleTarget(ctx, tx, cs, now, at, false); err != nil {
		return CareRescheduleChange{}, err
	}
	taken, err := rescheduleSlotClashes(ctx, tx, cs, at)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	if taken {
		return CareRescheduleChange{}, ErrCareSlotTaken
	}
	now = clock.Now()
	if err := professionalOfferTiming(now, cs, at); err != nil {
		return CareRescheduleChange{}, err
	}
	end, reason := offerDeadline(now, cs.ScheduledAt, at)
	if !now.Before(end) {
		return CareRescheduleChange{}, rescheduleRule("Jadwal lama atau waktu usulan sudah dimulai.")
	}
	offer := CareRescheduleOffer{
		Status: "pending", OriginalScheduledAt: cs.ScheduledAt, ProposedScheduledAt: at,
		ExpiresAt: end, ExpiryReason: reason, Note: note, UnavailableAtOriginal: unavailable,
	}
	err = tx.QueryRowContext(ctx, `INSERT INTO care_reschedule_offers
		(session_id, original_scheduled_at, proposed_scheduled_at, expires_at, expiry_reason, note, unavailable_at_original, created_at)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8) RETURNING id`,
		cs.ID, offer.OriginalScheduledAt, at, end, reason, note, unavailable, now).Scan(&offer.ID)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	message, err := insertRescheduleMessage(ctx, tx, cs, offer, cs.ProfessionalID, false, now)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	cs.RescheduleOffer = &offer
	return CareRescheduleChange{Session: cs, Messages: []ChatMessage{message}}, tx.Commit()
}

func (s *Store) ResolveCareRescheduleOffer(ctx context.Context, sessionID, offerID, action string) (CareRescheduleChange, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	defer func() { _ = tx.Rollback() }()
	cs, err := lockCareReschedule(ctx, tx, sessionID)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	offer := cs.RescheduleOffer
	if offer == nil || offer.ID != offerID {
		return CareRescheduleChange{}, rescheduleRule("Tawaran sudah berubah. Muat ulang Detail Sesi.")
	}
	result := CareRescheduleChange{Session: cs}
	if offer.Status != "pending" {
		if action == "keep_original" && cs.Status == "scheduled" && offer.FollowUpRequired &&
			clock.Now().Before(cs.ScheduledAt) && offer.OriginalScheduledAt.Equal(cs.ScheduledAt) {
			if _, err := tx.ExecContext(ctx, `UPDATE care_reschedule_offers SET follow_up_required=false WHERE id=$1`, offer.ID); err != nil {
				return CareRescheduleChange{}, err
			}
			offer.FollowUpRequired = false
			confirmed := *offer
			confirmed.Status = "original_confirmed"
			message, err := insertRescheduleMessage(ctx, tx, cs, confirmed, cs.ProfessionalID, false, clock.Now())
			if err != nil {
				return CareRescheduleChange{}, err
			}
			result.Messages = append(result.Messages, message)
		}
		return result, tx.Commit()
	}
	now := clock.Now()
	var status string
	switch {
	case !now.Before(offer.ExpiresAt):
		status = "expired"
	case cs.Status != "scheduled" || !offer.OriginalScheduledAt.Equal(cs.ScheduledAt):
		status = "withdrawn"
	case action == "keep_original":
		status = "withdrawn"
	case action == "expire":
		return result, nil
	case action == "withdraw":
		status = "withdrawn"
	case action == "reject":
		status = "rejected"
	case action == "accept":
		err := validateRescheduleTarget(ctx, tx, cs, now, offer.ProposedScheduledAt, false)
		if err != nil && !errors.Is(err, ErrCareRescheduleRule) {
			return CareRescheduleChange{}, err
		}
		if err != nil {
			status = "withdrawn"
		} else {
			taken, err := rescheduleSlotClashes(ctx, tx, cs, offer.ProposedScheduledAt)
			if err != nil {
				return CareRescheduleChange{}, err
			}
			switch {
			case !clock.Now().Before(offer.ExpiresAt):
				status = "expired"
			case taken:
				status = "slot_taken"
			default:
				status = "accepted"
			}
		}
	default:
		return CareRescheduleChange{}, rescheduleRule("Aksi tawaran tidak tersedia.")
	}
	now = clock.Now()
	sameOriginal := offer.OriginalScheduledAt.Equal(cs.ScheduledAt)
	keptOriginal := action == "keep_original" && status == "withdrawn"
	cancelled := cs.Status == "scheduled" && offer.UnavailableAtOriginal && sameOriginal && !keptOriginal && status != "accepted"
	followUp := cs.Status == "scheduled" && sameOriginal && !cancelled && (status == "rejected" || status == "expired" || status == "slot_taken")
	message, err := updateRescheduleOffer(ctx, tx, cs, *offer, status, followUp, cancelled)
	if err != nil {
		return CareRescheduleChange{}, err
	}
	result.Messages = append(result.Messages, message)
	result.Cancelled = cancelled
	if cancelled {
		_, cancellation, err := cancelCareSessionLocked(ctx, tx, cs, "cancelled_by_professional", "professional",
			cs.ProfessionalID, "Profesional berhalangan pada jadwal semula.", now)
		if err != nil {
			return CareRescheduleChange{}, err
		}
		result.Messages = append(result.Messages, *cancellation)
	}
	if status == "accepted" {
		result.Session, err = moveCareSession(ctx, tx, cs, offer.ProposedScheduledAt, "professional")
		result.ChangedSchedule = true
	} else {
		result.Session, err = getCareSession(ctx, tx, cs.ID, "")
	}
	if err != nil {
		return CareRescheduleChange{}, err
	}
	return result, tx.Commit()
}

func updateRescheduleOffer(ctx context.Context, tx *sql.Tx, cs CareSession, offer CareRescheduleOffer, status string, followUp, cancelled bool) (ChatMessage, error) {
	now := clock.Now()
	if _, err := tx.ExecContext(ctx, `UPDATE care_reschedule_offers
		SET status=$2,resolved_at=$3,follow_up_required=$4 WHERE id=$1`, offer.ID, status, now, followUp); err != nil {
		return ChatMessage{}, err
	}
	offer.Status, offer.FollowUpRequired = status, followUp
	actor := cs.ProfessionalID
	if status == "accepted" || status == "rejected" || status == "slot_taken" {
		actor = cs.PatientID
	}
	return insertRescheduleMessage(ctx, tx, cs, offer, actor, cancelled, now)
}

func insertRescheduleMessage(ctx context.Context, tx *sql.Tx, cs CareSession, offer CareRescheduleOffer, actor string, cancelled bool, now time.Time) (ChatMessage, error) {
	title := map[string]string{
		"pending": "Tawaran Waktu Khusus oleh Profesional", "accepted": "Tawaran Waktu Khusus Disetujui",
		"rejected": "Tawaran Waktu Khusus Ditolak", "expired": "Tawaran Waktu Khusus Kedaluwarsa",
		"slot_taken": "Waktu Khusus Tidak Tersedia", "withdrawn": "Tawaran Waktu Khusus Ditarik",
		"original_confirmed": "Profesional Mengonfirmasi Jadwal Semula",
	}[offer.Status]
	meta, err := json.Marshal(map[string]string{
		"session_id": cs.ID, "offer_id": offer.ID, "offer_status": offer.Status,
		"original_scheduled_at": offer.OriginalScheduledAt.In(clock.Location()).Format(time.RFC3339Nano),
		"proposed_scheduled_at": offer.ProposedScheduledAt.In(clock.Location()).Format(time.RFC3339Nano),
		"expires_at":            offer.ExpiresAt.In(clock.Location()).Format(time.RFC3339Nano),
		"note":                  offer.Note, "session_type": cs.SessionType, "expiry_reason": offer.ExpiryReason,
		"duration_minutes": strconv.Itoa(cs.DurationMinutes), "is_package": strconv.FormatBool(cs.PackageID != nil),
		"patient_reschedule_remaining": strconv.Itoa(cs.PatientRescheduleRemaining),
		"follow_up_required":           strconv.FormatBool(offer.FollowUpRequired), "session_cancelled": strconv.FormatBool(cancelled),
	})
	if err != nil {
		return ChatMessage{}, err
	}
	message := ChatMessage{
		ID:        ClinicalRetryID("session_reschedule_offer", offer.ID, offer.Status),
		PatientID: cs.PatientID, ProfessionalID: cs.ProfessionalID, SenderID: actor,
		Text: title, Kind: "session_reschedule_offer", Metadata: meta,
	}
	err = tx.QueryRowContext(ctx, `INSERT INTO chat_messages
		(id,patient_id,professional_id,sender_id,sender_name,text,kind,attachment_meta,created_at)
		VALUES ($1,$2,$3,$4,(SELECT display_name FROM users WHERE id=$4),$5,$6,$7::jsonb,$8)
		RETURNING sender_name,created_at`, message.ID, cs.PatientID, cs.ProfessionalID, actor,
		message.Text, message.Kind, string(meta), now).Scan(&message.SenderName, &message.CreatedAt)
	return message, err
}

func (s *Store) SweepCareRescheduleOffers(ctx context.Context) ([]CareRescheduleChange, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT session_id,id FROM care_reschedule_offers
		WHERE status='pending' AND expires_at <= $1 ORDER BY expires_at,id LIMIT 200`, clock.Now())
	if err != nil {
		return nil, err
	}
	type dueOffer struct{ session, offer string }
	var due []dueOffer
	for rows.Next() {
		var item dueOffer
		if err := rows.Scan(&item.session, &item.offer); err != nil {
			_ = rows.Close()
			return nil, err
		}
		due = append(due, item)
	}
	_ = rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	var changes []CareRescheduleChange
	var failures error
	for _, item := range due {
		change, err := s.ResolveCareRescheduleOffer(ctx, item.session, item.offer, "expire")
		if err != nil {
			if !errors.Is(err, ErrCareRescheduleRule) && !errors.Is(err, sql.ErrNoRows) {
				failures = errors.Join(failures, err)
			}
			continue
		}
		if len(change.Messages) > 0 {
			changes = append(changes, change)
		}
	}
	return changes, failures
}
