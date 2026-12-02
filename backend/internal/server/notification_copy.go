package server

import (
	"context"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"

	"malva/backend/internal/clock"
	"malva/backend/internal/store"
)

func notificationDate(at time.Time) string {
	at = at.In(clock.Location())
	days := [...]string{"Minggu", "Senin", "Selasa", "Rabu", "Kamis", "Jumat", "Sabtu"}
	months := [...]string{"Januari", "Februari", "Maret", "April", "Mei", "Juni", "Juli", "Agustus", "September", "Oktober", "November", "Desember"}
	return fmt.Sprintf("%s, %d %s %d", days[at.Weekday()], at.Day(), months[at.Month()-1], at.Year())
}

func notificationDateTime(at time.Time) string {
	return notificationDate(at) + " " + at.In(clock.Location()).Format("15:04")
}

func careNotificationCopy(kind, role, name string, at, expires time.Time, count int) (string, string) {
	if name == "" {
		return "", ""
	}
	when := ""
	if !at.IsZero() {
		when = notificationDateTime(at)
	}
	switch kind {
	case "session_summary":
		return "Ringkasan Sesi Tersedia", name + " membagikan ringkasan sesi terakhirmu."
	case "session_cancelled_professional":
		return "Sesi Dibatalkan Profesional", name + " membatalkan sesi. Buka detail sesi untuk melihat pengembalian dana atau kredit."
	case "session_reminder":
		if when != "" {
			return "Sesi Dimulai Sebentar Lagi", "Sesi dengan " + name + " dimulai " + when + "."
		}
	case "session_rescheduled":
		if when != "" {
			return "Jadwal Sesi Dipindahkan", "Sesi dengan " + name + " dipindahkan ke " + when + " WIB."
		}
	case "session_scheduled":
		if role == "professional" {
			return "Sesi Baru Dijadwalkan", "Ada sesi baru yang dijadwalkan dengan " + name + "."
		}
		if when != "" {
			return "Sesi Berhasil Dijadwalkan", "Sesi dengan " + name + " dijadwalkan pada " + when + "."
		}
	case "medication_added":
		return "Obat Baru Ditambahkan", name + " menambahkan obat baru ke rencana pengobatanmu."
	case "prescription_created":
		return "Resep Baru dari " + name, "Resep elektronik barumu sudah tersedia. Buka Malva untuk melihat detail."
	case "health_record_updated":
		return "Profil Klinis Diperbarui", digestBody(kind, max(count, 1), name)
	case "package_activated":
		if role == "professional" {
			return "Paket baru aktif", name + " membeli sesi."
		}
		if role == "patient" && when != "" && count > 0 && !expires.IsZero() {
			return "Paket Aktif!", fmt.Sprintf("Paket %d sesi dengan %s aktif (sampai %s). Sesi pertama: %s.", count, name, notificationDate(expires), when)
		}
	case "session_reschedule_offer_updated":
		return "Status Tawaran Berubah", "Buka detail sesi atau percakapan dengan " + name + " untuk melihat status jadwal."
	case "session_cancelled_patient":
		return "Pasien Membatalkan Sesi", name + " membatalkan sesi terjadwal."
	case "session_reschedule_offer_cancelled":
		return "Sesi Dibatalkan", "Sesi dengan " + name + " dibatalkan setelah tawaran waktu khusus ditutup."
	case "payment_confirmed":
		if when != "" {
			return "Pembayaran Berhasil", "Pembayaran untuk sesi bersama " + name + " pada " + when + " telah dikonfirmasi."
		}
	case "payment_deadline":
		if !expires.IsZero() {
			return "Batas Waktu Pembayaran", "Selesaikan pembayaran untuk jadwal sesi bersama " + name + " sebelum " + notificationDateTime(expires) + " WIB."
		}
	case "session_reminder_day_before":
		if when != "" {
			return "Pengingat Jadwal H-1 (Besok)", "Pengingat: Kamu memiliki jadwal sesi dengan " + name + " besok, " + when + " WIB."
		}
	case "package_expiring":
		if !expires.IsZero() {
			return "Paket Sesi Akan Segera Berakhir", "Masa aktif paket sesimu dengan " + name + " akan berakhir pada " + notificationDate(expires) + ". Segera jadwalkan sisa sesimu."
		}
	case "session_review_available":
		return "Sesi Selesai & Ulasan", "Layanan Sekali Sesi dengan " + name + " telah selesai. Bagikan pengalaman konsultasimu dengan memberikan ulasan untuk membantu kami meningkatkan layanan."
	case "package_review_available":
		return "Paket Sesi Selesai & Tambah Ulasan", "Seluruh rangkaian paket sesimu bersama " + name + " telah selesai. Yuk, tambahkan ulasan mengenai pengalaman konsultasimu!"
	case "session_rescheduled_by_patient":
		if when != "" {
			return "Pasien Mengubah Jadwal Sesi", name + " mengubah jadwal sesi menjadi " + when + " WIB."
		}
	case "session_earning_credited":
		if when != "" {
			return "Pembayaran Sesi", "Honorarium untuk sesi bersama " + name + " pada " + notificationDate(at) + " telah diproses ke saldo akunmu."
		}
	case "patient_consultation_message":
		return "Pesan Baru dari Pasien", name + " mengirimkan pesan baru terkait jadwal konsultasi."
	case "session_reschedule_offer":
		if when != "" {
			return "Tawaran Jadwal Khusus dari Profesional", name + " mengirimkan tawaran jadwal sesi khusus pada " + when + " WIB."
		}
	}
	return "", ""
}

