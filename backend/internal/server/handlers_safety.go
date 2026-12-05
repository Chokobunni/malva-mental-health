package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"malva/backend/internal/auth"
	"malva/backend/internal/clock"
	"malva/backend/internal/security"
	"malva/backend/internal/store"
)

// ============================================================
// SAFETY: Emergency Contacts + Crisis Incidents + SOS Blast
// ============================================================

type emergencyContactRequest struct {
	ContactName  string `json:"contact_name"`
	ContactPhone string `json:"contact_phone"`
	Relationship string `json:"relationship"`
	IsDefault    bool   `json:"is_default"`
}

type crisisAlertRequestV2 struct {
	TriggeredBy   string   `json:"triggered_by"`
	PHQ9Q9Score   *int     `json:"phq9_q9_score"`
	Latitude      *float64 `json:"latitude"`
	Longitude     *float64 `json:"longitude"`
	Message       string   `json:"message"`
	ContactPhones []string `json:"contact_phones,omitempty"`
}

type resolveCrisisRequest struct {
	ResolutionNotes string `json:"resolution_notes"`
}

func validateIndonesianPhone(phone string) bool {
	ph := strings.TrimSpace(strings.ReplaceAll(phone, " ", ""))
	ph = strings.ReplaceAll(ph, "-", "")
	ph = strings.ReplaceAll(ph, "(", "")
	ph = strings.ReplaceAll(ph, ")", "")
	ph = strings.TrimPrefix(ph, "+")
	if len(ph) < 9 || len(ph) > 15 {
		return false
	}
	if !strings.HasPrefix(ph, "0") && !strings.HasPrefix(ph, "62") {
		return false
	}
	for _, c := range ph {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

func (s *Server) listEmergencyContacts(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	contacts, err := s.store.ListEmergencyContacts(r.Context(), claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"contacts": contacts})
}

func (s *Server) createEmergencyContact(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req emergencyContactRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid request body"})
		return
	}

	// Validasi input dulu (fail-fast) sebelum menyentuh store.
	name := strings.TrimSpace(req.ContactName)
	phone := strings.TrimSpace(req.ContactPhone)
	if name == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "contact_name is required"})
		return
	}
	name = security.SanitizeText(name)
	if name == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "contact_name is required"})
		return
	}
	if len(name) > 100 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "contact_name maksimal 100 karakter"})
		return
	}
	if !validateIndonesianPhone(phone) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "format nomor telepon tidak valid (gunakan 08xxxxxxxxxx atau 62xxxxxxxxxx)"})
		return
	}
	if len(strings.TrimSpace(req.Relationship)) > 50 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "relationship maksimal 50 karakter"})
		return
	}

	count, err := s.store.CountEmergencyContacts(r.Context(), claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if count >= 5 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Maksimal 5 kontak darurat per pasien"})
		return
	}

	c := store.EmergencyContact{
		PatientID:    claims.Subject,
		ContactName:  name,
		ContactPhone: phone,
		Relationship: security.SanitizeText(strings.TrimSpace(req.Relationship)),
		IsDefault:    req.IsDefault,
	}

	created, err := s.store.CreateEmergencyContact(r.Context(), c)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]interface{}{"contact": created})
}

func (s *Server) deleteEmergencyContact(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	contactID := r.PathValue("id")
	if err := s.store.DeleteEmergencyContact(r.Context(), claims.Subject, contactID); err != nil {
		writeError(w, http.StatusNotFound, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
}

// updateEmergencyContact mengubah nama/nomor/hubungan kontak milik pasien.
func (s *Server) updateEmergencyContact(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	contactID := r.PathValue("id")
	var req emergencyContactRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid request body"})
		return
	}
	name := strings.TrimSpace(req.ContactName)
	phone := strings.TrimSpace(req.ContactPhone)
	if name == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "contact_name is required"})
		return
	}
	name = security.SanitizeText(name)
	if name == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "contact_name is required"})
		return
	}
	if len(name) > 100 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "contact_name maksimal 100 karakter"})
		return
	}
	if !validateIndonesianPhone(phone) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "format nomor telepon tidak valid (gunakan 08xxxxxxxxxx atau 62xxxxxxxxxx)"})
		return
	}
	if len(strings.TrimSpace(req.Relationship)) > 50 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "relationship maksimal 50 karakter"})
		return
	}

	// Beralih ke default: reset default lama lalu set.
	if req.IsDefault {
		if err := s.store.ClearDefaultEmergencyContact(r.Context(), claims.Subject); err != nil {
			writeError(w, http.StatusInternalServerError, err)
			return
		}
	}

	c := store.EmergencyContact{
		ID:           contactID,
		PatientID:    claims.Subject,
		ContactName:  name,
		ContactPhone: phone,
		Relationship: security.SanitizeText(strings.TrimSpace(req.Relationship)),
		IsDefault:    req.IsDefault,
	}
	if err := s.store.UpdateEmergencyContact(r.Context(), c); err != nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "contact not found"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"contact": c})
}

