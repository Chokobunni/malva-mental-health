package server

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"maps"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"malva/backend/internal/auth"
	"malva/backend/internal/clock"
	"malva/backend/internal/config"
	googlecal "malva/backend/internal/google"
	"malva/backend/internal/notify"
	"malva/backend/internal/payment"
	"malva/backend/internal/realtime"
	"malva/backend/internal/screening"
	"malva/backend/internal/security"
	"malva/backend/internal/store"
)

type Server struct {
	cfg       config.Config
	auth      auth.Manager
	store     *store.Store
	hub       *realtime.Hub
	logger    *slog.Logger
	limits    *rateLimiter
	secLogger *security.SecurityLogger
	lockout   *security.AccountLockout
	sessions  *security.SessionManager
	// payment nil = mode simulasi (mark-paid). Terisi saat gateway aktif.
	payment payment.PaymentGateway
	// sos nil = kanal blast SOS (WhatsApp/Fonnte) belum dikonfigurasi.
	sos *notify.FonnteSender
	// calendar nil = Google Calendar/Meet belum dikonfigurasi (client secret kosong); tipe interface kecil agar bisa diuji fake (meet.go).
	calendar meetCalendar
	// Mencegah refresh terjadwal ganda pada proses yang sama.
	googleRefreshMu sync.Mutex
}

type registerRequest struct {
	Email          string `json:"email"`
	Password       string `json:"password"`
	DisplayName    string `json:"display_name"`
	Role           string `json:"role"`
	ProfessionalID string `json:"professional_id"`
	Phone          string `json:"phone"`
	DateOfBirth    string `json:"date_of_birth"`
	Gender         string `json:"gender"`
	// Pendaftaran profesional mandiri dengan nomor STR & SIP (KKI).
	STRNumber      string `json:"str_number"`
	SIPNumber      string `json:"sip_number"`
	Specialization string `json:"specialization"`
}

type loginRequest struct {
	Email    string `json:"email"`
	Password string `json:"password"`
	// Login profesional mandiri: bisa nomor STR, SIP, atau kode profesi.
	ProfessionalIdentifier string `json:"professional_identifier"`
	// Role opsional untuk membedakan jalur pasien/profesional.
	Role string `json:"role"`
}

type refreshTokenRequest struct {
	RefreshToken string `json:"refresh_token"`
}

type deviceTokenRequest struct {
	Platform string `json:"platform"`
	Token    string `json:"token"`
}

type screeningRequest struct {
	PatientID string `json:"patient_id"`
	Source    string `json:"source"`
	IsInitial bool   `json:"is_initial"`
	PHQ9      []int  `json:"phq9"`
	GAD7      []int  `json:"gad7"`
}

type screeningReviewRequest struct {
	Status string `json:"status"`
	Note   string `json:"note"`
}

type linkProfessionalRequest struct {
	ProfessionalID string `json:"professional_id"`
}

type professionalNoteRequest struct {
	PatientID  string `json:"patient_id"`
	Body       string `json:"body"`
	Visibility string `json:"visibility"`
}

type moodCheckinRequest struct {
	Mood            string  `json:"mood"`
	SleepHours      float64 `json:"sleep_hours"`
	Energy          int     `json:"energy"`
	Anxiety         int     `json:"anxiety"`
	Irritability    int     `json:"irritability"`
	Note            string  `json:"note"`
	MedicationTaken bool    `json:"medication_taken"`
	OccurredAt      string  `json:"occurred_at"`
}

type diaryEntryRequest struct {
	Mood                    string `json:"mood"`
	Title                   string `json:"title"`
	Note                    string `json:"note"`
	SharedWithProfessionals bool   `json:"shared_with_professionals"`
	OccurredAt              string `json:"occurred_at"`
}

type medicationRequest struct {
	Schedule       json.RawMessage `json:"schedule,omitempty"`
	Name           string          `json:"name"`
	Dosage         string          `json:"dosage"`
	Form           string          `json:"form"`
	ReminderTime   string          `json:"reminder_time"`
	RelationToMeal string          `json:"relation_to_meal"`
	CurrentStock   *int            `json:"current_stock,omitempty"`
	AlertBelow     int             `json:"alert_below"`
	Source         string          `json:"source"`
	PatientID      string          `json:"patient_id"`
}

type medicationLogRequest struct {
	MedicationID   string `json:"medication_id"`
	MedicationName string `json:"medication_name"`
	Status         string `json:"status"`
	TakenAt        string `json:"taken_at"`
}

type privacyConsentRequest struct {
	ProfessionalID    string `json:"professional_id"`
	ShareScreenings   bool   `json:"share_screenings"`
	ShareMoodDiary    bool   `json:"share_mood_diary"`
	ShareMedications  bool   `json:"share_medications"`
	ShareTimeline     *bool  `json:"share_timeline"`
	ShareHealthRecord *bool  `json:"share_health_record"`
	ShareGoals        *bool  `json:"share_goals"`
	// ShareTherapyRecords: izin kategori Therapy Record (worksheet CBT/DBT).
	// Pointer agar "tidak dikirim" berbeda dari "false" — default-nya MATI.
	ShareTherapyRecords *bool `json:"share_therapy_records"`
}

type passwordChangeRequest struct {
	CurrentPassword string `json:"current_password"`
	NewPassword     string `json:"new_password"`
}

const refreshSessionTTL = 30 * 24 * time.Hour

func New(cfg config.Config, authManager auth.Manager, st *store.Store, hub *realtime.Hub, logger *slog.Logger) *Server {
	if st != nil {
		st.SetPatientBookingLeadTimeDisabled(cfg.DisableBookingLeadTime)
		st.SetPatientRescheduleCutoffDisabled(cfg.DisablePatientRescheduleCutoff)
	}
	srv := &Server{
		cfg:       cfg,
		auth:      authManager,
		store:     st,
		hub:       hub,
		logger:    logger,
		limits:    newRateLimiter(effectiveRateLimit(cfg.RateLimitRequestsPerMinute), time.Minute),
		secLogger: security.NewSecurityLogger(logger),
		lockout:   security.NewAccountLockout(effectiveMaxLoginAttempts(cfg.MaxLoginAttempts), time.Duration(effectiveLockoutDuration(cfg.LockoutDuration))*time.Minute, time.Duration(effectiveLockoutDuration(cfg.LockoutDuration))*time.Minute),
		sessions:  security.NewSessionManager(),
	}
	// Gateway pembayaran aktif bila mode gateway (wajib server key, sudah
	// divalidasi di config.Load) atau bila server key diisi manual (mis. untuk
	// verifikasi webhook di lingkungan test). Mode simulasi: nil.
	if cfg.PaymentMode == config.PaymentModeGateway || strings.TrimSpace(cfg.MidtransServerKey) != "" {
		srv.payment = payment.NewMidtransGateway(payment.MidtransConfig{
			ServerKey: cfg.MidtransServerKey,
			ClientKey: cfg.MidtransClientKey,
			Env:       cfg.MidtransEnv,
			SnapBase:  cfg.MidtransSnapBase,
		})
		logger.Info("payment gateway active", "mode", cfg.PaymentMode, "midtrans_env", cfg.MidtransEnv)
	}
	// Kanal blast SOS: WhatsApp via Fonnte. Tanpa token, s.sos nil dan jalur
	// SOS akan menandai blast 'failed' alih-alih mengaku terkirim.
	srv.sos = notify.NewFonnteSender(cfg.FonnteToken, cfg.FonnteBaseURL)
	if srv.sos == nil {
		logger.Warn("MALVA_FONNTE_TOKEN belum diisi; blast SOS ke kontak darurat nonaktif")
	} else {
		logger.Info("SOS WhatsApp channel active", "gateway", "fonnte")
	}
	// Google Calendar/Meet: aktif bila client secret tersedia. Sesi video
	// HANYA memakai Google Meet — tidak ada penyedia fallback. Tanpa secret,
	// pembuatan sesi video ditolak dengan pesan yang jelas.
	if cfg.GoogleClientSecret != "" {
		srv.calendar = googlecal.NewCalendarService(cfg, st)
		logger.Info("Google Calendar/Meet integration active")
	} else {
		logger.Warn("MALVA_GOOGLE_CLIENT_SECRET belum diisi; sesi video tidak bisa dibuat (Google Meet satu-satunya penyedia)")
	}
	// Daftarkan callback push chat ke hub realtime (hindari import cycle).
	// Jalur WebSocket akan memanggil ini setelah pesan chat teks tersimpan.
	if hub != nil {
		hub.SetChatNotification(srv.notifyChatMessage)
	}
	if st != nil {
		st.SetCareNoticeObserver(srv.emitCareNotice)
	}
	return srv
}

func effectiveRateLimit(value int) int {
	if value <= 0 {
		return config.DefaultRateLimitRequestsPerMinute
	}
	return value
}

func effectiveMaxLoginAttempts(value int) int {
	if value <= 0 {
		return config.DefaultMaxLoginAttempts
	}
	return value
}

func effectiveLockoutDuration(value int) int {
	if value <= 0 {
		return config.DefaultLockoutDurationMinutes
	}
	return value
}

