package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"malva/backend/internal/clock"
	"malva/backend/internal/screening"
)

type Store struct {
	db                 *sql.DB
	careNoticeObserver func(context.Context, CareNotice)
}

// DBQueryer abstraksi query agar handler bisa memakai *sql.DB / *sql.Tx.
type DBQueryer interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}

// DB membuka akses baca ke database untuk query ad-hoc yang sudah
// diawasi (dipakai listPsychTests; tabel katalog milik admin).
func (s *Store) DB() DBQueryer {
	return s.db
}

type User struct {
	ID           string  `json:"id"`
	Email        string  `json:"email"`
	Role         string  `json:"role"`
	DisplayName  string  `json:"display_name"`
	Phone        *string `json:"phone,omitempty"`
	DateOfBirth  *string `json:"date_of_birth,omitempty"` // format YYYY-MM-DD
	Gender       *string `json:"gender,omitempty"`
	PasswordHash string  `json:"-"`
}

type CreateUserParams struct {
	Email          string
	PasswordHash   string
	Role           string
	DisplayName    string
	Phone          string
	DateOfBirth    string // YYYY-MM-DD, kosongkan bila tidak ada
	Gender         string // male/female/other, kosongkan bila tidak ada
	ProfessionalID string
	// SSOProvider/SSOID diisi saat akun dibuat via login sosial (mis. google).
	SSOProvider string
	SSOID       string
	// SSOEmail adalah alamat email dari penyedia SSO, disimpan sebagai jejak
	// audit agar Pengaturan bisa menampilkan "Terhubung dengan <gmail>".
	SSOEmail   string
	Credential *ProfessionalCredential
}

type PatientProfessionalLink struct {
	PatientID               string `json:"patient_id"`
	ProfessionalID          string `json:"professional_user_id"`
	ProfessionalCode        string `json:"professional_id"`
	PatientDisplayName      string `json:"patient_display_name"`
	ProfessionalDisplayName string `json:"professional_display_name"`
	// ProfessionalPhotoURL = professional_credentials.photo_intro_url, dipakai
	// klien untuk menampilkan avatar profesional (bukan inisial) di daftar
	// percakapan dan header chat. Kosong bila profesional belum unggah foto.
	ProfessionalPhotoURL string    `json:"professional_photo_url"`
	Status               string    `json:"status"`
	CreatedAt            time.Time `json:"created_at"`
}

type ScreeningSession struct {
	ID           string           `json:"id"`
	PatientID    string           `json:"patient_id"`
	SubmittedBy  string           `json:"submitted_by"`
	Source       string           `json:"source"`
	IsInitial    bool             `json:"is_initial"`
	RuleVersion  string           `json:"rule_version"`
	OverallLevel string           `json:"overall_level"`
	CrisisFlag   bool             `json:"crisis_flag"`
	CreatedAt    time.Time        `json:"created_at"`
	Bundle       screening.Bundle `json:"bundle"`
}

type CreateScreeningParams struct {
	PatientID   string
	SubmittedBy string
	Source      string
	IsInitial   bool
	Bundle      screening.Bundle
}

type Notification struct {
	ID        string            `json:"id"`
	UserID    string            `json:"user_id"`
	Type      string            `json:"type"`
	Title     string            `json:"title"`
	Body      string            `json:"body"`
	Data      map[string]string `json:"data"`
	Status    string            `json:"status"`
	CreatedAt time.Time         `json:"created_at"`
	SentAt    *time.Time        `json:"sent_at,omitempty"`
	ReadAt    *time.Time        `json:"read_at,omitempty"`

	// SuppressPush, bila true, membuat CreateNotification TIDAK membuat baris
	// notification_outbox — notifikasi tetap tersimpan & tampil in-app, tetapi
	// tidak memicu push FCM. Default false = perilaku lama (selalu push), agar
	// pemanggil yang tidak mengisi field ini tidak berubah perilakunya.
	SuppressPush bool `json:"-"`
}

type OutboxJob struct {
	ID             string
	NotificationID string
	UserID         string
	Title          string
	Body           string
	Data           map[string]string
	Attempts       int
}

type ScreeningReview struct {
	ID                 string    `json:"id"`
	ScreeningSessionID string    `json:"screening_session_id"`
	PatientID          string    `json:"patient_id"`
	ProfessionalID     string    `json:"professional_id"`
	Status             string    `json:"status"`
	Note               string    `json:"note"`
	CreatedAt          time.Time `json:"created_at"`
	UpdatedAt          time.Time `json:"updated_at"`
}

type ProfessionalNote struct {
	ID             string    `json:"id"`
	PatientID      string    `json:"patient_id"`
	ProfessionalID string    `json:"professional_id"`
	Body           string    `json:"body"`
	Visibility     string    `json:"visibility"`
	CreatedAt      time.Time `json:"created_at"`
	UpdatedAt      time.Time `json:"updated_at"`
}

type FollowUpMessage struct {
	ID             string     `json:"id"`
	PatientID      string     `json:"patient_id"`
	ProfessionalID string     `json:"professional_id"`
	Body           string     `json:"body"`
	Status         string     `json:"status"`
	CreatedAt      time.Time  `json:"created_at"`
	UpdatedAt      time.Time  `json:"updated_at"`
	ReadAt         *time.Time `json:"read_at,omitempty"`
}

type MoodCheckin struct {
	ID                   string    `json:"id"`
	PatientID            string    `json:"patient_id"`
	Mood                 string    `json:"mood"`
	SleepHours           float64   `json:"sleep_hours"`
	Energy               int       `json:"energy"`
	Anxiety              int       `json:"anxiety"`
	Irritability         int       `json:"irritability"`
	Note                 string    `json:"note"`
	MedicationTaken      bool      `json:"medication_taken"`
	ProfessionalFeedback string    `json:"professional_feedback,omitempty"`
	OccurredAt           time.Time `json:"occurred_at"`
	CreatedAt            time.Time `json:"created_at"`
}

type DiaryEntry struct {
	ID                      string    `json:"id"`
	PatientID               string    `json:"patient_id"`
	Mood                    string    `json:"mood"`
	Title                   string    `json:"title"`
	Note                    string    `json:"note"`
	SharedWithProfessionals bool      `json:"shared_with_professionals"`
	ProfessionalFeedback    string    `json:"professional_feedback,omitempty"`
	OccurredAt              time.Time `json:"occurred_at"`
	CreatedAt               time.Time `json:"created_at"`
	UpdatedAt               time.Time `json:"updated_at"`
}

type Medication struct {
	Schedule       json.RawMessage `json:"schedule"`
	ID             string          `json:"id"`
	PatientID      string          `json:"patient_id"`
	Name           string          `json:"name"`
	Dosage         string          `json:"dosage"`
	Form           string          `json:"form"`
	ReminderTime   string          `json:"reminder_time"`
	RelationToMeal string          `json:"relation_to_meal"`
	CurrentStock   int             `json:"current_stock"`
	KeepStock      bool            `json:"-"`
	AlertBelow     int             `json:"alert_below"`
	Source         string          `json:"source"`
	Active         bool            `json:"active"`
	CreatedAt      time.Time       `json:"created_at"`
	UpdatedAt      time.Time       `json:"updated_at"`
}

type MedicationLog struct {
	ID             string    `json:"id"`
	PatientID      string    `json:"patient_id"`
	MedicationID   string    `json:"medication_id,omitempty"`
	MedicationName string    `json:"medication_name"`
	Status         string    `json:"status"`
	TakenAt        time.Time `json:"taken_at"`
	CreatedAt      time.Time `json:"created_at"`
}

type PatientDataConsent struct {
	PatientID         string `json:"patient_id"`
	ProfessionalID    string `json:"professional_id"`
	ShareScreenings   bool   `json:"share_screenings"`
	ShareMoodDiary    bool   `json:"share_mood_diary"`
	ShareMedications  bool   `json:"share_medications"`
	ShareTimeline     bool   `json:"share_timeline"`
	ShareHealthRecord bool   `json:"share_health_record"`
	ShareGoals        bool   `json:"share_goals"`
	ShareDiaryCheckin bool   `json:"share_diary_checkin"`
	// ShareTherapyRecords mengizinkan profesional melihat SEMUA worksheet
	// terapi (CBT/DBT) pasien, bukan hanya yang dibagikan satu per satu.
	// Default MATI (opt-in) — lihat migrasi 023.
	ShareTherapyRecords bool      `json:"share_therapy_records"`
	UpdatedAt           time.Time `json:"updated_at"`
}

type TimelineEvent struct {
	ID        string         `json:"id"`
	PatientID string         `json:"patient_id"`
	Type      string         `json:"type"`
	Title     string         `json:"title"`
	Body      string         `json:"body"`
	Metadata  map[string]any `json:"metadata"`
	CreatedAt time.Time      `json:"created_at"`
}

type AuditLog struct {
	ID         string         `json:"id"`
	ActorID    string         `json:"actor_id,omitempty"`
	PatientID  string         `json:"patient_id,omitempty"`
	Action     string         `json:"action"`
	EntityType string         `json:"entity_type"`
	EntityID   string         `json:"entity_id,omitempty"`
	Metadata   map[string]any `json:"metadata"`
	CreatedAt  time.Time      `json:"created_at"`
}

func New(db *sql.DB) *Store {
	return &Store{db: db}
}

func (s *Store) CreateUser(ctx context.Context, params CreateUserParams) (User, error) {
	role := strings.ToLower(strings.TrimSpace(params.Role))
	email := strings.ToLower(strings.TrimSpace(params.Email))
	displayName := strings.TrimSpace(params.DisplayName)
	if email == "" || displayName == "" || params.PasswordHash == "" {
		return User{}, errors.New("email, display_name, and password_hash are required")
	}
	if role != "patient" && role != "professional" {
		return User{}, errors.New("role must be patient or professional")
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return User{}, err
	}
	defer func() { _ = tx.Rollback() }()
	if err := lockIdentityOwnership(ctx, tx); err != nil {
		return User{}, err
	}
	if err := checkEmailOwnership(ctx, tx, email, ""); err != nil {
		return User{}, err
	}
	ssoEmail := strings.ToLower(strings.TrimSpace(params.SSOEmail))
	if err := checkEmailOwnership(ctx, tx, ssoEmail, ""); err != nil {
		return User{}, err
	}
	var user User
	err = tx.QueryRowContext(ctx, `
		INSERT INTO users (email, password_hash, role, display_name, phone, date_of_birth, gender, sso_provider, sso_id, sso_linked_at, sso_email)
		VALUES ($1, $2, $3::user_role, $4, NULLIF($5, ''), NULLIF($6, '')::date, NULLIF($7, ''), NULLIF($8, ''), NULLIF($9, ''),
		        CASE WHEN NULLIF($8, '') IS NULL THEN NULL ELSE $10::timestamptz END, NULLIF($11, ''))
		RETURNING id, email, role::text, display_name, phone, date_of_birth, gender, password_hash
	`, email, params.PasswordHash, role, displayName,
		normalizePhoneInput(params.Phone), normalizeDateInput(params.DateOfBirth), normalizeGenderInput(params.Gender),
		strings.TrimSpace(params.SSOProvider), strings.TrimSpace(params.SSOID), clock.Now(), ssoEmail).
		Scan(&user.ID, &user.Email, &user.Role, &user.DisplayName, &user.Phone, &user.DateOfBirth, &user.Gender, &user.PasswordHash)
	if err != nil {
		return User{}, err
	}

	switch role {
	case "patient":
		_, err = tx.ExecContext(ctx, `INSERT INTO patient_profiles (user_id) VALUES ($1)`, user.ID)
	case "professional":
		professionalID := strings.TrimSpace(params.ProfessionalID)
		if professionalID == "" {
			return User{}, errors.New("professional_id is required for professional accounts")
		}
		_, err = tx.ExecContext(ctx, `
			INSERT INTO professional_profiles (user_id, professional_id)
			VALUES ($1, $2)
		`, user.ID, professionalID)
	}
	if err != nil {
		return User{}, err
	}

	if role == "professional" && params.Credential != nil {
		credential := *params.Credential
		credential.UserID = user.ID
		if err := writeProfessionalCredential(ctx, tx, credential); err != nil {
			return User{}, err
		}
	}

	_, err = tx.ExecContext(ctx, `
		INSERT INTO audit_logs (actor_id, action, entity_type, entity_id)
		VALUES ($1, 'user.registered', 'user', $1)
	`, user.ID)
	if err != nil {
		return User{}, err
	}

	if err := tx.Commit(); err != nil {
		return User{}, err
	}
	return user, nil
}

func (s *Store) GetUserByEmail(ctx context.Context, email string) (User, error) {
	var user User
	err := s.db.QueryRowContext(ctx, `
		SELECT id, email, role::text, display_name, phone, date_of_birth, gender, password_hash
		FROM users
		WHERE lower(btrim(email)) = $1 AND disabled_at IS NULL
	`, strings.ToLower(strings.TrimSpace(email))).
		Scan(&user.ID, &user.Email, &user.Role, &user.DisplayName, &user.Phone, &user.DateOfBirth, &user.Gender, &user.PasswordHash)
	return user, err
}

// GetUserEmail mengembalikan email satu user. Dipakai untuk mengundang
// peserta ke event Google Calendar. String kosong bila user tidak ada.
func (s *Store) GetUserEmail(ctx context.Context, userID string) (string, error) {
	var email string
	err := s.db.QueryRowContext(ctx,
		`SELECT COALESCE(email, '') FROM users WHERE id = $1`, userID).Scan(&email)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", nil
		}
		return "", err
	}
	return strings.TrimSpace(email), nil
}

func (s *Store) GetUserByID(ctx context.Context, id string) (User, error) {
	var user User
	err := s.db.QueryRowContext(ctx, `
		SELECT id, email, role::text, display_name, phone, date_of_birth, gender, password_hash
		FROM users
		WHERE id = $1 AND disabled_at IS NULL
	`, id).Scan(&user.ID, &user.Email, &user.Role, &user.DisplayName, &user.Phone, &user.DateOfBirth, &user.Gender, &user.PasswordHash)
	return user, err
}

