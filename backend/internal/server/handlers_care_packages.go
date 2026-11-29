package server

import (
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"

	"malva/backend/internal/auth"
	"malva/backend/internal/clock"
	"malva/backend/internal/store"
)

// ============================================================
// CARE PACKAGES & SESSIONS — paket 4 sesi / 6 minggu.
// Menggantikan Continuous Support chat 7 hari.
// ============================================================

type createCarePackageRequest struct {
	ProfessionalID string `json:"professional_id"`
}

type scheduleSessionRequest struct {
	PackageID       string `json:"package_id"`
	ScheduledAt     string `json:"scheduled_at"`
	SessionType     string `json:"session_type"`
	DurationMinutes int    `json:"duration_minutes"`
	MeetingURL      string `json:"meeting_url"`
}

type rescheduleSessionRequest struct {
	ScheduledAt string `json:"scheduled_at"`
	ByPatient   bool   `json:"-"`
}

type updateSessionRequest struct {
	Status            string           `json:"status"`
	CancelReason      string           `json:"cancel_reason"`
	MeetingURL        *string          `json:"meeting_url"`
	SummaryForPatient *string          `json:"summary_for_patient"`
	PrivateNote       *string          `json:"private_note"`
	PrescriptionItems []eRxItemRequest `json:"prescription_items"`
}

type timeOffRequest struct {
	OffDate string `json:"off_date"`
	Reason  string `json:"reason"`
}

type pricingRequest struct {
	QuickChatPrice  *int64          `json:"quick_chat_price"`
	QuickVideoPrice *int64          `json:"quick_video_price"`
	PackagePrice    *int64          `json:"package_price"`
	PatientCapacity json.RawMessage `json:"patient_capacity"`
}

// wibLoc zona waktu sesi (WIB), bersumber tunggal dari paket clock.
// Catatan: magic offset tetap valid untuk WIB (tidak ada DST).
var wibLoc = clock.Location()

func parseWIBDateTime(value string) (time.Time, error) {
	value = strings.TrimSpace(value)
	layouts := []string{time.RFC3339, "2006-01-02T15:04", "2006-01-02 15:04", "2006-01-02T15:04:05", "2006-01-02"}
	var last error
	for _, layout := range layouts {
		if t, err := time.ParseInLocation(layout, value, wibLoc); err == nil {
			return t, nil
		} else {
			last = err
		}
	}
	if last == nil {
		last = errors.New("invalid datetime")
	}
	return time.Time{}, last
}

// pairIDs menyelesaikan pasangan (patient, professional) untuk sesi/chat
// dari klaim pemanggil + parameter.
func (s *Server) pairIDs(r *http.Request, claims auth.Claims) (patientID, professionalID string, err error) {
	if claims.Role == "patient" {
		professionalID = strings.TrimSpace(r.URL.Query().Get("professional_id"))
		if professionalID == "" {
			professionalID = strings.TrimSpace(r.URL.Query().Get("patient_id"))
		}
		if professionalID == "" {
			return "", "", errors.New("professional_id is required")
		}
		return claims.Subject, professionalID, nil
	}
	if claims.Role == "professional" {
		patientID = strings.TrimSpace(r.URL.Query().Get("patient_id"))
		if patientID == "" {
			return "", "", errors.New("patient_id is required")
		}
		linked, lerr := s.store.ProfessionalLinkedToPatient(r.Context(), claims.Subject, patientID)
		if lerr != nil {
			return "", "", lerr
		}
		if !linked {
			hasRel, rerr := s.store.PairRelation(r.Context(), patientID, claims.Subject)
			if rerr != nil || !hasRel {
				return "", "", errors.New("professional is not linked to this patient")
			}
		}
		return patientID, claims.Subject, nil
	}
	return "", "", errors.New("role is not allowed")
}

