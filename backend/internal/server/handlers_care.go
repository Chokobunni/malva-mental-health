package server

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"malva/backend/internal/auth"
	"malva/backend/internal/clock"
	"malva/backend/internal/realtime"
	"malva/backend/internal/security"
	"malva/backend/internal/store"
)

// ============================================================
// GOALS & HABITS — pasien menulis, profesional membaca (bila terkait)
// ============================================================

type goalRequest struct {
	Title         string             `json:"title"`
	Category      string             `json:"category"`
	TargetPerWeek *int               `json:"target_per_week"`
	IsActive      *bool              `json:"is_active"`
	PatientID     string             `json:"patient_id"`
	Details       *store.GoalDetails `json:"details"`
}

type habitLogRequest struct {
	GoalID           string    `json:"goal_id"`
	LoggedOn         string    `json:"logged_on"`
	Date             string    `json:"date"` // alias kompatibilitas
	Done             *bool     `json:"done"`
	Value            *int      `json:"value"`
	CompletedStepIDs *[]string `json:"completed_step_ids"`
	SessionAction    string    `json:"session_action"`
}

// resolvePatientScope menentukan patient_id yang boleh diakses:
// pasien = dirinya sendiri; profesional = pasien yang terhubung.
// Untuk bacaan klinis pasien lain, profesional wajib lulus consent
// (scope "goals" / "mood" / "diary") kecuali data miliknya sendiri.
func (s *Server) resolvePatientScope(r *http.Request, claims auth.Claims, requested string) (string, bool, error) {
	requested = strings.TrimSpace(requested)
	if claims.Role == "patient" || claims.Role == "admin" {
		if requested != "" && requested != claims.Subject && claims.Role == "patient" {
			return "", false, errors.New("pasien hanya boleh mengakses datanya sendiri")
		}
		if requested == "" {
			requested = claims.Subject
		}
		return requested, requested == claims.Subject, nil
	}
	// Profesional: harus ada relasi aktif dengan pasien tsb.
	if requested == "" {
		return "", false, errors.New("patient_id wajib diisi untuk profesional")
	}
	_, _, linked, err := s.store.AreUsersLinked(r.Context(), requested, claims.Subject)
	if err != nil {
		return "", false, err
	}
	if !linked {
		return "", false, errors.New("pasien tidak terhubung dengan anda")
	}
	return requested, false, nil
}

func (s *Server) listGoals(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, _, err := s.resolvePatientScope(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.consentAllows(r, patientID, claims.Subject, "goals") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan data tujuan"))
		return
	}
	includeInactive := r.URL.Query().Get("include_inactive") == "true"
	on := strings.TrimSpace(r.URL.Query().Get("on"))
	if on != "" {
		parsed, parseErr := time.ParseInLocation("2006-01-02", on, clock.Location())
		if parseErr != nil || parsed.Format("2006-01-02") != on || parsed.Year() < 1 {
			writeError(w, http.StatusBadRequest, errors.New("on harus YYYY-MM-DD"))
			return
		}
	}
	goals, err := s.store.ListGoals(r.Context(), patientID, includeInactive, on)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"goals": goals})
}