// handleCrisisAlertV2 menerima SOS + persist + notifikasi high-priority + blast ke kontak.
func (s *Server) handleCrisisAlertV2(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	// Rate-limit: 1x per 10 menit per pasien (anti-spam)
	if !s.limits.allow(claims.Subject + ":sos") {
		writeJSON(w, http.StatusTooManyRequests,
			map[string]string{"error": "Terlalu sering mengirim SOS. Tunggu 10 menit."})
		return
	}

	var req crisisAlertRequestV2
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid request body"})
		return
	}

	if req.Latitude != nil && req.Longitude != nil {
		if !s.validateLatLng(*req.Latitude, *req.Longitude) {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Invalid coordinates"})
			return
		}
	}

	triggeredBy := req.TriggeredBy
	if triggeredBy == "" {
		triggeredBy = "sos_button"
	}
	if !s.validTriggeredBy(triggeredBy) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid triggered_by"})
		return
	}

	inc := store.CrisisIncident{
		PatientID:   claims.Subject,
		TriggeredBy: triggeredBy,
		PHQ9Q9Score: req.PHQ9Q9Score,
		Latitude:    req.Latitude,
		Longitude:   req.Longitude,
	}

	created, err := s.store.CreateCrisisIncident(r.Context(), inc)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}

	// Ambil nama tampilan pasien sekali di sini — dipakai baik untuk broadcast
	// realtime ke profesional maupun pesan WhatsApp ke kontak darurat.
	// Sebelumnya broadcast memakai claims.Subject (UUID), sehingga profesional
	// melihat ID acak alih-alih nama pasien saat notifikasi krisis masuk.
	patientName := claims.Subject
	if u, err := s.store.GetUserByID(r.Context(), claims.Subject); err == nil && u.DisplayName != "" {
		patientName = u.DisplayName
	}

	// Broadcast crisis alert ke hub (profesionals terpantau real-time)
	event := map[string]interface{}{
		"type": "crisis_alert",
		"data": map[string]interface{}{
			"incident_id":   created.ID,
			"patient_id":    claims.Subject,
			"patient_name":  patientName,
			"triggered_by":  triggeredBy,
			"phq9_q9_score": req.PHQ9Q9Score,
			"latitude":      req.Latitude,
			"longitude":     req.Longitude,
			"message":       req.Message,
			"timestamp":     clock.Now().Format(time.RFC3339),
		},
	}
	s.hub.Broadcast(event)

	// Blast ke kontak: kirim WhatsApp SUNGGUHAN via Fonnte lalu catat status
	// sesuai hasil nyata gateway. Berjalan di background karena request
	// context dibatalkan setelah handler return.
	deliveryConfigured := s.sos != nil
	channel := "whatsapp"
	status := "queued"
	if !deliveryConfigured {
		channel = "none"
		status = "unconfigured"
	}
	go func(patientID, pName, incidentID, channel string, lat, lng *float64, filterPhones []string) {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		contacts, listErr := s.store.ListEmergencyContacts(ctx, patientID)
		if listErr != nil {
			s.logger.Error("sos list contacts failed", "error", listErr)
		}
		// Bila pasien memilih kontak tertentu (contact_phones tidak kosong),
		// hanya kirim ke kontak yang nomornya ada di daftar pilihan. Kontak
		// lain dilewati tanpa error — ini bukan kegagalan, melainkan pilihan
		// eksplisit pasien.
		filterSet := make(map[string]bool, len(filterPhones))
		for _, ph := range filterPhones {
			filterSet[strings.TrimSpace(ph)] = true
		}
		hasFilter := len(filterSet) > 0
		sentCount := 0
		for _, contact := range contacts {
			if hasFilter && !filterSet[strings.TrimSpace(contact.ContactPhone)] {
				continue
			}
			blastID, err := s.store.CreateSOSBlastLog(ctx, incidentID, contact.ContactPhone, channel)
			if err != nil {
				s.logger.Error("sos blast create failed", "error", err)
				continue
			}
			msgBody := fmt.Sprintf(
				"HALO %s, %s sedang mengalami krisis kesehatan mental. Mohon segera hubungi. %s",
				contact.ContactName,
				pName,
				mapLink(lat, lng),
			)
			if !deliveryConfigured {
				// Tidak ada transport: jangan pernah menandai 'sent'.
				if uerr := s.store.UpdateSOSBlastStatus(ctx, blastID, "failed", ""); uerr != nil {
					s.logger.Error("sos blast update failed", "error", uerr)
				}
				continue
			}
			msgID, sendErr := s.sos.Send(ctx, contact.ContactPhone, msgBody)
			if sendErr != nil {
				s.logger.Error("sos blast send failed", "contact", contact.ContactName, "error", sendErr)
				if uerr := s.store.UpdateSOSBlastStatus(ctx, blastID, "failed", ""); uerr != nil {
					s.logger.Error("sos blast update failed", "error", uerr)
				}
				if aerr := s.store.AddAuditLog(ctx, patientID, patientID, "sos_blast.failed", "sos_blast_log", blastID,
					map[string]any{"error": sendErr.Error(), "contact": contact.ContactName}); aerr != nil {
					s.logger.Error("sos audit failed", "error", aerr)
				}
				continue
			}
			sentCount++
			if uerr := s.store.UpdateSOSBlastStatus(ctx, blastID, "sent", msgID); uerr != nil {
				s.logger.Error("sos blast update failed", "error", uerr)
			}
			if aerr := s.store.AddAuditLog(ctx, patientID, patientID, "sos_blast.whatsapp", "sos_blast_log", blastID,
				map[string]any{"message": msgBody, "contact": contact.ContactName, "message_id": msgID}); aerr != nil {
				s.logger.Error("sos audit failed", "error", aerr)
			}
		}
		_ = s.store.AddAuditLog(ctx, patientID, patientID, "crisis_alert.sos", "crisis_incidents", incidentID,
			map[string]any{
				"contacts_count": len(contacts),
				"sent_count":     sentCount,
				"channel":        channel,
				"triggered_by":   triggeredBy,
			})
	}(claims.Subject, patientName, created.ID, channel, created.Latitude, created.Longitude, req.ContactPhones)

	// Status jujur: pesan baru masuk antrean kirim, belum tentu terkirim.
	// Status per kontak bisa dipantau lewat GET /v1/sos-blast-status.
	writeJSON(w, http.StatusCreated, map[string]interface{}{
		"incident_id":         created.ID,
		"status":              status,
		"channel":             channel,
		"delivery_configured": deliveryConfigured,
		"incident":            created,
	})
}

