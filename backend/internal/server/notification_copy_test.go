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
		{"professional", "package_activated", "Paket baru aktif", "Amirah D membeli sesi."},
		{"patient", "package_activated", "Paket Aktif!", "Paket 4 sesi dengan dr. Sinta aktif (sampai Selasa, 1 Desember 2026). Sesi pertama: Selasa, 1 Desember 2026 12:55."},
		{"patient", "session_reschedule_offer", "Tawaran Jadwal Khusus dari Profesional", "dr. Sinta mengirimkan tawaran jadwal sesi khusus pada Selasa, 1 Desember 2026 12:55 WIB."},
		{"patient", "payment_confirmed", "Pembayaran Berhasil", "Pembayaran untuk sesi bersama dr. Sinta pada Selasa, 1 Desember 2026 12:55 telah dikonfirmasi."},
		{"patient", "payment_deadline", "Batas Waktu Pembayaran", "Selesaikan pembayaran untuk jadwal sesi bersama dr. Sinta sebelum Selasa, 1 Desember 2026 12:55 WIB."},
		{"patient", "session_reminder_day_before", "Pengingat Jadwal H-1 (Besok)", "Pengingat: Kamu memiliki jadwal sesi dengan dr. Sinta besok, Selasa, 1 Desember 2026 12:55 WIB."},
		{"professional", "session_reminder_day_before", "Pengingat Jadwal H-1 (Besok)", "Pengingat: Kamu memiliki jadwal sesi dengan Amirah D besok, Selasa, 1 Desember 2026 12:55 WIB."},
		{"patient", "package_expiring", "Paket Sesi Akan Segera Berakhir", "Masa aktif paket sesimu dengan dr. Sinta akan berakhir pada Selasa, 1 Desember 2026. Segera jadwalkan sisa sesimu."},
		{"patient", "session_review_available", "Sesi Selesai & Ulasan", "Layanan Sekali Sesi dengan dr. Sinta telah selesai. Bagikan pengalaman konsultasimu dengan memberikan ulasan untuk membantu kami meningkatkan layanan."},
		{"patient", "package_review_available", "Paket Sesi Selesai & Tambah Ulasan", "Seluruh rangkaian paket sesimu bersama dr. Sinta telah selesai. Yuk, tambahkan ulasan mengenai pengalaman konsultasimu!"},
		{"professional", "session_rescheduled_by_patient", "Pasien Mengubah Jadwal Sesi", "Amirah D mengubah jadwal sesi menjadi Selasa, 1 Desember 2026 12:55 WIB."},
		{"professional", "session_earning_credited", "Pembayaran Sesi", "Honorarium untuk sesi bersama Amirah D pada Selasa, 1 Desember 2026 telah diproses ke saldo akunmu."},
		{"professional", "patient_consultation_message", "Pesan Baru dari Pasien", "Amirah D mengirimkan pesan baru terkait jadwal konsultasi."},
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
