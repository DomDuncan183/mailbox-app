const MAX_IMAGE_SIZE = 128 * 1024;

const PAIRING_SECONDS = 10 * 60;
const CHALLENGE_SECONDS = 5 * 60;

const MAX_JSON_SIZE = 4096;

function validMailboxId(id) {
    return typeof id === "string" && /^MB-[A-Z0-9]{4}$/.test(id);
}

function validToken(token) {
    return typeof token === "string" && /^[0-9a-f]{64}$/.test(token);
}

function validRequestId(id) {
    return (
        typeof id === "string" &&
        /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
            id,
        )
    );
}

function nowSeconds() {
    return Math.floor(Date.now() / 1000);
}

function json(data, status = 200) {
    return Response.json(data, {
        status,

        headers: { "Cache-Control": "no-store" },
    });
}

async function readJson(request) {
    const length = Number(request.headers.get("Content-Length"));

    if (length > MAX_JSON_SIZE) throw new Error("Request too large");

    const text = await request.text();

    if (text.length > MAX_JSON_SIZE) throw new Error("Request too large");

    const body = JSON.parse(text);

    if (!body || typeof body !== "object" || Array.isArray(body))
        throw new Error("Invalid JSON");

    return body;
}

function getBearerToken(request) {
    const header = request.headers.get("Authorization");

    return header?.startsWith("Bearer ") ? header.slice(7) : null;
}

function authorized(request, secret) {
    return Boolean(secret) && getBearerToken(request) === secret;
}

function randomToken() {
    const bytes = crypto.getRandomValues(new Uint8Array(32));

    return [...bytes]

        .map((byte) => byte.toString(16).padStart(2, "0"))

        .join("");
}

async function hashToken(token) {
    const bytes = new TextEncoder().encode(token);

    const digest = await crypto.subtle.digest("SHA-256", bytes);

    return [...new Uint8Array(digest)]

        .map((byte) => byte.toString(16).padStart(2, "0"))

        .join("");
}

// Authenticate an ESP32 using its unique device token.

async function authenticateDevice(request, env, mailboxId) {
    const token = getBearerToken(request);

    if (!validToken(token)) return false;

    const tokenHash = await hashToken(token);

    const row = await env.DB.prepare(
        `SELECT 1 FROM devices

         WHERE mailbox_id = ? AND token_hash = ?`,
    )

        .bind(mailboxId, tokenHash)

        .first();

    return row !== null;
}

// Authenticate an iOS application using a mailbox credential.

async function authenticateMailbox(request, env, mailboxId) {
    const token = getBearerToken(request);

    if (!validToken(token)) return false;

    const tokenHash = await hashToken(token);

    const row = await env.DB.prepare(
        `SELECT 1 FROM mailbox_credentials

         WHERE mailbox_id = ? AND token_hash = ? AND revoked = 0`,
    )

        .bind(mailboxId, tokenHash)

        .first();

    return row !== null;
}

// Verify an ESP32's enrollment HMAC proof.

async function verifyDeviceProof(env, mailboxId, deviceToken, nonce, proof) {
    if (!env.ENROLLMENT_TOKEN || env.ENROLLMENT_TOKEN.length < 32) return false;

    const message = `letterpeek-claim-v1|${mailboxId}|${deviceToken}|${nonce}`;

    const key = await crypto.subtle.importKey(
        "raw",

        new TextEncoder().encode(env.ENROLLMENT_TOKEN),

        { name: "HMAC", hash: "SHA-256" },

        false,

        ["verify"],
    );

    const signature = new Uint8Array(
        proof.match(/../g).map((hex) => parseInt(hex, 16)),
    );

    return crypto.subtle.verify(
        "HMAC",

        key,

        signature,

        new TextEncoder().encode(message),
    );
}

// Registration proof format matches the current ESP32 firmware:
// HMAC-SHA256(ENROLLMENT_TOKEN, "letterpeek-claim-v1|ID|DEVICE_TOKEN|NONCE")
// The server, not the phone, creates and tracks the single-use nonce.
async function startDeviceChallenge(request, env) {
    let body;
    try {
        body = await readJson(request);
    } catch {
        return json({ error: "Invalid JSON" }, 400);
    }
    const { mailboxId, purpose } = body;
    if (
        !validMailboxId(mailboxId) ||
        !["register", "recover"].includes(purpose)
    )
        return json({ error: "Invalid challenge request" }, 400);
    if (!env.ENROLLMENT_TOKEN || env.ENROLLMENT_TOKEN.length < 32)
        return json({ error: "Enrollment not configured" }, 503);

    const device = await env.DB.prepare(
        "SELECT 1 FROM devices WHERE mailbox_id = ?",
    )
        .bind(mailboxId)
        .first();
    if (purpose === "register" && device)
        return json(
            { error: "Already registered; use recovery or ordinary pairing" },
            409,
        );
    if (purpose === "recover" && !device)
        return json({ error: "Device not registered" }, 404);

    // 16 random bytes encoded as 32 hex characters, matching ESP32 input.
    const nonce = randomToken().slice(0, 32);
    const expiresAt = nowSeconds() + CHALLENGE_SECONDS;
    // Preserve the deployed Worker's cleanup of expired challenges.
    await env.DB.prepare("DELETE FROM device_challenges WHERE expires_at <= ?")
        .bind(nowSeconds()).run();
    await env.DB.prepare(
        `INSERT INTO device_challenges(nonce, mailbox_id, purpose, expires_at, used)
         VALUES (?, ?, ?, ?, 0)`,
    )
        .bind(nonce, mailboxId, purpose, expiresAt)
        .run();
    return json({ mailboxId, nonce, purpose, expiresAt }, 201);
}