func (s *Server) createCarePackage(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can buy a package"))
		return
	}
	var req createCarePackageRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	professionalID := strings.TrimSpace(req.ProfessionalID)
	if professionalID == "" {
		writeError(w, http.StatusBadRequest, errors.New("professional_id is required"))
		return
	}
	cred, err := s.store.GetProfessionalCredential(r.Context(), professionalID)
	if err != nil || cred.VerificationStatus != "VERIFIED" {
		writeError(w, http.StatusNotFound, errors.New("professional not found or not verified"))
		return
	}
	// Bila sudah ada paket aktif dengan profesional yang sama, paket baru ini
	// TIDAK ditolak: saat pembayaran lunas paket akan digabung ke paket aktif
	// (lihat store.ActivatePendingPackage). Klien diberi petunjuk penggabungan.
	activePkg, hasActive, _ := s.store.ActivePackageBetween(r.Context(), claims.Subject, professionalID)
	pricing, err := s.store.GetProfessionalPricing(r.Context(), professionalID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if pricing.PackagePrice <= 0 {
		writeError(w, http.StatusBadRequest, errors.New("profesional belum mengatur harga paket. Pilih Quick Consult atau hubungi profesional"))
		return
	}
	now := clock.Now()
	pkg, err := s.store.CreateCarePackage(r.Context(), store.CarePackage{
		PatientID:      claims.Subject,
		ProfessionalID: professionalID,
		TotalSessions:  store.CarePackageSessionsTotal,
		ValidityDays:   store.CarePackageValidityDays,
		Price:          pricing.PackagePrice,
		Status:         "pending_payment",
		StartsAt:       now,
		ExpiresAt:      now.AddDate(0, 0, store.CarePackageValidityDays),
	})
	if err != nil {
		if errors.Is(err, store.ErrPurchaseConflict) {
			writeError(w, http.StatusConflict, err)
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	resp := map[string]any{"package": pkg}
	if hasActive {
		resp["merged"] = true
		resp["merged_package_id"] = activePkg.ID
	}
	writeJSON(w, http.StatusCreated, resp)
}

func (s *Server) listCarePackages(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientScope := ""
	if claims.Role == "professional" {
		patientScope = r.URL.Query().Get("patient_id")
	}
	pkgs, err := s.store.ListCarePackages(r.Context(), claims.Subject, claims.Role, patientScope, 50)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if pkgs == nil {
		pkgs = []store.CarePackage{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"packages": pkgs})
}

// cancelPendingCarePackage membatalkan paket yang masih pending_payment.
// Hanya pasien pemilik paket yang boleh membatalkan, dan hanya bila statusnya
// masih pending_payment (paket aktif/expired/completed tidak bisa dibatalkan
// lewat endpoint ini — gunakan jalur refund sesi).
func (s *Server) cancelPendingCarePackage(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can cancel a pending package"))
		return
	}
	packageID := r.PathValue("package_id")
	if strings.TrimSpace(packageID) == "" {
		writeError(w, http.StatusBadRequest, errors.New("package_id is required"))
		return
	}
	pkg, err := s.store.GetCarePackage(r.Context(), packageID)
	if err != nil {
		writeError(w, http.StatusNotFound, errors.New("care package tidak ditemukan"))
		return
	}
	if pkg.PatientID != claims.Subject {
		writeError(w, http.StatusForbidden, errors.New("not your package"))
		return
	}
	if pkg.Status != "pending_payment" && pkg.Status != "cancelled" {
		writeError(w, http.StatusBadRequest, errors.New("hanya paket pending_payment yang bisa dibatalkan"))
		return
	}
	if err := s.store.CancelPendingCarePackage(r.Context(), packageID, claims.Subject); err != nil {
		if errors.Is(err, store.ErrPurchaseConflict) {
			writeError(w, http.StatusConflict, err)
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "cancelled"})
}

// scheduleSession menjadwalkan satu sesi dari paket aktif.
func (s *Server) scheduleSession(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req scheduleSessionRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	pkg, err := s.store.GetCarePackage(r.Context(), strings.TrimSpace(req.PackageID))
	if err != nil {
		writeError(w, http.StatusNotFound, errors.New("care package tidak ditemukan"))
		return
	}
	isPatient := claims.Role == "patient" && claims.Subject == pkg.PatientID
	isProf := claims.Role == "professional" && claims.Subject == pkg.ProfessionalID
	if !isPatient && !isProf {
		writeError(w, http.StatusForbidden, errors.New("not authorized for this package"))
		return
	}
	at, err := parseWIBDateTime(req.ScheduledAt)
	if err != nil {
		writeError(w, http.StatusBadRequest, errors.New("scheduled_at tidak valid (contoh: 2026-10-20T10:00)"))
		return
	}
	// Durasi sesi = durasi slot jadwal profesional hari itu (bukan input bebas).
	duration := s.slotDurationFor(r.Context(), pkg.ProfessionalID, at, "package")
	// Validasi slot: sebelumnya endpoint ini sama sekali tidak memvalidasi,
	// sehingga sesi paket bisa dijadwalkan di luar jam praktik, pada hari
	// libur profesional, bahkan di masa lalu — dan tetap memotong kuota paket.
	// Aturan sama dengan createBooking; lead time dua jam hanya untuk pasien
	// agar profesional masih bisa menjadwalkan sesi mendadak (kurang dari dua jam).
	if isProf {
		if verr := s.validateSlotFor(r.Context(), pkg.ProfessionalID, "package", at, duration, false); verr != nil {
			writeError(w, http.StatusBadRequest, verr)
			return
		}
	} else if verr := s.validateSlotFor(r.Context(), pkg.ProfessionalID, "package", at, duration, true); verr != nil {
		writeError(w, http.StatusBadRequest, verr)
		return
	}
	// Link meeting untuk sesi video: selalu Google Meet, tanpa fallback.
	//
	// Aturan bisnis (revisi): kondisi Google milik PROFESIONAL tidak boleh
	// memblokir PASIEN. Bila link belum bisa dibuat — Google belum aktif,
	// izin calendar.events kedaluwarsa, atau Google sedang gagal — sesi video
	// tetap dijadwalkan dengan status "menunggu link" (meet_pending) dan link
	// dibuat menyusul oleh sweeper pengingat atau manual oleh profesional.
	// Sebelumnya handler ini membalas 401/502 sehingga pasien buntu tanpa
	// cara memperbaiki keadaan. Hanya server yang belum dikonfigurasi Google
	// (ErrMeetUnavailable) yang tetap dianggap kegagalan keras.
	meetingURL := strings.TrimSpace(req.MeetingURL)
	googleEventID := ""
	meetPending := false
	sessionType := strings.ToLower(strings.TrimSpace(req.SessionType))
	if isPatient && sessionType == "" {
		sessionType = "video"
	}
	if meetingURL != "" && !isGoogleMeetURL(meetingURL) {
		writeError(w, http.StatusBadRequest, errors.New("link meeting harus berupa link Google Meet (meet.google.com). Kosongkan untuk membuat otomatis"))
		return
	}
	if sessionType == "video" && meetingURL == "" {
		opts := s.meetEventOptions(r.Context(), store.CareSession{
			PatientID:        pkg.PatientID,
			ProfessionalID:   pkg.ProfessionalID,
			PatientName:      pkg.PatientName,
			ProfessionalName: pkg.ProfessionalName,
			SessionType:      "video",
			ScheduledAt:      at,
			DurationMinutes:  duration,
		})
		meetURL, eventID, pending, cerr := s.prepareScheduledMeet(r.Context(), pkg.ProfessionalID, opts)
		if cerr != nil {
			// Satu-satunya kegagalan keras: integrasi Google belum dipasang
			// di server (MALVA_GOOGLE_CLIENT_SECRET kosong).
			writeError(w, http.StatusNotImplemented, cerr)
			return
		}
		meetingURL = meetURL
		googleEventID = eventID
		meetPending = pending
	}
	cs, err := s.store.CreateCareSession(r.Context(), store.CareSession{
		PackageID:       &pkg.ID,
		PatientID:       pkg.PatientID,
		ProfessionalID:  pkg.ProfessionalID,
		SessionType:     sessionType,
		ScheduledAt:     at,
		DurationMinutes: duration,
		Status:          "scheduled",
		MeetingURL:      meetingURL,
		GoogleEventID:   googleEventID,
		// Izin eksplisit: sesi video boleh lahir tanpa link (lihat store).
		AllowPendingMeet: meetPending,
	})
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	s.notifyPatient(r, pkg.ProfessionalID, "session_scheduled",
		"Sesi baru dijadwalkan", "Ada sesi baru yang dijadwalkan dengan pasien.",
		map[string]string{"session_id": cs.ID, "patient_id": pkg.PatientID})
	when := cs.ScheduledAt.In(wibLoc).Format("02 Jan 2006 15:04")
	if meetPending {
		// Link belum ada: jangan menjanjikan link yang tidak ada, dan minta
		// profesional membuatnya (hanya dia yang bisa).
		s.notifyPatient(r, pkg.PatientID, "session_scheduled",
			"Sesi berhasil dijadwalkan",
			"Sesi dengan profesional dijadwalkan pada "+when+". Link video akan tersedia sebelum sesi dimulai.",
			map[string]string{"session_id": cs.ID, "meet_pending": "true"})
		s.notifyPatient(r, pkg.ProfessionalID, "session_meet_missing",
			"Buat link Google Meet untuk sesi ini",
			"Sesi video dengan pasien dijadwalkan pada "+when+" tetapi link Meet belum ada. Buka detail sesi lalu tekan \"Buat link Meet\".",
			map[string]string{"session_id": cs.ID, "patient_id": pkg.PatientID, "meet_pending": "true"})
	} else {
		body := "Sesi dengan profesional dijadwalkan pada " + when + "."
		if strings.TrimSpace(cs.MeetingURL) != "" {
			body += " Link video call: " + cs.MeetingURL
		}
		s.notifyPatient(r, pkg.PatientID, "session_scheduled",
			"Sesi berhasil dijadwalkan", body,
			map[string]string{"session_id": cs.ID, "meeting_url": cs.MeetingURL})
	}
	// meet_pending memberi tahu klien bahwa link video menyusul, sehingga UI
	// menampilkan "Menunggu link video" alih-alih tombol "Gabung" kosong.
	writeJSON(w, http.StatusCreated, map[string]any{"session": careSessionForRole(cs, claims.Role), "meet_pending": meetPending})
}

func (s *Server) listCareSessions(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if id := strings.TrimSpace(r.URL.Query().Get("session_id")); id != "" {
		sessions := []store.CareSession{}
		if store.ValidClinicalClientID(id) {
			session, err := s.store.GetCareSession(r.Context(), id)
			if err != nil && !errors.Is(err, sql.ErrNoRows) {
				writeError(w, http.StatusInternalServerError, err)
				return
			}
			if err == nil && ((claims.Role == "professional" && session.ProfessionalID == claims.Subject) ||
				(claims.Role == "patient" && session.PatientID == claims.Subject)) {
				sessions = append(sessions, careSessionForRole(session, claims.Role))
			}
		}
		writeJSON(w, http.StatusOK, map[string]any{"sessions": sessions})
		return
	}
	// scope: upcoming | ongoing | today | past | all (diteruskan apa adanya ke
	// store; store yang memvalidasi). "ongoing" = sesi scheduled yang
	// masih di dalam jendela waktu chat/Meet.
	scope := r.URL.Query().Get("scope")
	if scope == "" {
		scope = "all"
	}
	patientScope := ""
	if claims.Role == "professional" {
		patientScope = r.URL.Query().Get("patient_id")
	}
	sessions, err := s.store.ListCareSessionFeed(r.Context(), claims.Subject, claims.Role, scope, patientScope, 100)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if sessions == nil {
		sessions = []store.CareSession{}
	}
	for i := range sessions {
		sessions[i] = careSessionForRole(sessions[i], claims.Role)
	}
	writeJSON(w, http.StatusOK, map[string]any{"sessions": sessions})
}

func careSessionForRole(session store.CareSession, role string) store.CareSession {
	if role == "patient" {
		session.PrivateNote = ""
	}
	return session
}

func (s *Server) careSessionNoteContext(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	ctx := r.Context()
	if claims.Role != "professional" {
		writeUserError(w, http.StatusForbidden, "Hanya profesional pemilik sesi yang dapat melihat data ini.")
		return
	}
	if !s.requireVerifiedProfessional(w, r, claims) {
		return
	}
	cs, err := s.store.GetCareSession(ctx, r.PathValue("session_id"))
	if err != nil || cs.ProfessionalID != claims.Subject {
		writeUserError(w, http.StatusNotFound, "Sesi tidak ditemukan.")
		return
	}
	if _, err := s.authorizePatientAccess(r, claims, cs.PatientID); err != nil {
		writeUserError(w, http.StatusForbidden, "Pasien tidak terhubung dengan Anda.")
		return
	}
	if !cs.CanManageNoteResourcesAt(clock.Now()) {
		writeUserError(w, http.StatusForbidden, "Waktu pengisian catatan sesi telah berakhir.")
		return
	}
	if cs.Status == "scheduled" {
		access, err := s.store.ChatAccessFor(ctx, cs.PatientID, claims.Subject, "professional")
		if err != nil || !access.InSession || access.SessionID != cs.ID {
			writeUserError(w, http.StatusForbidden, "Sesi klinis tidak aktif.")
			return
		}
	}
	consent, err := s.store.GetPatientDataConsent(ctx, cs.PatientID, claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	goals := []store.Goal{}
	var medications []store.Medication
	if consent.ShareGoals {
		goals, err = s.store.ListGoals(ctx, cs.PatientID, false, "")
		if err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		}
	}
	if consent.ShareMedications {
		medications, err = s.store.ListMedications(ctx, cs.PatientID, 100)
		if err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		}
	}
	if !cs.CanManageNoteResourcesAt(clock.Now()) {
		writeUserError(w, http.StatusForbidden, "Waktu pengisian catatan sesi telah berakhir.")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"goals": goals, "medications": medicationsForResponse(medications)})
}