// FindUserByProfessionalIdentifier mencari akun profesional berdasarkan
// kode profesi (professional_id / 16 digit), nomor STR, atau nomor SIP.
// Dipakai login profesional mandiri.
func (s *Store) FindUserByProfessionalIdentifier(ctx context.Context, identifier string) (User, error) {
	var user User
	identifier = strings.TrimSpace(identifier)
	if identifier == "" {
		return User{}, sql.ErrNoRows
	}
	rows, err := s.db.QueryContext(ctx, `
		SELECT u.id, u.email, u.role::text, u.display_name, u.phone, u.date_of_birth, u.gender, u.password_hash
		FROM users u
		LEFT JOIN professional_profiles pp ON pp.user_id = u.id
		LEFT JOIN professional_credentials pc ON pc.user_id = u.id
		WHERE u.role = 'professional'
		  AND u.disabled_at IS NULL
		  AND (lower(btrim(pp.professional_id)) = lower($1)
		    OR lower(btrim(pc.str_number)) = lower($1) OR lower(btrim(pc.sip_number)) = lower($1))
		ORDER BY u.created_at ASC, u.id ASC
		LIMIT 2
	`, identifier)
	if err != nil {
		return User{}, err
	}
	defer func() { _ = rows.Close() }()
	if !rows.Next() {
		if err := rows.Err(); err != nil {
			return User{}, err
		}
		return User{}, sql.ErrNoRows
	}
	if err := rows.Scan(&user.ID, &user.Email, &user.Role, &user.DisplayName, &user.Phone, &user.DateOfBirth, &user.Gender, &user.PasswordHash); err != nil {
		return User{}, err
	}
	// Separate STR/SIP namespaces may collide; never select an arbitrary owner at login.
	if rows.Next() {
		return User{}, sql.ErrNoRows
	}
	return user, rows.Err()
}

// UpdateDisplayName mengubah nama tampilan pengguna.
func (s *Store) UpdateDisplayName(ctx context.Context, userID, displayName string) error {
	userID = strings.TrimSpace(userID)
	displayName = strings.TrimSpace(displayName)
	if userID == "" || displayName == "" {
		return errors.New("user_id and display_name are required")
	}
	_, err := s.db.ExecContext(ctx, `UPDATE users SET display_name = $2, updated_at = now() WHERE id = $1 AND disabled_at IS NULL`, userID, displayName)
	return err
}

// UpdateProfileFields mengubah nomor telepon, tanggal lahir, dan/atau gender
// pengguna. Nilai kosong = tidak diubah (bukan menghapus data).
func (s *Store) UpdateProfileFields(ctx context.Context, userID, phone, dateOfBirth, gender string) (User, error) {
	userID = strings.TrimSpace(userID)
	if userID == "" {
		return User{}, errors.New("user_id is required")
	}
	if phone = normalizePhoneInput(phone); phone != "" {
		if _, err := s.db.ExecContext(ctx, `UPDATE users SET phone = $2, updated_at = now() WHERE id = $1`, userID, phone); err != nil {
			return User{}, err
		}
	}
	if dateOfBirth = normalizeDateInput(dateOfBirth); dateOfBirth != "" {
		if _, err := s.db.ExecContext(ctx, `UPDATE users SET date_of_birth = $2::date, updated_at = now() WHERE id = $1`, userID, dateOfBirth); err != nil {
			return User{}, err
		}
	}
	if gender = normalizeGenderInput(gender); gender != "" {
		if _, err := s.db.ExecContext(ctx, `UPDATE users SET gender = $2, updated_at = now() WHERE id = $1`, userID, gender); err != nil {
			return User{}, err
		}
	}
	return s.GetUserByID(ctx, userID)
}

// normalizePhoneInput merapikan input nomor telepon: spasi/dash/kurung dibuang.
// Tidak melakukan validasi format (validasi dilakukan di layer server).
func normalizePhoneInput(phone string) string {
	ph := strings.TrimSpace(phone)
	ph = strings.ReplaceAll(ph, " ", "")
	ph = strings.ReplaceAll(ph, "-", "")
	ph = strings.ReplaceAll(ph, "(", "")
	ph = strings.ReplaceAll(ph, ")", "")
	return ph
}

// normalizeDateInput memvalidasi format tanggal lahir YYYY-MM-DD; mengembalikan
// string kosong bila tidak valid.
func normalizeDateInput(dateOfBirth string) string {
	d := strings.TrimSpace(dateOfBirth)
	if d == "" {
		return ""
	}
	t, err := time.ParseInLocation("2006-01-02", d, clock.Location())
	if err != nil {
		return ""
	}
	return t.Format("2006-01-02")
}

// normalizeGenderInput memetakan input gender ke nilai kanonis:
// male/female/other. Nilai lain dikembalikan apa adanya (lowercase) bila
// masuk daftar, atau string kosong bila tidak dikenal.
func normalizeGenderInput(gender string) string {
	g := strings.ToLower(strings.TrimSpace(gender))
	switch g {
	case "male", "m", "laki-laki", "pria":
		return "male"
	case "female", "f", "perempuan", "wanita":
		return "female"
	case "other", "lainnya", "nonbinary", "non-binary":
		return "other"
	default:
		return ""
	}
}

func (s *Store) UpdatePassword(ctx context.Context, userID, passwordHash string) error {
	if userID == "" || passwordHash == "" {
		return errors.New("user_id and password_hash are required")
	}
	_, err := s.db.ExecContext(ctx, `
		UPDATE users
		SET password_hash = $1, updated_at = now()
		WHERE id = $2 AND disabled_at IS NULL
	`, passwordHash, userID)
	return err
}

func (s *Store) CreateRefreshSession(ctx context.Context, userID, refreshTokenHash, userAgent, ipAddress string, ttl time.Duration) error {
	if userID == "" || refreshTokenHash == "" {
		return errors.New("user_id and refresh_token_hash are required")
	}
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO auth_sessions (
			user_id, refresh_token_hash, user_agent, ip_address, expires_at
		)
		VALUES ($1, $2, $3, $4, now() + $5::interval)
	`, userID, refreshTokenHash, strings.TrimSpace(userAgent), strings.TrimSpace(ipAddress), durationInterval(ttl))
	return err
}

func (s *Store) RotateRefreshSession(ctx context.Context, oldHash, newHash, userAgent, ipAddress string, ttl time.Duration) (User, error) {
	if oldHash == "" || newHash == "" {
		return User{}, errors.New("refresh token is required")
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return User{}, err
	}
	defer func() { _ = tx.Rollback() }()
	var user User
	var sessionID string
	err = tx.QueryRowContext(ctx, `
		SELECT s.id, u.id, u.email, u.role::text, u.display_name, u.phone, u.date_of_birth, u.gender, u.password_hash
		FROM auth_sessions s
		JOIN users u ON u.id = s.user_id
		WHERE s.refresh_token_hash = $1
		  AND s.revoked_at IS NULL
		  AND s.expires_at > now()
		  AND u.disabled_at IS NULL
		FOR UPDATE OF s
	`, oldHash).Scan(&sessionID, &user.ID, &user.Email, &user.Role, &user.DisplayName, &user.Phone, &user.DateOfBirth, &user.Gender, &user.PasswordHash)
	if err != nil {
		return User{}, err
	}

	_, err = tx.ExecContext(ctx, `
		UPDATE auth_sessions
		SET refresh_token_hash = $2,
		    user_agent = $3,
		    ip_address = $4,
		    last_used_at = now(),
		    expires_at = now() + $5::interval
		WHERE id = $1
	`, sessionID, newHash, strings.TrimSpace(userAgent), strings.TrimSpace(ipAddress), durationInterval(ttl))
	if err != nil {
		return User{}, err
	}

	_, err = tx.ExecContext(ctx, `
		INSERT INTO audit_logs (actor_id, action, entity_type, entity_id)
		VALUES ($1, 'auth.refresh', 'auth_session', $2)
	`, user.ID, sessionID)
	if err != nil {
		return User{}, err
	}

	if err := tx.Commit(); err != nil {
		return User{}, err
	}
	return user, nil
}

func (s *Store) RevokeRefreshSession(ctx context.Context, refreshTokenHash string) error {
	if refreshTokenHash == "" {
		return errors.New("refresh token is required")
	}
	_, err := s.db.ExecContext(ctx, `
		UPDATE auth_sessions
		SET revoked_at = COALESCE(revoked_at, now())
		WHERE refresh_token_hash = $1
	`, refreshTokenHash)
	return err
}

func (s *Store) ProfessionalLinkedToPatient(ctx context.Context, professionalID, patientID string) (bool, error) {
	var exists bool
	err := s.db.QueryRowContext(ctx, `
		SELECT EXISTS (
			SELECT 1
			FROM patient_professional_links
			WHERE professional_id = $1 AND patient_id = $2 AND status = 'active'
		)
	`, professionalID, patientID).Scan(&exists)
	return exists, err
}

func (s *Store) ListProfessionalsForPatient(ctx context.Context, patientID string) ([]string, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT professional_id
		FROM patient_professional_links
		WHERE patient_id = $1 AND status = 'active'
	`, patientID)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}

// EnsurePatientProfessionalLink memastikan baris relasi pasien–profesional
// aktif ada, memakai UUID LANGSUNG tanpa bergantung pada professional_profiles.
//
// Berbeda dari LinkPatientToProfessional yang menerima kode profesional dan
// melakukan JOIN ke professional_profiles (bisa gagal bila profil profesional
// belum lengkap), fungsi ini dipakai jalur pembayaran yang SUDAH tahu kedua
// UUID dari booking. Tujuannya: profesional yang sudah dibayar pasiennya tidak
// kehilangan akses ke data pasien hanya karena baris link belum termaterialisasi.
//
// Idempoten terhadap webhook ganda: ON CONFLICT (patient_id, professional_id)
// DO UPDATE SET status='active' HANYA bila status saat ini 'inactive'.
//
// Kenapa 'inactive' DIHIDUPKAN kembali (sedangkan status lain tidak):
//   - 'inactive' kini adalah status TURUNAN yang hanya dihasilkan migrasi 028
//     (menonaktifkan link yang buktinya cuma no_show). Pembayaran berikutnya
//     adalah BUKTI BARU yang otoritatif bahwa hubungan berjalan, jadi link
//     wajib dihidupkan lagi — tanpa ini pasien yang baru membayar permanen tak
//     terlihat oleh profesional.
//   - Status lain (mis. bila kelak ada fitur putus hubungan eksplisit) TIDAK
//     pernah dihidupkan otomatis oleh klausa WHERE ini, sehingga invarian
//     "link yang sengaja diputus tidak dihidupkan kembali" tetap terjaga untuk
//     status selain 'inactive'.
//
// Aman dipanggil berulang (mis. webhook ganda): baris 'active' tidak berubah.
func (s *Store) EnsurePatientProfessionalLink(ctx context.Context, patientID, professionalID string) error {
	patientID = strings.TrimSpace(patientID)
	professionalID = strings.TrimSpace(professionalID)
	if patientID == "" || professionalID == "" {
		return errors.New("patient_id and professional_id are required")
	}
	_, err := s.db.ExecContext(ctx, `
		INSERT INTO patient_professional_links (patient_id, professional_id, status)
		VALUES ($1, $2, 'active')
		ON CONFLICT (patient_id, professional_id) DO UPDATE
		SET status = 'active'
		WHERE patient_professional_links.status = 'inactive'
	`, patientID, professionalID)
	return err
}

func (s *Store) LinkPatientToProfessional(ctx context.Context, patientID, professionalCode string) (PatientProfessionalLink, error) {
	patientID = strings.TrimSpace(patientID)
	professionalCode = strings.TrimSpace(professionalCode)
	if patientID == "" || professionalCode == "" {
		return PatientProfessionalLink{}, errors.New("patient_id and professional_id are required")
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return PatientProfessionalLink{}, err
	}
	defer func() { _ = tx.Rollback() }()
	var link PatientProfessionalLink
	// professionalCode bisa berupa kode 16 digit ATAU user UUID dokter.
	// Guard regex mencegah error cast uuid saat input berupa kode digit.
	err = tx.QueryRowContext(ctx, `
		SELECT u.id, u.display_name, pp.professional_id
		FROM users u
		JOIN professional_profiles pp ON pp.user_id = u.id
		WHERE (pp.professional_id = $1
		   OR ($1 ~ '^[0-9a-fA-F-]{36}$' AND u.id = $1::uuid))
		  AND u.role = 'professional'
		  AND u.disabled_at IS NULL
	`, professionalCode).Scan(&link.ProfessionalID, &link.ProfessionalDisplayName, &link.ProfessionalCode)
	if errors.Is(err, sql.ErrNoRows) {
		return PatientProfessionalLink{}, errors.New("professional_id tidak ditemukan")
	}
	if err != nil {
		return PatientProfessionalLink{}, err
	}

	err = tx.QueryRowContext(ctx, `
		SELECT display_name
		FROM users
		WHERE id = $1 AND role = 'patient' AND disabled_at IS NULL
	`, patientID).Scan(&link.PatientDisplayName)
	if errors.Is(err, sql.ErrNoRows) {
		return PatientProfessionalLink{}, errors.New("patient tidak ditemukan")
	}
	if err != nil {
		return PatientProfessionalLink{}, err
	}
	link.PatientID = patientID

	err = tx.QueryRowContext(ctx, `
		INSERT INTO patient_professional_links (patient_id, professional_id, status)
		VALUES ($1, $2, 'active')
		ON CONFLICT (patient_id, professional_id) DO UPDATE
		SET status = 'active'
		RETURNING status, created_at
	`, patientID, link.ProfessionalID).Scan(&link.Status, &link.CreatedAt)
	if err != nil {
		return PatientProfessionalLink{}, err
	}

	metadata, _ := json.Marshal(map[string]any{
		"professional_id":      link.ProfessionalID,
		"professional_code":    link.ProfessionalCode,
		"professional_display": link.ProfessionalDisplayName,
	})
	_, err = tx.ExecContext(ctx, `
		INSERT INTO audit_logs (actor_id, patient_id, action, entity_type, entity_id, metadata)
		VALUES ($1, $1, 'patient_professional.linked', 'professional', $2, $3)
	`, patientID, link.ProfessionalID, metadata)
	if err != nil {
		return PatientProfessionalLink{}, err
	}

	if err := tx.Commit(); err != nil {
		return PatientProfessionalLink{}, err
	}
	return link, nil
}