function validProofInput(body) {
    return (
        validMailboxId(body.mailboxId) &&
        validToken(body.deviceToken) &&
        typeof body.nonce === "string" &&
        /^[0-9a-f]{32}$/.test(body.nonce) &&
        typeof body.proof === "string" &&
        /^[0-9a-f]{64}$/.test(body.proof)
    );
}

async function consumeChallenge(env, mailboxId, nonce, purpose) {
    // UPDATE ... RETURNING makes concurrent attempts consume a nonce only once.
    return env.DB.prepare(
        `UPDATE device_challenges SET used = 1
         WHERE nonce = ? AND mailbox_id = ? AND purpose = ?
           AND used = 0 AND expires_at > ?
         RETURNING nonce`,
    )
        .bind(nonce, mailboxId, purpose, nowSeconds())
        .first();
}

async function verifyClaimBody(env, body) {
    if (!validProofInput(body)) return false;
    try {
        return await verifyDeviceProof(
            env,
            body.mailboxId,
            body.deviceToken,
            body.nonce,
            body.proof,
        );
    } catch {
        return false;
    }
}

// POST /device/register: enroll a new ESP32 once, and issue a one-use
// first phone credential directly in the registration transaction.
async function registerDevice(request, env) {
    let body;
    try {
        body = await readJson(request);
    } catch {
        return json({ error: "Invalid JSON" }, 400);
    }
    if (!(await verifyClaimBody(env, body)))
        return json({ error: "Invalid registration proof" }, 401);
    const { mailboxId, deviceToken, nonce } = body;
    const challenge = await consumeChallenge(env, mailboxId, nonce, "register");
    if (!challenge)
        return json({ error: "Challenge expired or already used" }, 409);

    const mailboxToken = randomToken();
    const appHash = await hashToken(mailboxToken);
    const deviceHash = await hashToken(deviceToken);
    try {
        const results = await env.DB.batch([
            env.DB.prepare(
                `INSERT INTO devices(mailbox_id, token_hash)
                 SELECT ?, ?
                 WHERE NOT EXISTS (SELECT 1 FROM mailbox_credentials WHERE mailbox_id = ?)
                 ON CONFLICT(mailbox_id) DO NOTHING`,
            ).bind(mailboxId, deviceHash, mailboxId),
            // Issue access only when this transaction inserted the device.
            env.DB.prepare(
                `INSERT INTO mailbox_credentials(token_hash, mailbox_id, created_at, revoked)
                 SELECT ?, ?, ?, 0 WHERE changes() = 1`,
            ).bind(appHash, mailboxId, nowSeconds()),
        ]);
        if (results[0].meta.changes !== 1 || results[1].meta.changes !== 1)
            return json({ error: "Device already registered" }, 409);
    } catch (error) {
        console.error("Registration failure:", error);
        return json({ error: "Registration failed" }, 500);
    }
    return json({ success: true, mailboxId, mailboxToken }, 201);
}

// POST /device/claim
// {mode:"recover", mailboxId, deviceToken, nonce, proof}
async function handleClaim(request, env) {
    let body;
    try {
        body = await readJson(request);
    } catch {
        return json({ error: "Invalid JSON" }, 400);
    }
    if (!validMailboxId(body.mailboxId))
        return json({ error: "Invalid mailbox ID" }, 400);

    const mailboxId = body.mailboxId;
    const mailboxToken = randomToken();
    const appHash = await hashToken(mailboxToken);
    const now = nowSeconds();

    if (body.mode === "recover") {
        if (!(await verifyClaimBody(env, body)))
            return json({ error: "Invalid recovery proof" }, 401);
        const hash = await hashToken(body.deviceToken);
        const device = await env.DB.prepare(
            "SELECT 1 FROM devices WHERE mailbox_id = ? AND token_hash = ?",
        )
            .bind(mailboxId, hash)
            .first();
        if (!device) return json({ error: "Device identity mismatch" }, 403);
        const challenge = await consumeChallenge(
            env,
            mailboxId,
            body.nonce,
            "recover",
        );
        if (!challenge)
            return json({ error: "Challenge expired or already used" }, 409);

        // D1 batch is transactional: revoke old phones, invalidate all pending
        // additions, then make this phone the owner.
        try {
            await env.DB.batch([
                env.DB.prepare(
                    "UPDATE mailbox_credentials SET revoked = 1 WHERE mailbox_id = ? AND revoked = 0",
                ).bind(mailboxId),
                env.DB.prepare(
                    `UPDATE pairing_requests SET consumed = 1
                     WHERE mailbox_id = ? AND consumed = 0`,
                ).bind(mailboxId),
                env.DB.prepare(
                    `INSERT INTO mailbox_credentials(token_hash, mailbox_id, created_at, revoked)
                     VALUES (?, ?, ?, 0)`,
                ).bind(appHash, mailboxId, now),
            ]);
        } catch (error) {
            console.error("Recovery failure:", error);
            return json({ error: "Recovery failed" }, 500);
        }
        return json(
            { success: true, mailboxId, mailboxToken, ownershipReset: true },
            201,
        );
    }
    return json({ error: "Invalid claim mode" }, 400);
}