func (s *Server) Routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /", s.root)
	mux.HandleFunc("GET /healthz", s.health)
	mux.HandleFunc("POST /v1/auth/register", s.rateLimit(s.register))
	mux.HandleFunc("POST /v1/auth/login", s.rateLimit(s.login))
	mux.HandleFunc("POST /v1/auth/google", s.rateLimit(s.googleLogin))
	mux.HandleFunc("POST /v1/auth/link-google", s.rateLimit(s.requireAuth(s.linkGoogle)))
	mux.HandleFunc("POST /v1/auth/bind-google", s.rateLimit(s.requireAuth(s.bindGoogle)))
	mux.HandleFunc("POST /v1/auth/unbind-google", s.rateLimit(s.requireAuth(s.unbindGoogle)))
	mux.HandleFunc("GET /v1/auth/google-identity", s.requireAuth(s.googleIdentityStatus))
	mux.HandleFunc("POST /v1/auth/google-token-exchange", s.requireAuth(s.exchangeGoogleToken))
	mux.HandleFunc("POST /v1/auth/complete-professional", s.rateLimit(s.requireAuth(s.completeProfessionalProfile)))
	mux.HandleFunc("POST /v1/auth/refresh", s.rateLimit(s.refresh))
	mux.HandleFunc("POST /v1/auth/logout", s.rateLimit(s.logout))
	mux.HandleFunc("POST /v1/auth/change-password", s.requireAuth(s.changePassword))
	mux.HandleFunc("GET /v1/me", s.requireAuth(s.me))
	mux.HandleFunc("PATCH /v1/me", s.requireAuth(s.updateMe))
	mux.HandleFunc("POST /v1/device-tokens", s.requireAuth(s.upsertDeviceToken))
	// Cabut token FCM perangkat saat logout agar perangkat yang sudah keluar
	// tidak lagi menerima push milik akun lama.
	mux.HandleFunc("DELETE /v1/device-tokens", s.requireAuth(s.deleteDeviceToken))
	mux.HandleFunc("POST /v1/screenings", s.requireAuth(s.createScreening))
	mux.HandleFunc("GET /v1/screenings", s.requireAuth(s.listScreenings))
	mux.HandleFunc("POST /v1/screenings/{screening_id}/review", s.requireAuth(s.reviewScreening))
	mux.HandleFunc("GET /v1/screening-reviews", s.requireAuth(s.listScreeningReviews))
	mux.HandleFunc("GET /v1/patient-professional-links", s.requireAuth(s.listPatientProfessionalLinks))
	mux.HandleFunc("POST /v1/patient-professional-links", s.requireAuth(s.linkPatientToProfessional))
	mux.HandleFunc("GET /v1/professional-notes", s.requireAuth(s.listProfessionalNotes))
	mux.HandleFunc("POST /v1/professional-notes", s.requireAuth(s.createProfessionalNote))
	mux.HandleFunc("GET /v1/follow-ups", s.requireAuth(s.listFollowUps))
	mux.HandleFunc("POST /v1/follow-ups", s.requireAuth(s.createFollowUp))
	mux.HandleFunc("PATCH /v1/follow-ups/{follow_up_id}/read", s.requireAuth(s.markFollowUpRead))
	mux.HandleFunc("GET /v1/mood-checkins", s.requireAuth(s.listMoodCheckins))
	mux.HandleFunc("POST /v1/mood-checkins", s.requireAuth(s.createMoodCheckin))
	mux.HandleFunc("PATCH /v1/mood-checkins/{checkin_id}", s.requireAuth(s.updateMoodCheckin))
	mux.HandleFunc("DELETE /v1/mood-checkins/{checkin_id}", s.requireAuth(s.deleteMoodCheckin))
	mux.HandleFunc("GET /v1/diary-entries", s.requireAuth(s.listDiaryEntries))
	mux.HandleFunc("POST /v1/diary-media", s.requireAuth(s.uploadDiaryImage))
	mux.HandleFunc("GET /v1/diary-media/{patient_id}/{filename}", s.requireAuth(s.getDiaryImage))
	mux.HandleFunc("POST /v1/diary-entries", s.requireAuth(s.createDiaryEntry))
	mux.HandleFunc("GET /v1/diary-entries/{diary_id}", s.requireAuth(s.getDiaryEntry))
	mux.HandleFunc("PUT /v1/diary-entries/{diary_id}", s.requireAuth(s.updateDiaryEntry))
	mux.HandleFunc("DELETE /v1/diary-entries/{diary_id}", s.requireAuth(s.deleteDiaryEntry))
	mux.HandleFunc("GET /v1/diary-entries/{diary_id}/access", s.requireAuth(s.getDiaryAccess))
	mux.HandleFunc("PUT /v1/diary-entries/{diary_id}/access/{professional_id}", s.requireAuth(s.setDiaryRecipient))
	mux.HandleFunc("DELETE /v1/diary-entries/{diary_id}/access/{professional_id}", s.requireAuth(s.setDiaryRecipient))
	mux.HandleFunc("PATCH /v1/diary-entries/{diary_id}/feedback", s.requireAuth(s.updateDiaryFeedback))
	mux.HandleFunc("GET /v1/medications", s.requireAuth(s.listMedications))
	mux.HandleFunc("POST /v1/medications", s.requireAuth(s.createMedication))
	// Sebelumnya tidak ada jalur ubah/hapus, sehingga aplikasi mengirim ulang
	// "edit" sebagai POST dan UpsertMedication (INSERT murni) membuat baris
	// baru — obat yang sama muncul berkali-kali di daftar pasien.
	mux.HandleFunc("PUT /v1/medications/{medication_id}", s.requireAuth(s.updateMedication))
	mux.HandleFunc("DELETE /v1/medications/{medication_id}", s.requireAuth(s.deleteMedication))
	mux.HandleFunc("GET /v1/medication-logs", s.requireAuth(s.listMedicationLogs))
	mux.HandleFunc("POST /v1/medication-logs", s.requireAuth(s.createMedicationLog))
	mux.HandleFunc("GET /v1/timeline", s.requireAuth(s.timeline))
	mux.HandleFunc("GET /v1/audit-logs", s.requireAuth(s.auditLogs))
	mux.HandleFunc("GET /v1/privacy/consents", s.requireAuth(s.getPrivacyConsent))
	mux.HandleFunc("PUT /v1/privacy/consents", s.requireAuth(s.updatePrivacyConsent))
	mux.HandleFunc("GET /v1/messages", s.requireAuth(s.listMessages))
	mux.HandleFunc("POST /v1/messages", s.requireAuth(s.sendMessage))
	mux.HandleFunc("DELETE /v1/messages/{message_id}", s.requireAuth(s.deleteChatMessage))
	mux.HandleFunc("GET /v1/notifications", s.requireAuth(s.listNotifications))
	mux.HandleFunc("PATCH /v1/notifications/read-all", s.requireAuth(s.markAllNotificationsRead))
	mux.HandleFunc("PATCH /v1/notifications/{notification_id}/read", s.requireAuth(s.markNotificationRead))
	mux.HandleFunc("POST /v1/notifications/test", s.requireAuth(s.testNotification))
	mux.HandleFunc("GET /v1/realtime/ws", s.realtimeWS)
	// Safety Protocol — new endpoints
	mux.HandleFunc("GET /v1/emergency-contacts", s.requireAuth(s.listEmergencyContacts))
	mux.HandleFunc("POST /v1/emergency-contacts", s.requireAuth(s.createEmergencyContact))
	mux.HandleFunc("PUT /v1/emergency-contacts/{id}", s.requireAuth(s.updateEmergencyContact))
	mux.HandleFunc("DELETE /v1/emergency-contacts/{id}", s.requireAuth(s.deleteEmergencyContact))
	mux.HandleFunc("POST /v1/crisis-alerts", s.requireAuth(s.handleCrisisAlertV2))
	mux.HandleFunc("GET /v1/crisis-incidents", s.requireAuth(s.listCrisisIncidents))
	mux.HandleFunc("POST /v1/crisis-incidents/{id}/resolve", s.requireAuth(s.resolveCrisisIncident))
	mux.HandleFunc("GET /v1/crisis-incident-log", s.requireAuth(s.listCrisisIncidentLog))
	mux.HandleFunc("GET /v1/sos-blast-status", s.requireAuth(s.listBlastStatus))
	// Professional credentials + doctor discovery
	mux.HandleFunc("POST /v1/credentials", s.requireAuth(s.uploadCredentials))
	mux.HandleFunc("GET /v1/credentials/me", s.requireAuth(s.getMyCredentials))
	// Unggah berkas media (foto/video profil profesional).
	mux.HandleFunc("POST /v1/upload", s.requireAuth(s.uploadFile))
	mux.HandleFunc("GET /v1/patient-avatar", s.requireAuth(s.getPatientAvatar))
	mux.HandleFunc("PUT /v1/patient-avatar", s.requireAuth(s.putPatientAvatar))
	mux.HandleFunc("POST /v1/chat-attachments", s.requireAuth(s.uploadChatAttachment))
	mux.HandleFunc("GET /v1/chat-attachments/{attachment_id}", s.requireAuth(s.getChatAttachment))
	// Sajikan berkas unggahan secara statis.
	mux.HandleFunc("GET /uploads/.patient-avatars/", http.NotFound)
	mux.Handle("GET /uploads/", http.StripPrefix("/uploads/", http.FileServer(publicUploadsFS{http.Dir(s.cfg.UploadDir)})))
	// Katalog tes psikologi (read-only; kosong bila admin belum mengisi).
	mux.HandleFunc("GET /v1/psych-tests", s.public(s.listPsychTests))
	// Direktori profesional bersifat publik (read-only) agar pasien bisa
	// menelusuri dokter sebelum/sesudah login maupun saat sesi lokal.
	mux.HandleFunc("GET /v1/doctors/search", s.public(s.searchDoctors))
	mux.HandleFunc("GET /v1/doctors/{user_id}", s.public(s.getDoctorProfile))
	mux.HandleFunc("GET /v1/doctors/{user_id}/slots", s.public(s.getDoctorAvailableSlots))
	mux.HandleFunc("GET /v1/doctors/{user_id}/availability", s.public(s.getDoctorAvailability))
	mux.HandleFunc("GET /v1/pricing", s.requireAuth(s.getPricing))
	// Booking, Payment, Earnings, E-Prescription
	mux.HandleFunc("POST /v1/bookings", s.requireAuth(s.createBooking))
	mux.HandleFunc("POST /v1/bookings/{booking_id}/cancel", s.requireAuth(s.cancelPendingBooking))
	mux.HandleFunc("POST /v1/payments", s.requireAuth(s.createPayment))
	mux.HandleFunc("POST /v1/payments/mark-paid", s.requireAuth(s.markPaymentPaid))
	// Status pembayaran untuk klien (setelah kembali dari halaman gateway).
	mux.HandleFunc("GET /v1/payments/{reference}", s.requireAuth(s.getPaymentStatus))
	// Konfigurasi mode pembayaran (publik; tanpa key apa pun).
	mux.HandleFunc("GET /v1/config/payment", s.paymentConfigHandler)
	// Webhook gateway pembayaran (publik; keaslian diverifikasi via signature).
	mux.HandleFunc("POST /v1/webhooks/payment", s.paymentWebhook)
	mux.HandleFunc("GET /v1/bookings", s.requireAuth(s.listBookings))
	// Care packages & sessions (pengganti continuous support 7 hari)
	mux.HandleFunc("POST /v1/care-packages", s.requireAuth(s.createCarePackage))
	mux.HandleFunc("GET /v1/care-packages", s.requireAuth(s.listCarePackages))
	mux.HandleFunc("POST /v1/care-packages/{package_id}/cancel", s.requireAuth(s.cancelPendingCarePackage))
	mux.HandleFunc("POST /v1/care-sessions", s.requireAuth(s.scheduleSession))
	mux.HandleFunc("GET /v1/care-sessions", s.requireAuth(s.listCareSessions))
	mux.HandleFunc("GET /v1/care-sessions/{session_id}/note-context", s.requireAuth(s.careSessionNoteContext))
	mux.HandleFunc("PATCH /v1/care-sessions/{session_id}", s.requireAuth(s.updateCareSession))
	mux.HandleFunc("POST /v1/care-sessions/{session_id}/reschedule", s.requireAuth(s.rescheduleCareSession))
	mux.HandleFunc("GET /v1/care-sessions/{session_id}/reschedule-slots", s.requireAuth(s.careRescheduleSlots))
	mux.HandleFunc("POST /v1/care-sessions/{session_id}/reschedule-offers", s.requireAuth(s.createCareRescheduleOffer))
	mux.HandleFunc("PATCH /v1/care-sessions/{session_id}/reschedule-offers/{offer_id}", s.requireAuth(s.resolveCareRescheduleOffer))
	// Link Google Meet: buat / ambil ulang untuk sesi video (pasien & profesional).
	mux.HandleFunc("POST /v1/care-sessions/{session_id}/meet-link", s.requireAuth(s.ensureMeetLinkHandler))
	// Fallback manual: profesional pemilik sesi menempelkan link Meet sendiri
	// ketika Google Calendar tidak bisa dipakai (mis. diblokir access_denied).
	mux.HandleFunc("PUT /v1/care-sessions/{session_id}/meet-link", s.requireAuth(s.setManualMeetLinkHandler))
	// Status tautan Google Calendar profesional (tanpa membocorkan token).
	mux.HandleFunc("GET /v1/google/status", s.requireAuth(s.googleStatusHandler))
	// Status Google Meet seorang profesional (read-only): dipakai klien untuk
	// memberi tahu pasien bahwa link video menyusul sebelum ia memilih sesi
	// video. Pasien boleh memeriksa profesional mana pun.
	mux.HandleFunc("GET /v1/professionals/{professional_id}/meet-status", s.requireAuth(s.meetStatusHandler))
	// Quick video call (Google Meet ad-hoc) untuk profesional.
	mux.HandleFunc("POST /v1/meet/quick", s.requireAuth(s.createQuickMeet))
	// Refund/kredit paket (pro-cancel): eksekusi refund uang / catat kredit.
	mux.HandleFunc("POST /v1/care-sessions/{session_id}/refund", s.requireAuth(s.refundCareSession))
	mux.HandleFunc("GET /v1/care-refunds", s.requireAuth(s.listCareRefunds))
	mux.HandleFunc("GET /v1/chat-permission", s.requireAuth(s.chatPermission))
	// Jadwal & harga milik profesional
	mux.HandleFunc("GET /v1/professional/time-off", s.requireAuth(s.listTimeOff))
	mux.HandleFunc("POST /v1/professional/time-off", s.requireAuth(s.addTimeOff))
	mux.HandleFunc("DELETE /v1/professional/time-off/{id}", s.requireAuth(s.deleteTimeOff))
	mux.HandleFunc("PUT /v1/professional/pricing", s.requireAuth(s.updatePricing))
	mux.HandleFunc("GET /v1/professional/schedules", s.requireAuth(s.listMySchedules))
	mux.HandleFunc("PUT /v1/professional/schedules", s.requireAuth(s.updateMySchedules))
	// Hapus permanen satu baris jadwal (beda dari PUT yang hanya menonaktifkan).
	mux.HandleFunc("DELETE /v1/professional/schedules/{id}", s.requireAuth(s.deleteMySchedule))
	mux.HandleFunc("GET /v1/doctors/{user_id}/reviews", s.public(s.listDoctorReviews))
	mux.HandleFunc("POST /v1/doctors/{user_id}/reviews", s.requireAuth(s.createDoctorReview))
	mux.HandleFunc("GET /v1/review-entitlements", s.requireAuth(s.listReviewEntitlements))
	mux.HandleFunc("POST /v1/review-entitlements/prompt", s.requireAuth(s.claimReviewPrompt))
	mux.HandleFunc("GET /v1/earnings", s.requireAuth(s.earningsSummary))
	// Saldo gabungan: satu permintaan mencairkan semua earning pending.
	mux.HandleFunc("POST /v1/earnings/payout", s.requireAuth(s.requestPayoutAll))
	mux.HandleFunc("POST /v1/earnings/{earning_id}/payout", s.requireAuth(s.requestPayout))
	mux.HandleFunc("POST /v1/e-prescriptions", s.requireAuth(s.createEPrescription))
	mux.HandleFunc("GET /v1/e-prescriptions", s.requireAuth(s.listEPrescriptions))
	mux.HandleFunc("GET /v1/e-prescriptions/{id}", s.requireAuth(s.getEPrescription))
	mux.HandleFunc("PUT /v1/e-prescriptions/{id}", s.requireAuth(s.updateEPrescription))
	mux.HandleFunc("DELETE /v1/e-prescriptions/{id}", s.requireAuth(s.deleteEPrescription))
	// QR verification (public - one-time token)
	mux.HandleFunc("GET /v1/e-prescriptions/verify", s.verifyEPrescriptionQR)
	// Health Record — pasien read-only; profesional terverifikasi menulis diagnosis.
	mux.HandleFunc("GET /v1/health-record", s.requireAuth(s.getHealthRecord))
	mux.HandleFunc("PUT /v1/health-record", s.requireAuth(s.updateHealthRecord))
	mux.HandleFunc("GET /v1/health-record/access", s.requireAuth(s.getHealthRecordAccess))
	mux.HandleFunc("GET /v1/health-record/allergies", s.requireAuth(s.listHealthRecordAllergies))
	mux.HandleFunc("POST /v1/health-record/allergies", s.requireAuth(s.createHealthRecordAllergy))
	mux.HandleFunc("PUT /v1/health-record/allergies/{allergy_id}", s.requireAuth(s.updateHealthRecordAllergy))
	mux.HandleFunc("DELETE /v1/health-record/allergies/{allergy_id}", s.requireAuth(s.deleteHealthRecordAllergy))
	// GOALS & HABITS — tersimpan server, tidak hilang saat app ditutup.
	mux.HandleFunc("GET /v1/goals", s.requireAuth(s.listGoals))
	mux.HandleFunc("POST /v1/goals", s.requireAuth(s.createGoal))
	mux.HandleFunc("PATCH /v1/goals/{goal_id}", s.requireAuth(s.updateGoal))
	mux.HandleFunc("DELETE /v1/goals/{goal_id}", s.requireAuth(s.deleteGoal))
	mux.HandleFunc("GET /v1/habit-logs", s.requireAuth(s.listHabitLogs))
	mux.HandleFunc("POST /v1/habit-logs", s.requireAuth(s.logHabit))
	// THERAPY SUBMISSIONS — simpan, unduh, bagikan ke profesional.
	mux.HandleFunc("GET /v1/therapy-submissions", s.requireAuth(s.listTherapySubmissions))
	mux.HandleFunc("POST /v1/therapy-submissions", s.requireAuth(s.createTherapySubmission))
	mux.HandleFunc("GET /v1/therapy-submissions/{submission_id}", s.requireAuth(s.getTherapySubmission))
	mux.HandleFunc("PUT /v1/therapy-submissions/{submission_id}", s.requireAuth(s.updateTherapySubmission))
	mux.HandleFunc("POST /v1/therapy-submissions/{submission_id}/share", s.requireAuth(s.shareTherapySubmission))
	mux.HandleFunc("DELETE /v1/therapy-submissions/{submission_id}", s.requireAuth(s.deleteTherapySubmission))
	// Administrasi penuh (khusus role admin): kelola pengguna & dokter.
	mux.HandleFunc("GET /v1/admin/users", s.requireAdmin(s.listAdminUsers))
	mux.HandleFunc("PATCH /v1/admin/users/{user_id}", s.requireAdmin(s.updateAdminUser))
	mux.HandleFunc("DELETE /v1/admin/users/{user_id}", s.requireAdmin(s.deleteAdminUser))
	mux.HandleFunc("GET /v1/admin/credentials/pending", s.requireAdmin(s.listPendingCredentials))
	mux.HandleFunc("POST /v1/admin/credentials/{id}/verify", s.requireAdmin(s.verifyCredential))
	mux.HandleFunc("POST /v1/admin/doctors", s.requireAdmin(s.createAdminDoctor))
	mux.HandleFunc("GET /v1/admin/doctors", s.requireAdmin(s.listAdminDoctors))
	mux.HandleFunc("GET /v1/admin/doctors/{user_id}", s.requireAdmin(s.getAdminDoctor))
	mux.HandleFunc("PUT /v1/admin/doctors/{user_id}", s.requireAdmin(s.updateAdminDoctor))
	// Konsol admin (dashboard Flutter web): ringkasan beranda, verifikasi/override
	// pembayaran saat webhook Midtrans telat/galat, riwayat & refund transaksi,
	// pengaturan harga/paket tanpa rilis aplikasi, serta pengelolaan akun
	// (ban/unban, reset password, cabut sesi). Semua khusus role admin.
	mux.HandleFunc("GET /v1/admin/overview", s.requireAdmin(s.adminOverview))
	mux.HandleFunc("GET /v1/admin/payments", s.requireAdmin(s.listAdminPayments))
	mux.HandleFunc("GET /v1/admin/payments/{payment_id}", s.requireAdmin(s.getAdminPayment))
	mux.HandleFunc("POST /v1/admin/payments/{payment_id}/override", s.requireAdmin(s.overrideAdminPayment))
	mux.HandleFunc("GET /v1/admin/pricing", s.requireAdmin(s.listAdminPricing))
	mux.HandleFunc("PUT /v1/admin/pricing/{professional_id}", s.requireAdmin(s.updateAdminPricing))
	mux.HandleFunc("GET /v1/admin/refunds", s.requireAdmin(s.listAdminRefunds))
	mux.HandleFunc("POST /v1/admin/users/{user_id}/reset-password", s.requireAdmin(s.resetAdminUserPassword))
	mux.HandleFunc("POST /v1/admin/users/{user_id}/revoke-sessions", s.requireAdmin(s.revokeAdminUserSessions))
	return s.requestID(s.recover(s.securityHeaders(s.inputSanitize(s.cors(mux)))))
}