func (s *Store) ListPatientProfessionalLinks(ctx context.Context, userID, role string) ([]PatientProfessionalLink, error) {
	userID = strings.TrimSpace(userID)
	role = strings.TrimSpace(role)
	if userID == "" {
		return nil, errors.New("user_id is required")
	}

	ownerColumn := "patient_id"
	if role == "professional" {
		ownerColumn = "professional_id"
	} else if role != "patient" {
		return nil, errors.New("role must be patient or professional")
	}

	rows, err := s.db.QueryContext(ctx, `
        WITH evidence AS (
            SELECT patient_id, professional_id, created_at FROM patient_professional_links
            WHERE `+ownerColumn+` = $1 AND status IN ('active','inactive')
            UNION ALL
            SELECT patient_id, professional_id, created_at FROM care_sessions
            WHERE `+ownerColumn+` = $1 AND status NOT IN ('pending_payment','expired_unpaid')
            UNION ALL
            SELECT patient_id, professional_id, created_at FROM care_packages
            WHERE `+ownerColumn+` = $1 AND status NOT IN ('pending_payment','merged')
            UNION ALL
            SELECT patient_id, professional_id, created_at FROM chat_messages
            WHERE `+ownerColumn+` = $1 AND deleted_at IS NULL
        ), pairs AS (
            SELECT patient_id, professional_id, MIN(created_at) AS created_at
            FROM evidence GROUP BY patient_id, professional_id
        )
        SELECT l.patient_id, l.professional_id, pp.professional_id,
               patient.display_name, professional.display_name,
               COALESCE(pc.photo_intro_url, ''),
               CASE WHEN `+activeCarePackageSQL+` OR EXISTS (`+openCareSessionSQL+`) THEN 'active'
                    WHEN link.status = 'active' AND NOT (
                        EXISTS (SELECT 1 FROM care_packages cp
                            WHERE cp.patient_id = l.patient_id AND cp.professional_id = l.professional_id
                            AND cp.status <> 'pending_payment')
                        OR EXISTS (SELECT 1 FROM care_sessions cs
                            WHERE cs.patient_id = l.patient_id AND cs.professional_id = l.professional_id
                            AND cs.status NOT IN ('pending_payment','expired_unpaid'))
                    ) THEN 'active'
                    ELSE 'expired' END,
               COALESCE(link.created_at, l.created_at)
        FROM pairs l
        LEFT JOIN patient_professional_links link USING (patient_id, professional_id)
        JOIN users patient ON patient.id = l.patient_id
        JOIN users professional ON professional.id = l.professional_id
        JOIN professional_profiles pp ON pp.user_id = l.professional_id
        LEFT JOIN professional_credentials pc ON pc.user_id = l.professional_id
        WHERE ($2 IN ('patient','professional'))
          AND COALESCE(link.status, 'inactive') IN ('active','inactive')
          AND patient.role = 'patient' AND professional.role = 'professional'
          AND patient.disabled_at IS NULL AND professional.disabled_at IS NULL
        ORDER BY COALESCE(link.created_at, l.created_at) DESC, l.professional_id, l.patient_id
    `, userID, role, clock.Now())
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	links := make([]PatientProfessionalLink, 0)
	for rows.Next() {
		var link PatientProfessionalLink
		if err := rows.Scan(
			&link.PatientID,
			&link.ProfessionalID,
			&link.ProfessionalCode,
			&link.PatientDisplayName,
			&link.ProfessionalDisplayName,
			&link.ProfessionalPhotoURL,
			&link.Status,
			&link.CreatedAt,
		); err != nil {
			return nil, err
		}
		links = append(links, link)
	}
	return links, rows.Err()
}

func (s *Store) UpsertDeviceToken(ctx context.Context, userID, platform, token string) error {
	platform = strings.ToLower(strings.TrimSpace(platform))
	token = strings.TrimSpace(token)
	if platform == "" || token == "" {
		return errors.New("platform and token are required")
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	// Satu token aktif per user+platform: nonaktifkan token lama platform yang
	// sama (berbeda token). Tanpa ini, token usang (mis. reinstall) tetap
	// enabled dan FCM fan-out menggandakan notifikasi ke perangkat yang sama.
	if _, err := tx.ExecContext(ctx, `
		UPDATE device_tokens
		SET enabled = false
		WHERE user_id = $1 AND platform = $2 AND token <> $3
	`, userID, platform, token); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `
		INSERT INTO device_tokens (user_id, platform, token)
		VALUES ($1, $2, $3)
		ON CONFLICT (token) DO UPDATE
		SET user_id = EXCLUDED.user_id,
		    platform = EXCLUDED.platform,
		    enabled = true,
		    last_seen_at = now()
	`, userID, platform, token); err != nil {
		return err
	}
	return tx.Commit()
}

// DisableDeviceTokenForUser menonaktifkan satu token FCM milik user tertentu.
//
// Dipakai saat logout: perangkat yang sudah keluar tidak boleh lagi menerima
// push milik akun lama. Filter `user_id = $1` WAJIB ada agar token yang
// kebetulan sekarang tercatat milik user lain (perangkat dipakai bergantian)
// tidak ikut dinonaktifkan. Idempoten — 0 baris terpengaruh bukan error.
func (s *Store) DisableDeviceTokenForUser(ctx context.Context, userID, token string) error {
	userID = strings.TrimSpace(userID)
	token = strings.TrimSpace(token)
	if userID == "" || token == "" {
		return errors.New("user id and token are required")
	}
	_, err := s.db.ExecContext(ctx, `
		UPDATE device_tokens
		SET enabled = false
		WHERE user_id = $1 AND token = $2
	`, userID, token)
	return err
}

func (s *Store) CreateScreeningBundle(ctx context.Context, params CreateScreeningParams) (ScreeningSession, error) {
	source := strings.TrimSpace(params.Source)
	if source == "" {
		source = "patient_app"
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return ScreeningSession{}, err
	}
	defer func() { _ = tx.Rollback() }()
	session := ScreeningSession{
		PatientID:    params.PatientID,
		SubmittedBy:  params.SubmittedBy,
		Source:       source,
		IsInitial:    params.IsInitial,
		RuleVersion:  params.Bundle.RuleVersion,
		OverallLevel: params.Bundle.Overall,
		CrisisFlag:   params.Bundle.CrisisFlag,
		Bundle:       params.Bundle,
	}
	err = tx.QueryRowContext(ctx, `
		INSERT INTO screening_sessions (
			patient_id, submitted_by, source, is_initial, rule_version,
			overall_level, crisis_flag
		)
		VALUES ($1, $2, $3, $4, $5, $6::risk_level, $7)
		RETURNING id, created_at
	`, params.PatientID, params.SubmittedBy, source, params.IsInitial,
		params.Bundle.RuleVersion, params.Bundle.Overall, params.Bundle.CrisisFlag).
		Scan(&session.ID, &session.CreatedAt)
	if err != nil {
		return ScreeningSession{}, err
	}

	if err := insertScreeningResult(ctx, tx, session.ID, params.Bundle.PHQ9); err != nil {
		return ScreeningSession{}, err
	}
	if err := insertScreeningResult(ctx, tx, session.ID, params.Bundle.GAD7); err != nil {
		return ScreeningSession{}, err
	}

	metadata, _ := json.Marshal(map[string]any{
		"overall_level": params.Bundle.Overall,
		"crisis_flag":   params.Bundle.CrisisFlag,
	})
	_, err = tx.ExecContext(ctx, `
		INSERT INTO audit_logs (actor_id, patient_id, action, entity_type, entity_id, metadata)
		VALUES ($1, $2, 'screening.submitted', 'screening_session', $3, $4)
	`, params.SubmittedBy, params.PatientID, session.ID, metadata)
	if err != nil {
		return ScreeningSession{}, err
	}

	if err := tx.Commit(); err != nil {
		return ScreeningSession{}, err
	}
	return session, nil
}

func (s *Store) ListScreeningSessions(ctx context.Context, patientID string, limit int) ([]ScreeningSession, error) {
	patientID = strings.TrimSpace(patientID)
	if patientID == "" {
		return nil, errors.New("patient_id is required")
	}
	sqlLimit := historyQueryLimit(limit)

	rows, err := s.db.QueryContext(ctx, `
		SELECT id, patient_id, submitted_by, source, is_initial,
		       rule_version, overall_level::text, crisis_flag, created_at
		FROM screening_sessions
		WHERE patient_id = $1
		ORDER BY created_at DESC
		LIMIT $2
	`, patientID, sqlLimit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	sessions := make([]ScreeningSession, 0)
	for rows.Next() {
		var session ScreeningSession
		if err := rows.Scan(
			&session.ID,
			&session.PatientID,
			&session.SubmittedBy,
			&session.Source,
			&session.IsInitial,
			&session.RuleVersion,
			&session.OverallLevel,
			&session.CrisisFlag,
			&session.CreatedAt,
		); err != nil {
			return nil, err
		}
		session.Bundle = screening.Bundle{
			Overall:     session.OverallLevel,
			CrisisFlag:  session.CrisisFlag,
			RuleVersion: session.RuleVersion,
		}
		if err := s.loadScreeningResults(ctx, &session); err != nil {
			return nil, err
		}
		sessions = append(sessions, session)
	}
	return sessions, rows.Err()
}

func (s *Store) loadScreeningResults(ctx context.Context, session *ScreeningSession) error {
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, type::text, score, max_score, level::text, summary, crisis_flag,
		       COALESCE(cf, 0), COALESCE(rule_trace, '')
		FROM screening_results
		WHERE session_id = $1
		ORDER BY type
	`, session.ID)
	if err != nil {
		return err
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var resultID string
		var result screening.Result
		if err := rows.Scan(
			&resultID,
			&result.Type,
			&result.Score,
			&result.MaxScore,
			&result.Level,
			&result.Summary,
			&result.CrisisFlag,
			&result.CF,
			&result.RuleTrace,
		); err != nil {
			return err
		}
		answers, err := s.listScreeningAnswers(ctx, resultID)
		if err != nil {
			return err
		}
		result.Answers = answers
		switch result.Type {
		case "phq9":
			session.Bundle.PHQ9 = result
		case "gad7":
			session.Bundle.GAD7 = result
		}
	}
	return rows.Err()
}

func (s *Store) listScreeningAnswers(ctx context.Context, resultID string) ([]screening.Answer, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT question_id, score, position
		FROM screening_answers
		WHERE result_id = $1
		ORDER BY position
	`, resultID)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	answers := make([]screening.Answer, 0)
	for rows.Next() {
		var answer screening.Answer
		if err := rows.Scan(&answer.QuestionID, &answer.Score, &answer.Position); err != nil {
			return nil, err
		}
		answers = append(answers, answer)
	}
	return answers, rows.Err()
}

func insertScreeningResult(ctx context.Context, tx *sql.Tx, sessionID string, result screening.Result) error {
	var resultID string
	err := tx.QueryRowContext(ctx, `
		INSERT INTO screening_results (
			session_id, type, score, max_score, level, summary, crisis_flag,
			cf, rule_trace
		)
		VALUES ($1, $2::assessment_type, $3, $4, $5::risk_level, $6, $7, $8, $9)
		RETURNING id
	`, sessionID, result.Type, result.Score, result.MaxScore, result.Level, result.Summary,
		result.CrisisFlag, result.CF, ruleTraceFrom(result)).
		Scan(&resultID)
	if err != nil {
		return err
	}
	for _, answer := range result.Answers {
		_, err = tx.ExecContext(ctx, `
			INSERT INTO screening_answers (result_id, question_id, score, position)
			VALUES ($1, $2, $3, $4)
		`, resultID, answer.QuestionID, answer.Score, answer.Position)
		if err != nil {
			return err
		}
	}
	return nil
}

// ruleTraceFrom mengembalikan jejak rule dari hasil screening utk persist.
func ruleTraceFrom(result screening.Result) string {
	return result.RuleTrace
}

func (s *Store) UpsertScreeningReview(ctx context.Context, professionalID, screeningSessionID, status, note string) (ScreeningReview, error) {
	professionalID = strings.TrimSpace(professionalID)
	screeningSessionID = strings.TrimSpace(screeningSessionID)
	status = strings.TrimSpace(status)
	if status == "" {
		status = "reviewed"
	}
	note = strings.TrimSpace(note)
	if professionalID == "" || screeningSessionID == "" {
		return ScreeningReview{}, errors.New("professional_id and screening_session_id are required")
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return ScreeningReview{}, err
	}
	defer func() { _ = tx.Rollback() }()
	var patientID string
	err = tx.QueryRowContext(ctx, `
		SELECT ss.patient_id
		FROM screening_sessions ss
		JOIN patient_professional_links l
		  ON l.patient_id = ss.patient_id
		 AND l.professional_id = $2
		 AND l.status = 'active'
		WHERE ss.id = $1
	`, screeningSessionID, professionalID).Scan(&patientID)
	if errors.Is(err, sql.ErrNoRows) {
		return ScreeningReview{}, errors.New("professional is not linked to this patient or screening not found")
	}
	if err != nil {
		return ScreeningReview{}, err
	}

	var review ScreeningReview
	err = tx.QueryRowContext(ctx, `
		INSERT INTO screening_reviews (
			screening_session_id, patient_id, professional_id, status, note
		)
		VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (screening_session_id, professional_id) DO UPDATE
		SET status = EXCLUDED.status,
		    note = EXCLUDED.note,
		    updated_at = now()
		RETURNING id, screening_session_id, patient_id, professional_id,
		          status, note, created_at, updated_at
	`, screeningSessionID, patientID, professionalID, status, note).
		Scan(&review.ID, &review.ScreeningSessionID, &review.PatientID,
			&review.ProfessionalID, &review.Status, &review.Note,
			&review.CreatedAt, &review.UpdatedAt)
	if err != nil {
		return ScreeningReview{}, err
	}

	metadata, _ := json.Marshal(map[string]any{"status": status})
	_, err = tx.ExecContext(ctx, `
		INSERT INTO audit_logs (actor_id, patient_id, action, entity_type, entity_id, metadata)
		VALUES ($1, $2, 'screening.reviewed', 'screening_session', $3, $4)
	`, professionalID, patientID, screeningSessionID, metadata)
	if err != nil {
		return ScreeningReview{}, err
	}

	if err := tx.Commit(); err != nil {
		return ScreeningReview{}, err
	}
	return review, nil
}

