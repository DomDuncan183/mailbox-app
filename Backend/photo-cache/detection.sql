-- Apply before deploying the opt-in mail detection Worker.
CREATE TABLE IF NOT EXISTS detection_settings (
    mailbox_id TEXT PRIMARY KEY,
    enabled INTEGER NOT NULL DEFAULT 0 CHECK(enabled IN (0, 1)),
    revision TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS detection_results (
    mailbox_id TEXT NOT NULL,
    filename TEXT NOT NULL,
    revision TEXT NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('pending', 'complete', 'unavailable')),
    created_at INTEGER NOT NULL,
    mail_present INTEGER CHECK(mail_present IN (0, 1)),
    PRIMARY KEY (mailbox_id, filename, revision)
);