// POST /mailboxes/:mailboxId/pair/start

async function startPairing(request, env, mailboxId) {
    if (!validMailboxId(mailboxId))
        return json({ error: "Invalid mailbox ID" }, 400);

    const device = await env.DB.prepare(
        `SELECT 1 FROM devices WHERE mailbox_id = ?`,
    )

        .bind(mailboxId)

        .first();

    if (!device) return json({ error: "Mailbox not registered" }, 404);

    const requestId = crypto.randomUUID();

    const requestSecret = randomToken();

    const secretHash = await hashToken(requestSecret);

    const expiresAt = nowSeconds() + PAIRING_SECONDS;

    await env.DB.prepare(
        `INSERT INTO pairing_requests

         (request_id, mailbox_id, secret_hash, status, expires_at, consumed)

         VALUES (?, ?, ?, 'pending', ?, 0)`,
    )

        .bind(requestId, mailboxId, secretHash, expiresAt)

        .run();

    return json({ requestId, requestSecret, expiresAt }, 201);
}

// GET /mailboxes/:mailboxId/pair/pending
async function pendingPairings(request, env, mailboxId) {
    if (!validMailboxId(mailboxId))
        return json({ error: "Invalid mailbox ID" }, 400);
    if (!(await authenticateMailbox(request, env, mailboxId)))
        return json({ error: "Unauthorized" }, 401);
    const result = await env.DB.prepare(
        `SELECT request_id AS requestId, expires_at AS expiresAt
         FROM pairing_requests
         WHERE mailbox_id = ? AND status = 'pending'
           AND consumed = 0 AND expires_at > ?
         ORDER BY expires_at ASC LIMIT 50`,
    )
        .bind(mailboxId, nowSeconds())
        .all();
    return json({ mailboxId, requests: result.results });
}

// POST /mailboxes/:mailboxId/pair/approve: only an existing paired phone.
async function approvePairing(request, env, mailboxId) {
    if (!validMailboxId(mailboxId))
        return json({ error: "Invalid mailbox ID" }, 400);
    if (!(await authenticateMailbox(request, env, mailboxId)))
        return json({ error: "Unauthorized" }, 401);
    let body;
    try {
        body = await readJson(request);
    } catch {
        return json({ error: "Invalid JSON" }, 400);
    }
    if (!validRequestId(body.requestId))
        return json({ error: "Invalid request ID" }, 400);
    const result = await env.DB.prepare(
        `UPDATE pairing_requests SET status = 'approved'
         WHERE request_id = ? AND mailbox_id = ? AND status = 'pending'
           AND consumed = 0 AND expires_at > ?
         RETURNING request_id`,
    )
        .bind(body.requestId, mailboxId, nowSeconds())
        .first();
    if (!result)
        return json({ error: "Pairing request unavailable or expired" }, 404);
    return json({
        success: true,
        requestId: body.requestId,
        status: "approved",
    });
}

// POST /mailboxes/:mailboxId/unpair: revoke only the calling phone.
async function unpairMailbox(request, env, mailboxId) {
    if (!validMailboxId(mailboxId))
        return json({ error: "Invalid mailbox ID" }, 400);
    const token = getBearerToken(request);
    if (!validToken(token)) return json({ error: "Unauthorized" }, 401);
    const tokenHash = await hashToken(token);
    const result = await env.DB.prepare(
        `UPDATE mailbox_credentials SET revoked = 1
         WHERE mailbox_id = ? AND token_hash = ? AND revoked = 0
         RETURNING token_hash`,
    )
        .bind(mailboxId, tokenHash)
        .first();
    if (!result) return json({ error: "Unauthorized" }, 401);
    return json({ success: true, mailboxId, unpaired: true });
}

// POST /mailboxes/:mailboxId/pair/complete

