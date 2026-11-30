package store

import (
	"context"
	"database/sql"
	"testing"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"
)

// openCareMergeTestStore membuka store untuk test penggabungan paket.
// Skip bila DB tak tersedia atau tabel/migrasi care belum ada (CI-safe).
func openCareMergeTestStore(t *testing.T) (*Store, *sql.DB) {
	t.Helper()
	dsn := testDatabaseDSN(t)
	db, err := sql.Open("pgx", dsn)
	if err != nil {
		t.Skipf("db unavailable: %v", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		t.Skipf("db unreachable (CI-safe): %v", err)
	}
	var n int
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*) FROM information_schema.columns
		WHERE table_schema = 'public' AND table_name = 'care_packages'
		  AND column_name IN ('merged_into','merged_at')`).Scan(&n); err != nil || n < 2 {
		_ = db.Close()
		t.Skip("migrasi 022 belum diterapkan (CI-safe)")
	}
	return New(db), db
}

func TestActivatePendingPackageStartsAnIndependentSixWeekWindow(t *testing.T) {
	s, db := openCareMergeTestStore(t)
	defer func() { _ = db.Close() }()
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()

	patient := randomUUID(t, db, ctx)
	prof := randomUUID(t, db, ctx)
	for _, id := range []string{patient, prof} {
		if _, err := db.ExecContext(ctx, `INSERT INTO users(id,email,password_hash,role,display_name) VALUES($1,$2,'synthetic-hash','patient','Synthetic')`, id, id+"@example.test"); err != nil {
			t.Fatal(err)
		}
	}
	defer func() {
		_, _ = db.ExecContext(ctx, `DELETE FROM care_sessions WHERE patient_id = $1`, patient)
		_, _ = db.ExecContext(ctx, `DELETE FROM care_packages WHERE patient_id = $1`, patient)
		_, _ = db.ExecContext(ctx, `DELETE FROM users WHERE id IN ($1,$2)`, patient, prof)
	}()

	var targetID string
	var priorExpiry time.Time
	if err := db.QueryRowContext(ctx, `INSERT INTO care_packages
		(patient_id, professional_id, total_sessions, validity_days, price, status, expires_at)
		VALUES ($1, $2, 4, 42, 200000, 'active', now() + interval '30 days')
		RETURNING id, expires_at`, patient, prof).Scan(&targetID, &priorExpiry); err != nil {
		t.Fatalf("insert paket target: %v", err)
	}
	// Sesi lama pada paket target.
	if _, err := db.ExecContext(ctx, `INSERT INTO care_sessions
		(package_id, patient_id, professional_id, session_type, scheduled_at, duration_minutes, status)
		VALUES ($1, $2, $3, 'chat', now() - interval '1 day', 30, 'completed')`,
		targetID, patient, prof); err != nil {
		t.Fatalf("insert sesi lama: %v", err)
	}
	// Paket pending baru (pembelian kedua).
	if _, err := db.ExecContext(ctx, `INSERT INTO care_packages
		(patient_id, professional_id, total_sessions, validity_days, price, status, expires_at)
		VALUES ($1, $2, 4, 42, 200000, 'pending_payment', now() + interval '42 days')`,
		patient, prof); err != nil {
		t.Fatalf("insert paket pending: %v", err)
	}
	bookingID := randomUUID(t, db, ctx)
	if _, err := db.ExecContext(ctx, `INSERT INTO bookings(id,patient_id,professional_id,service_type,session_type,booking_date,slot_time,price,status) VALUES($1,$2,$3,'package_session','chat',CURRENT_DATE,'12:00',200000,'paid')`, bookingID, patient, prof); err != nil {
		t.Fatal(err)
	}

	pkg, merged, err := s.ActivatePendingPackage(ctx, patient, prof, bookingID)
	if err != nil {
		t.Fatalf("activate: %v", err)
	}
	if merged || pkg.ID == targetID || pkg.TotalSessions != 4 || pkg.Price != 200000 {
		t.Fatalf("new purchase must have its own credits: %+v merged=%v", pkg, merged)
	}
	if pkg.ValidityDays != 42 || !pkg.ExpiresAt.Equal(pkg.StartsAt.AddDate(0, 0, 42)) {
		t.Fatalf("new purchase must expire six weeks after activation: %+v", pkg)
	}
	old, err := s.GetCarePackage(ctx, targetID)
	if err != nil || !old.ExpiresAt.Equal(priorExpiry) || old.TotalSessions != 4 {
		t.Fatalf("new purchase changed original credits or expiration: %+v %v", old, err)
	}
	replay, merged, err := s.ActivatePendingPackage(ctx, patient, prof, bookingID)
	if err != nil || merged || replay.ID != pkg.ID || !replay.ExpiresAt.Equal(pkg.ExpiresAt) {
		t.Fatalf("retry changed package: %+v %v", replay, err)
	}
	// Sesi lama tetap menunjuk paket target.
	var sessionPkg string
	if err := db.QueryRowContext(ctx, `SELECT package_id FROM care_sessions WHERE patient_id = $1`, patient).
		Scan(&sessionPkg); err != nil {
		t.Fatalf("baca sesi: %v", err)
	}
	if sessionPkg != targetID {
		t.Fatalf("sesi lama harus menunjuk target %s, dapat %s", targetID, sessionPkg)
	}
}