func (s *Store) ListScreeningReviews(ctx context.Context, patientID, professionalID string, limit int) ([]ScreeningReview, error) {
	limit = normalizeLimit(limit, 20, 100)
	query := `
		SELECT id, screening_session_id, patient_id, professional_id,
		       status, note, created_at, updated_at
		FROM screening_reviews
		WHERE patient_id = $1
	`
	args := []any{patientID}
	if strings.TrimSpace(professionalID) != "" {
		query += " AND professional_id = $2"
		args = append(args, strings.TrimSpace(professionalID))
	}
	query += `
		ORDER BY updated_at DESC
		LIMIT $` + strconv.Itoa(len(args)+1) + `
	`
	args = append(args, limit)
	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var reviews []ScreeningReview
	for rows.Next() {
		var review ScreeningReview
		if err := rows.Scan(&review.ID, &review.ScreeningSessionID,
			&review.PatientID, &review.ProfessionalID, &review.Status,
			&review.Note, &review.CreatedAt, &review.UpdatedAt); err != nil {
			return nil, err
		}
		reviews = append(reviews, review)
	}
	return reviews, rows.Err()
}

func (s *Store) CreateProfessionalNote(ctx context.Context, professionalID, patientID, body, visibility string) (ProfessionalNote, error) {
	body = strings.TrimSpace(body)
	visibility = strings.TrimSpace(visibility)
	if visibility == "" {
		visibility = "private"
	}
	if body == "" {
		return ProfessionalNote{}, errors.New("body is required")
	}
	linked, err := s.ProfessionalLinkedToPatient(ctx, professionalID, patientID)
	if err != nil {
		return ProfessionalNote{}, err
	}
	if !linked {
		return ProfessionalNote{}, errors.New("professional is not linked to this patient")
	}

	var note ProfessionalNote
	err = s.db.QueryRowContext(ctx, `
		INSERT INTO professional_notes (patient_id, professional_id, body, visibility)
		VALUES ($1, $2, $3, $4)
		RETURNING id, patient_id, professional_id, body, visibility, created_at, updated_at
	`, patientID, professionalID, body, visibility).
		Scan(&note.ID, &note.PatientID, &note.ProfessionalID, &note.Body,
			&note.Visibility, &note.CreatedAt, &note.UpdatedAt)
	if err != nil {
		return ProfessionalNote{}, err
	}
	_ = s.AddAuditLog(ctx, professionalID, patientID, "professional_note.created", "professional_note", note.ID, map[string]any{"visibility": visibility})
	return note, nil
}

func (s *Store) ListProfessionalNotes(ctx context.Context, patientID, professionalID, requesterRole string, limit int) ([]ProfessionalNote, error) {
	limit = normalizeLimit(limit, 20, 100)
	query := `
		SELECT id, patient_id, professional_id, body, visibility, created_at, updated_at
		FROM professional_notes
		WHERE patient_id = $1
		  AND archived_at IS NULL
	`
	args := []any{patientID}
	if requesterRole == "professional" {
		query += " AND professional_id = $2"
		args = append(args, strings.TrimSpace(professionalID))
	} else {
		query += " AND visibility = 'shared_with_patient'"
	}
	query += `
		ORDER BY updated_at DESC
		LIMIT $` + strconv.Itoa(len(args)+1) + `
	`
	args = append(args, limit)
	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var notes []ProfessionalNote
	for rows.Next() {
		var note ProfessionalNote
		if err := rows.Scan(&note.ID, &note.PatientID, &note.ProfessionalID,
			&note.Body, &note.Visibility, &note.CreatedAt, &note.UpdatedAt); err != nil {
			return nil, err
		}
		notes = append(notes, note)
	}
	return notes, rows.Err()
}

func (s *Store) CreateFollowUpMessage(ctx context.Context, professionalID, patientID, body, status string) (FollowUpMessage, error) {
	body = strings.TrimSpace(body)
	status = strings.TrimSpace(status)
	if status == "" {
		status = "sent"
	}
	if body == "" {
		return FollowUpMessage{}, errors.New("body is required")
	}
	linked, err := s.ProfessionalLinkedToPatient(ctx, professionalID, patientID)
	if err != nil {
		return FollowUpMessage{}, err
	}
	if !linked {
		return FollowUpMessage{}, errors.New("professional is not linked to this patient")
	}

	var message FollowUpMessage
	var readAt sql.NullTime
	err = s.db.QueryRowContext(ctx, `
		INSERT INTO follow_up_messages (patient_id, professional_id, body, status)
		VALUES ($1, $2, $3, $4)
		RETURNING id, patient_id, professional_id, body, status, created_at, updated_at, read_at
	`, patientID, professionalID, body, status).
		Scan(&message.ID, &message.PatientID, &message.ProfessionalID,
			&message.Body, &message.Status, &message.CreatedAt,
			&message.UpdatedAt, &readAt)
	if err != nil {
		return FollowUpMessage{}, err
	}
	if readAt.Valid {
		message.ReadAt = &readAt.Time
	}
	_ = s.AddAuditLog(ctx, professionalID, patientID, "follow_up.sent", "follow_up_message", message.ID, map[string]any{"status": status})
	return message, nil
}

func (s *Store) ListFollowUpMessages(ctx context.Context, patientID, professionalID, requesterRole string, limit int) ([]FollowUpMessage, error) {
	limit = normalizeLimit(limit, 20, 100)
	query := `
		SELECT id, patient_id, professional_id, body, status, created_at, updated_at, read_at
		FROM follow_up_messages
		WHERE patient_id = $1
		  AND archived_at IS NULL
	`
	args := []any{patientID}
	if requesterRole == "professional" {
		query += " AND professional_id = $2"
		args = append(args, strings.TrimSpace(professionalID))
	}
	query += `
		ORDER BY created_at DESC
		LIMIT $` + strconv.Itoa(len(args)+1) + `
	`
	args = append(args, limit)
	rows, err := s.db.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var messages []FollowUpMessage
	for rows.Next() {
		var message FollowUpMessage
		var readAt sql.NullTime
		if err := rows.Scan(&message.ID, &message.PatientID,
			&message.ProfessionalID, &message.Body, &message.Status,
			&message.CreatedAt, &message.UpdatedAt, &readAt); err != nil {
			return nil, err
		}
		if readAt.Valid {
			message.ReadAt = &readAt.Time
		}
		messages = append(messages, message)
	}
	return messages, rows.Err()
}

func (s *Store) MarkFollowUpRead(ctx context.Context, patientID, followUpID string) (FollowUpMessage, error) {
	var message FollowUpMessage
	var readAt sql.NullTime
	err := s.db.QueryRowContext(ctx, `
		UPDATE follow_up_messages
		SET read_at = COALESCE(read_at, now()), updated_at = now()
		WHERE id = $1 AND patient_id = $2 AND status = 'sent' AND archived_at IS NULL
		RETURNING id, patient_id, professional_id, body, status, created_at, updated_at, read_at
	`, followUpID, patientID).Scan(&message.ID, &message.PatientID,
		&message.ProfessionalID, &message.Body, &message.Status,
		&message.CreatedAt, &message.UpdatedAt, &readAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return FollowUpMessage{}, errors.New("follow-up was not found")
		}
		return FollowUpMessage{}, err
	}
	if readAt.Valid {
		message.ReadAt = &readAt.Time
	}
	_ = s.AddAuditLog(ctx, patientID, patientID, "follow_up.read", "follow_up_message", message.ID, nil)
	return message, nil
}

func (s *Store) UpsertMoodCheckin(ctx context.Context, input MoodCheckin) (MoodCheckin, error) {
	if input.PatientID == "" || input.Mood == "" {
		return MoodCheckin{}, errors.New("patient_id and mood are required")
	}
	if input.OccurredAt.IsZero() {
		input.OccurredAt = clock.Now()
	}
	var saved MoodCheckin
	err := s.db.QueryRowContext(ctx, `
		INSERT INTO mood_checkins (
			patient_id, mood, sleep_hours, energy, anxiety, irritability, note, medication_taken, occurred_at
		)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
		RETURNING id, patient_id, mood, sleep_hours, energy, anxiety, irritability, note,
		          medication_taken, COALESCE(professional_feedback, ''), occurred_at, created_at
	`, input.PatientID, input.Mood, input.SleepHours, input.Energy,
		input.Anxiety, input.Irritability, input.Note, input.MedicationTaken, input.OccurredAt).
		Scan(&saved.ID, &saved.PatientID, &saved.Mood, &saved.SleepHours,
			&saved.Energy, &saved.Anxiety, &saved.Irritability,
			&saved.Note, &saved.MedicationTaken, &saved.ProfessionalFeedback,
			&saved.OccurredAt, &saved.CreatedAt)
	if err != nil {
		return MoodCheckin{}, err
	}
	_ = s.AddAuditLog(ctx, input.PatientID, input.PatientID, "mood.created", "mood_checkin", saved.ID, nil)
	return saved, nil
}

