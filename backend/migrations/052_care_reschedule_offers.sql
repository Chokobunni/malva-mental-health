ALTER TABLE care_sessions ADD COLUMN IF NOT EXISTS original_scheduled_at timestamptz;
ALTER TABLE care_sessions ADD COLUMN IF NOT EXISTS patient_reschedule_previous_at timestamptz;
ALTER TABLE care_sessions ADD COLUMN IF NOT EXISTS last_reschedule_initiator text;

CREATE TABLE IF NOT EXISTS care_reschedule_offers (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    session_id uuid NOT NULL REFERENCES care_sessions(id) ON DELETE CASCADE,
    original_scheduled_at timestamptz NOT NULL,
    proposed_scheduled_at timestamptz NOT NULL,
    expires_at timestamptz NOT NULL,
    expiry_reason text NOT NULL,
    note text NOT NULL DEFAULT '',
    status text NOT NULL DEFAULT 'pending' CHECK (status IN
        ('pending','accepted','rejected','expired','slot_taken','withdrawn')),
    unavailable_at_original boolean NOT NULL DEFAULT false,
    follow_up_required boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    resolved_at timestamptz
);

CREATE UNIQUE INDEX IF NOT EXISTS care_reschedule_offers_one_pending
    ON care_reschedule_offers (session_id) WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS care_reschedule_offers_latest
    ON care_reschedule_offers (session_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS care_reschedule_offers_due
    ON care_reschedule_offers (expires_at, id) WHERE status = 'pending';


-- System chat cards use a longer typed event name.
ALTER TABLE chat_messages ALTER COLUMN kind TYPE varchar(32);