var (
	legacyDate          = regexp.MustCompile(`\b(?:\d{1,2}/\d{1,2}/\d{4}|\d{1,2} (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)(?: \d{4})?)(?: \d{2}:\d{2})?\b`)
	notificationURL     = regexp.MustCompile(`(?i)(?:\s+link(?: video call)?:\s*)?(?:(?:https?://|www\.)[^\s<>]+|(?:meet\.google\.com|teams\.microsoft\.com|[a-z0-9.-]*zoom\.us|[a-z0-9.-]*webex\.com|meet\.jit\.si)/[^\s<>]+)`)
	clinicalTerminology = regexp.MustCompile(`(?i)health record`)
	legacyPackageCount  = regexp.MustCompile(`(?i)\bpaket (\d+) sesi\b`)
)

func parseLegacyNotificationDate(value string, created time.Time) time.Time {
	for _, layout := range []string{"02/01/2006 15:04", "2/1/2006 15:04", "2 Jan 2006 15:04", "02/01/2006", "2/1/2006", "2 Jan 2006"} {
		if at, err := time.ParseInLocation(layout, value, clock.Location()); err == nil {
			return at
		}
	}
	parts := strings.Fields(value)
	if len(parts) < 2 {
		return time.Time{}
	}
	valueWithYear := strings.Join(parts[:2], " ") + " " + strconv.Itoa(created.In(clock.Location()).Year())
	if len(parts) == 3 {
		valueWithYear += " " + parts[2]
	}
	for _, layout := range []string{"2 Jan 2006 15:04", "2 Jan 2006"} {
		if at, err := time.ParseInLocation(layout, valueWithYear, clock.Location()); err == nil {
			if at.Before(created.AddDate(0, -6, 0)) {
				at = at.AddDate(1, 0, 0)
			}
			if at.After(created.AddDate(0, 6, 0)) {
				at = at.AddDate(-1, 0, 0)
			}
			return at
		}
	}
	return time.Time{}
}

func cleanNotificationText(value string, created time.Time) string {
	value = notificationURL.ReplaceAllString(value, "")
	value = clinicalTerminology.ReplaceAllString(value, "Profil Klinis")
	return strings.TrimSpace(legacyDate.ReplaceAllStringFunc(value, func(text string) string {
		at := parseLegacyNotificationDate(text, created)
		if at.IsZero() {
			return text
		}
		if strings.Contains(text, ":") {
			return notificationDateTime(at)
		}
		return notificationDate(at)
	}))
}

func sessionNotificationData(cs store.CareSession) map[string]string {
	return map[string]string{
		"session_id": cs.ID, "patient_id": cs.PatientID, "professional_id": cs.ProfessionalID,
		"scheduled_at": cs.ScheduledAt.In(clock.Location()).Format(time.RFC3339),
	}
}

