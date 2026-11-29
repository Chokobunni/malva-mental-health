package store

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"malva/backend/internal/clock"
)

var ErrClinicalProfileForbidden = errors.New("Profil Klinis memerlukan izin pasien, paket aktif, atau sesi dalam batas 24 jam")

// A booked future session reserves a slot but does not consume clinical access.
const clinicalPackageActiveSQL = `EXISTS (
	SELECT 1 FROM care_packages cp
	WHERE cp.patient_id=$1 AND cp.professional_id=$2 AND cp.status='active'
	  AND cp.starts_at <= $3 AND cp.expires_at > $3 AND cp.total_sessions > 1
	  AND (SELECT count(*) FROM care_sessions cs WHERE cs.package_id=cp.id
		AND (cs.status <> 'scheduled' OR cs.scheduled_at + make_interval(mins => cs.duration_minutes) <= $3)
		AND ` + careSessionUsesQuotaSQL + `) < cp.total_sessions
)`

func clinicalProfileScope(ctx context.Context, db sessionDetailWriter, patientID, professionalID, sessionID string, now time.Time) (string, error) {
	selectSession := `SELECT cs.id FROM care_sessions cs
		WHERE cs.patient_id=$1 AND cs.professional_id=$2 AND cs.scheduled_at <= $3
		  AND cs.status IN ('scheduled','completed')
		  AND (cs.status='completed' OR ` + careSessionPackageValidSQL + `)
		  AND $3 < cs.scheduled_at + make_interval(mins => cs.duration_minutes) + interval '24 hours'`
	if sessionID != "" {
		if !ValidClinicalClientID(sessionID) {
			return "", ErrClinicalProfileForbidden
		}
		err := db.QueryRowContext(ctx, selectSession+` AND cs.id=$4`, patientID, professionalID, now, sessionID).Scan(&sessionID)
		if errors.Is(err, sql.ErrNoRows) {
			return "", ErrClinicalProfileForbidden
		}
		return sessionID, err
	}
	// Resolve current sessions for clients that enter the profile outside a
	// session detail. A live session always takes precedence over the package.
	err := db.QueryRowContext(ctx, selectSession+` AND cs.status='scheduled'
		AND $3 < cs.scheduled_at + make_interval(mins => cs.duration_minutes)
		ORDER BY cs.scheduled_at DESC LIMIT 1`, patientID, professionalID, now).Scan(&sessionID)
	if err == nil || !errors.Is(err, sql.ErrNoRows) {
		return sessionID, err
	}
	var active bool
	if err := db.QueryRowContext(ctx, "SELECT "+clinicalPackageActiveSQL, patientID, professionalID, now).Scan(&active); err != nil || active {
		return "", err
	}
	err = db.QueryRowContext(ctx, selectSession+` ORDER BY cs.scheduled_at DESC LIMIT 1`, patientID, professionalID, now).Scan(&sessionID)
	if errors.Is(err, sql.ErrNoRows) {
		return "", ErrClinicalProfileForbidden
	}
	return sessionID, err
}

func (s *Store) ClinicalProfileAccessActive(ctx context.Context, patientID, professionalID string) (bool, error) {
	_, err := clinicalProfileScope(ctx, s.db, patientID, professionalID, "", clock.Now())
	if errors.Is(err, ErrClinicalProfileForbidden) {
		return false, nil
	}
	return err == nil, err
}

// The link is the serialization point for both direct profile resources in a
// conversation. The consent row prevents simultaneous revocation during a save.
func lockClinicalProfile(ctx context.Context, tx *sql.Tx, patientID, professionalID, sessionID, scope string) (string, string, error) {
	var sender string
	err := tx.QueryRowContext(ctx, `SELECT u.display_name
		FROM patient_professional_links l
		JOIN users u ON u.id=l.professional_id AND u.role='professional' AND u.disabled_at IS NULL
		JOIN professional_credentials pc ON pc.user_id=u.id AND pc.verification_status='VERIFIED'
		JOIN patient_data_consents c ON c.patient_id=l.patient_id AND c.professional_id=l.professional_id
		WHERE l.patient_id=$1 AND l.professional_id=$2 AND l.status='active'
		  AND CASE WHEN $3='medications' THEN c.share_medications ELSE c.share_health_record END
		FOR UPDATE OF l FOR SHARE OF c`, patientID, professionalID, scope).Scan(&sender)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", ErrClinicalProfileForbidden
	}
	if err != nil {
		return "", "", err
	}
	id, err := clinicalProfileScope(ctx, tx, patientID, professionalID, sessionID, clock.Now())
	return id, sender, err
}