func (s *Server) createGoal(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req goalRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	patientID, isSelf, err := s.resolvePatientScope(r, claims, req.PatientID)
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" {
		if !s.requireVerifiedProfessional(w, r, claims) {
			return
		}
		if !s.requireSessionNoteMutation(w, r, claims, patientID, "goals") {
			return
		}
	} else if !isSelf && claims.Role != "admin" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien atau profesional sesi yang bisa menambah goals"))
		return
	}
	title := security.SanitizeText(strings.TrimSpace(req.Title))
	if title == "" {
		writeError(w, http.StatusBadRequest, errors.New("title wajib diisi"))
		return
	}
	if len(title) > 200 {
		writeError(w, http.StatusBadRequest, errors.New("title maksimal 200 karakter"))
		return
	}
	category := strings.ToLower(security.SanitizeText(strings.TrimSpace(req.Category)))
	target := 0
	if req.TargetPerWeek != nil {
		target = *req.TargetPerWeek
	}
	goalID := ""
	if key := r.Header.Get("Idempotency-Key"); key != "" {
		if len(key) > 128 || strings.IndexFunc(key, func(r rune) bool { return r < 33 || r > 126 }) >= 0 {
			writeError(w, http.StatusBadRequest, errors.New("Idempotency-Key tidak valid"))
			return
		}
		goalID = store.ClinicalRetryID("goal", claims.Subject+":"+patientID, key)
	}
	goal, err := s.store.CreateGoal(r.Context(), store.UpsertGoalParams{
		ID:            goalID,
		PatientID:     patientID,
		ActorID:       claims.Subject,
		ActorRole:     claims.Role,
		Title:         title,
		Category:      category,
		TargetPerWeek: target,
		IsActive:      req.IsActive,
		Details:       req.Details,
	})
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	s.publishClinicalChange(patientID, "goals")
	writeJSON(w, http.StatusCreated, map[string]any{"goal": goal})
}

func (s *Server) updateGoal(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	goalID := r.PathValue("goal_id")
	var req goalRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	patientID, isSelf, err := s.resolvePatientScope(r, claims, req.PatientID)
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && strings.TrimSpace(r.URL.Query().Get("session_id")) != "" {
		if !s.requireVerifiedProfessional(w, r, claims) || !s.requireSessionNoteMutation(w, r, claims, patientID, "goals") {
			return
		}
	} else if !isSelf && claims.Role != "admin" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien yang bisa mengubah goals"))
		return
	}
	title, category := security.SanitizeText(req.Title), security.SanitizeText(strings.ToLower(req.Category))
	var goal store.Goal
	if claims.Role == "professional" {
		goal, err = s.store.UpdateProfessionalGoal(r.Context(), patientID, goalID, title, category, req.TargetPerWeek, req.IsActive, req.Details)
	} else {
		goal, err = s.store.UpdateGoal(r.Context(), patientID, goalID, title, category, req.TargetPerWeek, req.IsActive, req.Details)
	}
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("goal tidak ditemukan"))
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	s.publishClinicalChange(patientID, "goals")
	writeJSON(w, http.StatusOK, map[string]any{"goal": goal})
}

func (s *Server) deleteGoal(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	goalID := r.PathValue("goal_id")
	patientID := r.URL.Query().Get("patient_id")
	scopeID, isSelf, err := s.resolvePatientScope(r, claims, patientID)
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && strings.TrimSpace(r.URL.Query().Get("session_id")) != "" {
		if !s.requireVerifiedProfessional(w, r, claims) || !s.requireSessionNoteMutation(w, r, claims, scopeID, "goals") {
			return
		}
	} else if !isSelf && claims.Role != "admin" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien yang bisa menghapus goals"))
		return
	}
	if err := s.store.DeleteGoal(r.Context(), scopeID, goalID, claims.Role == "professional"); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("goal tidak ditemukan"))
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	s.publishClinicalChange(scopeID, "goals")
	writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}

func (s *Server) listHabitLogs(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, _, err := s.resolvePatientScope(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.consentAllows(r, patientID, claims.Subject, "goals") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan data tujuan"))
		return
	}
	logs, err := s.store.ListHabitLogs(r.Context(), patientID,
		r.URL.Query().Get("from"), r.URL.Query().Get("to"))
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"logs": logs})
}

func (s *Server) logHabit(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req habitLogRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	goalID := strings.TrimSpace(req.GoalID)
	if goalID == "" {
		writeError(w, http.StatusBadRequest, errors.New("goal_id wajib diisi"))
		return
	}
	// Pasien hanya bisa menandai goal miliknya sendiri.
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien yang bisa mencatat habit"))
		return
	}
	logged := strings.TrimSpace(req.LoggedOn)
	if logged == "" {
		logged = strings.TrimSpace(req.Date)
	}
	done := true
	if req.Done != nil {
		done = *req.Done
	}
	log, err := s.store.LogHabit(r.Context(), claims.Subject, goalID, logged, done,
		store.HabitProgressPatch{Value: req.Value, CompletedStepIDs: req.CompletedStepIDs,
			SessionAction: req.SessionAction, IdempotencyKey: r.Header.Get("Idempotency-Key")})
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("goal tidak ditemukan"))
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"log": log})
}

