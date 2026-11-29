package store

import (
	"context"
	"encoding/json"
	"errors"
	"malva/backend/internal/clock"
	"testing"
	"time"
)

func TestSessionNoteWindow(t *testing.T) {
	start := time.Date(2026, 11, 5, 15, 0, 0, 0, time.FixedZone("WIB", 7*3600))
	end := start.Add(time.Hour)
	session := CareSession{ScheduledAt: start, DurationMinutes: 60, Status: "completed"}
	for _, tc := range []struct {
		when    time.Time
		allowed bool
	}{
		{end.Add(-time.Nanosecond), true},
		{end, true},
		{end.Add(24*time.Hour - time.Nanosecond), true},
		{end.Add(24 * time.Hour), false},
	} {
		if got := session.CanWriteNotesAt(tc.when); got != tc.allowed {
			t.Fatalf("at %s: got %t, want %t", tc.when, got, tc.allowed)
		}
	}
	session.Status = "scheduled"
	if session.CanWriteNotesAt(start.Add(-time.Nanosecond)) || !session.CanWriteNotesAt(start) || !session.CanWriteNotesAt(end.Add(-time.Nanosecond)) {
		t.Fatal("scheduled session must allow notes only during the session")
	}
	if session.CanWriteNotesAt(end) {
		t.Fatal("incomplete session allowed")
	}
}

