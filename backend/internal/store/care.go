package store

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"malva/backend/internal/clock"
)

// ============================================================
// CARE PACKAGES & SESSIONS — Continuous Support sebagai paket
// sesi, bukan chat 7 hari.
//
// Aturan bisnis:
//   * 1 paket = 4 sesi dengan satu profesional, berlaku 6 minggu
//     (42 hari) sejak pembayaran. Sisa sesi setelah 42 hari hangus.
//   * Jadwal, sesi selesai, dan no-show mengurangi sisa kecuali pasien
//     hadir dan profesional tidak.
//   * Pasien tidak hadir -> sesi hangus tetap dihitung berkurang.
//   * Profesional membatalkan -> kredit sesi dikembalikan ke paket
//     (refundable) atau sesi di-reschedule.
// ============================================================

const (
	// CarePackageSessionsTotal jumlah sesi per paket.
	CarePackageSessionsTotal = 4
	// CarePackageValidityDays masa berlaku paket (6 minggu).
	CarePackageValidityDays = 42
)

// locationWIB dipakai agar jam sesi selalu dihitung dalam waktu
// Indonesia barat (kantor faskes). UTC+7 tanpa DST. Bersumber tunggal
// dari paket clock.
var locationWIB = clock.Location()

type CarePackage struct {
	ID               string    `json:"id"`
	PatientID        string    `json:"patient_id"`
	ProfessionalID   string    `json:"professional_id"`
	BookingID        *string   `json:"booking_id,omitempty"`
	PatientName      string    `json:"patient_name,omitempty"`
	ProfessionalName string    `json:"professional_name,omitempty"`
	TotalSessions    int       `json:"total_sessions"`
	UsedSessions     int       `json:"used_sessions"`
	Remaining        int       `json:"remaining_sessions"`
	RefundValue      int64     `json:"refund_value"`
	ValidityDays     int       `json:"validity_days"`
	Price            int64     `json:"price"`
	Status           string    `json:"status"`
	StartsAt         time.Time `json:"starts_at"`
	ExpiresAt        time.Time `json:"expires_at"`
	CreatedAt        time.Time `json:"created_at"`
	PhotoIntroURL    string    `json:"photo_intro_url,omitempty"`
}

type CareSession struct {
	ID                             string     `json:"id"`
	PackageID                      *string    `json:"package_id,omitempty"`
	BookingID                      *string    `json:"booking_id,omitempty"`
	PatientID                      string     `json:"patient_id"`
	ProfessionalID                 string     `json:"professional_id"`
	PatientName                    string     `json:"patient_name,omitempty"`
	ProfessionalName               string     `json:"professional_name,omitempty"`
	SessionType                    string     `json:"session_type"`
	ScheduledAt                    time.Time  `json:"scheduled_at"`
	DurationMinutes                int        `json:"duration_minutes"`
	Status                         string     `json:"status"`
	MeetingURL                     string     `json:"meeting_url,omitempty"`
	GoogleEventID                  string     `json:"google_event_id,omitempty"`
	SummaryForPatient              string     `json:"summary_for_patient,omitempty"`
	PrivateNote                    string     `json:"private_note,omitempty"`
	CancelReason                   string     `json:"cancel_reason,omitempty"`
	RescheduleCount                int        `json:"reschedule_count"`
	AttendedMarkedAt               *time.Time `json:"attended_marked_at,omitempty"`
	PatientAttendance              string     `json:"patient_attendance"`
	ProfessionalAttendance         string     `json:"professional_attendance"`
	PatientAttendanceMarkedAt      *time.Time `json:"patient_attendance_marked_at,omitempty"`
	ProfessionalAttendanceMarkedAt *time.Time `json:"professional_attendance_marked_at,omitempty"`
	CreatedAt                      time.Time  `json:"created_at"`
	PhotoIntroURL                  string     `json:"photo_intro_url,omitempty"`
	// AllowPendingMeet adalah penanda HANYA-untuk-pemanggil (tidak pernah
	// disimpan/dibaca dari database): izinkan sesi video dibuat tanpa link
	// Meet, dengan status "menunggu link". Lihat komentar invarian di
	// CreateCareSession untuk alasannya.
	AllowPendingMeet bool   `json:"-"`
	CheckoutSlotID   string `json:"-"`
}

// scanCarePackage membaca satu baris paket (kolom harus mengikuti urutan
// carePackageColumns).
const carePackageColumns = `cp.id, cp.patient_id, cp.professional_id, cp.booking_id,
	cp.total_sessions, cp.validity_days, cp.price, cp.status,
	cp.starts_at, cp.expires_at, cp.created_at,
	` + `(SELECT COUNT(*) FROM care_sessions cs
		WHERE cs.package_id = cp.id AND ` + careSessionUsesQuotaSQL + `),` +
	`COALESCE(pat.display_name, ''), COALESCE(pro.display_name, ''),
	COALESCE((SELECT pc.photo_intro_url FROM professional_credentials pc WHERE pc.user_id = cp.professional_id), '')`

func scanCarePackage(row interface {
	Scan(dest ...any) error
}) (CarePackage, error) {
	var p CarePackage
	var bookingID sql.NullString
	err := row.Scan(&p.ID, &p.PatientID, &p.ProfessionalID, &bookingID,
		&p.TotalSessions, &p.ValidityDays, &p.Price, &p.Status,
		&p.StartsAt, &p.ExpiresAt, &p.CreatedAt,
		&p.UsedSessions, &p.PatientName, &p.ProfessionalName, &p.PhotoIntroURL)
	if err != nil {
		return CarePackage{}, err
	}
	if bookingID.Valid {
		p.BookingID = &bookingID.String
	}
	if p.TotalSessions <= 0 {
		p.TotalSessions = CarePackageSessionsTotal
	}
	p.Remaining = p.TotalSessions - p.UsedSessions
	if p.Remaining < 0 {
		p.Remaining = 0
	}
	if p.TotalSessions > 0 {
		p.RefundValue = p.Price / int64(p.TotalSessions)
	}
	return p, nil
}

func (s *Store) CreateCarePackage(ctx context.Context, p CarePackage) (CarePackage, error) {
	if p.TotalSessions <= 0 {
		p.TotalSessions = CarePackageSessionsTotal
	}
	if p.ValidityDays <= 0 {
		p.ValidityDays = CarePackageValidityDays
	}
	if p.StartsAt.IsZero() {
		p.StartsAt = clock.Now()
	}
	if p.ExpiresAt.IsZero() {
		p.ExpiresAt = p.StartsAt.AddDate(0, 0, p.ValidityDays)
	}
	status := strings.TrimSpace(p.Status)
	if status == "" {
		status = "pending_payment"
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CarePackage{}, err
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, "care_pkg:"+p.PatientID+":"+p.ProfessionalID); err != nil {
		return CarePackage{}, err
	}
	if status == "pending_payment" {
		var id string
		var price int64
		var total, validity int
		err := tx.QueryRowContext(ctx, `SELECT id, price, total_sessions, validity_days FROM care_packages WHERE patient_id=$1 AND professional_id=$2 AND status='pending_payment' ORDER BY created_at DESC LIMIT 1 FOR UPDATE`, p.PatientID, p.ProfessionalID).Scan(&id, &price, &total, &validity)
		if err == nil {
			if price != p.Price || total != p.TotalSessions || validity != p.ValidityDays {
				return CarePackage{}, ErrPurchaseConflict
			}
			if err := tx.Commit(); err != nil {
				return CarePackage{}, err
			}
			return s.GetCarePackage(ctx, id)
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return CarePackage{}, err
		}
	}
	const q = `INSERT INTO care_packages
		(patient_id, professional_id, booking_id, total_sessions, validity_days, price, status, starts_at, expires_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
		RETURNING id, created_at`
	var bookingID any
	if p.BookingID != nil && *p.BookingID != "" {
		bookingID = *p.BookingID
	}
	err = tx.QueryRowContext(ctx, q, p.PatientID, p.ProfessionalID, bookingID,
		p.TotalSessions, p.ValidityDays, p.Price, status, p.StartsAt, p.ExpiresAt).
		Scan(&p.ID, &p.CreatedAt)
	if err != nil {
		return CarePackage{}, err
	}
	if err := tx.Commit(); err != nil {
		return CarePackage{}, err
	}
	p.Status = status
	p.UsedSessions = 0
	p.Remaining = p.TotalSessions
	if p.TotalSessions > 0 {
		p.RefundValue = p.Price / int64(p.TotalSessions)
	}
	_ = s.AddAuditLog(ctx, p.PatientID, p.PatientID, "care_package.created", "care_package", p.ID,
		map[string]any{"professional_id": p.ProfessionalID, "price": p.Price, "status": status})
	return p, nil
}

