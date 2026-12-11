# Mailbox iPhone frontend

SwiftUI frontend for mailbox photos and Home Module setup. Hardware path:
STM32 mailbox → LoRa → ESP32 Home Module → Cloudflare Worker/R2 → iPhone.
The phone provisions only the ESP32; it does not configure or verify LoRa.

## Configuration and running

Set the HTTPS Worker base URL in Mailbox/AppConfiguration.swift. There are no
embedded app access tokens or user-facing URL/token fields. Open Mailbox.xcodeproj,
choose your signing team and an iPhone, and Run. Minimum deployment is currently
iOS 26.5. Push Notifications is enabled and requires your paid Apple Developer
team for device signing. The project currently selects team `RL9WM24HMF`.

## Setup, pairing and recovery (revised Worker)

Requires the updated Worker in `Backend/photo-cache/worker.js` and the existing
D1 schema at the configured HTTPS base URL. Deploy the updated Worker before
using this app version for first setup.

First setup connects to authenticated Security 2 BLE (username `mailbox` and the
five-word setup password). The phone gets a nonce from `/device/challenge`, sends
it to BLE `device-claim`, and relays the resulting proof to `/device/register`.
The Worker verifies the proof, consumes the nonce, and saves the device and
first phone credential in one database transaction. It returns the mailbox
access token directly. The phone saves it in Keychain before provisioning Wi-Fi.
Device tokens and proofs are transient. If the registration commits but the
response is lost, Bluetooth recovery can restore access. Wi-Fi retries reuse
saved access.

To add another phone, open Mailboxes → Add mailbox → Join existing mailbox, enter its MB ID
and friendly name, then Request access. In the joining window, Scan shared mailbox fills in the mailbox ID from a new
Share access QR code, which contains only the mailbox ID. The requesting phone keeps its request
secret in memory. On an existing phone, open Share access → Refresh access
requests, compare the displayed eight-character code (or full request ID), and
approve the matching request. The requesting phone taps Check approval to receive
its own unique token. 409 is treated as waiting until the ticket expires; keep
the screen open and start a new request after expiry. Request secrets never
appear in QR codes or approval requests. Legacy QR codes containing tokens are
rejected. Existing previously shared tokens remain valid until revoked/recovery.

Swipe a mailbox to remove it and confirm Unpair. The app calls `/unpair` with
this phone's token before removing Keychain access and the profile. Other phone
tokens remain valid. Already-revoked credentials can be removed locally too.

Mailboxes → Recover mailbox ownership connects to authenticated BLE and obtains
a fresh `recover` challenge and proof. `/device/claim` with `mode: recover` revokes
all old phone tokens and issues a replacement, retaining images and Wi-Fi.
Recovery requires firmware/hardware support for re-entering authenticated BLE
setup on a provisioned Home Module. The app cannot enable that mode remotely.

Profiles remember MB ID, friendly name, last selected mailbox and whether delivery
notifications are enabled. New and existing profiles default to alerts enabled;
each mailbox's Mailbox notifications toggle in Mailboxes saves its own preference.
The app reopens to the last selected mailbox, including selections from notification
taps and setup. If that mailbox is removed, it opens the first remaining profile.
An older saved startup default is used when no last selection has been saved yet.
Tokens use Keychain
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. Request tickets and any issued
credential awaiting a failed Keychain-save retry remain in memory. Closing the
flow can lose that state. No account syncing or login is implemented.

Discovery filters MB-XXXX and service UUID 021A9004-0382-4AEA-BFF4-6B3F1C5ADFB4.
Spaces, Return, and pasted hyphens in the setup password become hyphens on the
wire. Wi-Fi password spaces are unchanged.

## Photos