func insertClinicalProfileMessage(ctx context.Context, tx *sql.Tx, patientID, professionalID, sessionID, sender string) (*ChatMessage, error) {
	id := ""
	if sessionID != "" {
		id = ClinicalRetryID("clinical_profile", professionalID, sessionID)
	}
	message := &ChatMessage{PatientID: patientID, ProfessionalID: professionalID, SenderID: professionalID,
		SenderName: sender, Kind: "clinical_profile", Text: "Profil Klinis Pasien"}
	now := clock.Now()
	err := tx.QueryRowContext(ctx, `INSERT INTO chat_messages
		(id,patient_id,professional_id,sender_id,sender_name,text,kind,attachment_meta,created_at)
		SELECT COALESCE(NULLIF($1,'')::uuid,gen_random_uuid()),$2,$3,$3,$4,$5,'clinical_profile',
			jsonb_strip_nulls(jsonb_build_object('session_id',NULLIF($6::text,''))),$7::timestamptz
		WHERE $6 <> '' OR NOT EXISTS (SELECT 1 FROM chat_messages
			WHERE patient_id=$2 AND professional_id=$3 AND kind='clinical_profile'
			  AND created_at > $7::timestamptz - interval '24 hours')
		ON CONFLICT (id) DO NOTHING
		RETURNING id, attachment_meta`, id, patientID, professionalID, sender, message.Text, sessionID, now).
		Scan(&message.ID, &message.Metadata)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	message.CreatedAt = now
	return message, nil
}

func (s *Store) SaveClinicalProfileMedication(ctx context.Context, professionalID, sessionID string, input Medication, edit bool) (Medication, *ChatMessage, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Medication{}, nil, err
	}
	defer func() { _ = tx.Rollback() }()
	id, sender, err := lockClinicalProfile(ctx, tx, input.PatientID, professionalID, sessionID, "medications")
	if err != nil {
		return Medication{}, nil, err
	}
	var before string
	if input.ID != "" {
		err = tx.QueryRowContext(ctx, `SELECT (to_jsonb(m)-'updated_at')::text
			FROM medications m WHERE id=$1 AND patient_id=$2 AND active FOR UPDATE`, input.ID, input.PatientID).Scan(&before)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return Medication{}, nil, err
		}
	}
	var saved Medication
	action := "medication.upserted"
	if edit {
		action = "medication.updated"
		saved, err = updateMedication(ctx, tx, input.PatientID, input.ID, input, false)
	} else {
		saved, err = upsertMedication(ctx, tx, input)
	}
	if err != nil {
		return Medication{}, nil, err
	}
	if before != "" {
		var after string
		if err := tx.QueryRowContext(ctx, `SELECT (to_jsonb(m)-'updated_at')::text
			FROM medications m WHERE id=$1`, saved.ID).Scan(&after); err != nil {
			return Medication{}, nil, err
		}
		if before == after {
			if err := tx.Rollback(); err != nil {
				return Medication{}, nil, err
			}
			return saved, nil, nil
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO audit_logs(actor_id,patient_id,action,entity_type,entity_id,metadata)
		VALUES($1,$2,$3,'medication',$4,jsonb_strip_nulls(jsonb_build_object('session_id',NULLIF($5::text,''))))`,
		professionalID, input.PatientID, action, saved.ID, id); err != nil {
		return Medication{}, nil, err
	}
	message, err := insertClinicalProfileMessage(ctx, tx, input.PatientID, professionalID, id, sender)
	if err != nil {
		return Medication{}, nil, err
	}
	if err := tx.Commit(); err != nil {
		return Medication{}, nil, err
	}
	return saved, message, nil
}