func mapLink(lat, lng *float64) string {
	if lat == nil || lng == nil {
		return ""
	}
	return fmt.Sprintf("https://maps.google.com/?q=%.5f,%.5f", *lat, *lng)
}

func (s *Server) validTriggeredBy(t string) bool {
	switch t {
	case "screening", "sos_button", "manual", "phq9_q9", "silent_sos":
		return true
	}
	return false
}

func (s *Server) validateLatLng(lat, lng float64) bool {
	return lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180
}

func (s *Server) listCrisisIncidents(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	limit := parseQueryInt(r, "limit", 20, 100)
	incidents, err := s.store.ListCrisisIncidents(r.Context(), patientID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"incidents": incidents})
}

// listCrisisIncidentLog — feed kronologis read-only untuk profesional: gabungan
// insiden SOS + flag krisis screening dari SEMUA pasien yang terhubung aktif.
// Satu permintaan untuk seluruh himpunan (bukan N per pasien).
func (s *Server) listCrisisIncidentLog(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("hanya profesional yang dapat mengakses crisis incident log"))
		return
	}
	limit := parseQueryInt(r, "limit", 50, 200)
	feed, err := s.store.ListCrisisIncidentLog(r.Context(), claims.Subject, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, feed)
}

func (s *Server) resolveCrisisIncident(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req resolveCrisisRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid request body"})
		return
	}
	// resolution_notes OPSIONAL. Profesional tidak boleh dipaksa menulis
	// feedback per-item; resolusi tanpa catatan diperbolehkan. Catatan yang
	// dikirim tetap disimpan apa adanya.
	incidentID := r.PathValue("id")
	switch claims.Role {
	case "professional":
		incident, err := s.store.GetCrisisIncident(r.Context(), incidentID)
		if err != nil {
			writeError(w, http.StatusNotFound, err)
			return
		}
		linked, err := s.store.ProfessionalLinkedToPatient(r.Context(), claims.Subject, incident.PatientID)
		if err != nil || !linked {
			writeError(w, http.StatusForbidden, errors.New("professional is not linked to this patient"))
			return
		}
	case "patient":
		incident, err := s.store.GetCrisisIncident(r.Context(), incidentID)
		if err != nil {
			writeError(w, http.StatusNotFound, err)
			return
		}
		// IDOR guard: pasien hanya boleh menandai selesai insiden miliknya
		// sendiri. Tanpa pemeriksaan ini, pasien mana pun bisa memanggil
		// endpoint ini untuk insiden pasien LAIN dan mematikan alarm SOS-nya.
		// Pasien tetap boleh menyelesaikan insidennya sendiri (alur "saya aman").
		if incident.PatientID != claims.Subject {
			writeError(w, http.StatusForbidden, errors.New("patient can only resolve their own crisis incident"))
			return
		}
	default:
		// Role lain (mis. admin) tidak berwenang menyelesaikan insiden lewat
		// jalur pasien/profesional ini.
		writeError(w, http.StatusForbidden, errors.New("only the patient or a linked professional can resolve a crisis incident"))
		return
	}
	resolved, err := s.store.ResolveCrisisIncident(r.Context(), incidentID, claims.Subject, req.ResolutionNotes)
	if err != nil {
		writeError(w, http.StatusNotFound, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"incident": resolved})
}

func (s *Server) listBlastStatus(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeUserError(w, http.StatusForbidden, "Hanya pasien pemilik SOS yang dapat melihat status pengiriman.")
		return
	}
	incidentID := r.URL.Query().Get("incident_id")
	if incidentID == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "incident_id is required"})
		return
	}
	incident, err := s.store.GetCrisisIncident(r.Context(), incidentID)
	if err != nil {
		writeUserError(w, http.StatusNotFound, "Insiden SOS tidak ditemukan.")
		return
	}
	if incident.PatientID != claims.Subject {
		writeUserError(w, http.StatusForbidden, "Status SOS hanya tersedia untuk pemilik insiden.")
		return
	}
	status, err := s.store.SOSBlastStatusForIncident(r.Context(), incidentID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"blast": status})
}

// ============================================================
// PROFESSIONAL: Credentials + Doctor Discovery
// ============================================================

type uploadCredentialsRequest struct {
	STRNumber         string                   `json:"str_number"`
	SIPNumber         string                   `json:"sip_number"`
	SIPPNumber        string                   `json:"sipp_number"`
	Specialization    string                   `json:"specialization"`
	SubSpecialties    []string                 `json:"sub_specialties"`
	HospitalLat       *float64                 `json:"hospital_lat"`
	HospitalLng       *float64                 `json:"hospital_lng"`
	HospitalName      string                   `json:"hospital_name"`
	AddressDetails    string                   `json:"address_details"`
	IsBPJSSupported   bool                     `json:"is_bpjs_supported"`
	PracticeLocations []store.PracticeLocation `json:"practice_locations"`
	PhotoIntroURL     string                   `json:"photo_intro_url"`
	VideoIntroURL     string                   `json:"video_intro_url"`
	Bio               string                   `json:"bio"`
	Education         []interface{}            `json:"education"`
	DocumentURL       string                   `json:"document_url"`
}

