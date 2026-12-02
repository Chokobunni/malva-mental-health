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
	f.srv.notifyChatMessage(ctx, message, f.prof.ID, store.ChatAccess{})
	if len(noticeRowsByType(t, st, f.prof.ID)["chat_message"]) != 0 {
		t.Fatal("no consultation context")
	}
	tomorrow := notificationTomorrow(clock.Now())
	for range 2 {
		f.srv.notifyChatMessage(ctx, message, f.prof.ID, store.ChatAccess{NextSession: &tomorrow})
	}
	burst := message
	burst.ID = generateChatMessageID()
	f.srv.notifyChatMessage(ctx, burst, f.prof.ID, store.ChatAccess{NextSession: &tomorrow})
	notices := noticeRowsByType(t, st, f.prof.ID)["chat_message"]
	if len(notices) != 1 {
		t.Fatalf("chat notices = %d", len(notices))
	}
	if notices[0].Title != "Pesan Baru dari "+f.patient.DisplayName ||
		strings.Contains(notices[0].Body, "meet.google.com") {
		t.Fatalf("unexpected notification: %q %q", notices[0].Title, notices[0].Body)
	}
	var pushed bool
	if err := db.QueryRow(`SELECT EXISTS(SELECT 1 FROM notification_outbox WHERE notification_id=$1)`, notices[0].ID).Scan(&pushed); err != nil || pushed {
		t.Fatalf("scheduled chat without an active session must stay in-app: queued=%v err=%v", pushed, err)
	}
}
