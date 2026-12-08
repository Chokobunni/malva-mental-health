# Skill: Care Session Module (Paket Care + Sesi)

## Catatan dan editor jadwal (2026-11-28)

- Catatan dapat disimpan sejak sesi berjalan, lalu dapat dibuka dan diperbarui hingga akhir jadwal sesi ditambah 24 jam. Pasien dapat membaca ringkasan yang telah dibagikan dari Detail Sesi saat sesi berlangsung. Editor menampilkan Target & Kebiasaan dan Obat aktif sepanjang jendela catatan. Mutasi kontekstual memeriksa ID sesi, kepemilikan, verifikasi profesional, hubungan, persetujuan kategori, waktu WIB, kewenangan resep, dan sumber entri untuk perubahan target atau obat.
- Tambah dan Edit jadwal memakai input jam dengan dial, pilihan 60/90/120 menit, durasi kustom 60–180 menit, dan ringkasan jumlah slot penuh. Tetap kirim hari praktik, jam 24 jam WIB, durasi, dan status aktif.

Paket care 4 sesi / 6 minggu (menggantikan Continuous Support 7 hari) dan penjadwalan sesinya.

## Lokasi kode
- Handler: `backend/internal/server/handlers_care_packages.go` (paket + sesi), `handlers_care.go` (refund/kredit).
- Store: `backend/internal/store/care.go` (`CreateCarePackage`, `CreateCareSession`, `UpdateCareSessionStatus`, `RescheduleCareSession`, `RecordRefund`, `SweepCareState`).
- Konstanta: `CarePackageSessionsTotal = 4`, `CarePackageValidityDays = 42`.
- Tabel: `care_packages`, `care_sessions`, `care_refunds` (`migrations/012`, `013`, `016`).

## Endpoint
| Method | Path | Peran |
|---|---|---|
| POST | `/v1/care-packages` | pasien membeli paket (status awal `pending_payment`) |
| GET | `/v1/care-packages` | pasien/profesional |
| POST | `/v1/care-packages/{package_id}/cancel` | pasien (hanya paket `pending_payment`) |
| POST | `/v1/care-sessions` | pasien/profesional menjadwalkan sesi |
| GET | `/v1/care-sessions?scope=` | pasien/profesional |
| PATCH | `/v1/care-sessions/{session_id}` | profesional (kehadiran/ringkasan), pasien (cancel) |
| POST | `/v1/care-sessions/{session_id}/reschedule` | pasien |
| POST | `/v1/care-sessions/{session_id}/refund` | pasien/profesional/admin |
| GET | `/v1/care-refunds` | pasien/profesional/admin |

## Status sesi
`scheduled` → `completed` | `no_show` | `cancelled_by_professional` | `cancelled_by_patient` | `expired_unpaid`.
Status paket: `pending_payment` → `active` (saat booking dibayar) → `completed`/`expired`/`cancelled`.