// ListCarePackages untuk pasien (miliknya) atau profesional (pasiennya).
func (s *Store) ListCarePackages(ctx context.Context, userID, role, scope string, limit int) ([]CarePackage, error) {
	limit = normalizeLimit(limit, 50, 100)
	var q string
	var args []any
	switch role {
	case "professional":
		q = `SELECT ` + carePackageColumns + `
			FROM care_packages cp
			LEFT JOIN users pat ON pat.id = cp.patient_id
			LEFT JOIN users pro ON pro.id = cp.professional_id
			WHERE cp.professional_id = $1`
		args = []any{userID}
		if patient := strings.TrimSpace(scope); patient != "" {
			q += ` AND cp.patient_id = $2`
			args = append(args, patient)
		}
		// Baris hasil merge tidak ditampilkan agar paket tidak tampil ganda.
		q += ` AND cp.status <> 'merged'`
		q += ` ORDER BY cp.created_at DESC LIMIT $` + fmt.Sprint(len(args)+1)
		args = append(args, limit)
	default:
		q = `SELECT ` + carePackageColumns + `
			FROM care_packages cp
			LEFT JOIN users pat ON pat.id = cp.patient_id
			LEFT JOIN users pro ON pro.id = cp.professional_id
			WHERE cp.patient_id = $1
			  AND cp.status <> 'merged'
			ORDER BY cp.created_at DESC LIMIT $2`
		args = []any{userID, limit}
	}
	rows, err := s.db.QueryContext(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	out := make([]CarePackage, 0)
	for rows.Next() {
		p, err := scanCarePackage(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

func (s *Store) GetCarePackage(ctx context.Context, packageID string) (CarePackage, error) {
	const q = `SELECT ` + carePackageColumns + `
		FROM care_packages cp
		LEFT JOIN users pat ON pat.id = cp.patient_id
		LEFT JOIN users pro ON pro.id = cp.professional_id
		WHERE cp.id = $1`
	row := s.db.QueryRowContext(ctx, q, packageID)
	p, err := scanCarePackage(row)
	if err != nil {
		return CarePackage{}, err
	}
	return p, nil
}

// GetCarePackageByBookingID mencari paket yang diaktifkan oleh satu booking.
//
// Dipakai idempotensi aktivasi pembayaran: bila aktivasi paket sudah berhasil
// tetapi pembuatan sesi pertama gagal (mis. Google sedang tidak tersedia),
// webhook yang dikirim ulang harus memakai paket yang SAMA, bukan mencari
// paket pending yang sudah tidak ada. Mengembalikan sql.ErrNoRows bila tidak
// ada paket yang mencatat booking tersebut.
func (s *Store) GetCarePackageByBookingID(ctx context.Context, bookingID string) (CarePackage, error) {
	var packageID string
	err := s.db.QueryRowContext(ctx, `SELECT id FROM care_packages
		WHERE booking_id = $1 ORDER BY created_at DESC LIMIT 1`, bookingID).Scan(&packageID)
	if err != nil {
		return CarePackage{}, err
	}
	return s.GetCarePackage(ctx, packageID)
}

func (s *Store) UpdateCarePackageStatus(ctx context.Context, packageID, status string) error {
	const q = `UPDATE care_packages SET status = $1, updated_at = now() WHERE id = $2`
	res, err := s.db.ExecContext(ctx, q, status, packageID)
	if err != nil {
		return err
	}
	aff, _ := res.RowsAffected()
	if aff == 0 {
		return errors.New("care package not found")
	}
	return nil
}

func (s *Store) CancelPendingCarePackage(ctx context.Context, packageID, patientID string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	var status string
	var bookingID sql.NullString
	if err := tx.QueryRowContext(ctx, `SELECT status,booking_id FROM care_packages WHERE id=$1 AND patient_id=$2 FOR UPDATE`, packageID, patientID).Scan(&status, &bookingID); err != nil {
		return err
	}
	if status == "cancelled" {
		return tx.Commit()
	}
	if status != "pending_payment" {
		return ErrPurchaseConflict
	}
	if bookingID.Valid {
		var bookingStatus string
		if err := tx.QueryRowContext(ctx, `SELECT status FROM bookings WHERE id=$1 FOR UPDATE`, bookingID.String).Scan(&bookingStatus); err != nil {
			return err
		}
		if bookingStatus == "paid" {
			return ErrPurchaseConflict
		}
		if _, err := tx.ExecContext(ctx, `UPDATE payments SET status='cancelled' WHERE booking_id=$1 AND status='pending'`, bookingID.String); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE bookings SET status='cancelled' WHERE id=$1 AND status='pending'`, bookingID.String); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `UPDATE care_packages SET status='cancelled',updated_at=now() WHERE id=$1`, packageID); err != nil {
		return err
	}
	return tx.Commit()
}

// mergePackageTotals menjumlahkan total sesi dan harga ketika dua paket pasien
// dengan profesional yang sama digabung. Dipisah agar bisa diuji tanpa DB.
func mergePackageTotals(oldTotal, newTotal int, oldPrice, newPrice int64) (int, int64) {
	return oldTotal + newTotal, oldPrice + newPrice
}

// ActivatePendingPackage mengaktifkan paket pending terbaru milik pasangan
// dan mengikatnya ke booking yang baru dibayar. Bila pasien sudah punya paket
// aktif (belum kedaluwarsa) dengan profesional yang sama, paket pending
// DIGABUNG ke paket aktif tersebut: sesi, harga, dan masa berlaku
// ditambahkan. Sesi lama tetap menunjuk paket target.
// Double-activation dijaga via advisory lock + SELECT FOR UPDATE. Nilai
// kembalian bool = true bila terjadi penggabungan.
func (s *Store) ActivatePendingPackage(ctx context.Context, patientID, professionalID, bookingID string) (CarePackage, bool, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CarePackage{}, false, err
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`,
		"care_pkg:"+patientID+":"+professionalID); err != nil {
		return CarePackage{}, false, err
	}
	now := clock.Now()
	var bookingPatient, bookingProfessional, bookingType, bookingStatus string
	var bookingPrice int64
	if err := tx.QueryRowContext(ctx, `SELECT patient_id,professional_id,service_type,status,price FROM bookings WHERE id=$1`, bookingID).Scan(&bookingPatient, &bookingProfessional, &bookingType, &bookingStatus, &bookingPrice); err != nil {
		return CarePackage{}, false, err
	}
	if bookingPatient != patientID || bookingProfessional != professionalID || bookingType != "package_session" || bookingStatus != "paid" {
		return CarePackage{}, false, ErrPurchaseConflict
	}
	// Resolve the exact purchase before looking for unbound legacy packages.
	var linkedID, linkedStatus, mergedInto string
	err = tx.QueryRowContext(ctx, `SELECT id,status,COALESCE(merged_into::text,'') FROM care_packages WHERE booking_id=$1 AND patient_id=$2 AND professional_id=$3 FOR UPDATE`, bookingID, patientID, professionalID).Scan(&linkedID, &linkedStatus, &mergedInto)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return CarePackage{}, false, err
	}
	if err == nil && linkedStatus != "pending_payment" {
		if linkedStatus != "active" && linkedStatus != "merged" && linkedStatus != "completed" && linkedStatus != "expired" {
			return CarePackage{}, false, ErrPurchaseConflict
		}
		if mergedInto != "" {
			linkedID = mergedInto
		}
		if err := tx.Commit(); err != nil {
			return CarePackage{}, false, err
		}
		pkg, err := s.GetCarePackage(ctx, linkedID)
		return pkg, mergedInto != "", err
	}
	if linkedID == "" {
		var count int
		if err := tx.QueryRowContext(ctx, `SELECT count(*) FROM care_packages WHERE patient_id=$1 AND professional_id=$2 AND status='pending_payment' AND booking_id IS NULL`, patientID, professionalID).Scan(&count); err != nil {
			return CarePackage{}, false, err
		}
		if count != 1 {
			return CarePackage{}, false, ErrPurchaseConflict
		}
	}
	var pendingID string
	var pendingTotal int
	var pendingPrice int64
	var pendingValidity int
	err = tx.QueryRowContext(ctx, `SELECT id, total_sessions, price, validity_days FROM care_packages
		WHERE patient_id = $1 AND professional_id = $2 AND status = 'pending_payment'
		AND (booking_id=$3 OR (booking_id IS NULL AND $4=''))
		ORDER BY created_at DESC LIMIT 1 FOR UPDATE`, patientID, professionalID, bookingID, linkedID).
		Scan(&pendingID, &pendingTotal, &pendingPrice, &pendingValidity)
	if errors.Is(err, sql.ErrNoRows) {
		return CarePackage{}, false, errors.New("tidak ada paket pending untuk pasangan ini (mungkin sudah aktif/kedaluwarsa)")
	}
	if err != nil {
		return CarePackage{}, false, err
	}
	if pendingPrice != bookingPrice {
		return CarePackage{}, false, ErrPurchaseConflict
	}

	// Paket aktif lain (belum kedaluwarsa) untuk pasangan yang sama -> target gabung.
	var activeID string
	var activeTotal int
	var activePrice int64
	err = tx.QueryRowContext(ctx, `SELECT id, total_sessions, price FROM care_packages
		WHERE patient_id = $1 AND professional_id = $2
		  AND status = 'active' AND expires_at > $3 AND id <> $4
		ORDER BY created_at ASC LIMIT 1 FOR UPDATE`,
		patientID, professionalID, now, pendingID).
		Scan(&activeID, &activeTotal, &activePrice)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return CarePackage{}, false, err
	}
	merged := err == nil

	if merged {
		newTotal, newPrice := mergePackageTotals(activeTotal, pendingTotal, activePrice, pendingPrice)
		if _, err := tx.ExecContext(ctx, `UPDATE care_packages
			SET total_sessions = $1, price = $2, validity_days = validity_days + $3,
			    expires_at = expires_at + make_interval(days => $3), updated_at = now()
			WHERE id = $4`, newTotal, newPrice, pendingValidity, activeID); err != nil {
			return CarePackage{}, false, err
		}
		// Paket pending ditandai merged; booking_id tetap disimpan agar jejak
		// pembayaran terbaru tidak hilang.
		if _, err := tx.ExecContext(ctx, `UPDATE care_packages
			SET status = 'merged', merged_into = $1, merged_at = $2, booking_id = $3, updated_at = now()
			WHERE id = $4`, activeID, now, bookingID, pendingID); err != nil {
			return CarePackage{}, false, err
		}
		if err := tx.Commit(); err != nil {
			return CarePackage{}, false, err
		}
		pkg, err := s.GetCarePackage(ctx, activeID)
		if err != nil {
			return CarePackage{}, false, err
		}
		return pkg, true, nil
	}

	// Tidak ada paket aktif: perilaku lama, paket pending menjadi aktif.
	if _, err := tx.ExecContext(ctx, `UPDATE care_packages
		SET status = 'active', booking_id = $1, starts_at=$3::timestamptz, expires_at=$3::timestamptz + make_interval(days => validity_days), updated_at = now()
		WHERE id = $2`, bookingID, pendingID, now); err != nil {
		return CarePackage{}, false, err
	}
	if err := tx.Commit(); err != nil {
		return CarePackage{}, false, err
	}
	pkg, err := s.GetCarePackage(ctx, pendingID)
	if err != nil {
		return CarePackage{}, false, err
	}
	return pkg, false, nil
}

// ActivePackageBetween true bila ada paket aktif belum kedaluwarsa.
func (s *Store) ActivePackageBetween(ctx context.Context, patientID, professionalID string) (CarePackage, bool, error) {
	const q = `SELECT ` + carePackageColumns + `
		FROM care_packages cp
		LEFT JOIN users pat ON pat.id = cp.patient_id
		LEFT JOIN users pro ON pro.id = cp.professional_id
		WHERE cp.patient_id = $1 AND cp.professional_id = $2
		  AND cp.status = 'active' AND cp.expires_at > now()
		ORDER BY cp.expires_at DESC LIMIT 1`
	row := s.db.QueryRowContext(ctx, q, patientID, professionalID)
	p, err := scanCarePackage(row)
	if errors.Is(err, sql.ErrNoRows) {
		return CarePackage{}, false, nil
	}
	if err != nil {
		return CarePackage{}, false, err
	}
	return p, true, nil
}

const careSessionColumns = `cs.id, cs.package_id, cs.booking_id, cs.patient_id, cs.professional_id,
	cs.session_type, cs.scheduled_at, cs.duration_minutes, cs.status,
	COALESCE(cs.meeting_url,''), COALESCE(cs.google_event_id,''),
	COALESCE(cs.summary_for_patient,''),
	COALESCE(cs.private_note,''), COALESCE(cs.cancel_reason,''),
	cs.reschedule_count, cs.attended_marked_at, cs.created_at,
	cs.patient_attendance, cs.professional_attendance,
	cs.patient_attendance_marked_at, cs.professional_attendance_marked_at,
	COALESCE(pat.display_name, ''), COALESCE(pro.display_name, ''),
	COALESCE((SELECT pc.photo_intro_url FROM professional_credentials pc WHERE pc.user_id = cs.professional_id), '')`

func scanCareSession(row interface {
	Scan(dest ...any) error
}) (CareSession, error) {
	var cs CareSession
	var packageID, bookingID sql.NullString
	err := row.Scan(&cs.ID, &packageID, &bookingID, &cs.PatientID, &cs.ProfessionalID,
		&cs.SessionType, &cs.ScheduledAt, &cs.DurationMinutes, &cs.Status,
		&cs.MeetingURL, &cs.GoogleEventID,
		&cs.SummaryForPatient, &cs.PrivateNote, &cs.CancelReason,
		&cs.RescheduleCount, &cs.AttendedMarkedAt, &cs.CreatedAt,
		&cs.PatientAttendance, &cs.ProfessionalAttendance,
		&cs.PatientAttendanceMarkedAt, &cs.ProfessionalAttendanceMarkedAt,
		&cs.PatientName, &cs.ProfessionalName, &cs.PhotoIntroURL)
	if err != nil {
		return CareSession{}, err
	}
	if packageID.Valid {
		cs.PackageID = &packageID.String
	}
	if bookingID.Valid {
		cs.BookingID = &bookingID.String
	}
	return cs, nil
}

// CreateCareSession menjadwalkan satu sesi dari paket (atau sesi satu kali
// untuk quick consult bila PackageID nil dan BookingID diisi).
func (s *Store) CreateCareSession(ctx context.Context, cs CareSession) (CareSession, error) {
	if cs.ScheduledAt.IsZero() {
		return CareSession{}, errors.New("scheduled_at is required")
	}
	if cs.DurationMinutes == 0 {
		cs.DurationMinutes = 60
	}
	if cs.DurationMinutes < 60 || cs.DurationMinutes > 180 {
		return CareSession{}, errors.New("duration_minutes harus 60-180 menit")
	}
	cs.SessionType = strings.ToLower(strings.TrimSpace(cs.SessionType))
	if cs.SessionType != "chat" && cs.SessionType != "video" {
		return CareSession{}, errors.New("session_type harus chat atau video")
	}
	// Invarian: sesi video WAJIB punya ruang pertemuan sejak baris dibuat.
	// Dulu pemanggil boleh menyisipkan sesi video lalu mengisi link menyusul
	// (best-effort); bila pembuatan link gagal, pasien menerima sesi video
	// tanpa tombol "Gabung". Pemeriksaan di sini adalah satu-satunya pintu
	// INSERT care_sessions, sehingga tidak ada jalur yang bisa melewatinya.
	// Sesi berstatus chat tetap boleh tanpa link.
	//
	// PENGECUALIAN (revisi, keputusan pemilik produk): kondisi Google milik
	// PROFESIONAL tidak boleh memblokir PASIEN. Bila akun Google profesional
	// belum/tidak lagi memberi izin Calendar, pasien tetap bisa menjadwalkan
	// sesi video; sesi itu lahir berstatus "menunggu link" dan link Meet
	// dibuat menyusul (sweeper pengingat `ensureMeetLinkBestEffort` atau
	// manual oleh profesional lewat POST /v1/care-sessions/{id}/meet-link).
	// Pemanggil yang mengambil keputusan degradasi ini WAJIB mengisi
	// AllowPendingMeet=true secara eksplisit; jalur lain (mis. aktivasi
	// pembayaran) tetap tunduk pada invarian keras di atas.
	if cs.SessionType == "video" && strings.TrimSpace(cs.MeetingURL) == "" && !cs.AllowPendingMeet {
		return CareSession{}, errors.New("sesi video wajib memiliki link Google Meet")
	}
	start := cs.ScheduledAt
	if start.Before(clock.Now().Add(-time.Minute)) {
		return CareSession{}, errors.New("jadwal sesi harus di masa depan")
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareSession{}, err
	}
	defer func() { _ = tx.Rollback() }()
	// Kunci baris profesional agar dua booking konkuren tidak double-book.
	if _, err := tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, "care_slot:"+cs.ProfessionalID); err != nil {
		return CareSession{}, err
	}
	if cs.CheckoutSlotID != "" {
		var resolved bool
		if err := tx.QueryRowContext(ctx, `SELECT slot.resolved_at IS NOT NULL FROM package_checkout_slots slot
			JOIN bookings b ON b.id=slot.booking_id
			WHERE slot.id=$1 AND b.patient_id=$2 AND b.professional_id=$3 AND b.status='paid'
			FOR UPDATE OF slot`, cs.CheckoutSlotID, cs.PatientID, cs.ProfessionalID).Scan(&resolved); err != nil {
			return CareSession{}, err
		}
		if resolved {
			return CareSession{}, ErrCheckoutSlotResolved
		}
	}
	// Blokir bila sudah ada sesi aktif di jam yang sama.
	var clash int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM care_sessions
		WHERE professional_id = $1 AND scheduled_at < $2::timestamptz + make_interval(mins => $3)
		  AND scheduled_at + make_interval(mins => duration_minutes) > $2
		  AND status IN ('scheduled','pending_payment')`, cs.ProfessionalID, start, cs.DurationMinutes).Scan(&clash); err != nil {
		return CareSession{}, err
	}
	if clash > 0 {
		return CareSession{}, ErrCareSlotTaken
	}
	if cs.PackageID != nil && *cs.PackageID != "" {
		var pkg CarePackage
		err := tx.QueryRowContext(ctx, `SELECT status, expires_at, total_sessions,
			(SELECT COUNT(*) FROM care_sessions cs WHERE cs.package_id = care_packages.id
			  AND `+careSessionUsesQuotaSQL+`)
			FROM care_packages WHERE id = $1 FOR UPDATE`, *cs.PackageID).
			Scan(&pkg.Status, &pkg.ExpiresAt, &pkg.TotalSessions, &pkg.UsedSessions)
		if errors.Is(err, sql.ErrNoRows) {
			return CareSession{}, errors.New("care package not found")
		}
		if err != nil {
			return CareSession{}, err
		}
		if pkg.Status != "active" {
			return CareSession{}, ErrCarePackageInactive
		}
		if !start.Before(pkg.ExpiresAt) {
			return CareSession{}, ErrCarePackageExpired
		}
		if pkg.UsedSessions >= pkg.TotalSessions {
			return CareSession{}, ErrCarePackageExhausted
		}
	}
	var packageID, bookingID any
	if cs.PackageID != nil && *cs.PackageID != "" {
		packageID = *cs.PackageID
	}
	if cs.BookingID != nil && *cs.BookingID != "" {
		bookingID = *cs.BookingID
	}
	status := strings.TrimSpace(cs.Status)
	if status == "" {
		status = "scheduled"
	}
	const ins = `INSERT INTO care_sessions
		(package_id, booking_id, patient_id, professional_id, session_type, scheduled_at,
		 duration_minutes, status, meeting_url, google_event_id, summary_for_patient, private_note)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
		RETURNING id, created_at`
	err = tx.QueryRowContext(ctx, ins, packageID, bookingID, cs.PatientID, cs.ProfessionalID,
		cs.SessionType, start, cs.DurationMinutes, status,
		cs.MeetingURL, cs.GoogleEventID, cs.SummaryForPatient, cs.PrivateNote).
		Scan(&cs.ID, &cs.CreatedAt)
	if err != nil {
		// Race terakhir: unique index slot.
		if strings.Contains(strings.ToLower(err.Error()), "care_sessions_slot_uidx") {
			return CareSession{}, ErrCareSlotTaken
		}
		return CareSession{}, err
	}
	cs.Status = status
	cs.ScheduledAt = start
	if cs.CheckoutSlotID != "" {
		if _, err := tx.ExecContext(ctx, `UPDATE package_checkout_slots SET session_id=$2,resolved_at=$3 WHERE id=$1`,
			cs.CheckoutSlotID, cs.ID, clock.Now()); err != nil {
			return CareSession{}, err
		}
	}
	if err := tx.Commit(); err != nil {
		return CareSession{}, err
	}
	_ = s.AddAuditLog(ctx, cs.PatientID, cs.PatientID, "care_session.created", "care_session", cs.ID,
		map[string]any{"professional_id": cs.ProfessionalID, "scheduled_at": start.Format(time.RFC3339)})
	created, err := s.GetCareSession(ctx, cs.ID)
	if err != nil {
		return cs, nil
	}
	return created, nil
}

func (s *Store) GetCareSession(ctx context.Context, sessionID string) (CareSession, error) {
	return getCareSession(ctx, s.db, sessionID, "")
}

func getCareSession(ctx context.Context, db sessionDetailWriter, sessionID, lock string) (CareSession, error) {
	const q = `SELECT ` + careSessionColumns + `
		FROM care_sessions cs
		LEFT JOIN users pat ON pat.id = cs.patient_id
		LEFT JOIN users pro ON pro.id = cs.professional_id
		WHERE cs.id = $1`
	return scanCareSession(db.QueryRowContext(ctx, q+lock, sessionID))
}

// GetCareSessionByBookingID mencari sesi yang lahir dari satu booking.
//
// Dipakai untuk idempotensi aktivasi pembayaran: webhook gateway bisa dikirim
// ulang (mis. setelah 5xx karena Google sedang gagal), dan pemrosesan kedua
// tidak boleh membuat sesi duplikat atau menabrak unique index slot.
// Mengembalikan sql.ErrNoRows bila booking belum punya sesi.
func (s *Store) GetCareSessionByBookingID(ctx context.Context, bookingID string) (CareSession, error) {
	const q = `SELECT ` + careSessionColumns + `
		FROM care_sessions cs
		LEFT JOIN users pat ON pat.id = cs.patient_id
		LEFT JOIN users pro ON pro.id = cs.professional_id
		WHERE cs.booking_id = $1
		ORDER BY cs.created_at ASC
		LIMIT 1`
	return scanCareSession(s.db.QueryRowContext(ctx, q, bookingID))
}

// ListCareSessions scope: upcoming | ongoing | today | past | all, untuk pasien / profesional.
func (s *Store) ListCareSessions(ctx context.Context, userID, role, scope, patientID string, limit int) ([]CareSession, error) {
	return s.listCareSessions(ctx, userID, role, scope, patientID, limit, false)
}

// ListCareSessionFeed keeps every scheduled session visible while bounding history.
func (s *Store) ListCareSessionFeed(ctx context.Context, userID, role, scope, patientID string, historyLimit int) ([]CareSession, error) {
	scope = strings.ToLower(strings.TrimSpace(scope))
	if scope == "all" || scope == "past" || scope == "" {
		ownerFilter := " AND patient_id=$2"
		args := []any{userID}
		if role == "professional" {
			ownerFilter = " AND professional_id=$2"
			if patientID = strings.TrimSpace(patientID); patientID != "" {
				ownerFilter += " AND patient_id=$3"
				args = append(args, patientID)
			}
		}
		if _, err := s.finalizeEndedCareSessions(ctx, ownerFilter, args...); err != nil {
			return nil, err
		}
	}
	return s.listCareSessions(ctx, userID, role, scope, patientID, historyLimit, true)
}

func (s *Store) listCareSessions(ctx context.Context, userID, role, scope, patientID string, limit int, completeSchedule bool) ([]CareSession, error) {
	limit = normalizeLimit(limit, 50, 200)
	var where []string
	var args []any
	next := func() string {
		args = append(args, nil)
		return fmt.Sprintf("$%d", len(args))
	}
	_ = next
	args = args[:0]
	ph := func(v any) string {
		args = append(args, v)
		return fmt.Sprintf("$%d", len(args))
	}
	if role == "professional" {
		where = append(where, "cs.professional_id = "+ph(userID))
		if strings.TrimSpace(patientID) != "" {
			where = append(where, "cs.patient_id = "+ph(strings.TrimSpace(patientID)))
		}
	} else {
		where = append(where, "cs.patient_id = "+ph(userID))
	}
	scope = strings.ToLower(strings.TrimSpace(scope))
	switch scope {
	case "upcoming":
		where = append(where, "cs.status = 'scheduled' AND cs.scheduled_at >= now()")
	case "ongoing":
		// Hanya sesi scheduled dalam jendela [jadwal-10 menit, akhir sesi).
		where = append(where,
			"cs.status = 'scheduled'",
			"cs.scheduled_at - interval '10 minutes' <= now()",
			"cs.scheduled_at + (cs.duration_minutes || ' minutes')::interval > now()")
	case "today":
		where = append(where, `(cs.scheduled_at AT TIME ZONE 'Asia/Jakarta')::date = (now() AT TIME ZONE 'Asia/Jakarta')::date
			AND cs.status = 'scheduled'`)
	case "past":
		past := "cs.status IN ('completed','no_show','cancelled_by_professional','cancelled_by_patient','expired_unpaid')"
		if !completeSchedule {
			past = "(" + past + " OR (cs.status='scheduled' AND cs.scheduled_at + make_interval(mins => cs.duration_minutes) <= now()))"
		}
		where = append(where, past)
	case "", "all":
	default:
		return nil, errors.New("scope harus upcoming, ongoing, today, past, atau all")
	}
	filter := strings.Join(where, " AND ")
	orderLimit := "ORDER BY cs.scheduled_at DESC LIMIT " + fmt.Sprint(limit)
	if completeSchedule {
		switch scope {
		case "upcoming", "ongoing", "today":
			orderLimit = "ORDER BY cs.scheduled_at ASC"
		default:
			// Reserve the history budget after all scheduled rows, using the same
			// scope and owner filters so older unfinished sessions cannot disappear.
			orderLimit = "ORDER BY (cs.status='scheduled') DESC, cs.scheduled_at DESC LIMIT (" + fmt.Sprint(limit) +
				" + (SELECT COUNT(*) FROM care_sessions cs WHERE " + filter + " AND cs.status='scheduled'))"
		}
	}
	q := `SELECT ` + careSessionColumns + `
		FROM care_sessions cs
		LEFT JOIN users pat ON pat.id = cs.patient_id
		LEFT JOIN users pro ON pro.id = cs.professional_id
		WHERE ` + filter + `
		` + orderLimit
	rows, err := s.db.QueryContext(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	out := make([]CareSession, 0)
	for rows.Next() {
		cs, err := scanCareSession(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, cs)
	}
	return out, rows.Err()
}

// UpdateCareSessionStatus mengubah status sesi (complete / no_show / cancel).
// Saat status pembatalan (cancelled_by_professional / cancelled_by_patient),
// kolom cancelled_by diisi dengan actorID untuk audit (AC-2.3).
func (s *Store) UpdateCareSessionStatus(ctx context.Context, sessionID, status, cancelReason, actorID string) (CareSession, error) {
	status = strings.ToLower(strings.TrimSpace(status))
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareSession{}, err
	}
	defer func() { _ = tx.Rollback() }()
	var current, patientAttendance, professionalAttendance, professionalID string
	var start time.Time
	var duration int
	if err := tx.QueryRowContext(ctx, `SELECT status, scheduled_at, duration_minutes, patient_attendance, professional_attendance, professional_id
		FROM care_sessions WHERE id=$1 FOR UPDATE`, sessionID).Scan(&current, &start, &duration, &patientAttendance, &professionalAttendance, &professionalID); err != nil {
		return CareSession{}, err
	}
	if current == status && current != "scheduled" {
		if err := tx.Commit(); err != nil {
			return CareSession{}, err
		}
		return s.GetCareSession(ctx, sessionID)
	}
	if current != "scheduled" {
		return CareSession{}, ErrCareSessionTerminal
	}
	if status == "finalize" || status == "completed" || status == "no_show" {
		now := clock.Now()
		if now.Before(start.Add(time.Duration(duration) * time.Minute)) {
			if status != "completed" {
				return CareSession{}, errCareSessionNotEnded
			}
			if actorID != professionalID || !inSessionWindow(now, start, duration) {
				return CareSession{}, errors.New("hanya profesional sesi yang bisa menyelesaikan sesi setelah check-in dibuka")
			}
		}
		bothAttended := patientAttendance == "attended" && professionalAttendance == "attended"
		switch {
		case status == "finalize":
			status = "no_show"
			if bothAttended {
				status = "completed"
			}
		case status == "completed" && !bothAttended:
			return CareSession{}, errors.New("pasien dan profesional harus mengonfirmasi kehadiran")
		case status == "no_show" && bothAttended:
			return CareSession{}, errors.New("pasien dan profesional sudah mengonfirmasi kehadiran")
		}
	}

	// "attended" hanya MENANDAI kehadiran: status sesi TIDAK berubah dan
	// pendapatan TIDAK diakui di sini. Sesi tetap berjalan sampai durasinya
	// habis, lalu diselesaikan otomatis oleh sweeper (completeAttendedSessions)
	// yang mencatat earnings. Jalur khusus ini berada SEBELUM update generik
	// agar tidak masuk peta `allowed` di bawah.
	if status == "attended" {
		res, err := tx.ExecContext(ctx, `UPDATE care_sessions
			SET attended_marked_at = COALESCE(attended_marked_at, now()), updated_at = now()
			WHERE id = $1`, sessionID)
		if err != nil {
			return CareSession{}, err
		}
		if aff, _ := res.RowsAffected(); aff == 0 {
			return CareSession{}, errors.New("care session not found")
		}
		if err := tx.Commit(); err != nil {
			return CareSession{}, err
		}
		return s.GetCareSession(ctx, sessionID)
	}

	allowed := map[string]bool{
		"scheduled": true, "completed": true, "no_show": true,
		"cancelled_by_professional": true, "cancelled_by_patient": true,
		"expired_unpaid": true,
	}
	if !allowed[status] {
		return CareSession{}, errors.New("status sesi tidak valid")
	}
	setAttended := ""
	switch status {
	case "completed":
		// COALESCE: jangan timpa waktu hadir asli yang sudah dicatat lewat
		// "attended" sebelum sesi diselesaikan.
		setAttended = ", attended_marked_at = COALESCE(attended_marked_at, now())"
	case "no_show":
		setAttended = `, patient_attendance=COALESCE(NULLIF(patient_attendance,''),'absent'),
			professional_attendance=COALESCE(NULLIF(professional_attendance,''),'absent'),
			patient_attendance_marked_at=COALESCE(patient_attendance_marked_at,now()),
			professional_attendance_marked_at=COALESCE(professional_attendance_marked_at,now())`
	}
	setCancelledBy := ""
	args := []any{status, strings.TrimSpace(cancelReason), sessionID}
	if status == "cancelled_by_professional" || status == "cancelled_by_patient" {
		// Hanya tulis cancelled_by bila actorID valid (hindari uuid invalid).
		if strings.TrimSpace(actorID) != "" {
			setCancelledBy = ", cancelled_by = $4"
			args = append(args, strings.TrimSpace(actorID))
		}
	}
	q := `UPDATE care_sessions SET status = $1, cancel_reason = $2, updated_at = now()` + setAttended + setCancelledBy + ` WHERE id = $3`

	// Status dan pencatatan pendapatan HARUS satu transaksi: kalau sesi sudah
	// 'completed' tetapi pendapatan gagal dicatat, profesional kehilangan
	// pendapatannya tanpa jejak. Dengan satu transaksi, keduanya berhasil
	// bersama atau gagal bersama.
	res, err := tx.ExecContext(ctx, q, args...)
	if err != nil {
		return CareSession{}, err
	}
	aff, _ := res.RowsAffected()
	if aff == 0 {
		return CareSession{}, errors.New("care session not found")
	}
	// Pendapatan diakui saat sesi benar-benar selesai (keputusan pemilik
	// produk). 'no_show' tidak diakui karena sesinya tidak pernah berlangsung;
	// bila kelak pemilik produk ingin no-show tetap dibayar, cukup tambahkan
	// status itu di sini. Idempoten: sesi yang sama tidak pernah menghasilkan
	// dua baris earnings.
	if status == "completed" {
		if err := recognizeEarningForSession(ctx, tx, sessionID); err != nil {
			return CareSession{}, err
		}
	}
	if status == "cancelled_by_patient" || status == "cancelled_by_professional" || (status == "no_show" && professionalAttendance != "attended") {
		if err := deactivateCancelledOneTimeLink(ctx, tx, sessionID); err != nil {
			return CareSession{}, err
		}
	}
	if status == "no_show" && patientAttendance == "attended" && professionalAttendance != "attended" {
		if _, err := tx.ExecContext(ctx, `UPDATE care_packages SET status='active',updated_at=now()
			WHERE id=(SELECT package_id FROM care_sessions WHERE id=$1)
			  AND status='completed' AND expires_at>now()`, sessionID); err != nil {
			return CareSession{}, err
		}
	}
	if err := tx.Commit(); err != nil {
		return CareSession{}, err
	}
	updated, err := s.GetCareSession(ctx, sessionID)
	if err != nil {
		return CareSession{}, err
	}
	_ = s.AddAuditLog(ctx, actorID, updated.PatientID, "care_session."+status, "care_session", sessionID,
		map[string]any{"reason": cancelReason, "cancelled_by": strings.TrimSpace(actorID)})
	return updated, nil
}

var ErrCareSessionTerminal = errors.New("sesi sudah berakhir atau dibatalkan")
var errCareSessionNotEnded = errors.New("status sesi baru bisa ditetapkan setelah durasi terjadwal berakhir")

// A cancelled one-time appointment must not leave a permanent care link.
// Other unfinished appointments and purchases retain the relationship.
func deactivateCancelledOneTimeLink(ctx context.Context, tx *sql.Tx, sessionID string) error {
	_, err := tx.ExecContext(ctx, `UPDATE patient_professional_links l SET status='inactive'
		FROM care_sessions cancelled WHERE cancelled.id=$1 AND cancelled.package_id IS NULL
		  AND l.patient_id=cancelled.patient_id AND l.professional_id=cancelled.professional_id AND l.status='active'
		  AND NOT EXISTS (SELECT 1 FROM care_sessions cs WHERE cs.patient_id=l.patient_id AND cs.professional_id=l.professional_id
		    AND cs.status IN ('scheduled','pending_payment'))
		  AND NOT EXISTS (SELECT 1 FROM care_packages cp WHERE cp.patient_id=l.patient_id AND cp.professional_id=l.professional_id
		    AND cp.status IN ('pending_payment','active'))
		  AND NOT EXISTS (SELECT 1 FROM bookings b WHERE b.patient_id=l.patient_id AND b.professional_id=l.professional_id
		    AND (b.status='pending' OR (b.status='paid' AND NOT EXISTS (SELECT 1 FROM care_sessions terminal WHERE terminal.booking_id=b.id
		      AND terminal.status IN ('completed','no_show','cancelled_by_patient','cancelled_by_professional','expired_unpaid')))))`, sessionID)
	return err
}

func lockChatAttendanceSession(ctx context.Context, tx *sql.Tx, msg ChatMessage, sentAt time.Time) (string, string, error) {
	if msg.Kind != "text" && msg.Kind != "file" && msg.Kind != "voice" && msg.Kind != "attachment" {
		return "", "", nil
	}
	role := ""
	switch msg.SenderID {
	case msg.PatientID:
		role = "patient"
	case msg.ProfessionalID:
		role = "professional"
	default:
		return "", "", nil
	}
	var id string
	err := tx.QueryRowContext(ctx, `SELECT cs.id FROM care_sessions cs
		WHERE cs.patient_id=$1 AND cs.professional_id=$2 AND cs.status='scheduled'
		  AND cs.scheduled_at <= $3 AND $3 < cs.scheduled_at + make_interval(mins => cs.duration_minutes)
		  AND `+careSessionPackageValidSQL+`
		ORDER BY cs.scheduled_at DESC, cs.id LIMIT 1 FOR UPDATE OF cs`,
		msg.PatientID, msg.ProfessionalID, sentAt).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", nil
	}
	return id, role, err
}

func applyChatAttendance(ctx context.Context, tx *sql.Tx, sessionID, role string, sentAt time.Time) error {
	legacy := ""
	if role == "professional" {
		legacy = ", attended_marked_at=COALESCE(attended_marked_at,$2)"
	}
	_, err := tx.ExecContext(ctx, `UPDATE care_sessions
		SET `+role+`_attendance='attended', `+role+`_attendance_marked_at=$2, updated_at=$2`+legacy+`
		WHERE id=$1 AND `+role+`_attendance<>'attended'`, sessionID, sentAt)
	return err
}

// MarkCareSessionAttendance records only the authenticated participant's choice.
// Its row lock serializes attendance, terminal completion, cancellation and sweep.
func (s *Store) MarkCareSessionAttendance(ctx context.Context, sessionID, role, actorID, attendance string) (CareSession, error) {
	if (role != "patient" && role != "professional") || (attendance != "attended" && attendance != "absent") {
		return CareSession{}, errors.New("kehadiran tidak valid")
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareSession{}, err
	}
	defer func() { _ = tx.Rollback() }()
	var patient, professional, status, previous string
	var start time.Time
	var duration int
	// role is selected from the allowlist above; it is never request SQL.
	if err := tx.QueryRowContext(ctx, `SELECT patient_id,professional_id,status,scheduled_at,duration_minutes,`+role+`_attendance FROM care_sessions WHERE id=$1 FOR UPDATE`, sessionID).Scan(&patient, &professional, &status, &start, &duration, &previous); err != nil {
		return CareSession{}, err
	}
	if (role == "patient" && actorID != patient) || (role == "professional" && actorID != professional) {
		return CareSession{}, errors.New("anda tidak berhak atas sesi ini")
	}
	if previous == attendance {
		if err := tx.Commit(); err != nil {
			return CareSession{}, err
		}
		return s.GetCareSession(ctx, sessionID)
	}
	if status != "scheduled" {
		return CareSession{}, ErrCareSessionTerminal
	}
	now := clock.Now()
	if !now.Before(start.Add(time.Duration(duration) * time.Minute)) {
		return CareSession{}, ErrCareSessionTerminal
	}
	if now.Before(start.Add(-10 * time.Minute)) {
		return CareSession{}, errors.New("kehadiran baru bisa ditandai sejak 10 menit sebelum sesi")
	}
	if previous != "" {
		return CareSession{}, errors.New("kehadiran sudah dikonfirmasi")
	}
	legacy := ""
	if role == "professional" && attendance == "attended" {
		legacy = ", attended_marked_at=COALESCE(attended_marked_at,now())"
	}
	_, err = tx.ExecContext(ctx, `UPDATE care_sessions SET `+role+`_attendance=$2, `+role+`_attendance_marked_at=now(),updated_at=now()`+legacy+` WHERE id=$1`, sessionID, attendance)
	if err != nil {
		return CareSession{}, err
	}
	if err := tx.Commit(); err != nil {
		return CareSession{}, err
	}
	_ = s.AddAuditLog(ctx, actorID, patient, "care_session."+role+"_"+attendance, "care_session", sessionID, nil)
	return s.GetCareSession(ctx, sessionID)
}

// RescheduleCareSession memindahkan sesi ke jadwal baru (tetap 1 sesi paket).
func (s *Store) RescheduleCareSession(ctx context.Context, sessionID string, newTime time.Time) (CareSession, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareSession{}, err
	}
	defer func() { _ = tx.Rollback() }()
	var current CareSession
	var packageID sql.NullString
	err = tx.QueryRowContext(ctx, `SELECT id, package_id, patient_id, professional_id, session_type,
		scheduled_at, duration_minutes, status, reschedule_count
		FROM care_sessions WHERE id = $1 FOR UPDATE`, sessionID).
		Scan(&current.ID, &packageID, &current.PatientID, &current.ProfessionalID, &current.SessionType,
			&current.ScheduledAt, &current.DurationMinutes, &current.Status, &current.RescheduleCount)
	if errors.Is(err, sql.ErrNoRows) {
		return CareSession{}, errors.New("care session not found")
	}
	if err != nil {
		return CareSession{}, err
	}
	if current.Status != "scheduled" {
		return CareSession{}, errors.New("hanya sesi terjadwal yang bisa di-reschedule")
	}
	if newTime.Before(clock.Now().Add(-time.Minute)) {
		return CareSession{}, errors.New("jadwal baru harus di masa depan")
	}
	if _, err := tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, "care_slot:"+current.ProfessionalID); err != nil {
		return CareSession{}, err
	}
	var clash int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM care_sessions
		WHERE professional_id = $1 AND scheduled_at < $2::timestamptz + make_interval(mins => $4) AND id <> $3
		  AND scheduled_at + make_interval(mins => duration_minutes) > $2
		  AND status IN ('scheduled','pending_payment')`,
		current.ProfessionalID, newTime, sessionID, max(60, current.DurationMinutes)).Scan(&clash); err != nil {
		return CareSession{}, err
	}
	if clash > 0 {
		return CareSession{}, errors.New("slot sudah terisi, pilih jam lain")
	}
	if packageID.Valid {
		// Guard keberadaan paket: reschedule tidak boleh menempel pada paket
		// yang sudah tidak ada. Status & expires_at sengaja TIDAK dibaca —
		// reschedule oleh profesional karena kesalahan profesional boleh
		// melewati tanggal kedaluwarsa, sedangkan reschedule pasien tidak
		// melewati fungsi ini (keputusan otorisasi ada di handler).
		var exists bool
		if err := tx.QueryRowContext(ctx, `SELECT true FROM care_packages WHERE id = $1`, packageID.String).
			Scan(&exists); err != nil {
			return CareSession{}, err
		}
	}
	// reminder_sent_at direset: sesi yang sudah pernah dikirimi pengingat di
	// jadwal lama wajib diingatkan lagi pada jadwal baru. Tanpa reset, sweeper
	// pengingat menganggapnya sudah terkirim dan pasien tidak diingatkan.
	if _, err := tx.ExecContext(ctx, `UPDATE care_sessions
		SET scheduled_at = $1, duration_minutes=GREATEST(duration_minutes,60), status = 'scheduled', reschedule_count = reschedule_count + 1,
		    reminder_sent_at = NULL, attended_marked_at=NULL,
		    patient_attendance='',professional_attendance='',
		    patient_attendance_marked_at=NULL,professional_attendance_marked_at=NULL,updated_at = now()
		WHERE id = $2`, newTime, sessionID); err != nil {
		return CareSession{}, err
	}
	// Booking and session are two views of the same appointment.
	if _, err := tx.ExecContext(ctx, `UPDATE bookings b SET booking_date=$1::date, slot_time=$2::time,
		duration_minutes=GREATEST(cs.duration_minutes,60)
		FROM care_sessions cs WHERE cs.id=$3 AND b.id=cs.booking_id`,
		newTime.In(clock.Location()).Format("2006-01-02"), newTime.In(clock.Location()).Format("15:04:05"), sessionID); err != nil {
		return CareSession{}, err
	}
	if err := tx.Commit(); err != nil {
		return CareSession{}, err
	}
	return s.GetCareSession(ctx, sessionID)
}