// mergeCredentialPreserving menyusun kredensial yang akan disimpan dari
// permintaan klien, sambil MEMPERTAHANKAN field yang tidak dikirim form
// editor profesional.
//
// Fungsi ini MURNI (tanpa database) supaya aturan "jangan hapus data yang
// tidak dikirim" bisa diuji langsung. Nilai dari klien SELALU menang; nilai
// lama hanya dipakai bila klien tidak mengirim apa pun.
//
// Aturan (bug 28 Okt 2026):
//   - hospital_lat/lng: form editor tidak punya kolom koordinat. Tanpa
//     fallback ini, setiap "Simpan Profil" menghapus koordinat faskes dan
//     profesional hilang dari direktori pasien.
//   - document_url: form editor tidak mengirimnya; string kosong tidak boleh
//     menghapus dokumen lisensi yang sudah diunggah.
//   - photo_intro_url / video_intro_url: string kosong tidak boleh menimpa
//     foto/video lama. Bila diteruskan, UpsertProfessionalCredential akan
//     mengganti foto lama dengan avatar DiceBear default.
//   - years_experience / price_from: diisi admin, tidak dikirim form editor.
//
// Catatan: UserID sengaja TIDAK diisi di sini — pemanggil menetapkannya dari
// klaim autentikasi agar tidak bisa dipalsukan lewat body request.
func mergeCredentialPreserving(existing store.ProfessionalCredential, req uploadCredentialsRequest) store.ProfessionalCredential {
	merged := store.ProfessionalCredential{
		STRNumber:       req.STRNumber,
		SIPNumber:       req.SIPNumber,
		SIPPNumber:      req.SIPPNumber,
		Specialization:  req.Specialization,
		SubSpecialties:  req.SubSpecialties,
		HospitalLat:     req.HospitalLat,
		HospitalLng:     req.HospitalLng,
		HospitalName:    req.HospitalName,
		AddressDetails:  req.AddressDetails,
		IsBPJSSupported: req.IsBPJSSupported,
		PhotoIntroURL:   req.PhotoIntroURL,
		VideoIntroURL:   req.VideoIntroURL,
		Bio:             req.Bio,
		Education:       req.Education,
		DocumentURL:     req.DocumentURL,
		YearsExperience: existing.YearsExperience,
		PriceFrom:       existing.PriceFrom,
	}
	// Koordinat: hanya field yang nil yang diisi dari data lama.
	if merged.HospitalLat == nil {
		merged.HospitalLat = existing.HospitalLat
	}
	if merged.HospitalLng == nil {
		merged.HospitalLng = existing.HospitalLng
	}
	if req.PracticeLocations != nil {
		merged.PracticeLocations = req.PracticeLocations
		merged.HospitalName, merged.AddressDetails, merged.IsBPJSSupported = "", "", false
		if len(req.PracticeLocations) > 0 {
			primary := req.PracticeLocations[0]
			merged.HospitalName, merged.AddressDetails = primary.Name, primary.Address
			for _, location := range req.PracticeLocations {
				merged.IsBPJSSupported = merged.IsBPJSSupported || location.AcceptsBPJS
			}
		}
		if len(req.PracticeLocations) == 0 || (req.HospitalLat == nil &&
			(strings.TrimSpace(existing.HospitalName) != merged.HospitalName ||
				strings.TrimSpace(existing.AddressDetails) != merged.AddressDetails)) {
			merged.HospitalLat, merged.HospitalLng = nil, nil
		}
	}
	// Dokumen lisensi: pertahankan bila request mengosongkannya.
	if strings.TrimSpace(merged.DocumentURL) == "" {
		merged.DocumentURL = existing.DocumentURL
	}
	// Foto/video intro: pertahankan bila request mengosongkan DAN nilai lama ada.
	if strings.TrimSpace(merged.PhotoIntroURL) == "" &&
		strings.TrimSpace(existing.PhotoIntroURL) != "" {
		merged.PhotoIntroURL = existing.PhotoIntroURL
	}
	if strings.TrimSpace(merged.VideoIntroURL) == "" &&
		strings.TrimSpace(existing.VideoIntroURL) != "" {
		merged.VideoIntroURL = existing.VideoIntroURL
	}
	return merged
}