func TestSessionNoteResourceWindow(t *testing.T) {
	start := time.Date(2026, 11, 28, 10, 0, 0, 0, clock.Location())
	for _, tc := range []struct {
		status string
		at     time.Time
		want   bool
	}{
		{"scheduled", start.Add(-time.Nanosecond), false},
		{"scheduled", start, true},
		{"scheduled", start.Add(time.Hour), false},
		{"completed", start.Add(time.Hour), true},
		{"completed", start.Add(25*time.Hour - time.Nanosecond), true},
		{"completed", start.Add(25 * time.Hour), false},
		{"cancelled_by_patient", start.Add(2 * time.Hour), false},
	} {
		cs := CareSession{ScheduledAt: start, DurationMinutes: 60, Status: tc.status}
		if got := cs.CanManageNoteResourcesAt(tc.at); got != tc.want {
			t.Fatalf("%s at %s: got %t want %t", tc.status, tc.at, got, tc.want)
		}
	}
}
func TestSaveCareSessionNotesIssuesPrescriptionOnce(t *testing.T) {
	s, db, ctx := attendedTestStore(t)
	sessionID, patientID, professionalID := mustUUID(t, db, ctx), mustUUID(t, db, ctx), mustUUID(t, db, ctx)
	if _, err := db.ExecContext(ctx, `INSERT INTO users (id,email,password_hash,role,display_name)
		VALUES ($1,$2,'x','patient','Patient'), ($3,$4,'x','professional','Professional')`,
		patientID, patientID+"@note.test", professionalID, professionalID+"@note.test"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cleanup, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		for _, query := range []string{
			"DELETE FROM chat_messages WHERE patient_id=$1",
			"DELETE FROM patient_data_consents WHERE patient_id=$1",
			"DELETE FROM audit_logs WHERE patient_id=$1",
			"DELETE FROM e_prescriptions WHERE patient_id=$1",
			"DELETE FROM medications WHERE patient_id=$1",
			"DELETE FROM care_sessions WHERE patient_id=$1",
		} {
			_, _ = db.ExecContext(cleanup, query, patientID)
		}
		_, _ = db.ExecContext(cleanup, "DELETE FROM professional_credentials WHERE user_id=$1", professionalID)
		_, _ = db.ExecContext(cleanup, "DELETE FROM users WHERE id IN ($1,$2)", patientID, professionalID)
	})
	if _, err := db.ExecContext(ctx, `INSERT INTO care_sessions
		(id,patient_id,professional_id,session_type,scheduled_at,duration_minutes,status)
		VALUES ($1,$2,$3,'chat',$4,60,'completed')`,
		sessionID, patientID, professionalID, clock.Now().Add(-2*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO professional_credentials (user_id, specialization, verification_status)
		VALUES ($1,'Sp.KJ','VERIFIED')`, professionalID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.UpdatePatientDataConsent(ctx, PatientDataConsent{PatientID: patientID, ProfessionalID: professionalID, ShareMedications: true}); err != nil {
		t.Fatal(err)
	}
	note := "Saved note"
	summary := "Shared note"
	item := EPrescriptionItem{Name: "Example", Dosage: "10 mg", Form: "Tablet", Unit: "mg", CurrentStock: 10, Days: 30, UnitsPerDay: 1}
	token := mustUUID(t, db, ctx)
	rx := EPrescription{QRToken: token, Status: "issued"}
	_, _, _, err := s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, &summary, &note, token, rx, []EPrescriptionItem{item, {ID: mustUUID(t, db, ctx)}})
	if !errors.Is(err, ErrPrescriptionConflict) {
		t.Fatalf("invalid item: %v", err)
	}
	if session, err := s.GetCareSession(ctx, sessionID); err != nil || session.PrivateNote != "" {
		t.Fatalf("note committed despite failed prescription: %q %v", session.PrivateNote, err)
	}
	expectMessages := func(want int) []ChatMessage {
		t.Helper()
		messages, err := s.ListChatMessages(ctx, patientID, professionalID, "", 100)
		if err != nil || len(messages) != want {
			t.Fatalf("chat message count: got %d, want %d, err=%v", len(messages), want, err)
		}
		return messages
	}
	expectMessages(0)
	saved, rxID, message, err := s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, nil, &note, token, rx, []EPrescriptionItem{item, item})
	if err != nil || message != nil || saved.PrivateNote != note || rxID == "" {
		t.Fatalf("note and prescription save: %q %q %+v %v", saved.PrivateNote, rxID, message, err)
	}
	if _, err := db.ExecContext(ctx, "UPDATE e_prescriptions SET qr_token=$2 WHERE id=$1", rxID, mustUUID(t, db, ctx)); err != nil {
		t.Fatal(err)
	}
	_, retryID, message, err := s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, nil, &note, token, rx, []EPrescriptionItem{item, item})
	if err != nil || message != nil || retryID != "" {
		t.Fatalf("replay after QR rotation: %q %+v %v", retryID, message, err)
	}
	revised := "Another private note after a lost response"
	saved, retryID, message, err = s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, nil, &revised, token, rx, []EPrescriptionItem{item, item})
	if err != nil || retryID != "" || message != nil || saved.PrivateNote != revised {
		t.Fatalf("replay lost the further note edit: %q %q %+v %v", saved.PrivateNote, retryID, message, err)
	}
	saved, _, _, err = s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, nil, &note, token, rx, []EPrescriptionItem{item, item})
	if err != nil || saved.PrivateNote != revised {
		t.Fatalf("stale replay overwrote the newer note: %q %v", saved.PrivateNote, err)
	}
	medications, err := s.ListMedications(ctx, patientID, 10)
	if err != nil || len(medications) != 2 {
		t.Fatalf("two intentional rows, no leaked or retried rows: %d %v", len(medications), err)
	}
	expectMessages(0)
	medID := medications[0].ID
	edit := item
	edit.MedicationID = &medID
	edit.Name = "Edited medicine"
	edit.KeepStock = true
	edit.CurrentStock = 0
	editIntent := mustUUID(t, db, ctx)
	if _, err := s.UpdatePatientDataConsent(ctx, PatientDataConsent{PatientID: patientID, ProfessionalID: professionalID}); err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, &summary, &note, editIntent, rx, []EPrescriptionItem{edit}); !errors.Is(err, ErrSessionMedicationAccess) {
		t.Fatalf("missing consent was accepted: %v", err)
	}
	if _, err := s.UpdatePatientDataConsent(ctx, PatientDataConsent{PatientID: patientID, ProfessionalID: professionalID, ShareMedications: true}); err != nil {
		t.Fatal(err)
	}
	missingID := mustUUID(t, db, ctx)
	missing := edit
	missing.MedicationID = &missingID
	if _, _, _, err := s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, &summary, &note, editIntent, rx, []EPrescriptionItem{edit, missing}); !errors.Is(err, ErrMedicationNotFound) {
		t.Fatalf("invalid second edit: %v", err)
	}
	checkMedication := func(name string) {
		t.Helper()
		var savedName string
		var stock int
		if err := db.QueryRowContext(ctx, "SELECT name,current_stock FROM medications WHERE id=$1", medID).Scan(&savedName, &stock); err != nil || savedName != name || stock != 10 {
			t.Fatalf("medicine: name=%q stock=%d err=%v", savedName, stock, err)
		}
	}
	checkMedication(item.Name)
	expectMessages(0)
	if _, _, message, err := s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, nil, &note, editIntent, rx, []EPrescriptionItem{edit}); err != nil || message != nil {
		t.Fatalf("private save with medicine edit: message=%+v err=%v", message, err)
	}
	checkMedication(edit.Name)
	expectMessages(0)

	saveSummary := func(value string, wantBroadcast bool) {
		t.Helper()
		_, _, message, err := s.SaveCareSessionNotes(ctx, sessionID, professionalID, nil, &value, &note, "", EPrescription{}, nil)
		if err != nil || (message != nil) != wantBroadcast {
			t.Fatalf("summary %q: message=%+v err=%v", value, message, err)
		}
	}
	expectSummary := func(message ChatMessage) {
		t.Helper()
		var metadata map[string]any
		if err := json.Unmarshal(message.Metadata, &metadata); err != nil {
			t.Fatal(err)
		}
		if message.Kind != "session_summary" || message.Text != "Catatan Sesi Konseling" ||
			message.SenderID != professionalID || metadata["session_id"] != sessionID ||
			metadata["published_note"] != true || len(metadata) != 2 {
			t.Fatalf("unexpected summary message: %+v metadata=%v", message, metadata)
		}
	}
	saveSummary("", false)
	expectMessages(0)
	saveSummary(summary, true)
	first := expectMessages(1)[0]
	expectSummary(first)
	saveSummary("Updated summary", false)
	var before, after time.Time
	if err := db.QueryRowContext(ctx, "SELECT updated_at FROM care_sessions WHERE id=$1", sessionID).Scan(&before); err != nil {
		t.Fatal(err)
	}
	saveSummary("Updated summary", false)
	if err := db.QueryRowContext(ctx, "SELECT updated_at FROM care_sessions WHERE id=$1", sessionID).Scan(&after); err != nil || !after.Equal(before) {
		t.Fatalf("no-op rewrote the session: before=%s after=%s err=%v", before, after, err)
	}
	updated := expectMessages(1)[0]
	expectSummary(updated)
	if updated.ID != first.ID || !updated.CreatedAt.Equal(first.CreatedAt) {
		t.Fatalf("summary update moved the existing chat message")
	}
	saveSummary("", false)
	expectSummary(expectMessages(1)[0])
	if _, _, err := s.DeleteOwnChatMessage(ctx, first.ID, professionalID, "professional"); err != nil {
		t.Fatal(err)
	}
	saveSummary(summary, false)
	expectMessages(0)
}
