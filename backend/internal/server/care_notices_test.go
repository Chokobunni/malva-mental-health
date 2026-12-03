package server

import (
	"strings"
	"sync"
	"testing"
	"time"

	"malva/backend/internal/clock"
	"malva/backend/internal/store"
)

func TestCareNoticesUseCurrentScheduleQuotaReviewAndEarnings(t *testing.T) {
	ctx := t.Context()
	db, st := openOnboardingTestStore(t)
	f := newActivationFixture(t, db, st, nil)
	actual := clock.Now()
	now := time.Date(actual.Year(), actual.Month(), actual.Day(), 9, 1, 0, 0, clock.Location())
	tomorrow := notificationTomorrow(now).Add(time.Hour)
	exec := func(q string, args ...any) {
		t.Helper()
		if _, err := db.ExecContext(ctx, q, args...); err != nil {
			t.Fatal(err)
		}
	}
	addSession := func(status string, when time.Time) string {
		id := insertManualLinkSession(t, db, f.patient.ID, f.prof.ID, "chat", status, "")
		exec("UPDATE care_sessions SET scheduled_at=$2 WHERE id=$1", id, when)
		return id
	}
	upcoming := addSession("scheduled", tomorrow)
	addSession("cancelled_by_professional", tomorrow.Add(2*time.Hour))
	addSession("scheduled", tomorrow.AddDate(0, 0, 1))
	addSession("completed", actual.Add(-3*time.Hour))
	solo := addSession("scheduled", actual.Add(-2*time.Hour))
	addSession("no_show", actual.Add(-3*time.Hour))
	pkg, err := st.CreateCarePackage(ctx, store.CarePackage{
		PatientID: f.patient.ID, ProfessionalID: f.prof.ID, Status: "active",
		TotalSessions: 1, StartsAt: actual.Add(-24 * time.Hour), ExpiresAt: now.Add(24*time.Hour - 30*time.Second),
	})
	if err != nil {
		t.Fatal(err)
	}
	donePkg, err := st.CreateCarePackage(ctx, store.CarePackage{
		PatientID: f.patient.ID, ProfessionalID: f.prof.ID, Status: "completed",
		TotalSessions: 1, StartsAt: actual.Add(-24 * time.Hour), ExpiresAt: now.Add(24*time.Hour - 30*time.Second),
	})
	if err != nil {
		t.Fatal(err)
	}
	sessionInPackage := addSession("scheduled", actual.Add(-4*time.Hour))
	exec("UPDATE care_sessions SET package_id=$2 WHERE id=$1", sessionInPackage, donePkg.ID)
	booking, _ := f.paidBooking(t, "quick_consult", "chat")
	exec("UPDATE care_sessions SET booking_id=$2,patient_attendance='attended',professional_attendance='attended' WHERE id=$1", solo, booking.ID)
	exec("UPDATE care_sessions SET patient_attendance='attended',professional_attendance='attended' WHERE id=$1", sessionInPackage)
	if err := f.srv.runCareNotices(ctx, now.Add(-time.Hour)); err != nil {
		t.Fatal(err)
	}
	if rows := noticeRowsByType(t, st, f.patient.ID); len(rows) != 0 {
		t.Fatalf("no delivery before trigger: %v", rows)
	}
	for _, id := range []string{solo, sessionInPackage} {
		for range 2 {
			if _, err := f.srv.store.UpdateCareSessionStatus(ctx, id, "completed", "", f.prof.ID); err != nil {
				t.Fatal(err)
			}
		}
	}
	var parallel sync.WaitGroup
	for range 4 {
		parallel.Go(func() {
			if err := f.srv.runCareNotices(ctx, now); err != nil {
				t.Error(err)
			}
		})
	}
	parallel.Wait()
	patient := noticeRowsByType(t, st, f.patient.ID)
	pro := noticeRowsByType(t, st, f.prof.ID)
	for _, kind := range []string{"session_reminder_day_before", "package_expiring", "session_review_available", "package_review_available"} {
		if len(patient[kind]) != 1 {
			t.Fatalf("patient %s notices = %d", kind, len(patient[kind]))
		}
	}
	for _, kind := range []string{"session_reminder_day_before", "session_earning_credited"} {
		if len(pro[kind]) != 1 {
			t.Fatalf("professional %s notices = %d", kind, len(pro[kind]))
		}
	}
	if patient["session_reminder_day_before"][0].Data["session_id"] != upcoming ||
		!strings.Contains(patient["session_reminder_day_before"][0].Body, f.prof.DisplayName) ||
		!strings.Contains(pro["session_reminder_day_before"][0].Body, f.patient.DisplayName) ||
		patient["package_expiring"][0].Data["package_id"] != pkg.ID {
		t.Fatal("care notices did not use current sessions, correct counterpart or available package")
	}
}