func (s *Server) root(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(`<!doctype html>
<html lang="id">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Malva Backend</title>
  <style>
    body {
      margin: 0;
      font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
      color: #13201c;
      background: #f6faf8;
    }
    main {
      max-width: 760px;
      margin: 0 auto;
      padding: 40px 20px;
    }
    h1 { margin: 0 0 8px; font-size: 32px; }
    p { line-height: 1.55; }
    code {
      padding: 2px 6px;
      border-radius: 6px;
      background: #e7f3ee;
    }
    .panel {
      margin-top: 24px;
      padding: 18px;
      border: 1px solid #d8e8e0;
      border-radius: 8px;
      background: #fff;
    }
    .status {
      display: inline-flex;
      align-items: center;
      gap: 8px;
      padding: 6px 10px;
      border-radius: 999px;
      background: #dff7ec;
      color: #0f6b46;
      font-weight: 700;
    }
    ul { padding-left: 20px; }
    a { color: #0f6b46; }
  </style>
</head>
<body>
  <main>
    <span class="status">Backend aktif</span>
    <h1>Malva Go Backend</h1>
    <p>API lokal Malva sedang berjalan. Halaman ini hanya status ringkas; aplikasi Flutter akan memakai endpoint API dan WebSocket di bawah ini.</p>
    <section class="panel">
      <h2>Endpoint utama</h2>
      <ul>
        <li><a href="/healthz"><code>GET /healthz</code></a></li>
        <li><code>POST /v1/auth/register</code></li>
        <li><code>POST /v1/auth/login</code></li>
        <li><code>POST /v1/auth/refresh</code></li>
        <li><code>POST /v1/screenings</code></li>
        <li><code>GET /v1/screenings</code></li>
        <li><code>POST /v1/patient-professional-links</code></li>
        <li><code>GET /v1/realtime/ws</code></li>
      </ul>
    </section>
  </main>
</body>
</html>`))
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func (s *Server) register(w http.ResponseWriter, r *http.Request) {
	var req registerRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	role, err := auth.NormalizeRole(req.Role)
	if err != nil || role == "admin" {
		writeError(w, http.StatusBadRequest, errors.New("role harus patient atau professional"))
		return
	}
	if err := security.ValidatePassword(req.Password, req.Email); err != nil {
		writeError(w, http.StatusBadRequest, errors.New(security.IndonesianMessage(err)))
		return
	}
	if !security.ValidateEmail(req.Email) {
		writeError(w, http.StatusBadRequest, errors.New("format email tidak valid"))
		return
	}
	// Field profil opsional (pasien): nomor telepon, tanggal lahir, gender.
	phone := strings.TrimSpace(req.Phone)
	if phone != "" && !validateIndonesianPhone(phone) {
		writeError(w, http.StatusBadRequest, errors.New("format nomor telepon tidak valid (gunakan 08xxxxxxxxxx atau 62xxxxxxxxxx)"))
		return
	}
	dateOfBirth := strings.TrimSpace(req.DateOfBirth)
	if dateOfBirth != "" {
		if d, err := time.ParseInLocation("2006-01-02", dateOfBirth, clock.Location()); err != nil || d.After(clock.Now()) {
			writeError(w, http.StatusBadRequest, errors.New("format tanggal lahir tidak valid (YYYY-MM-DD)"))
			return
		}
	}
	gender := strings.ToLower(strings.TrimSpace(req.Gender))
	if gender != "" && gender != "male" && gender != "female" && gender != "other" {
		writeError(w, http.StatusBadRequest, errors.New("gender harus male, female, atau other"))
		return
	}
	// Profesional boleh mendaftar mandiri dengan STR & SIP.
	professionalID := strings.TrimSpace(req.ProfessionalID)
	strNumber := strings.TrimSpace(req.STRNumber)
	sipNumber := strings.TrimSpace(req.SIPNumber)
	specialization := strings.TrimSpace(req.Specialization)
	if role == "professional" {
		if strNumber == "" || sipNumber == "" {
			writeError(w, http.StatusBadRequest, errors.New("nomor STR dan SIP wajib diisi untuk pendaftaran profesional"))
			return
		}
		if !validSpecialization(specialization) {
			writeError(w, http.StatusBadRequest, errors.New("spesialisasi harus Sp.KJ (psikiater) atau M.Psi (psikolog)"))
			return
		}
		// Preflight improves errors; normalized per-kind DB indexes close races.
		if err := s.rejectTakenProfessionalIdentifier(r, strNumber, sipNumber, ""); err != nil {
			writeProfessionalError(w, err)
			return
		}
		// Kode profesi (16 digit) = nomor STR bila tidak diisi eksplisit.
		if professionalID == "" {
			professionalID = strNumber
			if len(professionalID) > 32 {
				professionalID = professionalID[:32]
			}
		}
	}
	hash, err := auth.HashPassword(req.Password)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	user, err := s.store.CreateUser(r.Context(), store.CreateUserParams{
		Email:          req.Email,
		PasswordHash:   hash,
		Role:           role,
		DisplayName:    req.DisplayName,
		Phone:          phone,
		DateOfBirth:    dateOfBirth,
		Gender:         gender,
		ProfessionalID: professionalID,
		Credential:     &store.ProfessionalCredential{STRNumber: strNumber, SIPNumber: sipNumber, Specialization: specialization},
	})
	if err != nil {
		if role == "professional" {
			writeProfessionalError(w, err)
			return
		}
		if isDuplicateKeyError(err) || errors.Is(err, store.ErrEmailOwnedByOther) {
			writeError(w, http.StatusConflict, errors.New("email ini sudah terdaftar. Silakan masuk dengan akun tersebut"))
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if role == "professional" {
		s.notifyPatient(r, user.ID, "credential_pending",
			"Pendaftaran diterima",
			"Kredensial STR/SIP kamu sedang ditinjau admin. Kamu akan dihubungi setelah terverifikasi.",
			map[string]string{"str_number": strNumber})
	}
	s.secLogger.LogAuthSuccess(r, user.ID)
	s.writeAuthResponse(w, r, http.StatusCreated, user)
}

func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	var req loginRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	// Login profesional mandiri via STR/SIP/kode profesi.
	if identifier := strings.TrimSpace(req.ProfessionalIdentifier); identifier != "" {
		s.loginProfessionalByIdentifier(w, r, identifier, req.Password)
		return
	}
	lockoutKey := clientIP(r) + ":" + req.Email
	if s.lockout.IsLocked(lockoutKey) {
		s.secLogger.LogAccountLocked(r, req.Email)
		writeError(w, http.StatusTooManyRequests, errors.New("akun dikunci sementara karena terlalu banyak percobaan gagal. Coba lagi dalam 15 menit"))
		return
	}
	user, err := s.store.GetUserByEmail(r.Context(), req.Email)
	if errors.Is(err, sql.ErrNoRows) {
		s.lockout.RecordFailure(lockoutKey)
		s.secLogger.LogAuthFailure(r, req.Email, "user not found")
		writeError(w, http.StatusUnauthorized, errors.New("email atau password salah"))
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if !auth.CheckPassword(user.PasswordHash, req.Password) {
		s.lockout.RecordFailure(lockoutKey)
		s.secLogger.LogAuthFailure(r, req.Email, "invalid password")
		writeError(w, http.StatusUnauthorized, errors.New("email atau password salah"))
		return
	}
	s.lockout.Reset(lockoutKey)
	s.secLogger.LogAuthSuccess(r, user.ID)
	s.writeAuthResponse(w, r, http.StatusOK, user)
}

// loginProfessionalByIdentifier menangani login profesional mandiri
// menggunakan nomor STR, SIP, atau kode profesi (16 digit).
func (s *Server) loginProfessionalByIdentifier(w http.ResponseWriter, r *http.Request, identifier, password string) {
	lockoutKey := clientIP(r) + ":pro:" + identifier
	if s.lockout.IsLocked(lockoutKey) {
		s.secLogger.LogAccountLocked(r, identifier)
		writeError(w, http.StatusTooManyRequests, errors.New("akun dikunci sementara karena terlalu banyak percobaan gagal. Coba lagi dalam 15 menit"))
		return
	}
	user, err := s.store.FindUserByProfessionalIdentifier(r.Context(), identifier)
	if errors.Is(err, sql.ErrNoRows) {
		s.lockout.RecordFailure(lockoutKey)
		s.secLogger.LogAuthFailure(r, identifier, "professional not found")
		writeError(w, http.StatusUnauthorized, errors.New("nomor STR/SIP atau password salah"))
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if !auth.CheckPassword(user.PasswordHash, password) {
		s.lockout.RecordFailure(lockoutKey)
		s.secLogger.LogAuthFailure(r, user.Email, "invalid password")
		writeError(w, http.StatusUnauthorized, errors.New("nomor STR/SIP atau password salah"))
		return
	}
	s.lockout.Reset(lockoutKey)
	s.secLogger.LogAuthSuccess(r, user.ID)
	s.writeAuthResponse(w, r, http.StatusOK, user)
}

func (s *Server) refresh(w http.ResponseWriter, r *http.Request) {
	var req refreshTokenRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	oldHash := auth.HashRefreshToken(strings.TrimSpace(req.RefreshToken))
	newRefreshToken, err := auth.GenerateRefreshToken()
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	user, err := s.store.RotateRefreshSession(
		r.Context(),
		oldHash,
		auth.HashRefreshToken(newRefreshToken),
		r.UserAgent(),
		clientIP(r),
		refreshSessionTTL,
	)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusUnauthorized, errors.New("refresh token is invalid or expired"))
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	s.writeAuthResponseWithRefreshToken(w, http.StatusOK, user, newRefreshToken)
}

func (s *Server) logout(w http.ResponseWriter, r *http.Request) {
	var req refreshTokenRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if err := s.store.RevokeRefreshSession(r.Context(), auth.HashRefreshToken(strings.TrimSpace(req.RefreshToken))); err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "logged_out"})
}