// UpdateCareSessionMeeting menyimpan link Meet + ID event Google Calendar
// untuk satu sesi. Dipakai saat link dibuat/di-generate ulang.
func (s *Store) UpdateCareSessionMeeting(ctx context.Context, sessionID, meetingURL, googleEventID string) (CareSession, error) {
	const q = `UPDATE care_sessions
		SET meeting_url = $1, google_event_id = $2, updated_at = now()
		WHERE id = $3`
	res, err := s.db.ExecContext(ctx, q,
		strings.TrimSpace(meetingURL), strings.TrimSpace(googleEventID), sessionID)
	if err != nil {
		return CareSession{}, err
	}
	aff, _ := res.RowsAffected()
	if aff == 0 {
		return CareSession{}, errors.New("care session not found")
	}
	return s.GetCareSession(ctx, sessionID)
}

// ListCareSessionsNeedingMeetLink mengembalikan sesi video yang masih
// berstatus scheduled tetapi belum punya link Google Meet. Termasuk sesi yang
// masih menyimpan link penyedia lama (Jitsi) agar bisa diganti.
func (s *Store) ListCareSessionsNeedingMeetLink(ctx context.Context, limit int) ([]CareSession, error) {
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	const q = `SELECT ` + careSessionColumns + `
		FROM care_sessions cs
		LEFT JOIN users pat ON pat.id = cs.patient_id
		LEFT JOIN users pro ON pro.id = cs.professional_id
		WHERE cs.session_type = 'video'
		  AND cs.status = 'scheduled'
		  AND COALESCE(cs.meeting_url, '') NOT LIKE '%meet.google.com%'
		  AND cs.scheduled_at > now()
		ORDER BY cs.scheduled_at ASC
		LIMIT $1`
	rows, err := s.db.QueryContext(ctx, q, limit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var out []CareSession
	for rows.Next() {
		cs, err := scanCareSession(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, cs)
	}
	return out, rows.Err()
}

// MarkSessionReminderSent menandai pengingat sesi sudah dikirim agar tidak
// terkirim dua kali oleh sweeper.
func (s *Store) MarkSessionReminderSent(ctx context.Context, sessionID string) error {
	_, err := s.db.ExecContext(ctx,
		`UPDATE care_sessions SET reminder_sent_at = now() WHERE id = $1 AND reminder_sent_at IS NULL`,
		sessionID)
	return err
}

// ListSessionsForReminder mengembalikan sesi terjadwal yang akan mulai dalam
// rentang [from, to] dan belum pernah dikirimi pengingat.
func (s *Store) ListSessionsForReminder(ctx context.Context, from, to time.Time) ([]CareSession, error) {
	const q = `SELECT ` + careSessionColumns + `
		FROM care_sessions cs
		LEFT JOIN users pat ON pat.id = cs.patient_id
		LEFT JOIN users pro ON pro.id = cs.professional_id
		WHERE cs.status = 'scheduled'
		  AND cs.reminder_sent_at IS NULL
		  AND cs.scheduled_at >= $1
		  AND cs.scheduled_at <= $2
		ORDER BY cs.scheduled_at ASC
		LIMIT 200`
	rows, err := s.db.QueryContext(ctx, q, from, to)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var out []CareSession
	for rows.Next() {
		cs, err := scanCareSession(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, cs)
	}
	return out, rows.Err()
}

func (cs CareSession) CanWriteNotesAt(now time.Time) bool {
	end := cs.ScheduledAt.Add(time.Duration(cs.DurationMinutes) * time.Minute)
	if cs.Status == "completed" {
		return now.Before(end.Add(24 * time.Hour))
	}
	return cs.Status == "scheduled" && !now.Before(cs.ScheduledAt) && now.Before(end)
}

func (cs CareSession) CanManageNoteResourcesAt(now time.Time) bool {
	return cs.CanWriteNotesAt(now)
}

var ErrSessionNotesClosed = errors.New("batas waktu pengisian catatan sesi berakhir")
var ErrSessionMedicationAccess = errors.New("izin obat sesi tidak tersedia")

// UpdateCareSessionDetail meeting_url / ringkasan sesi / catatan privat.
func (s *Store) UpdateCareSessionDetail(ctx context.Context, sessionID, meetingURL, summary, privateNote string) (CareSession, error) {
	return s.PatchCareSessionDetail(ctx, sessionID, &meetingURL, &summary, &privateNote)
}

// Nil fields are omitted PATCH values; an explicit empty string clears a field.
func (s *Store) PatchCareSessionDetail(ctx context.Context, sessionID string, meetingURL, summary, privateNote *string) (CareSession, error) {
	return patchCareSessionDetail(ctx, s.db, sessionID, meetingURL, summary, privateNote)
}

type sessionDetailWriter interface {
	ExecContext(context.Context, string, ...any) (sql.Result, error)
	QueryRowContext(context.Context, string, ...any) *sql.Row
}

func patchCareSessionDetail(ctx context.Context, db sessionDetailWriter, sessionID string, meetingURL, summary, privateNote *string) (CareSession, error) {
	trim := func(value *string) *string {
		if value == nil {
			return nil
		}
		text := strings.TrimSpace(*value)
		return &text
	}
	const q = `UPDATE care_sessions
		SET meeting_url = COALESCE($1,meeting_url), summary_for_patient = COALESCE($2,summary_for_patient), private_note = COALESCE($3,private_note), updated_at = now()
		WHERE id = $4`
	res, err := db.ExecContext(ctx, q,
		trim(meetingURL), trim(summary), trim(privateNote), sessionID)
	if err != nil {
		return CareSession{}, err
	}
	aff, _ := res.RowsAffected()
	if aff == 0 {
		return CareSession{}, errors.New("care session not found")
	}
	return getCareSession(ctx, db, sessionID, "")
}

func (s *Store) SaveCareSessionNotes(ctx context.Context, sessionID, authorID string, meetingURL, summary, privateNote *string, prescriptionIntent string, rx EPrescription, items []EPrescriptionItem) (CareSession, string, *ChatMessage, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareSession{}, "", nil, err
	}
	defer func() { _ = tx.Rollback() }()
	session, err := getCareSession(ctx, tx, sessionID, " FOR UPDATE OF cs")
	if err != nil {
		return CareSession{}, "", nil, err
	}
	if session.ProfessionalID != authorID {
		return CareSession{}, "", nil, sql.ErrNoRows
	}
	var medicationSaveID, noteFingerprint string
	if len(items) > 0 {
		payload, _ := json.Marshal([]*string{meetingURL, summary, privateNote})
		noteFingerprint = fmt.Sprintf("%x", sha256.Sum256(payload))
		var seen bool
		err := tx.QueryRowContext(ctx, `SELECT id, COALESCE((metadata->'note_payloads') ? $3::text, false)
			FROM audit_logs WHERE actor_id=$2 AND action='session_note.prescription_saved'
			  AND metadata->>'intent'=$1 LIMIT 1`, prescriptionIntent, authorID, noteFingerprint).Scan(&medicationSaveID, &seen)
		if err == nil && seen {
			return session, "", nil, nil
		}
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return CareSession{}, "", nil, err
		}
	}
	if !session.CanWriteNotesAt(clock.Now()) {
		return CareSession{}, "", nil, ErrSessionNotesClosed
	}
	var rxID string
	if len(items) > 0 && medicationSaveID == "" {
		var specialization, verification string
		if err := tx.QueryRowContext(ctx, `SELECT specialization, verification_status FROM professional_credentials WHERE user_id=$1 FOR SHARE`, authorID).Scan(&specialization, &verification); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return CareSession{}, "", nil, ErrSessionMedicationAccess
			}
			return CareSession{}, "", nil, err
		}
		specialization = strings.ToUpper(specialization)
		psychiatrist := strings.Contains(specialization, "KJ") ||
			strings.Contains(specialization, "PSIKIATER") || strings.Contains(specialization, "PSIKIATRI")
		if verification != "VERIFIED" || !psychiatrist {
			return CareSession{}, "", nil, ErrSessionMedicationAccess
		}
		var allowed bool
		if err := tx.QueryRowContext(ctx, `SELECT share_medications FROM patient_data_consents WHERE patient_id=$1 AND professional_id=$2 FOR SHARE`, session.PatientID, authorID).Scan(&allowed); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return CareSession{}, "", nil, ErrSessionMedicationAccess
			}
			return CareSession{}, "", nil, err
		}
		if !allowed {
			return CareSession{}, "", nil, ErrSessionMedicationAccess
		}
		rx.ProfessionalID, rx.PatientID = session.ProfessionalID, session.PatientID
		var additions []EPrescriptionItem
		seen := make(map[string]bool)
		for _, item := range items {
			if item.MedicationID == nil {
				additions = append(additions, item)
				continue
			}
			id := *item.MedicationID
			if item.ID != "" || !ValidClinicalClientID(id) || seen[id] {
				return CareSession{}, "", nil, ErrPrescriptionConflict
			}
			seen[id] = true
			reminder, meal := prescriptionMedicationRoutine(item.Schedule, "")
			if len(item.Schedule) == 0 || string(item.Schedule) == "{}" {
				err := tx.QueryRowContext(ctx, `SELECT reminder_time, relation_to_meal FROM medications
					WHERE id=$1 AND patient_id=$2 AND active AND lower(trim(source)) IN ('profesional', 'prescription')
					FOR UPDATE`, id, session.PatientID).Scan(&reminder, &meal)
				if errors.Is(err, sql.ErrNoRows) {
					return CareSession{}, "", nil, ErrMedicationNotFound
				}
				if err != nil {
					return CareSession{}, "", nil, err
				}
			}
			_, err := updateMedication(ctx, tx, session.PatientID, id, Medication{
				Name: item.Name, Dosage: item.Dosage, Form: item.Form, ReminderTime: reminder,
				RelationToMeal: meal, CurrentStock: item.CurrentStock, AlertBelow: item.AlertBelow,
				Schedule: item.Schedule, KeepStock: item.KeepStock,
			}, true)
			if err != nil {
				return CareSession{}, "", nil, err
			}
		}
		entityType, entityID := "care_sessions", sessionID
		if len(additions) > 0 {
			saved, err := saveEPrescriptionTx(ctx, tx, rx, additions, false)
			if err != nil {
				return CareSession{}, "", nil, err
			}
			rxID = saved.ID
			entityType, entityID = "e_prescriptions", rxID
		} else {
			rxID = sessionID
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO audit_logs(actor_id,patient_id,action,entity_type,entity_id,metadata)
			VALUES($1,$2,'session_note.prescription_saved',$3,$4,
				jsonb_build_object('intent',$5::text,'note_payloads',jsonb_build_array($6::text)))`,
			authorID, session.PatientID, entityType, entityID, prescriptionIntent, noteFingerprint); err != nil {
			return CareSession{}, "", nil, err
		}
	} else if medicationSaveID != "" {
		// Preserve edits made after a lost response without reissuing medicine.
		if _, err := tx.ExecContext(ctx, `UPDATE audit_logs
			SET metadata=jsonb_set(metadata,'{note_payloads}',
				COALESCE(metadata->'note_payloads','[]'::jsonb) || jsonb_build_array($2::text))
			WHERE id=$1`, medicationSaveID, noteFingerprint); err != nil {
			return CareSession{}, "", nil, err
		}
	}
	updated := session
	changed := func(value *string, previous string) bool {
		return value != nil && strings.TrimSpace(*value) != previous
	}
	if changed(meetingURL, session.MeetingURL) || changed(summary, session.SummaryForPatient) || changed(privateNote, session.PrivateNote) {
		updated, err = patchCareSessionDetail(ctx, tx, sessionID, meetingURL, summary, privateNote)
		if err != nil {
			return CareSession{}, "", nil, err
		}
	}
	var message *ChatMessage
	if changed(summary, session.SummaryForPatient) && updated.SummaryForPatient != "" {
		message, err = insertCareSessionNoteMessage(ctx, tx, updated)
		if err != nil {
			return CareSession{}, "", nil, err
		}
	}
	if err := tx.Commit(); err != nil {
		return CareSession{}, "", nil, err
	}
	return updated, rxID, message, nil
}

func insertCareSessionNoteMessage(ctx context.Context, tx *sql.Tx, session CareSession) (*ChatMessage, error) {
	metadata, err := json.Marshal(map[string]any{
		"session_id": session.ID, "published_note": true,
	})
	if err != nil {
		return nil, err
	}
	message := &ChatMessage{
		ID:        ClinicalRetryID("session_note_summary", session.ProfessionalID, session.ID),
		PatientID: session.PatientID, ProfessionalID: session.ProfessionalID,
		SenderID: session.ProfessionalID, SenderName: session.ProfessionalName,
		Text: "Catatan Sesi Konseling", Kind: "session_summary", Metadata: metadata,
	}
	// The reference is durable; later edits are fetched from the session.
	err = tx.QueryRowContext(ctx, `INSERT INTO chat_messages
		(id, patient_id, professional_id, sender_id, sender_name, text, kind, attachment_meta, created_at)
		VALUES ($1,$2,$3,$3,$4,$5,$6,$7::jsonb,$8)
		ON CONFLICT (id) DO NOTHING
		RETURNING created_at`,
		message.ID, message.PatientID, message.ProfessionalID, message.SenderName, message.Text,
		message.Kind, string(metadata), clock.Now()).Scan(&message.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	message.CreatedAt = message.CreatedAt.In(clock.Location())
	return message, nil
}

// ============================================================
// Availability: jadwal mingguan (sudah ada) + hari libur + harga.
// ============================================================

type ProfessionalTimeOff struct {
	ID             string    `json:"id"`
	ProfessionalID string    `json:"professional_id"`
	OffDate        string    `json:"off_date"`
	Reason         string    `json:"reason"`
	CreatedAt      time.Time `json:"created_at"`
}

type ProfessionalPricing struct {
	ProfessionalID     string `json:"professional_id"`
	QuickChatPrice     int64  `json:"quick_chat_price"`
	QuickVideoPrice    int64  `json:"quick_video_price"`
	PackagePrice       int64  `json:"package_price"`
	PatientCapacity    *int   `json:"patient_capacity"`
	PatientCapacitySet bool   `json:"-"`
	KeepExistingPrices bool   `json:"-"`
}

func (s *Store) ListTimeOff(ctx context.Context, professionalID string, from, to string) ([]ProfessionalTimeOff, error) {
	q := `SELECT id, professional_id, off_date::text, COALESCE(reason,''), created_at
		FROM professional_time_off WHERE professional_id = $1`
	args := []any{professionalID}
	if from != "" {
		q += ` AND off_date >= $2::date`
		args = append(args, from)
		if to != "" {
			q += ` AND off_date <= $3::date`
			args = append(args, to)
		}
	} else if to != "" {
		q += ` AND off_date <= $2::date`
		args = append(args, to)
	}
	q += ` ORDER BY off_date`
	rows, err := s.db.QueryContext(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	out := make([]ProfessionalTimeOff, 0)
	for rows.Next() {
		var t ProfessionalTimeOff
		if err := rows.Scan(&t.ID, &t.ProfessionalID, &t.OffDate, &t.Reason, &t.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

func (s *Store) AddTimeOff(ctx context.Context, professionalID, offDate, reason string) (ProfessionalTimeOff, error) {
	if _, err := time.ParseInLocation("2006-01-02", strings.TrimSpace(offDate), clock.Location()); err != nil {
		return ProfessionalTimeOff{}, errors.New("off_date harus format YYYY-MM-DD")
	}
	var t ProfessionalTimeOff
	err := s.db.QueryRowContext(ctx, `INSERT INTO professional_time_off (professional_id, off_date, reason)
		VALUES ($1, $2::date, $3)
		ON CONFLICT (professional_id, off_date) DO UPDATE SET reason = EXCLUDED.reason
		RETURNING id, professional_id, off_date::text, reason, created_at`,
		professionalID, strings.TrimSpace(offDate), strings.TrimSpace(reason)).
		Scan(&t.ID, &t.ProfessionalID, &t.OffDate, &t.Reason, &t.CreatedAt)
	if err != nil {
		return ProfessionalTimeOff{}, err
	}
	return t, nil
}

func (s *Store) DeleteTimeOff(ctx context.Context, professionalID, timeOffID string) error {
	res, err := s.db.ExecContext(ctx, `DELETE FROM professional_time_off
		WHERE id = $1 AND professional_id = $2`, timeOffID, professionalID)
	if err != nil {
		return err
	}
	aff, _ := res.RowsAffected()
	if aff == 0 {
		return errors.New("time off not found")
	}
	return nil
}

const legacyServicePrices = `
	MAX(price) FILTER (WHERE package_sessions = 1 AND label ILIKE '%chat%') AS quick_chat_price,
	MAX(price) FILTER (WHERE package_sessions = 1 AND label ILIKE '%video%') AS quick_video_price,
	MAX(price) FILTER (WHERE package_sessions >= 4) AS package_price`

func (s *Store) GetProfessionalPricing(ctx context.Context, professionalID string) (ProfessionalPricing, error) {
	var p ProfessionalPricing
	err := s.db.QueryRowContext(ctx, `SELECT professional_id, quick_chat_price, quick_video_price, package_price, patient_capacity
		FROM professional_pricing WHERE professional_id = $1`, professionalID).
		Scan(&p.ProfessionalID, &p.QuickChatPrice, &p.QuickVideoPrice, &p.PackagePrice, &p.PatientCapacity)
	if errors.Is(err, sql.ErrNoRows) {
		// Fallback dari service_packages lama agar harga tetap tampil.
		var chat, video, pkg sql.NullInt64
		_ = s.db.QueryRowContext(ctx, `SELECT`+legacyServicePrices+
			` FROM service_packages WHERE professional_id = $1 AND is_active`,
			professionalID).Scan(&chat, &video, &pkg)
		capacity := effectivePackagePatientCapacity(nil)
		p = ProfessionalPricing{ProfessionalID: professionalID, PatientCapacity: &capacity}
		if chat.Valid {
			p.QuickChatPrice = chat.Int64
		}
		if video.Valid {
			p.QuickVideoPrice = video.Int64
		}
		if pkg.Valid {
			p.PackagePrice = pkg.Int64
		}
		return p, nil
	}
	if err == nil && p.PatientCapacity == nil {
		capacity := effectivePackagePatientCapacity(nil)
		p.PatientCapacity = &capacity
	}
	return p, err
}

func (s *Store) UpsertProfessionalPricing(ctx context.Context, p ProfessionalPricing) (ProfessionalPricing, error) {
	if p.PatientCapacitySet && p.PatientCapacity == nil {
		capacity := effectivePackagePatientCapacity(nil)
		p.PatientCapacity = &capacity
	}
	if p.QuickChatPrice < 0 || p.QuickVideoPrice < 0 || p.PackagePrice < 0 {
		return ProfessionalPricing{}, errors.New("harga tidak boleh negatif")
	}
	if p.PatientCapacitySet && p.PatientCapacity != nil && (*p.PatientCapacity < 0 || *p.PatientCapacity > 2147483647) {
		return ProfessionalPricing{}, errors.New("kapasitas pasien harus antara 0 dan 2147483647")
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return ProfessionalPricing{}, err
	}
	defer func() { _ = tx.Rollback() }()
	if p.PatientCapacitySet {
		if err := lockPackageCapacity(ctx, tx, p.ProfessionalID); err != nil {
			return ProfessionalPricing{}, err
		}
	}
	const q = `INSERT INTO professional_pricing
        (professional_id, quick_chat_price, quick_video_price, package_price, patient_capacity, updated_at)
        VALUES ($1, $2, $3, $4, CASE WHEN $6 THEN $5::integer ELSE NULL END, $8)
        ON CONFLICT (professional_id) DO UPDATE SET
            quick_chat_price = CASE WHEN $7 THEN professional_pricing.quick_chat_price ELSE EXCLUDED.quick_chat_price END,
            quick_video_price = CASE WHEN $7 THEN professional_pricing.quick_video_price ELSE EXCLUDED.quick_video_price END,
            package_price = CASE WHEN $7 THEN professional_pricing.package_price ELSE EXCLUDED.package_price END,
            patient_capacity = CASE WHEN $6 THEN EXCLUDED.patient_capacity ELSE professional_pricing.patient_capacity END,
            updated_at = EXCLUDED.updated_at
        RETURNING professional_id, quick_chat_price, quick_video_price, package_price, patient_capacity`
	var out ProfessionalPricing
	err = tx.QueryRowContext(ctx, q, p.ProfessionalID, p.QuickChatPrice, p.QuickVideoPrice, p.PackagePrice,
		p.PatientCapacity, p.PatientCapacitySet, p.KeepExistingPrices, clock.Now()).
		Scan(&out.ProfessionalID, &out.QuickChatPrice, &out.QuickVideoPrice, &out.PackagePrice, &out.PatientCapacity)
	if err != nil {
		return ProfessionalPricing{}, err
	}
	if err := tx.Commit(); err != nil {
		return ProfessionalPricing{}, err
	}
	if out.PatientCapacity == nil {
		capacity := effectivePackagePatientCapacity(nil)
		out.PatientCapacity = &capacity
	}
	return out, nil
}

// IsSlotBooked true bila slot jam sudah ditempati sesi aktif.
func (s *Store) IsSlotBooked(ctx context.Context, professionalID string, at time.Time, durations ...int) (bool, error) {
	duration := 60
	if len(durations) > 0 {
		duration = max(60, durations[0])
	}
	return s.IsSlotBookedExcluding(ctx, professionalID, at, duration, "")
}

// IsSlotBookedExcluding permits a move within the appointment's own old interval.
func (s *Store) IsSlotBookedExcluding(ctx context.Context, professionalID string, at time.Time, duration int, excludeSessionID string) (bool, error) {
	var n int
	err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM care_sessions
  WHERE professional_id=$1 AND scheduled_at<$2::timestamptz+make_interval(mins=>$3)
  AND scheduled_at+make_interval(mins=>duration_minutes)>$2
  AND id::text<>$4 AND status IN ('scheduled','pending_payment')`, professionalID, at, max(60, duration), excludeSessionID).Scan(&n)
	return n > 0, err
}

