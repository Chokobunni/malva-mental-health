package server

import (
	"database/sql"
	"errors"
	"net/http"
	"strings"

	"malva/backend/internal/auth"
	"malva/backend/internal/security"
	"malva/backend/internal/store"
)

// ============================================================
// HEALTH RECORD — diagnosis summary pasien.
//
// Aturan akses:
//   - Pasien: read-only untuk dirinya sendiri (GET).
//   - Profesional terverifikasi: GET pasien terhubung + PUT diagnosis
//     (wajib konsen health_record pasien).
// ============================================================

type healthRecordUpdateRequest struct {
	PatientID        string `json:"patient_id"`
	DiagnosisSummary string `json:"diagnosis_summary"`
}

func (s *Server) getHealthRecordAccess(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeUserError(w, http.StatusForbidden, "Status akses tersedia untuk profesional.")
		return
	}
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeUserError(w, http.StatusForbidden, "Pasien tidak terhubung.")
		return
	}
	active, err := s.store.PatientDataAccessActive(r.Context(), patientID, claims.Subject)
	if err != nil {
		writeUserError(w, http.StatusInternalServerError, "Gagal memeriksa status akses.")
		return
	}
	profileActive, err := s.store.ClinicalProfileAccessActive(r.Context(), patientID, claims.Subject)
	if err != nil {
		writeUserError(w, http.StatusInternalServerError, "Gagal memeriksa status akses.")
		return
	}
	var consent store.PatientDataConsent
	if active || profileActive {
		consent, err = s.store.GetPatientDataConsent(r.Context(), patientID, claims.Subject)
		if err != nil {
			writeUserError(w, http.StatusInternalServerError, "Gagal membaca status akses.")
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"consent": map[string]any{
		"patient_id": patientID, "professional_id": claims.Subject,
		"share_screenings": active && consent.ShareScreenings, "share_mood_diary": active && consent.ShareMoodDiary,
		"share_diary_checkin": active && consent.ShareDiaryCheckin, "share_medications": profileActive && consent.ShareMedications,
		"share_health_record": profileActive && consent.ShareHealthRecord, "share_goals": active && consent.ShareGoals,
		"share_therapy_records": active && consent.ShareTherapyRecords, "share_timeline": false,
	}})
}

func (s *Server) getHealthRecord(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.clinicalProfileConsentAllows(r, patientID, claims.Subject, "health_record") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan Health Record"))
		return
	}
	record, err := s.store.GetHealthRecord(r.Context(), patientID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("health record tidak ditemukan"))
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"health_record": record})
}

// updateHealthRecord menulis diagnosis selama paket aktif atau sesi satu kali
// berlangsung, dengan verifikasi, tautan, dan konsen Health Record.
func (s *Server) updateHealthRecord(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if !s.requireVerifiedProfessional(w, r, claims) {
		return
	}
	var req healthRecordUpdateRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	patientID, err := s.authorizePatientAccess(r, claims, req.PatientID)
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	diagnosis := security.SanitizeText(strings.TrimSpace(req.DiagnosisSummary))
	if len(diagnosis) > 2000 {
		writeError(w, http.StatusBadRequest, errors.New("diagnosis maksimal 2000 karakter"))
		return
	}
	record, message, err := s.store.UpdateHealthRecordDiagnosis(r.Context(), claims.Subject, patientID, strings.TrimSpace(r.URL.Query().Get("session_id")), diagnosis)
	if err != nil {
		if errors.Is(err, store.ErrHealthRecordDiagnosisForbidden) {
			writeError(w, http.StatusForbidden, err)
			return
		}
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("health record tidak ditemukan"))
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	s.publishClinicalChange(patientID, "health_record")
	s.publishClinicalProfileCard(r.Context(), message)
	writeJSON(w, http.StatusOK, map[string]any{"health_record": record})
}
