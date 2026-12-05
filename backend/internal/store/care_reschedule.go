package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"

	"malva/backend/internal/clock"
)

var ErrCareRescheduleRule = errors.New("aturan reschedule")

func rescheduleRule(message string) error {
	return fmt.Errorf("%w: %s", ErrCareRescheduleRule, message)
}

type careScheduleReader interface {
	QueryContext(context.Context, string, ...any) (*sql.Rows, error)
	QueryRowContext(context.Context, string, ...any) *sql.Row
}

func patientRescheduleAllowed(now, scheduled time.Time) bool {
	return !now.After(scheduled.Add(-24 * time.Hour))
}

func patientRescheduleAllowedForStore(now, scheduled time.Time, cutoffDisabled bool) bool {
	return cutoffDisabled || patientRescheduleAllowed(now, scheduled)
}

func patientRescheduleTargetAllowed(now, at time.Time, patient, leadTimeDisabled bool) bool {
	return at.After(now) && (!patient || leadTimeDisabled || !at.Before(now.Add(2*time.Hour)))
}

func offerDeadline(now, original, proposed time.Time) (time.Time, string) {
	end, reason := now.Add(24*time.Hour), "response_window"
	if original.Before(end) {
		end, reason = original, "original_started"
	}
	if proposed.Before(end) {
		end, reason = proposed, "proposed_started"
	}
	return end, reason
}

func lockCareReschedule(ctx context.Context, tx *sql.Tx, id string) (CareSession, error) {
	var professionalID string
	if err := tx.QueryRowContext(ctx, `SELECT professional_id FROM care_sessions WHERE id=$1 FOR UPDATE`, id).Scan(&professionalID); err != nil {
		return CareSession{}, err
	}
	if _, err := tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, "care_slot:"+professionalID); err != nil {
		return CareSession{}, err
	}
	return getCareSession(ctx, tx, id, "")
}

func patientRescheduleEligibility(cs CareSession, now time.Time) error {
	return patientRescheduleEligibilityForStore(cs, now, false)
}

func patientRescheduleEligibilityForStore(cs CareSession, now time.Time, cutoffDisabled bool) error {
	switch {
	case cs.Status != "scheduled":
		return rescheduleRule("Hanya sesi terjadwal yang bisa dipindahkan.")
	case !patientRescheduleAllowedForStore(now, cs.ScheduledAt, cutoffDisabled):
		return rescheduleRule("Reschedule pasien minimal 24 jam sebelum sesi.")
	case cs.PatientRescheduleRemaining == 0:
		return rescheduleRule("Kuota reschedule sesi sudah habis (0/1).")
	case cs.RescheduleOffer != nil && cs.RescheduleOffer.Status == "pending":
		if now.Before(cs.RescheduleOffer.ExpiresAt) {
			return rescheduleRule("Tinjau tawaran profesional yang masih aktif terlebih dahulu.")
		}
		return rescheduleRule("Tawaran telah berakhir. Tunggu status sesi diperbarui.")
	}
	return nil
}

func (s *Store) patientRescheduleEligibility(cs CareSession, now time.Time) error {
	return patientRescheduleEligibilityForStore(cs, now, s.patientRescheduleCutoffDisabled)
}

func validateRescheduleTarget(ctx context.Context, db careScheduleReader, cs CareSession, now, at time.Time, patient, leadTimeDisabled bool) error {
	if at.Equal(cs.ScheduledAt) {
		return rescheduleRule("Pilih waktu yang berbeda dari jadwal saat ini.")
	}
	if !patientRescheduleTargetAllowed(now, at, patient, leadTimeDisabled) {
		return rescheduleRule("Pilih waktu yang masih tersedia. Slot pasien minimal 2 jam dari sekarang.")
	}
	if cs.PackageID == nil {
		limit := cs.OriginalScheduledAt.In(clock.Location()).AddDate(0, 0, 14)
		if at.In(clock.Location()).Format("2006-01-02") > limit.Format("2006-01-02") {
			return rescheduleRule("Jadwal pengganti maksimal 14 hari kalender dari jadwal awal.")
		}
		return nil
	}
	var status string
	var starts, expires time.Time
	lock := ""
	if _, ok := db.(*sql.Tx); ok {
		lock = " FOR UPDATE"
	}
	if err := db.QueryRowContext(ctx, `SELECT status, starts_at, expires_at FROM care_packages WHERE id=$1`+lock,
		*cs.PackageID).Scan(&status, &starts, &expires); err != nil {
		return err
	}
	if status != "active" || !now.Before(expires) || at.Before(starts) ||
		at.Add(time.Duration(cs.DurationMinutes)*time.Minute).After(expires) {
		return rescheduleRule("Seluruh durasi jadwal pengganti harus berada dalam masa aktif paket.")
	}
	return nil
}

