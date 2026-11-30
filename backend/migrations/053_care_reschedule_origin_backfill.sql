-- Pre-change bookings stored the active time, and legacy moves did not
-- reliably preserve the initial time or which role moved it.
UPDATE care_sessions SET original_scheduled_at = scheduled_at
WHERE original_scheduled_at IS NULL;

UPDATE care_sessions SET patient_reschedule_previous_at = original_scheduled_at,
    last_reschedule_initiator = 'legacy'
WHERE reschedule_count > 0 AND last_reschedule_initiator IS NULL;