async function completePairing(request, env, mailboxId) {
    if (!validMailboxId(mailboxId))
        return json({ error: "Invalid mailbox ID" }, 400);

    let body;

    try {
        body = await readJson(request);
    } catch {
        return json({ error: "Invalid JSON" }, 400);
    }

    const { requestId, requestSecret } = body;

    if (!validRequestId(requestId) || !validToken(requestSecret))
        return json({ error: "Invalid pairing request" }, 400);

    const secretHash = await hashToken(requestSecret);

    const mailboxToken = randomToken();

    const tokenHash = await hashToken(mailboxToken);

    const now = nowSeconds();

    let results;

    try {
        results = await env.DB.batch([
            // Create a credential only for an approved request.

            env.DB.prepare(
                `INSERT INTO mailbox_credentials

                 (token_hash, mailbox_id, created_at, revoked)

                 SELECT ?, mailbox_id, ?, 0

                 FROM pairing_requests

                 WHERE request_id = ?

                   AND mailbox_id = ?

                   AND secret_hash = ?

                   AND status = 'approved'

                   AND consumed = 0

                   AND expires_at > ?`,
            ).bind(tokenHash, now, requestId, mailboxId, secretHash, now),

            // Consume the pairing request.

            env.DB.prepare(
                `UPDATE pairing_requests

                 SET consumed = 1

                 WHERE request_id = ?

                   AND mailbox_id = ?

                   AND consumed = 0

                   AND EXISTS (

                       SELECT 1 FROM mailbox_credentials

                       WHERE token_hash = ?

                   )`,
            ).bind(requestId, mailboxId, tokenHash),
        ]);
    } catch (error) {
        console.error("Pairing failed:", error);

        return json({ error: "Failed to save mailbox credential" }, 500);
    }

    if (results[0].meta.changes !== 1 || results[1].meta.changes !== 1)
        return json(
            { error: "Pairing invalid, expired, or already used" },

            409,
        );

    return json({ success: true, mailboxId, mailboxToken }, 201);
}

// POST /admin/mailboxes/:mailboxId/revoke-all

async function revokeAll(request, env, mailboxId) {
    if (!authorized(request, env.ADMIN_TOKEN))
        return json({ error: "Unauthorized" }, 401);

    if (!validMailboxId(mailboxId))
        return json({ error: "Invalid mailbox ID" }, 400);

    const result = await env.DB.prepare(
        `UPDATE mailbox_credentials

         SET revoked = 1

         WHERE mailbox_id = ? AND revoked = 0`,
    )

        .bind(mailboxId)

        .run();

    return json({
        success: true,

        mailboxId,

        revokedCount: result.meta.changes,
    });
}

function jpegResponse(object) {
    return new Response(object.body, {
        headers: {
            "Content-Type": "image/jpeg",

            "Cache-Control": "private, no-store",
        },
    });
}

// APNs subscriptions belong to a mailbox credential, so unpair/recovery/revoke-all
// immediately exclude that phone from future sends without trusting client cleanup.
async function updateNotifications(request, env, mailboxId) {
    if (!(await authenticateMailbox(request, env, mailboxId)))
        return json({ error: "Unauthorized" }, 401);
    let body;
    try { body = await readJson(request); }
    catch { return json({ error: "Invalid JSON" }, 400); }
    if (typeof body.enabled !== "boolean" || !["sandbox", "production"].includes(body.environment))
        return json({ error: "Invalid notification settings" }, 400);
    if (body.enabled && (typeof body.deviceToken !== "string" || !/^[0-9a-f]{2,512}$/.test(body.deviceToken) || body.deviceToken.length % 2))
        return json({ error: "Invalid APNs token" }, 400);
    const hash = await hashToken(getBearerToken(request));
    if (!body.enabled) {
        await env.DB.prepare("DELETE FROM push_subscriptions WHERE credential_hash = ? AND mailbox_id = ?")
            .bind(hash, mailboxId).run();
    } else {
        // Recheck access in the write itself to close a concurrent revocation race.
        await env.DB.prepare(`INSERT INTO push_subscriptions
            (credential_hash, mailbox_id, environment, device_token, updated_at)
            SELECT token_hash, mailbox_id, ?, ?, ? FROM mailbox_credentials
            WHERE token_hash = ? AND mailbox_id = ? AND revoked = 0
            ON CONFLICT(credential_hash, environment) DO UPDATE SET
            device_token = excluded.device_token, updated_at = excluded.updated_at`)
            .bind(body.environment, body.deviceToken, Date.now(), hash, mailboxId).run();
    }
    return json({ success: true });
}

function base64url(bytes) {
    return btoa(String.fromCharCode(...bytes)).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

let apnsProviderToken;
async function providerToken(env) {
    const now = nowSeconds();
    // Cache for 50 minutes; Apple rejects tokens older than one hour.
    if (apnsProviderToken?.key === env.APNS_PRIVATE_KEY && apnsProviderToken.keyID === env.APNS_KEY_ID &&
        apnsProviderToken.teamID === env.APNS_TEAM_ID && now - apnsProviderToken.issuedAt < 3000)
        return apnsProviderToken.token;
    const encode = value => base64url(new TextEncoder().encode(JSON.stringify(value)));
    const input = `${encode({ alg: "ES256", kid: env.APNS_KEY_ID })}.${encode({ iss: env.APNS_TEAM_ID, iat: now })}`;
    const pem = env.APNS_PRIVATE_KEY.replace(/\\n/g, "\n").replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
    const key = await crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(pem), ch => ch.charCodeAt(0)),
        { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
    const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(input));
    const token = `${input}.${base64url(new Uint8Array(signature))}`;
    apnsProviderToken = { key: env.APNS_PRIVATE_KEY, keyID: env.APNS_KEY_ID, teamID: env.APNS_TEAM_ID, issuedAt: now, token };
    return token;
}

