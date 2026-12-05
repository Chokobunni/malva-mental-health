package store

import (
	"testing"
	"time"

	"malva/backend/internal/clock"
)

func TestPatientRescheduleCutoffIncludesExactly24Hours(t *testing.T) {
	at := time.Date(2026, 12, 2, 15, 0, 0, 0, clock.Location())
	if !patientRescheduleAllowed(at.Add(-24*time.Hour), at) {
		t.Fatal("exactly 24 hours must be allowed")
	}
	if patientRescheduleAllowed(at.Add(-24*time.Hour+time.Second), at) {
		t.Fatal("less than 24 hours must be locked")
	}
}

func TestPatientRescheduleEligibilityCanDisable24HourCutoffForTesting(t *testing.T) {
	now := time.Date(2026, 12, 2, 15, 0, 0, 0, clock.Location())
	session := CareSession{
		Status:                     "scheduled",
		ScheduledAt:                now.Add(time.Hour),
		PatientRescheduleRemaining: 1,
	}
	if err := (&Store{}).patientRescheduleEligibility(session, now); err == nil {
		t.Fatal("normal mode should keep the 24-hour cutoff")
	}
	store := &Store{patientRescheduleCutoffDisabled: true}
	if err := store.patientRescheduleEligibility(session, now); err != nil {
		t.Fatalf("testing mode should bypass the 24-hour cutoff: %v", err)
	}
}

func TestPatientRescheduleTargetCanDisableTwoHourLeadTimeForTesting(t *testing.T) {
	now := time.Date(2026, 12, 2, 15, 0, 0, 0, clock.Location())
	soon := now.Add(time.Hour)
	if patientRescheduleTargetAllowed(now, soon, true, false) {
		t.Fatal("normal mode should keep the two-hour target lead time")
	}
	if !patientRescheduleTargetAllowed(now, soon, true, true) {
		t.Fatal("testing mode should allow a same-day reschedule target")
	}
}

func TestOfferDeadlineUsesEarliestStart(t *testing.T) {
	at := time.Date(2026, 12, 2, 9, 0, 0, 0, clock.Location())
	for _, tc := range []struct {
		old, proposed, want time.Duration
		reason              string
	}{
		{48 * time.Hour, 72 * time.Hour, 24 * time.Hour, "response_window"},
		{time.Hour, 2 * time.Hour, time.Hour, "original_started"},
		{2 * time.Hour, time.Hour, time.Hour, "proposed_started"},
	} {
		got, reason := offerDeadline(at, at.Add(tc.old), at.Add(tc.proposed))
		if !got.Equal(at.Add(tc.want)) || reason != tc.reason {
			t.Fatalf("deadline=%s reason=%s, want %s %s", got, reason, at.Add(tc.want), tc.reason)
		}
	}
}
