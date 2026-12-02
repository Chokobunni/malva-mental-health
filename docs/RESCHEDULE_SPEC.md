# Spesifikasi Reschedule konsultasi Malva

## Otoritas dan waktu

Semua tanggal bisnis memakai Asia/Jakarta (WIB). Jadwal aktif adalah `care_sessions.scheduled_at`. Jadwal awal adalah waktu sesi ketika pertama dibuat, terpisah dari waktu aktif dan tercatat permanen. Data versi lama yang sudah pernah dipindahkan memakai jadwal terdini yang tersedia. Jika riwayat awal hilang, jadwal ketika migrasi menjadi acuan pertama yang dapat dibuktikan dan kuota lama dianggap sudah digunakan untuk mencegah perpindahan tambahan tanpa bukti.

Pasien peserta sesi terjadwal dapat mengonfirmasi satu perubahan ke slot reguler kosong. Server mengizinkan konfirmasi tepat 24 jam sebelum jadwal aktif dan menolak ketika sisa waktu kurang dari itu. Pemilihan dibatasi ke tanggal/jam yang dihasilkan jadwal reguler untuk kategori layanan, mengecualikan hari libur dan irisan durasi dengan reservasi lain. Slot baru dapat lebih awal dari jadwal awal apabila masih minimal dua jam dari waktu server, berbeda dari jadwal aktif, dan memenuhi batas tanggal yang sama. Konfirmasi berhasil langsung memindahkan sesi tanpa persetujuan profesional. Tidak ada pengajuan darurat dari pasien. Kuota dihitung per ID sesi dan dikonsumsi setelah pemindahan berhasil di DB, termasuk ketika permintaan dikirim bersamaan.

Profesional peserta dapat mengusulkan jam khusus sekali per tawaran, termasuk jam di luar jam praktik atau pada hari yang sama. Durasi mengikuti sesi. Pilihan jam khusus hanya berlaku pada sesi tersebut. Setiap sesi memiliki maksimal satu tawaran aktif. Selama menunggu, jadwal lama tetap menjadi reservasi resmi. Slot usulan masih dapat digunakan oleh reservasi lain dan diperiksa lagi pada penerimaan. Tawaran profesional tidak mengonsumsi kuota pasien. Pengajuan dapat dikirim hingga satu jam sebelum jadwal semula dan waktu usulan minimal dua jam setelah pengajuan. Catatan untuk pasien opsional. Tawaran yang sudah sah dikirim dapat tetap direspons sesuai tenggatnya.

## Horizon sesi pengganti

- Sekali Sesi memakai tanggal kalender WIB jadwal awal ditambah 14 hari secara inklusif untuk **tanggal mulai** pengganti. Misalnya jadwal awal 2 Desember, slot 16 Desember masih dalam rentang. Untuk pindah lebih awal, batas bawah mengikuti waktu server dan lead time peran.
- Setiap pembelian paket baru berlaku enam minggu atau 42 hari dari waktu aktivasinya sendiri. Pembelian lain tidak memperpanjang paket sebelumnya. Paket yang sudah digabung sebelum aturan ini tetap memakai tanggal kedaluwarsa yang telah tercatat. Awal dan akhir durasi pengganti harus berada dalam jendela aktif. Sesi boleh selesai tepat pada waktu berakhirnya paket. Tidak ada perubahan jadwal ke sesi paket lain.
- Sebelum menjalankan perubahan, backend selalu membaca ulang sesi terkini, status paket dan durasi di bawah transaksi. Semata-mata memilih slot dari UI belum memesan slot.

## Status tawaran

| Status | Pemicu | Dampak |
| --- | --- | --- |
| Menunggu | Profesional mengirim tawaran, sesi dan kedua waktu masih memenuhi syarat | Jadwal lama tetap aktif. Pasien melihat tombol tinjau dan hitung mundur. |
| Disetujui | Pasien menyetujui sebelum tenggat dan slot masih kosong | Slot baru menjadi aktif, jadwal lama bebas bila tersedia, kuota pasien tetap pada angka sebelumnya. |
| Ditolak | Pasien menolak sebelum tenggat | Tawaran ditutup. Jadwal lama tetap berlaku bila profesional masih bisa hadir. |
| Kedaluwarsa | Waktu server mencapai yang paling awal dari waktu kirim +24 jam, mulai jadwal lama, dan mulai jadwal usulan | Respons tertutup tepat pada tenggat. Chat dan beranda menunjukkan alasan berakhirnya tenggat. |
| Slot terisi | Slot bertabrakan ketika pasien menyetujui | Tawaran ditutup dengan pesan slot terisi dan jadwal lama menjadi acuan tindak lanjut. |
| Ditarik | Profesional menarik tawaran, menegaskan hadir di jadwal lama, atau sesi berubah/berakhir | Respons tertutup. Jika profesional menegaskan hadir, jadwal lama tetap aktif. |