// ============================================================
// PSYCH TESTS CATALOG — daftar tes dari server (bisa kosong).
// ============================================================

type psychTestItem struct {
	ID          string `json:"id"`
	Title       string `json:"title"`
	Description string `json:"description"`
	Disclaimer  string `json:"disclaimer"`
	Price       int64  `json:"price"`
}

func (s *Server) listPsychTests(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	_ = claims
	rows, err := s.store.DB().QueryContext(r.Context(), `SELECT id, title, description, disclaimer, price
		FROM psychological_tests_catalog WHERE is_active = true ORDER BY title`)
	if err != nil {
		writeJSON(w, http.StatusOK, map[string]any{"tests": []psychTestItem{}})
		return
	}
	defer func() { _ = rows.Close() }()
	out := make([]psychTestItem, 0)
	for rows.Next() {
		var t psychTestItem
		if err := rows.Scan(&t.ID, &t.Title, &t.Description, &t.Disclaimer, &t.Price); err != nil {
			continue
		}
		out = append(out, t)
	}
	writeJSON(w, http.StatusOK, map[string]any{"tests": out})
}

// ============================================================
// THERAPY SUBMISSIONS — simpan worksheet, unduh, bagikan ke profesional
// ============================================================

type therapySubmissionRequest struct {
	ModuleID  string          `json:"module_id"`
	Title     string          `json:"title"`
	Answers   json.RawMessage `json:"answers"`
	Summary   string          `json:"summary"`
	PatientID string          `json:"patient_id"`
}

type therapyShareRequest struct {
	ProfessionalID string `json:"professional_id"`
}

const maxTherapyModuleID = 64
const maxTherapyAnswersBytes = 64 * 1024

func (s *Server) listTherapySubmissions(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	limit := 100
	if raw := r.URL.Query().Get("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed >= 0 {
			limit = parsed
		}
	}
	// Profesional melihat yang dibagikan ke dirinya; pasien melihat miliknya.
	professionalView := claims.Role == "professional"
	if professionalView && r.URL.Query().Get("patient_id") != "" {
		active, err := s.store.PatientDataAccessActive(r.Context(), r.URL.Query().Get("patient_id"), claims.Subject)
		if err != nil || !active {
			writeError(w, http.StatusForbidden, errors.New("data pasien tersedia selama durasi sesi aktif"))
			return
		}
	}
	if professionalView && r.URL.Query().Get("patient_id") != "" {
		// Profesional menelusuri submission satu pasien yang terhubung.
		patientID, _, err := s.resolvePatientScope(r, claims, r.URL.Query().Get("patient_id"))
		if err != nil {
			writeError(w, http.StatusForbidden, err)
			return
		}
		all, err := s.store.ListTherapySubmissions(r.Context(), patientID, false, limit)
		if err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		}
		// Izin kategori "Therapy Record" aktif (Manage Data) -> profesional
		// boleh melihat SEMUA worksheet pasien ini. Tanpa izin, perilaku lama
		// dipertahankan: hanya worksheet yang dibagikan satu per satu.
		if s.consentAllows(r, patientID, claims.Subject, "therapy_records") {
			writeJSON(w, http.StatusOK, map[string]any{"submissions": all})
			return
		}
		shared := make([]store.TherapySubmission, 0, len(all))
		for _, sub := range all {
			if sub.SharedWithProfessionalID != nil && *sub.SharedWithProfessionalID == claims.Subject {
				shared = append(shared, sub)
			}
		}
		writeJSON(w, http.StatusOK, map[string]any{"submissions": shared})
		return
	}
	owner := claims.Subject
	submissions, err := s.store.ListTherapySubmissions(r.Context(), owner, professionalView, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"submissions": submissions})
}