// CountBookedSessions jumlah sesi aktif profesional pada daftar waktu (sekali query).
// Kunci map = unix detik (bebas zona) agar pembanding dengan slot di handler
// tetap cocok tanpa menormalkan ke UTC.
func (s *Store) CountBookedSessions(ctx context.Context, professionalID string, times []time.Time, durations ...int) (map[string]bool, error) {
	out := map[string]bool{}
	if len(times) == 0 {
		return out, nil
	}
	ends := make([]time.Time, len(times))
	for i, at := range times {
		duration := 60
		if i < len(durations) {
			duration = max(60, durations[i])
		}
		ends[i] = at.Add(time.Duration(duration) * time.Minute)
	}
	rows, err := s.db.QueryContext(ctx, `SELECT candidate.start_at FROM unnest($2::timestamptz[], $3::timestamptz[]) candidate(start_at,end_at)
		WHERE EXISTS (SELECT 1 FROM care_sessions
		WHERE professional_id = $1 AND scheduled_at < candidate.end_at
		  AND scheduled_at + make_interval(mins => duration_minutes) > candidate.start_at
		  AND status IN ('scheduled','pending_payment'))`, professionalID, timesToArray(times), timesToArray(ends))
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var t time.Time
		if err := rows.Scan(&t); err != nil {
			return nil, err
		}
		out[strconv.FormatInt(t.Unix(), 10)] = true
	}
	return out, rows.Err()
}

