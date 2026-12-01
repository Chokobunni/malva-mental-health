package server

import (
	"bytes"
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"testing"
	"time"

	"malva/backend/internal/clock"
	"malva/backend/internal/store"
)

func TestPatientRescheduleIgnoresOwnOldIntervalButRejectsOtherSessions(t *testing.T) {
	f := newClinicalFixture(t)
	d := clock.Now().Add(96 * time.Hour)
	start := time.Date(d.Year(), d.Month(), d.Day(), 9, 0, 0, 0, clock.Location())
	if _, err := f.db.Exec(`UPDATE care_sessions SET scheduled_at=$2,duration_minutes=60 WHERE id=$1`, f.sessionID, start); err != nil {
		t.Fatal(err)
	}
	if err := f.st.UpsertSchedules(context.Background(), f.prof.ID, []store.ProfessionalSchedule{{DayOfWeek: int(start.Weekday()), StartTime: "09:30", EndTime: "15:00", SlotDurationMinutes: 60, IsActive: true}}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.st.CreateCareSession(context.Background(), store.CareSession{PatientID: f.patient.ID, ProfessionalID: f.prof.ID, SessionType: "chat", ScheduledAt: start.Add(105 * time.Minute), DurationMinutes: 60}); err != nil {
		t.Fatal(err)
	}
	prefix := "/v1/care-sessions/" + f.sessionID
	reschedule := func(role, user string, at time.Time) (int, []byte) {
		out := f.call(t, "POST", prefix+"/reschedule", role, user,
			map[string]any{"scheduled_at": at.Format(time.RFC3339), "expected_scheduled_at": start.Format(time.RFC3339)})
		return out.Code, out.Body.Bytes()
	}
	moved := start.Add(30 * time.Minute)
	if code, body := reschedule("professional", f.prof.ID, moved); code != http.StatusForbidden {
		t.Fatalf("professional could move a session directly: %d %s", code, body)
	}
	if code, body := reschedule("patient", f.patient.ID, start.Add(time.Hour)); code != http.StatusBadRequest {
		t.Fatalf("nonregular start accepted: %d %s", code, body)
	}
	if code, body := reschedule("patient", f.patient.ID, start.Add(90*time.Minute)); code != http.StatusConflict {
		t.Fatalf("another session overlap accepted: %d %s", code, body)
	}
	slots := f.call(t, "GET", prefix+"/reschedule-slots?date="+start.Format("2006-01-02"), "patient", f.patient.ID, nil)
	var slotsResult struct {
		Slots []struct {
			Time      string `json:"time"`
			Available bool   `json:"available"`
		} `json:"slots"`
	}
	if slots.Code != http.StatusOK || json.Unmarshal(slots.Body.Bytes(), &slotsResult) != nil {
		t.Fatalf("slots request failed: %d %s", slots.Code, slots.Body)
	}
	found := false
	for _, slot := range slotsResult.Slots {
		if slot.Time == "09:30" && slot.Available {
			found = true
		}
		if slot.Time == "10:30" && slot.Available {
			t.Fatalf("conflicting 10:30 slot returned: %s", slots.Body)
		}
	}
	if !found {
		t.Fatalf("overlap with own old slot hid 09:30: %s", slots.Body)
	}
	code, body := reschedule("patient", f.patient.ID, moved)
	if code != http.StatusOK {
		t.Fatalf("self overlap blocked: %d %s", code, body)
	}
	var response struct {
		Session store.CareSession `json:"session"`
	}
	if err := json.Unmarshal(body, &response); err != nil || !response.Session.ScheduledAt.Equal(moved) {
		t.Fatalf("did not move: %s, %v", body, err)
	}
}

func TestProfessionalOffersRequirePatientResponse(t *testing.T) {
	for _, status := range []string{"accepted", "rejected", "slot_taken", "expired"} {
		t.Run(status, func(t *testing.T) {
			testProfessionalOfferResponse(t, status)
		})
	}
}

func testProfessionalOfferResponse(t *testing.T, status string) {
	t.Helper()
	f := newClinicalFixture(t)
	var logs bytes.Buffer
	f.srv.logger = slog.New(slog.NewTextHandler(&logs, nil))
	start := clock.Now().Add(72 * time.Hour).Truncate(time.Minute)
	if _, err := f.db.Exec(`UPDATE care_sessions SET scheduled_at=$2,duration_minutes=60 WHERE id=$1`, f.sessionID, start); err != nil {
		t.Fatal(err)
	}
	prefix := "/v1/care-sessions/" + f.sessionID + "/reschedule-offers"
	proposed := start.Add(90 * time.Minute)
	body := map[string]any{"scheduled_at": proposed.Format(time.RFC3339), "note": "Bisakah kita menjadwalkan ulang sesi konsultasi?"}
	if got := f.call(t, "POST", prefix, "patient", f.patient.ID, body); got.Code != http.StatusForbidden {
		t.Fatalf("patient created offer: %d %s", got.Code, got.Body)
	}
	created := f.call(t, "POST", prefix, "professional", f.prof.ID, body)
	var result struct {
		Session struct {
			ScheduledAt      time.Time `json:"scheduled_at"`
			PatientRemaining int       `json:"patient_reschedule_remaining"`
			Offer            struct {
				ID     string `json:"id"`
				Status string `json:"status"`
			} `json:"reschedule_offer"`
		} `json:"session"`
	}
	if created.Code != http.StatusOK ||
		json.Unmarshal(created.Body.Bytes(), &result) != nil ||
		!result.Session.ScheduledAt.Equal(start) ||
		result.Session.Offer.ID == "" ||
		result.Session.Offer.Status != "pending" {
		t.Fatalf("pending offer: %d %s %s", created.Code, created.Body, logs.String())
	}
	path := prefix + "/" + result.Session.Offer.ID
	respond := map[string]string{"action": "accept"}
	if got := f.call(t, "PATCH", path, "professional", f.prof.ID, respond); got.Code != http.StatusForbidden {
		t.Fatalf("professional accepted offer: %d %s", got.Code, got.Body)
	}
	if got := f.call(t, "PATCH", path, "patient", f.patient.ID, map[string]string{"action": "withdraw"}); got.Code != http.StatusForbidden {
		t.Fatalf("patient withdrew offer: %d %s", got.Code, got.Body)
	}
	wantSchedule := start
	switch status {
	case "accepted":
		wantSchedule = proposed
	case "rejected":
		respond["action"] = "reject"
	case "slot_taken":
		_, err := f.st.CreateCareSession(context.Background(), store.CareSession{
			PatientID: f.patient.ID, ProfessionalID: f.prof.ID, SessionType: "chat",
			ScheduledAt: proposed, DurationMinutes: 60,
		})
		if err != nil {
			t.Fatal(err)
		}
	case "expired":
		_, err := f.db.Exec(`UPDATE care_reschedule_offers SET expires_at=$2 WHERE id=$1`,
			result.Session.Offer.ID, clock.Now().Add(-time.Minute))
		if err != nil {
			t.Fatal(err)
		}
	}
	resolved := f.call(t, "PATCH", path, "patient", f.patient.ID, respond)
	if resolved.Code != http.StatusOK ||
		json.Unmarshal(resolved.Body.Bytes(), &result) != nil ||
		!result.Session.ScheduledAt.Equal(wantSchedule) ||
		result.Session.PatientRemaining != 1 ||
		result.Session.Offer.Status != status {
		t.Fatalf("resolved offer: %d %s %s", resolved.Code, resolved.Body, logs.String())
	}
	var cards int
	if err := f.db.QueryRow(`SELECT count(*) FROM chat_messages WHERE patient_id=$1 AND professional_id=$2 AND kind='session_reschedule_offer'`, f.patient.ID, f.prof.ID).Scan(&cards); err != nil || cards != 2 {
		t.Fatalf("expected pending and terminal chat cards, got %d: %v", cards, err)
	}
	if status == "accepted" || status == "rejected" {
		cancelPath := "/v1/care-sessions/" + f.sessionID + "?expected_offer_id=" + result.Session.Offer.ID
		cancel := f.call(t, "PATCH", cancelPath, "professional", f.prof.ID, map[string]string{
			"status": "cancelled_by_professional", "cancel_reason": "Berhalangan pada jadwal semula.",
		})
		wantCode, wantStatus := http.StatusConflict, "scheduled"
		if status == "rejected" {
			wantCode, wantStatus = http.StatusOK, "cancelled_by_professional"
		}
		if cancel.Code != wantCode {
			t.Fatalf("cancel after %s: got %d, want %d: %s", status, cancel.Code, wantCode, cancel.Body)
		}
		saved, err := f.st.GetCareSession(context.Background(), f.sessionID)
		if err != nil || saved.Status != wantStatus || !saved.ScheduledAt.Equal(wantSchedule) {
			t.Fatalf("schedule after cancellation attempt: %+v, %v", saved, err)
		}
	}
}

func TestExpiredRescheduleWithKnownUnavailabilityProtectsPatientCredit(t *testing.T) {
	f := newClinicalFixture(t)
	ctx := context.Background()
	start := clock.Now().Add(3 * time.Hour).Truncate(time.Minute)
	var packageID string
	if err := f.db.QueryRow(`INSERT INTO care_packages(patient_id,professional_id,price,status,expires_at)
		VALUES($1,$2,600000,'active',$3) RETURNING id`, f.patient.ID, f.prof.ID,
		clock.Now().AddDate(0, 0, 42)).Scan(&packageID); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = f.db.Exec(`DELETE FROM care_refunds WHERE session_id=$1`, f.sessionID) })
	if _, err := f.db.Exec(`UPDATE care_sessions SET scheduled_at=$2,original_scheduled_at=$2,package_id=$3 WHERE id=$1`,
		f.sessionID, start, packageID); err != nil {
		t.Fatal(err)
	}
	change, err := f.st.CreateCareRescheduleOffer(ctx, f.sessionID, start.Add(-time.Hour), "Saya berhalangan.", true)
	if err != nil {
		t.Fatal(err)
	}
	offer := change.Session.RescheduleOffer
	if !offer.ExpiresAt.Equal(start.Add(-time.Hour)) || offer.ExpiryReason != "proposed_started" {
		t.Fatalf("offer deadline should follow proposed start: %+v", offer)
	}
	if _, err := f.db.Exec(`UPDATE care_reschedule_offers SET expires_at=$2 WHERE id=$1`, offer.ID, clock.Now().Add(-time.Minute)); err != nil {
		t.Fatal(err)
	}
	change, err = f.st.ResolveCareRescheduleOffer(ctx, f.sessionID, offer.ID, "keep_original")
	if err != nil || !change.Cancelled || change.Session.Status != "cancelled_by_professional" ||
		change.Session.RescheduleOffer.Status != "expired" || len(change.Messages) != 2 {
		t.Fatalf("expired offer bypassed protection: %+v %v", change, err)
	}
	pkg, err := f.st.GetCarePackage(ctx, packageID)
	if err != nil || pkg.Remaining != pkg.TotalSessions || pkg.ReservedSessions != 0 {
		t.Fatalf("package credit was not returned: %+v %v", pkg, err)
	}
	var credit int
	if err := f.db.QueryRow(`SELECT count(*) FROM care_refunds WHERE session_id=$1 AND kind='credit' AND status='recorded'`,
		f.sessionID).Scan(&credit); err != nil || credit != 1 {
		t.Fatalf("wanted one protected credit entry, got %d: %v", credit, err)
	}
}

