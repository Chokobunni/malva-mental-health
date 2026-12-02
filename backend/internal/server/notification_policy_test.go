package server

import (
	"testing"
)

func TestPushAllowedConsultationNotices(t *testing.T) {
	cases := map[string][]string{
		"patient": {"chat_message", "session_summary", "session_cancelled_professional",
			"session_reminder", "session_rescheduled", "session_scheduled", "medication_added",
			"prescription_created", "health_record_updated", "package_activated", "payment_confirmed",
			"payment_deadline", "session_reschedule_offer", "session_reminder_day_before",
			"package_expiring", "session_review_available", "package_review_available"},
		"professional": {"chat_message", "session_rescheduled", "session_reschedule_offer_updated",
			"session_cancelled_patient", "session_reschedule_offer_cancelled", "session_reminder",
			"session_scheduled", "session_rescheduled_by_patient", "session_earning_credited",
			"session_reminder_day_before", "patient_consultation_message"},
	}
	for role, kinds := range cases {
		for _, kind := range kinds {
			if !pushAllowed(role, kind) {
				t.Errorf("%s must receive %s", role, kind)
			}
		}
	}
	for _, kind := range []string{"therapy_shared", "medication_reminder", "screening_reviewed", "session_meet_ready", "goal_reminder"} {
		for role := range cases {
			if pushAllowed(role, kind) {
				t.Errorf("%s must not receive %s via FCM", role, kind)
			}
		}
	}
}

// TestPushAllowedRoleTakDikenalTidakPush: role kosong/asing -> aman (tidak push).
func TestPushAllowedRoleTakDikenalTidakPush(t *testing.T) {
	for _, role := range []string{"", "admin", "unknown"} {
		if pushAllowed(role, "chat_message") {
			t.Errorf("role %q seharusnya tidak push", role)
		}
		if pushAllowed(role, "session_scheduled") {
			t.Errorf("role %q seharusnya tidak push", role)
		}
	}
}

// TestDigestBodyFormat memastikan teks digest terbaca natural & memuat jumlah.
func TestDigestBodyFormat(t *testing.T) {
	cases := []struct {
		kind  string
		count int
		name  string
		want  string
	}{
		{"screening_reviewed", 2, "Rina Prasetyo, M.Psi", "2 pembaruan screening dari Rina Prasetyo, M.Psi."},
		{"health_record_updated", 3, "Prof X", "3 pembaruan Profil Klinis dari Prof X."},
		{"professional_note_shared", 1, "Prof Y", "1 catatan baru dari Prof Y."},
		{"therapy_shared", 4, "Prof Z", "4 pembaruan terapi dari Prof Z."},
		// Kind tak dikenal -> fallback generik yang tetap memuat jumlah & nama.
		{"lain_lain", 5, "Prof W", "5 pembaruan dari Prof W."},
	}
	for _, c := range cases {
		if got := digestBody(c.kind, c.count, c.name); got != c.want {
			t.Errorf("digestBody(%q,%d,%q) = %q, mau %q", c.kind, c.count, c.name, got, c.want)
		}
	}
}

// TestSessionNotificationDeduped — jadwal/pengingat/link-siap/link-hilang/
// link-gagal hanya dibuat sekali per sesi. Pembatalan/reschedule & jenis lain
// TIDAK deduped.
func TestSessionNotificationDeduped(t *testing.T) {
	deduped := []string{
		"session_scheduled",
		"session_reminder",
		"session_meet_ready",
		"session_meet_missing",
		"session_meet_update_failed",
	}
	for _, kind := range deduped {
		if !sessionNotificationDeduped(kind) {
			t.Errorf("kind %q seharusnya deduped (sekali per sesi)", kind)
		}
	}
	notDeduped := []string{
		"session_rescheduled",
		"session_cancelled_patient",
		"session_cancelled_professional",
		"session_needs_reschedule",
		"crisis_alert",
		"screening_reviewed",
		"chat_message",
		"",
	}
	for _, kind := range notDeduped {
		if sessionNotificationDeduped(kind) {
			t.Errorf("kind %q TIDAK boleh deduped", kind)
		}
	}
}