func timesToArray(times []time.Time) string {
	parts := make([]string, 0, len(times))
	for _, t := range times {
		parts = append(parts, `"`+t.Format(time.RFC3339)+`"`)
	}
	return "{" + strings.Join(parts, ",") + "}"
}

// ============================================================
// Chat permission: teks hanya saat sesi berjalan; share data
// butuh paket aktif; profesional tidak wajib membalas di luar sesi.
// ============================================================

type ChatAccess struct {
	CanSendText   bool       `json:"can_send_text"`
	CanShare      bool       `json:"can_share"`
	InSession     bool       `json:"in_session"`
	Reason        string     `json:"reason,omitempty"`
	NextSession   *time.Time `json:"next_session_at,omitempty"`
	ActivePackage bool       `json:"has_active_package"`
	// SessionID = id sesi yang membuat InSession true (kosong bila tidak ada
	// sesi aktif). Dipakai untuk kunci/kolaps notifikasi chat push.
	SessionID     string     `json:"session_id,omitempty"`
	SessionEndsAt *time.Time `json:"session_ends_at,omitempty"`
}

// careSessionPackageValidSQL excludes schedules whose package has expired.
const careSessionPackageValidSQL = `(cs.package_id IS NULL OR EXISTS (
    SELECT 1 FROM care_packages original
    JOIN care_packages usable ON usable.id = COALESCE(original.merged_into, original.id)
    WHERE original.id = cs.package_id
      AND usable.patient_id = cs.patient_id AND usable.professional_id = cs.professional_id
      AND usable.status = 'active' AND usable.expires_at > $3
))`

