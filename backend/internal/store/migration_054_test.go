package store

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestMigration054AddsPsychologistTitle(t *testing.T) {
	db, ctx := openMigrationTestDB(t)
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = tx.Rollback() }()

	cases := []struct {
		role, name, specialization, verification string
		disabled                                 bool
		want                                     string
	}{
		{"professional", "Alfa, S.Psi., M.Psi.", "M.Psi", "VERIFIED", false, "Alfa, S.Psi., M.Psi., Psikolog"},
		{"professional", "Beta, S.Psi.", "M.Psi", "VERIFIED", false, "Beta, S.Psi., Psikolog"},
		{"professional", "Citra, M.Psi., Psikolog", "M.Psi", "VERIFIED", false, "Citra, M.Psi., Psikolog"},
		{"professional", "Dewi, M.Psi.", "M.Psi", "PENDING", false, "Dewi, M.Psi."},
		{"professional", "dr. Eka, Sp.KJ", "Sp.KJ", "VERIFIED", false, "dr. Eka, Sp.KJ"},
		{"professional", "Fara, M.Psi.", "M.Psi", "VERIFIED", true, "Fara, M.Psi."},
		{"patient", "Gita, M.Psi.", "", "", false, "Gita, M.Psi."},
	}

	ids := make([]string, len(cases))
	for i, c := range cases {
		if err := tx.QueryRowContext(ctx, `
			INSERT INTO users (email, password_hash, role, display_name, disabled_at)
			VALUES ($1, 'test-hash', $2, $3, CASE WHEN $4 THEN now() END)
			RETURNING id::text`, fmt.Sprintf("m54-%d@malva.test", i), c.role, c.name, c.disabled).Scan(&ids[i]); err != nil {
			t.Fatal(err)
		}
		if c.specialization != "" {
			if _, err := tx.ExecContext(ctx, `
				INSERT INTO professional_credentials (user_id, specialization, verification_status)
				VALUES ($1, $2, $3)`, ids[i], c.specialization, c.verification); err != nil {
				t.Fatal(err)
			}
		}
	}

	migration, err := os.ReadFile(filepath.Join("..", "..", "migrations", "054_psychologist_display_titles.sql"))
	if err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if _, err := tx.ExecContext(ctx, string(migration)); err != nil {
			t.Fatal(err)
		}
	}
	for i, c := range cases {
		var name string
		if err := tx.QueryRowContext(ctx, "SELECT display_name FROM users WHERE id = $1", ids[i]).Scan(&name); err != nil {
			t.Fatal(err)
		}
		if name != c.want {
			t.Errorf("case %d: got %q, want %q", i, name, c.want)
		}
	}
}
