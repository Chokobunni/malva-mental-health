package store

import (
	"bytes"
	"errors"
	"sync"
	"testing"
	"time"

	"malva/backend/internal/clock"
)

func TestMedicationConsumedLogsFollowWibSchedule(t *testing.T) {
	s, db, ctx := attendedTestStore(t)
	patient := mustUUID(t, db, ctx)
	if _, err := db.ExecContext(ctx, `INSERT INTO users(id,email,password_hash,role,display_name) VALUES($1,$2,'test','patient','Uji obat')`, patient, patient+"@medication.test"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cleanupTestUsers(t, db, patient) })
	med, err := s.UpsertMedication(ctx, Medication{PatientID: patient, Name: "Obat uji", CurrentStock: 30, Schedule: []byte(`{"times":["12:00","20:00"],"weekdays":[1,2,3,4,5,6,7],"start_at":"2026-01-01T00:00:00+07:00","units_per_dose":2}`)})
	if err != nil {
		t.Fatal(err)
	}
	firstAt := time.Date(2026, 1, 12, 12, 0, 0, 0, clock.Location())
	input := MedicationLog{PatientID: patient, MedicationID: med.ID, MedicationName: med.Name, Status: "taken", TakenAt: firstAt}
	first, err := s.CreateMedicationLog(ctx, input)
	if err != nil {
		t.Fatal(err)
	}
	for _, delta := range []time.Duration{0, 2 * time.Minute, 8*time.Hour - time.Second} {
		input.TakenAt = firstAt.Add(delta)
		duplicate, err := s.CreateMedicationLog(ctx, input)
		if err != nil || duplicate.ID != first.ID {
			t.Fatalf("repeat at %s: got %s, want existing %s (err %v)", delta, duplicate.ID, first.ID, err)
		}
	}
	input.Status = "skipped"
	input.TakenAt = firstAt.Add(time.Hour)
	if _, err := s.CreateMedicationLog(ctx, input); err != nil {
		t.Fatal(err)
	}
	input.Status = "partial"
	input.TakenAt = firstAt.Add(8 * time.Hour)
	second, err := s.CreateMedicationLog(ctx, input)
	if err != nil || second.ID == first.ID {
		t.Fatalf("evening schedule must permit next dose: %v", err)
	}
	input.Status = "taken"
	input.TakenAt = second.TakenAt.Add(time.Minute)
	duplicate, err := s.CreateMedicationLog(ctx, input)
	if err != nil || duplicate.ID != second.ID {
		t.Fatalf("partial also consumes and must block taken: %v", err)
	}
	input.TakenAt = firstAt.Add(16 * time.Hour)
	if _, err = s.CreateMedicationLog(ctx, input); err == nil {
		t.Fatal("before noon on the next day must reject consumption")
	}
	input.TakenAt = firstAt.AddDate(0, 0, 1)
	if _, err = s.CreateMedicationLog(ctx, input); err != nil {
		t.Fatalf("next day at noon must be available: %v", err)
	}
	med.Schedule = []byte(`{"times":["23:00"],"weekdays":[1,2,3,4,5,6,7],"start_at":"2026-01-01T00:00:00+07:00","units_per_dose":2}`)
	med.KeepStock = true
	if _, err = s.UpdateMedication(ctx, patient, med.ID, med); err != nil {
		t.Fatal(err)
	}
	input.TakenAt = firstAt.Add(11 * time.Hour)
	coalesced, err := s.CreateMedicationLog(ctx, input)
	if err != nil || coalesced.ID != second.ID {
		t.Fatalf("same-day reschedule must respect the total already logged: %v", err)
	}
	var stock, logs int
	if err := db.QueryRowContext(ctx, `SELECT current_stock FROM medications WHERE id=$1`, med.ID).Scan(&stock); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRowContext(ctx, `SELECT count(*) FROM medication_logs WHERE medication_id=$1`, med.ID).Scan(&logs); err != nil {
		t.Fatal(err)
	}
	if stock != 24 || logs != 4 {
		t.Fatalf("stock=%d logs=%d; want 24 and 4 (three consumed, one skipped)", stock, logs)
	}
}