func (s *Store) ListMoodCheckins(ctx context.Context, patientID string, limit int) ([]MoodCheckin, error) {
	sqlLimit := historyQueryLimit(limit)
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, patient_id, mood, sleep_hours, energy, anxiety, irritability, note,
		       medication_taken, COALESCE(professional_feedback, ''), occurred_at, created_at
		FROM mood_checkins
		WHERE patient_id = $1
		ORDER BY occurred_at DESC
		LIMIT $2
	`, patientID, sqlLimit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var items []MoodCheckin
	for rows.Next() {
		var item MoodCheckin
		if err := rows.Scan(&item.ID, &item.PatientID, &item.Mood,
			&item.SleepHours, &item.Energy, &item.Anxiety,
			&item.Irritability, &item.Note, &item.MedicationTaken,
			&item.ProfessionalFeedback, &item.OccurredAt,
			&item.CreatedAt); err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

func (s *Store) UpsertDiaryEntry(ctx context.Context, input DiaryEntry) (DiaryEntry, error) {
	if input.PatientID == "" || input.Title == "" || input.Note == "" {
		return DiaryEntry{}, errors.New("patient_id, title, and note are required")
	}
	if input.Mood == "" {
		input.Mood = "okay"
	}
	if input.OccurredAt.IsZero() {
		input.OccurredAt = clock.Now()
	}
	var saved DiaryEntry
	var feedback sql.NullString
	err := s.db.QueryRowContext(ctx, `
		INSERT INTO diary_entries (
			patient_id, mood, title, note, shared_with_professionals, occurred_at
		)
		VALUES ($1, $2, $3, $4, $5, $6)
		RETURNING id, patient_id, mood, title, note, shared_with_professionals,
		          professional_feedback, occurred_at, created_at, updated_at
	`, input.PatientID, input.Mood, input.Title, input.Note,
		input.SharedWithProfessionals, input.OccurredAt).
		Scan(&saved.ID, &saved.PatientID, &saved.Mood, &saved.Title,
			&saved.Note, &saved.SharedWithProfessionals, &feedback,
			&saved.OccurredAt, &saved.CreatedAt, &saved.UpdatedAt)
	if err != nil {
		return DiaryEntry{}, err
	}
	if feedback.Valid {
		saved.ProfessionalFeedback = feedback.String
	}
	_ = s.AddAuditLog(ctx, input.PatientID, input.PatientID, "diary.created", "diary_entry", saved.ID, map[string]any{"shared": input.SharedWithProfessionals})
	return saved, nil
}

// UpdateDiaryEntry memperbarui isi diary milik pasien (mood/title/note).
// Hanya pemilik yang boleh; entry yang di-soft-delete tidak ikut.
func (s *Store) UpdateDiaryEntry(ctx context.Context, patientID, diaryID string, input DiaryEntry) (DiaryEntry, error) {
	if patientID == "" || diaryID == "" {
		return DiaryEntry{}, errors.New("patient_id and diary_id are required")
	}
	if input.Title == "" || input.Note == "" {
		return DiaryEntry{}, errors.New("title and note are required")
	}
	if input.Mood == "" {
		input.Mood = "okay"
	}
	var saved DiaryEntry
	var feedback sql.NullString
	err := s.db.QueryRowContext(ctx, `
		UPDATE diary_entries
		SET mood = $3, title = $4, note = $5, updated_at = now()
		WHERE id = $2 AND patient_id = $1 AND deleted_at IS NULL
		RETURNING id, patient_id, mood, title, note, shared_with_professionals,
		          professional_feedback, occurred_at, created_at, updated_at
	`, patientID, diaryID, input.Mood, input.Title, input.Note).
		Scan(&saved.ID, &saved.PatientID, &saved.Mood, &saved.Title,
			&saved.Note, &saved.SharedWithProfessionals, &feedback,
			&saved.OccurredAt, &saved.CreatedAt, &saved.UpdatedAt)
	if err != nil {
		return DiaryEntry{}, err
	}
	if feedback.Valid {
		saved.ProfessionalFeedback = feedback.String
	}
	_ = s.AddAuditLog(ctx, patientID, patientID, "diary.updated", "diary_entry", saved.ID, nil)
	return saved, nil
}

// DeleteDiaryEntry soft-delete diary milik pasien.
func (s *Store) DeleteDiaryEntry(ctx context.Context, patientID, diaryID string) error {
	if patientID == "" || diaryID == "" {
		return errors.New("patient_id and diary_id are required")
	}
	res, err := s.db.ExecContext(ctx, `
		UPDATE diary_entries
		SET deleted_at = now(), updated_at = now()
		WHERE id = $2 AND patient_id = $1 AND deleted_at IS NULL
	`, patientID, diaryID)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return sql.ErrNoRows
	}
	_ = s.AddAuditLog(ctx, patientID, patientID, "diary.deleted", "diary_entry", diaryID, nil)
	return nil
}

func (s *Store) ListDiaryEntries(ctx context.Context, patientID string, sharedOnly bool, limit int) ([]DiaryEntry, error) {
	rows, err := s.db.QueryContext(ctx, diarySelect+`
		AND d.patient_id = $1 AND ($2 = false OR d.shared_with_professionals)
		ORDER BY d.occurred_at DESC LIMIT $3`, patientID, sharedOnly, historyQueryLimit(limit))
	if err != nil {
		return nil, err
	}
	return scanDiaryEntries(rows)
}

func (s *Store) UpdateDiaryFeedback(ctx context.Context, professionalID, patientID, diaryID, feedback string) (DiaryEntry, error) {
	feedback = strings.TrimSpace(feedback)
	if feedback == "" {
		return DiaryEntry{}, errors.New("feedback is required")
	}
	linked, err := s.ProfessionalLinkedToPatient(ctx, professionalID, patientID)
	if err != nil {
		return DiaryEntry{}, err
	}
	if !linked {
		return DiaryEntry{}, errors.New("professional is not linked to this patient")
	}

	var item DiaryEntry
	var savedFeedback sql.NullString
	err = s.db.QueryRowContext(ctx, `
		UPDATE diary_entries
		SET professional_feedback = $1, updated_at = now()
		WHERE id = $2 AND patient_id = $3
		  AND shared_with_professionals = true AND deleted_at IS NULL
		RETURNING id, patient_id, mood, title, note, shared_with_professionals,
		          professional_feedback, occurred_at, created_at, updated_at
	`, feedback, diaryID, patientID).Scan(&item.ID, &item.PatientID, &item.Mood,
		&item.Title, &item.Note, &item.SharedWithProfessionals, &savedFeedback,
		&item.OccurredAt, &item.CreatedAt, &item.UpdatedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return DiaryEntry{}, errors.New("shared diary entry was not found")
		}
		return DiaryEntry{}, err
	}
	if savedFeedback.Valid {
		item.ProfessionalFeedback = savedFeedback.String
	}
	_ = s.AddAuditLog(ctx, professionalID, patientID, "diary.feedback_updated", "diary_entry", item.ID, nil)
	return item, nil
}

func (s *Store) UpsertMedication(ctx context.Context, input Medication) (Medication, error) {
	saved, err := upsertMedication(ctx, s.db, input)
	if err == nil {
		_ = s.AddAuditLog(ctx, input.PatientID, input.PatientID, "medication.upserted", "medication", saved.ID, nil)
	}
	return saved, err
}

func upsertMedication(ctx context.Context, db sessionDetailWriter, input Medication) (Medication, error) {
	if input.PatientID == "" || input.Name == "" {
		return Medication{}, errors.New("patient_id and name are required")
	}
	if input.Dosage == "" {
		input.Dosage = "0 mg"
	}
	if input.Form == "" {
		input.Form = "Tablet"
	}
	if input.Source == "" {
		input.Source = "patient"
	}
	if err := ValidateMedicationSchedule(input.Schedule); err != nil {
		return Medication{}, err
	}
	if len(input.Schedule) == 0 {
		input.Schedule = json.RawMessage(`{}`)
	}
	var saved Medication
	err := db.QueryRowContext(ctx, `
		INSERT INTO medications (
			patient_id, name, dosage, form, reminder_time, relation_to_meal,
			current_stock, alert_below, source, id, schedule
		)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, COALESCE(NULLIF($10,'')::uuid,gen_random_uuid()),$11)
		ON CONFLICT (id) DO UPDATE SET id=medications.id
		WHERE medications.patient_id=EXCLUDED.patient_id AND medications.name=EXCLUDED.name
		 AND medications.dosage=EXCLUDED.dosage AND medications.form=EXCLUDED.form
		 AND medications.reminder_time=EXCLUDED.reminder_time AND medications.relation_to_meal=EXCLUDED.relation_to_meal
		 AND medications.current_stock=EXCLUDED.current_stock AND medications.alert_below=EXCLUDED.alert_below
		 AND medications.source=EXCLUDED.source AND medications.schedule=EXCLUDED.schedule AND medications.active
		RETURNING id, patient_id, name, dosage, form, reminder_time, relation_to_meal,
		          current_stock, alert_below, source, active, created_at, updated_at, schedule
	`, input.PatientID, input.Name, input.Dosage, input.Form,
		input.ReminderTime, input.RelationToMeal, input.CurrentStock,
		input.AlertBelow, input.Source, input.ID, input.Schedule).
		Scan(&saved.ID, &saved.PatientID, &saved.Name, &saved.Dosage,
			&saved.Form, &saved.ReminderTime, &saved.RelationToMeal,
			&saved.CurrentStock, &saved.AlertBelow, &saved.Source,
			&saved.Active, &saved.CreatedAt, &saved.UpdatedAt, &saved.Schedule)
	if err != nil {
		return Medication{}, err
	}
	return saved, nil
}

// ErrMedicationNotFound dipakai handler untuk membedakan 404 (obat tidak ada
// atau bukan milik pasien ini) dari kegagalan server biasa.
var ErrMedicationNotFound = errors.New("medication not found")

// UpdateMedication memperbarui satu obat milik pasien tertentu.
//
// Filter patient_id WAJIB ikut di klausa WHERE. Tanpa itu, pasien dapat
// mengubah obat milik pasien lain hanya dengan menebak id (IDOR), dan
// profesional dapat menyentuh pasien di luar izinnya.
func (s *Store) UpdateMedication(ctx context.Context, patientID, medicationID string, input Medication, professionalOnly ...bool) (Medication, error) {
	limited := len(professionalOnly) > 0 && professionalOnly[0]
	saved, err := updateMedication(ctx, s.db, patientID, medicationID, input, limited)
	if err == nil {
		_ = s.AddAuditLog(ctx, patientID, patientID, "medication.updated", "medication", saved.ID, nil)
	}
	return saved, err
}

func updateMedication(ctx context.Context, db sessionDetailWriter, patientID, medicationID string, input Medication, limited bool) (Medication, error) {
	if patientID == "" || medicationID == "" || input.Name == "" {
		return Medication{}, errors.New("patient_id, medication_id, and name are required")
	}
	if input.Dosage == "" {
		input.Dosage = "0 mg"
	}
	if input.Form == "" {
		input.Form = "Tablet"
	}
	if err := ValidateMedicationSchedule(input.Schedule); err != nil {
		return Medication{}, err
	}
	if len(input.Schedule) == 0 {
		input.Schedule = json.RawMessage(`{}`)
	}
	var saved Medication
	err := db.QueryRowContext(ctx, `
		UPDATE medications
		SET name = $1, dosage = $2, form = $3, reminder_time = $4,
		    relation_to_meal = $5, current_stock = CASE WHEN $12 THEN current_stock ELSE $6 END,
		    alert_below = $7, source = COALESCE(NULLIF($8, ''), source),
		    schedule = (CASE WHEN $11::jsonb = '{}'::jsonb THEN schedule ELSE $11::jsonb END) - 'stock_half_used'
		        || CASE WHEN $12 AND form = $3 AND schedule->'stock_half_used' = 'true'::jsonb
		           THEN '{"stock_half_used":true}'::jsonb ELSE '{}'::jsonb END,
		    updated_at = now()
		WHERE id = $9 AND patient_id = $10 AND active
		  AND (NOT $13 OR lower(trim(source)) IN ('profesional', 'prescription'))
		RETURNING id, patient_id, name, dosage, form, reminder_time, relation_to_meal,
		          current_stock, alert_below, source, active, created_at, updated_at, schedule
	`, input.Name, input.Dosage, input.Form, input.ReminderTime,
		input.RelationToMeal, input.CurrentStock, input.AlertBelow,
		input.Source, medicationID, patientID, input.Schedule, input.KeepStock, limited).
		Scan(&saved.ID, &saved.PatientID, &saved.Name, &saved.Dosage,
			&saved.Form, &saved.ReminderTime, &saved.RelationToMeal,
			&saved.CurrentStock, &saved.AlertBelow, &saved.Source,
			&saved.Active, &saved.CreatedAt, &saved.UpdatedAt, &saved.Schedule)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return Medication{}, ErrMedicationNotFound
		}
		return Medication{}, err
	}
	return saved, nil
}

// DeleteMedication melakukan soft delete (active = false).
//
// Sengaja tidak DELETE fisik: medication_logs.medication_id memakai
// ON DELETE SET NULL, sehingga riwayat kepatuhan minum obat akan kehilangan
// keterkaitan ke obatnya bila barisnya benar-benar dihapus. ListMedications
// sudah memfilter `active`, jadi obat nonaktif otomatis hilang dari daftar.
func (s *Store) DeleteMedication(ctx context.Context, patientID, medicationID string, professionalOnly ...bool) error {
	if patientID == "" || medicationID == "" {
		return errors.New("patient_id and medication_id are required")
	}
	limited := len(professionalOnly) > 0 && professionalOnly[0]
	res, err := s.db.ExecContext(ctx, `
		UPDATE medications
		SET active = false, updated_at = now()
		WHERE id = $1 AND patient_id = $2 AND active
		  AND (NOT $3 OR lower(trim(source)) IN ('profesional', 'prescription'))
	`, medicationID, patientID, limited)
	if err != nil {
		return err
	}
	aff, _ := res.RowsAffected()
	if aff == 0 {
		return ErrMedicationNotFound
	}
	_ = s.AddAuditLog(ctx, patientID, patientID, "medication.deleted", "medication", medicationID, nil)
	return nil
}

func (s *Store) ListMedications(ctx context.Context, patientID string, limit int) ([]Medication, error) {
	limit = normalizeLimit(limit, 50, 100)
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, patient_id, name, dosage, form, reminder_time, relation_to_meal,
		       current_stock, alert_below, source, active, created_at, updated_at, schedule
		FROM medications
		WHERE patient_id = $1 AND active
		ORDER BY updated_at DESC
		LIMIT $2
	`, patientID, limit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var items []Medication
	for rows.Next() {
		var item Medication
		if err := rows.Scan(&item.ID, &item.PatientID, &item.Name,
			&item.Dosage, &item.Form, &item.ReminderTime,
			&item.RelationToMeal, &item.CurrentStock, &item.AlertBelow,
			&item.Source, &item.Active, &item.CreatedAt, &item.UpdatedAt, &item.Schedule); err != nil {
			return nil, err
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

// CreateMedicationLog menyimpan satu log minum obat DAN menyesuaikan stok.
//
// Dua perubahan ini dibungkus satu transaksi karena keduanya harus konsisten:
// bila log tersimpan tetapi stok gagal diperbarui (atau sebaliknya), angka
// sisa obat di server menjadi salah dan tidak bisa direkonstruksi.
//
// Stok hanya berkurang untuk status yang benar-benar berarti obat masuk
// ('taken' utuh, 'partial' sebagian). Status 'skipped' dan 'missed' tidak
// boleh memotong stok — itu justru inti keluhan pengguna.
func (s *Store) CreateMedicationLog(ctx context.Context, input MedicationLog) (MedicationLog, error) {
	if input.PatientID == "" || input.MedicationName == "" {
		return MedicationLog{}, errors.New("patient_id and medication_name are required")
	}
	if input.Status == "" {
		input.Status = "taken"
	}
	if input.TakenAt.IsZero() {
		input.TakenAt = clock.Now()
	}
	var medicationID any
	if input.MedicationID != "" {
		medicationID = input.MedicationID
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return MedicationLog{}, err
	}
	defer func() { _ = tx.Rollback() }()

	var saved MedicationLog
	var medicationIDOut sql.NullString
	var debit float64
	if input.MedicationID != "" {
		// Serialize every writer for this medication before checking its history.
		// The existing row lock covers retries and simultaneous devices without a new schema.
		var schedule json.RawMessage
		var form string
		if err := tx.QueryRowContext(ctx, `SELECT schedule, form FROM medications WHERE id=$1 AND patient_id=$2 AND active FOR UPDATE`, input.MedicationID, input.PatientID).Scan(&schedule, &form); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return MedicationLog{}, ErrMedicationNotFound
			}
			return MedicationLog{}, err
		}
		if input.Status == "taken" || input.Status == "partial" {
			start, end, dailyLimit := medicationDoseWindow(schedule, input.TakenAt)
			local := input.TakenAt.In(clock.Location())
			day := time.Date(local.Year(), local.Month(), local.Day(), 0, 0, 0, 0, clock.Location())
			// Include exact retries even if the schedule has since changed.
			err := tx.QueryRowContext(ctx, `
				SELECT id, patient_id, medication_id, medication_name, status, taken_at, created_at
				FROM medication_logs
				WHERE patient_id=$1 AND medication_id=$2 AND status IN ('taken','partial')
				  AND (taken_at = $3 OR ($4::boolean AND (
				    (taken_at >= $5 AND taken_at < $6)
				    OR ($7::int > 0 AND taken_at >= $8 AND taken_at < $9 AND (
				      SELECT count(*) FROM medication_logs
				      WHERE patient_id=$1 AND medication_id=$2 AND status IN ('taken','partial')
				         AND taken_at >= $8 AND taken_at < $9
				    ) >= $7)
				  )))
				ORDER BY (taken_at = $3) DESC, taken_at DESC
				LIMIT 1
			`, input.PatientID, input.MedicationID, input.TakenAt, !start.IsZero(), start, end,
				dailyLimit, day, day.AddDate(0, 0, 1)).Scan(&saved.ID, &saved.PatientID, &saved.MedicationID, &saved.MedicationName, &saved.Status, &saved.TakenAt, &saved.CreatedAt)
			if err == nil {
				return saved, nil
			}
			if !errors.Is(err, sql.ErrNoRows) {
				return MedicationLog{}, err
			}
			if start.IsZero() {
				return MedicationLog{}, errors.New("belum ada jadwal minum obat pada waktu ini")
			}
			debit = medicationStockDebit(schedule, form, start)
		}
	}
	err = tx.QueryRowContext(ctx, `
		INSERT INTO medication_logs (
			patient_id, medication_id, medication_name, status, taken_at
		)
		VALUES ($1, $2, $3, $4, $5)
		RETURNING id, patient_id, medication_id, medication_name, status, taken_at, created_at
	`, input.PatientID, medicationID, input.MedicationName, input.Status, input.TakenAt).
		Scan(&saved.ID, &saved.PatientID, &medicationIDOut,
			&saved.MedicationName, &saved.Status, &saved.TakenAt,
			&saved.CreatedAt)
	if err != nil {
		return MedicationLog{}, err
	}

	// GREATEST(... , 0) mencegah stok negatif saat log dicatat melebihi sisa
	// stok. Filter patient_id memastikan log tidak bisa memotong stok obat
	// milik pasien lain.
	if debit > 0 {
		if _, err := tx.ExecContext(ctx, `
			UPDATE medications
			SET current_stock = ceil(remaining),
			    schedule = CASE WHEN remaining <> ceil(remaining)
			        THEN jsonb_set(schedule, '{stock_half_used}', 'true'::jsonb)
			        ELSE schedule - 'stock_half_used' END,
			    updated_at = now()
			FROM (SELECT GREATEST(current_stock - $3::numeric -
			  CASE WHEN schedule->'stock_half_used' = 'true'::jsonb THEN 0.5 ELSE 0 END, 0) AS remaining
			  FROM medications WHERE id = $1) balance
			WHERE id = $1 AND patient_id = $2 AND active
		`, input.MedicationID, input.PatientID, debit); err != nil {
			return MedicationLog{}, err
		}
	}

	if err := tx.Commit(); err != nil {
		return MedicationLog{}, err
	}

	if medicationIDOut.Valid {
		saved.MedicationID = medicationIDOut.String
	}
	_ = s.AddAuditLog(ctx, input.PatientID, input.PatientID, "medication_log.created", "medication_log", saved.ID, nil)
	return saved, nil
}

