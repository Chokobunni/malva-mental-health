package store

import (
	"database/sql"
	"errors"
	"testing"

	"malva/backend/internal/clock"
)

func TestMoodCheckinMutationKeepsIdentityAndChecksOwnership(t *testing.T) {
	s, db, ctx := attendedTestStore(t)
	patient, other := mustUUID(t, db, ctx), mustUUID(t, db, ctx)
	t.Cleanup(func() { cleanupTestUsers(t, db, patient, other) })
	for _, id := range []string{patient, other} {
		if _, err := db.ExecContext(ctx,
			`INSERT INTO users(id,email,password_hash,role,display_name) VALUES($1,$2,'test','patient','Uji mood')`,
			id, id+"@mood-checkin.test"); err != nil {
			t.Fatal(err)
		}
	}
	entry, err := s.UpsertMoodCheckin(ctx, MoodCheckin{
		PatientID: patient, Mood: "good", Note: "Catatan lama", MedicationTaken: true,
		OccurredAt: clock.Now(),
	})
	if err != nil {
		t.Fatal(err)
	}
	edit := MoodCheckin{PatientID: other, Mood: "sad", SleepHours: 2.5, Energy: 3, Anxiety: 7}
	if _, err = s.UpdateMoodCheckin(ctx, entry.ID, edit); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("other patient update error = %v", err)
	}
	if err = s.DeleteMoodCheckin(ctx, entry.ID, other); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("other patient delete error = %v", err)
	}
	edit.PatientID = patient
	updated, err := s.UpdateMoodCheckin(ctx, entry.ID, edit)
	if err != nil {
		t.Fatal(err)
	}
	if updated.ID != entry.ID || !updated.OccurredAt.Equal(entry.OccurredAt) ||
		updated.Note != entry.Note || !updated.MedicationTaken ||
		updated.Mood != "sad" || updated.SleepHours != 2.5 || updated.Energy != 3 || updated.Anxiety != 7 {
		t.Fatalf("update did not preserve row identity or apply mood metrics: %+v", updated)
	}
	if err = s.DeleteMoodCheckin(ctx, entry.ID, patient); err != nil {
		t.Fatal(err)
	}
	if _, err = s.UpdateMoodCheckin(ctx, entry.ID, edit); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("deleted entry update error = %v", err)
	}
	rows, err := s.ListMoodCheckins(ctx, patient, 0)
	if err != nil || len(rows) != 0 {
		t.Fatalf("deleted row reappeared: count = %d, err = %v", len(rows), err)
	}
}
