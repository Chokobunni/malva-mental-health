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