// updateCareSession: profesional dan pasien mengelola kehadiran atau pembatalan sesi.
func (s *Server) updateCareSession(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	sessionID := r.PathValue("session_id")
	cs, err := s.store.GetCareSession(r.Context(), sessionID)
	if err != nil {
		writeError(w, http.StatusNotFound, errors.New("sesi tidak ditemukan"))
		return
	}
	isPatient := claims.Role == "patient" && claims.Subject == cs.PatientID
	isProf := claims.Role == "professional" && claims.Subject == cs.ProfessionalID
	if !isPatient && !isProf {
		writeUserError(w, http.StatusForbidden, "Anda tidak berhak atas sesi ini.")
		return
	}
	var req updateSessionRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	status := strings.ToLower(strings.TrimSpace(req.Status))
	if status != "" && len(req.PrescriptionItems) > 0 {
		writeUserError(w, http.StatusBadRequest, "Resep hanya dapat disimpan bersama catatan sesi.")
		return
	}

	// Update detail saja (meeting_url / ringkasan / catatan) tanpa ubah status.
	if status == "" {
		if !isProf {
			writeError(w, http.StatusForbidden, errors.New("only professionals can update session detail"))
			return
		}
		if req.MeetingURL != nil && strings.TrimSpace(*req.MeetingURL) != "" && !isGoogleMeetURL(strings.TrimSpace(*req.MeetingURL)) {
			writeError(w, http.StatusBadRequest, errors.New("link meeting harus berupa link Google Meet (meet.google.com). Kosongkan untuk membuat otomatis"))
			return
		}
		var updated store.CareSession
		var noteMessage *store.ChatMessage
		var medicationChangeID string
		if req.SummaryForPatient != nil || req.PrivateNote != nil || len(req.PrescriptionItems) > 0 {
			var rx store.EPrescription
			var prescriptionIntent string
			if len(req.PrescriptionItems) > 0 {
				key := strings.TrimSpace(r.Header.Get("Idempotency-Key"))
				if key == "" || len(key) > 128 || req.PrivateNote == nil {
					writeUserError(w, http.StatusBadRequest, "Resep memerlukan catatan sesi dan kunci penyimpanan.")
					return
				}
				if err := validatePrescriptionRequest(createEPrescriptionRequest{
					Status: "issued", PatientID: cs.PatientID, Items: req.PrescriptionItems, sessionNote: true,
				}); err != nil {
					writeError(w, http.StatusBadRequest, err)
					return
				}
				if !s.requireVerifiedProfessional(w, r, claims) {
					return
				}
				cred, err := s.store.GetProfessionalCredential(r.Context(), claims.Subject)
				if err != nil || !isPsychiatristSpecialization(cred.Specialization) {
					writeUserError(w, http.StatusForbidden, "Resep hanya dapat diterbitkan psikiater terverifikasi.")
					return
				}
				prescriptionIntent = fmt.Sprintf("%x", sha256.Sum256([]byte("session-note:"+sessionID+":"+claims.Subject+":"+key)))
				rx = store.EPrescription{
					Status:  "issued",
					QRToken: generateChatMessageID(),
					SignatureData: map[string]any{
						"str_number":  cred.STRNumber,
						"sip_number":  cred.SIPNumber,
						"sipp_number": cred.SIPPNumber,
						"timestamp":   clock.Now().Format(time.RFC3339),
					},
				}
			}
			items := rxItemsFromRequest(req.PrescriptionItems)
			for i := range items {
				items[i].KeepStock = items[i].MedicationID != nil && !req.PrescriptionItems[i].StockProvided
			}
			updated, medicationChangeID, noteMessage, err = s.store.SaveCareSessionNotes(r.Context(), sessionID, claims.Subject, req.MeetingURL, req.SummaryForPatient, req.PrivateNote, prescriptionIntent, rx, items)
		} else {
			updated, err = s.store.PatchCareSessionDetail(r.Context(), sessionID, req.MeetingURL, nil, nil)
		}
		if errors.Is(err, store.ErrSessionNotesClosed) {
			writeUserError(w, http.StatusForbidden, "Catatan sesi dapat disimpan selama sesi berlangsung hingga 24 jam setelah jadwal sesi berakhir.")
			return
		}
		if errors.Is(err, store.ErrSessionMedicationAccess) {
			writeUserError(w, http.StatusForbidden, "Pasien belum membagikan data obat atau izin peresepan tidak tersedia.")
			return
		}
		if err != nil {
			writeError(w, http.StatusBadRequest, err)
			return
		}
		if medicationChangeID != "" {
			s.publishClinicalChange(cs.PatientID, "medications")
		}
		if noteMessage != nil {
			s.publishChatMessage(*noteMessage, cs.PatientID)
		}
		if noteMessage != nil && updated.SummaryForPatient != "" {
			s.notifyPatient(r, cs.PatientID, "session_summary",
				"Ringkasan sesi tersedia",
				"Profesional membagikan ringkasan sesi terakhirmu.",
				map[string]string{"session_id": sessionID})
		}
		writeJSON(w, http.StatusOK, map[string]any{"session": careSessionForRole(updated, claims.Role)})
		return
	}

	switch {
	case status == "attended" || status == "absent":
		// "Hadir" hanya menandai kehadiran — sesi TIDAK diselesaikan dan
		// earnings TIDAK diakui di sini. Sesi tetap berjalan sampai durasinya
		// habis lalu diselesaikan otomatis oleh sweeper. Guard waktu sama
		// dengan penandaan kehadiran manual (mulai 10 menit sebelum sesi).
		updated, err := s.store.MarkCareSessionAttendance(r.Context(), sessionID, claims.Role, claims.Subject, status)
		if err != nil {
			writeError(w, http.StatusBadRequest, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"session": careSessionForRole(updated, claims.Role)})
		return
	case isProf && (status == "completed" || status == "no_show"):
		updated, err := s.store.UpdateCareSessionStatus(r.Context(), sessionID, status, "", claims.Subject)
		if err != nil {
			writeError(w, http.StatusBadRequest, err)
			return
		}
		if status == "no_show" && updated.PatientAttendance != "attended" {
			s.notifyPatient(r, cs.PatientID, "session_no_show",
				"Sesi tercatat tidak hadir",
				"Kamu tercatat tidak hadir; 1 sesi paket hangus sesuai aturan.",
				map[string]string{"session_id": sessionID})
		}
		writeJSON(w, http.StatusOK, map[string]any{"session": careSessionForRole(updated, claims.Role)})
		return
	case (isProf && status == "cancelled_by_professional") || (isPatient && status == "cancelled_by_patient"):
		reason := strings.TrimSpace(req.CancelReason)
		updated, refund, message, err := s.store.CancelCareSession(r.Context(), sessionID, claims.Role, claims.Subject, reason)
		if err != nil {
			if errors.Is(err, store.ErrCareSessionTerminal) || errors.Is(err, store.ErrCareCancellationEnded) {
				writeUserError(w, http.StatusBadRequest, err.Error())
			} else {
				s.logger.Error("gagal menyimpan pembatalan sesi", "error", err)
				writeUserError(w, http.StatusInternalServerError, "Pembatalan belum tersimpan. Silakan coba lagi.")
			}
			return
		}
		if message != nil {
			recipientID := cs.ProfessionalID
			if isProf {
				recipientID = cs.PatientID
			}
			s.publishChatMessage(*message, recipientID)
			s.cancelMeetEventBestEffort(r.Context(), s.calendar, cs.ProfessionalID, cs.GoogleEventID)
			meta := map[string]string{"session_id": sessionID}
			if isProf {
				body := "Profesional membatalkan sesi terjadwal."
				switch refund.Kind {
				case "credit":
					body += " Kredit sesimu kembali dan dapat dijadwalkan ulang."
				case "refund":
					body += " Pengembalian dana penuh sedang diproses."
				}
				s.notifyPatient(r, cs.PatientID, "session_cancelled_professional", "Sesi dibatalkan profesional", body, meta)
			} else {
				meta["patient_id"] = cs.PatientID
				s.notifyPatient(r, cs.ProfessionalID, "session_cancelled_patient",
					"Pasien membatalkan sesi", "Seorang pasien membatalkan sesi terjadwal.", meta)
			}
		}
		resp := map[string]any{"session": careSessionForRole(updated, claims.Role)}
		if isProf {
			resp["refund"] = refund
		}
		writeJSON(w, http.StatusOK, resp)
		return
	case status == "cancelled_by_professional" || status == "cancelled_by_patient":
		writeUserError(w, http.StatusForbidden, "Anda tidak berhak membatalkan sebagai peran ini.")
		return
	default:
		writeError(w, http.StatusBadRequest, errors.New("status tidak didukung untuk peran ini"))
		return
	}
}