## Pembelian paket dan retry
- Pembayaran perpanjangan menambahkan 4 sesi dan 42 hari ke paket aktif pasangan yang sama. Masa berlaku dihitung dari kedaluwarsa paket aktif. Aktivasi ulang booking yang sudah diproses tidak menambah sesi atau hari lagi.
- Quick Consult menerima metode Chat atau Video. Server menentukan tarif dari pengaturan profesional untuk metode yang dipilih.
- API jadwal memakai `service_category` (`quick_chat`, `quick_video`, `package`, atau `shared`) dan pilihan `use_primary_schedule` per layanan. Quick baru memakai jadwal utama, paket baru memakai jadwal khusus. Pilihan eksplisit tidak menghapus baris khusus dan migrasi mempertahankan sumber efektif lama. Konflik seluruh durasi diperiksa pada satu kalender lintas kategori.
- `patient_capacity` kosong/null memakai batas bawaan 2 pasien; 0 menutup pasien baru. Pengaturan profesional hanya menerima kuota terbatas. Saat pembayaran baru dibuat, kuota dihitung atomik dari pasien unik dengan paket aktif atau pembayaran paket pending/paid yang belum diaktivasi. Pasien yang sudah terhitung dapat melanjutkan transaksi atau memperpanjang paket.
- `additional_sessions` adalah hingga tiga waktu WIB setelah sesi pertama. Server menyimpan pilihan bersama booking. Saat lunas, setiap pilihan dikonfirmasi paling banyak sekali. Slot yang lewat, diubah, atau sudah ditempati meninggalkan kredit untuk dijadwalkan ulang dari My Care.
- Pembelian identik yang masih pending digunakan ulang per pasien/profesional; perubahan harga/jumlah/validitas saat pembelian pending ditolak sebagai konflik.
- Payload booking paket memakai `package_id`; server memvalidasi pemilik dan menurunkan profesional dari paket. Hubungan pembayaran adalah `care_packages.booking_id` (unik). Jangan pakai `bookings.package_id`, karena FK tersebut milik `service_packages` legacy.
- Booking paket terkunci pada slot/jenis sesi/harga yang sama saat retry; resume Flutter memakai booking terikat, dan tidak membuat booking baru saat pembacaan daftar gagal. Legacy hanya diadopsi bila kandidat tunggal dan harga sesuai.
- Resume legacy wajib mengikat kandidat ke paket yang dipilih melalui POST booking sebelum membuka pembayaran, dengan slot/jenis/durasi booking lama. Kandidat yang sudah terikat ke paket lain tidak boleh dipinjam.
- Aktivasi menggunakan paket yang terikat ke booking paid, termasuk replay paket yang sudah digabung. Jangan mengaktifkan pending terbaru berdasarkan pasangan pasien/profesional.
- Pembatalan pending dilakukan server secara atomik untuk paket, booking terikat, dan payment pending; booking paid tidak dapat dibatalkan melalui jalur ini.
- My Care menampilkan pembayaran paket pending di Jadwal dan akses paket dari profesional Terhubung. Riwayat hanya memuat konsultasi terminal.

## Aturan mengikat (JANGAN dilanggar)
- **Ulasan:** satu per sesi satu kali `completed`, atau satu per paket setelah
  `completed`/`no_show` menghabiskan kuota pembelian, tanpa sesi scheduled/pending
  dalam rentang pembelian dan minimal satu completed. Saldo merged 4+4 tetap 8,
  tetapi ID pembelian awal/merged mendapat masing-masing satu hak. Kuota awal
  adalah total target dikurangi semua kuota child merged; sesi pemakai kuota
  diurut scheduled_at,id dan dibagi rentang awal lalu merged_at,created_at,id.
  Hak renewal menunggu semua pertemuan pemakai kuota sebelumnya terminal agar
  absensi profesional yang terlambat/credit replacement tidak menggeser hak terpakai.
  Ownership/rantai merge/kuota ambigu ditolak konservatif. Tidak ada ulasan per pertemuan paket atau
  paket seluruhnya no-show. `GET /v1/review-entitlements` pasien membaca unit yang
  belum dipakai; POST review menerima `session_id`/`care_package_id` opsional,
  klien lama memilih unit tertua. Store mengunci pasangan dalam transaksi dan
  index unik migrasi 035 mencegah replay/paralel. Ulasan legacy tidak dibackfill;
  unit selesai pada/sebelum ulasan legacy terakhir pasangan ditekan konservatif
  (created_at NULL menutup semua sampai rekonsiliasi); unit sesudahnya tersedia.
  Beranda meminta klaim atomik `POST /v1/review-entitlements/prompt` sekali per
  akun dan unit, lintas peluncuran dan perangkat. Aksi manual tetap tersedia.