func (s *Server) createTherapySubmission(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien yang bisa menyimpan worksheet"))
		return
	}
	var req therapySubmissionRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	moduleID := strings.TrimSpace(req.ModuleID)
	if moduleID == "" || len(moduleID) > maxTherapyModuleID {
		writeError(w, http.StatusBadRequest, errors.New("module_id tidak valid"))
		return
	}
	if len(req.Answers) > maxTherapyAnswersBytes {
		writeError(w, http.StatusBadRequest, errors.New("jawaban terlalu besar (maks 64 KB)"))
		return
	}
	title := security.SanitizeText(strings.TrimSpace(req.Title))
	summary := security.SanitizeText(strings.TrimSpace(req.Summary))
	sub, err := s.store.CreateTherapySubmission(r.Context(), claims.Subject, moduleID,
		title, req.Answers, summary, nil)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"submission": sub})
}

func (s *Server) updateTherapySubmission(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien yang bisa mengubah worksheet"))
		return
	}
	var req therapySubmissionRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	var answers map[string]json.RawMessage
	if err := json.Unmarshal(req.Answers, &answers); err != nil || len(answers) == 0 ||
		len(req.Answers) > maxTherapyAnswersBytes {
		writeError(w, http.StatusBadRequest, errors.New("jawaban worksheet tidak valid"))
		return
	}
	moduleID := strings.TrimSpace(req.ModuleID)
	if moduleID == "" || len(moduleID) > maxTherapyModuleID || moduleID == "who5" || moduleID == "dass21" {
		writeError(w, http.StatusBadRequest, errors.New("module_id worksheet tidak valid"))
		return
	}
	submissionID := r.PathValue("submission_id")
	sub, err := s.store.UpdateTherapySubmission(r.Context(), claims.Subject, submissionID, moduleID, req.Answers)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, errors.New("worksheet tidak ditemukan"))
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"submission": sub})
}

func (s *Server) getTherapySubmission(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	submissionID := r.PathValue("submission_id")
	professionalView := claims.Role == "professional"
	sub, err := s.store.GetTherapySubmission(r.Context(), claims.Subject, submissionID, professionalView)
	if err == nil && professionalView {
		active, accessErr := s.store.PatientDataAccessActive(r.Context(), sub.PatientID, claims.Subject)
		if accessErr != nil || !active {
			err = sql.ErrNoRows
		}
	}
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("worksheet tidak ditemukan"))
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"submission": sub})
}

func (s *Server) shareTherapySubmission(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien yang bisa membagikan worksheet"))
		return
	}
	submissionID := r.PathValue("submission_id")
	var req therapyShareRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	professionalID := strings.TrimSpace(req.ProfessionalID)
	if professionalID != "" {
		if has, err := s.store.PatientDataAccessActive(r.Context(), claims.Subject, professionalID); err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		} else if !has {
			writeError(w, http.StatusForbidden, errors.New("berbagi worksheet tersedia selama sesi atau paket aktif"))
			return
		}
	}
	sub, err := s.store.ShareTherapySubmission(r.Context(), claims.Subject, submissionID, professionalID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("worksheet tidak ditemukan"))
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	// Notifikasi ke profesional (in-app) bila dibagikan.
	if professionalID != "" {
		s.notifyPatient(r, professionalID, "therapy_shared",
			"Worksheet terapi baru dibagikan oleh pasien.",
			"Pasien membagikan worksheet terapi untuk kamu tinjau.",
			map[string]string{"submission_id": sub.ID, "module_id": sub.ModuleID})
	}
	// Pesan chat: agar percakapan profesional benar-benar memuat worksheet yang
	// dibagikan. Sebelumnya status hanya berubah jadi "Dibagikan" tanpa pesan
	// apa pun, sehingga detail messages kosong.
	chatMessageID := s.appendTherapyShareChat(r, claims, sub, professionalID)
	response := map[string]any{"submission": sub}
	if chatMessageID != "" {
		response["chat_message_id"] = chatMessageID
	}
	writeJSON(w, http.StatusOK, response)
}

