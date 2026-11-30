package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"

	"malva/backend/internal/auth"
	"malva/backend/internal/store"
)

func (s *Server) syncRescheduledCareSession(ctx context.Context, cs store.CareSession) (store.CareSession, []string) {
	if cs.SessionType != "video" {
		return cs, nil
	}
	var warnings []string
	// Reconcile against the latest commit after each external update. Another
	// reschedule can commit while Google Calendar is handling this request.
	for attempt := 0; attempt < 3; attempt++ {
		latest, err := s.store.GetCareSession(ctx, cs.ID)
		if err != nil {
			s.logger.Warn("gagal membaca jadwal untuk sinkronisasi kalender", "error", err)
			return cs, append(warnings, "Jadwal tersimpan. Kalender belum dapat disinkronkan.")
		}
		if latest.Status != "scheduled" {
			return latest, warnings
		}
		at := latest.ScheduledAt
		cs, warnings = s.syncCurrentRescheduleCalendar(ctx, latest)
		current, err := s.store.GetCareSession(ctx, cs.ID)
		if err != nil {
			return cs, append(warnings, "Jadwal tersimpan. Kalender belum dapat diverifikasi.")
		}
		if current.Status != "scheduled" || current.ScheduledAt.Equal(at) {
			return current, warnings
		}
	}
	return cs, append(warnings, "Jadwal diubah kembali. Buka Detail Sesi untuk melihat waktu terbaru.")
}

func (s *Server) syncCurrentRescheduleCalendar(ctx context.Context, cs store.CareSession) (store.CareSession, []string) {
	sessionID, at := cs.ID, cs.ScheduledAt
	var warnings []string
	if cs.SessionType == "video" && !isGoogleMeetURL(cs.MeetingURL) {
		if linked, cerr := s.createMeetLinkAt(ctx, cs, at); cerr != nil {
			if s.logger != nil {
				s.logger.Warn("gagal menyiapkan link Meet saat reschedule; jadwal tetap dipindahkan",
					"error", cerr, "session", sessionID)
			}
			warnings = append(warnings, meetPendingWarning)
			s.notifyUser(ctx, cs.ProfessionalID, "session_meet_missing",
				"Buat link Google Meet untuk sesi ini",
				"Jadwal sesi sudah dipindahkan, tetapi link Meet belum bisa dibuat. Buka detail sesi lalu tekan \"Buat link Meet\".",
				map[string]string{"session_id": sessionID})
		} else {
			cs = linked
		}
	}
	// Best-effort: perbarui event Google Calendar bila ada. Jadwal sudah
	// tersimpan di DB, jadi kegagalan Google TIDAK menggagalkan reschedule —
	// tetapi kegagalan itu harus TERLIHAT: warning di respons sukses + notifikasi
	// ke profesional (dulu hanya dicatat ke log sehingga senyap bagi pengguna).
	warnings = append(warnings, s.updateMeetEventOnReschedule(ctx, s.calendar,
		cs.ProfessionalID, cs.GoogleEventID, at, cs.DurationMinutes)...)
	if len(warnings) > 0 {
		s.notifyUser(ctx, cs.ProfessionalID, "session_meet_update_failed",
			"Event Google Calendar gagal diperbarui",
			"Jadwal sesi sudah dipindahkan, tetapi event di Google Calendar gagal diperbarui. Tautkan ulang akun Google atau periksa kalender.",
			map[string]string{"session_id": sessionID})
	}
	return cs, warnings
}

func (s *Server) authorizeCareReschedule(w http.ResponseWriter, r *http.Request, claims auth.Claims, role string) (store.CareSession, bool) {
	session, err := s.store.GetCareSession(r.Context(), r.PathValue("session_id"))
	if err != nil {
		s.writeCareRescheduleError(w, err)
		return store.CareSession{}, false
	}
	ownerID := session.PatientID
	if role == "professional" {
		ownerID = session.ProfessionalID
	}
	if claims.Role != role || claims.Subject != ownerID {
		writeUserError(w, http.StatusForbidden, "Anda tidak berhak melakukan tindakan ini pada sesi tersebut.")
		return store.CareSession{}, false
	}
	return session, true
}