// rescheduleCareSession: pasien >=1 jam sebelum; profesional kapan saja sebelum mulai.
func (s *Server) rescheduleCareSession(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	sessionID := r.PathValue("session_id")
	cs, err := s.store.GetCareSession(r.Context(), sessionID)
	if err != nil {
		writeError(w, http.StatusNotFound, errors.New("sesi tidak ditemukan"))
		return
	}
	isPatient := claims.Role == "patient" && claims.Subject == cs.PatientID
	isProf := claims.Role == "professional" && claims.Subject == cs.ProfessionalID
	if !isPatient && !isProf {
		writeUserError(w, http.StatusForbidden, "Anda tidak berhak atas sesi ini.")
		return
	}
	var req rescheduleSessionRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	at, err := parseWIBDateTime(req.ScheduledAt)
	if err != nil {
		writeError(w, http.StatusBadRequest, errors.New("scheduled_at tidak valid (contoh: 2026-10-20T10:00)"))
		return
	}
	now := clock.Now()
	if isPatient && cs.ScheduledAt.Sub(now) < time.Hour {
		writeError(w, http.StatusBadRequest, errors.New("reschedule pasien minimal 1 jam sebelum sesi"))
		return
	}
	if isProf && !now.Before(cs.ScheduledAt) {
		writeError(w, http.StatusBadRequest, errors.New("sesi sudah lewat, tidak bisa di-reschedule"))
		return
	}
	// Reschedule pasien tidak boleh melewati kedaluwarsa paket.
	if isPatient && cs.PackageID != nil && *cs.PackageID != "" {
		pkg, perr := s.store.GetCarePackage(r.Context(), *cs.PackageID)
		if perr == nil && !at.Before(pkg.ExpiresAt) {
			writeError(w, http.StatusBadRequest, errors.New("jadwal baru melewati masa berlaku paket"))
			return
		}
	}
	// Validasi slot tujuan: jam praktik, hari libur, dan ketersediaan berlaku
	// untuk kedua peran (dulu tidak dicek sama sekali, padahal dialog
	// reschedule profesional sendiri meminta "pilih slot dalam jam praktikmu").
	// Lead time dua jam untuk jadwal BARU hanya diterapkan ke pasien.
	if isProf {
		if verr := s.validateSlotFor(r.Context(), cs.ProfessionalID, sessionServiceCategory(cs), at, max(60, cs.DurationMinutes), false, sessionID); verr != nil {
			writeError(w, http.StatusBadRequest, verr)
			return
		}
	} else if verr := s.validateSlotFor(r.Context(), cs.ProfessionalID, sessionServiceCategory(cs), at, max(60, cs.DurationMinutes), true, sessionID); verr != nil {
		writeError(w, http.StatusBadRequest, verr)
		return
	}
	// Sesi video yang belum punya link (data lama, link penyedia lain, atau
	// sesi yang lahir "menunggu link") dibuatkan ruang pertemuan di jam BARU —
	// bukan jam lama — agar kalender profesional tidak sempat menampilkan slot
	// yang salah.
	//
	// Best-effort: kegagalan Google TIDAK menggagalkan pemindahan jadwal.
	// Pasien tidak boleh terblokir oleh kondisi akun Google profesional; link
	// dibuat menyusul (sweeper pengingat atau manual oleh profesional).
	// Kegagalan tetap TERLIHAT lewat warning di respons + notifikasi.
	updated, err := s.store.RescheduleCareSession(r.Context(), sessionID, at)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	cs = updated
	var warnings []string
	if cs.SessionType == "video" && !isGoogleMeetURL(cs.MeetingURL) {
		if linked, cerr := s.createMeetLinkAt(r.Context(), cs, at); cerr != nil {
			if s.logger != nil {
				s.logger.Warn("gagal menyiapkan link Meet saat reschedule; jadwal tetap dipindahkan",
					"error", cerr, "session", sessionID)
			}
			warnings = append(warnings, meetPendingWarning)
			s.notifyUser(r.Context(), cs.ProfessionalID, "session_meet_missing",
				"Buat link Google Meet untuk sesi ini",
				"Jadwal sesi sudah dipindahkan, tetapi link Meet belum bisa dibuat. Buka detail sesi lalu tekan \"Buat link Meet\".",
				map[string]string{"session_id": sessionID})
		} else {
			updated = linked
			cs = linked
		}
	}
	// Best-effort: perbarui event Google Calendar bila ada. Jadwal sudah
	// tersimpan di DB, jadi kegagalan Google TIDAK menggagalkan reschedule —
	// tetapi kegagalan itu harus TERLIHAT: warning di respons sukses + notifikasi
	// ke profesional (dulu hanya dicatat ke log sehingga senyap bagi pengguna).
	warnings = append(warnings, s.updateMeetEventOnReschedule(r.Context(), s.calendar,
		cs.ProfessionalID, cs.GoogleEventID, at, cs.DurationMinutes)...)
	if len(warnings) > 0 {
		s.notifyUser(r.Context(), cs.ProfessionalID, "session_meet_update_failed",
			"Event Google Calendar gagal diperbarui",
			"Jadwal sesi sudah dipindahkan, tetapi event di Google Calendar gagal diperbarui. Tautkan ulang akun Google atau periksa kalender.",
			map[string]string{"session_id": sessionID})
	}
	other := cs.PatientID
	title := "Sesi di-reschedule profesional"
	if isPatient {
		other = cs.ProfessionalID
		title = "Sesi di-reschedule pasien"
	}
	reschedBody := "Sesi dipindahkan ke " + at.In(wibLoc).Format("02 Jan 2006 15:04") + "."
	reschedPayload := map[string]string{"session_id": sessionID}
	if strings.TrimSpace(updated.MeetingURL) != "" {
		reschedBody += " Link video call: " + updated.MeetingURL
		reschedPayload["meeting_url"] = updated.MeetingURL
	}
	s.notifyPatient(r, other, "session_rescheduled", title,
		reschedBody, reschedPayload)
	resp := map[string]any{"session": careSessionForRole(updated, claims.Role)}
	if len(warnings) > 0 {
		// Sinyal eksplisit ke klien: jadwal tersimpan, sinkronisasi Google gagal.
		resp["warnings"] = warnings
	}
	writeJSON(w, http.StatusOK, resp)
}