- Home pasien/profesional menampilkan sesi video dan chat terdekat; dropdown membuka seluruh sesi mendatang. Kartu tetap mematuhi jendela akses server. Messages profesional memakai daftar percakapan yang sama dengan pasien.
- Feed HTTP sesi mempertahankan semua scheduled; upcoming/today/ongoing terurut terdekat dahulu. Past/all menyertakan seluruh scheduled dan maksimal 100 riwayat lain. Jangan memotong sesi mendatang atau sesi perlu diselesaikan sebelum klien menyusun kartu. Method store bounded `ListCareSessions` tetap mempertahankan limit/urutan lamanya.
- Check-in pasien tampil hanya di Jadwal. Hadir di My Care dan Join Meeting di Home atau detail paket memakai PATCH `status=attended` yang sama mulai 10 menit sebelum jadwal hingga sebelum akhir durasi. Join Meeting memakai URL undangan Google Calendar yang tersimpan. Masing-masing peserta memiliki status dan timestamp independen. Konfirmasi yang sama dapat diulang tanpa efek tambahan.
- Hadir atau Tidak hadir merekam pilihan masing-masing peserta dalam jendela check-in. Saat jam sesi berjalan, pesan teks, suara, atau berkas yang tersimpan menandai pengirim hadir. Kartu berbagi otomatis dan pengulangan pesan lama tidak memengaruhi kehadiran.
- Setelah akhir durasi, feed riwayat atau sweeper menetapkan `completed` jika keduanya hadir. `no_show` menyimpan hasil kedua peserta, dan membebaskan kuota hanya jika pasien hadir serta profesional tidak hadir. Status terminal dan pencatatan pendapatan atomik. Hasil legacy tanpa bukti memadai tetap ditampilkan sebagai Tidak Hadir.
- Meet dan jendela sesi klinis berlaku untuk sesi `scheduled` dari 10 menit sebelum jadwal sampai sebelum akhir durasi. Paket lunas dan aktif dengan sesi Chat terjadwal membuka teks lebih awal untuk kedua peserta. Izin klinis tetap mengikuti jendela sesi aktual. Akses diverifikasi server, dan klien menyegarkan izin secara berkala.
- Profesional pemilik sesi dapat menandai selesai sejak check-in dibuka setelah kedua peserta mengonfirmasi kehadiran. Penyelesaian menutup akses sesi dan mencatat pendapatan sekali dalam transaksi yang sama. No-show dan finalisasi otomatis menunggu akhir durasi.
- Respons sesi kepada pasien tidak memuat `private_note`; PATCH detail mempertahankan field yang tidak dikirim (string kosong eksplisit menghapus field).
- PUT Health Record memerlukan profesional terverifikasi, relasi aktif, dan consent `health_record`. Paket multisesi aktif memberi hak tulis selama `starts_at <= sekarang < expires_at`, termasuk sebelum sesi dipakai dan di antara sesi. Sesi satu kali berstatus `scheduled` memberi hak tulis hanya selama `scheduled_at <= sekarang < scheduled_at + duration`. Hak diagnosis tidak mengikuti akses chat yang dibuka 10 menit lebih awal.
- **Pendapatan diakui HANYA saat sesi `completed`** — bukan saat bayar lunas. `no_show` **tidak** diakui. `recognizeEarningForSession` dipanggil dalam transaksi yang sama dengan perubahan status (`care.go`).
- Pendapatan tetap satu baris per pembayaran (termasuk pembayaran paket penuh pada sesi pertama yang selesai), dilindungi kunci payment dan pemeriksaan `payment_id`; `earnings_session_unique` mencegah replay sesi. Jangan membagi ulang nominal paket dalam perbaikan lifecycle.
- Pasien boleh membatalkan hingga sebelum akhir sesi. Minimal satu jam sebelum mulai, satu kredit paket kembali atau pembayaran sekali sesi dikembalikan penuh. Kurang dari satu jam sebelum mulai atau selama sesi, kredit atau biaya sesi hangus.
- Profesional boleh membatalkan hingga sebelum akhir sesi. Satu kredit paket kembali, atau pengembalian dana sekali sesi masuk antrean secara atomik bersama pembatalan. Refund memakai jumlah pembayaran awal termasuk biaya layanan, kunci idempoten Midtrans, dan ledger admin untuk metode yang memerlukan penanganan manual.
- Pembatalan terjadwal menyimpan kartu chat dalam transaksi yang sama. Kartu mencatat akun pembatal sebagai pengirim dan hasil kebijakan yang berlaku, lalu dikirim realtime ke kedua peserta. Untuk sesi sekali bayar tanpa pembayaran tercatat, kartu menampilkan pembatalan tanpa menjanjikan refund.
- Pasien dapat memindahkan sesi minimal satu jam sebelum mulai. Validasi lead time dua jam untuk slot tujuan pasien tetap berlaku.
- Validasi slot berlaku untuk kedua peran: di dalam jam praktik, bukan hari libur, belum terisi. Lead time dua jam hanya untuk pasien.
- Payload jadwal/reschedule kedua peran adalah wall-clock WIB `yyyy-MM-ddTHH:mm`. Hasil pemilih pasien membawa akhiran `|chat`/`|video` untuk keperluan UI; pisahkan akhiran tersebut sebelum mengirim `scheduled_at`, termasuk saat reschedule.
- Sesi video **wajib** memakai Google Meet. Tidak ada penyedia fallback: bila pembuatan link gagal, permintaan ditolak dan bisa diulang lewat `POST /v1/care-sessions/{id}/meet-link`.
- Token Google dikelola senyap (tanpa notifikasi izin kedaluwarsa). Sweeper sepuluh menit menyegarkan access token yang tersisa ≤15 menit atau pemeliharaan tujuh hari jatuh tempo; hasil/rotasi/`last_refreshed_at` atomik. `invalid_grant` dihapus tanpa notifikasi. Batas tujuh hari Testing tidak dapat diperpanjang programatik; operator harus OAuth consent screen → Publish app. Rujukan: `docs/GOOGLE_CALENDAR_SETUP.md`, migrasi 030.