func (s *Store) ListMedicationLogs(ctx context.Context, patientID string, limit int) ([]MedicationLog, error) {
	sqlLimit := historyQueryLimit(limit)
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, patient_id, medication_id, medication_name, status, taken_at, created_at
		FROM medication_logs
		WHERE patient_id = $1
		ORDER BY taken_at DESC
		LIMIT $2
	`, patientID, sqlLimit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var items []MedicationLog
	for rows.Next() {
		var item MedicationLog
		var medicationID sql.NullString
		if err := rows.Scan(&item.ID, &item.PatientID, &medicationID,
			&item.MedicationName, &item.Status, &item.TakenAt,
			&item.CreatedAt); err != nil {
			return nil, err
		}
		if medicationID.Valid {
			item.MedicationID = medicationID.String
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

func (s *Store) GetPatientDataConsent(ctx context.Context, patientID, professionalID string) (PatientDataConsent, error) {
	// Kolom opsional (share_goals/share_diary_checkin/share_therapy_records)
	// dideteksi lebih dulu: DB yang migrasinya belum lengkap tetap bisa dibaca.
	// Pemeriksaan WAJIB dibatasi `table_schema = current_schema()` — tanpa itu,
	// kolom bernama sama di schema lain (mis. sisa schema test) membuat query
	// menyebut kolom yang tidak ada di schema aktif dan seluruh pembacaan
	// consent gagal.
	var consent PatientDataConsent
	err := s.db.QueryRowContext(ctx, `
		SELECT patient_id, professional_id, share_screenings, share_mood_diary,
		       share_medications, share_timeline, share_health_record,
		       CASE WHEN EXISTS (SELECT 1 FROM information_schema.columns
		           WHERE table_schema = current_schema() AND table_name = 'patient_data_consents' AND column_name = 'share_goals')
		            THEN share_goals ELSE true END,
		       CASE WHEN EXISTS (SELECT 1 FROM information_schema.columns
		           WHERE table_schema = current_schema() AND table_name = 'patient_data_consents' AND column_name = 'share_diary_checkin')
		            THEN share_diary_checkin ELSE share_mood_diary END,
		       CASE WHEN EXISTS (SELECT 1 FROM information_schema.columns
		           WHERE table_schema = current_schema() AND table_name = 'patient_data_consents' AND column_name = 'share_therapy_records')
		            THEN share_therapy_records ELSE false END,
		       updated_at
		FROM patient_data_consents WHERE patient_id = $1 AND professional_id = $2
	`, patientID, professionalID).Scan(&consent.PatientID, &consent.ProfessionalID,
		&consent.ShareScreenings, &consent.ShareMoodDiary,
		&consent.ShareMedications, &consent.ShareTimeline,
		&consent.ShareHealthRecord, &consent.ShareGoals, &consent.ShareDiaryCheckin,
		&consent.ShareTherapyRecords, &consent.UpdatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		// Belum ada baris consent = belum ada izin (default MATI).
		consent = PatientDataConsent{
			PatientID: patientID, ProfessionalID: professionalID,
		}
		return consent, nil
	}
	return consent, err
}

func (s *Store) UpdatePatientDataConsent(ctx context.Context, consent PatientDataConsent) (PatientDataConsent, error) {
	return s.SavePatientDataConsent(ctx, consent, &consent.ShareTimeline)
}

// Omitted Timeline stays unchanged for an existing pair and defaults off for a new pair.
func (s *Store) SavePatientDataConsent(ctx context.Context, consent PatientDataConsent, timeline *bool) (PatientDataConsent, error) {
	// Kolom share_goals/share_diary_checkin (migrasi 006) dan
	// share_therapy_records (migrasi 023) mungkin belum ada di DB yang
	// migrasinya belum lengkap — deteksi kolom dulu agar update tetap jalan
	// dengan kolom yang tersedia. Seperti di GetPatientDataConsent, deteksi
	// dibatasi schema aktif (`table_schema = current_schema()`).
	hasGoals, hasDiary, hasTherapy := false, false, false
	_ = s.db.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM information_schema.columns
		WHERE table_schema = current_schema() AND table_name = 'patient_data_consents' AND column_name = 'share_goals')`).Scan(&hasGoals)
	_ = s.db.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM information_schema.columns
		WHERE table_schema = current_schema() AND table_name = 'patient_data_consents' AND column_name = 'share_diary_checkin')`).Scan(&hasDiary)
	_ = s.db.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM information_schema.columns
		WHERE table_schema = current_schema() AND table_name = 'patient_data_consents' AND column_name = 'share_therapy_records')`).Scan(&hasTherapy)
	cols := "patient_id, professional_id, share_screenings, share_mood_diary, share_medications, share_timeline, share_health_record"
	vals := "$1, $2, $3, $4, $5, COALESCE($6::boolean, false), $7"
	setClause := `share_screenings = EXCLUDED.share_screenings,
		    share_mood_diary = EXCLUDED.share_mood_diary,
		    share_medications = EXCLUDED.share_medications,
		    share_timeline = COALESCE($6::boolean, patient_data_consents.share_timeline),
		    share_health_record = EXCLUDED.share_health_record`
	returnCols := `patient_id, professional_id, share_screenings, share_mood_diary,
		          share_medications, share_timeline, share_health_record`
	args := []any{consent.PatientID, consent.ProfessionalID, consent.ShareScreenings,
		consent.ShareMoodDiary, consent.ShareMedications, timeline,
		consent.ShareHealthRecord}
	// Placeholder dihitung dari jumlah argumen: kolom opsional (migrasi 006/023)
	// bisa ada atau tidak di DB, jadi nomor $n tidak boleh di-hardcode.
	nextPlaceholder := func() string { return fmt.Sprintf("$%d", len(args)+1) }
	if hasGoals {
		cols += ", share_goals"
		vals += ", " + nextPlaceholder()
		setClause += ", share_goals = EXCLUDED.share_goals"
		returnCols += ", share_goals"
		args = append(args, consent.ShareGoals)
	}
	if hasDiary {
		cols += ", share_diary_checkin"
		vals += ", " + nextPlaceholder()
		setClause += ", share_diary_checkin = EXCLUDED.share_diary_checkin"
		returnCols += ", share_diary_checkin"
		args = append(args, consent.ShareMoodDiary)
	}
	if hasTherapy {
		cols += ", share_therapy_records"
		vals += ", " + nextPlaceholder()
		setClause += ", share_therapy_records = EXCLUDED.share_therapy_records"
		returnCols += ", share_therapy_records"
		args = append(args, consent.ShareTherapyRecords)
	}
	var saved PatientDataConsent
	saved.ShareGoals = consent.ShareGoals
	saved.ShareDiaryCheckin = consent.ShareMoodDiary
	saved.ShareTherapyRecords = consent.ShareTherapyRecords
	q := `INSERT INTO patient_data_consents (` + cols + `)
		VALUES (` + vals + `)
		ON CONFLICT (patient_id, professional_id) DO UPDATE
		SET ` + setClause + `, updated_at = now()
		RETURNING ` + returnCols + `, updated_at`
	scanArgs := []any{&saved.PatientID, &saved.ProfessionalID, &saved.ShareScreenings,
		&saved.ShareMoodDiary, &saved.ShareMedications,
		&saved.ShareTimeline, &saved.ShareHealthRecord}
	if hasGoals {
		scanArgs = append(scanArgs, &saved.ShareGoals)
	}
	if hasDiary {
		scanArgs = append(scanArgs, &saved.ShareDiaryCheckin)
	}
	if hasTherapy {
		scanArgs = append(scanArgs, &saved.ShareTherapyRecords)
	}
	scanArgs = append(scanArgs, &saved.UpdatedAt)
	err := s.db.QueryRowContext(ctx, q, args...).Scan(scanArgs...)
	if err != nil {
		return PatientDataConsent{}, err
	}
	_ = s.AddAuditLog(ctx, consent.PatientID, consent.PatientID, "privacy_consent.updated", "patient_data_consent", consent.ProfessionalID, nil)
	return saved, nil
}

func (s *Store) ListTimelineEvents(ctx context.Context, patientID, professionalID string, limit int) ([]TimelineEvent, error) {
	limit = normalizeLimit(limit, 30, 100)
	events := make([]TimelineEvent, 0)

	screenings, err := s.ListScreeningSessions(ctx, patientID, limit)
	if err != nil {
		return nil, err
	}
	for _, item := range screenings {
		events = append(events, TimelineEvent{
			ID:        item.ID,
			PatientID: item.PatientID,
			Type:      "screening",
			Title:     "Screening " + item.OverallLevel,
			Body:      fmt.Sprintf("PHQ-9 %d, GAD-7 %d", item.Bundle.PHQ9.Score, item.Bundle.GAD7.Score),
			Metadata: map[string]any{
				"overall_level": item.OverallLevel,
				"crisis_flag":   item.CrisisFlag,
			},
			CreatedAt: item.CreatedAt,
		})
	}

	moods, err := s.ListMoodCheckins(ctx, patientID, limit)
	if err != nil {
		return nil, err
	}
	for _, item := range moods {
		events = append(events, TimelineEvent{ID: item.ID, PatientID: item.PatientID, Type: "mood", Title: "Mood " + item.Mood, Body: item.Note, Metadata: map[string]any{"energy": item.Energy, "anxiety": item.Anxiety}, CreatedAt: item.OccurredAt})
	}

	var diaries []DiaryEntry
	if professionalID == "" {
		diaries, err = s.ListDiaryEntries(ctx, patientID, false, limit)
	} else {
		diaries, err = s.ListDiaryEntriesForProfessional(ctx, patientID, professionalID, limit)
	}
	if err != nil {
		return nil, err
	}
	for _, item := range diaries {
		events = append(events, TimelineEvent{ID: item.ID, PatientID: item.PatientID, Type: "diary", Title: item.Title, Body: item.Note, Metadata: map[string]any{"mood": item.Mood}, CreatedAt: item.OccurredAt})
	}

	followUps, err := s.ListFollowUpMessages(ctx, patientID, "", "patient", limit)
	if err != nil {
		return nil, err
	}
	for _, item := range followUps {
		events = append(events, TimelineEvent{ID: item.ID, PatientID: item.PatientID, Type: "follow_up", Title: "Follow-up profesional", Body: item.Body, Metadata: map[string]any{"professional_id": item.ProfessionalID}, CreatedAt: item.CreatedAt})
	}

	logs, err := s.ListMedicationLogs(ctx, patientID, limit)
	if err != nil {
		return nil, err
	}
	for _, item := range logs {
		events = append(events, TimelineEvent{ID: item.ID, PatientID: item.PatientID, Type: "medication_log", Title: "Obat " + item.Status, Body: item.MedicationName, Metadata: map[string]any{"status": item.Status}, CreatedAt: item.TakenAt})
	}

	sort.Slice(events, func(i, j int) bool {
		return events[i].CreatedAt.After(events[j].CreatedAt)
	})
	if len(events) > limit {
		events = events[:limit]
	}
	return events, nil
}

func (s *Store) AddAuditLog(ctx context.Context, actorID, patientID, action, entityType, entityID string, metadata map[string]any) error {
	if action == "" || entityType == "" {
		return errors.New("action and entity_type are required")
	}
	if metadata == nil {
		metadata = map[string]any{}
	}
	raw, err := json.Marshal(metadata)
	if err != nil {
		return err
	}
	var actor any
	if strings.TrimSpace(actorID) != "" {
		actor = strings.TrimSpace(actorID)
	}
	var patient any
	if strings.TrimSpace(patientID) != "" {
		patient = strings.TrimSpace(patientID)
	}
	var entity any
	if strings.TrimSpace(entityID) != "" {
		entity = strings.TrimSpace(entityID)
	}
	_, err = s.db.ExecContext(ctx, `
		INSERT INTO audit_logs (actor_id, patient_id, action, entity_type, entity_id, metadata)
		VALUES ($1, $2, $3, $4, $5, $6)
	`, actor, patient, action, entityType, entity, raw)
	return err
}