// These predicates share the same pair alias and clock parameter.
const activeCarePackageSQL = `EXISTS (SELECT 1 FROM care_packages cp
    WHERE cp.patient_id = l.patient_id AND cp.professional_id = l.professional_id
    AND cp.status = 'active' AND cp.expires_at > $3)`

const openCareSessionSQL = `SELECT 1 FROM care_sessions cs
    WHERE cs.patient_id = l.patient_id AND cs.professional_id = l.professional_id
    AND cs.status = 'scheduled'
    AND cs.scheduled_at + make_interval(mins => cs.duration_minutes) > $3
    AND ` + careSessionPackageValidSQL

const activeCareAccessSQL = `(` + activeCarePackageSQL + ` OR EXISTS (` +
	openCareSessionSQL + ` AND cs.scheduled_at <= $3))`

// sessionWindow sesi dianggap "berjalan" dari 10 menit sebelum mulai sampai
// TEPAT durasi sesi berakhir (start + duration_minutes) — tanpa kelonggaran
// tambahan, karena chat/Meet harus tertutup begitu waktu sesi habis.
func inSessionWindow(now, start time.Time, durationMinutes int) bool {
	if durationMinutes <= 0 {
		durationMinutes = 60
	}
	return !now.Before(start.Add(-10*time.Minute)) &&
		now.Before(start.Add(time.Duration(durationMinutes)*time.Minute))
}

