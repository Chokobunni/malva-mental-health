package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

// ============================================================
// HEALTH RECORD — diagnosis summary pasien.
// Hanya profesional terverifikasi yang terhubung boleh menulis;
// pasien membaca (read-only) sesuai konsen share_health_record.
// Metadata audit (kapan/oleh siapa) diambil dari audit_logs, jadi
// fitur ini tidak butuh perubahan schema.
// ============================================================

// HealthRecord adalah ringkasan klinis pasien yang dapat dibaca pasien
// dan profesionalnya.
type HealthRecord struct {
	PatientID           string            `json:"patient_id"`
	DiagnosisSummary    string            `json:"diagnosis_summary"`
	PrimaryProfessional string            `json:"primary_professional,omitempty"`
	UpdatedAt           *time.Time        `json:"updated_at,omitempty"`
	UpdatedBy           *string           `json:"updated_by,omitempty"`
	HasDiagnosis        bool              `json:"has_diagnosis"`
	MedicationCount     int               `json:"medication_count"`
	Medications         []HealthRecordMed `json:"medications,omitempty"`
}

// HealthRecordMed obat aktif pasien untuk ditampilkan di health record.
type HealthRecordMed struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Dosage string `json:"dosage"`
	Form   string `json:"form"`
	Source string `json:"source,omitempty"`
}

// GetHealthRecord membaca ringkasan diagnosis + hitungan obat aktif pasien.
func (s *Store) GetHealthRecord(ctx context.Context, patientID string) (HealthRecord, error) {
	var rec HealthRecord
	rec.PatientID = patientID

	var diagnosis sql.NullString
	err := s.db.QueryRowContext(ctx, `
		SELECT pp.diagnosis_summary
		FROM patient_profiles pp
		WHERE pp.user_id = $1
	`, patientID).Scan(&diagnosis)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			// Profile belum ada (mis. akun sangat baru): kirim record kosong
			// alih-alih error 404, agar UI bisa menampilkan empty state.
			return rec, nil
		}
		return HealthRecord{}, err
	}
	if diagnosis.Valid {
		rec.DiagnosisSummary = strings.TrimSpace(diagnosis.String)
	}
	rec.HasDiagnosis = rec.DiagnosisSummary != ""

	// Metadata audit terakhir untuk diagnosis (dari audit_logs).
	// PERBAIKAN BUG ATRIBUSI: penulis diagnosis HANYA diambil dari
	// audit_logs.actor_id yang mencatat action diagnosis_updated. Jangan
	// pernah mengisi UpdatedBy dari patient_professional_links — link
	// aktif pertama (primary_professional) bukan berarti penulis diagnosis.
	// Filter `actor_id IS NOT NULL` agar baris audit tanpa aktor tidak
	// menghasilkan atribusi palsu.
	var updatedAt sql.NullTime
	var actorID sql.NullString
	_ = s.db.QueryRowContext(ctx, `
		SELECT al.created_at, al.actor_id::text
		FROM audit_logs al
		WHERE al.patient_id = $1
		  AND al.action = 'health_record.diagnosis_updated'
		  AND al.actor_id IS NOT NULL
		ORDER BY al.created_at DESC
		LIMIT 1
	`, patientID).Scan(&updatedAt, &actorID)
	if updatedAt.Valid {
		t := updatedAt.Time
		rec.UpdatedAt = &t
	}
	// Resolve nama aktor ke users.display_name. Bila nama tidak ditemukan
	// (mis. akun aktor sudah dihapus), biarkan UpdatedBy kosong — lebih baik
	// tidak menampilkan "Oleh:" daripada meminjam nama profesional lain.
	if actorID.Valid && strings.TrimSpace(actorID.String) != "" {
		var name sql.NullString
		if err := s.db.QueryRowContext(ctx, `
			SELECT display_name FROM users WHERE id = $1
		`, actorID.String).Scan(&name); err == nil && name.Valid && strings.TrimSpace(name.String) != "" {
			resolved := name.String
			rec.UpdatedBy = &resolved
		}
	}

	// Nama profesional utama (link aktif pertama), bila ada. Ini field
	// terpisah untuk keperluan lain; JANGAN dipakai sebagai atribusi
	// penulis diagnosis.
	var professionalName sql.NullString
	_ = s.db.QueryRowContext(ctx, `
		SELECT u.display_name
		FROM patient_professional_links l
		JOIN users u ON u.id = l.professional_id
		WHERE l.patient_id = $1 AND l.status = 'active' AND u.disabled_at IS NULL
		ORDER BY l.created_at ASC
		LIMIT 1
	`, patientID).Scan(&professionalName)
	if professionalName.Valid {
		rec.PrimaryProfessional = professionalName.String
	}

	// Jumlah obat aktif.
	_ = s.db.QueryRowContext(ctx, `
		SELECT COUNT(*) FROM medications WHERE patient_id = $1 AND active
	`, patientID).Scan(&rec.MedicationCount)

	// PERBAIKAN BUG #5b: Sertakan daftar obat aktif (bukan hanya jumlah)
	// agar pasien dan profesional bisa melihat detail obat di health record.
	rows, merr := s.db.QueryContext(ctx, `
		SELECT id, name, COALESCE(dosage,''), COALESCE(form,''), COALESCE(source,'')
		FROM medications
		WHERE patient_id = $1 AND active
		ORDER BY name ASC
		LIMIT 50
	`, patientID)
	if merr == nil {
		defer func() { _ = rows.Close() }()
		for rows.Next() {
			var med HealthRecordMed
			if err := rows.Scan(&med.ID, &med.Name, &med.Dosage, &med.Form, &med.Source); err == nil {
				rec.Medications = append(rec.Medications, med)
			}
		}
	}

	return rec, nil
}

