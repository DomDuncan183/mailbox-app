# Superseded enrollment prototype

The iOS app now uses the supplied signed-claim Worker (POST /device/claim) and BLE
device-claim. The worker.js enrollment implementation in this directory is an
older prototype: do not deploy it for the current app. Keep the current claim
Worker deployed. The notes below describe only the superseded flow.

# Worker enrollment update

worker.js contains the supplied Worker plus POST /device/enroll. Deploy it to the
same Worker URL used by iOS and firmware; this change is local and not deployed.
Keep the existing DB and MAILBOX_BUCKET bindings and admin/upload secrets.

Add a new Worker secret named ENROLLMENT_TOKEN. Configure exactly the same value
in ESP-IDF menuconfig > Mailbox cloud enrollment > Prototype enrollment secret.
Choose a long random secret; it is separate from upload/admin/app credentials.
Never put it in the iPhone app. This shared bootstrap secret is a prototype
provisioning mechanism; production should use unique enrollment proofs per device.

schema.sql declares the expected tables. Existing devices.mailbox_id must have a
PRIMARY KEY or UNIQUE constraint for idempotent enrollment. Apply the schema to
your existing D1 binding as appropriate; CREATE IF NOT EXISTS does not migrate
an incompatible existing table. No cloud schema was modified by this task.

Enrollment sends mailboxId and the newly generated deviceToken over verified HTTPS.
The Worker stores only SHA-256(deviceToken), and never overwrites a different token
for an existing ID. 200 means enrolled/already enrolled; 409 means identity conflict.
If the prototype's old manually registered device credential exists, resolve that
row administratively before enrolling with a newly generated credential. Do not
automatically erase NVS: losing the device token requires administrative recovery.

The ESP32 generates its token once into NVS namespace mailbox_cloud and reuses it
on later boots. It retries transient enrollment failures; 401/403/409 stops and
reports failed via secure BLE device-status. Reboot after correcting configuration.
Pairing approval uses this device credential; iOS stores only its own issued token.

Run `node Backend/worker.test.mjs` from the repository root to check authorization,
validation, hashing, repeat enrollment, and protection against identity replacement.
