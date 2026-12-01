package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"malva/backend/internal/auth"
)

func TestMoodPatchRejectsMissingOrNullMetrics(t *testing.T) {
	for name, body := range map[string]string{
		"missing metrics": `{"mood":"good"}`,
		"null metric":     `{"mood":"good","sleep_hours":0,"energy":null,"anxiety":0,"irritability":0}`,
	} {
		t.Run(name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPatch, "/v1/mood-checkins/id", strings.NewReader(body))
			out := httptest.NewRecorder()
			(&Server{}).updateMoodCheckin(out, req, auth.Claims{Role: "patient"})
			if out.Code != http.StatusBadRequest {
				t.Fatalf("expected status 400, got %d: %s", out.Code, out.Body)
			}
		})
	}
}