var ErrHealthRecordDiagnosisForbidden = ErrClinicalProfileForbidden

func (s *Store) UpdateHealthRecordDiagnosis(ctx context.Context, professionalID, patientID, sessionID, diagnosis string) (HealthRecord, *ChatMessage, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return HealthRecord{}, nil, err
	}
	defer func() { _ = tx.Rollback() }()
	id, sender, err := lockClinicalProfile(ctx, tx, patientID, professionalID, sessionID, "health_record")
	if err != nil {
		return HealthRecord{}, nil, err
	}
	var exists, changed bool
	err = tx.QueryRowContext(ctx, `
		WITH changed AS (
			UPDATE patient_profiles SET diagnosis_summary=NULLIF($2,'')
			WHERE user_id=$1 AND COALESCE(diagnosis_summary,'') IS DISTINCT FROM $2
			RETURNING 1
		)
		SELECT EXISTS (SELECT 1 FROM patient_profiles WHERE user_id=$1),
			EXISTS (SELECT 1 FROM changed)`, patientID, strings.TrimSpace(diagnosis)).Scan(&exists, &changed)
	if err != nil {
		return HealthRecord{}, nil, err
	}
	if !exists {
		return HealthRecord{}, nil, sql.ErrNoRows
	}
	var message *ChatMessage
	if changed {
		if _, err := tx.ExecContext(ctx, `INSERT INTO audit_logs(actor_id,patient_id,action,entity_type,entity_id,metadata)
			VALUES($1,$2,'health_record.diagnosis_updated','patient_profile',$2,
				jsonb_strip_nulls(jsonb_build_object('session_id',NULLIF($3::text,''))))`, professionalID, patientID, id); err != nil {
			return HealthRecord{}, nil, err
		}
		message, err = insertClinicalProfileMessage(ctx, tx, patientID, professionalID, id, sender)
		if err != nil {
			return HealthRecord{}, nil, err
		}
	}
	if err := tx.Commit(); err != nil {
		return HealthRecord{}, nil, err
	}
	record, err := s.GetHealthRecord(ctx, patientID)
	return record, message, err
}
