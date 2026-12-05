package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"malva/backend/internal/auth"
	"malva/backend/internal/clock"
	"malva/backend/internal/config"
)

func TestPatientBookingLeadTime(t *testing.T) {
	now := time.Date(2026, 11, 28, 10, 0, 0, 0, wibLoc)
	for _, tc := range []struct {
		name  string
		start time.Time
		want  bool
	}{
		{"past", now.Add(-time.Minute), false},
		{"inside two hours", now.Add(2*time.Hour - time.Nanosecond), false},
		{"exactly two hours", now.Add(2 * time.Hour), true},
		{"same day later", now.Add(3 * time.Hour), true},
		{"tomorrow", now.AddDate(0, 0, 1), true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := patientBookingStartAllowed(tc.start, now); got != tc.want {
				t.Fatalf("allowed=%v want=%v", got, tc.want)
			}
		})
	}
}

func TestPatientBookingLeadTimeCanBeDisabledForTesting(t *testing.T) {
	now := time.Date(2026, 11, 28, 10, 0, 0, 0, wibLoc)
	if bookingLeadTimeAllowed(now.Add(90*time.Minute), now, false) {
		t.Fatal("normal mode should reject a slot inside two hours")
	}
	if !bookingLeadTimeAllowed(now.Add(90*time.Minute), now, true) {
		t.Fatal("testing mode should allow a slot inside two hours")
	}
}

func TestPatientBookingAvailabilityCanExposeNearTermSlotsInTesting(t *testing.T) {
	now := time.Date(2026, 11, 28, 10, 0, 0, 0, wibLoc)
	soon := now.Add(90 * time.Minute)
	if patientBookingSlotAvailable(soon, now, false) {
		t.Fatal("normal availability should hide a slot inside two hours")
	}
	if !patientBookingSlotAvailable(soon, now, true) {
		t.Fatal("testing availability should expose a future slot inside two hours")
	}
	if patientBookingSlotAvailable(now.Add(-time.Minute), now, true) {
		t.Fatal("testing availability must still hide slots in the past")
	}
}

func TestAvailabilityEndpointsHonorBookingLeadTimeOverride(t *testing.T) {
	db, st := openOnboardingTestStore(t)
	prof := createIdentityTestUser(t, db, st, "professional", nil)
	now := clock.Now().In(wibLoc).Truncate(time.Minute)
	target := now.Add(90 * time.Minute)
	target = time.Date(target.Year(), target.Month(), target.Day(), target.Hour(), 0, 0, 0, wibLoc)
	if !target.After(now) {
		target = target.Add(time.Hour)
	}
	if _, err := db.Exec(`INSERT INTO professional_schedules
		(professional_id,service_category,day_of_week,start_time,end_time,slot_duration_minutes,is_active)
		VALUES($1,'quick_chat',$2,$3,$4,60,true)`, prof.ID, int(target.Weekday()), target.Format("15:04"), target.Add(time.Hour).Format("15:04")); err != nil {
		t.Fatal(err)
	}

	callSlots := func(disabled bool) bool {
		srv := &Server{cfg: config.Config{DisableBookingLeadTime: disabled}, store: st}
		req := httptest.NewRequest(http.MethodGet, "/?service_category=quick_chat&date="+target.Format("2006-01-02"), nil)
		req.SetPathValue("user_id", prof.ID)
		rec := httptest.NewRecorder()
		srv.getDoctorAvailableSlots(rec, req, auth.Claims{})
		if rec.Code != http.StatusOK {
			t.Fatalf("slots status=%d body=%s", rec.Code, rec.Body.String())
		}
		var body struct {
			Slots []struct {
				Time      string `json:"time"`
				Available bool   `json:"available"`
			} `json:"slots"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
			t.Fatal(err)
		}
		for _, slot := range body.Slots {
			if slot.Time == target.Format("15:04") {
				return slot.Available
			}
		}
		t.Fatalf("target slot %s missing: %s", target.Format("15:04"), rec.Body.String())
		return false
	}
	if callSlots(false) {
		t.Fatal("normal slots endpoint exposed a near-term slot")
	}
	if !callSlots(true) {
		t.Fatal("testing slots endpoint hid a near-term slot")
	}

	callAvailability := func(disabled bool) int {
		srv := &Server{cfg: config.Config{DisableBookingLeadTime: disabled}, store: st}
		req := httptest.NewRequest(http.MethodGet, "/?service_category=quick_chat", nil)
		req.SetPathValue("user_id", prof.ID)
		rec := httptest.NewRecorder()
		srv.getDoctorAvailability(rec, req, auth.Claims{})
		if rec.Code != http.StatusOK {
			t.Fatalf("availability status=%d body=%s", rec.Code, rec.Body.String())
		}
		var body struct {
			Days []struct {
				Date string `json:"date"`
				Free int    `json:"free_slots"`
			} `json:"days"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
			t.Fatal(err)
		}
		for _, day := range body.Days {
			if day.Date == target.Format("2006-01-02") {
				return day.Free
			}
		}
		t.Fatalf("target date missing: %s", rec.Body.String())
		return 0
	}
	if got := callAvailability(false); got != 0 {
		t.Fatalf("normal availability exposed %d near-term slots", got)
	}
	if got := callAvailability(true); got == 0 {
		t.Fatal("testing availability hid all near-term slots")
	}
}