GET /mailboxes/{id}/latest sends Authorization: Bearer {that mailbox's token}.
Loads occur on startup/profile selection, Load latest photo, and pull to refresh.
The latest photo is stored in a private disk cache, scoped to the Worker URL,
mailbox ID and a hash of this phone's credential. It appears immediately on
startup or profile selection while the app checks for updates. JPEG data is
validated (128 KiB maximum) and decoded before caching. An unreadable, corrupt
or evicted cache falls back to a normal download.

With `Backend/photo-cache/worker.js` deployed, responses include an ETag and the
app sends If-None-Match. A 304 response reuses the image without downloading its
body; a new version downloads and replaces it. Every refresh still checks access
with the Worker. Until this Worker update is deployed, the app can display its
cached image immediately, but the older Worker still sends a full download.

Profile/credential changes discard stale requests and isolate cached images.
Unpairing, 401/403, missing access and 404 remove cached photos. Ordinary network
failures retain the previous image with an error. The iOS cache uses complete
file protection and can be purged by the OS; raw tokens are never written into
cache contents or filenames. Last checked is fetch/revalidation time, not capture
time.

## Home screen and full-screen photos

The app supports portrait orientation only on iPhone and iPad. The home screen
does not scroll. Its square photo card sits directly between the controls and
activity, with consistent spacing. Shorter displays show a
smaller activity preview, with full history available through View all. Refresh
replaces the home screen's pull-to-refresh gesture. Error details open from the
attention button to keep the layout compact.

Tap the latest photo or an opened history photo for a full-screen viewer. Pinch
to zoom up to 6×, drag to pan, double-tap to toggle 3× zoom, and use Close to
return. A downward swipe also closes the viewer only at minimum zoom, with at
least 90 points of travel and 850 points/second downward velocity. Slow drags,
diagonal swipes and zoomed-in panning do not dismiss it.

## Activity history

The home screen shows recent photo uploads for the selected mailbox, reducing
the preview on shorter screens while keeping View all available. View all opens a history grouped by local calendar day; tap an event to
open its authenticated photo. Refresh updates both the image and activity. All metadata pages are fetched before sorting, since R2
lists keys in ascending order. Duplicate keys are merged; invalid/repeating
pagination cursors are rejected. No history image downloads occur until tapped.

Events currently mean **photo uploaded**, with the server's upload time. They do
not assert delivery detection, notification sending, or notification receipt.
The typed activity model can accept additional server-backed event kinds as the server adds them. Upload history does not assert APNs delivery.

List requests use the existing revised Worker's `/images` endpoint. Deploy
`Backend/photo-cache/worker.js` for historical photo viewing: it fixes the
supplied Worker's `.jpg` validation regex, in addition to conditional latest-photo
support. No additional D1 schema migration is required. History is isolated per
mailbox/credential; revoked or missing access clears it. Network failures retain
previously loaded history with an error. History metadata is held in memory.

## Push notifications

Push Notifications and `aps-environment` are enabled. Debug and Release compile
with `PUSH_NOTIFICATIONS`. Xcode uses the development entitlement for local builds;
Apple distribution signing supplies the production entitlement. The app reads the
installed provisioning profile to choose the matching APNs environment.

The home screen's Enable notifications button requests alert/sound permission.
On launch, foreground activation, APNs token changes, and pairing changes, the app
syncs this phone's APNs token for enabled mailboxes using each mailbox's Keychain
credential. Sync runs at the app level, including while setup sheets are open,
and runs again when a profile's notification preference changes. Turning a
mailbox's alerts off removes only that mailbox's subscription. Disabling permission
in iOS Settings removes its subscriptions on the
next foreground activation. Registration failures appear through the attention
button and retry on activation. No Apple provider private key belongs in the app.

After both R2 photo writes succeed, the Worker uses `ctx.waitUntil` to send an alert
to active paired phones. The payload identifies the mailbox and image filename,
with no photo URL or access token. Tapping an alert selects that saved mailbox and
refreshes its latest photo/history through authenticated requests. A newer upload
can therefore appear instead of the original notification's image. Foreground
alerts show a banner and sound. Revocation, unpairing and recovery exclude old
credentials from notification sends. This is best-effort delivery, with no durable
queue/retry; an APNs outage never fails a successful hardware upload.

**Sandbox backend configured November 23, 2026:** the D1 migration is applied,
the Worker is deployed, and its APNs secrets are installed. A signed iPhone build
was verified with `aps-environment=development`. Run the app on your phone, enable
notifications, and trigger a hardware upload to verify delivery. See the
[APNs setup guide](Backend/photo-cache/NOTIFICATIONS.md) for details and Production setup.

## Verification

Compile and run the mock HTTP contract checks:

```sh
swiftc -module-cache-path /tmp/mailbox-swift-cache Mailbox/WorkerClient.swift Mailbox/BatteryStatus.swift Mailbox/MailboxAccessCode.swift Mailbox/ActivityEvent.swift Tests/WorkerClientChecks.swift -o /tmp/mailbox-worker-checks
/tmp/mailbox-worker-checks
```

These cover setup challenge and registration, recovery mode and errors,
remote requests and owner authorization, waiting for approval, unpair, invitation
parsing, and photo authentication. Build `Mailbox.xcodeproj` for iOS Simulator.

Check per-mailbox notification preference migration and persistence:

```sh
swiftc -module-cache-path /tmp/mailbox-swift-cache Mailbox/MailboxProfiles.swift Mailbox/MailboxNameRules.swift Mailbox/HomeModuleInfo.swift Mailbox/WorkerClient.swift Mailbox/BatteryStatus.swift Mailbox/ActivityEvent.swift Mailbox/AppConfiguration.swift Tests/NotificationProfileChecks.swift -o /tmp/mailbox-notification-profile-checks
/tmp/mailbox-notification-profile-checks
```

Hardware/staging verification still requires two phones, the migrated Worker,
fresh setup, Wi-Fi retry, BLE recovery, and checking that unpair/recovery revoke
the intended tokens. Backend/ contains the superseded enrollment sample.

## BLE endpoint diagnostics

The local ESPProvision package selects GatewayDiscovery.serviceUUID explicitly,
waits for all endpoint descriptors, decodes String or UTF-8 Data names, and refreshes
endpoint discovery before device-claim. Do not replace Vendor/ESPProvision with an
unpatched remote dependency without preserving these fixes. The Xcode console
prints discovered endpoint names, without claim payloads or credentials.

The firmware exposes one custom endpoint, `device-claim`, alongside the standard
ESP-IDF provisioning endpoints. All custom requests use the authenticated Security 2
session: a 32-byte lowercase hex nonce requests an identity proof, `device-info`
requests the Wi-Fi MAC address, and `wifi-auth:` carries Wi-Fi authentication
settings. There is no separate `device-info` characteristic or discovery fallback.
The app and firmware must both support these commands.

The firmware logs creation/registration of device-claim, request length, proof
success/failure, and response length. Identity is initialized before advertising.
Rebuild/flash is required for firmware changes. Builds and local checks do not
replace verification of a Bluetooth exchange with the physical Home Module.

## Battery charge and alerts

The Home screen displays “Low battery” when the latest reported battery voltage
is 2 V or below, and “Optimal” above 2 V, with the server report time. Voltage
and charging state are not displayed. Readings
older than 24 hours are marked stale. Startup, mailbox selection, Refresh, push
notification taps, and foreground activation refresh battery status. Missing data
shows “Battery status unavailable”; it never defaults to full charge. The sender
currently reports voltage rather than charge percentage or capacity health, so
this app does not estimate either from voltage.

Battery alerts use the same per-mailbox notification subscription as photo alerts
(the toggle is now named Mailbox notifications). The Worker alerts when `low=1`,
when `critical=1` first appears/escalates, or when `fault` becomes nonzero. Repeated
reports are suppressed until recovery; a nonzero fault means the charger reported
a fault, not a measured battery capacity-health score. APNs remains best effort;
an alert failure does not discard the saved reading. No 20% threshold is applied
because the current sender does not transmit a percentage.

Before testing on hardware:

1. Apply [battery.sql](Backend/photo-cache/battery.sql) to the existing Worker D1 database.
2. Deploy [the updated Worker](Backend/photo-cache/worker.js) to the existing service,
   keeping its bindings and APNs secrets.
3. Rebuild and flash the Home Module firmware. Its `cloud_text_ready` callback is
   registered before `receive_start`, copies battery messages, and uploads on a
   separate task so JPEG uploads and radio ACKs remain responsive. It queues up to
   four pending reports, retains the active report while Wi-Fi reconnects, and
   retries transient HTTP failures up to three times. The queue is held in RAM.
4. Build/install the app, enable Mailbox notifications, and send a real low-charge
   or fault report to verify the full device-to-phone path.

Device-authenticated `POST /mailboxes/:id/battery` accepts the raw semicolon-separated
`kind=battery;v=1;...` message as text. Mailbox-authenticated `GET` on the same route
returns `{mailboxId, battery}` with a null battery before the first report. Stored
fields are voltageMillivolts, chargingState, low, critical, fault, and updatedAt
(server receipt time in Unix seconds). The Worker validates the version, voltage,
boolean flags and hexadecimal fault field. Other sender fields remain unused.

Run battery protocol, storage and alert checks with:

```sh
node Backend/photo-cache/battery.test.mjs
```

Battery database migration and Worker deployment completed December 4, 2026
(version `9f1e55dc-431b-4fb0-8595-b3764550326a`). GET and POST battery routes
now return 401 for unauthenticated requests. A new hardware report and app refresh
are still needed to verify authenticated storage/display; physical push verification
remains outstanding.

## Optional AI mail detection

Mailboxes includes **Filter empty mailbox alerts**, off by default per shared
mailbox. Enabling it sends new photos to Roboflow and suppresses photo notifications
only for confirmed empty results. Occupied photos and detection failures send the
normal alert. Photos and activity history are still saved, battery alerts continue,
and no detection labels appear over the image. The backend preference applies to
all paired phones.
See [deployment and verification](Backend/photo-cache/DETECTION.md) for the D1
migration, replacement API key secret, API contract and tests.
