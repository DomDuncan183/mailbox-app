
const MAX_IMAGE_SIZE = 128 * 1024;
const PAIRING_SECONDS = 10 * 60;

function validMailboxId(id) {
  return /^MB-[A-Z0-9]{4}$/.test(id);
}

function nowSeconds() {
  return Math.floor(Date.now() / 1000);
}

function json(data, status = 200) {
  return Response.json(data, {
    status,
    headers: { "Cache-Control": "no-store" }
  });
}

function getBearerToken(request) {
  const header = request.headers.get("Authorization");
  return header?.startsWith("Bearer ")
    ? header.slice(7)
    : null;
}

function authorized(request, secret) {
  return Boolean(secret) &&
    getBearerToken(request) === secret;
}

function randomToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(32));

  return [...bytes]
    .map(b => b.toString(16).padStart(2, "0"))
    .join("");
}

async function hashToken(token) {
  const bytes = new TextEncoder().encode(token);
  const digest = await crypto.subtle.digest("SHA-256", bytes);

  return [...new Uint8Array(digest)]
    .map(b => b.toString(16).padStart(2, "0"))
    .join("");
}

function validToken(token) {
  return typeof token === "string" &&
    /^[0-9a-f]{64}$/.test(token);
}

async function readJson(request) {
  const length = Number(request.headers.get("Content-Length"));

  if (length > 4096) {
    throw new Error("Request too large");
  }

  const text = await request.text();

  if (text.length > 4096) {
    throw new Error("Request too large");
  }

  const body = JSON.parse(text);

  if (!body || typeof body !== "object" ||
      Array.isArray(body)) {
    throw new Error("Invalid JSON");
  }

  return body;
}

// Verify an ESP32's unique credential.
async function authenticateDevice(request, env, mailboxId) {
  const token = getBearerToken(request);
  if (!validToken(token)) return false;

  const tokenHash = await hashToken(token);

  const row = await env.DB.prepare(
    `SELECT 1 FROM devices
     WHERE mailbox_id = ? AND token_hash = ?`
  ).bind(mailboxId, tokenHash).first();

  return row !== null;
}

// Verify an iOS mailbox credential.
async function authenticateMailbox(request, env, mailboxId) {
  const token = getBearerToken(request);
  if (!validToken(token)) return false;

  const tokenHash = await hashToken(token);

  const row = await env.DB.prepare(
    `SELECT 1 FROM mailbox_credentials
     WHERE mailbox_id = ?
       AND token_hash = ?
       AND revoked = 0`
  ).bind(mailboxId, tokenHash).first();

  return row !== null;
}

// Upload a JPEG and preserve its history.
async function uploadImage(request, env, mailboxId) {
  // Retain shared upload authentication for the prototype.
  if (!authorized(request, env.UPLOAD_TOKEN)) {
    return json({ error: "Unauthorized" }, 401);
  }

  const contentType = request.headers
    .get("Content-Type")?.split(";")[0].trim();

  if (contentType !== "image/jpeg") {
    return json({ error: "Expected image/jpeg" }, 415);
  }

  const declaredSize = Number(
    request.headers.get("Content-Length")
  );

  if (declaredSize > MAX_IMAGE_SIZE) {
    return json({ error: "Image too large" }, 413);
  }

  const data = await request.arrayBuffer();

  if (data.byteLength < 4 ||
      data.byteLength > MAX_IMAGE_SIZE) {
    return json({ error: "Invalid image size" }, 400);
  }

  const bytes = new Uint8Array(data);

  // Basic JPEG signature check.
  if (bytes[0] !== 0xFF ||
      bytes[1] !== 0xD8 ||
      bytes[bytes.length - 2] !== 0xFF ||
      bytes[bytes.length - 1] !== 0xD9) {
    return json({ error: "Invalid JPEG" }, 400);
  }

  const timestamp = new Date()
    .toISOString()
    .replace(/:/g, "-");

  const filename = `${timestamp}-${crypto.randomUUID()}.jpg`;

  const key = `${mailboxId}/images/${filename}`;
  const latestKey = `${mailboxId}/latest.jpg`;

  // Store historical image.
  await env.MAILBOX_BUCKET.put(key, data, {
    httpMetadata: { contentType: "image/jpeg" }
  });

  // Update the latest image.
  await env.MAILBOX_BUCKET.put(latestKey, data, {
    httpMetadata: {
      contentType: "image/jpeg",
      cacheControl: "no-store"
    }
  });

  return json({
    success: true,
    mailboxId,
    key,
    size: data.byteLength
  });
}