func (s *Server) writeCareRescheduleError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, sql.ErrNoRows):
		writeUserError(w, http.StatusNotFound, "Sesi atau tawaran tidak ditemukan.")
	case errors.Is(err, store.ErrCareSlotTaken):
		writeUserError(w, http.StatusConflict, "Slot tersebut sudah terisi. Pilih jadwal lain.")
	case errors.Is(err, store.ErrCareRescheduleRule):
		writeUserError(w, http.StatusBadRequest, strings.TrimPrefix(err.Error(), store.ErrCareRescheduleRule.Error()+": "))
	default:
		s.logger.Error("gagal memproses reschedule sesi", "error", err)
		writeUserError(w, http.StatusInternalServerError, "Reschedule belum dapat diproses. Silakan coba lagi.")
	}
}

func writeCareRescheduleResult(w http.ResponseWriter, role string, session store.CareSession, warnings []string) {
	resp := map[string]any{"session": careSessionForRole(session, role)}
	if len(warnings) > 0 {
		resp["warnings"] = warnings
	}
	writeJSON(w, http.StatusOK, resp)
}

func (s *Server) rescheduleCareSession(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	session, ok := s.authorizeCareReschedule(w, r, claims, "patient")
	if !ok {
		return
	}
	var req rescheduleSessionRequest
	if err := readJSON(r, &req); err != nil {
		writeUserError(w, http.StatusBadRequest, "Permintaan reschedule tidak valid.")
		return
	}
	at, err := parseWIBDateTime(req.ScheduledAt)
	if err != nil {
		writeUserError(w, http.StatusBadRequest, "Jadwal baru tidak valid.")
		return
	}
	var expected []time.Time
	if req.ExpectedScheduledAt != "" {
		original, err := parseWIBDateTime(req.ExpectedScheduledAt)
		if err != nil {
			writeUserError(w, http.StatusBadRequest, "Jadwal aktif tidak valid.")
			return
		}
		expected = append(expected, original)
	}
	updated, err := s.store.RescheduleCareSession(r.Context(), session.ID, at, expected...)
	if err != nil {
		s.writeCareRescheduleError(w, err)
		return
	}
	updated, warnings := s.syncRescheduledCareSession(r.Context(), updated)
	s.notifyCareRescheduled(r.Context(), updated)
	writeCareRescheduleResult(w, claims.Role, updated, warnings)
}

func (s *Server) careRescheduleSlots(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	w.Header().Set("Cache-Control", "private, no-store")
	session, ok := s.authorizeCareReschedule(w, r, claims, "patient")
	if !ok {
		return
	}
	date := r.URL.Query().Get("date")
	day, err := time.ParseInLocation("2006-01-02", date, wibLoc)
	if err != nil {
		writeUserError(w, http.StatusBadRequest, "Tanggal harus berformat YYYY-MM-DD.")
		return
	}
	starts, err := s.store.CareRescheduleSlots(r.Context(), session.ID, day)
	if err != nil {
		s.writeCareRescheduleError(w, err)
		return
	}
	slots := make([]map[string]any, 0, len(starts))
	for _, start := range starts {
		slots = append(slots, map[string]any{"time": start.In(wibLoc).Format("15:04"), "available": true})
	}
	writeJSON(w, http.StatusOK, map[string]any{"date": date, "slots": slots})
}

type createCareRescheduleOfferRequest struct {
	ScheduledAt           string `json:"scheduled_at"`
	Note                  string `json:"note"`
	UnavailableAtOriginal bool   `json:"unavailable_at_original"`
}

func (s *Server) createCareRescheduleOffer(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	session, ok := s.authorizeCareReschedule(w, r, claims, "professional")
	if !ok {
		return
	}
	var req createCareRescheduleOfferRequest
	if err := readJSON(r, &req); err != nil {
		writeUserError(w, http.StatusBadRequest, "Permintaan tawaran tidak valid.")
		return
	}
	at, err := parseWIBDateTime(req.ScheduledAt)
	if err != nil {
		writeUserError(w, http.StatusBadRequest, "Jadwal usulan tidak valid.")
		return
	}
	change, err := s.store.CreateCareRescheduleOffer(r.Context(), session.ID, at, strings.TrimSpace(req.Note), req.UnavailableAtOriginal)
	if err != nil {
		s.writeCareRescheduleError(w, err)
		return
	}
	session, warnings := s.publishCareRescheduleChange(r.Context(), change)
	writeCareRescheduleResult(w, claims.Role, session, warnings)
}