func (s *Server) uploadCredentials(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "Only professionals can upload credentials"})
		return
	}
	var req uploadCredentialsRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid request body"})
		return
	}
	if req.Specialization == "" {
		req.Specialization = "M.Psi"
	}
	if !validSpecialization(req.Specialization) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "specialization tidak dikenal (contoh: Sp.KJ, M.Psi)"})
		return
	}

	// Pertahankan harga & pengalaman yang diset admin agar tidak ter-nol-kan
	// saat profesional memperbarui kredensialnya sendiri (lihat
	// mergeCredentialPreserving).
	var existing store.ProfessionalCredential
	hasExisting := false
	if cur, err := s.store.GetProfessionalCredential(r.Context(), claims.Subject); err == nil {
		existing = cur
		hasExisting = true
	}
	if len(req.PracticeLocations) > 20 {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Maksimal 20 tempat praktik."})
		return
	}
	for i := range req.PracticeLocations {
		location := &req.PracticeLocations[i]
		location.Name = strings.TrimSpace(location.Name)
		location.Address = strings.TrimSpace(location.Address)
		legacyLocation := i == 0 && (location.Name != "" || location.Address != "") &&
			location.Name == strings.TrimSpace(existing.HospitalName) &&
			location.Address == strings.TrimSpace(existing.AddressDetails)
		if (!legacyLocation && (location.Name == "" || location.Address == "")) ||
			len(location.Name) > 500 || len(location.Address) > 2000 {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Isi nama dan alamat untuk setiap tempat praktik."})
			return
		}
	}

	// ------------------------------------------------------------
	// Pertahankan field yang TIDAK dikirim oleh form editor profesional.
	//
	// Form editor (lib/src/screens/professional_profile_editor_screen.dart)
	// tidak punya kolom koordinat faskes maupun dokumen lisensi, sehingga
	// request selalu datang dengan hospital_lat/lng = null dan
	// document_url = "". Tanpa penjagaan ini, setiap "Simpan Profil"
	// MENGHAPUS koordinat faskes — dan profesional tanpa koordinat hilang
	// dari "Cari Profesional" (bug 28 Okt 2026, sisi pasien).
	// ------------------------------------------------------------
	merged := mergeCredentialPreserving(existing, req)
	merged.UserID = claims.Subject
	// Koordinat faskes harus dikirim BERPASANGAN oleh klien.
	//
	// Pemeriksaan dilakukan pada REQUEST (sebelum fallback), bukan setelahnya:
	// bila klien hanya mengirim salah satu, fallback akan mengisi pasangannya
	// dari data lama sehingga terbentuk koordinat HIBRIDA (lat baru + lng lama)
	// yang tampak valid padahal salah — mis. lat Surabaya dengan lng Jakarta.
	// Memeriksa setelah fallback juga akan memblokir simpan profil untuk data
	// lama yang terlanjur setengah jadi, jadi bukan pilihan yang aman.
	if (req.HospitalLat == nil) != (req.HospitalLng == nil) {
		writeJSON(w, http.StatusBadRequest, map[string]string{
			"error": "Koordinat faskes harus dikirim berpasangan (lat dan lng).",
		})
		return
	}
	// Validasi koordinat efektif (setelah fallback ke nilai lama).
	if merged.HospitalLat != nil && merged.HospitalLng != nil {
		if !s.validateLatLng(*merged.HospitalLat, *merged.HospitalLng) {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "Invalid hospital coordinates"})
			return
		}
	}
	// Aturan bisnis MENGIKAT: 1 STR/SIP = 1 akun profesional. Menyimpan profil
	// dengan nomor milik akun lain harus ditolak — termasuk saat pemanggil
	// mencoba "menukar" nomor ke akunnya sendiri. Nomornya sendiri tetap boleh
	// disimpan ulang (excludeUserID = pemanggil).
	if err := s.rejectTakenProfessionalIdentifier(r, merged.STRNumber, merged.SIPNumber, claims.Subject); err != nil {
		writeProfessionalError(w, err)
		return
	}
	// Profesional yang sebelumnya DITOLAK lalu memperbaiki STR/SIP/SIPP/dokumen
	// perlu masuk kembali ke antrean review admin. Status VERIFIED sengaja
	// TIDAK PERNAH di-reset di sini — lihat catatan pada
	// UpsertProfessionalCredential: reset status adalah akar bug hilangnya
	// profesional dari daftar pasien.
	needsReview := hasExisting && existing.VerificationStatus == "REJECTED" &&
		(strings.TrimSpace(req.STRNumber) != existing.STRNumber ||
			strings.TrimSpace(req.SIPNumber) != existing.SIPNumber ||
			strings.TrimSpace(req.SIPPNumber) != existing.SIPPNumber ||
			strings.TrimSpace(merged.DocumentURL) != existing.DocumentURL)
	cred, err := s.store.UpsertProfessionalCredential(r.Context(), merged)
	if err != nil {
		writeProfessionalError(w, err)
		return
	}
	// Bila STR/SIP/SIPP/dokumen diperbaiki setelah ditolak, buka kembali review.
	if needsReview {
		if err := s.store.ReopenCredentialReview(r.Context(), claims.Subject); err != nil {
			s.logger.Warn("gagal membuka ulang review kredensial", "error", err, "user", claims.Subject)
		} else if refreshed, gerr := s.store.GetProfessionalCredential(r.Context(), claims.Subject); gerr == nil {
			cred = refreshed
		}
	}
	// Siarkan perubahan profil (foto/video intro) ke pasien terhubung agar
	// tampilan di sisi pasien ikut terbarui tanpa refresh manual.
	s.broadcastProfessionalProfileUpdate(r.Context(), claims.Subject)
	writeJSON(w, http.StatusCreated, map[string]interface{}{
		"credential":          cred,
		"verification_status": cred.VerificationStatus,
	})
}

func (s *Server) getMyCredentials(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	cred, err := s.store.GetProfessionalCredential(r.Context(), claims.Subject)
	if err != nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "No credentials submitted yet"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"credential": cred})
}

func (s *Server) searchDoctors(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	_ = claims
	params := store.DoctorSearchParams{Limit: parseQueryInt(r, "limit", 50, 100)}
	if v := r.URL.Query().Get("patient_lat"); v != "" {
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			params.PatientLat = &f
		}
	}
	if v := r.URL.Query().Get("patient_lng"); v != "" {
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			params.PatientLng = &f
		}
	}
	params.Specialization = r.URL.Query().Get("specialization")
	params.SortBy = r.URL.Query().Get("sort_by")
	if v := r.URL.Query().Get("max_price"); v != "" {
		if p, err := strconv.ParseInt(v, 10, 64); err == nil {
			params.MaxPrice = &p
		}
	}
	if v := r.URL.Query().Get("max_km"); v != "" {
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			params.MaxKM = &f
		}
	}
	// Klien mengirim is_bpjs_supported (is_bpjs dipertahankan sebagai alias).
	if v := r.URL.Query().Get("is_bpjs_supported"); v != "" {
		b := v == "true" || v == "1"
		params.IsBPJSSupported = &b
	} else if v := r.URL.Query().Get("is_bpjs"); v != "" {
		b := v == "true" || v == "1"
		params.IsBPJSSupported = &b
	}

	results, err := s.store.SearchDoctors(r.Context(), params)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"doctors": results})
}