func rescheduleSlotClashes(ctx context.Context, db careScheduleReader, cs CareSession, at time.Time) (bool, error) {
	var taken bool
	err := db.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM care_sessions
		WHERE professional_id=$1 AND id<>$2 AND status IN ('scheduled','pending_payment')
		AND scheduled_at < $3::timestamptz + make_interval(mins=>$4)
		AND scheduled_at+make_interval(mins=>duration_minutes) > $3)`,
		cs.ProfessionalID, cs.ID, at, cs.DurationMinutes).Scan(&taken)
	return taken, err
}

func regularRescheduleStarts(ctx context.Context, db careScheduleReader, cs CareSession, day time.Time) ([]time.Time, error) {
	day = day.In(clock.Location())
	var off bool
	if err := db.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM professional_time_off
		WHERE professional_id=$1 AND off_date=$2::date)`, cs.ProfessionalID, day.Format("2006-01-02")).Scan(&off); err != nil || off {
		return nil, err
	}
	category := "quick_" + cs.SessionType
	if cs.PackageID != nil {
		category = "package"
	}
	schedules, err := activeProfessionalSchedules(ctx, db, cs.ProfessionalID, category)
	if err != nil {
		return nil, err
	}
	date := day.Format("2006-01-02")
	parse := func(value string) (time.Time, error) {
		return time.ParseInLocation("2006-01-02 15:04", date+" "+strings.TrimSpace(value)[:5], clock.Location())
	}
	var out []time.Time
	seen := make(map[time.Time]bool)
	for _, row := range schedules {
		if row.DayOfWeek != int(day.Weekday()) {
			continue
		}
		startText, endText := strings.TrimSpace(row.StartTime), strings.TrimSpace(row.EndTime)
		if len(startText) < 5 || len(endText) < 5 {
			continue
		}
		from, errFrom := parse(startText)
		to, errTo := parse(endText)
		if errFrom != nil || errTo != nil {
			continue
		}
		step := max(60, row.SlotDurationMinutes)
		for at := from; !at.Add(time.Duration(max(step, cs.DurationMinutes)) * time.Minute).After(to); at = at.Add(time.Duration(step) * time.Minute) {
			if !seen[at] {
				seen[at] = true
				out = append(out, at)
			}
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Before(out[j]) })
	return out, nil
}

func (s *Store) CareRescheduleSlots(ctx context.Context, sessionID string, day time.Time) ([]time.Time, error) {
	cs, err := s.GetCareSession(ctx, sessionID)
	if err != nil {
		return nil, err
	}
	now := clock.Now()
	if err := s.patientRescheduleEligibility(cs, now); err != nil {
		return nil, err
	}
	starts, err := regularRescheduleStarts(ctx, s.db, cs, day)
	if err != nil {
		return nil, err
	}
	out := make([]time.Time, 0, len(starts))
	for _, at := range starts {
		if err := validateRescheduleTarget(ctx, s.db, cs, now, at, true, s.patientBookingLeadTimeDisabled); err != nil {
			if errors.Is(err, ErrCareRescheduleRule) {
				continue
			}
			return nil, err
		}
		taken, err := rescheduleSlotClashes(ctx, s.db, cs, at)
		if err != nil {
			return nil, err
		}
		if !taken {
			out = append(out, at)
		}
	}
	return out, nil
}