type resolveCareRescheduleOfferRequest struct {
	Action string `json:"action"`
}

func (s *Server) resolveCareRescheduleOffer(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req resolveCareRescheduleOfferRequest
	if err := readJSON(r, &req); err != nil {
		writeUserError(w, http.StatusBadRequest, "Respons tawaran tidak valid.")
		return
	}
	var role string
	switch req.Action {
	case "accept", "reject":
		role = "patient"
	case "withdraw", "keep_original":
		role = "professional"
	default:
		writeUserError(w, http.StatusBadRequest, "Aksi tawaran tidak didukung.")
		return
	}
	session, ok := s.authorizeCareReschedule(w, r, claims, role)
	if !ok {
		return
	}
	change, err := s.store.ResolveCareRescheduleOffer(r.Context(), session.ID, r.PathValue("offer_id"), req.Action)
	if err != nil {
		s.writeCareRescheduleError(w, err)
		return
	}
	session, warnings := s.publishCareRescheduleChange(r.Context(), change)
	writeCareRescheduleResult(w, claims.Role, session, warnings)
}

func (s *Server) notifyCareRescheduled(ctx context.Context, session store.CareSession) {
	payload := map[string]string{"session_id": session.ID}
	body := "Sesi dipindahkan ke " + session.ScheduledAt.In(wibLoc).Format("02/01/2006 15:04") + " WIB."
	for _, user := range []string{session.PatientID, session.ProfessionalID} {
		s.notifyUser(ctx, user, "session_rescheduled", "Jadwal sesi dipindahkan", body, payload)
	}
}

func (s *Server) publishCareRescheduleChange(ctx context.Context, change store.CareRescheduleChange) (store.CareSession, []string) {
	session := change.Session
	payload := map[string]string{"session_id": session.ID}
	for _, message := range change.Messages {
		recipient := session.PatientID
		if message.SenderID == session.PatientID {
			recipient = session.ProfessionalID
		}
		s.publishChatMessage(message, recipient)
		if message.Kind != "session_reschedule_offer" || change.ChangedSchedule || change.Cancelled {
			continue
		}
		var metadata map[string]string
		if err := json.Unmarshal(message.Metadata, &metadata); err != nil {
			continue
		}
		if metadata["offer_status"] == "pending" {
			s.notifyUser(ctx, session.PatientID, "session_reschedule_offer", "Tawaran waktu khusus", "Buka detail sesi atau percakapan untuk meninjau tawaran.", payload)
		} else {
			for _, user := range []string{session.PatientID, session.ProfessionalID} {
				s.notifyUser(ctx, user, "session_reschedule_offer_updated", "Status tawaran berubah", "Buka detail sesi atau percakapan untuk melihat status jadwal.", payload)
			}
		}
	}
	if change.Cancelled {
		s.cancelMeetEventBestEffort(ctx, s.calendar, session.ProfessionalID, session.GoogleEventID)
		s.notifyUser(ctx, session.PatientID, "session_cancelled_professional", "Sesi dibatalkan profesional", "Profesional membatalkan sesi. Buka detail sesi untuk melihat pengembalian dana atau kredit.", payload)
		s.notifyUser(ctx, session.ProfessionalID, "session_reschedule_offer_updated", "Sesi dibatalkan", "Sesi dibatalkan setelah tawaran waktu khusus ditutup.", payload)
	}
	if change.ChangedSchedule {
		updated, warnings := s.syncRescheduledCareSession(ctx, session)
		s.notifyCareRescheduled(ctx, updated)
		return updated, warnings
	}
	return session, nil
}

func (s *Server) RunCareRescheduleSweep(ctx context.Context) error {
	changes, err := s.store.SweepCareRescheduleOffers(ctx)
	for _, change := range changes {
		s.publishCareRescheduleChange(ctx, change)
	}
	return err
}
