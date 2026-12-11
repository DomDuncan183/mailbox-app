# Optional Roboflow mail detection

Mailboxes has a **Filter empty mailbox alerts** toggle, off by default per shared mailbox.
Any paired phone can change it. The screen reads the current server setting on
open. Only new uploads are analyzed; historical photos are not sent on enable.

The Worker sends the JPEG directly to Roboflow as base64. Images stay private
in R2; no public image URL is needed. The API key comes from the ROBOFLOW_API_KEY
Worker secret and never lives in the app or firmware. The workflow endpoint is:
https://serverless.roboflow.com/doms-workspace-eevch/workflows/mailbox-mail-check-1796161528785
The output must contain one boolean mail_present, in a direct array or hosted
outputs wrapper. Strings, missing fields, failures and timeouts become unavailable,
never empty. Inference requests time out after 20 seconds.

## Deploy

Run from this directory with the existing authenticated Cloudflare account:

```sh
npx wrangler d1 execute mailbox-db --remote --file detection.sql
npx wrangler deploy
npx wrangler secret put ROBOFLOW_API_KEY
```

Enter a replacement private key at the secret prompt, never in source, command
arguments or chat. Revoke the previously shared key. Preserve existing secrets
and D1/R2 bindings. Without the secret the setting can be read and disabled,
but enabling returns an explanatory configuration error. No firmware change is
required. Use this worker.js; Backend/worker.js and the school prototype are older.

## Contract and behavior

GET /mailboxes/:id/detection returns {mailboxId, enabled, available, result}.
POST accepts {enabled: boolean}. Both require a paired phone credential. A GET
may include ?etag=<displayed JPEG ETag> to request a matching result. Results use
the unique upload filename and consent revision. Disabling invalidates previous
results and jobs; requests already sent to Roboflow cannot be recalled.

Processing runs through waitUntil after saving a photo. The photo upload completes
promptly; photo notifications wait for that photo's inference result:

- Opted in, confirmed empty: skip the photo notification.
- Opted in, mail detected: send the normal photo notification.
- Opted out, inference failure, timeout, or invalid response: send the normal alert.

The consent revision is rechecked after inference. A result from an earlier opt-in
period cannot suppress a notification. Jobs are best effort without durable retry.
Photo storage, activity history and battery alerts are independent of this filter.
The app shows the photo without detection labels and does not poll inference.
Results remain available through the authenticated API for diagnostics.

## Verify

```sh
node detection.test.mjs
node worker.test.mjs
node notifications.test.mjs
node battery.test.mjs
```

With the replacement secret installed, run the updated app on a phone, enable the
toggle and trigger new camera uploads. An empty image should save normally without
a photo notification. Mail or packages should save and send the normal alert.
Disable the filter and upload again: normal alerts should return without calling
Roboflow. Photo badges have been removed. Physical-device push checks remain
separate from the mocked APNs delivery checks. The original D1 migration is already
applied and the replacement secret installed; this filtering change needs neither
a new migration nor a new secret.

## Live image verification — December 4, 2026

The originally supplied workflow slug mailbox-mail-detection returned
{outputs: [{}], profiler_trace: []}. Inspection of the saved Roboflow workflow
identified Mailbox Mail Check, slug mailbox-mail-check-1796161528785, as the
workflow used for the successful sample checks. The Worker now calls that endpoint.
The replacement key worked without being read or copied out of Cloudflare.

Both supplied JPEGs were uploaded through the deployed Worker using temporary
phone/device credentials on an isolated test mailbox. The default-off setting,
opt-in request, photo upload, JPEG download/ETag, hosted inference, result storage,
and authenticated result endpoint all worked:

| Image | mailPresent | Result |
| --- | --- | --- |
| empty.jpeg | false | complete |
| multiple packages.jpeg | true | complete |

The corrected Worker version is c73ad4a0-fda4-4095-a726-cbf7afb7d28a. Detection,
photo, notification and battery checks passed. Test photos, credentials, settings
and results were removed after the run. Actual camera/phone UI checks remain
separate from this live backend verification.

## Notification filtering update — December 4, 2026

Worker version 81745a2e-cc39-4a1c-9068-d75b7cd628da deploys notification filtering.
The iOS Simulator build and Swift HTTP checks passed. All four Worker suites
passed, including mocked APNs assertions for enabled/disabled detection, empty and
occupied results, invalid responses, failures, and out-of-order inference.
Live uploads of empty.jpeg and multiple packages.jpeg again returned false and
true respectively. The live Worker log confirmed the empty photo notification
was skipped. The isolated test mailbox had no real push subscribers; physical
phone delivery remains a separate check. Temporary photos and DB records were
removed. Rebuild/run the updated iOS app to remove the photo badge and see the
renamed filter toggle; the backend filter is already live for opted-in mailboxes.

## Single-letter false-negative investigation — December 4, 2026

The exact supplied single-piece.jpeg was uploaded five times through the live
Worker on an isolated opted-in test mailbox. All five requests completed with
mailPresent=false. An empty.jpeg control also completed with false. This reproduces
a workflow-level false negative; it was not an HTTP failure or a missing result.
The notification filter therefore suppresses this letter image under the current
workflow. The original Roboflow UI run showed true, but its raw per-block outputs
and definition were not captured, so the reason for the discrepancy is unresolved.
One existing editor tab showed unsaved changes; a fresh workflow tab showed the
deployed state. The draft was neither saved nor discarded. No production model,
workflow or notification policy was changed during this investigation. Test photos,
credentials, detection settings and results were cleaned up.
