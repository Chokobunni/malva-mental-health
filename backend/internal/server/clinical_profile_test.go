package server

import (
	"testing"
	"time"

	"malva/backend/internal/clock"
)

func TestClinicalProfileSharesCardLimitAcrossResources(t *testing.T) {
	f := newClinicalFixture(t)
	count := func(want int) {
		t.Helper()
		var actual int
		err := f.db.QueryRow(`SELECT count(*) FROM chat_messages WHERE patient_id=$1 AND kind='clinical_profile'`,
			f.patient.ID).Scan(&actual)
		if err != nil || actual != want {
			t.Fatalf("profile cards = %d, want %d, error %v", actual, want, err)
		}
	}
	diagnosis := map[string]string{"patient_id": f.patient.ID, "diagnosis_summary": "Test diagnosis"}
	medication := map[string]string{"patient_id": f.patient.ID, "name": "Test medication"}
	outcomes := make(chan int, 2)
	go func() {
		outcomes <- f.call(t, "PUT", "/v1/health-record?session_id="+f.sessionID, "professional", f.prof.ID, diagnosis).Code
	}()
	go func() {
		outcomes <- f.call(t, "POST", "/v1/medications?session_id="+f.sessionID, "professional", f.prof.ID, medication).Code
	}()
	for range 2 {
		if got := <-outcomes; got != 200 && got != 201 {
			t.Fatalf("concurrent save returned status %d", got)
		}
	}
	count(1)
	if _, err := f.db.Exec(`UPDATE care_sessions SET status='completed',scheduled_at=$2 WHERE id=$1`,
		f.sessionID, clock.Now().Add(-time.Hour)); err != nil {
		t.Fatal(err)
	}
	diagnosis["diagnosis_summary"] = "Latest diagnosis"
	if out := f.call(t, "PUT", "/v1/health-record?session_id="+f.sessionID, "professional", f.prof.ID, diagnosis); out.Code != 200 {
		t.Fatalf("completed session: %d %s", out.Code, out.Body)
	}
	count(1)
	var pkg string
	if err := f.db.QueryRow(`INSERT INTO care_packages(patient_id,professional_id,price,status,starts_at,expires_at,total_sessions)
		VALUES($1,$2,100000,'active',$3,$4,4) RETURNING id`,
		f.patient.ID, f.prof.ID, clock.Now().Add(-time.Hour), clock.Now().Add(time.Hour)).Scan(&pkg); err != nil {
		t.Fatal(err)
	}
	diagnosis["diagnosis_summary"] = "Between sessions"
	if out := f.call(t, "PUT", "/v1/health-record", "professional", f.prof.ID, diagnosis); out.Code != 200 {
		t.Fatalf("package save: %d %s", out.Code, out.Body)
	}
	count(1)
	if _, err := f.db.Exec(`UPDATE chat_messages SET created_at=$2 WHERE patient_id=$1`,
		f.patient.ID, clock.Now().Add(-24*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if out := f.call(t, "PUT", "/v1/health-record", "professional", f.prof.ID, diagnosis); out.Code != 200 {
		t.Fatalf("unchanged diagnosis: %d %s", out.Code, out.Body)
	}
	count(1)
	diagnosis["diagnosis_summary"] = "New package update"
	if out := f.call(t, "PUT", "/v1/health-record", "professional", f.prof.ID, diagnosis); out.Code != 200 {
		t.Fatalf("package update: %d %s", out.Code, out.Body)
	}
	count(2)
	if _, err := f.db.Exec(`UPDATE care_packages SET status='expired' WHERE id=$1`, pkg); err != nil {
		t.Fatal(err)
	}
	if out := f.call(t, "POST", "/v1/medications?session_id="+f.sessionID, "professional", f.prof.ID, medication); out.Code != 201 {
		t.Fatalf("last session window: %d %s", out.Code, out.Body)
	}
	count(2)
}
