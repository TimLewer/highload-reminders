EXECUTE create_reminder('00000000-0000-4000-8000-000000000001',
    '00000000-0000-4000-8000-000000000011','once','2000-01-01T00:00:00Z',0);
EXECUTE create_reminder('00000000-0000-4000-8000-000000000001',
    '00000000-0000-4000-8000-000000000011','once','2000-01-01T00:00:00Z',0);
EXECUTE create_reminder('00000000-0000-4000-8000-000000000001',
    '00000000-0000-4000-8000-000000000011','different','2000-01-01T00:00:00Z',0);
DO $$
BEGIN
    IF (SELECT count(*) FROM reminders) <> 1 OR
       (SELECT body FROM reminders) IS DISTINCT FROM 'once' THEN
        RAISE EXCEPTION 'Idempotent create or conflict failed';
    END IF;
END $$;

EXECUTE dispatch_due(100);
EXECUTE dispatch_due(100);
DO $$
BEGIN
    IF (SELECT count(*) FROM notifications) <> 1 OR
       (SELECT next_due_at FROM reminders) IS NOT NULL THEN
        RAISE EXCEPTION 'One-shot dispatch or duplicate protection failed';
    END IF;
END $$;

EXECUTE create_reminder('00000000-0000-4000-8000-000000000001',
    '00000000-0000-4000-8000-000000000012','daily','2000-01-01T00:00:00Z',86400);
EXECUTE dispatch_due(100);
DO $$
BEGIN
    IF (SELECT count(*) FROM notifications) <> 2 OR NOT EXISTS (
        SELECT 1 FROM reminders
        WHERE reminder_id='00000000-0000-4000-8000-000000000012'
          AND next_due_at=scheduled_start+interval '24 hours'
    ) THEN RAISE EXCEPTION 'Recurring schedule failed'; END IF;
END $$;
EXECUTE cancel_reminder('00000000-0000-4000-8000-000000000001',
                         '00000000-0000-4000-8000-000000000012');
EXECUTE cancel_reminder('00000000-0000-4000-8000-000000000001',
                         '00000000-0000-4000-8000-000000000012');
EXECUTE create_reminder('00000000-0000-4000-8000-000000000001',
    '00000000-0000-4000-8000-000000000012','daily','2000-01-01T00:00:00Z',86400);
EXECUTE dispatch_due(100);
DO $$
BEGIN
    IF (SELECT count(*) FROM notifications) <> 2 OR NOT EXISTS (
        SELECT 1 FROM reminders
        WHERE reminder_id='00000000-0000-4000-8000-000000000012'
        AND cancelled_at IS NOT NULL AND next_due_at IS NULL
    ) THEN RAISE EXCEPTION 'Cancellation or replay failed'; END IF;
END $$;
EXECUTE poll_inbox('00000000-0000-4000-8000-000000000001',NULL,NULL);
EXECUTE list_reminders('00000000-0000-4000-8000-000000000001',NULL);
EXECUTE audit_due(current_timestamp-interval '1 day',current_timestamp);
EXECUTE purge_notifications(current_timestamp-interval '31 days',1000);
DO $$
BEGIN
    IF (SELECT count(*) FROM notifications) <> 2 THEN
        RAISE EXCEPTION 'Retention removed recent notifications';
    END IF;
END $$;
SELECT 'PASS: SQL smoke test' AS result;