func (s *Server) changePassword(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req passwordChangeRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	user, err := s.store.GetUserByID(r.Context(), claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	// Akun yang dibuat lewat "Login Google" memakai hash password acak yang
	// tidak diketahui pemiliknya, jadi mustahil mengirim current_password.
	// Untuk akun yang tertaut Google, current_password boleh kosong: pemeriksaan
	// password lama dilewati (password baru tetap divalidasi & sesi tetap
	// diinvalidasi). Presedennya endpoint unbind-google yang juga menerima
	// new_password tanpa password lama. Akun tanpa tautan Google tetap wajib
	// membuktikan password lama — 401 seperti sebelumnya.
	identity, identErr := s.store.GetGoogleIdentity(r.Context(), claims.Subject)
	googleLinked := identErr == nil && identity.Linked
	if !googleLinked || strings.TrimSpace(req.CurrentPassword) != "" {
		if !auth.CheckPassword(user.PasswordHash, req.CurrentPassword) {
			s.secLogger.LogAuthFailure(r, user.Email, "invalid current password")
			writeError(w, http.StatusUnauthorized, errors.New("current password is incorrect"))
			return
		}
	}
	if err := security.ValidatePassword(req.NewPassword, user.Email); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	hash, err := auth.HashPassword(req.NewPassword)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if err := s.store.UpdatePassword(r.Context(), claims.Subject, hash); err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	s.sessions.InvalidateUserSessions(claims.Subject)
	s.secLogger.LogSessionInvalidated(r, claims.Subject, "password_changed")
	writeJSON(w, http.StatusOK, map[string]string{"status": "password_changed"})
}

func (s *Server) me(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	user, err := s.store.GetUserByID(r.Context(), claims.Subject)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusUnauthorized, errors.New("user not found"))
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"user": user})
}

type profileUpdateRequest struct {
	Phone       *string `json:"phone"`
	DateOfBirth *string `json:"date_of_birth"`
	Gender      *string `json:"gender"`
	DisplayName *string `json:"display_name"`
}

// updateMe memperbarui profil pengguna yang sedang login (self-service):
// nomor telepon, tanggal lahir, gender, nama tampilan.
func (s *Server) updateMe(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req profileUpdateRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	phone, dateOfBirth, gender := "", "", ""
	if req.Phone != nil {
		phone = strings.TrimSpace(*req.Phone)
		if phone != "" && !validateIndonesianPhone(phone) {
			writeError(w, http.StatusBadRequest, errors.New("format nomor telepon tidak valid (gunakan 08xxxxxxxxxx atau 62xxxxxxxxxx)"))
			return
		}
	}
	if req.DateOfBirth != nil {
		dateOfBirth = strings.TrimSpace(*req.DateOfBirth)
		if dateOfBirth != "" {
			if d, err := time.ParseInLocation("2006-01-02", dateOfBirth, clock.Location()); err != nil || d.After(clock.Now()) {
				writeError(w, http.StatusBadRequest, errors.New("format tanggal lahir tidak valid (YYYY-MM-DD)"))
				return
			}
		}
	}
	if req.Gender != nil {
		gender = strings.ToLower(strings.TrimSpace(*req.Gender))
		if gender != "" && gender != "male" && gender != "female" && gender != "other" {
			writeError(w, http.StatusBadRequest, errors.New("gender harus male, female, atau other"))
			return
		}
	}
	if req.DisplayName != nil {
		name := strings.TrimSpace(*req.DisplayName)
		if name != "" {
			if err := s.store.UpdateDisplayName(r.Context(), claims.Subject, name); err != nil {
				writeError(w, http.StatusInternalServerError, err)
				return
			}
		}
	}
	user, err := s.store.UpdateProfileFields(r.Context(), claims.Subject, phone, dateOfBirth, gender)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"user": user})
}

func (s *Server) upsertDeviceToken(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req deviceTokenRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if err := s.store.UpsertDeviceToken(r.Context(), claims.Subject, req.Platform, req.Token); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "saved"})
}

// deleteDeviceToken mencabut (menonaktifkan) token FCM perangkat milik user yang
// sedang login. Dipanggil aplikasi saat logout agar perangkat tidak lagi
// menerima push akun lama. Hanya token milik user pemanggil yang disentuh;
// idempoten (token tak ada / sudah nonaktif tetap sukses).
func (s *Server) deleteDeviceToken(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req deviceTokenRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	token := strings.TrimSpace(req.Token)
	if token == "" {
		writeError(w, http.StatusBadRequest, errors.New("token wajib diisi"))
		return
	}
	if err := s.store.DisableDeviceTokenForUser(r.Context(), claims.Subject, token); err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "disabled"})
}

func (s *Server) createScreening(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req screeningRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}

	patientID, err := s.authorizeScreeningPatient(r, claims, req.PatientID)
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	bundle, err := screening.ScoreBundle(req.PHQ9, req.GAD7)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	session, err := s.store.CreateScreeningBundle(r.Context(), store.CreateScreeningParams{
		PatientID:   patientID,
		SubmittedBy: claims.Subject,
		Source:      req.Source,
		IsInitial:   req.IsInitial,
		Bundle:      bundle,
	})
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}

	s.hub.Publish(patientID, realtime.Event{
		Type: "screening.created",
		Data: session,
	})
	// Catatan: tidak lagi membuat notifikasi "screening_crisis" per profesional.
	// Flag krisis screening kini tampil di Crisis Incident Log (read-only); sinyal
	// realtime SOS "crisis_alert" tetap disiarkan dari handleCrisisAlertV2.
	writeJSON(w, http.StatusCreated, map[string]any{"screening": session})
}

func (s *Server) listScreenings(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizeScreeningPatient(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.consentAllows(r, patientID, claims.Subject, "screenings") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan data skrining"))
		return
	}
	limit := 20
	if raw := r.URL.Query().Get("limit"); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed >= 0 {
			limit = parsed
		}
	}
	sessions, err := s.store.ListScreeningSessions(r.Context(), patientID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"screenings": sessions})
}

func (s *Server) reviewScreening(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can review screenings"))
		return
	}
	var req screeningReviewRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	req.Status = strings.ToLower(strings.TrimSpace(req.Status))
	if req.Status == "" {
		req.Status = "reviewed"
	}
	req.Note = trimMax(req.Note, 2000)
	if !oneOf(req.Status, "reviewed", "needs_follow_up", "escalated") {
		writeError(w, http.StatusBadRequest, errors.New("invalid review status"))
		return
	}
	review, err := s.store.UpsertScreeningReview(r.Context(), claims.Subject, r.PathValue("screening_id"), req.Status, req.Note)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	s.notifyPatient(r, review.PatientID, "screening_reviewed", "Screening sudah direview", "Profesional Anda sudah mereview screening terbaru.", map[string]string{
		"screening_id":    review.ScreeningSessionID,
		"review_id":       review.ID,
		"professional_id": claims.Subject,
	})
	writeJSON(w, http.StatusOK, map[string]any{"review": review})
}

func (s *Server) listScreeningReviews(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	professionalID := ""
	if claims.Role == "professional" {
		professionalID = claims.Subject
	}
	reviews, err := s.store.ListScreeningReviews(r.Context(), patientID, professionalID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	_ = s.store.AddAuditLog(r.Context(), claims.Subject, patientID, "screening_reviews.viewed", "screening_review", "", nil)
	writeJSON(w, http.StatusOK, map[string]any{"reviews": reviews})
}

func (s *Server) linkPatientToProfessional(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can link a professional"))
		return
	}
	var req linkProfessionalRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	link, err := s.store.LinkPatientToProfessional(r.Context(), claims.Subject, req.ProfessionalID)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}

	notification, err := s.store.CreateNotification(r.Context(), store.Notification{
		UserID: link.ProfessionalID,
		Type:   "patient_linked",
		Title:  "Pasien baru terhubung",
		Body:   "Seorang pasien telah menghubungkan akun Malva dengan Anda.",
		Data: map[string]string{
			"patient_id": claims.Subject,
		},
		// Profesional: hanya sesi & chat yang push. Link pasien = in-app saja.
		SuppressPush: !pushAllowed("professional", "patient_linked"),
	})
	if err != nil {
		s.logger.Warn("create link notification failed", "error", err)
	} else if s.hub != nil {
		s.hub.Publish(link.ProfessionalID, realtime.Event{
			Type: "notification.created",
			Data: notification,
		})
	}

	writeJSON(w, http.StatusCreated, map[string]any{"link": link})
}

func (s *Server) listPatientProfessionalLinks(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	links, err := s.store.ListPatientProfessionalLinks(r.Context(), claims.Subject, claims.Role)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"links": links})
}

