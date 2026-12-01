package server

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"

	"malva/backend/internal/auth"
	"malva/backend/internal/store"
)

func (s *Server) updateMoodCheckin(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeUserError(w, http.StatusForbidden, "Hanya pasien yang dapat mengubah catatan mood.")
		return
	}
	var req struct {
		Mood         string   `json:"mood"`
		SleepHours   *float64 `json:"sleep_hours"`
		Energy       *int     `json:"energy"`
		Anxiety      *int     `json:"anxiety"`
		Irritability *int     `json:"irritability"`
	}
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	req.Mood = strings.ToLower(strings.TrimSpace(req.Mood))
	if !oneOf(req.Mood, "great", "good", "okay", "sad", "awful") ||
		req.SleepHours == nil || req.Energy == nil || req.Anxiety == nil || req.Irritability == nil ||
		*req.SleepHours < 0 || *req.SleepHours > 24 || *req.Energy < 0 || *req.Energy > 10 ||
		*req.Anxiety < 0 || *req.Anxiety > 10 || *req.Irritability < 0 || *req.Irritability > 10 {
		writeUserError(w, http.StatusBadRequest, "Nilai catatan mood tidak valid.")
		return
	}
	item, err := s.store.UpdateMoodCheckin(r.Context(), r.PathValue("checkin_id"), store.MoodCheckin{
		PatientID: claims.Subject, Mood: req.Mood, SleepHours: *req.SleepHours,
		Energy: *req.Energy, Anxiety: *req.Anxiety, Irritability: *req.Irritability,
	})
	if err != nil {
		writeMoodMutationError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"mood": item})
}

func (s *Server) deleteMoodCheckin(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeUserError(w, http.StatusForbidden, "Hanya pasien yang dapat menghapus catatan mood.")
		return
	}
	if err := s.store.DeleteMoodCheckin(r.Context(), r.PathValue("checkin_id"), claims.Subject); err != nil {
		writeMoodMutationError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func writeMoodMutationError(w http.ResponseWriter, err error) {
	if errors.Is(err, sql.ErrNoRows) {
		writeUserError(w, http.StatusNotFound, "Catatan mood tidak ditemukan.")
		return
	}
	writeUserError(w, http.StatusInternalServerError, "Perubahan catatan mood belum dapat disimpan.")
}
