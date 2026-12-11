# Revised plan Worker with photo revalidation and APNs

`worker.js` is the user's supplied `letterpeek_worker_newplan/worker.js`, with
GET `/mailboxes/:id/latest` updated for authenticated conditional downloads, and
the historical-photo filename regex corrected to accept normal `.jpg` files.
First-phone registration now returns the mailbox access token directly from
`/device/register`. The existing `/device/claim` route handles Bluetooth recovery.
The old `initial_claims` table can stay in place. Older app builds require an
update for first-phone setup.

This is a separate file from the superseded enrollment prototype in Backend/.

Deploy this source to the existing Worker to enable skipping unchanged downloads.
Keep its existing D1/R2 bindings and secrets. This caching change needs no additional
D1 migration beyond the revised plan's original migration. The Sandbox notification setup was deployed November 23, 2026, including the
`notifications.sql` migration and APNs secrets. See [the notification setup guide](NOTIFICATIONS.md)
for live status and physical-device verification. Compare with your deployed Worker first if it has changed since
the supplied source.

- A 200 JPEG response includes the R2 object's quoted `ETag`.
- The app sends `If-None-Match` when it has that image locally.
- R2 conditional get returns only metadata when unchanged; the Worker sends 304
  with no image body. Mailbox authorization is checked before any R2 access.
- A different image returns 200 with the new JPEG and version. A missing image
  returns 404 and a revoked credential returns 401, clearing the app cache.
- `Cache-Control: private, no-cache` permits private storage with revalidation.
  The app uses its own protected disk cache, not a shared/public HTTP cache.

Reference: [Cloudflare R2 conditional get and httpEtag](https://developers.cloudflare.com/r2/api/workers/workers-api-reference/).

Run the mocked Worker contract checks from the app repository root:

```sh
node Backend/photo-cache/worker.test.mjs
```

These mock D1/R2; staging should also verify real conditional R2 responses, a new
upload, and revocation with a previously cached version.

For notification authorization, signing and cleanup checks, run
`node Backend/photo-cache/notifications.test.mjs` (Node 22+ with built-in SQLite).

## Battery telemetry

The current source also adds authenticated GET/POST `/mailboxes/:id/battery`
and transition-based APNs battery alerts. Apply `battery.sql` to the existing D1
database before deploying this version. POST uses the device token and raw v1
battery text; GET uses a paired phone credential. No new bindings or secrets are
required. See the app README's battery section for firmware setup and test steps.

Run `node Backend/photo-cache/battery.test.mjs` for validation, storage, low and
critical charge alerts, fault alerts, duplicate suppression and authorization.

Accepted battery uploads emit a structured `battery_received` log after D1 saves
the reading. In Cloudflare Observability, filter `event` equals
`battery_received`, then inspect `body` for the original telemetry text and
`battery` for parsed values. Logging excludes authorization headers and rejected
requests. Older invocation logs do not contain request bodies; D1 retains only
the latest parsed battery reading per mailbox.

The mirrored Worker in `/Users/dom/School/473/worker` was synchronized with this
source and deployed Cloudflare code on December 9, 2026. Keep both copies aligned.