func (s *Server) createProfessionalNote(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "professional" {
		writeError(w, http.StatusForbidden, errors.New("only professionals can create notes"))
		return
	}
	var req professionalNoteRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	req.Body = trimMax(req.Body, 4000)
	req.Visibility = strings.ToLower(strings.TrimSpace(req.Visibility))
	if req.Visibility == "" {
		req.Visibility = "private"
	}
	if !oneOf(req.Visibility, "private", "shared_with_patient") {
		writeError(w, http.StatusBadRequest, errors.New("invalid note visibility"))
		return
	}
	note, err := s.store.CreateProfessionalNote(r.Context(), claims.Subject, req.PatientID, req.Body, req.Visibility)
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if note.Visibility == "shared_with_patient" {
		s.notifyPatient(r, note.PatientID, "professional_note_shared", "Ada catatan profesional", "Profesional Anda membagikan catatan baru di Malva.", map[string]string{"note_id": note.ID, "professional_id": claims.Subject})
	}
	writeJSON(w, http.StatusCreated, map[string]any{"note": note})
}

func (s *Server) listProfessionalNotes(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	professionalID := r.URL.Query().Get("professional_id")
	if claims.Role == "professional" {
		professionalID = claims.Subject
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	notes, err := s.store.ListProfessionalNotes(r.Context(), patientID, professionalID, claims.Role, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	_ = s.store.AddAuditLog(r.Context(), claims.Subject, patientID, "professional_notes.viewed", "professional_note", "", nil)
	writeJSON(w, http.StatusOK, map[string]any{"notes": notes})
}

func (s *Server) createFollowUp(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	// Follow-up asinkron dihapus: tidak ada kewajiban membalas di luar
	// sesi. Profesional menulis ringkasan sesi (summary_for_patient).
	_ = claims
	writeJSON(w, http.StatusGone, map[string]string{
		"error": "Fitur follow-up di luar sesi sudah dihapus. Tulis ringkasan sesi setelah sesi berjalan.",
	})
}

func (s *Server) listFollowUps(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	professionalID := ""
	if claims.Role == "professional" {
		professionalID = claims.Subject
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	messages, err := s.store.ListFollowUpMessages(r.Context(), patientID, professionalID, claims.Role, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, fmt.Errorf("list follow-ups failed: %w", err))
		return
	}
	_ = s.store.AddAuditLog(r.Context(), claims.Subject, patientID, "follow_ups.viewed", "follow_up_message", "", nil)
	writeJSON(w, http.StatusOK, map[string]any{"follow_ups": messages})
}

func (s *Server) markFollowUpRead(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can mark follow-ups as read"))
		return
	}
	message, err := s.store.MarkFollowUpRead(r.Context(), claims.Subject, r.PathValue("follow_up_id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"follow_up": message})
}

func (s *Server) createMoodCheckin(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can create mood check-ins"))
		return
	}
	var req moodCheckinRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	req.Mood = strings.ToLower(strings.TrimSpace(req.Mood))
	req.Note = trimMax(req.Note, 2000)
	if !oneOf(req.Mood, "great", "good", "okay", "sad", "awful") {
		writeError(w, http.StatusBadRequest, errors.New("invalid mood value"))
		return
	}
	if req.SleepHours < 0 || req.SleepHours > 24 ||
		req.Energy < 0 || req.Energy > 10 ||
		req.Anxiety < 0 || req.Anxiety > 10 ||
		req.Irritability < 0 || req.Irritability > 10 {
		writeError(w, http.StatusBadRequest, errors.New("mood metric is out of range"))
		return
	}
	item, err := s.store.UpsertMoodCheckin(r.Context(), store.MoodCheckin{
		PatientID:       claims.Subject,
		Mood:            req.Mood,
		SleepHours:      req.SleepHours,
		Energy:          req.Energy,
		Anxiety:         req.Anxiety,
		Irritability:    req.Irritability,
		Note:            req.Note,
		MedicationTaken: req.MedicationTaken,
		OccurredAt:      parseOptionalTime(req.OccurredAt),
	})
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"mood": item})
}

func (s *Server) listMoodCheckins(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.consentAllows(r, patientID, claims.Subject, "mood_diary") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan data mood/diary"))
		return
	}
	limit := 20
	if raw := r.URL.Query().Get("limit"); raw != "" {
		parsed, parseErr := strconv.Atoi(raw)
		if parseErr == nil && parsed >= 0 {
			limit = parsed
		}
	}
	items, err := s.store.ListMoodCheckins(r.Context(), patientID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"moods": items})
}

func (s *Server) createDiaryEntry(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can create diary entries"))
		return
	}
	var req diaryEntryRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if len(req.Title) > 160 {
		writeError(w, http.StatusBadRequest, errors.New("judul diary maksimal 160 byte"))
		return
	}
	if len(req.Note) > 6000 {
		writeError(w, http.StatusBadRequest, errors.New("isi diary maksimal 6000 byte"))
		return
	}
	req.Mood = strings.ToLower(strings.TrimSpace(req.Mood))
	req.Title = trimMax(req.Title, 160)
	req.Note = trimMax(req.Note, 6000)
	if req.Mood != "" && !oneOf(req.Mood, "great", "good", "okay", "sad", "awful") {
		writeError(w, http.StatusBadRequest, errors.New("invalid diary mood value"))
		return
	}
	item, err := s.store.UpsertDiaryEntry(r.Context(), store.DiaryEntry{
		PatientID:  claims.Subject,
		Mood:       req.Mood,
		Title:      req.Title,
		Note:       req.Note,
		OccurredAt: parseOptionalTime(req.OccurredAt),
	})
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"diary": item})
}

func (s *Server) listDiaryEntries(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	w.Header().Set("Cache-Control", "private, no-store")
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	limit := 20
	if raw := r.URL.Query().Get("limit"); raw != "" {
		parsed, parseErr := strconv.Atoi(raw)
		if parseErr == nil && parsed >= 0 {
			limit = parsed
		}
	}
	if claims.Role == "professional" {
		items, err := s.store.ListDiaryEntriesForProfessional(r.Context(), patientID, claims.Subject, limit)
		if err != nil {
			writeError(w, http.StatusInternalServerError, errors.New("gagal membaca diary pasien"))
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"diaries": items})
		return
	}
	items, err := s.store.ListDiaryEntries(r.Context(), patientID, false, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, errors.New("gagal membaca diary"))
		return
	}
	ids := make([]string, 0, len(items))
	for _, item := range items {
		ids = append(ids, item.ID)
	}
	recipients, err := s.store.ListDiaryRecipients(r.Context(), patientID, ids)
	if err != nil {
		writeError(w, http.StatusInternalServerError, errors.New("gagal membaca daftar penerima diary"))
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"diaries": items, "diary_access": recipients})
}

func (s *Server) updateDiaryEntry(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can update diary entries"))
		return
	}
	var req diaryEntryRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	if len(req.Title) > 160 {
		writeError(w, http.StatusBadRequest, errors.New("judul diary maksimal 160 byte"))
		return
	}
	if len(req.Note) > 6000 {
		writeError(w, http.StatusBadRequest, errors.New("isi diary maksimal 6000 byte"))
		return
	}
	req.Mood = strings.ToLower(strings.TrimSpace(req.Mood))
	req.Title = trimMax(req.Title, 160)
	req.Note = trimMax(req.Note, 6000)
	if req.Mood != "" && !oneOf(req.Mood, "great", "good", "okay", "sad", "awful") {
		writeError(w, http.StatusBadRequest, errors.New("invalid diary mood value"))
		return
	}
	if req.Title == "" {
		req.Title = "Catatan harian"
	}
	if req.Note == "" {
		req.Note = "Tidak ada catatan."
	}
	diaryID := r.PathValue("diary_id")
	item, err := s.store.UpdateDiaryEntry(r.Context(), claims.Subject, diaryID, store.DiaryEntry{
		Mood:  req.Mood,
		Title: req.Title,
		Note:  req.Note,
	})
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("diary tidak ditemukan"))
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"diary": item})
}

func (s *Server) deleteDiaryEntry(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can delete diary entries"))
		return
	}
	diaryID := r.PathValue("diary_id")
	if err := s.store.DeleteDiaryEntry(r.Context(), claims.Subject, diaryID); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			writeError(w, http.StatusNotFound, errors.New("diary tidak ditemukan"))
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}

func (s *Server) updateDiaryFeedback(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	// Balasan diary asinkron dihapus: profesional menanggapi saat sesi
	// berjalan (lihat chat permission + ringkasan sesi).
	_ = claims
	writeJSON(w, http.StatusGone, map[string]string{
		"error": "Fitur balasan diary di luar sesi sudah dihapus. Bahas diary pasien saat sesi berjalan.",
	})
}

func (s *Server) createMedication(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req medicationRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	// Profesional terverifikasi boleh meresepkan obat ke pasien terhubung
	// (dengan konsen medications). Pasien menambah obat untuk dirinya sendiri.
	patientID := claims.Subject
	if claims.Role == "professional" {
		if !s.requireVerifiedProfessional(w, r, claims) {
			return
		}
		// Hanya Psikiater (Sp.KJ) yang boleh meresepkan obat. Psikolog (M.Psi)
		// tidak dapat memberikan obat — tolak di sini agar klien tidak menerima
		// 403 yang membingungkan dari jalur lain.
		cred, credErr := s.store.GetProfessionalCredential(r.Context(), claims.Subject)
		if credErr != nil {
			writeError(w, http.StatusForbidden, errors.New("kredensial profesional tidak ditemukan"))
			return
		}
		if !isPsychiatristSpecialization(cred.Specialization) {
			writeError(w, http.StatusForbidden, errors.New("hanya Psikiater (Sp.KJ) yang dapat meresepkan obat. Psikolog (M.Psi) tidak dapat memberikan obat"))
			return
		}
		resolved, err := s.authorizePatientAccess(r, claims, req.PatientID)
		if err != nil {
			writeError(w, http.StatusForbidden, err)
			return
		}
		patientID = resolved
	} else if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients and professionals can create medications"))
		return
	}
	req.Name = trimMax(req.Name, 160)
	req.Dosage = trimMax(req.Dosage, 80)
	req.Form = trimMax(req.Form, 80)
	req.ReminderTime = trimMax(req.ReminderTime, 16)
	req.RelationToMeal = trimMax(req.RelationToMeal, 80)
	req.Source = trimMax(req.Source, 80)
	if req.Name == "" {
		writeError(w, http.StatusBadRequest, errors.New("nama obat wajib diisi"))
		return
	}
	if req.Source == "" {
		req.Source = "Profesional"
	}
	stock := 0
	if req.CurrentStock != nil {
		stock = *req.CurrentStock
	}
	if stock < 0 || req.AlertBelow < 0 {
		writeError(w, http.StatusBadRequest, errors.New("medication stock values cannot be negative"))
		return
	}
	medicationID := ""
	if key := r.Header.Get("Idempotency-Key"); key != "" {
		if len(key) > 128 || strings.IndexFunc(key, func(r rune) bool { return r < 33 || r > 126 }) >= 0 {
			writeError(w, http.StatusBadRequest, errors.New("Idempotency-Key tidak valid"))
			return
		}
		medicationID = store.ClinicalRetryID("medication", claims.Subject+":"+patientID, key)
	}
	input := store.Medication{
		ID:             medicationID,
		PatientID:      patientID,
		Name:           req.Name,
		Dosage:         req.Dosage,
		Form:           req.Form,
		ReminderTime:   req.ReminderTime,
		RelationToMeal: req.RelationToMeal,
		CurrentStock:   stock,
		AlertBelow:     req.AlertBelow,
		Source:         req.Source,
		Schedule:       req.Schedule,
	}
	var item store.Medication
	var message *store.ChatMessage
	var err error
	if claims.Role == "professional" {
		item, message, err = s.store.SaveClinicalProfileMedication(r.Context(), claims.Subject, strings.TrimSpace(r.URL.Query().Get("session_id")), input, false)
	} else {
		item, err = s.store.UpsertMedication(r.Context(), input)
	}
	if err != nil {
		if errors.Is(err, store.ErrClinicalProfileForbidden) {
			writeError(w, http.StatusForbidden, err)
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	s.publishClinicalChange(patientID, "medications")
	s.publishClinicalProfileCard(r.Context(), message)
	if message != nil {
		s.notifyPatient(r, patientID, "medication_added", "", "", map[string]string{
			"professional_id": claims.Subject, "medication_id": item.ID,
		})
	}
	writeJSON(w, http.StatusCreated, map[string]any{"medication": medicationForResponse(item)})
}

// resolveMedicationPatient menentukan patient_id yang sah untuk operasi
// ubah/hapus obat. Pasien hanya boleh menyentuh datanya sendiri; profesional
// harus lolos verifikasi, punya akses ke pasien, dan mendapat konsen
// "medications". Mengembalikan false bila respons error sudah ditulis.
func (s *Server) resolveMedicationPatient(w http.ResponseWriter, r *http.Request, claims auth.Claims, requestedPatientID string) (string, bool) {
	if claims.Role == "professional" {
		if !s.requireVerifiedProfessional(w, r, claims) {
			return "", false
		}
		cred, err := s.store.GetProfessionalCredential(r.Context(), claims.Subject)
		if err != nil || !isPsychiatristSpecialization(cred.Specialization) {
			writeError(w, http.StatusForbidden, errors.New("hanya Psikiater yang dapat mengubah obat"))
			return "", false
		}
		resolved, err := s.authorizePatientAccess(r, claims, requestedPatientID)
		if err != nil {
			writeError(w, http.StatusForbidden, err)
			return "", false
		}
		return resolved, true
	}
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients and professionals can manage medications"))
		return "", false
	}
	return claims.Subject, true
}