Jika profesional menyatakan berhalangan saat mengirim, tawaran yang ditolak, kedaluwarsa, ditarik tanpa konfirmasi hadir, atau kalah slot menggunakan pembatalan profesional dengan perlindungan penuh. Untuk ketidakhadiran yang baru diketahui kemudian, profesional memilih **Berhalangan** dari Detail atau popup untuk menjalankan pembatalan profesional. Pasien yang menolak tawaran tidak otomatis dianggap membatalkan sesi. Profesional dapat menawar ulang selama batas pengajuan dan syarat waktu pengganti terpenuhi. Aksi pada tawaran lama tidak dapat mengubah tawaran terbaru.

## Kredit dan refund

- **Tersedia** dapat dipakai untuk menjadwalkan sesi selama paket aktif. **Terreservasi** terhubung ke sesi mendatang. Reschedule tetap memakai satu reservasi kredit untuk ID yang sama. **Terpakai** berasal dari sesi selesai, no-show pasien, atau pembatalan pasien yang terkena penalti. **Hangus** berasal dari kredit yang belum terpakai saat paket berakhir. Pencatatan konsumsi pembatalan terlambat memakai ledger agar dapat dibedakan dari pembatalan yang mengembalikan kredit.
- Paket selesai ketika seluruh kredit terpakai dengan tidak ada reservasi yang belum selesai. Paket kedaluwarsa ketika masa aktif berakhir dengan sisa kredit yang tidak terpakai. Kredit yang kembali dari pembatalan profesional mengikuti masa aktif paket.
- Pembatalan pasien memakai ambang satu jam inklusif untuk pengembalian penuh. Setelah Reschedule pasien, acuan refund menjadi waktu paling awal antara jadwal aktif dan jadwal sebelum perpindahan oleh pasien, sehingga memundurkan sesi tidak memperpanjang tenggat. Perpindahan atas tawaran profesional sebelum reschedule pasien tidak memicu penalti tambahan. Kurang dari satu jam terhadap acuan menghanguskan hak refund sesi tunggal atau mengonsumsi kredit paket. Pembatalan profesional mengembalikan dana tercatat atau kredit penuh terlepas dari kuota dan ambang pembatalan pasien. Alur provider pembayaran dan penanganan manual mengikuti ledger yang ada.
- SDK/Google Calendar adalah proses setelah komit. Reservasi internal adalah sumber kebenaran. Jika sinkronisasi eksternal gagal, sesi tetap pada jadwal tersimpan dan profesional mendapat informasi sesuai alur Meet yang ada.

## Kontrak, konkurensi dan kerahasiaan

- GET `/v1/care-sessions/{id}/reschedule-slots?date=YYYY-MM-DD` menyajikan slot reguler untuk pasien pemilik sesi. POST `/v1/care-sessions/{id}/reschedule` melakukan perpindahan pasien, dengan `expected_scheduled_at` opsional untuk klien lama.
- POST `/v1/care-sessions/{id}/reschedule-offers` membuat tawaran dengan `scheduled_at`, `note` dan `unavailable_at_original`. PATCH `/v1/care-sessions/{id}/reschedule-offers/{offerId}` menerima aksi `accept`, `reject`, `withdraw`, atau `keep_original` sesuai peran. Kedua operasi mengembalikan sesi yang diperbarui.
- Transaksi menjamin perubahan waktu di sesi dan booking, histori inisiator, kuota, serta kartu Chat yang terkait. Reservasi baru berkoordinasi dengan booking memakai kunci per profesional dan cek irisan durasi. Jika waktu habis ketika menunggu kunci, validasi memakai waktu server yang baru. Klien menyegarkan sesi ketika slot sudah diambil, sesi berubah, atau kuota habis. ID dan data pra-sesi tetap terhubung dengan izin semula.
- Kartu chat sistem tersimpan untuk kedua peserta. Notifikasi dikirim setelah transaksi sukses. Pemrosesan expiry berkala mempersistenkan hasil meski kedua pengguna offline. Backend tetap menolak persetujuan tepat pada tenggat tanpa menunggu worker.