func (s *Store) RescheduleCareSession(ctx context.Context, sessionID string, at time.Time, expected ...time.Time) (CareSession, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareSession{}, err
	}
	defer func() { _ = tx.Rollback() }()
	cs, err := lockCareReschedule(ctx, tx, sessionID)
	if err != nil {
		return CareSession{}, err
	}
	if len(expected) > 0 && !expected[0].IsZero() && !expected[0].Equal(cs.ScheduledAt) {
		return CareSession{}, rescheduleRule("Jadwal sudah berubah. Muat ulang sebelum memilih pengganti.")
	}
	if _, err := tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(hashtextextended('professional_schedules:' || $1::text, 0))`, cs.ProfessionalID); err != nil {
		return CareSession{}, err
	}
	now := clock.Now()
	if err := s.patientRescheduleEligibility(cs, now); err != nil {
		return CareSession{}, err
	}
	if err := validateRescheduleTarget(ctx, tx, cs, now, at, true, s.patientBookingLeadTimeDisabled); err != nil {
		return CareSession{}, err
	}
	starts, err := regularRescheduleStarts(ctx, tx, cs, at)
	if err != nil {
		return CareSession{}, err
	}
	found := false
	for _, start := range starts {
		if start.Equal(at) {
			found = true
			break
		}
	}
	if !found {
		return CareSession{}, rescheduleRule("Pilih slot reguler yang kosong pada jadwal profesional.")
	}
	taken, err := rescheduleSlotClashes(ctx, tx, cs, at)
	if err != nil {
		return CareSession{}, err
	}
	if taken {
		return CareSession{}, ErrCareSlotTaken
	}
	if !patientRescheduleAllowedForStore(clock.Now(), cs.ScheduledAt, s.patientRescheduleCutoffDisabled) ||
		!patientRescheduleTargetAllowed(clock.Now(), at, true, s.patientBookingLeadTimeDisabled) {
		return CareSession{}, rescheduleRule("Batas waktu reschedule atau slot pilihan sudah lewat.")
	}
	if cs.RescheduleOffer != nil && cs.RescheduleOffer.FollowUpRequired {
		if _, err := tx.ExecContext(ctx, `UPDATE care_reschedule_offers SET follow_up_required=false WHERE id=$1`, cs.RescheduleOffer.ID); err != nil {
			return CareSession{}, err
		}
	}
	updated, err := moveCareSession(ctx, tx, cs, at, "patient")
	if err != nil {
		return CareSession{}, err
	}
	return updated, tx.Commit()
}

func moveCareSession(ctx context.Context, tx *sql.Tx, cs CareSession, at time.Time, initiator string) (CareSession, error) {
	if _, err := tx.ExecContext(ctx, `UPDATE care_sessions
		SET original_scheduled_at=COALESCE(original_scheduled_at,scheduled_at), scheduled_at=$1,
		    reschedule_count=reschedule_count+CASE WHEN $3='patient' THEN 1 ELSE 0 END,
		    patient_reschedule_previous_at=CASE WHEN $3='patient' THEN scheduled_at ELSE patient_reschedule_previous_at END,
		    last_reschedule_initiator=$3, reminder_sent_at=NULL, attended_marked_at=NULL,
		    patient_attendance='',professional_attendance='',
		    patient_attendance_marked_at=NULL,professional_attendance_marked_at=NULL,updated_at=$4
		WHERE id=$2`, at, cs.ID, initiator, clock.Now()); err != nil {
		return CareSession{}, err
	}
	if _, err := tx.ExecContext(ctx, `UPDATE bookings b SET booking_date=$1::date, slot_time=$2::time
		FROM care_sessions cs WHERE cs.id=$3 AND b.id=cs.booking_id`,
		at.In(clock.Location()).Format("2006-01-02"), at.In(clock.Location()).Format("15:04:05"), cs.ID); err != nil {
		return CareSession{}, err
	}
	return getCareSession(ctx, tx, cs.ID, "")
}