// updateMedication mengubah obat yang sudah ada.
//
// Nomor obat diambil dari path, bukan dari body: kalau id ikut di body,
// klien yang lupa mengirimnya akan diam-diam membuat baris duplikat lagi.
func (s *Server) updateMedication(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	medicationID := strings.TrimSpace(r.PathValue("medication_id"))
	if medicationID == "" {
		writeError(w, http.StatusBadRequest, errors.New("medication_id wajib diisi"))
		return
	}
	var req medicationRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	patientID, ok := s.resolveMedicationPatient(w, r, claims, req.PatientID)
	if !ok {
		return
	}
	req.Name = trimMax(req.Name, 160)
	req.Dosage = trimMax(req.Dosage, 80)
	req.Form = trimMax(req.Form, 80)
	req.ReminderTime = trimMax(req.ReminderTime, 16)
	req.RelationToMeal = trimMax(req.RelationToMeal, 80)
	req.Source = trimMax(req.Source, 80)
	if req.Name == "" {
		writeError(w, http.StatusBadRequest, errors.New("nama obat wajib diisi"))
		return
	}
	stock := 0
	if req.CurrentStock != nil {
		stock = *req.CurrentStock
	}
	if stock < 0 || req.AlertBelow < 0 {
		writeError(w, http.StatusBadRequest, errors.New("medication stock values cannot be negative"))
		return
	}
	input := store.Medication{
		ID:             medicationID,
		PatientID:      patientID,
		Name:           req.Name,
		Dosage:         req.Dosage,
		Form:           req.Form,
		ReminderTime:   req.ReminderTime,
		RelationToMeal: req.RelationToMeal,
		CurrentStock:   stock,
		KeepStock:      req.CurrentStock == nil,
		AlertBelow:     req.AlertBelow,
		Source:         req.Source,
		Schedule:       req.Schedule,
	}
	var item store.Medication
	var message *store.ChatMessage
	var err error
	if claims.Role == "professional" {
		input.Source = ""
		item, message, err = s.store.SaveClinicalProfileMedication(r.Context(), claims.Subject, strings.TrimSpace(r.URL.Query().Get("session_id")), input, true)
	} else {
		item, err = s.store.UpdateMedication(r.Context(), patientID, medicationID, input)
	}
	if err != nil {
		if errors.Is(err, store.ErrClinicalProfileForbidden) {
			writeError(w, http.StatusForbidden, err)
			return
		}
		if errors.Is(err, store.ErrMedicationNotFound) {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "obat tidak ditemukan"})
			return
		}
		writeError(w, http.StatusBadRequest, err)
		return
	}
	s.publishClinicalChange(patientID, "medications")
	s.publishClinicalProfileCard(r.Context(), message)
	writeJSON(w, http.StatusOK, map[string]any{"medication": medicationForResponse(item)})
}

// deleteMedication melakukan soft delete agar riwayat log tetap terkait.
// Profesional boleh menghapus obat pasien yang memberinya konsen, dengan
// patient_id dikirim lewat query string.
func (s *Server) deleteMedication(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	medicationID := strings.TrimSpace(r.PathValue("medication_id"))
	if medicationID == "" {
		writeError(w, http.StatusBadRequest, errors.New("medication_id wajib diisi"))
		return
	}
	patientID, ok := s.resolveMedicationPatient(w, r, claims, r.URL.Query().Get("patient_id"))
	if !ok {
		return
	}
	if claims.Role == "professional" && !s.requireSessionNoteMutation(w, r, claims, patientID, "medications") {
		return
	}
	if err := s.store.DeleteMedication(r.Context(), patientID, medicationID,
		claims.Role == "professional" && strings.TrimSpace(r.URL.Query().Get("session_id")) != ""); err != nil {
		if errors.Is(err, store.ErrMedicationNotFound) {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "obat tidak ditemukan"})
			return
		}
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	s.publishClinicalChange(patientID, "medications")
	writeJSON(w, http.StatusOK, map[string]interface{}{"deleted": true})
}

func (s *Server) listMedications(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.clinicalProfileConsentAllows(r, patientID, claims.Subject, "medications") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan data obat"))
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	items, err := s.store.ListMedications(r.Context(), patientID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"medications": medicationsForResponse(items)})
}

func (s *Server) createMedicationLog(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can create medication logs"))
		return
	}
	var req medicationLogRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	req.MedicationName = trimMax(req.MedicationName, 160)
	req.Status = strings.ToLower(strings.TrimSpace(req.Status))
	if req.Status == "" {
		req.Status = "taken"
	}
	// "partial" (sebagian diminum) memang ditawarkan di aplikasi. Sebelumnya
	// status ini ditolak di sini sehingga setiap log "Partial" gagal dengan
	// 400 dan tidak pernah tercatat di server.
	if !oneOf(req.Status, "taken", "skipped", "missed", "partial") {
		writeError(w, http.StatusBadRequest, errors.New("invalid medication log status"))
		return
	}
	item, err := s.store.CreateMedicationLog(r.Context(), store.MedicationLog{
		PatientID:      claims.Subject,
		MedicationID:   req.MedicationID,
		MedicationName: req.MedicationName,
		Status:         req.Status,
		TakenAt:        parseOptionalTime(req.TakenAt),
	})
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{"medication_log": item})
}

func (s *Server) listMedicationLogs(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.consentAllows(r, patientID, claims.Subject, "medications") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan data obat"))
		return
	}
	limit := 20
	if raw := r.URL.Query().Get("limit"); raw != "" {
		parsed, parseErr := strconv.Atoi(raw)
		if parseErr == nil && parsed >= 0 {
			limit = parsed
		}
	}
	items, err := s.store.ListMedicationLogs(r.Context(), patientID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"medication_logs": items})
}

func (s *Server) timeline(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	if claims.Role == "professional" && !s.consentAllows(r, patientID, claims.Subject, "timeline") {
		writeError(w, http.StatusForbidden, errors.New("pasien belum membagikan data timeline"))
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	var professionalID string
	if claims.Role == "professional" {
		professionalID = claims.Subject
	}
	events, err := s.store.ListTimelineEvents(r.Context(), patientID, professionalID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	_ = s.store.AddAuditLog(r.Context(), claims.Subject, patientID, "timeline.viewed", "timeline", "", nil)
	writeJSON(w, http.StatusOK, map[string]any{"events": events})
}

func (s *Server) auditLogs(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID, err := s.authorizePatientAccess(r, claims, r.URL.Query().Get("patient_id"))
	if err != nil {
		writeError(w, http.StatusForbidden, err)
		return
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	logs, err := s.store.ListAuditLogs(r.Context(), patientID, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"audit_logs": logs})
}

func (s *Server) getPrivacyConsent(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can view privacy consent settings"))
		return
	}
	professionalID := r.URL.Query().Get("professional_id")
	if professionalID == "" {
		writeError(w, http.StatusBadRequest, errors.New("professional_id is required"))
		return
	}
	consent, err := s.store.GetPatientDataConsent(r.Context(), claims.Subject, professionalID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"consent": consent})
}

func (s *Server) updatePrivacyConsent(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	if claims.Role != "patient" {
		writeError(w, http.StatusForbidden, errors.New("only patients can update privacy consent settings"))
		return
	}
	var req privacyConsentRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	// Default MATI: pasien memberi izin eksplisit per kategori saat
	// membeli paket (consent sheet). Opt-out diam-diam dihapus.
	shareHealthRecord := false
	if req.ShareHealthRecord != nil {
		shareHealthRecord = *req.ShareHealthRecord
	}
	shareGoals := false
	if req.ShareGoals != nil {
		shareGoals = *req.ShareGoals
	}
	shareTherapyRecords := false
	if req.ShareTherapyRecords != nil {
		shareTherapyRecords = *req.ShareTherapyRecords
	}
	consent, err := s.store.SavePatientDataConsent(r.Context(), store.PatientDataConsent{
		PatientID:           claims.Subject,
		ProfessionalID:      req.ProfessionalID,
		ShareScreenings:     req.ShareScreenings,
		ShareMoodDiary:      req.ShareMoodDiary,
		ShareMedications:    req.ShareMedications,
		ShareHealthRecord:   shareHealthRecord,
		ShareGoals:          shareGoals,
		ShareTherapyRecords: shareTherapyRecords,
	}, req.ShareTimeline)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"consent": consent})
}