func (s *Store) ListAuditLogs(ctx context.Context, patientID string, limit int) ([]AuditLog, error) {
	limit = normalizeLimit(limit, 50, 200)
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, actor_id, patient_id, action, entity_type, entity_id, metadata::text, created_at
		FROM audit_logs
		WHERE patient_id = $1
		ORDER BY created_at DESC
		LIMIT $2
	`, patientID, limit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var logs []AuditLog
	for rows.Next() {
		var log AuditLog
		var actorID, patientIDValue, entityID sql.NullString
		var metadata string
		if err := rows.Scan(&log.ID, &actorID, &patientIDValue, &log.Action,
			&log.EntityType, &entityID, &metadata, &log.CreatedAt); err != nil {
			return nil, err
		}
		if actorID.Valid {
			log.ActorID = actorID.String
		}
		if patientIDValue.Valid {
			log.PatientID = patientIDValue.String
		}
		if entityID.Valid {
			log.EntityID = entityID.String
		}
		_ = json.Unmarshal([]byte(metadata), &log.Metadata)
		if log.Metadata == nil {
			log.Metadata = map[string]any{}
		}
		logs = append(logs, log)
	}
	return logs, rows.Err()
}

func (s *Store) CreateNotification(ctx context.Context, input Notification) (Notification, error) {
	if input.UserID == "" || input.Type == "" || input.Title == "" || input.Body == "" {
		return Notification{}, errors.New("user_id, type, title, and body are required")
	}
	if input.Data == nil {
		input.Data = map[string]string{}
	}
	data, err := json.Marshal(input.Data)
	if err != nil {
		return Notification{}, err
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Notification{}, err
	}
	defer func() { _ = tx.Rollback() }()
	if key := input.Data["event_key"]; key != "" {
		if _, err := tx.ExecContext(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))`, input.UserID+":"+input.Type+":"+key); err != nil {
			return Notification{}, err
		}
		var exists bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (
   SELECT 1 FROM notifications WHERE user_id=$1 AND type=$2 AND data->>'event_key'=$3
  )`, input.UserID, input.Type, key).Scan(&exists); err != nil {
			return Notification{}, err
		}
		if exists {
			return Notification{}, nil
		}
	}
	var notification Notification
	err = tx.QueryRowContext(ctx, `
		INSERT INTO notifications (user_id, type, title, body, data)
		VALUES ($1, $2, $3, $4, $5)
		RETURNING id, user_id, type, title, body, status, created_at, sent_at, read_at
	`, input.UserID, input.Type, input.Title, input.Body, data).
		Scan(&notification.ID, &notification.UserID, &notification.Type,
			&notification.Title, &notification.Body, &notification.Status,
			&notification.CreatedAt, &notification.SentAt, &notification.ReadAt)
	if err != nil {
		return Notification{}, err
	}
	notification.Data = input.Data

	// Push hanya bila tidak ditekan. Digest / jenis low-priority menyetel
	// SuppressPush agar pasien tidak menerima ledakan push duplikat; notifikasi
	// tetap ada in-app.
	if !input.SuppressPush {
		// Give the receiving chat a short window to acknowledge the live message.
		waitSeconds := 0
		if input.Data["event_key"] != "" && (input.Type == "chat_message" || input.Type == "patient_consultation_message") {
			waitSeconds = 1
		}
		_, err = tx.ExecContext(ctx, `
			INSERT INTO notification_outbox (notification_id, provider, next_attempt_at)
			VALUES ($1, 'fcm', now() + make_interval(secs => $2))
		`, notification.ID, waitSeconds)
		if err != nil {
			return Notification{}, err
		}
	}

	if err := tx.Commit(); err != nil {
		return Notification{}, err
	}
	return notification, nil
}

// GetUserRole mengembalikan peran (role::text) seorang pengguna. Dipakai untuk
// menerapkan kebijakan push per-role di lapisan server tanpa memuat seluruh
// baris user.
func (s *Store) GetUserRole(ctx context.Context, userID string) (string, error) {
	userID = strings.TrimSpace(userID)
	if userID == "" {
		return "", errors.New("user_id is required")
	}
	var role string
	err := s.db.QueryRowContext(ctx, `SELECT role::text FROM users WHERE id = $1`, userID).Scan(&role)
	return role, err
}

// UpsertDailyDigest menggabungkan notifikasi berprioritas rendah menjadi SATU
// baris digest per (user, jenis, profesional, hari WIB), sehingga pasien tidak
// dibanjiri notifikasi duplikat. Bila baris hari ini sudah ada, penghitung di
// data->>'digest_count' dinaikkan, body disusun ulang lewat formatBody(count),
// dan created_at dimajukan agar baris naik ke atas. TIDAK pernah membuat baris
// notification_outbox (digest = in-app saja, tanpa push).
//
// Aman terhadap webhook bersamaan: satu pernyataan INSERT ... ON CONFLICT
// memakai indeks unik (migrasi 028) pada
// (user_id, type, (data->>'professional_id'), (data->>'digest_day')).
//
// formatBody dipanggil HANYA saat terjadi konflik (count > 1) untuk menyusun
// teks body baru yang mencerminkan jumlah; pada penyisipan pertama, input.Body
// dipakai apa adanya (sudah berisi versi count = 1).
func (s *Store) UpsertDailyDigest(ctx context.Context, input Notification, formatBody func(count int) string) (Notification, error) {
	if input.UserID == "" || input.Type == "" || input.Title == "" || input.Body == "" {
		return Notification{}, errors.New("user_id, type, title, and body are required")
	}
	if formatBody == nil {
		formatBody = func(int) string { return input.Body }
	}
	if input.Data == nil {
		input.Data = map[string]string{}
	}
	if _, ok := input.Data["professional_id"]; !ok {
		input.Data["professional_id"] = ""
	}
	input.Data["digest_day"] = clock.Now().Format("2006-01-02")
	input.Data["digest_count"] = "1"
	data, err := json.Marshal(input.Data)
	if err != nil {
		return Notification{}, err
	}

	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Notification{}, err
	}
	defer func() { _ = tx.Rollback() }()

	var out Notification
	var rawData string
	var count int
	err = tx.QueryRowContext(ctx, `
		INSERT INTO notifications (user_id, type, title, body, data)
		VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (user_id, type, (data->>'professional_id'), (data->>'digest_day'))
		DO UPDATE SET
			data = notifications.data || jsonb_build_object(
				'digest_count',
				((COALESCE((notifications.data->>'digest_count')::int, 1) + 1)::text)
			),
			created_at = now()
		RETURNING id, user_id, type, title, body, data::text, status,
		          created_at, sent_at, read_at, (data->>'digest_count')::int
	`, input.UserID, input.Type, input.Title, input.Body, data).
		Scan(&out.ID, &out.UserID, &out.Type, &out.Title, &out.Body, &rawData,
			&out.Status, &out.CreatedAt, &out.SentAt, &out.ReadAt, &count)
	if err != nil {
		return Notification{}, err
	}
	// Konflik (count > 1): body masih versi lama, susun ulang dengan hitungan
	// baru agar terbaca natural ("3 pembaruan ... dari ...").
	if count > 1 {
		if newBody := formatBody(count); newBody != "" {
			err = tx.QueryRowContext(ctx, `
				UPDATE notifications SET body = $2 WHERE id = $1
				RETURNING id, user_id, type, title, body, data::text, status,
				          created_at, sent_at, read_at
			`, out.ID, newBody).
				Scan(&out.ID, &out.UserID, &out.Type, &out.Title, &out.Body, &rawData,
					&out.Status, &out.CreatedAt, &out.SentAt, &out.ReadAt)
			if err != nil {
				return Notification{}, err
			}
		}
	}
	if err := json.Unmarshal([]byte(rawData), &out.Data); err != nil {
		return Notification{}, err
	}
	if out.Data == nil {
		out.Data = map[string]string{}
	}
	if err := tx.Commit(); err != nil {
		return Notification{}, err
	}
	return out, nil
}

func (s *Store) ListNotifications(ctx context.Context, userID string, limit int) ([]Notification, error) {
	limit = normalizeLimit(limit, 30, 100)
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, user_id, type, title, body, data::text, status,
		       created_at, sent_at, read_at
		FROM notifications
		WHERE user_id = $1 AND type NOT IN ('therapy_shared', 'chat_message', 'patient_consultation_message')
		ORDER BY created_at DESC
		LIMIT $2
	`, userID, limit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	items := make([]Notification, 0)
	for rows.Next() {
		var item Notification
		var rawData string
		var sentAt, readAt sql.NullTime
		if err := rows.Scan(&item.ID, &item.UserID, &item.Type, &item.Title,
			&item.Body, &rawData, &item.Status, &item.CreatedAt, &sentAt,
			&readAt); err != nil {
			return nil, err
		}
		if err := json.Unmarshal([]byte(rawData), &item.Data); err != nil {
			return nil, err
		}
		if item.Data == nil {
			item.Data = map[string]string{}
		}
		if sentAt.Valid {
			item.SentAt = &sentAt.Time
		}
		if readAt.Valid {
			item.ReadAt = &readAt.Time
		}
		items = append(items, item)
	}
	return items, rows.Err()
}

func (s *Store) MarkNotificationRead(ctx context.Context, userID, notificationID string) (Notification, error) {
	var item Notification
	var rawData string
	var sentAt, readAt sql.NullTime
	err := s.db.QueryRowContext(ctx, `
		UPDATE notifications
		SET read_at = COALESCE(read_at, now())
		WHERE id = $1 AND user_id = $2
		RETURNING id, user_id, type, title, body, data::text, status,
		          created_at, sent_at, read_at
	`, notificationID, userID).Scan(&item.ID, &item.UserID, &item.Type,
		&item.Title, &item.Body, &rawData, &item.Status, &item.CreatedAt,
		&sentAt, &readAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return Notification{}, errors.New("notification was not found")
		}
		return Notification{}, err
	}
	if err := json.Unmarshal([]byte(rawData), &item.Data); err != nil {
		return Notification{}, err
	}
	if sentAt.Valid {
		item.SentAt = &sentAt.Time
	}
	if readAt.Valid {
		item.ReadAt = &readAt.Time
	}
	return item, nil
}

func (s *Store) MarkAllNotificationsRead(ctx context.Context, userID string) (int64, error) {
	result, err := s.db.ExecContext(ctx, `
		UPDATE notifications
		SET read_at = now()
		WHERE user_id = $1 AND read_at IS NULL
		  AND type NOT IN ('therapy_shared', 'chat_message', 'patient_consultation_message')
	`, userID)
	if err != nil {
		return 0, err
	}
	return result.RowsAffected()
}

func (s *Store) EnabledDeviceTokens(ctx context.Context, userID string) ([]string, error) {
	// DISTINCT: satu pengguna bisa punya beberapa baris token yang sama
	// (reinstall/perangkat lama) — kirim sekali per token agar tidak ada
	// notifikasi ganda. Token basi (>180 hari tak terlihat) dilewati.
	rows, err := s.db.QueryContext(ctx, `
		SELECT DISTINCT token
		FROM device_tokens
		WHERE user_id = $1 AND enabled
		  AND (last_seen_at IS NULL OR last_seen_at > now() - interval '180 days')
		ORDER BY token
	`, userID)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var tokens []string
	for rows.Next() {
		var token string
		if err := rows.Scan(&token); err != nil {
			return nil, err
		}
		tokens = append(tokens, token)
	}
	return tokens, rows.Err()
}

// DisableDeviceToken menonaktifkan satu token perangkat yang sudah tidak
// valid (mis. FCM melaporkan unregistered). Idempoten.
func (s *Store) DisableDeviceToken(ctx context.Context, token string) error {
	_, err := s.db.ExecContext(ctx, `
		UPDATE device_tokens
		SET enabled = false
		WHERE token = $1
	`, token)
	return err
}

// NotificationExistsForSession melaporkan apakah notifikasi jenis `kind`
// untuk sesi `sessionID` sudah pernah dibuat untuk `userID`. Dipakai untuk
// menahan notifikasi sesi agar hanya dibuat sekali per sesi per pengguna.
func (s *Store) NotificationExistsForSession(ctx context.Context, userID, kind, sessionID string) (bool, error) {
	var exists bool
	err := s.db.QueryRowContext(ctx, `
		SELECT EXISTS (
			SELECT 1 FROM notifications
			WHERE user_id = $1 AND type = $2 AND data->>'session_id' = $3
		)
	`, userID, kind, sessionID).Scan(&exists)
	if err != nil {
		return false, err
	}
	return exists, nil
}

func (s *Store) AcquireOutboxJobs(ctx context.Context, limit int) ([]OutboxJob, error) {
	rows, err := s.db.QueryContext(ctx, `
		WITH next_jobs AS (
			SELECT o.id
			FROM notification_outbox o
			JOIN notifications n ON n.id = o.notification_id
			WHERE o.delivered_at IS NULL AND n.status = 'pending'
			  AND o.attempts < 5
			  AND o.next_attempt_at <= now()
			  AND (o.locked_at IS NULL OR o.locked_at < now() - interval '2 minutes')
			ORDER BY o.next_attempt_at
			LIMIT $1
			FOR UPDATE OF o SKIP LOCKED
		),
		locked AS (
			UPDATE notification_outbox o
			SET locked_at = now(), attempts = o.attempts + 1
			FROM next_jobs
			WHERE o.id = next_jobs.id
			RETURNING o.id, o.notification_id, o.attempts
		)
		SELECT locked.id, locked.notification_id, locked.attempts,
		       n.user_id, n.title, n.body, n.data::text
		FROM locked
		JOIN notifications n ON n.id = locked.notification_id
	`, limit)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var jobs []OutboxJob
	for rows.Next() {
		var job OutboxJob
		var rawData string
		if err := rows.Scan(&job.ID, &job.NotificationID, &job.Attempts, &job.UserID, &job.Title, &job.Body, &rawData); err != nil {
			return nil, err
		}
		if err := json.Unmarshal([]byte(rawData), &job.Data); err != nil {
			return nil, err
		}
		jobs = append(jobs, job)
	}
	return jobs, rows.Err()
}