## Pemetaan 34 lampiran

| Lampiran | Skenario |
| --- | --- |
| 1 | Sesi Mendatang Video/Paket dengan Profil, Link, Batal |
| 2 | Sesi Mendatang Chat/Sekali Sesi dengan Profil dan Batal |
| 3 | Tawaran aktif Video/Paket pada kartu |
| 4 | Tawaran aktif Chat/Sekali Sesi pada kartu |
| 5 | Kelola Jadwal Sesi eligible untuk Paket, horizon enam minggu dan copy berbagi paket |
| 6 | Kelola Jadwal Sesi eligible untuk Sekali Sesi, horizon 14 hari dan copy data jadwal baru |
| 7 | Reschedule di bawah 24 jam pada kartu Video |
| 8 | Reschedule di bawah 24 jam pada kartu Chat |
| 9 | Sheet terkunci karena waktu untuk Paket |
| 10 | Sheet terkunci karena waktu untuk Sekali Sesi |
| 11 | Kartu Paket dengan kuota 0/1 |
| 12 | Kartu Sekali Sesi dengan kuota 0/1 |
| 13 | Sheet kuota habis untuk Paket |
| 14 | Sheet kuota habis untuk Sekali Sesi |
| 15 | Pilih Jadwal Reschedule Paket, belum memilih jam |
| 16 | Pilih Jadwal Reschedule Sekali Sesi, sudah memilih jam dan contoh tanggal di luar batas |
| 17 | Pasien meninjau tawaran, jadwal lama/usulan, catatan, dan kuota |
| 18 | Sheet penolakan dengan dua kemungkinan jadwal lama |
| 19 | Detail pasien setelah tawaran ditolak |
| 20 | Detail pasien setelah tawaran kedaluwarsa |
| 21 | Profesional menawarkan waktu khusus dengan pemilih kalender/jam |
| 22 | Detail profesional menunggu respons |
| 23 | Status & Konfirmasi Jadwal dari Detail |
| 24 | Dialog konfirmasi hadir/berhalangan di waktu lama |
| 25 | Popup Home profesional setelah penolakan |
| 26 | Popup Home profesional setelah kedaluwarsa |
| 27 | Detail profesional ditolak dan aksi tawarkan ulang |
| 28 | Detail profesional kedaluwarsa dan aksi tawarkan ulang |
| 29 | Variasi popup penolakan profesional |
| 30 | Variasi popup kedaluwarsa profesional |
| 31 | Kartu Chat tawaran aktif |
| 32 | Kartu Chat tawaran ditolak |
| 33 | Kartu Chat tawaran disetujui |
| 34 | Kartu Chat tawaran kedaluwarsa |

Instruksi teks menentukan label `Reschedule <24` pada gambar 7–8. Gambar 29–30 menampilkan popup profesional. Empat kartu Chat yang disebut sebagai 29–32 pada prompt sesuai dengan lampiran 31–34. Nama, tanggal, ID, durasi, kuota dan hitung mundur pada gambar diisi dari data sesi. Peringatan tentang berakhirnya 24 jam hanya tepat jika penyebabnya memang 24 jam. Usulan yang berakhir karena salah satu jadwal mulai memerlukan teks sesuai penyebab aktual.

## Verifikasi yang diperlukan

1. Uji 24 jam tepat, satu detik sebelum, lead time slot tepat dua jam, batas WIB +14 dan durasi yang melewati akhir paket.
2. Uji dua pasien merebut satu slot, konsumen dengan sesi basi, dan kuota 0/1. Verifikasi slot lama dilepas hanya sesudah sukses dan sesi paket lain sama.
3. Uji tawaran lebih awal dan lebih lambat dari jadwal lama, penerimaan terlambat, penolakan, penarikan, perebutan slot, tawarkan ulang, konfirmasi hadir, serta fallback profesional dan ledger refund.
4. Uji data lama, role/ownership, percakapan dua pihak dan notifikasi. Jalankan render per keadaan dengan perangkat sempit dan ukuran normal, lalu bandingkan komponen dengan tabel lampiran.
