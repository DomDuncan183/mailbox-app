# APNs live setup

Configured on November 23, 2026: the D1 notification migration is applied to
`mailbox-db`, the Worker is deployed, and its four APNs secrets are installed.
The signed iPhone build uses team `RL9WM24HMF` and `aps-environment=development`.
Physical-device registration and actual delivery still need verification.

Active Worker version (December 4, 2026): `9f1e55dc-431b-4fb0-8595-b3764550326a`.
Battery migration `battery.sql` is applied and GET/POST `/mailboxes/:id/battery`
are deployed. Unauthenticated requests to both routes return 401 (previously 404).
A fresh hardware battery upload is still needed to verify authenticated storage
and app display end to end.
Key ID: `8M35Z944UH`; environment: Sandbox. The private key stays outside source control.
The existing `ADMIN_TOKEN`, `ENROLLMENT_TOKEN`, and `UPLOAD_TOKEN` secrets and D1/R2
bindings were preserved. Nothing in this guide should expose
the `.p8` key in chat, source control, or the iPhone app.

The Worker requires the `fetch_redirect_error` compatibility flag because its
authenticated APNs requests use `redirect: "error"`. Without that flag at the
current compatibility date, uploads succeed but notification requests throw
before contacting Apple. The flag is recorded in `wrangler.jsonc` (fixed
December 1, 2026). Keep it when deploying through Wrangler or the dashboard.

## 1. Apple Developer

In [Identifiers](https://developer.apple.com/account/resources/identifiers/list),
select or register the explicit App ID `eecs.Maillbox` and enable Push Notifications.
Confirm the paid team's Team ID in Membership Details. The Xcode project currently
uses `RL9WM24HMF`; change both target configurations if your paid team differs.

In [Keys](https://developer.apple.com/account/resources/authkeys/list), create an
Apple Push Notification service key. Restrict it to this app where available. For
running from Xcode, select Sandbox; TestFlight/App Store needs Production. Download
the `.p8` once and keep it in a private local directory. Record its Key ID and Team
ID. New environment-scoped keys must match the environment you are testing; a
Sandbox-only key cannot send Production alerts. This Worker currently uses one
provider key; switch its secrets when switching key environments, or use an
existing team key that supports both environments.

In Xcode, open `Mailbox.xcodeproj`, select Mailbox → Signing & Capabilities, choose
the paid team and automatic signing, and confirm Push Notifications is present.
Run on a physical iPhone. If Xcode still shows Personal Team, refresh your Apple
account under Xcode Settings → Accounts and select the paid membership. Provisioning
must include `aps-environment`; background remote-notification mode is unnecessary
for these visible alerts.

## 2. Cloudflare database and Worker

Open the existing `yellow-tree-2faa` Worker in Cloudflare. Keep the current `DB`
(D1) and `MAILBOX_BUCKET` (R2) bindings, and all enrollment/admin/device secrets.
Under the DB binding, find its database name. In that database's SQL console, run
[`notifications.sql`](notifications.sql). It only creates the subscriptions table
and its index; it does not replace mailbox credentials or photos.

If you already use Wrangler with your existing deployment config, the equivalent is:

```sh
npx wrangler d1 execute YOUR_EXISTING_DATABASE --remote --file notifications.sql
```

Deploy `Backend/photo-cache/worker.js` from the app repository as the current app's
Worker source. It includes the revised first-phone registration contract and photo
cache/history fixes. The separate `/Users/dom/School/473/worker/worker.js` also has
notification support, but retains its older initial-claim registration flow; do
not deploy that older flow for the current app's first-phone setup. Neither source
was otherwise overwritten with the other copy. `wrangler.jsonc` now records the
imported live configuration, including the existing D1/R2 bindings and compatibility
date. `keep_vars` preserves dashboard variables. The deployed source also preserves
the previous Worker's expired-challenge cleanup.
Do not deploy the superseded `Backend/worker.js`.

In Worker Settings → Variables and Secrets, set:

| Name | Value | Type |
| --- | --- | --- |
| `APNS_PRIVATE_KEY` | Entire downloaded `.p8` contents, including BEGIN/END lines | Secret |
| `APNS_KEY_ID` | Apple's Key ID | Secret or text |
| `APNS_TEAM_ID` | Paid Team ID; verify `RL9WM24HMF` | Secret or text |
| `APNS_TOPIC` | `eecs.Maillbox` (must match the signed app's bundle ID) | Text |

For an existing Wrangler project, set the private key without printing it:

```sh
npx wrangler secret put APNS_PRIVATE_KEY < /absolute/private/path/AuthKey_KEYID.p8
```

Apply the migration before running the updated app. Uploads still work without
APNs secrets; the sender skips notifications until all four values are configured.
Missing/incorrect database schema makes subscription registration fail and appear
in the app's attention message.

## 3. Physical-device acceptance check

1. Install the signed app, pair a mailbox, and tap Enable notifications.
2. Confirm `push_subscriptions` contains an active row with the expected environment
   in D1. Do not share or log its device token.
3. Put the app in the background and trigger a real hardware photo upload. Confirm
   the banner and sound, then tap it and verify the correct mailbox refreshes.
4. Repeat with a second paired phone. Unpair it and upload again: only the remaining
   paired phone should receive an alert.
5. Disable permission in iOS Settings, return to the app, and verify its subscription
   is removed. Reenable permission and return to resubscribe.
6. For distribution, configure a Production-capable key and repeat using TestFlight.

Worker logs report APNs status/reason without tokens. `InvalidProviderToken` usually
means a key/team/environment mismatch; `DeviceTokenNotForTopic` points to a bundle
ID mismatch. APNs acceptance is not a guarantee that the phone displayed the alert.
Sending is best effort through `waitUntil`, without a persistent queue or retries.

## Local verification

```sh
node Backend/photo-cache/worker.test.mjs
node Backend/photo-cache/notifications.test.mjs
node Backend/photo-cache/notifications.test.mjs /Users/dom/School/473/worker/worker.js
```

The notification tests use Node's built-in SQLite and real Web Crypto ES256
signing, with mocked APNs and R2. They do not contact Apple or change Cloudflare.

References: [Apple APNs key creation](https://developer.apple.com/help/account/keys/create-a-private-key),
[Apple app registration](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns),
[Cloudflare D1 commands](https://developers.cloudflare.com/workers/wrangler/commands/d1/),
and [Cloudflare Worker secrets](https://developers.cloudflare.com/workers/configuration/secrets/).
