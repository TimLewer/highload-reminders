CREATE TABLE reminders (
    user_id uuid NOT NULL,
    reminder_id uuid NOT NULL,
    body text NOT NULL CHECK (char_length(body) BETWEEN 1 AND 200),
    first_due_at timestamptz NOT NULL,
    scheduled_start timestamptz NOT NULL,
    repeat_seconds integer NOT NULL CHECK (repeat_seconds IN (0, 86400, 604800)),
    next_due_at timestamptz,
    cancelled_at timestamptz,
    PRIMARY KEY (user_id, reminder_id)
);

CREATE INDEX reminders_due_idx
    ON reminders (next_due_at, user_id, reminder_id)
    WHERE next_due_at IS NOT NULL AND cancelled_at IS NULL;

CREATE INDEX reminders_audit_idx ON reminders (scheduled_start);
CREATE INDEX reminders_cancelled_idx ON reminders (cancelled_at);

CREATE TABLE notifications (
    user_id uuid NOT NULL,
    reminder_id uuid NOT NULL,
    due_at timestamptz NOT NULL,
    body text NOT NULL,
    PRIMARY KEY (user_id, reminder_id, due_at),
    FOREIGN KEY (user_id, reminder_id) REFERENCES reminders (user_id, reminder_id)
);

CREATE INDEX notifications_inbox_idx
    ON notifications (user_id, due_at DESC, reminder_id DESC);
CREATE INDEX notifications_retention_idx ON notifications (due_at);

PREPARE poll_inbox(uuid, timestamptz, uuid) AS
SELECT reminder_id, due_at, body
FROM notifications
WHERE user_id = $1 AND due_at >= statement_timestamp() - interval '7 days'
  AND ($2 IS NULL OR (due_at, reminder_id) < ($2, $3))
ORDER BY due_at DESC, reminder_id DESC
LIMIT 20;

PREPARE create_reminder(uuid, uuid, text, timestamptz, integer) AS
INSERT INTO reminders (user_id, reminder_id, body, first_due_at,
                       scheduled_start, repeat_seconds, next_due_at)
VALUES ($1, $2, $3, $4, GREATEST($4, statement_timestamp()), $5,
        GREATEST($4, statement_timestamp()))
ON CONFLICT (user_id, reminder_id) DO UPDATE
SET reminder_id = reminders.reminder_id
WHERE reminders.body = EXCLUDED.body
  AND reminders.first_due_at = EXCLUDED.first_due_at
  AND reminders.repeat_seconds = EXCLUDED.repeat_seconds
RETURNING reminder_id, body, first_due_at, scheduled_start, repeat_seconds,
          next_due_at, cancelled_at;

PREPARE cancel_reminder(uuid, uuid) AS
UPDATE reminders
SET cancelled_at = clock_timestamp(), next_due_at = NULL
WHERE user_id = $1 AND reminder_id = $2 AND cancelled_at IS NULL;

PREPARE list_reminders(uuid, uuid) AS
SELECT reminder_id, body, first_due_at, scheduled_start, repeat_seconds,
       next_due_at, cancelled_at
FROM reminders
WHERE user_id = $1 AND ($2 IS NULL OR reminder_id > $2)
ORDER BY reminder_id
LIMIT 20;

PREPARE dispatch_due(integer) AS
WITH due AS MATERIALIZED (
    SELECT user_id, reminder_id, next_due_at, body
    FROM reminders
    WHERE cancelled_at IS NULL AND next_due_at <= statement_timestamp()
    ORDER BY next_due_at, user_id, reminder_id
    LIMIT $1
    FOR UPDATE SKIP LOCKED
), inserted AS (
    INSERT INTO notifications(user_id, reminder_id, due_at, body)
    SELECT user_id, reminder_id, next_due_at, body FROM due
    ON CONFLICT (user_id, reminder_id, due_at) DO NOTHING
    RETURNING 1
), advanced AS (
    UPDATE reminders AS r
    SET next_due_at = CASE WHEN r.repeat_seconds = 0 THEN NULL
                           ELSE d.next_due_at + r.repeat_seconds * interval '1 second' END
    FROM due AS d
    WHERE r.user_id = d.user_id AND r.reminder_id = d.reminder_id
    RETURNING 1
)
SELECT (SELECT count(*) FROM inserted) AS inserted_count,
       (SELECT count(*) FROM advanced) AS advanced_count;

PREPARE audit_due(timestamptz, timestamptz) AS
WITH expected AS (
    SELECT r.user_id, r.reminder_id,
           r.scheduled_start + k * r.repeat_seconds * interval '1 second' AS due_at,
           r.cancelled_at
    FROM reminders AS r
    CROSS JOIN LATERAL generate_series(
        CASE WHEN r.repeat_seconds = 0 THEN 0::bigint
             ELSE GREATEST(0, ceil(extract(epoch FROM ($1 - r.scheduled_start)) /
                                  GREATEST(1, r.repeat_seconds))::bigint) END,
        CASE WHEN r.repeat_seconds = 0 THEN 0::bigint
             ELSE ceil(extract(epoch FROM ($2 - r.scheduled_start)) /
                       GREATEST(1, r.repeat_seconds))::bigint - 1 END
    ) AS k
    WHERE r.scheduled_start < $2
      AND (r.cancelled_at IS NULL OR r.cancelled_at >= $1 + interval '60 seconds')
      AND (r.repeat_seconds > 0 OR r.scheduled_start >= $1)
), eligible AS (
    SELECT e.* FROM expected AS e
    WHERE e.due_at >= $1 AND e.due_at < $2
      AND (e.cancelled_at IS NULL OR e.cancelled_at >= e.due_at + interval '60 seconds')
), observed AS (
    SELECT e.due_at, pg_xact_commit_timestamp(n.xmin) AS committed_at
    FROM eligible AS e
    LEFT JOIN notifications AS n USING (user_id, reminder_id, due_at)
)
SELECT count(*) AS eligible_count,
       count(*) FILTER (WHERE committed_at <= due_at + interval '750 milliseconds') AS good_750ms,
       count(*) FILTER (WHERE committed_at <= due_at + interval '2500 milliseconds') AS good_2500ms,
       count(*) FILTER (WHERE committed_at <= due_at + interval '5 seconds') AS good_5s,
       count(*) FILTER (WHERE committed_at <= due_at + interval '60 seconds') AS good_60s
FROM observed;

PREPARE purge_notifications(timestamptz, integer) AS
WITH expired AS (
    SELECT user_id, reminder_id, due_at FROM notifications
    WHERE due_at < $1
    ORDER BY due_at LIMIT $2
)
DELETE FROM notifications AS n
USING expired AS e
WHERE (n.user_id, n.reminder_id, n.due_at) =
      (e.user_id, e.reminder_id, e.due_at);