func (s *Server) getDoctorProfile(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Subject == "" && r.Header.Get("Authorization") != "" {
		if verified, err := s.claimsFromRequest(r); err == nil {
			claims = verified
		}
	}
	var patientID string
	if claims.Role == "patient" {
		patientID = claims.Subject
	}
	userID := r.PathValue("user_id")
	if userID == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "user_id is required"})
		return
	}
	cred, err := s.store.GetProfessionalCredential(r.Context(), userID)
	if err != nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "Doctor not found or not verified"})
		return
	}
	if cred.VerificationStatus != "VERIFIED" {
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "Doctor profile not publicly available until verified"})
		return
	}
	packages, _ := s.store.ListServicePackages(r.Context(), userID)
	scheduleSettings, err := s.store.GetProfessionalScheduleSettings(r.Context(), userID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	pricing, _ := s.store.GetProfessionalPricing(r.Context(), userID)
	remainingSlots, canRenew, canResume, err := s.store.PackagePatientAvailability(r.Context(), userID, patientID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	reviews, _ := s.store.ListDoctorReviews(r.Context(), userID, 10)
	if reviews == nil {
		reviews = []store.DoctorReview{}
	}
	rating, _ := s.store.DoctorRating(r.Context(), userID)
	profile := map[string]interface{}{
		"credential":              cred,
		"packages":                packages,
		"schedules":               scheduleSettings.Schedules,
		"use_primary_schedule":    scheduleSettings.UsePrimarySchedule,
		"pricing":                 pricing,
		"reviews":                 reviews,
		"rating":                  rating,
		"remaining_patient_slots": remainingSlots,
		"can_renew_package":       canRenew,
		"can_resume_package":      canResume,
	}
	if birth, gender, err := s.store.ProfessionalDemographics(r.Context(), userID); err == nil {
		if gender != "" {
			profile["gender"] = gender
		}
		if years, ok := professionalAge(birth, clock.Now()); ok {
			profile["age_years"] = years
		}
	}
	writeJSON(w, http.StatusOK, profile)
}

func professionalAge(date string, today time.Time) (int, bool) {
	birth, err := time.ParseInLocation("2006-01-02", date, clock.Location())
	if err != nil || birth.After(today) {
		return 0, false
	}
	years := today.Year() - birth.Year()
	if today.Month() < birth.Month() || (today.Month() == birth.Month() && today.Day() < birth.Day()) {
		years--
	}
	return years, true
}

func (s *Server) getDoctorAvailableSlots(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	w.Header().Set("Cache-Control", "private, no-store")
	_ = claims
	userID := r.PathValue("user_id")
	dateStr := r.URL.Query().Get("date")
	if dateStr == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "date is required (YYYY-MM-DD)"})
		return
	}
	target, err := time.ParseInLocation("2006-01-02", dateStr, wibLoc)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid date format"})
		return
	}

	category := r.URL.Query().Get("service_category")
	if category != "" && !store.IsScheduleCategory(category) {
		writeError(w, http.StatusBadRequest, errors.New("service_category tidak valid"))
		return
	}
	var categories []string
	if category != "" {
		categories = append(categories, category)
	}
	schedules, err := s.store.ListActiveSchedulesForProfessional(r.Context(), userID, categories...)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	// Hari libur profesional: tidak ada slot sama sekali.
	off, err := s.store.ListTimeOff(r.Context(), userID, dateStr, dateStr)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if len(off) > 0 {
		writeJSON(w, http.StatusOK, map[string]interface{}{
			"slots": []interface{}{}, "date": dateStr, "off": true,
		})
		return
	}
	nowWIB := clock.Now()

	slots := make([]interface{}, 0)
	candidateTimes, candidateDurations := scheduleSlotStarts(schedules, target, category == "")
	for _, at := range candidateTimes {
		slots = append(slots, map[string]interface{}{
			"time":      at.Format("15:04"),
			"available": patientBookingSlotAvailable(at, nowWIB, s.cfg.DisableBookingLeadTime),
		})
	}
	booked, err := s.store.CountBookedSessions(r.Context(), userID, candidateTimes, candidateDurations...)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	for i, at := range candidateTimes {
		if booked[strconv.FormatInt(at.Unix(), 10)] {
			slots[i].(map[string]interface{})["available"] = false
		}
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"slots": slots, "date": dateStr})
}