func (s *Store) ChatAccessFor(ctx context.Context, patientID, professionalID, senderRole string) (ChatAccess, error) {
	now := clock.Now()
	out := ChatAccess{}
	// Paket aktif?
	_, hasPkg, err := s.ActivePackageBetween(ctx, patientID, professionalID)
	if err != nil {
		return ChatAccess{}, err
	}
	out.ActivePackage = hasPkg
	// Sesi terjadwal terdekat (mundur/maju) untuk jendela chat.
	var id string
	var start time.Time
	var duration int
	var status string
	err = s.db.QueryRowContext(ctx, `SELECT id, scheduled_at, duration_minutes, status
		FROM care_sessions cs
		WHERE cs.patient_id = $1 AND cs.professional_id = $2
		  AND cs.status = 'scheduled'
		  AND cs.scheduled_at + make_interval(mins => cs.duration_minutes) > $3
		  AND `+careSessionPackageValidSQL+`
		ORDER BY CASE WHEN scheduled_at - interval '10 minutes' <= $3 THEN 0 ELSE 1 END,
		  scheduled_at ASC
		LIMIT 1`, patientID, professionalID, now).Scan(&id, &start, &duration, &status)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return ChatAccess{}, err
	}
	if err == nil {
		// Kueri hanya memilih sesi scheduled; status terminal menutup chat.
		if inSessionWindow(now, start, duration) {
			out.InSession = true
			// Simpan id sesi aktif agar chat push bisa memakai session_id yang
			// tepat (kunci kolaps notifikasi). Tidak mengubah jendela waktu.
			out.SessionID = id
			end := start.Add(time.Duration(duration) * time.Minute)
			out.SessionEndsAt = &end
		}
		if start.After(now) {
			out.NextSession = &start
		}
	}
	if out.InSession {
		out.CanSendText = true
		out.CanShare = senderRole != "patient" || hasPkg || !now.Before(start)
		return out, nil
	}
	// Opening package chat before check-in does not activate clinical actions.
	if hasPkg {
		err = s.db.QueryRowContext(ctx, `SELECT EXISTS (
			SELECT 1 FROM care_sessions cs
			JOIN care_packages original ON original.id = cs.package_id
			JOIN care_packages usable ON usable.id = COALESCE(original.merged_into, original.id)
			WHERE cs.patient_id = $1 AND cs.professional_id = $2
			  AND cs.status = 'scheduled' AND cs.session_type = 'chat'
			  AND cs.scheduled_at > $3
			  AND usable.patient_id = $1 AND usable.professional_id = $2
			  AND usable.status = 'active' AND usable.starts_at <= $3 AND usable.expires_at > $3
		)`, patientID, professionalID, now).Scan(&out.CanSendText)
		if err != nil {
			return ChatAccess{}, err
		}
		if out.CanSendText {
			out.CanShare = senderRole == "patient"
			return out, nil
		}
	}
	// Di luar sesi: pasien dengan paket aktif boleh share data, TANPA teks.
	if senderRole == "patient" && hasPkg {
		out.CanShare = true
		out.Reason = "Di luar sesi: kamu bisa mengirim data (diary, goals, worksheet). " +
			"Chat teks aktif saat sesi berjalan; profesional membahasnya saat sesi."
		return out, nil
	}
	out.Reason = chatAccessReason(senderRole, out.NextSession)
	return out, nil
}

// PatientDataAccessActive is narrower than chat's ten-minute early join window:
// saved consent preferences become effective only during the scheduled duration.
func (s *Store) PatientDataAccessActive(ctx context.Context, patientID, professionalID string) (bool, error) {
	var active bool
	err := s.db.QueryRowContext(ctx, `SELECT `+activeCareAccessSQL+`
		FROM (SELECT $1::uuid AS patient_id, $2::uuid AS professional_id) l`,
		patientID, professionalID, clock.Now()).Scan(&active)
	return active, err
}

// chatAccessReason menyusun teks alasan (role-aware) saat chat teks tidak
// aktif. Murni (tanpa DB) agar bisa diuji. `next` = waktu sesi berikutnya bila
// ada. Profesional tidak pernah melihat istilah "Di luar sesi" atau "kamu bisa
// mengirim data" — itu copy sisi pasien.
func chatAccessReason(role string, next *time.Time) string {
	if role == "professional" {
		if next != nil {
			return "Chat teks aktif saat sesi berjalan. Sesi berikutnya dengan pasien ini: " +
				next.In(locationWIB).Format("02 Jan 2006 15:04") + "."
		}
		return "Belum ada sesi terjadwal dengan pasien ini."
	}
	if next != nil {
		return "Chat teks aktif saat sesi berjalan. Sesi berikutnya: " +
			next.In(locationWIB).Format("02 Jan 2006 15:04") + "."
	}
	return "Belum ada sesi terjadwal dengan profesional ini."
}

// PairRelation true bila dua user pernah punya relasi (link / sesi / paket).
func (s *Store) PairRelation(ctx context.Context, patientID, professionalID string) (bool, error) {
	var n int
	err := s.db.QueryRowContext(ctx, `SELECT (
		(SELECT COUNT(*) FROM patient_professional_links
		  WHERE patient_id = $1 AND professional_id = $2 AND status = 'active') +
		(SELECT COUNT(*) FROM care_sessions
		  WHERE patient_id = $1 AND professional_id = $2
		    AND status IN ('pending_payment','scheduled','completed','no_show')) +
		(SELECT COUNT(*) FROM care_packages
		  WHERE patient_id = $1 AND professional_id = $2
		    AND status IN ('pending_payment','active','expired','completed','merged','cancelled')) +
		(SELECT COUNT(*) FROM chat_messages
		  WHERE patient_id = $1 AND professional_id = $2 AND deleted_at IS NULL)
	)`, patientID, professionalID).Scan(&n)
	return n > 0, err
}