func noticeRowsByType(t *testing.T, st *store.Store, user string) map[string][]store.Notification {
	t.Helper()
	rows, err := st.ListNotifications(t.Context(), user, 50)
	if err != nil {
		t.Fatal(err)
	}
	out := make(map[string][]store.Notification)
	for _, row := range rows {
		out[row.Type] = append(out[row.Type], row)
	}
	return out
}

func TestProfessionalConsultationNoticeBeforeSessionAndRetry(t *testing.T) {
	ctx := t.Context()
	db, st := openOnboardingTestStore(t)
	f := newActivationFixture(t, db, st, nil)
	message, err := st.CreateChatMessage(ctx, store.ChatMessage{
		ID: generateChatMessageID(), PatientID: f.patient.ID, ProfessionalID: f.prof.ID,
		SenderID: f.patient.ID, SenderName: f.patient.DisplayName, Kind: "text",
		Text: "Sampai besok. https://meet.google.com/test",
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := db.Exec("DELETE FROM chat_messages WHERE id=$1", message.ID); err != nil {
			t.Error(err)
		}
	})
	check := func(want int, bodies ...string) {
		t.Helper()
		var count int
		var titleMatches bool
		if err := db.QueryRow(`SELECT COUNT(*), COALESCE(bool_and(n.title=$2), true)
			FROM notifications n JOIN notification_outbox o ON o.notification_id=n.id
			WHERE n.user_id=$1 AND n.type='patient_consultation_message'`, f.prof.ID, f.patient.DisplayName).Scan(&count, &titleMatches); err != nil || count != want || !titleMatches {
			t.Fatalf("chat outbox count=%d want=%d titleMatches=%v err=%v", count, want, titleMatches, err)
		}
		rows, err := db.Query(`SELECT n.body FROM notifications n JOIN notification_outbox o ON o.notification_id=n.id
			WHERE n.user_id=$1 AND n.type='patient_consultation_message'`, f.prof.ID)
		if err != nil {
			t.Fatal(err)
		}
		defer func() {
			if err := rows.Close(); err != nil {
				t.Error(err)
			}
		}()
		expected := make(map[string]bool, len(bodies))
		for _, body := range bodies {
			expected[body] = true
		}
		for rows.Next() {
			var body string
			if err := rows.Scan(&body); err != nil {
				t.Fatal(err)
			}
			if !expected[body] {
				t.Fatalf("chat push body=%q tidak cocok dengan isi chat", body)
			}
		}
		if err := rows.Err(); err != nil {
			t.Fatal(err)
		}
	}
	f.srv.notifyChatMessage(ctx, message, f.prof.ID, store.ChatAccess{})
	check(0)
	tomorrow := notificationTomorrow(clock.Now())
	for range 2 {
		f.srv.notifyChatMessage(ctx, message, f.prof.ID, store.ChatAccess{NextSession: &tomorrow})
	}
	check(1, "Sampai besok.")
	next := message
	next.ID = generateChatMessageID()
	next.Text = strings.Repeat("x", 130)
	f.srv.notifyChatMessage(ctx, next, f.prof.ID, store.ChatAccess{NextSession: &tomorrow})
	check(2, "Sampai besok.", next.Text[:120])
	if len(noticeRowsByType(t, st, f.prof.ID)["patient_consultation_message"]) != 0 {
		t.Fatal("chat push appeared in history")
	}
}