func (s *Server) notifyCareSession(ctx context.Context, recipient, kind string, cs store.CareSession) {
	data := sessionNotificationData(cs)
	switch kind {
	case "session_rescheduled", "session_rescheduled_by_patient":
		data["event_key"] = cs.ID + ":" + data["scheduled_at"]
	case "session_cancelled_professional", "session_cancelled_patient", "session_reschedule_offer_cancelled":
		data["event_key"] = cs.ID
	}
	s.notifyUser(ctx, recipient, kind, "", "", data)
}

func hasCareNotificationCopy(kind string) bool {
	switch kind {
	case "session_summary", "session_cancelled_professional", "session_reminder", "session_rescheduled",
		"session_scheduled", "medication_added", "prescription_created", "health_record_updated", "package_activated",
		"session_reschedule_offer_updated", "session_cancelled_patient", "session_reschedule_offer_cancelled", "session_reschedule_offer",
		"payment_confirmed", "payment_deadline", "session_reminder_day_before", "package_expiring",
		"session_review_available", "package_review_available", "session_rescheduled_by_patient",
		"session_earning_credited", "patient_consultation_message":
		return true
	default:
		return false
	}
}

func (s *Server) presentCareNotification(ctx context.Context, role string, n store.Notification) store.Notification {
	originalBody := n.Body
	n.Title, n.Body = cleanNotificationText(n.Title, n.CreatedAt), cleanNotificationText(n.Body, n.CreatedAt)
	delete(n.Data, "meeting_url")
	professionalPackage := role == "professional" && n.Type == "package_activated"
	if !hasCareNotificationCopy(n.Type) || (n.Data["copy_version"] == "1" && !professionalPackage) {
		return n
	}
	otherID := n.Data["professional_id"]
	if role == "professional" {
		otherID = n.Data["patient_id"]
	}
	if otherID == "" && n.Data["session_id"] != "" {
		if cs, err := s.store.GetCareSession(ctx, n.Data["session_id"]); err == nil &&
			((role == "professional" && cs.ProfessionalID == n.UserID) || (role == "patient" && cs.PatientID == n.UserID)) {
			otherID = cs.ProfessionalID
			if role == "professional" {
				otherID = cs.PatientID
			}
		}
	}
	if otherID == "" && professionalPackage && n.Data["package_id"] != "" {
		if pkg, err := s.store.GetCarePackage(ctx, n.Data["package_id"]); err == nil && pkg.ProfessionalID == n.UserID {
			otherID = pkg.PatientID
		}
	}
	name := ""
	if otherID != "" {
		if user, err := s.store.GetUserByID(ctx, otherID); err == nil {
			name = strings.TrimSpace(user.DisplayName)
		}
	}
	if professionalPackage {
		if name == "" {
			name = "Pasien"
		}
		n.Title, n.Body = careNotificationCopy(n.Type, role, name, time.Time{}, time.Time{}, 0)
		return n
	}
	at, _ := time.Parse(time.RFC3339, n.Data["scheduled_at"])
	expires, _ := time.Parse(time.RFC3339, n.Data["expires_at"])
	count, _ := strconv.Atoi(n.Data["digest_count"])
	if n.Type == "package_activated" {
		count, _ = strconv.Atoi(n.Data["total_sessions"])
	}
	dates := legacyDate.FindAllString(originalBody, -1)
	if at.IsZero() {
		for _, date := range dates {
			if strings.Contains(date, ":") {
				at = parseLegacyNotificationDate(date, n.CreatedAt)
				break
			}
		}
	}
	if n.Type == "package_activated" && len(dates) >= 2 && expires.IsZero() {
		expires = parseLegacyNotificationDate(dates[0], n.CreatedAt)
		if match := legacyPackageCount.FindStringSubmatch(originalBody); len(match) > 1 {
			count, _ = strconv.Atoi(match[1])
		}
	}
	kind := n.Type
	if kind == "session_reschedule_offer_updated" && role == "professional" && strings.Contains(originalBody, "tawaran waktu khusus ditutup") {
		kind = "session_reschedule_offer_cancelled"
	}
	if title, body := careNotificationCopy(kind, role, name, at, expires, count); title != "" {
		n.Title, n.Body = cleanNotificationText(title, n.CreatedAt), cleanNotificationText(body, n.CreatedAt)
	}
	return n
}