// chatPermission: boleh kirim teks? boleh share? sesi berikutnya kapan?
func (s *Server) chatPermission(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, professionalID, err := s.pairIDs(r, claims)
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	access, err := s.store.ChatAccessFor(r.Context(), patientID, professionalID, claims.Role)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"access": access})
}

// listTimeOff / addTimeOff / deleteTimeOff — profesional mengatur hari libur.
func (s *Server) listTimeOff(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	professionalID := claims.Subject
	if claims.Role == "professional" {
		// ok
	} else {
		professionalID = strings.TrimSpace(r.URL.Query().Get("professional_id"))
		if professionalID == "" {
			writeError(w, http.StatusBadRequest, errors.New("professional_id is required"))
			return
		}
	}
	items, err := s.store.ListTimeOff(r.Context(), professionalID, r.URL.Query().Get("from"), r.URL.Query().Get("to"))
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if items == nil {
		items = []store.ProfessionalTimeOff{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"time_off": items})
}

func (s *Server) addTimeOff(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can manage time off"))
		return
	}
	var req timeOffRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	item, err := s.store.AddTimeOff(r.Context(), claims.Subject, req.OffDate, req.Reason)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"time_off": item})
}

func (s *Server) deleteTimeOff(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can manage time off"))
		return
	}
	if err := s.store.DeleteTimeOff(r.Context(), claims.Subject, r.PathValue("id")); err != nil {
		writeError(w, http.StatusNotFound, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}

// getPricing / updatePricing — profesional mengatur harga layanannya sendiri.
func (s *Server) getPricing(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	professionalID := strings.TrimSpace(r.URL.Query().Get("professional_id"))
	if claims.Role == "professional" {
		professionalID = claims.Subject
	}
	if professionalID == "" {
		writeError(w, http.StatusBadRequest, errors.New("professional_id is required"))
		return
	}
	pricing, err := s.store.GetProfessionalPricing(r.Context(), professionalID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"pricing": pricing})
}

