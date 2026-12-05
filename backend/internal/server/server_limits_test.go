package server

import (
	"log/slog"
	"testing"

	"malva/backend/internal/auth"
	"malva/backend/internal/config"
)

func TestNewUsesConfiguredTrafficLimits(t *testing.T) {
	srv := New(config.Config{
		RateLimitRequestsPerMinute: 200,
		MaxLoginAttempts:           20,
		LockoutDuration:            1,
	}, auth.NewManager("12345678901234567890123456789012"), nil, nil, slog.Default())

	if srv.limits.limit != 200 {
		t.Fatalf("rate limit = %d, want 200", srv.limits.limit)
	}
	for i := 0; i < 19; i++ {
		srv.lockout.RecordFailure("tester")
	}
	if remaining := srv.lockout.RemainingAttempts("tester"); remaining != 1 {
		t.Fatalf("remaining login attempts = %d, want 1", remaining)
	}
	srv.lockout.RecordFailure("tester")
	if !srv.lockout.IsLocked("tester") {
		t.Fatal("20th failure should activate the configured lockout")
	}
}
