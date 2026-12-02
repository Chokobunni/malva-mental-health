package server

import (
	"context"
	"net/http"
	"time"

	"malva/backend/internal/clock"
	"malva/backend/internal/store"
)

func notificationTimestamp(at time.Time) string {
	return at.In(clock.Location()).Format(time.RFC3339)
}

func notificationTomorrow(now time.Time) time.Time {
	now = now.In(clock.Location())
	return time.Date(now.Year(), now.Month(), now.Day()+1, 0, 0, 0, 0, clock.Location())
}

func (s *Server) RunCareNotices(ctx context.Context) error {
	return s.runCareNotices(ctx, clock.Now())
}

func (s *Server) runCareNotices(ctx context.Context, now time.Time) error {
	now = now.In(clock.Location())
	tomorrow := notificationTomorrow(now)
	startReminder := time.Date(now.Year(), now.Month(), now.Day(), 9, 0, 0, 0, clock.Location())
	const deliveryWindow = 2 * time.Minute
	remindTomorrow := !now.Before(startReminder) && now.Before(startReminder.Add(deliveryWindow))
	notices, err := s.store.ListDueCareNotices(ctx, now, tomorrow, tomorrow.AddDate(0, 0, 1), now.Add(24*time.Hour-deliveryWindow), remindTomorrow)
	if err != nil {
		return err
	}
	for _, event := range notices {
		if err := ctx.Err(); err != nil {
			return err
		}
		s.emitCareNotice(ctx, event)
	}
	return nil
}

func (s *Server) emitCareNotice(ctx context.Context, event store.CareNotice) {
	data := map[string]string{
		"patient_id": event.PatientID, "professional_id": event.ProfessionalID,
		"event_key": event.EntityID,
	}
	switch event.Kind {
	case "session_reminder_day_before":
		data["session_id"] = event.EntityID
		data["scheduled_at"] = notificationTimestamp(event.ScheduledAt)
		s.notifyUser(ctx, event.PatientID, event.Kind, "", "", data)
		s.notifyUser(ctx, event.ProfessionalID, event.Kind, "", "", data)
	case "package_expiring":
		data["package_id"] = event.EntityID
		data["expires_at"] = notificationTimestamp(event.ExpiresAt)
		s.notifyUser(ctx, event.PatientID, event.Kind, "", "", data)
	case "session_finalized":
		earned, err := s.store.SessionHasCreditedEarning(ctx, event.EntityID, event.ProfessionalID)
		if err != nil {
			s.logger.Warn("gagal memeriksa honorarium sesi", "error", err)
		}
		if earned {
			data["session_id"] = event.EntityID
			data["scheduled_at"] = notificationTimestamp(event.ScheduledAt)
			s.notifyUser(ctx, event.ProfessionalID, "session_earning_credited", "", "", data)
		}
		review, err := s.store.ReviewEntitlementsForFinalizedSession(ctx, event.PatientID, event.ProfessionalID, event.EntityID)
		if err != nil {
			s.logger.Warn("gagal memeriksa kelayakan ulasan", "error", err)
			return
		}
		for _, unit := range review {
			kind, entity := "session_review_available", unit.SessionID
			if unit.CarePackageID != "" {
				kind, entity = "package_review_available", unit.CarePackageID
			}
			s.notifyUser(ctx, event.PatientID, kind, "", "", map[string]string{
				"professional_id": event.ProfessionalID, "event_key": entity,
			})
		}
	}
}

func (s *Server) notifyPaymentConfirmed(r *http.Request, p store.Payment) {
	booking, err := s.store.GetBooking(r.Context(), p.BookingID)
	if err != nil || booking.Status != "paid" || p.Status != "paid" {
		return
	}
	slot, err := parseWIBDateTime(booking.BookingDate + "T" + booking.SlotTime)
	if err != nil {
		return
	}
	s.notifyPatient(r, booking.PatientID, "payment_confirmed", "", "", map[string]string{
		"professional_id": booking.ProfessionalID, "payment_id": p.ID,
		"event_key": p.ID, "scheduled_at": notificationTimestamp(slot),
	})
}