// getDoctorAvailability ringkasan 14 hari ke depan: hari praktik, libur,
// dan jumlah slot bebas (tanpa rincian jam).
func (s *Server) getDoctorAvailability(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	w.Header().Set("Cache-Control", "private, no-store")
	_ = claims
	userID := r.PathValue("user_id")
	if userID == "" {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "user_id is required"})
		return
	}
	category := r.URL.Query().Get("service_category")
	if category != "" && !store.IsScheduleCategory(category) {
		writeError(w, http.StatusBadRequest, errors.New("service_category tidak valid"))
		return
	}
	var categories []string
	if category != "" {
		categories = append(categories, category)
	}
	schedules, err := s.store.ListActiveSchedulesForProfessional(r.Context(), userID, categories...)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	nowWIB := clock.Now()
	startDate := time.Date(nowWIB.Year(), nowWIB.Month(), nowWIB.Day(), 0, 0, 0, 0, wibLoc)
	endDate := startDate.AddDate(0, 0, 13)

	// Satu query untuk hari libur seluruh 14 hari (sebelumnya satu query per hari).
	offDates := map[string]bool{}
	offs, err := s.store.ListTimeOff(r.Context(), userID,
		startDate.Format("2006-01-02"), endDate.Format("2006-01-02"))
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	for _, o := range offs {
		offDates[o.OffDate] = true
	}

	// Kumpulkan slot unik untuk pemeriksaan konflik lintas layanan.
	candidates := make([][]time.Time, 14)
	allTimes := make([]time.Time, 0, 128)
	allDurations := make([]int, 0, 128)
	for i := 0; i < 14; i++ {
		day := startDate.AddDate(0, 0, i)
		if offDates[day.Format("2006-01-02")] {
			continue
		}
		times, durations := scheduleSlotStarts(schedules, day, category == "")
		for j, at := range times {
			if !patientBookingSlotAvailable(at, nowWIB, s.cfg.DisableBookingLeadTime) {
				continue
			}
			candidates[i] = append(candidates[i], at)
			allTimes = append(allTimes, at)
			allDurations = append(allDurations, durations[j])
		}
	}

	// Langkah 2 — satu query untuk semua slot terisi. Sebelumnya IsSlotBooked
	// dipanggil per slot, sehingga satu permintaan ketersediaan bisa menembak
	// ±224 query ke database dan menjadikan endpoint ini yang paling berat.
	booked, err := s.store.CountBookedSessions(r.Context(), userID, allTimes, allDurations...)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}

	// Langkah 3 — susun respons dari hasil dua langkah di atas.
	days := make([]interface{}, 0, 14)
	for i := 0; i < 14; i++ {
		day := startDate.AddDate(0, 0, i)
		dateStr := day.Format("2006-01-02")
		freeSlots := 0
		for _, slotTime := range candidates[i] {
			if !booked[strconv.FormatInt(slotTime.Unix(), 10)] {
				freeSlots++
			}
		}
		days = append(days, map[string]interface{}{
			"date":        dateStr,
			"day_of_week": int(day.Weekday()),
			"off":         offDates[dateStr],
			"free_slots":  freeSlots,
		})
	}
	writeJSON(w, http.StatusOK, map[string]interface{}{"days": days})
}

func scheduleSlotStarts(schedules []store.ProfessionalSchedule, day time.Time, union bool) ([]time.Time, []int) {
	parseMinutes := func(value string) (int, bool) {
		value = strings.TrimSpace(value)
		for _, layout := range []string{"15:04:05", "15:04"} {
			if at, err := time.ParseInLocation(layout, value, wibLoc); err == nil {
				return at.Hour()*60 + at.Minute(), true
			}
		}
		return 0, false
	}

	steps := make(map[int]int)
	for _, schedule := range schedules {
		if schedule.DayOfWeek != int(day.Weekday()) {
			continue
		}
		start, startOK := parseMinutes(schedule.StartTime)
		end, endOK := parseMinutes(schedule.EndTime)
		if !startOK || !endOK {
			continue
		}
		step := max(60, schedule.SlotDurationMinutes)
		for minute := start; minute+step <= end; minute += step {
			// A union start is available if any represented service fits.
			if other, ok := steps[minute]; !ok || union && step < other {
				steps[minute] = step
			}
		}
	}
	ordered := make([]int, 0, len(steps))
	for minute := range steps {
		ordered = append(ordered, minute)
	}
	sort.Ints(ordered)
	times := make([]time.Time, 0, len(steps))
	durations := make([]int, 0, len(steps))
	for _, minute := range ordered {
		times = append(times, time.Date(day.Year(), day.Month(), day.Day(), minute/60, minute%60, 0, 0, wibLoc))
		durations = append(durations, steps[minute])
	}
	return times, durations
}

type scheduleInput struct {
	ID                  string `json:"id"`
	ServiceCategory     string `json:"service_category"`
	DayOfWeek           int    `json:"day_of_week"`
	StartTime           string `json:"start_time"`
	EndTime             string `json:"end_time"`
	SlotDurationMinutes int    `json:"slot_duration_minutes"`
	// IsActive opsional. Bila tidak dikirim (nil) dianggap aktif, agar
	// klien lama yang tidak mengenal field ini tidak menonaktifkan jadwal.
	IsActive *bool `json:"is_active"`
}

type updateSchedulesRequest struct {
	Schedules          []scheduleInput `json:"schedules"`
	UsePrimarySchedule map[string]bool `json:"use_primary_schedule"`
}

// listMySchedules jadwal mingguan milik profesional yang login.
func (s *Server) listMySchedules(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can view own schedules"))
		return
	}
	settings, err := s.store.GetProfessionalScheduleSettings(r.Context(), claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, settings)
}

// updateMySchedules profesional menentukan hari apa saja available.
func (s *Server) updateMySchedules(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can update own schedules"))
		return
	}
	var req updateSchedulesRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	var schedules []store.ProfessionalSchedule
	for _, sch := range req.Schedules {
		if sch.ServiceCategory != "" && !store.IsScheduleCategory(sch.ServiceCategory) {
			writeError(w, http.StatusBadRequest, errors.New("service_category tidak valid"))
			return
		}
		if sch.DayOfWeek < 0 || sch.DayOfWeek > 6 {
			writeError(w, http.StatusBadRequest, errors.New("day_of_week harus 0 (Min) sampai 6 (Sab)"))
			return
		}
		start := strings.TrimSpace(sch.StartTime)
		end := strings.TrimSpace(sch.EndTime)
		if len(start) > 5 {
			start = start[:5]
		}
		if len(end) > 5 {
			end = end[:5]
		}
		if _, err := time.ParseInLocation("15:04", start, wibLoc); err != nil {
			writeError(w, http.StatusBadRequest, errors.New("start_time harus HH:MM"))
			return
		}
		if _, err := time.ParseInLocation("15:04", end, wibLoc); err != nil {
			writeError(w, http.StatusBadRequest, errors.New("end_time harus HH:MM"))
			return
		}
		if start >= end {
			writeError(w, http.StatusBadRequest, errors.New("start_time harus sebelum end_time"))
			return
		}
		duration := sch.SlotDurationMinutes
		if duration <= 0 {
			duration = 60
		}
		// The store accepts below-hour timing only for an unchanged saved
		// legacy row owned by this professional (including status toggles).
		if duration > 180 {
			writeError(w, http.StatusBadRequest, errors.New("slot_duration_minutes harus 60-180"))
			return
		}
		// Default aktif bila klien tidak mengirim is_active.
		isActive := true
		if sch.IsActive != nil {
			isActive = *sch.IsActive
		}
		schedules = append(schedules, store.ProfessionalSchedule{
			ID:                  strings.TrimSpace(sch.ID),
			ServiceCategory:     sch.ServiceCategory,
			DayOfWeek:           sch.DayOfWeek,
			StartTime:           start,
			EndTime:             end,
			SlotDurationMinutes: duration,
			IsActive:            isActive,
		})
	}
	if err := s.store.UpsertScheduleSettings(r.Context(), claims.Subject, schedules, req.UsePrimarySchedule); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	updated, err := s.store.GetProfessionalScheduleSettings(r.Context(), claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, updated)
}