func (s *Server) listMessages(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	patientID := strings.TrimSpace(r.URL.Query().Get("patient_id"))
	professionalID := strings.TrimSpace(r.URL.Query().Get("professional_id"))
	if patientID == "" || professionalID == "" {
		writeError(w, http.StatusBadRequest, errors.New("patient_id and professional_id are required"))
		return
	}
	if claims.Subject != patientID && claims.Subject != professionalID {
		writeError(w, http.StatusForbidden, errors.New("not authorized to view this conversation"))
		return
	}
	canonicalPatientID, canonicalProfessionalID, linked, err := s.store.AreUsersLinked(r.Context(), patientID, professionalID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if !linked {
		// Quick consult tanpa link permanen tetap boleh baca riwayat
		// bila pernah ada sesi/paket di antara keduanya.
		hasRel, rerr := s.store.PairRelation(r.Context(), patientID, professionalID)
		if rerr != nil {
			writeError(w, http.StatusInternalServerError, rerr)
			return
		}
		if !hasRel {
			writeError(w, http.StatusForbidden, errors.New("users are not linked"))
			return
		}
		canonicalPatientID, canonicalProfessionalID = patientID, professionalID
	}
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	before := strings.TrimSpace(r.URL.Query().Get("before"))
	if len(before) > 256 {
		writeError(w, http.StatusBadRequest, errors.New("cursor riwayat tidak valid"))
		return
	}
	messages, err := s.store.ListChatMessages(r.Context(), canonicalPatientID, canonicalProfessionalID, before, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if messages == nil {
		messages = []store.ChatMessage{}
	}
	_ = s.store.AddAuditLog(r.Context(), claims.Subject, canonicalPatientID, "chat_messages.viewed", "chat_message", "", nil)
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, map[string]any{"messages": messages})
}

type sendMessageRequest struct {
	ClientMessageID string          `json:"client_message_id"`
	RecipientID     string          `json:"recipient_id"`
	Text            string          `json:"text"`
	Kind            string          `json:"kind"`
	Metadata        json.RawMessage `json:"metadata"`
}

// sendMessage mengirim pesan (teks atau share terstruktur) lewat REST.
// Berguna sebagai fallback saat WebSocket tidak tersambung dan untuk
// membagikan ringkasan/assessment/resep/goals ke chat.
func (s *Server) sendMessage(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	var req sendMessageRequest
	if err := readJSON(r, &req); err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	recipientID := strings.TrimSpace(req.RecipientID)
	if recipientID == "" {
		writeError(w, http.StatusBadRequest, errors.New("recipient_id wajib diisi"))
		return
	}
	if recipientID == claims.Subject {
		writeError(w, http.StatusBadRequest, errors.New("tidak bisa mengirim pesan ke diri sendiri"))
		return
	}
	hasMetadata := len(req.Metadata) > 0 && string(req.Metadata) != "null"
	text := strings.TrimSpace(req.Text)
	if text == "" && !hasMetadata {
		writeError(w, http.StatusBadRequest, errors.New("text atau metadata wajib diisi"))
		return
	}
	if len(text) > 5000 {
		text = text[:5000]
	}
	kind := strings.ToLower(strings.TrimSpace(req.Kind))
	if kind == "clinical_profile" {
		writeError(w, http.StatusForbidden, errors.New("kartu Profil Klinis dibuat otomatis"))
		return
	}
	if claims.Role != "professional" && (kind == "attachment" || kind == "assessment_request" || kind == "therapy_request" || kind == "session_summary" || kind == "session_follow_up") {
		writeError(w, http.StatusForbidden, errors.New("kartu ini hanya dapat dikirim profesional sesi"))
		return
	}
	isShare := kind != "" && kind != "text"
	patientID, professionalID, linked, err := s.store.AreUsersLinked(r.Context(), claims.Subject, recipientID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if !linked {
		// Tanpa link permanen: chat hanya bila pernah ada sesi/paket.
		relPatient, relProf, hasRel, rerr := s.resolveChatPair(r, claims, recipientID)
		if rerr != nil || !hasRel {
			writeError(w, http.StatusForbidden, errors.New("kamu belum terhubung dengan pengguna tersebut"))
			return
		}
		patientID, professionalID = relPatient, relProf
	}
	// Kebijakan chat: teks hanya saat sesi berjalan; share data milik
	// pasien butuh paket aktif; profesional tidak membalas di luar sesi.
	access, aerr := s.store.ChatAccessFor(r.Context(), patientID, professionalID, claims.Role)
	if aerr != nil {
		writeError(w, http.StatusInternalServerError, aerr)
		return
	}
	followUpID := ""
	if kind == "session_follow_up" {
		var metadata json.RawMessage
		followUpID, metadata, err = s.store.ValidateSessionFollowUp(r.Context(), patientID, professionalID, req.Metadata)
		if err != nil {
			writeError(w, http.StatusForbidden, err)
			return
		}
		req.Metadata = metadata
		text = "Rekomendasi Sesi Lanjutan"
	} else if isShare {
		if claims.Role == "professional" {
			metadata, err := s.store.ValidateProfessionalChatCard(r.Context(), patientID, professionalID, kind, req.Metadata, access)
			if err != nil {
				writeError(w, http.StatusForbidden, err)
				return
			}
			req.Metadata = metadata
		} else if claims.Role != "patient" || !access.CanShare {
			writeError(w, http.StatusForbidden, errors.New("berbagi data butuh paket sesi aktif. "+access.Reason))
			return
		}
	} else if !access.CanSendText {
		writeError(w, http.StatusForbidden, errors.New(access.Reason))
		return
	}
	senderName := ""
	if user, err := s.store.GetUserByID(r.Context(), claims.Subject); err == nil {
		senderName = user.DisplayName
	}
	messageID := generateChatMessageID()
	if followUpID != "" {
		messageID = store.ClinicalRetryID("session_follow_up", claims.Subject, followUpID)
	} else if req.ClientMessageID != "" {
		if !store.ValidClinicalClientID(req.ClientMessageID) {
			writeError(w, http.StatusBadRequest, errors.New("client_message_id harus UUID"))
			return
		}
		messageID = store.ClinicalRetryID("message", claims.Subject, req.ClientMessageID)
	}
	saved, err := s.store.CreateChatMessage(r.Context(), store.ChatMessage{
		ID:             messageID,
		PatientID:      patientID,
		ProfessionalID: professionalID,
		SenderID:       claims.Subject,
		SenderName:     senderName,
		Text:           text,
		Kind:           req.Kind,
		Metadata:       req.Metadata,
		CreatedAt:      clock.Now(),
	})
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	s.publishChatMessage(saved, recipientID)
	// Push FCM ke penerima — hanya pesan teks percakapan (kartu share tidak
	// memicu push). notifyChatPush menahan bila sesi tidak aktif, penerima
	// online, atau dalam cooldown.
	if !isShare {
		s.notifyChatMessage(r.Context(), saved, recipientID, access)
	}
	writeJSON(w, http.StatusCreated, map[string]any{"message": saved})
}

func (s *Server) publishChatMessage(saved store.ChatMessage, recipientID string) {
	if s.hub != nil {
		data := map[string]any{
			"id":           saved.ID,
			"sender_id":    saved.SenderID,
			"sender_name":  saved.SenderName,
			"recipient_id": recipientID,
			"text":         saved.Text,
			"kind":         saved.Kind,
			"timestamp":    saved.CreatedAt.Format(time.RFC3339),
		}
		if len(saved.Metadata) > 0 {
			data["metadata"] = json.RawMessage(saved.Metadata)
		}
		event := realtime.Event{Type: "chat_message", Data: data}
		s.hub.Publish(saved.SenderID, event)
		s.hub.Publish(recipientID, event)
	}
}

// notifyChatMessage keeps the consultation notice independent of whether an OS
// push is eligible. The outbox still checks both participants and active care.
func (s *Server) notifyChatMessage(ctx context.Context, message store.ChatMessage, recipientID string, access store.ChatAccess) {
	body := strings.TrimSpace(message.Text)
	if body == "" || message.Kind != "text" {
		return
	}
	patientNotice := message.SenderID == message.PatientID && recipientID == message.ProfessionalID &&
		(access.InSession || access.NextSession != nil || access.ActivePackage)
	deliverPush := access.InSession && (s.hub == nil || !s.hub.IsOnline(recipientID))
	if !deliverPush && !patientNotice {
		return
	}

	name := strings.TrimSpace(message.SenderName)
	if name == "" {
		name = "akun terhubung"
	}
	title := name
	if patientNotice {
		title, body = careNotificationCopy("patient_consultation_message", "professional", name, time.Time{}, time.Time{}, 0)
	} else if r := []rune(body); len(r) > 120 {
		body = string(r[:120])
	}
	s.persistNotification(ctx, store.Notification{
		UserID: recipientID, Type: "chat_message", SuppressPush: !deliverPush,
		Title: title, Body: body,
		Data: map[string]string{
			"kind":            "chat_message",
			"event_key":       message.ID,
			"sender_id":       message.SenderID,
			"sender_name":     name,
			"session_id":      access.SessionID,
			"patient_id":      message.PatientID,
			"professional_id": message.ProfessionalID,
		},
	})
}

// resolveChatPair menentukan pasangan chat utk peran pemanggil, menerima
// relasi longgar (sesi/paket) selain link aktif.
func (s *Server) resolveChatPair(r *http.Request, claims auth.Claims, otherID string) (patientID, professionalID string, ok bool, err error) {
	otherID = strings.TrimSpace(otherID)
	if otherID == "" || otherID == claims.Subject {
		return "", "", false, errors.New("recipient tidak valid")
	}
	switch claims.Role {
	case "patient":
		patientID, professionalID = claims.Subject, otherID
	case "professional":
		patientID, professionalID = otherID, claims.Subject
	default:
		return "", "", false, errors.New("role is not allowed")
	}
	ok, err = s.store.PairRelation(r.Context(), patientID, professionalID)
	return patientID, professionalID, ok, err
}

// generateChatMessageID membuat id unik untuk pesan chat (uuid v4 sederhana).
func generateChatMessageID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return fmt.Sprintf("msg-%d", time.Now().UnixNano())
	}
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

func (s *Server) listNotifications(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	items, err := s.store.ListNotifications(r.Context(), claims.Subject, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	for i := range items {
		items[i] = s.presentCareNotification(r.Context(), claims.Role, items[i])
	}
	writeJSON(w, http.StatusOK, map[string]any{"notifications": items})
}

func (s *Server) markNotificationRead(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	item, err := s.store.MarkNotificationRead(r.Context(), claims.Subject, r.PathValue("notification_id"))
	if err != nil {
		writeError(w, http.StatusBadRequest, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"notification": s.presentCareNotification(r.Context(), claims.Role, item)})
}

func (s *Server) markAllNotificationsRead(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	count, err := s.store.MarkAllNotificationsRead(r.Context(), claims.Subject)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"updated": count})
}

func (s *Server) testNotification(w http.ResponseWriter, r *http.Request, claims auth.Claims) {
	notification, err := s.store.CreateNotification(r.Context(), store.Notification{
		UserID: claims.Subject,
		Type:   "test",
		Title:  "Malva",
		Body:   "Ada pembaruan di Malva. Buka aplikasi untuk melihat detail.",
		Data: map[string]string{
			"kind": "test",
		},
		// Endpoint uji TIDAK boleh memicu FCM (hindari push uji yang mengganggu).
		SuppressPush: true,
	})
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	s.hub.Publish(claims.Subject, realtime.Event{
		Type: "notification.created",
		Data: notification,
	})
	writeJSON(w, http.StatusCreated, map[string]any{"notification": notification})
}

func (s *Server) realtimeWS(w http.ResponseWriter, r *http.Request) {
	claims, err := s.claimsFromRequest(r)
	if err != nil {
		writeError(w, http.StatusUnauthorized, err)
		return
	}
	s.hub.ServeWS(w, r, claims.Subject, claims.Role)
}

func (s *Server) authorizeScreeningPatient(r *http.Request, claims auth.Claims, requestedPatientID string) (string, error) {
	switch claims.Role {
	case "patient":
		if requestedPatientID != "" && requestedPatientID != claims.Subject {
			return "", errors.New("patients can only submit their own screening")
		}
		return claims.Subject, nil
	case "professional":
		if requestedPatientID == "" {
			return "", errors.New("patient_id is required for professional submissions")
		}
		linked, err := s.store.ProfessionalLinkedToPatient(r.Context(), claims.Subject, requestedPatientID)
		if err != nil {
			return "", err
		}
		if !linked {
			return "", errors.New("professional is not linked to this patient")
		}
		return requestedPatientID, nil
	case "admin":
		if requestedPatientID == "" {
			return "", errors.New("patient_id is required")
		}
		return requestedPatientID, nil
	default:
		return "", errors.New("role is not allowed")
	}
}

func (s *Server) authorizePatientAccess(r *http.Request, claims auth.Claims, requestedPatientID string) (string, error) {
	switch claims.Role {
	case "patient":
		if requestedPatientID != "" && requestedPatientID != claims.Subject {
			return "", errors.New("patients can only access their own data")
		}
		return claims.Subject, nil
	case "professional":
		if requestedPatientID == "" {
			return "", errors.New("patient_id is required for professional access")
		}
		linked, err := s.store.ProfessionalLinkedToPatient(r.Context(), claims.Subject, requestedPatientID)
		if err != nil {
			return "", err
		}
		if !linked {
			return "", errors.New("professional is not linked to this patient")
		}
		return requestedPatientID, nil
	default:
		return "", errors.New("role is not allowed")
	}
}

func (s *Server) consentAllows(r *http.Request, patientID, professionalID, scope string) bool {
	active, err := s.store.PatientDataAccessActive(r.Context(), patientID, professionalID)
	if err != nil || !active {
		return false
	}
	consent, err := s.store.GetPatientDataConsent(r.Context(), patientID, professionalID)
	if err != nil {
		s.logger.Warn("load patient consent failed", "error", err)
		return false
	}
	switch scope {
	case "screenings":
		return consent.ShareScreenings
	case "mood_diary", "mood":
		return consent.ShareMoodDiary
	case "diary":
		return consent.ShareDiaryCheckin
	case "medications":
		return consent.ShareMedications
	case "timeline":
		return consent.ShareTimeline
	case "health_record":
		return consent.ShareHealthRecord
	case "goals":
		return consent.ShareGoals
	case "therapy_records":
		// Izin kategori Therapy Record: profesional boleh melihat SEMUA
		// worksheet terapi pasien, bukan hanya yang dibagikan satu per satu.
		return consent.ShareTherapyRecords
	default:
		return false
	}
}

func (s *Server) notifyPatient(r *http.Request, patientID, kind, title, body string, data map[string]string) {
	s.notifyUser(r.Context(), patientID, kind, title, body, data)
}