async function notifyMailbox(env, mailboxId, filename, batteryAlert = null) {
    // Existing uploads continue working before APNs secrets are installed.
    if (!env.APNS_PRIVATE_KEY || !env.APNS_KEY_ID || !env.APNS_TEAM_ID || !env.APNS_TOPIC) return;
    const authorization = `bearer ${await providerToken(env)}`;
    const result = await env.DB.prepare(`SELECT DISTINCT p.device_token, p.environment
        FROM push_subscriptions p JOIN mailbox_credentials c
        ON c.token_hash = p.credential_hash AND c.mailbox_id = p.mailbox_id
        WHERE p.mailbox_id = ? AND c.revoked = 0`).bind(mailboxId).all();
    // Keep fan-out bounded in flight; one failed phone must not stop the others.
    for (let offset = 0; offset < result.results.length; offset += 10) {
        await Promise.allSettled(result.results.slice(offset, offset + 10).map(async subscription => {
            const host = subscription.environment === "production" ? "api.push.apple.com" : "api.sandbox.push.apple.com";
            const response = await fetch(`https://${host}/3/device/${subscription.device_token}`, {
                method: "POST", redirect: "error", signal: AbortSignal.timeout(10000),
                headers: { authorization, "apns-topic": env.APNS_TOPIC, "apns-push-type": "alert",
                    "apns-priority": "10", "apns-expiration": String(nowSeconds() + 3600), "content-type": "application/json" },
                body: JSON.stringify({ aps: { alert: { title: "LetterPeek", body: batteryAlert ?? "A new mailbox photo is ready." }, sound: "default" },
                    mailbox_id: mailboxId, ...(batteryAlert ? { event: "battery" } : { image_filename: filename }) }),
            });
            if (response.ok) {
                await response.arrayBuffer();
                console.log("APNs accepted notification", mailboxId, subscription.environment);
                return;
            }
            const failure = await response.json().catch(() => ({}));
            if (response.status === 410 && failure.reason === "Unregistered") {
                // Do not erase a token registered again after Apple's invalidation time.
                await env.DB.prepare(`DELETE FROM push_subscriptions WHERE device_token = ? AND environment = ?
                    AND updated_at < ?`).bind(subscription.device_token, subscription.environment, failure.timestamp ?? 0).run();
            } else if (response.status === 400 && failure.reason === "BadDeviceToken") {
                await env.DB.prepare("DELETE FROM push_subscriptions WHERE device_token = ? AND environment = ?")
                    .bind(subscription.device_token, subscription.environment).run();
            }
            // Avoid logging device tokens, credentials, or signed requests.
            console.error("APNs rejected notification", response.status, failure.reason ?? "Unknown");
        }).map(promise => promise.catch(error => {
            // Transport exceptions can contain the request URL, including its device token.
            const detail = String(error?.message ?? "Unknown transport error")
                .replace(/https?:\/\/\S+/g, "[redacted URL]")
                .replace(/[a-f0-9]{32,}/gi, "[redacted token]")
                .replace(/[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g, "[redacted]");
            console.error("APNs delivery request failed", mailboxId, error?.name ?? "Error", detail);
        })));
    }
}

// Battery telemetry v1 comes from the mailbox charger; voltage is not state of charge.
function parseBattery(text) {
    if (typeof text !== "string" || text.length > 480) return null;
    const fields = Object.create(null);
    for (const part of text.split(";")) {
        const index = part.indexOf("=");
        if (index < 1) return null;
        const key = part.slice(0, index), value = part.slice(index + 1);
        if (Object.hasOwn(fields, key)) return null;
        fields[key] = value;
    }
    if (fields.kind !== "battery" || fields.v !== "1" ||
        !/^[0-9]{1,5}$/.test(fields.vbat_mV ?? "") ||
        Number(fields.vbat_mV) > 20000 ||
        !/^[01]$/.test(fields.low ?? "") || !/^[01]$/.test(fields.critical ?? "") ||
        !/^[0-9a-fA-F]{4}$/.test(fields.fault ?? "") ||
        !/^[a-zA-Z0-9 _-]{1,48}$/.test(fields.charge_state ?? "")) return null;
    return { voltageMillivolts: Number(fields.vbat_mV), chargingState: fields.charge_state,
        low: fields.low === "1", critical: fields.critical === "1", fault: fields.fault.toUpperCase() };
}

async function updateBattery(request, env, mailboxId, ctx) {
    if (!(await authenticateDevice(request, env, mailboxId))) return json({ error: "Unauthorized" }, 401);
    let battery, body;
    try {
        if (Number(request.headers.get("Content-Length")) > 480) return json({ error: "Telemetry too large" }, 413);
        body = await request.text();
        battery = parseBattery(body);
    } catch { /* Invalid input below. */ }
    if (!battery) return json({ error: "Invalid battery telemetry" }, 400);
    const low = battery.critical ? 2 : battery.low ? 1 : 0;
    const bad = battery.fault !== "0000" ? 1 : 0;
    // Compute transitions atomically with the reading, so repeated LoRa/HTTP delivery
    // cannot repeatedly notify. Critical escalation gets its own alert.
    const row = await env.DB.prepare(`INSERT INTO battery_status
        (mailbox_id, reading, updated_at, low_level, bad_health, alert_low, alert_health)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(mailbox_id) DO UPDATE SET
        reading = excluded.reading, updated_at = excluded.updated_at,
        alert_low = CASE WHEN excluded.low_level > battery_status.low_level THEN 1 ELSE 0 END,
        alert_health = CASE WHEN excluded.bad_health > battery_status.bad_health THEN 1 ELSE 0 END,
        low_level = excluded.low_level, bad_health = excluded.bad_health
        RETURNING alert_low, alert_health`).bind(mailboxId, JSON.stringify(battery), nowSeconds(), low, bad,
            low ? 1 : 0, bad).first();
    console.log({ event: "battery_received", mailboxId, body, battery });
    if (row.alert_low || row.alert_health) {
        const message = [row.alert_low ? (battery.critical ? "Mailbox battery charge is critically low." : "Mailbox battery charge is low.") : null,
            row.alert_health ? "Mailbox battery reports a fault. Check the battery and charger." : null].filter(Boolean).join(" ");
        const notification = notifyMailbox(env, mailboxId, null, message).catch(() => console.error("Battery notification delivery failed"));
        if (ctx?.waitUntil) ctx.waitUntil(notification); else await notification;
    }
    return json({ success: true });
}

async function getBattery(request, env, mailboxId) {
    if (!(await authenticateMailbox(request, env, mailboxId))) return json({ error: "Unauthorized" }, 401);
    const row = await env.DB.prepare("SELECT reading, updated_at FROM battery_status WHERE mailbox_id = ?").bind(mailboxId).first();
    return json({ mailboxId, battery: row ? { ...JSON.parse(row.reading), updatedAt: row.updated_at } : null });
}

// Settings live on the server so consent applies when every phone is closed.
async function detectionSettings(env, mailboxId) {
    return await env.DB.prepare("SELECT enabled, revision FROM detection_settings WHERE mailbox_id = ?")
        .bind(mailboxId).first();
}

async function mailDetection(request, env, mailboxId) {
    if (!(await authenticateMailbox(request, env, mailboxId))) return json({ error: "Unauthorized" }, 401);
    if (request.method === "POST") {
        let body;
        try { body = await readJson(request); } catch { return json({ error: "Invalid JSON" }, 400); }
        if (typeof body.enabled !== "boolean") return json({ error: "Expected enabled boolean" }, 400);
        if (body.enabled && !env.ROBOFLOW_API_KEY) return json({ error: "Mail detection is not configured yet" }, 503);
        // A new revision invalidates jobs and results from any earlier consent period.
        await env.DB.prepare(`INSERT INTO detection_settings (mailbox_id, enabled, revision) VALUES (?, ?, ?)
            ON CONFLICT(mailbox_id) DO UPDATE SET enabled = excluded.enabled, revision = excluded.revision`)
            .bind(mailboxId, body.enabled ? 1 : 0, crypto.randomUUID()).run();
    }
    const settings = await detectionSettings(env, mailboxId);
    const enabled = settings?.enabled === 1;
    let result = null;
    const etag = new URL(request.url).searchParams.get("etag");
    if (enabled && etag && etag.length <= 200) {
        // Match the actual displayed JPEG, then use its unique upload ID, not a mutable latest result.
        const latest = await env.MAILBOX_BUCKET.head(`${mailboxId}/latest.jpg`);
        if (latest?.httpEtag === etag && latest.customMetadata?.filename) {
            const row = await env.DB.prepare(`SELECT status, mail_present, created_at FROM detection_results
                WHERE mailbox_id = ? AND filename = ? AND revision = ?`)
                .bind(mailboxId, latest.customMetadata.filename, settings.revision).first();
            if (row) result = { status: row.status === "pending" && nowSeconds() - row.created_at > 60 ? "unavailable" : row.status, mailPresent: row.mail_present === null ? null : row.mail_present === 1 };
        }
    }
    return json({ mailboxId, enabled, available: Boolean(env.ROBOFLOW_API_KEY), result });
}

async function detectMail(env, mailboxId, filename, data) {
    const settings = await detectionSettings(env, mailboxId);
    if (settings?.enabled !== 1) return;
    const revision = settings.revision;
    await env.DB.prepare(`INSERT INTO detection_results (mailbox_id, filename, revision, status, mail_present, created_at)
        VALUES (?, ?, ?, 'pending', NULL, ?)`).bind(mailboxId, filename, revision, nowSeconds()).run();
    let status = "unavailable", present = null;
    let failure = "request_failed";
    try {
        // Recheck consent immediately before sending the image to the third party.
        const current = await detectionSettings(env, mailboxId);
        if (current?.enabled !== 1 || current.revision !== revision) return;
        if (!env.ROBOFLOW_API_KEY) throw new Error("Detection not configured");
        let binary = "";
        for (const byte of new Uint8Array(data)) binary += String.fromCharCode(byte);
        const response = await fetch("https://serverless.roboflow.com/doms-workspace-eevch/workflows/mailbox-mail-check-1796161528785", {
            method: "POST", redirect: "error", signal: AbortSignal.timeout(20000),
            headers: { "Content-Type": "application/json", Authorization: `Bearer ${env.ROBOFLOW_API_KEY}` },
            body: JSON.stringify({ inputs: { image: { type: "base64", value: btoa(binary) } } }),
        });
        if (!response.ok) {
            failure = `http_${response.status}`;
            throw new Error("Inference failed");
        }
        failure = "invalid_json";
        const payload = await response.json();
        // Hosted Workflows wraps outputs; also accept the direct output supplied in testing.
        const outputs = Array.isArray(payload) ? payload : payload?.outputs;
        if (!Array.isArray(outputs) || outputs.length !== 1 || typeof outputs[0]?.mail_present !== "boolean") {
            failure = Array.isArray(outputs) && outputs.length === 1 && outputs[0] &&
                typeof outputs[0] === "object" && Object.keys(outputs[0]).length === 0
                ? "missing_workflow_output" : "invalid_workflow_output";
            throw new Error("Invalid inference response");
        }
        present = outputs[0].mail_present ? 1 : 0;
        status = "complete";
    } catch {
        // Never log keys, photos, or provider response bodies; failures are never treated as empty.
        console.error("Mailbox mail detection unavailable", failure);
    }
    await env.DB.prepare(`UPDATE detection_results SET status = ?, mail_present = ?
        WHERE mailbox_id = ? AND filename = ? AND revision = ?`)
        .bind(status, present, mailboxId, filename, revision).run();
    // Only a confirmed empty result from the current opt-in period suppresses an alert.
    const current = await detectionSettings(env, mailboxId);
    if (current?.enabled === 1 && current.revision === revision && status === "complete")
        return present === 1;
    return null;
}

async function notifyPhotoUpload(env, mailboxId, filename, data) {
    let present;
    try { present = await detectMail(env, mailboxId, filename, data); }
    catch { console.error("Mailbox mail detection failed"); }
    if (present === false) {
        console.log("Empty mailbox photo notification skipped", mailboxId);
        return;
    }
    await notifyMailbox(env, mailboxId, filename);
}

// POST /mailboxes/:mailboxId/upload

async function uploadImage(request, env, mailboxId, ctx) {
    if (!(await authenticateDevice(request, env, mailboxId)))
        return json({ error: "Unauthorized" }, 401);

    const contentType = request.headers

        .get("Content-Type")

        ?.split(";")[0]

        .trim();

    if (contentType !== "image/jpeg")
        return json({ error: "Expected image/jpeg" }, 415);

    const declaredSize = Number(request.headers.get("Content-Length"));

    if (declaredSize > MAX_IMAGE_SIZE)
        return json({ error: "Image too large" }, 413);

    const data = await request.arrayBuffer();

    if (data.byteLength < 4 || data.byteLength > MAX_IMAGE_SIZE)
        return json({ error: "Invalid image size" }, 400);

    // Check the JPEG start and end markers.

    const bytes = new Uint8Array(data);

    if (
        bytes[0] !== 0xff ||
        bytes[1] !== 0xd8 ||
        bytes[bytes.length - 2] !== 0xff ||
        bytes[bytes.length - 1] !== 0xd9
    )
        return json({ error: "Invalid JPEG" }, 400);

    const timestamp = new Date().toISOString().replace(/:/g, "-");

    const filename = `${timestamp}-${crypto.randomUUID()}.jpg`;

    const key = `${mailboxId}/images/${filename}`;

    const latestKey = `${mailboxId}/latest.jpg`;

    // Store the historical image.

    await env.MAILBOX_BUCKET.put(key, data, {
        httpMetadata: { contentType: "image/jpeg" },
    });

    // Update the latest image.

    await env.MAILBOX_BUCKET.put(latestKey, data, {
        customMetadata: { filename },
        httpMetadata: { contentType: "image/jpeg", cacheControl: "no-store" },
    });

    // Save/upload completes promptly; notification waits for this photo's inference.
    const notification = notifyPhotoUpload(env, mailboxId, filename, data).catch(() => {
        console.error("Mailbox notification delivery failed");
    });
    if (ctx?.waitUntil) ctx.waitUntil(notification);
    else await notification;
    return json({ success: true, mailboxId, key, size: data.byteLength });
}

// GET /mailboxes/:mailboxId/latest

async function getLatestImage(request, env, mailboxId) {
    if (!(await authenticateMailbox(request, env, mailboxId)))
        return json({ error: "Unauthorized" }, 401);

    // Authenticate above even when the client already holds the photo.
    const condition = new Headers();
    const etag = request.headers.get("If-None-Match");
    if (etag) condition.set("If-None-Match", etag);
    const object = await env.MAILBOX_BUCKET.get(`${mailboxId}/latest.jpg`, {
        onlyIf: condition,
    });
    if (!object) return json({ error: "No image found" }, 404);
    const headers = {
        "ETag": object.httpEtag,
        "Cache-Control": "private, no-cache",
    };
    if (!("body" in object)) return new Response(null, { status: 304, headers });
    return new Response(object.body, {
        headers: { ...headers, "Content-Type": "image/jpeg" },
    });
}

// GET /mailboxes/:mailboxId/images

async function listImages(request, env, mailboxId) {
    if (!(await authenticateMailbox(request, env, mailboxId)))
        return json({ error: "Unauthorized" }, 401);

    const url = new URL(request.url);

    const cursor = url.searchParams.get("cursor");

    if (cursor && cursor.length > 4096)
        return json({ error: "Invalid cursor" }, 400);

    const prefix = `${mailboxId}/images/`;

    const options = { prefix, limit: 100, ...(cursor ? { cursor } : {}) };

    const result = await env.MAILBOX_BUCKET.list(options);

    const images = result.objects

        .map((object) => ({
            key: object.key,

            filename: object.key.slice(prefix.length),

            size: object.size,

            uploaded: object.uploaded.toISOString(),
        }))

        .sort((a, b) => b.uploaded.localeCompare(a.uploaded));

    return json({
        mailboxId,

        images,

        truncated: result.truncated,

        nextCursor: result.truncated ? (result.cursor ?? null) : null,
    });
}

// GET /mailboxes/:mailboxId/images/:filename

async function getOldImage(request, env, mailboxId, filename) {
    if (!/^[A-Za-z0-9._-]+\.jpg$/.test(filename))
        return json({ error: "Invalid image path" }, 400);

    if (!(await authenticateMailbox(request, env, mailboxId)))
        return json({ error: "Unauthorized" }, 401);

    const object = await env.MAILBOX_BUCKET.get(
        `${mailboxId}/images/${filename}`,
    );

    if (!object) return json({ error: "Image not found" }, 404);

    return jpegResponse(object);
}

export default {
    async fetch(request, env, ctx) {
        const url = new URL(request.url);

        const path = url.pathname.split("/").filter(Boolean);

        const method = request.method;

        // GET /

        if (method === "GET" && url.pathname === "/")
            return new Response("LetterPeek API");

        // Device challenges, registration and claim
        if (method === "POST" && url.pathname === "/device/challenge")
            return startDeviceChallenge(request, env);

        if (method === "POST" && url.pathname === "/device/register")
            return registerDevice(request, env);

        if (method === "POST" && url.pathname === "/device/claim")
            return handleClaim(request, env);

        // POST /mailboxes/:id/pair/start

        // POST /mailboxes/:id/pair/complete

        if (
            method === "POST" &&
            path.length === 4 &&
            path[0] === "mailboxes" &&
            path[2] === "pair"
        ) {
            const mailboxId = path[1];

            if (path[3] === "start")
                return startPairing(request, env, mailboxId);

            if (path[3] === "complete")
                return completePairing(request, env, mailboxId);

            if (path[3] === "approve")
                return approvePairing(request, env, mailboxId);
        }

        // GET /mailboxes/:id/pair/pending
        if (
            method === "GET" &&
            path.length === 4 &&
            path[0] === "mailboxes" &&
            path[2] === "pair" &&
            path[3] === "pending"
        )
            return pendingPairings(request, env, path[1]);

        // POST /mailboxes/:id/unpair
        if (
            method === "POST" &&
            path.length === 3 &&
            path[0] === "mailboxes" &&
            path[2] === "unpair"
        )
            return unpairMailbox(request, env, path[1]);

        // POST /admin/mailboxes/:id/revoke-all

        if (
            method === "POST" &&
            path.length === 4 &&
            path[0] === "admin" &&
            path[1] === "mailboxes" &&
            path[3] === "revoke-all"
        )
            return revokeAll(request, env, path[2]);

        // GET /mailboxes/:id/images/:filename

        if (
            method === "GET" &&
            path.length === 4 &&
            path[0] === "mailboxes" &&
            path[2] === "images"
        ) {
            if (!validMailboxId(path[1]))
                return json({ error: "Invalid mailbox ID" }, 400);

            return getOldImage(request, env, path[1], path[3]);
        }

        // Mailbox-specific endpoints.

        if (path.length === 3 && path[0] === "mailboxes") {
            const mailboxId = path[1];

            const action = path[2];

            if (!validMailboxId(mailboxId))
                return json({ error: "Invalid mailbox ID" }, 400);

            if (action === "detection" && (method === "GET" || method === "POST"))
                return mailDetection(request, env, mailboxId);

            if (action === "battery" && method === "POST") return updateBattery(request, env, mailboxId, ctx);
            if (action === "battery" && method === "GET") return getBattery(request, env, mailboxId);

            if (method === "POST" && action === "notifications")
                return updateNotifications(request, env, mailboxId);

            // POST /mailboxes/:id/upload

            if (method === "POST" && action === "upload")
                return uploadImage(request, env, mailboxId, ctx);

            // GET /mailboxes/:id/latest

            if (method === "GET" && action === "latest")
                return getLatestImage(request, env, mailboxId);

            // GET /mailboxes/:id/images

            if (method === "GET" && action === "images")
                return listImages(request, env, mailboxId);
        }

        return json({ error: "Not found" }, 404);
    },
};