## Presentasi profesional (2026-11-09)

- Beranda dan tab Jadwal kedua peran memakai kartu konsultasi dan rute Detail Sesi yang sama. Jadwal profesional menaruh List Sesi dan Riwayat Sesi di tab atas, dengan hitungan sesi selesai. Detail waktu dan tombol ruang mengikuti status sesi dan jam server.
- Catatan klinis tersimpan melalui kontrak sesi yang ada. Ringkasan yang dipublikasikan memakai `summary_for_patient`. Draf dan catatan pribadi memakai `private_note` dan hanya dapat dibaca profesional.
- Pratinjau memakai isi editor dan tidak menulis catatan. Resep dan target yang ditambahkan melalui formulir masing-masing disimpan sesuai izin server. Ringkasan menyertakan salinan informasi yang dipilih.

- Home profesional memuat Sesi berjalan, Video call mendatang dan Sesi chat mendatang; Operasional berisi Ketersediaan & harga serta Earnings, Klinis berisi E-Prescription sesuai kewenangan psikiater. Data pasien dibagikan berada pada tab Pasien. Lainnya memuat identitas akun, Portal Profesional (termasuk STR/SIP), dan Keluar.
- Crisis Incident Log dihapus dari navigasi, konten dan pemuatan dashboard profesional. Endpoint/riwayat insiden global serta alur SOS pasien dipertahankan.
- Jadwal menampilkan Quick Video Call, sesi hari ini, mendatang, ketersediaan/harga dan riwayat. Aksi lain membuka Detail pasien/Batal/Reschedule/Link & ringkasan; aturan check-in, penyelesaian dan jendela akses tetap berlaku. Ringkasan praktik hanya menampilkan slot aktif, dikelompokkan per hari, dengan hari libur dan harga server.
- Ringkasan klinis mengelompokkan sesi menurut paket, memakai progres/kuota server, tanggal WIB serta status aktual; no-show dipudarkan dan tanggal dicoret. Pemantauan harian tidak lagi menampilkan atau mengambil kiriman chat dan timeline pasien.

## Kontrak pengganti — sesi satu jam dan Video (2026-11-10)