func TestMedicationConcurrentClientsConsumeOneDose(t *testing.T) {
	s, db, ctx := attendedTestStore(t)
	patient, other := mustUUID(t, db, ctx), mustUUID(t, db, ctx)
	for _, id := range []string{patient, other} {
		if _, err := db.ExecContext(ctx, `INSERT INTO users(id,email,password_hash,role,display_name) VALUES($1,$2,'test','patient','Uji obat')`, id, id+"@medication.test"); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() { cleanupTestUsers(t, db, patient, other) })
	med, err := s.UpsertMedication(ctx, Medication{PatientID: patient, Name: "Obat uji", CurrentStock: 10})
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	ids := make(chan string, 12)
	for i := 0; i < 12; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			log, err := s.CreateMedicationLog(ctx, MedicationLog{PatientID: patient, MedicationID: med.ID, MedicationName: med.Name, Status: "taken"})
			if err != nil {
				t.Error(err)
			}
			ids <- log.ID
		}()
	}
	wg.Wait()
	close(ids)
	unique := map[string]bool{}
	for id := range ids {
		unique[id] = true
	}
	var stock int
	if err := db.QueryRowContext(ctx, `SELECT current_stock FROM medications WHERE id=$1`, med.ID).Scan(&stock); err != nil {
		t.Fatal(err)
	}
	if len(unique) != 1 || stock != 9 {
		t.Fatalf("concurrent submissions produced %d logs, stock %d; want one log and stock9", len(unique), stock)
	}
	_, err = s.CreateMedicationLog(ctx, MedicationLog{PatientID: other, MedicationID: med.ID, MedicationName: med.Name, Status: "taken"})
	if !errors.Is(err, ErrMedicationNotFound) {
		t.Fatalf("foreign medication must reject: %v", err)
	}
}

func TestMedicationDosesUsePerTimeStockDebits(t *testing.T) {
	s, db, ctx := attendedTestStore(t)
	patient := mustUUID(t, db, ctx)
	if _, err := db.ExecContext(ctx, `INSERT INTO users(id,email,password_hash,role,display_name) VALUES($1,$2,'test','patient','Uji takaran')`, patient, patient+"@medication.test"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cleanupTestUsers(t, db, patient) })
	med, err := s.UpsertMedication(ctx, Medication{PatientID: patient, Name: "Obat uji", Form: "Tablet", CurrentStock: 4,
		Schedule: []byte(`{"times":["12:00","20:00"],"weekdays":[1],"start_at":"2026-01-12T12:00:00+07:00","units_per_dose":1,"dose_amounts":{"12:00":0.5,"20:00":1.5}}`)})
	if err != nil {
		t.Fatal(err)
	}
	noon := time.Date(2026, 1, 12, 12, 0, 0, 0, clock.Location())
	for _, step := range []struct {
		at    time.Time
		stock int
		half  bool
	}{
		{noon, 4, true},
		{noon.Add(time.Hour), 4, true},
		{noon.Add(8 * time.Hour), 2, false},
	} {
		_, err = s.CreateMedicationLog(ctx, MedicationLog{PatientID: patient, MedicationID: med.ID, MedicationName: med.Name, Status: "taken", TakenAt: step.at})
		if err != nil {
			t.Fatal(err)
		}
		var stock int
		var half bool
		if err := db.QueryRowContext(ctx, `SELECT current_stock, COALESCE(schedule->'stock_half_used' = 'true'::jsonb,false) FROM medications WHERE id=$1`, med.ID).Scan(&stock, &half); err != nil {
			t.Fatal(err)
		}
		if stock != step.stock || half != step.half {
			t.Fatalf("at %v: stock %d half %v, want %d %v", step.at, stock, half, step.stock, step.half)
		}
		if step.at.Equal(noon) {
			editing := med
			editing.Name = "Nama baru"
			editing.KeepStock = true
			saved, err := s.UpdateMedication(ctx, patient, med.ID, editing)
			if err != nil || saved.CurrentStock != 4 || !bytes.Contains(saved.Schedule, []byte("stock_half_used")) {
				t.Fatalf("stale edit changed the available stock: %+v %v", saved, err)
			}
		}
	}
	_, err = s.CreateMedicationLog(ctx, MedicationLog{PatientID: patient, MedicationID: med.ID, MedicationName: med.Name, Status: "taken", TakenAt: noon.AddDate(0, 0, 1)})
	if err == nil {
		t.Fatal("a routine for Mondays must reject consumption on Tuesday")
	}
}
