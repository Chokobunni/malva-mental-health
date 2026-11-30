# Reschedule Implementation Plan

**Sasaran** menerapkan perubahan jadwal pasien dan tawaran profesional di Malva Flutter, Go dan PostgreSQL. Kontrak bisnis dan matriks tampilan ada di [spesifikasi](../../RESCHEDULE_SPEC.md).

- [x] Tambahkan tes kebijakan WIB dan migrasi aditif ini ke care session, termasuk snapshot jadwal awal, riwayat inisiator, dan tawaran.
- [x] Terapkan validasi reguler, transaksi perpindahan, status tawaran, efek kalender dan pembatalan pada store Go dan handler care.
- [x] Hubungkan hasil ke Flutter API, card Home/Jadwal, halaman pasien dan profesional serta Chat. Tambahkan regresi widget terkait.
- [x] Regenerasi OpenAPI. Uji migrasi PostgreSQL, handler, Flutter analyze/test dan render. Review kontrak dan kasus yang belum terverifikasi sebelum rilis.