function jpegResponse(object) {
  return new Response(object.body, {
    headers: {
      "Content-Type": "image/jpeg",
      "Cache-Control": "private, no-store"
    }
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname.split("/").filter(Boolean);
    const method = request.method;

    // GET /
    if (method === "GET" && url.pathname === "/") {
      return new Response("LetterPeek API");
    }

    // ESP32 enrollment. ENROLLMENT_TOKEN is a separate prototype bootstrap
    // secret installed in firmware and Worker secrets, never in the iOS app.
    if (method === "POST" && url.pathname === "/device/enroll") {
      if (!authorized(request, env.ENROLLMENT_TOKEN)) {
        return json({ error: "Unauthorized" }, 401);
      }
      let body;
      try { body = await readJson(request); }
      catch { return json({ error: "Invalid JSON" }, 400); }
      const { mailboxId, deviceToken } = body;
      if (typeof mailboxId !== "string" || !validMailboxId(mailboxId) || !validToken(deviceToken)) {
        return json({ error: "Invalid enrollment" }, 400);
      }
      const tokenHash = await hashToken(deviceToken);
      // Enrollment is idempotent. Never replace an existing device identity.
      await env.DB.prepare(
        `INSERT INTO devices (mailbox_id, token_hash) VALUES (?, ?)
         ON CONFLICT(mailbox_id) DO NOTHING`
      ).bind(mailboxId, tokenHash).run();
      const existing = await env.DB.prepare(
        `SELECT token_hash FROM devices WHERE mailbox_id = ?`
      ).bind(mailboxId).first();
      if (!existing || existing.token_hash !== tokenHash) {
        return json({ error: "Device identity conflict; administrator recovery required" }, 409);
      }
      return json({ success: true, mailboxId }, 200);
    }

    // ------------------------------------------
    // iOS: Start pairing
    // POST /mailboxes/MB-XXXX/pair/start
    // ------------------------------------------
    if (method === "POST" &&
        path.length === 4 &&
        path[0] === "mailboxes" &&
        path[2] === "pair" &&
        path[3] === "start") {

      const mailboxId = path[1];

      if (!validMailboxId(mailboxId)) {
        return json({ error: "Invalid mailbox ID" }, 400);
      }

      const device = await env.DB.prepare(
        `SELECT 1 FROM devices
         WHERE mailbox_id = ?`
      ).bind(mailboxId).first();

      if (!device) {
        return json({ error: "Mailbox not registered" }, 404);
      }

      const requestId = crypto.randomUUID();
      const requestSecret = randomToken();
      const secretHash = await hashToken(requestSecret);
      const expiresAt = nowSeconds() + PAIRING_SECONDS;

      await env.DB.prepare(
        `INSERT INTO pairing_requests
         (request_id, mailbox_id, secret_hash,
          status, expires_at, consumed)
         VALUES (?, ?, ?, 'pending', ?, 0)`
      ).bind(
        requestId,
        mailboxId,
        secretHash,
        expiresAt
      ).run();

      return json({
        requestId,
        requestSecret,
        expiresAt
      }, 201);
    }

    // ------------------------------------------
    // ESP32: Approve pairing
    // POST /device/MB-XXXX/pair/approve
    // ------------------------------------------
    if (method === "POST" &&
        path.length === 4 &&
        path[0] === "device" &&
        path[2] === "pair" &&
        path[3] === "approve") {

      const mailboxId = path[1];

      if (!validMailboxId(mailboxId)) {
        return json({ error: "Invalid mailbox ID" }, 400);
      }

      if (!await authenticateDevice(
        request, env, mailboxId
      )) {
        return json({ error: "Unauthorized" }, 401);
      }

      let body;
      try {
        body = await readJson(request);
      } catch {
        return json({ error: "Invalid JSON" }, 400);
      }

      const requestId = body.requestId;

      if (typeof requestId !== "string" ||
          !/^[0-9a-f-]{36}$/.test(requestId)) {
        return json({ error: "Invalid request ID" }, 400);
      }

      const result = await env.DB.prepare(
        `UPDATE pairing_requests
         SET status = 'approved'
         WHERE request_id = ?
           AND mailbox_id = ?
           AND status = 'pending'
           AND consumed = 0
           AND expires_at > ?
         RETURNING request_id`
      ).bind(
        requestId,
        mailboxId,
        nowSeconds()
      ).first();

      if (!result) {
        return json({
          error: "Pairing request unavailable or expired"
        }, 404);
      }

      return json({
        success: true,
        requestId,
        status: "approved"
      });
    }

    // ------------------------------------------
    // iOS: Complete pairing
    // POST /mailboxes/MB-XXXX/pair/complete
    // ------------------------------------------
    if (method === "POST" &&
        path.length === 4 &&
        path[0] === "mailboxes" &&
        path[2] === "pair" &&
        path[3] === "complete") {

      const mailboxId = path[1];

      if (!validMailboxId(mailboxId)) {
        return json({ error: "Invalid mailbox ID" }, 400);
      }

      let body;
      try {
        body = await readJson(request);
      } catch {
        return json({ error: "Invalid JSON" }, 400);
      }

      const { requestId, requestSecret } = body;

      if (typeof requestId !== "string" ||
          !/^[0-9a-f-]{36}$/.test(requestId) ||
          !validToken(requestSecret)) {
        return json({ error: "Invalid pairing request" }, 400);
      }

      const secretHash = await hashToken(requestSecret);
      const mailboxToken = randomToken();
      const tokenHash = await hashToken(mailboxToken);
      const now = nowSeconds();

      let results;

      try {
        results = await env.DB.batch([
          // Create a credential only for a valid,
          // approved, unconsumed pairing request.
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
               AND expires_at > ?`
          ).bind(
            tokenHash,
            now,
            requestId,
            mailboxId,
            secretHash,
            now
          ),

          // Consume the request if the credential exists.
          env.DB.prepare(
            `UPDATE pairing_requests
             SET consumed = 1
             WHERE request_id = ?
               AND mailbox_id = ?
               AND consumed = 0
               AND EXISTS (
                 SELECT 1 FROM mailbox_credentials
                 WHERE token_hash = ?
               )`
          ).bind(
            requestId,
            mailboxId,
            tokenHash
          )
        ]);

      } catch (error) {
        console.error("D1 ERROR MESSAGE:", error.message);
        console.error("D1 ERROR CAUSE:", error.cause?.message);

        return json({
          error: "Failed to save mailbox credential"
        }, 500);
      }

      if (results[0].meta.changes !== 1 ||
          results[1].meta.changes !== 1) {
        return json({
          error: "Pairing invalid, expired, or already used"
        }, 409);
      }

      return json({
        success: true,
        mailboxId,
        mailboxToken
      }, 201);
    }

    // ------------------------------------------
    // ADMIN: Revoke all app credentials
    // POST /admin/mailboxes/MB-XXXX/revoke-all
    // ------------------------------------------
    if (method === "POST" &&
        path.length === 4 &&
        path[0] === "admin" &&
        path[1] === "mailboxes" &&
        path[3] === "revoke-all") {

      if (!authorized(request, env.ADMIN_TOKEN)) {
        return json({ error: "Unauthorized" }, 401);
      }

      const mailboxId = path[2];

      if (!validMailboxId(mailboxId)) {
        return json({ error: "Invalid mailbox ID" }, 400);
      }

      const result = await env.DB.prepare(
        `UPDATE mailbox_credentials
         SET revoked = 1
         WHERE mailbox_id = ? AND revoked = 0`
      ).bind(mailboxId).run();

      return json({
        success: true,
        mailboxId,
        revokedCount: result.meta.changes
      });
    }

    // ------------------------------------------
    // iOS: Retrieve one historical JPEG
    // GET /mailboxes/MB-XXXX/images/FILENAME.jpg
    // ------------------------------------------
    if (method === "GET" &&
        path.length === 4 &&
        path[0] === "mailboxes" &&
        path[2] === "images") {

      const mailboxId = path[1];
      const filename = path[3];

      if (!validMailboxId(mailboxId) ||
          !/^[A-Za-z0-9._-]+\.jpg$/.test(filename)) {
        return json({ error: "Invalid image path" }, 400);
      }

      if (!await authenticateMailbox(
        request, env, mailboxId
      )) {
        return json({ error: "Unauthorized" }, 401);
      }

      const object = await env.MAILBOX_BUCKET.get(
        `${mailboxId}/images/${filename}`
      );

      if (!object) {
        return json({ error: "Image not found" }, 404);
      }

      return jpegResponse(object);
    }

    // ------------------------------------------
    // Mailbox-specific endpoints
    // ------------------------------------------
    if (path.length === 3 &&
        path[0] === "mailboxes") {

      const mailboxId = path[1];
      const action = path[2];

      if (!validMailboxId(mailboxId)) {
        return json({ error: "Invalid mailbox ID" }, 400);
      }

      // ESP32: Upload JPEG.
      if (method === "POST" && action === "upload") {
        return uploadImage(request, env, mailboxId);
      }

      // iOS: Retrieve latest JPEG.
      if (method === "GET" && action === "latest") {
        if (!await authenticateMailbox(
          request, env, mailboxId
        )) {
          return json({ error: "Unauthorized" }, 401);
        }

        const object = await env.MAILBOX_BUCKET.get(
          `${mailboxId}/latest.jpg`
        );

        if (!object) {
          return json({ error: "No image found" }, 404);
        }

        return jpegResponse(object);
      }

      // iOS: List historical images.
      if (method === "GET" && action === "images") {
        if (!await authenticateMailbox(
          request, env, mailboxId
        )) {
          return json({ error: "Unauthorized" }, 401);
        }

        const cursor = url.searchParams.get("cursor");

        if (cursor && cursor.length > 4096) {
          return json({ error: "Invalid cursor" }, 400);
        }

        const options = {
          prefix: `${mailboxId}/images/`,
          limit: 100,
          ...(cursor ? { cursor } : {})
        };

        const result = await env.MAILBOX_BUCKET.list(options);

        const images = result.objects
          .map(object => ({
            key: object.key,
            filename: object.key.slice(
              `${mailboxId}/images/`.length
            ),
            size: object.size,
            uploaded: object.uploaded.toISOString()
          }))
          .sort((a, b) =>
            b.uploaded.localeCompare(a.uploaded)
          );

        return json({
          mailboxId,
          images,
          truncated: result.truncated,
          nextCursor: result.truncated
            ? (result.cursor ?? null)
            : null
        });
      }
    }

    return json({ error: "Not found" }, 404);
  }
};