// careTablesReady false bila migrasi 012 belum diterapkan (mis. DB lama);
// sweeper dilewati agar log tidak berisik.
func (s *Store) careTablesReady(ctx context.Context) bool {
	var n int
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*) FROM information_schema.tables
		WHERE table_schema = 'public'
		  AND table_name IN ('care_packages','care_sessions','professional_pricing','professional_time_off')`).Scan(&n); err != nil {
		return false
	}
	return n == 4
}

// Finalization rechecks the deadline and attendance under the session lock.
// ownerFilter is a static SQL fragment supplied by the session feed.
func (s *Store) finalizeEndedCareSessions(ctx context.Context, ownerFilter string, args ...any) (int64, error) {
	query := `SELECT id FROM care_sessions WHERE status='scheduled'
		AND scheduled_at + make_interval(mins => duration_minutes) <= $1` + ownerFilter + `
		ORDER BY scheduled_at ASC`
	if ownerFilter == "" {
		query += " LIMIT 200"
	}
	rows, err := s.db.QueryContext(ctx, query, append([]any{clock.Now()}, args...)...)
	if err != nil {
		return 0, err
	}
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			_ = rows.Close()
			return 0, err
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return 0, err
	}
	_ = rows.Close()

	var done int64
	for _, id := range ids {
		if _, err := s.UpdateCareSessionStatus(ctx, id, "finalize", "", ""); err != nil {
			if errors.Is(err, ErrCareSessionTerminal) || errors.Is(err, errCareSessionNotEnded) || errors.Is(err, sql.ErrNoRows) {
				continue
			}
			return done, err
		}
		done++
	}
	return done, nil
}

// Sweeper: kedaluwarsakan paket, hanguskan pending_payment, auto-complete sesi lama.
func (s *Store) SweepCareState(ctx context.Context) (expiredPackages int64, expiredSessions int64, completedSessions int64, err error) {
	if !s.careTablesReady(ctx) {
		return 0, 0, 0, nil
	}
	autoCompleted, autoErr := s.finalizeEndedCareSessions(ctx, "")
	if autoErr != nil {
		err = autoErr
		return
	}
	completedSessions = autoCompleted
	if res, e := s.db.ExecContext(ctx, `UPDATE care_packages
		SET status = 'expired', updated_at = now()
		WHERE status = 'active' AND expires_at <= now()`); e == nil {
		expiredPackages, _ = res.RowsAffected()
	} else {
		err = e
		return
	}
	if res, e := s.db.ExecContext(ctx, `UPDATE care_sessions
		SET status = 'expired_unpaid', updated_at = now()
		WHERE status = 'pending_payment' AND created_at <= now() - interval '30 minutes'`); e == nil {
		expiredSessions, _ = res.RowsAffected()
	} else {
		err = e
		return
	}
	// Tandai paket yang kuotanya sudah habis & tak ada jadwal lagi.
	_, err = s.db.ExecContext(ctx, `UPDATE care_packages cp
		SET status = 'completed', updated_at = now()
		WHERE cp.status = 'active'
		  AND (SELECT COUNT(*) FROM care_sessions cs
		        WHERE cs.package_id = cp.id AND `+careSessionUsesQuotaSQL+`) >= cp.total_sessions
		  AND NOT EXISTS (SELECT 1 FROM care_sessions cs2
		        WHERE cs2.package_id = cp.id AND cs2.status = 'scheduled')`)
	return
}

const careSessionUsesQuotaSQL = `((cs.status IN ('scheduled','completed','no_show')
	AND NOT (cs.status='no_show' AND cs.patient_attendance='attended' AND cs.professional_attendance='absent'))
	OR (cs.status='cancelled_by_patient' AND EXISTS (
		SELECT 1 FROM care_refunds forfeited WHERE forfeited.idempotency_key='` + forfeitedCreditPrefix + `' || cs.id::text
	)))`

// ============================================================
// LEDGER REFUND/KREDIT (care_refunds) + IDEMPOTENSI WEBHOOK
// (payment_events). Dipakai pembatalan profesional (kredit) dan
// permintaan refund uang pasien. Semua operasi idempoten.
// ============================================================

// CareRefund satu baris ledger refund/kredit.
type CareRefund struct {
	ID             string    `json:"id"`
	PackageID      string    `json:"package_id,omitempty"`
	SessionID      string    `json:"session_id,omitempty"`
	PatientID      string    `json:"patient_id"`
	ProfessionalID string    `json:"professional_id"`
	Amount         int64     `json:"amount"`
	Kind           string    `json:"kind"`
	Status         string    `json:"status"`
	Reason         string    `json:"reason"`
	IdempotencyKey string    `json:"idempotency_key"`
	ExternalID     string    `json:"external_id,omitempty"`
	CreatedBy      string    `json:"created_by,omitempty"`
	CreatedAt      time.Time `json:"created_at"`
	UpdatedAt      time.Time `json:"updated_at"`
}

// RefundFilter filter opsional untuk ListRefunds.
type RefundFilter struct {
	PatientID string
	PackageID string
}

const careRefundColumns = `id, COALESCE(package_id::text, ''), COALESCE(session_id::text, ''),
	patient_id, professional_id, amount, kind, status, reason, idempotency_key,
	external_id, COALESCE(created_by::text, ''), created_at, updated_at`

func scanCareRefund(row interface {
	Scan(dest ...any) error
}) (CareRefund, error) {
	var r CareRefund
	err := row.Scan(&r.ID, &r.PackageID, &r.SessionID, &r.PatientID, &r.ProfessionalID,
		&r.Amount, &r.Kind, &r.Status, &r.Reason, &r.IdempotencyKey,
		&r.ExternalID, &r.CreatedBy, &r.CreatedAt, &r.UpdatedAt)
	if err != nil {
		return CareRefund{}, err
	}
	return r, nil
}

// RecordRefund mencatat satu baris ledger refund/kredit secara idempoten.
// Bila idempotency_key sudah ada (retry / double-click), baris yang ada
// dikembalikan tanpa menambah baris baru (aman untuk akumulasi paket).
// Untuk kind='refund' dengan package_id valid, care_packages.refunded_amount
// ditambah HANYA saat baris baru benar-benar disisipkan.
func (s *Store) RecordRefund(ctx context.Context, refund CareRefund) (CareRefund, error) {
	refund.Kind = strings.ToLower(strings.TrimSpace(refund.Kind))
	if refund.Kind != "credit" && refund.Kind != "refund" {
		return CareRefund{}, errors.New("kind refund harus credit atau refund")
	}
	if strings.TrimSpace(refund.IdempotencyKey) == "" {
		return CareRefund{}, errors.New("idempotency_key wajib diisi")
	}
	if strings.TrimSpace(refund.PatientID) == "" || strings.TrimSpace(refund.ProfessionalID) == "" {
		return CareRefund{}, errors.New("patient_id dan professional_id wajib diisi")
	}
	if refund.Status == "" {
		if refund.Kind == "refund" {
			refund.Status = "processing"
		} else {
			refund.Status = "recorded"
		}
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return CareRefund{}, err
	}
	defer func() { _ = tx.Rollback() }()

	var packageID, sessionID, createdBy any
	if strings.TrimSpace(refund.PackageID) != "" {
		packageID = refund.PackageID
	}
	if strings.TrimSpace(refund.SessionID) != "" {
		sessionID = refund.SessionID
	}
	if strings.TrimSpace(refund.CreatedBy) != "" {
		createdBy = refund.CreatedBy
	}
	const ins = `INSERT INTO care_refunds
		(package_id, session_id, patient_id, professional_id, amount, kind, status,
		 reason, idempotency_key, external_id, created_by)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
		ON CONFLICT (idempotency_key) DO NOTHING
		RETURNING ` + careRefundColumns
	row := tx.QueryRowContext(ctx, ins, packageID, sessionID, refund.PatientID, refund.ProfessionalID,
		refund.Amount, refund.Kind, refund.Status, strings.TrimSpace(refund.Reason),
		refund.IdempotencyKey, strings.TrimSpace(refund.ExternalID), createdBy)
	inserted, err := scanCareRefund(row)
	if errors.Is(err, sql.ErrNoRows) {
		// Konflik idempotensi: kembalikan baris yang sudah ada.
		existing, serr := scanCareRefund(tx.QueryRowContext(ctx,
			`SELECT `+careRefundColumns+` FROM care_refunds WHERE idempotency_key = $1`,
			refund.IdempotencyKey))
		if serr != nil {
			return CareRefund{}, serr
		}
		if cerr := tx.Commit(); cerr != nil {
			return CareRefund{}, cerr
		}
		return existing, nil
	}
	if err != nil {
		return CareRefund{}, err
	}
	// Akumulasi refund uang pada paket hanya saat baris baru disisipkan.
	if refund.Kind == "refund" && refund.PackageID != "" {
		if _, err := tx.ExecContext(ctx, `UPDATE care_packages
			SET refunded_amount = refunded_amount + $1, updated_at = now()
			WHERE id = $2`, refund.Amount, refund.PackageID); err != nil {
			return CareRefund{}, err
		}
	}
	if err := tx.Commit(); err != nil {
		return CareRefund{}, err
	}
	_ = s.AddAuditLog(ctx, refund.CreatedBy, refund.PatientID, "care_refund."+refund.Kind,
		"care_refund", inserted.ID, map[string]any{"amount": refund.Amount, "session_id": refund.SessionID})
	return inserted, nil
}

// ListRefunds mengembalikan riwayat refund/kredit sesuai peran pemanggil:
// pasien -> patient_id=self; profesional -> professional_id=self; admin -> semua.
func (s *Store) ListRefunds(ctx context.Context, userID, role string, filter RefundFilter) ([]CareRefund, error) {
	var where []string
	var args []any
	ph := func(v any) string {
		args = append(args, v)
		return fmt.Sprintf("$%d", len(args))
	}
	switch strings.ToLower(strings.TrimSpace(role)) {
	case "professional":
		where = append(where, "professional_id = "+ph(userID))
	case "admin":
		// admin: tanpa filter dasar (semua baris).
	default:
		where = append(where, "patient_id = "+ph(userID))
	}
	if strings.TrimSpace(filter.PatientID) != "" {
		where = append(where, "patient_id = "+ph(strings.TrimSpace(filter.PatientID)))
	}
	if strings.TrimSpace(filter.PackageID) != "" {
		where = append(where, "package_id = "+ph(strings.TrimSpace(filter.PackageID)))
	}
	q := `SELECT ` + careRefundColumns + ` FROM care_refunds`
	if len(where) > 0 {
		q += " WHERE " + strings.Join(where, " AND ")
	}
	q += " ORDER BY created_at DESC LIMIT 200"
	rows, err := s.db.QueryContext(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	out := make([]CareRefund, 0)
	for rows.Next() {
		r, err := scanCareRefund(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// GetRefundBySessionKind mencari refund berdasarkan sesi + kind (untuk cek
// eligibility refund uang & idempotensi lintas Idempotency-Key).
func (s *Store) GetRefundBySessionKind(ctx context.Context, sessionID, kind string) (CareRefund, bool, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT `+careRefundColumns+` FROM care_refunds
		 WHERE session_id = $1 AND kind = $2 ORDER BY created_at DESC LIMIT 1`,
		sessionID, strings.ToLower(strings.TrimSpace(kind)))
	r, err := scanCareRefund(row)
	if errors.Is(err, sql.ErrNoRows) {
		return CareRefund{}, false, nil
	}
	if err != nil {
		return CareRefund{}, false, err
	}
	return r, true, nil
}

// PaymentEvent satu baris log event webhook gateway (idempotensi replay).
type PaymentEvent struct {
	ID          string          `json:"id"`
	Gateway     string          `json:"gateway"`
	ExternalID  string          `json:"external_id"`
	EventType   string          `json:"event_type"`
	Signature   string          `json:"signature"`
	GrossAmount int64           `json:"gross_amount"`
	RawPayload  json.RawMessage `json:"raw_payload,omitempty"`
	Status      string          `json:"status"`
	PaymentID   string          `json:"payment_id,omitempty"`
	BookingID   string          `json:"booking_id,omitempty"`
}

// RecordPaymentEvent menyisipkan event webhook secara idempoten.
// Mengembalikan true bila baris BARU disisipkan, false bila event sudah
// pernah diterima (replay) sehingga tidak boleh diproses dua kali.
func (s *Store) RecordPaymentEvent(ctx context.Context, evt PaymentEvent) (bool, error) {
	if strings.TrimSpace(evt.Gateway) == "" {
		evt.Gateway = "midtrans"
	}
	if strings.TrimSpace(evt.ExternalID) == "" {
		return false, errors.New("external_id wajib diisi")
	}
	if evt.Status == "" {
		evt.Status = "received"
	}
	raw := evt.RawPayload
	if len(raw) == 0 {
		raw = json.RawMessage(`{}`)
	}
	var paymentID, bookingID any
	if strings.TrimSpace(evt.PaymentID) != "" {
		paymentID = evt.PaymentID
	}
	if strings.TrimSpace(evt.BookingID) != "" {
		bookingID = evt.BookingID
	}
	const q = `INSERT INTO payment_events
		(gateway, external_id, event_type, signature, gross_amount, raw_payload, status, payment_id, booking_id)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
		ON CONFLICT (gateway, external_id, event_type) DO NOTHING
		RETURNING id`
	var id string
	err := s.db.QueryRowContext(ctx, q, evt.Gateway, evt.ExternalID, evt.EventType,
		evt.Signature, evt.GrossAmount, raw, evt.Status, paymentID, bookingID).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return true, nil
}

// UpdatePaymentEventStatus menandai status event (processed/ignored/rejected)
// dan opsional mengikat payment/booking. Idempoten.
// PaymentEventStatus membaca status pemrosesan sebuah event webhook.
// Nilai found=false berarti event tersebut belum pernah tercatat.
func (s *Store) PaymentEventStatus(ctx context.Context, gateway, externalID, eventType string) (string, bool, error) {
	if strings.TrimSpace(gateway) == "" {
		gateway = "midtrans"
	}
	var status string
	err := s.db.QueryRowContext(ctx, `SELECT status FROM payment_events
		WHERE gateway = $1 AND external_id = $2 AND event_type = $3`,
		gateway, externalID, eventType).Scan(&status)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", false, nil
		}
		return "", false, err
	}
	return status, true, nil
}

func (s *Store) UpdatePaymentEventStatus(ctx context.Context, gateway, externalID, eventType, status, paymentID, bookingID string) error {
	if strings.TrimSpace(gateway) == "" {
		gateway = "midtrans"
	}
	var paymentArg, bookingArg any
	if strings.TrimSpace(paymentID) != "" {
		paymentArg = paymentID
	}
	if strings.TrimSpace(bookingID) != "" {
		bookingArg = bookingID
	}
	_, err := s.db.ExecContext(ctx, `UPDATE payment_events
		SET status = $4, processed_at = now(),
		    payment_id = COALESCE($5, payment_id),
		    booking_id = COALESCE($6, booking_id)
		WHERE gateway = $1 AND external_id = $2 AND event_type = $3`,
		gateway, externalID, eventType, status, paymentArg, bookingArg)
	return err
}
