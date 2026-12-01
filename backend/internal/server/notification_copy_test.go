package server

import (
	"strings"
	"testing"
	"time"

	"malva/backend/internal/clock"
)

func TestCareNotificationCopy(t *testing.T) {
	at := time.Date(2026, time.December, 1, 12, 55, 0, 0, clock.Location())
	for _, tc := range []struct {
		role, kind, title, body string
	}{
		{"patient", "session_summary", "Ringkasan Sesi Tersedia", "dr. Sinta membagikan ringkasan sesi terakhirmu."},
		{"patient", "session_scheduled", "Sesi Berhasil Dijadwalkan", "Sesi dengan dr. Sinta dijadwalkan pada Selasa, 1 Desember 2026 12:55."},
		{"patient", "session_reminder", "Sesi Dimulai Sebentar Lagi", "Sesi dengan dr. Sinta dimulai Selasa, 1 Desember 2026 12:55."},
		{"professional", "session_scheduled", "Sesi Baru Dijadwalkan", "Ada sesi baru yang dijadwalkan dengan Amirah D."},
		{"professional", "session_rescheduled", "Jadwal Sesi Dipindahkan", "Sesi dengan Amirah D dipindahkan ke Selasa, 1 Desember 2026 12:55 WIB."},
		{"professional", "session_reschedule_offer_updated", "Status Tawaran Berubah", "Buka detail sesi atau percakapan dengan Amirah D untuk melihat status jadwal."},
		{"professional", "session_reschedule_offer_cancelled", "Sesi Dibatalkan", "Sesi dengan Amirah D dibatalkan setelah tawaran waktu khusus ditutup."},
		{"professional", "session_cancelled_patient", "Pasien Membatalkan Sesi", "Amirah D membatalkan sesi terjadwal."},
		{"patient", "session_cancelled_professional", "Sesi Dibatalkan Profesional", "dr. Sinta membatalkan sesi. Buka detail sesi untuk melihat pengembalian dana atau kredit."},
		{"patient", "medication_added", "Obat Baru Ditambahkan", "dr. Sinta menambahkan obat baru ke rencana pengobatanmu."},
		{"patient", "prescription_created", "Resep Baru dari dr. Sinta", "Resep elektronik barumu sudah tersedia. Buka Malva untuk melihat detail."},
		{"patient", "package_activated", "Paket Aktif!", "Paket 4 sesi dengan dr. Sinta aktif (sampai Selasa, 1 Desember 2026). Sesi pertama: Selasa, 1 Desember 2026 12:55."},
		{"patient", "session_reschedule_offer", "Tawaran Jadwal Khusus dari Profesional", "dr. Sinta mengirimkan tawaran jadwal sesi khusus pada Selasa, 1 Desember 2026 12:55 WIB."},
	} {
		t.Run(tc.role+"/"+tc.kind, func(t *testing.T) {
			name := "dr. Sinta"
			if tc.role == "professional" {
				name = "Amirah D"
			}
			title, body := careNotificationCopy(tc.kind, tc.role, name, at, at, 4)
			if title != tc.title || body != tc.body {
				t.Fatalf("got %q / %q, want %q / %q", title, body, tc.title, tc.body)
			}
		})
	}
}

func TestLegacyNotificationText(t *testing.T) {
	created := time.Date(2026, time.December, 31, 15, 0, 0, 0, clock.Location())
	got := cleanNotificationText("Sesi dijadwalkan pada 01 Jan 12:55. Link: https://meet.google.com/example.", created)
	if got != "Sesi dijadwalkan pada Jumat, 1 Januari 2027 12:55." {
		t.Fatalf("unexpected historical text: %q", got)
	}
	if got := cleanNotificationText("Health Record. Gabung: meet.google.com/abc atau https://zoom.us/j/123", created); strings.Contains(got, "http") || strings.Contains(got, "meet.google.com") || !strings.Contains(got, "Profil Klinis") {
		t.Fatalf("unexpected sanitized text: %q", got)
	}
}
