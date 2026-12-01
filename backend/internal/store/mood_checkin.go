package store

import "context"

func (s *Store) UpdateMoodCheckin(ctx context.Context, id string, input MoodCheckin) (MoodCheckin, error) {
	var saved MoodCheckin
	err := s.db.QueryRowContext(ctx, `
		UPDATE mood_checkins SET mood=$3, sleep_hours=$4, energy=$5, anxiety=$6, irritability=$7
		WHERE id::text=$1 AND patient_id=$2
		RETURNING id, patient_id, mood, sleep_hours, energy, anxiety, irritability, note,
		          medication_taken, COALESCE(professional_feedback, ''), occurred_at, created_at
	`, id, input.PatientID, input.Mood, input.SleepHours, input.Energy, input.Anxiety, input.Irritability).
		Scan(&saved.ID, &saved.PatientID, &saved.Mood, &saved.SleepHours, &saved.Energy, &saved.Anxiety,
			&saved.Irritability, &saved.Note, &saved.MedicationTaken, &saved.ProfessionalFeedback, &saved.OccurredAt, &saved.CreatedAt)
	if err == nil {
		_ = s.AddAuditLog(ctx, input.PatientID, input.PatientID, "mood.updated", "mood_checkin", saved.ID, nil)
	}
	return saved, err
}

func (s *Store) DeleteMoodCheckin(ctx context.Context, id, patientID string) error {
	var deletedID string
	err := s.db.QueryRowContext(ctx, `
		DELETE FROM mood_checkins WHERE id::text=$1 AND patient_id=$2 RETURNING id
	`, id, patientID).Scan(&deletedID)
	if err == nil {
		_ = s.AddAuditLog(ctx, patientID, patientID, "mood.deleted", "mood_checkin", deletedID, nil)
	}
	return err
}