// notifyUser mengirim notifikasi tanpa membutuhkan *http.Request, sehingga
// bisa dipakai background job (mis. pengingat sesi).
//
// Menerapkan kebijakan push per-role (notification_policy.go): pasien hanya
// di-push untuk peristiwa penting, dan jenis low-priority digabung menjadi satu
// baris digest harian; profesional hanya di-push untuk sesi & chat.
func (s *Server) notifyUser(ctx context.Context, userID, kind, title, body string, data map[string]string) {
	if kind == "therapy_shared" {
		return
	}
	data = maps.Clone(data)
	if data == nil {
		data = map[string]string{}
	}
	data["kind"] = kind
	delete(data, "meeting_url")

	// Penjaga entity-level: notifikasi sesi (jadwal/pengingat/link siap) hanya
	// dibuat sekali per sesi per pengguna. Retry atau jalur ganda tidak boleh
	// membuat baris/push kedua untuk peristiwa yang sama.
	if sessionNotificationDeduped(kind) {
		if sessionID := strings.TrimSpace(data["session_id"]); sessionID != "" {
			data["event_key"] = sessionID
			if exists, err := s.store.NotificationExistsForSession(ctx, userID, kind, sessionID); err == nil && exists {
				return
			}
		}
	}

	// Tentukan role penerima untuk menerapkan kebijakan push. Bila gagal,
	// jangan telan notifikasi: tetap buat in-app tanpa push (role kosong ->
	// pushAllowed false).
	role, roleErr := s.store.GetUserRole(ctx, userID)
	if roleErr != nil {
		s.logger.Warn("gagal menentukan role penerima notifikasi", "error", roleErr, "kind", kind)
		role = ""
	}

	if hasCareNotificationCopy(kind) {
		formatted := s.presentCareNotification(ctx, role, store.Notification{
			UserID: userID, Type: kind, Title: title, Body: body, Data: data, CreatedAt: clock.Now(),
		})
		if formatted.Title == "" {
			loginName := "akun terhubung"
			at, _ := time.Parse(time.RFC3339, data["scheduled_at"])
			expires, _ := time.Parse(time.RFC3339, data["expires_at"])
			count, _ := strconv.Atoi(data["total_sessions"])
			formatted.Title, formatted.Body = careNotificationCopy(kind, role, loginName, at, expires, count)
		}
		title, body = formatted.Title, formatted.Body
		if title == "" {
			return
		}
		data["copy_version"] = "1"
	}
	title, body = cleanNotificationText(title, clock.Now()), cleanNotificationText(body, clock.Now())
	// Pasien + jenis low-priority -> gabung menjadi satu baris digest harian.
	if role == "patient" && isDigestKind(kind) {
		professionalID := data["professional_id"]
		professionalName := "akun terhubung"
		if professionalID != "" {
			if u, err := s.store.GetUserByID(ctx, professionalID); err == nil && strings.TrimSpace(u.DisplayName) != "" {
				professionalName = strings.TrimSpace(u.DisplayName)
			}
		}
		digest, err := s.store.UpsertDailyDigest(ctx, store.Notification{
			UserID: userID,
			Type:   kind,
			Title:  title,
			Body:   digestBody(kind, 1, professionalName),
			Data:   data,
		}, func(count int) string {
			return digestBody(kind, count, professionalName)
		})
		if err != nil {
			s.logger.Warn("gagal membuat digest notifikasi pasien", "error", err, "kind", kind)
			return
		}
		if s.hub != nil {
			s.hub.Publish(userID, realtime.Event{
				Type: "notification.created",
				Data: digest,
			})
		}
		return
	}

	s.persistNotification(ctx, store.Notification{
		UserID: userID, Type: kind, Title: title, Body: body, Data: data,
		SuppressPush: !pushAllowed(role, kind),
	})
}

func (s *Server) persistNotification(ctx context.Context, input store.Notification) {
	now := clock.Now()
	input.Title = cleanNotificationText(input.Title, now)
	input.Body = cleanNotificationText(input.Body, now)
	if input.Body == "" && input.Type == "chat_message" {
		input.Body = "Ada pesan baru di Malva."
	}
	notification, err := s.store.CreateNotification(ctx, input)
	if err != nil {
		s.logger.Warn("create patient notification failed", "error", err, "kind", input.Type)
		return
	}
	if notification.ID == "" {
		return
	}
	if s.hub != nil {
		s.hub.Publish(input.UserID, realtime.Event{
			Type: "notification.created",
			Data: notification,
		})
	}
}

// broadcastProfessionalProfileUpdate menyiarkan perubahan profil profesional
// (foto & video intro) ke semua pasien yang terhubung aktif. Tujuannya agar
// sisi pasien memuat ulang data secara otomatis tanpa refresh manual.
// Best-effort: kegagalan siaran tidak boleh menggagalkan penyimpanan profil.
func (s *Server) broadcastProfessionalProfileUpdate(ctx context.Context, professionalID string) {
	if s.hub == nil || strings.TrimSpace(professionalID) == "" {
		return
	}
	linkedUsers, err := s.store.ListLinkedUsers(ctx, professionalID)
	if err != nil {
		s.logger.Warn("gagal mengambil pengguna terhubung untuk siaran profil", "error", err)
		return
	}
	event := realtime.Event{
		Type: "professional.profile.updated",
		Data: map[string]string{"professional_user_id": professionalID},
	}
	for _, uid := range linkedUsers {
		s.hub.Publish(uid, event)
	}
}

func (s *Server) writeAuthResponse(w http.ResponseWriter, r *http.Request, status int, user store.User) {
	refreshToken, err := auth.GenerateRefreshToken()
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if err := s.store.CreateRefreshSession(
		r.Context(),
		user.ID,
		auth.HashRefreshToken(refreshToken),
		r.UserAgent(),
		clientIP(r),
		refreshSessionTTL,
	); err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	s.writeAuthResponseWithRefreshToken(w, status, user, refreshToken)
}

func (s *Server) writeAuthResponseWithRefreshToken(w http.ResponseWriter, status int, user store.User, refreshToken string) {
	token, err := s.auth.Issue(user.ID, user.Role)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, status, map[string]any{
		"user":          user,
		"access_token":  token,
		"refresh_token": refreshToken,
		"token_type":    "Bearer",
		"expires_in":    int((24 * time.Hour).Seconds()),
	})
}

// writeAuthResponseWithCompletion sama dengan writeAuthResponse tetapi
// menambahkan field needs_completion untuk alur onboarding profesional Google.
func (s *Server) writeAuthResponseWithCompletion(w http.ResponseWriter, r *http.Request, status int, user store.User, needsCompletion bool) {
	s.writeAuthResponseWithCompletionAndExtra(w, r, status, user, needsCompletion, nil)
}

// writeAuthResponseWithCompletionAndExtra sama seperti
// writeAuthResponseWithCompletion, tetapi menyertakan field tambahan pada
// respons (mis. "credential" setelah akun lama di-merge dengan akun Google).
// Token akses & refresh tetap diterbitkan baru agar klien berpindah akun.
func (s *Server) writeAuthResponseWithCompletionAndExtra(w http.ResponseWriter, r *http.Request, status int, user store.User, needsCompletion bool, extra map[string]any) {
	refreshToken, err := auth.GenerateRefreshToken()
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	if err := s.store.CreateRefreshSession(
		r.Context(),
		user.ID,
		auth.HashRefreshToken(refreshToken),
		r.UserAgent(),
		clientIP(r),
		refreshSessionTTL,
	); err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	token, err := s.auth.Issue(user.ID, user.Role)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	resp := map[string]any{
		"user":          user,
		"access_token":  token,
		"refresh_token": refreshToken,
		"token_type":    "Bearer",
		"expires_in":    int((24 * time.Hour).Seconds()),
	}
	if needsCompletion {
		resp["needs_completion"] = true
	}
	for key, value := range extra {
		resp[key] = value
	}
	writeJSON(w, status, resp)
}

type authedHandler func(http.ResponseWriter, *http.Request, auth.Claims)

func (s *Server) requireAuth(next authedHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		claims, err := s.claimsFromRequest(r)
		if err != nil {
			writeError(w, http.StatusUnauthorized, err)
			return
		}
		next(w, r, claims)
	}
}

// public membungkus handler terautentikasi agar bisa diakses tanpa token.
// Klaim kosong aman karena handler direktori mengabaikan klaim.
func (s *Server) public(next authedHandler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		next(w, r, auth.Claims{})
	}
}

func (s *Server) claimsFromRequest(r *http.Request) (auth.Claims, error) {
	// Token lewat query HANYA diterima pada handshake WebSocket, karena
	// browser tidak bisa mengatur header Authorization untuk WebSocket.
	// Sebelumnya query token diterima di SEMUA endpoint, sehingga token bisa
	// ikut tercatat di access log Caddy, riwayat browser, atau header Referer
	// hanya dengan menempelkannya ke URL. Untuk endpoint lain token wajib
	// lewat header Authorization.
	if r.URL.Path == "/v1/realtime/ws" {
		if token := r.URL.Query().Get("access_token"); token != "" {
			return s.auth.Verify(token)
		}
	}
	return s.auth.BearerClaims(r.Header.Get("Authorization"))
}

func (s *Server) cors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := r.Header.Get("Origin")
		if s.cfg.OriginAllowed(origin) {
			w.Header().Set("Vary", "Origin")
			w.Header().Set("Access-Control-Allow-Origin", origin)
			w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, X-CSRF-Token, X-Request-Id")
			w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
			w.Header().Set("Access-Control-Expose-Headers", "X-Request-Id")
			w.Header().Set("Access-Control-Allow-Credentials", "true")
			w.Header().Set("Access-Control-Max-Age", "86400")
		}
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'")
		w.Header().Set("X-XSS-Protection", "1; mode=block")
		w.Header().Set("Strict-Transport-Security", "max-age=31536000; includeSubDomains")
		w.Header().Set("Permissions-Policy", "camera=(), microphone=(), geolocation=()")
		next.ServeHTTP(w, r)
	})
}

func (s *Server) inputSanitize(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		for _, values := range r.URL.Query() {
			for _, value := range values {
				if suspicious, reason := security.DetectSuspiciousInput(value); suspicious {
					s.secLogger.LogSuspiciousInput(r, value, reason)
					writeError(w, http.StatusBadRequest, errors.New("invalid input detected"))
					return
				}
			}
		}
		if r.URL.Path != "" && security.DetectPathTraversal(r.URL.Path) {
			s.secLogger.LogSuspiciousInput(r, r.URL.Path, "path traversal")
			writeError(w, http.StatusBadRequest, errors.New("invalid path"))
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) rateLimit(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		key := clientIP(r) + ":" + r.URL.Path
		if !s.limits.allow(key) {
			writeError(w, http.StatusTooManyRequests, errors.New("terlalu banyak percobaan, coba lagi sebentar"))
			return
		}
		next(w, r)
	}
}

func (s *Server) recover(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if recovered := recover(); recovered != nil {
				reqID, _ := RequestIDFromContext(r.Context())
				s.logger.Error("panic recovered", "value", recovered, "request_id", reqID)
				writeError(w, http.StatusInternalServerError, errors.New("internal server error"))
			}
		}()
		next.ServeHTTP(w, r)
	})
}

type rateLimiter struct {
	mu     sync.Mutex
	limit  int
	window time.Duration
	hits   map[string]rateWindow
}

type rateWindow struct {
	start time.Time
	count int
}

func newRateLimiter(limit int, window time.Duration) *rateLimiter {
	return &rateLimiter{
		limit:  limit,
		window: window,
		hits:   map[string]rateWindow{},
	}
}

func (l *rateLimiter) allow(key string) bool {
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()

	current := l.hits[key]
	if current.start.IsZero() || now.Sub(current.start) > l.window {
		l.hits[key] = rateWindow{start: now, count: 1}
		l.prune(now)
		return true
	}
	if current.count >= l.limit {
		return false
	}
	current.count++
	l.hits[key] = current
	return true
}

func (l *rateLimiter) prune(now time.Time) {
	for key, window := range l.hits {
		if now.Sub(window.start) > 2*l.window {
			delete(l.hits, key)
		}
	}
}

func clientIP(r *http.Request) string {
	if forwarded := r.Header.Get("X-Forwarded-For"); forwarded != "" {
		first, _, _ := strings.Cut(forwarded, ",")
		return strings.TrimSpace(first)
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func parseOptionalTime(value string) time.Time {
	value = strings.TrimSpace(value)
	if value == "" {
		return time.Time{}
	}
	parsed, err := time.Parse(time.RFC3339, value)
	if err != nil {
		return time.Time{}
	}
	return parsed
}

func trimMax(value string, max int) string {
	value = strings.TrimSpace(value)
	if len(value) <= max {
		return value
	}
	return value[:max]
}

func oneOf(value string, allowed ...string) bool {
	for _, item := range allowed {
		if value == item {
			return true
		}
	}
	return false
}

func readJSON(r *http.Request, target any) error {
	defer func() { _ = r.Body.Close() }()
	decoder := json.NewDecoder(http.MaxBytesReader(nil, r.Body, 1<<20))
	decoder.DisallowUnknownFields()
	return decoder.Decode(target)
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}

func writeError(w http.ResponseWriter, status int, err error) {
	message := strings.TrimSpace(err.Error())
	if message == "" {
		message = http.StatusText(status)
	}
	writeJSON(w, status, map[string]string{"error": message})
}

// writeUserError mengirim pesan yang memang ditujukan untuk dibaca pengguna
// (bukan error internal). Dipisahkan dari writeError supaya pesan berbahasa
// Indonesia tetap boleh berhuruf kapital dan berakhir titik, tanpa melanggar
// ST1005 yang hanya berlaku untuk string error Go.
func writeUserError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}
