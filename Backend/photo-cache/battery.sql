-- Apply to the existing D1 database before deploying battery-enabled firmware/Worker.
CREATE TABLE IF NOT EXISTS battery_status (
    mailbox_id TEXT PRIMARY KEY,
    reading TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    low_level INTEGER NOT NULL,
    bad_health INTEGER NOT NULL,
    alert_low INTEGER NOT NULL,
    alert_health INTEGER NOT NULL
);