func (s *Server) updatePricing(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can update pricing"))
		return
	}
	var req pricingRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	current, err := s.store.GetProfessionalPricing(r.Context(), claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if req.QuickChatPrice != nil {
		current.QuickChatPrice = *req.QuickChatPrice
	}
	if req.QuickVideoPrice != nil {
		current.QuickVideoPrice = *req.QuickVideoPrice
	}
	if req.PackagePrice != nil {
		current.PackagePrice = *req.PackagePrice
	}
	current.ProfessionalID = claims.Subject
	if req.PatientCapacity != nil {
		current.PatientCapacity = nil
		if err := json.Unmarshal(req.PatientCapacity, &current.PatientCapacity); err != nil {
			writeError(w, http.StatusBadRequest, errors.New("patient_capacity harus bilangan bulat atau null"))
			return
		}
		current.PatientCapacitySet = true
		current.KeepExistingPrices = req.QuickChatPrice == nil && req.QuickVideoPrice == nil && req.PackagePrice == nil
	}
	updated, err := s.store.UpsertProfessionalPricing(r.Context(), current)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"pricing": updated})
}

// ============================================================
// REFUND / KREDIT PAKET (WS-2)
// ============================================================

type refundRequest struct {
	Kind   string `json:"kind"`
	Reason string `json:"reason"`
}