// appendTherapyShareChat membuat pesan chat berisi ringkasan worksheet yang
// baru dibagikan, lalu menyiarkannya lewat hub realtime.
//
// Best effort: kegagalan membuat pesan TIDAK menggagalkan proses share
// (worksheet tetap tersimpan, profesional tetap menerima notifikasi in-app).
// Mengembalikan id pesan chat bila berhasil, string kosong bila gagal/dilewati.
func (s *Server) appendTherapyShareChat(r *http.Request, claims auth.Claims,
	sub store.TherapySubmission, professionalID string) string {
	if professionalID == "" {
		return ""
	}
	kind, text := therapyShareChat(sub.ModuleID, sub.Title, sub.Summary)
	sharedAt := clock.Now()
	if sub.SharedAt != nil {
		sharedAt = *sub.SharedAt
	}
	metadata, err := json.Marshal(map[string]any{
		"submission_id": sub.ID,
		"module_id":     sub.ModuleID,
		"title":         sub.Title,
		"summary":       sub.Summary,
		"shared_at":     sharedAt.Format(time.RFC3339),
	})
	if err != nil {
		metadata = json.RawMessage(`{}`)
	}
	senderName := ""
	if user, err := s.store.GetUserByID(r.Context(), claims.Subject); err == nil {
		senderName = user.DisplayName
	}
	saved, err := s.store.CreateChatMessage(r.Context(), store.ChatMessage{
		ID:             generateChatMessageID(),
		PatientID:      claims.Subject,
		ProfessionalID: professionalID,
		SenderID:       claims.Subject,
		SenderName:     senderName,
		Text:           text,
		Kind:           kind,
		Metadata:       metadata,
		CreatedAt:      clock.Now(),
	})
	if err != nil {
		if s.logger != nil {
			s.logger.Warn("gagal membuat pesan chat share worksheet",
				"err", err, "submission_id", sub.ID, "module_id", sub.ModuleID)
		}
		return ""
	}
	// Siarkan realtime ke kedua pihak (pola sama dengan sendMessage).
	if s.hub != nil {
		data := map[string]any{
			"id":           saved.ID,
			"sender_id":    saved.SenderID,
			"sender_name":  saved.SenderName,
			"recipient_id": professionalID,
			"text":         saved.Text,
			"kind":         saved.Kind,
			"timestamp":    saved.CreatedAt.Format(time.RFC3339),
		}
		if len(saved.Metadata) > 0 {
			data["metadata"] = json.RawMessage(saved.Metadata)
		}
		event := realtime.Event{Type: "chat_message", Data: data}
		s.hub.Publish(saved.SenderID, event)
		s.hub.Publish(professionalID, event)
	}
	return saved.ID
}

// therapyShareChat menentukan kind & teks pesan chat untuk worksheet yang
// dibagikan pasien.
//
// Instrumen berskor (DASS-21 & WHO-5) memakai kind "assessment" agar klien
// menampilkannya sebagai kartu hasil assessment; worksheet latihan lain
// memakai kind "worksheet". Fungsi murni supaya bisa diuji tanpa DB.
func therapyShareChat(moduleID, title, summary string) (kind, text string) {
	moduleID = strings.TrimSpace(moduleID)
	title = strings.TrimSpace(title)
	summary = strings.TrimSpace(summary)

	if moduleID == "dass21" || moduleID == "who5" {
		label := title
		if label == "" {
			label = "asesmen"
		}
		if summary == "" {
			return "assessment", "Hasil " + label + " dibagikan."
		}
		return "assessment", "Hasil " + label + ": " + summary
	}
	if title == "" {
		return "worksheet", "Worksheet terapi dibagikan."
	}
	return "worksheet", "Worksheet " + title + " dibagikan."
}

func (s *Server) deleteTherapySubmission(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien yang bisa menghapus worksheet"))
		return
	}
	submissionID := r.PathValue("submission_id")
	if err := s.store.DeleteTherapySubmission(r.Context(), claims.Subject, submissionID); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("worksheet tidak ditemukan"))
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}
