-- Apply once to the existing D1 database before enabling notification clients.
CREATE TABLE IF NOT EXISTS push_subscriptions (
    credential_hash TEXT NOT NULL,
    mailbox_id TEXT NOT NULL,
    environment TEXT NOT NULL CHECK(environment IN ('sandbox', 'production')),
    device_token TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (credential_hash, environment)
);
CREATE INDEX IF NOT EXISTS push_subscriptions_mailbox ON push_subscriptions(mailbox_id);