// defaultRefundKey menyusun idempotency key default bila klien tidak
// mengirim header Idempotency-Key.
func defaultRefundKey(sessionID, kind string) string {
	return fmt.Sprintf("refund:care_session:%s:%s", strings.TrimSpace(sessionID), kind)
}

// refundCareSession mengeksekusi refund uang (kind=refund) atau mencatat
// kredit (kind=credit) untuk sesi yang dibatalkan profesional.
// RBAC: pasien pemilik / profesional terkait / admin. Idempoten.
func (s *Server) refundCareSession(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	sessionID := r.PathValue("session_id")
	cs, err := s.store.GetCareSession(r.Context(), sessionID)
	if err != nil {
		writeError(w, http.StatusNotFound, errors.New("sesi tidak ditemukan"))
		return
	}
	isPatient := claims.Role == "patient" && claims.Subject == cs.PatientID
	isProf := claims.Role == "professional" && claims.Subject == cs.ProfessionalID
	isAdmin := claims.Role == "admin"
	if !isPatient && !isProf && !isAdmin {
		writeUserError(w, http.StatusForbidden, "Anda tidak berhak atas sesi ini.")
		return
	}
	var req refundRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	kind := strings.ToLower(strings.TrimSpace(req.Kind))
	if kind == "" {
		kind = "credit"
	}
	if kind != "credit" && kind != "refund" {
		writeError(w, http.StatusBadRequest, errors.New("kind harus credit atau refund"))
		return
	}
	// Nilai refund = price / total_sessions (dari paket).
	packageID := ""
	amount := int64(0)
	if cs.PackageID != nil && *cs.PackageID != "" {
		packageID = *cs.PackageID
		pkg, perr := s.store.GetCarePackage(r.Context(), packageID)
		if perr != nil {
			writeError(w, http.StatusInternalServerError, perr)
			return
		}
		amount = pkg.RefundValue
	}

	idemKey := strings.TrimSpace(r.Header.Get("Idempotency-Key"))
	if store.IsCareCancellationLedgerKey(idemKey) {
		writeUserError(w, http.StatusBadRequest, "Kunci refund ini dicadangkan untuk pembatalan.")
		return
	}
	if idemKey == "" {
		idemKey = defaultRefundKey(sessionID, kind)
	}

	if kind == "credit" {
		if cs.PackageID == nil || (cs.Status != "cancelled_by_professional" && cs.Status != "cancelled_by_patient") {
			writeUserError(w, http.StatusBadRequest, "Kredit hanya tersedia untuk pembatalan sesi paket.")
			return
		}
		if existing, found, err := s.store.GetRefundBySessionKind(r.Context(), sessionID, "credit"); err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		} else if found {
			writeJSON(w, http.StatusOK, map[string]any{"refund": existing})
			return
		}
		// Old professional cancellations may predate ledger recording.
		if cs.Status != "cancelled_by_professional" {
			writeUserError(w, http.StatusBadRequest, "Kredit sesi ini tidak tersedia.")
			return
		}
	}

	if kind == "refund" {
		// Refund uang hanya bila sesi dibatalkan profesional.
		if cs.Status != "cancelled_by_professional" {
			writeError(w, http.StatusBadRequest, errors.New("refund uang hanya untuk sesi yang dibatalkan profesional"))
			return
		}
		if amount <= 0 {
			writeError(w, http.StatusBadRequest, errors.New("nilai refund tidak valid (0)"))
			return
		}
		// Cegah double-refund uang: bila sudah ada refund uang untuk sesi ini
		// dengan Idempotency-Key berbeda -> 409.
		if existing, found, qerr := s.store.GetRefundBySessionKind(r.Context(), sessionID, "refund"); qerr != nil {
			writeError(w, http.StatusInternalServerError, qerr)
			return
		} else if found && existing.IdempotencyKey != idemKey {
			writeError(w, http.StatusConflict, errors.New("refund uang untuk sesi ini sudah ada"))
			return
		}
	}

	status := "recorded"
	if kind == "refund" {
		status = "processing"
	}
	refund, err := s.store.RecordRefund(r.Context(), store.CareRefund{
		PackageID:      packageID,
		SessionID:      sessionID,
		PatientID:      cs.PatientID,
		ProfessionalID: cs.ProfessionalID,
		Amount:         amount,
		Kind:           kind,
		Status:         status,
		Reason:         strings.TrimSpace(req.Reason),
		IdempotencyKey: idemKey,
		CreatedBy:      claims.Subject,
	})
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	// Sertakan paket terbaru (remaining + refunded_amount) bila ada.
	resp := map[string]any{"refund": refund}
	if packageID != "" {
		if pkg, perr := s.store.GetCarePackage(r.Context(), packageID); perr == nil {
			resp["package"] = pkg
		}
	}
	if isPatient || isProf {
		other := cs.PatientID
		title := "Refund sesi diproses"
		if isPatient {
			other = cs.ProfessionalID
		}
		s.notifyPatient(r, other, "care_refund_recorded", title,
			"Permintaan refund/kredit sesi tercatat.",
			map[string]string{"session_id": sessionID, "refund_id": refund.ID, "kind": kind})
	}
	writeJSON(w, http.StatusOK, resp)
}

// listCareRefunds mengembalikan riwayat refund/kredit sesuai peran.
func (s *Server) listCareRefunds(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	filter := store.RefundFilter{
		PatientID: strings.TrimSpace(r.URL.Query().Get("patient_id")),
		PackageID: strings.TrimSpace(r.URL.Query().Get("package_id")),
	}
	refunds, err := s.store.ListRefunds(r.Context(), claims.Subject, claims.Role, filter)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if refunds == nil {
		refunds = []store.CareRefund{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"refunds": refunds})
}