func TestReschedulePackageReplacementMustEndWithinActiveWindow(t *testing.T) {
	f := newClinicalFixture(t)
	ctx := context.Background()
	start := clock.Now().AddDate(0, 0, 3).Truncate(time.Minute)
	expires := start.AddDate(0, 0, 2)
	var packageID string
	if err := f.db.QueryRow(`INSERT INTO care_packages(patient_id,professional_id,price,status,expires_at)
		VALUES($1,$2,600000,'active',$3) RETURNING id`, f.patient.ID, f.prof.ID, expires).Scan(&packageID); err != nil {
		t.Fatal(err)
	}
	if _, err := f.db.Exec(`UPDATE care_sessions SET scheduled_at=$2,original_scheduled_at=$2,package_id=$3,duration_minutes=60 WHERE id=$1`,
		f.sessionID, start, packageID); err != nil {
		t.Fatal(err)
	}
	if _, err := f.st.CreateCareRescheduleOffer(ctx, f.sessionID, expires.Add(-59*time.Minute), "Usulan jadwal.", false); err == nil {
		t.Fatal("replacement duration exceeded package expiration")
	}
	if _, err := f.st.CreateCareRescheduleOffer(ctx, f.sessionID, expires.Add(-time.Hour), "Usulan jadwal.", false); err != nil {
		t.Fatalf("replacement may end exactly at expiration: %v", err)
	}
}