- Ketentuan bagian ini menggantikan pilihan Chat/durasi lama untuk permintaan baru pasien. Sesi satu kali maupun paket default 60 menit; API/store menolak durasi eksplisit di bawah 60 atau di atas 180. Jadwal praktik minimum 60 menit per slot, dengan rentang yang cukup untuk satu slot penuh.
- Booking dan penjadwalan paket pasien memakai metode Chat atau Video yang dipilih, dengan Video sebagai bawaan. Jadwal tambahan saat checkout mengikuti metode pesanan pertama. Pembayaran yang dilanjutkan memakai metode booking yang tersimpan.
- Jika integrasi Calendar server tersedia, akun Google profesional yang belum siap tidak menghalangi booking Video pasien; aktivasi/jadwal boleh menunggu link Meet. Server tanpa integrasi tetap menolak Video. Tidak ada penyedia video alternatif.
- Reschedule mengubah `care_sessions.scheduled_at` dan tanggal/jam booking asal secara atomik, mereset reminder/kehadiran, serta memeriksa irisan seluruh durasi. Pemeriksaan mengecualikan sesi yang dipindahkan dan memakai kunci transaksi profesional yang sama dengan pembuatan sesi. Sinkronisasi Calendar dilakukan setelah jadwal tersimpan, dengan warning bila gagal.
- Slot harian dan ringkasan ketersediaan memeriksa irisan durasi; jangan hanya membandingkan jam mulai atau memotong daftar sesi pada 200 entri. Pending checkout tetap mengikuti kebijakan lama: belum menjadi reservasi slot; aktivasi yang kalah memakai alur perlu reschedule.
- Preferensi consent pasangan dapat disimpan sebelum booking/sesi. Tanpa paket aktif, izin baca profesional dan berbagi record pasien hanya berlaku pada sesi `scheduled`, sejak `scheduled_at` sampai sebelum `scheduled_at + duration`. Ini lebih sempit daripada jendela chat/Meet yang mulai 10 menit lebih awal. Dengan paket aktif, berbagi antarsesi dan akses sesuai consent tetap tersedia.
- Worksheet satu kali memakai endpoint share yang sama. Daftar/detail record profesional ditutup setelah sesi berakhir jika tidak ada paket aktif. Riwayat percakapan/lampiran yang telah dikirim tetap mengikuti otorisasi peserta yang sudah ada; tidak menghapus pesan lama.
- Penugasan terapi di chat mencakup Mindfulness dan Grounding. TPT® tersedia di katalog pasien sebagai rujukan praktisi. Penugasan lama TIPP dan PMR masih dapat dibuka dari chat.
- Lampiran profesional tidak memerlukan consent kategori pasien; tetap memerlukan profesional terverifikasi, relasi sah dan sesi aktif. Tombol di luar sesi menjelaskan waktu akses.
- Messages memuat pasangan sesi mendatang meskipun percakapan kosong. Pasangan tanpa paket atau sesi yang masih berlaku berpindah ke Riwayat ketika layanan berakhir. Hak berbagi diary baru berakhir pada waktu paket kedaluwarsa atau akhir sesi sekali bayar. Foto dan sketsa yang pernah dikirim tetap tersedia bagi peserta riwayat. Pembatalan satu kali, termasuk ketidakhadiran profesional, menonaktifkan link hanya jika tidak ada sesi scheduled/pending, paket aktif/pending atau pembelian lain yang memberi hak. Migrasi 038 memperbaiki pembatalan historis dengan guard yang sama; relasi manual tanpa bukti pembatalan dipertahankan.
- Migrasi 036 menormalkan semua durasi lama di bawah 60 dan default ke 60, tanpa mengubah waktu mulai. Migrasi 036–040 telah diterapkan dan diverifikasi di produksi pada rilis 0.1.14+15; tidak ada durasi historis di bawah 60 menit. Sesi lama yang semula berjarak 30 menit dapat bertumpang tindih setelah diperpanjang; jangan menggeser atau membatalkannya diam-diam.

- Sesi Berjalan pada Konsultasi Saya dan Jadwal berisi Profil dan Batal, plus Link untuk Video. Kontrol ditampilkan sejak waktu mulai hingga akhir jadwal. Pembatalan pada sesi berjalan memakai kebijakan kredit/refund yang sama dengan pembatalan sebelum sesi, dengan batas kurang dari satu jam untuk pasien.
- Hitung mundur durasi sesi dimulai sesuai jadwal. Check-in prasesi tetap terbuka sepuluh menit sebelumnya.
- Prompt profesional muncul saat sesi mencapai status selesai, termasuk bila catatan sudah terisi, dan disimpan per akun serta sesi pada perangkat. Editor yang dibuka dari prompt kembali ke prompt yang sama. Rekomendasi lanjutan hanya untuk sesi sekali, dikirim melalui tombol Kirim, dan memakai satu pesan per sesi.

Untuk aturan Reschedule dan tawaran waktu khusus, gunakan [spesifikasi Reschedule](../../docs/RESCHEDULE_SPEC.md). Pembelian paket baru berlaku 42 hari dari aktivasi masing-masing. Rekaman paket gabungan lama tetap terbaca untuk pemrosesan pembayaran ulang.

Pengingat H-1 dikirim kedua peran pukul 09.00 WIB pada hari sebelum jadwal. Pasien menerima peringatan paket sekali ketika tersisa satu kredit atau 24 jam sebelum berakhir dengan kredit yang masih tersedia. Penyelesaian sesi memicu ajakan untuk hak ulasan yang terkait dan notifikasi honorarium jika sesi tersebut menghasilkan saldo profesional.