// Recheck persisted policy at dispatch: queued jobs can outlive sessions and
// older releases may have enqueued kinds that are now in-app only.
func (s *Store) OutboxPushAllowed(ctx context.Context, jobID string) (bool, error) {
	var kind, role, patientID, professionalID, recipientID, senderID string
	err := s.db.QueryRowContext(ctx, `
		SELECT n.type, u.role::text, COALESCE(n.data->>'patient_id',''),
		       COALESCE(n.data->>'professional_id',''), n.user_id::text, COALESCE(n.data->>'sender_id','')
		FROM notification_outbox o
		JOIN notifications n ON n.id=o.notification_id
		JOIN users u ON u.id=n.user_id
		WHERE o.id=$1 AND o.delivered_at IS NULL AND n.status='pending'
		  AND n.type <> 'chat_message' AND n.data->>'kind'=n.type
		  AND n.data->>'device_event'='1' AND n.created_at > now() - interval '2 minutes'
	`, jobID).Scan(&kind, &role, &patientID, &professionalID, &recipientID, &senderID)
	if err == nil {
		if !DevicePushAllowed(role, kind) {
			return false, nil
		}
		if kind == "patient_consultation_message" {
			if patientID == "" || patientID != senderID || professionalID != recipientID {
				return false, nil
			}
			access, accessErr := s.ChatAccessFor(ctx, patientID, professionalID, "patient")
			return accessErr == nil && (access.InSession || access.NextSession != nil || access.ActivePackage), accessErr
		}
		return true, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	var allowed bool
	err = s.db.QueryRowContext(ctx, `
		SELECT EXISTS (
			SELECT 1 FROM notification_outbox o
			JOIN notifications n ON n.id = o.notification_id
			JOIN users u ON u.id = n.user_id
			JOIN care_sessions cs ON cs.id::text = n.data->>'session_id'
			WHERE o.id = $1 AND o.delivered_at IS NULL AND n.status = 'pending'
			  AND n.type = 'chat_message' AND n.data->>'kind' = 'chat_message'
			  AND n.created_at > now() - interval '2 minutes'
			  AND cs.status = 'scheduled'
			  AND now() >= cs.scheduled_at - interval '10 minutes'
			  AND now() < cs.scheduled_at + make_interval(mins => cs.duration_minutes)
			  AND n.data->>'patient_id' = cs.patient_id::text
			  AND n.data->>'professional_id' = cs.professional_id::text
			  AND ((u.role = 'patient' AND n.user_id = cs.patient_id
			        AND n.data->>'sender_id' = cs.professional_id::text)
			    OR (u.role = 'professional' AND n.user_id = cs.professional_id
			        AND n.data->>'sender_id' = cs.patient_id::text))
		)
	`, jobID).Scan(&allowed)
	return allowed, err
}

// SuppressDisplayedChat retires only the push addressed to the authenticated
// receiver for the exact message displayed in their foreground conversation.
func (s *Store) SuppressDisplayedChat(ctx context.Context, receiverID, senderID, messageID string) error {
	_, err := s.db.ExecContext(ctx, `
		UPDATE notification_outbox o
		SET delivered_at=now(), locked_at=NULL, last_error=NULL
		FROM notifications n
		WHERE o.notification_id=n.id AND o.delivered_at IS NULL
		  AND n.user_id=$1 AND n.type IN ('chat_message','patient_consultation_message')
		  AND n.data->>'sender_id'=$2 AND n.data->>'event_key'=$3
		  AND n.created_at > now() - interval '2 minutes'
	`, receiverID, senderID, messageID)
	return err
}

// Retire transport work while retaining the in-app notification unchanged.
func (s *Store) MarkOutboxSuppressed(ctx context.Context, jobID string) error {
	_, err := s.db.ExecContext(ctx, `UPDATE notification_outbox
		SET delivered_at = now(), locked_at = NULL, last_error = NULL
		WHERE id = $1 AND delivered_at IS NULL`, jobID)
	return err
}

func (s *Store) MarkOutboxDelivered(ctx context.Context, jobID string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	var notificationID string
	err = tx.QueryRowContext(ctx, `
		UPDATE notification_outbox
		SET delivered_at = now(), locked_at = NULL, last_error = NULL
		WHERE id = $1
		RETURNING notification_id
	`, jobID).Scan(&notificationID)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `
		UPDATE notifications
		SET status = 'sent', sent_at = now()
		WHERE id = $1
	`, notificationID)
	if err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) MarkOutboxFailed(ctx context.Context, jobID, message string, retryAt time.Time, terminal bool) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	var notificationID string
	err = tx.QueryRowContext(ctx, `
		UPDATE notification_outbox
		SET locked_at = NULL, last_error = $2, next_attempt_at = $3
		WHERE id = $1
		RETURNING notification_id
	`, jobID, message, retryAt).Scan(&notificationID)
	if err != nil {
		return err
	}
	if terminal {
		_, err = tx.ExecContext(ctx, `
			UPDATE notifications
			SET status = 'failed'
			WHERE id = $1
		`, notificationID)
		if err != nil {
			return err
		}
	}
	return tx.Commit()
}

func durationInterval(duration time.Duration) string {
	seconds := int64(duration.Seconds())
	if seconds < 1 {
		seconds = 1
	}
	return fmt.Sprintf("%d seconds", seconds)
}

// Explicit zero requests complete patient-owned history; SQL LIMIT NULL is unbounded.
func historyQueryLimit(value int) any {
	if value == 0 {
		return nil
	}
	return normalizeLimit(value, 20, 100)
}

func normalizeLimit(value, fallback, max int) int {
	if value <= 0 {
		return fallback
	}
	if value > max {
		return max
	}
	return value
}

type ChatMessage struct {
	ID             string          `json:"id"`
	PatientID      string          `json:"patient_id"`
	ProfessionalID string          `json:"professional_id"`
	SenderID       string          `json:"sender_id"`
	SenderName     string          `json:"sender_name"`
	Text           string          `json:"text"`
	Kind           string          `json:"kind"`
	Metadata       json.RawMessage `json:"metadata,omitempty"`
	CreatedAt      time.Time       `json:"created_at"`
}

var validChatKinds = map[string]bool{
	"text": true, "summary": true, "assessment": true, "prescription": true,
	"goals": true, "habits": true, "diary": true, "progress": true, "file": true, "voice": true,
	// "worksheet": kartu worksheet terapi (ABCDE, grounding, dll.) yang
	// dibagikan pasien. Tanpa entri ini kind dinormalisasi jadi "text"
	// sehingga kartu ringkasan di chat tidak pernah muncul.
	"worksheet": true, "assessment_request": true, "therapy_request": true, "session_summary": true, "attachment": true, "session_follow_up": true,
}

func normalizeChatKind(kind string) string {
	k := strings.ToLower(strings.TrimSpace(kind))
	if validChatKinds[k] {
		return k
	}
	return "text"
}

func (s *Store) CreateChatMessage(ctx context.Context, msg ChatMessage) (ChatMessage, error) {
	if strings.EqualFold(strings.TrimSpace(msg.Kind), "session_cancellation") {
		return ChatMessage{}, errors.New("kartu pembatalan hanya dibuat saat sesi dibatalkan")
	}
	msg.Text = strings.TrimSpace(msg.Text)
	msg.SenderName = strings.TrimSpace(msg.SenderName)
	msg.Kind = normalizeChatKind(msg.Kind)
	// Pesan terstruktur (share) boleh tanpa teks bila ada metadata.
	hasMetadata := len(msg.Metadata) > 0 && string(msg.Metadata) != "null"
	if msg.Kind == "diary" {
		var fields map[string]json.RawMessage
		if err := json.Unmarshal(msg.Metadata, &fields); err != nil {
			return ChatMessage{}, errors.New("perbarui aplikasi untuk membagikan diary")
		}
		var diaryID string
		if err := json.Unmarshal(fields["diary_id"], &diaryID); err != nil ||
			!ValidClinicalClientID(diaryID) || msg.SenderID != msg.PatientID {
			return ChatMessage{}, errors.New("perbarui aplikasi untuk membagikan diary")
		}
		entry, err := s.GetDiaryEntryForProfessional(ctx, msg.ProfessionalID, diaryID)
		if err != nil || entry.PatientID != msg.PatientID {
			return ChatMessage{}, errors.New("diary belum dibagikan ke profesional ini")
		}
		msg.Text = "Diary dibagikan"
		msg.Metadata, _ = json.Marshal(map[string]string{"diary_id": strings.ToLower(diaryID)})
	}
	if msg.ID == "" || msg.PatientID == "" || msg.ProfessionalID == "" || msg.SenderID == "" {
		return ChatMessage{}, errors.New("id, patient_id, professional_id, and sender_id are required")
	}
	if msg.Text == "" && !hasMetadata {
		return ChatMessage{}, errors.New("text is required")
	}
	if len(msg.Text) > 5000 {
		msg.Text = msg.Text[:5000]
	}
	if !hasMetadata {
		msg.Metadata = nil
	}
	sentAt := clock.Now().Truncate(time.Microsecond)
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return ChatMessage{}, err
	}
	defer func() { _ = tx.Rollback() }()
	sessionID, attendanceRole, err := lockChatAttendanceSession(ctx, tx, msg, sentAt)
	if err != nil {
		return ChatMessage{}, err
	}
	var saved ChatMessage
	err = tx.QueryRowContext(ctx, `
		INSERT INTO chat_messages (id, patient_id, professional_id, sender_id, sender_name, text, kind, attachment_meta, created_at)
		VALUES ($1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9)
		ON CONFLICT(id) DO UPDATE SET id=chat_messages.id
		WHERE chat_messages.deleted_at IS NULL
		 AND chat_messages.patient_id=EXCLUDED.patient_id AND chat_messages.professional_id=EXCLUDED.professional_id
		 AND chat_messages.sender_id=EXCLUDED.sender_id AND chat_messages.text=EXCLUDED.text AND chat_messages.kind=EXCLUDED.kind
		 AND (CASE WHEN chat_messages.sender_id=chat_messages.professional_id AND chat_messages.kind IN ('goals','session_summary') THEN chat_messages.attachment_meta - 'goals' ELSE chat_messages.attachment_meta END)
		 IS NOT DISTINCT FROM (CASE WHEN EXCLUDED.sender_id=EXCLUDED.professional_id AND EXCLUDED.kind IN ('goals','session_summary') THEN EXCLUDED.attachment_meta - 'goals' ELSE EXCLUDED.attachment_meta END)
		RETURNING id, patient_id, professional_id, sender_id, sender_name, text, kind,
		          COALESCE(attachment_meta, '{}'::jsonb), created_at
	`, msg.ID, msg.PatientID, msg.ProfessionalID, msg.SenderID, msg.SenderName, msg.Text,
		msg.Kind, metadataOrNull(msg.Metadata), sentAt).
		Scan(&saved.ID, &saved.PatientID, &saved.ProfessionalID, &saved.SenderID,
			&saved.SenderName, &saved.Text, &saved.Kind, &saved.Metadata, &saved.CreatedAt)
	if err != nil {
		return ChatMessage{}, err
	}
	// A retransmission retains the original timestamp and cannot mark attendance for a later session.
	if sessionID != "" && saved.CreatedAt.Equal(sentAt) {
		if err := applyChatAttendance(ctx, tx, sessionID, attendanceRole, sentAt); err != nil {
			return ChatMessage{}, err
		}
	}
	if err := tx.Commit(); err != nil {
		return ChatMessage{}, err
	}
	if string(saved.Metadata) == "{}" {
		saved.Metadata = nil
	}
	_ = s.AddAuditLog(ctx, msg.SenderID, msg.PatientID, "chat_message.sent", "chat_message", saved.ID, nil)
	return saved, nil
}

// metadataOrNull mengembalikan string JSON atau nil agar kolom jsonb bisa NULL.
func metadataOrNull(raw json.RawMessage) any {
	if len(raw) == 0 || string(raw) == "null" {
		return nil
	}
	return string(raw)
}

func (s *Store) DeleteOwnChatMessage(ctx context.Context, id, senderID, role string) (patientID, professionalID string, err error) {
	err = s.db.QueryRowContext(ctx, `
		UPDATE chat_messages
		SET deleted_at = COALESCE(deleted_at, $4), text = '', sender_name = '',
		    attachment_type = NULL, attachment_url = NULL, attachment_meta = NULL
		WHERE id = $1 AND sender_id = $2 AND kind NOT IN ('session_cancellation','session_reschedule_offer')
		  AND (($3 = 'patient' AND patient_id = sender_id)
		    OR ($3 = 'professional' AND professional_id = sender_id))
		RETURNING patient_id, professional_id
	`, id, senderID, role, clock.Now()).Scan(&patientID, &professionalID)
	return patientID, professionalID, err
}

func (s *Store) ListChatMessages(ctx context.Context, patientID, professionalID, before string, limit int) ([]ChatMessage, error) {
	patientID = strings.TrimSpace(patientID)
	professionalID = strings.TrimSpace(professionalID)
	if patientID == "" || professionalID == "" {
		return nil, errors.New("patient_id and professional_id are required")
	}
	limit = normalizeLimit(limit, 50, 200)
	rows, err := s.db.QueryContext(ctx, `
		SELECT id, patient_id, professional_id, sender_id, sender_name, text, kind,
		       COALESCE(attachment_meta, '{}'::jsonb), created_at
		FROM chat_messages
		WHERE patient_id = $1 AND professional_id = $2 AND deleted_at IS NULL
		  AND ($4 = '' OR (created_at, id) < (
		    SELECT created_at, id FROM chat_messages
		    WHERE id = $4 AND patient_id = $1 AND professional_id = $2
		  ))
		ORDER BY created_at DESC, id DESC
		LIMIT $3
	`, patientID, professionalID, limit, before)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var messages []ChatMessage
	for rows.Next() {
		var msg ChatMessage
		if err := rows.Scan(&msg.ID, &msg.PatientID, &msg.ProfessionalID,
			&msg.SenderID, &msg.SenderName, &msg.Text, &msg.Kind, &msg.Metadata, &msg.CreatedAt); err != nil {
			return nil, err
		}
		if string(msg.Metadata) == "{}" {
			msg.Metadata = nil
		}
		messages = append(messages, msg)
	}
	return messages, rows.Err()
}

func (s *Store) AreUsersLinked(ctx context.Context, userID1, userID2 string) (patientID, professionalID string, linked bool, err error) {
	err = s.db.QueryRowContext(ctx, `
		SELECT patient_id, professional_id
		FROM patient_professional_links
		WHERE ((patient_id = $1 AND professional_id = $2)
		    OR (patient_id = $2 AND professional_id = $1))
		  AND status = 'active'
		LIMIT 1
	`, userID1, userID2).Scan(&patientID, &professionalID)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", false, nil
	}
	if err != nil {
		return "", "", false, err
	}
	return patientID, professionalID, true, nil
}

func (s *Store) ListLinkedUsers(ctx context.Context, userID string) ([]string, error) {
	userID = strings.TrimSpace(userID)
	if userID == "" {
		return nil, errors.New("user_id is required")
	}
	rows, err := s.db.QueryContext(ctx, `
		SELECT CASE WHEN patient_id = $1 THEN professional_id ELSE patient_id END
		FROM patient_professional_links
		WHERE (patient_id = $1 OR professional_id = $1)
		  AND status = 'active'
	`, userID)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var ids []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}
