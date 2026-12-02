package store

import (
	"context"
	"time"
)

type CareNotice struct {
	Kind, EntityID, PatientID, ProfessionalID string
	ScheduledAt, ExpiresAt                    time.Time
}

// SetCareNoticeObserver is called at construction before any request handlers run.
func (s *Store) SetCareNoticeObserver(observer func(context.Context, CareNotice)) {
	s.careNoticeObserver = observer
}

func (s *Store) ListDueCareNotices(ctx context.Context, now, tomorrow, dayAfter, expiresAfter time.Time, remindTomorrow bool) ([]CareNotice, error) {
	rows, err := s.db.QueryContext(ctx, `
 SELECT 'session_reminder_day_before',cs.id,cs.patient_id,cs.professional_id,
        cs.scheduled_at,NULL::timestamptz
 FROM care_sessions cs
 WHERE $5::boolean AND cs.status='scheduled' AND cs.scheduled_at >= $1 AND cs.scheduled_at < $2
   AND `+careSessionPackageValidSQL+`
   AND NOT EXISTS (SELECT 1 FROM care_reschedule_offers o WHERE o.session_id=cs.id
       AND o.status='pending' AND o.unavailable_at_original)
 UNION ALL
 SELECT 'package_expiring',cp.id,cp.patient_id,cp.professional_id,NULL,cp.expires_at
 FROM care_packages cp
 WHERE cp.status='active' AND cp.starts_at <= $3 AND cp.expires_at > $4 AND cp.expires_at <= $6
   AND cp.total_sessions > (SELECT COUNT(*) FROM care_sessions cs
     WHERE cs.package_id=cp.id AND `+careSessionUsesQuotaSQL+`)
 `, tomorrow, dayAfter, now, expiresAfter, remindTomorrow, now.Add(24*time.Hour))
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var notices []CareNotice
	for rows.Next() {
		var notice CareNotice
		var at, expires *time.Time
		if err := rows.Scan(&notice.Kind, &notice.EntityID, &notice.PatientID, &notice.ProfessionalID, &at, &expires); err != nil {
			return nil, err
		}
		if at != nil {
			notice.ScheduledAt = *at
		}
		if expires != nil {
			notice.ExpiresAt = *expires
		}
		notices = append(notices, notice)
	}
	return notices, rows.Err()
}

func (s *Store) SessionHasCreditedEarning(ctx context.Context, sessionID, professionalID string) (bool, error) {
	var exists bool
	err := s.db.QueryRowContext(ctx, `SELECT EXISTS (
   SELECT 1 FROM earnings WHERE session_id=$1 AND professional_id=$2 AND net>0
 )`, sessionID, professionalID).Scan(&exists)
	return exists, err
}