func TestAvailabilityMatchesTwoHourSlotsAcrossServices(t *testing.T) {
	db, st := openOnboardingTestStore(t)
	prof := createIdentityTestUser(t, db, st, "professional", nil)
	for _, category := range []string{"quick_chat", "quick_video", "package"} {
		for weekday := 0; weekday < 7; weekday++ {
			if _, err := db.ExecContext(context.Background(), `INSERT INTO professional_schedules
			(professional_id, service_category, day_of_week, start_time, end_time, slot_duration_minutes, is_active)
			VALUES ($1,$2,$3,'00:00','23:00',60,true)`, prof.ID, category, weekday); err != nil {
				t.Fatal(err)
			}
		}
	}
	srv := &Server{store: st}
	for _, category := range []string{"quick_chat", "quick_video", "package"} {
		t.Run(category, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "/?service_category="+category, nil)
			req.SetPathValue("user_id", prof.ID)
			rr := httptest.NewRecorder()
			srv.getDoctorAvailability(rr, req, auth.Claims{})
			if rr.Code != 200 || rr.Header().Get("Cache-Control") != "private, no-store" {
				t.Fatalf("availability: %d %s", rr.Code, rr.Body.String())
			}
			var availability struct {
				Days []struct {
					Date string `json:"date"`
					Free int    `json:"free_slots"`
				} `json:"days"`
			}
			if err := json.Unmarshal(rr.Body.Bytes(), &availability); err != nil {
				t.Fatal(err)
			}
			for _, day := range availability.Days[:2] {
				req := httptest.NewRequest(http.MethodGet, "/?service_category="+category+"&date="+day.Date, nil)
				req.SetPathValue("user_id", prof.ID)
				rr := httptest.NewRecorder()
				before := clock.Now()
				srv.getDoctorAvailableSlots(rr, req, auth.Claims{})
				if rr.Code != 200 || rr.Header().Get("Cache-Control") != "private, no-store" {
					t.Fatalf("slots: %d %s", rr.Code, rr.Body.String())
				}
				var response struct {
					Slots []struct {
						Time      string `json:"time"`
						Available bool   `json:"available"`
					} `json:"slots"`
				}
				if err := json.Unmarshal(rr.Body.Bytes(), &response); err != nil {
					t.Fatal(err)
				}
				free := 0
				for _, slot := range response.Slots {
					at, err := time.ParseInLocation("2006-01-02 15:04", day.Date+" "+slot.Time, wibLoc)
					if err != nil {
						t.Fatal(err)
					}
					if slot.Available {
						free++
						if !patientBookingStartAllowed(at, before) {
							t.Fatalf("too-soon slot %s", slot.Time)
						}
						if err := srv.validateSlotFor(context.Background(), prof.ID, category, at, 60, true); err != nil {
							t.Fatalf("advertised slot rejected: %v", err)
						}
					}
				}
				if free != day.Free {
					t.Fatalf("%s slots=%d availability=%d", day.Date, free, day.Free)
				}
			}
			tooSoon := clock.Now().Add(119 * time.Minute)
			if err := srv.validateSlotFor(context.Background(), prof.ID, category, tooSoon, 60, true); err == nil || err.Error() != "booking minimal 2 jam sebelum sesi" {
				t.Fatalf("short lead time accepted: %v", err)
			}
		})
	}
}