// deleteMySchedule menghapus PERMANEN satu jadwal mingguan milik profesional
// yang sedang login (DELETE /v1/professional/schedules/{id}).
//
// Berbeda dengan updateMySchedules yang hanya menonaktifkan (is_active=false),
// endpoint ini benar-benar menghapus baris sehingga tidak lagi tampil sebagai
// "Nonaktif". Kepemilikan diverifikasi di lapisan store lewat filter
// professional_id, sehingga jadwal milik profesional lain menghasilkan 404.
func (s *Server) deleteMySchedule(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can delete own schedules"))
		return
	}
	scheduleID := strings.TrimSpace(r.PathValue("id"))
	if scheduleID == "" {
		writeError(w, http.StatusBadRequest, errors.New("id jadwal wajib diisi"))
		return
	}
	if err := s.store.DeleteProfessionalSchedule(r.Context(), claims.Subject, scheduleID); err != nil {
		if errors.Is(err, store.ErrScheduleNotFound) {
			writeError(w, http.StatusNotFound, errors.New("jadwal tidak ditemukan"))
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "deleted", "id": scheduleID})
}

type doctorReviewRequest struct {
	SessionID     string `json:"session_id"`
	CarePackageID string `json:"care_package_id"`
	Stars         int    `json:"stars"`
	ReviewText    string `json:"review_text"`
	Helpful       *bool  `json:"helpful"`
}

func (s *Server) listDoctorReviews(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	_ = claims
	userID := r.PathValue("user_id")
	reviews, err := s.store.ListDoctorReviews(r.Context(), userID, 20)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	rating, _ := s.store.DoctorRating(r.Context(), userID)
	if reviews == nil {
		reviews = []store.DoctorReview{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"reviews": reviews, "rating": rating})
}

func (s *Server) createDoctorReview(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can review"))
		return
	}
	userID := r.PathValue("user_id")
	var req doctorReviewRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if err := store.ValidateDoctorReview(req.Stars, req.ReviewText); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	helpful := true
	if req.Helpful != nil {
		helpful = *req.Helpful
	}
	rv, err := s.store.CreateDoctorReviewForEntitlement(r.Context(), userID, claims.Subject, req.Stars, req.ReviewText, helpful, req.SessionID, req.CarePackageID)
	if err != nil {
		if errors.Is(err, store.ErrReviewNotEligible) {
			writeError(w, http.StatusConflict, err)
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"review": rv})
}

func (s *Server) listReviewEntitlements(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("hanya pasien dapat mengulas"))
		return
	}
	items, err := s.store.ListReviewEntitlements(r.Context(), claims.Subject, "")
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"entitlements": items})
}

type reviewPromptRequest struct {
	SessionID     string `json:"session_id"`
	CarePackageID string `json:"care_package_id"`
	ClaimID       string `json:"claim_id"`
}

func (s *Server) claimReviewPrompt(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeUserError(w, http.StatusForbidden, "Hanya pasien yang dapat mengulas.")
		return
	}
	var req reviewPromptRequest
	if err := readJSON(r, &req); err != nil || (req.SessionID == "") == (req.CarePackageID == "") {
		writeUserError(w, http.StatusBadRequest, "Pilih salah satu sesi atau paket.")
		return
	}
	unitID, unitType := req.SessionID, "session"
	if req.CarePackageID != "" {
		unitID, unitType = req.CarePackageID, "package"
	}
	if !store.ValidClinicalClientID(unitID) || !store.ValidClinicalClientID(req.ClaimID) {
		writeUserError(w, http.StatusBadRequest, "ID ulasan tidak valid.")
		return
	}
	show, err := s.store.ClaimReviewPrompt(r.Context(), claims.Subject, unitID, unitType, req.ClaimID)
	if err != nil {
		writeUserError(w, http.StatusInternalServerError, "Gagal memeriksa pengingat ulasan.")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"show": show})
}

func (s *Server) requireVerifiedProfessional(w http.ResponseWriter, r *http.Request, claims auth.Claims) bool {
	if claims.Role != "professional" {
		writeJSON(w, http.StatusForbidden, map[string]string{"error": "Only professionals can access this resource"})
		return false
	}
	cred, err := s.store.GetProfessionalCredential(r.Context(), claims.Subject)
	if err != nil || cred.VerificationStatus != "VERIFIED" {
		writeJSON(w, http.StatusForbidden, map[string]string{
			"error":               "Your STR/SIP are still PENDING. Please wait for admin verification.",
			"verification_status": cred.VerificationStatus,
		})
		return false
	}
	return true
}

func parseQueryInt(r *http.Request, name string, defaultVal, max int) int {
	if v := r.URL.Query().Get(name); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 && n <= max {
			return n
		}
	}
	return defaultVal
}
