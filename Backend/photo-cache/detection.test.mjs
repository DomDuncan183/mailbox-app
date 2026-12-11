import assert from 'node:assert/strict';
import { webcrypto, createHash } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import worker from './worker.js';
globalThis.crypto ??= webcrypto;
const db = new DatabaseSync(':memory:');
for (const file of ['../schema.sql', './notifications.sql', './detection.sql'])
    db.exec(readFileSync(new URL(file, import.meta.url), 'utf8'));
const phone = 'a'.repeat(64), device = 'b'.repeat(64), other = 'c'.repeat(64);
const hash = s => createHash('sha256').update(s).digest('hex');
db.prepare('INSERT INTO devices VALUES (?, ?)').run('MB-A3F2', hash(device));
db.prepare('INSERT INTO mailbox_credentials VALUES (?, ?, ?, 0)').run(hash(phone), 'MB-A3F2', 1);
const objects = new Map();
const env = {
    DB: { prepare(sql) { return { bind(...args) { return {
        async first() { return db.prepare(sql).get(...args) ?? null; },
        async all() { return { results: db.prepare(sql).all(...args) }; },
        async run() { return { meta: db.prepare(sql).run(...args) }; },
    }; } }; } },
    MAILBOX_BUCKET: {
        async put(key, data, options) { objects.set(key, { ...options, httpEtag: '"' + hash(Buffer.from(data)) + '"' }); },
        async head(key) { return objects.get(key) ?? null; },
    },
};
const signingKey = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
env.APNS_PRIVATE_KEY = `-----BEGIN PRIVATE KEY-----\n${Buffer.from(await crypto.subtle.exportKey('pkcs8', signingKey.privateKey)).toString('base64')}\n-----END PRIVATE KEY-----`;
env.APNS_KEY_ID = 'TESTKEY001'; env.APNS_TEAM_ID = 'TESTTEAM01'; env.APNS_TOPIC = 'test.mailbox';
db.prepare('INSERT INTO push_subscriptions VALUES (?, ?, ?, ?, ?)').run(hash(phone), 'MB-A3F2', 'sandbox', '1'.repeat(64), Date.now());
const alerts = [];
let infer;
globalThis.fetch = async (url, options) => {
    if (url.startsWith('https://api.sandbox.push.apple.com/')) {
        alerts.push(JSON.parse(options.body));
        return new Response(null, { status: 200 });
    }
    return infer(url, options);
};
const call = (method = 'GET', body, token = phone, etag) => worker.fetch(new Request(
    'https://worker.example/mailboxes/MB-A3F2/detection' + (etag ? '?etag=' + encodeURIComponent(etag) : ''), {
        method, headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
    }), env);
const state = async etag => (await call('GET', undefined, phone, etag)).json();
const setting = enabled => call('POST', { enabled });
const pending = [];
const upload = async (marker = 0) => {
    const bytes = new Uint8Array([255, 216, marker, 255, 217]);
    const response = await worker.fetch(new Request('https://worker.example/mailboxes/MB-A3F2/upload', {
        method: 'POST', headers: { Authorization: `Bearer ${device}`, 'Content-Type': 'image/jpeg' }, body: bytes,
    }), env, { waitUntil(p) { pending.push(p); } });
    assert.equal(response.status, 200);
    return objects.get('MB-A3F2/latest.jpg').httpEtag;
};
const drain = async () => { await Promise.all(pending.splice(0)); };
let calls = 0, payload = [{ mail_present: true }];
infer = async (url, options) => {
    calls++;
    assert.equal(url, 'https://serverless.roboflow.com/doms-workspace-eevch/workflows/mailbox-mail-check-1796161528785');
    assert.equal(options.headers.Authorization, 'Bearer test-only-key');
    assert.equal(options.redirect, 'error');
    const image = JSON.parse(options.body).inputs.image;
    assert.equal(image.type, 'base64');
    assert.equal(Buffer.from(image.value, 'base64')[0], 255);
    return Response.json(payload);
};
assert.equal((await state()).enabled, false);
for (const token of [device, other]) assert.equal((await call('GET', undefined, token)).status, 401);
assert.equal((await call('POST', { enabled: true }, other)).status, 401);
assert.equal((await call('POST', { enabled: 'yes' })).status, 400);
assert.equal((await setting(true)).status, 503);
await upload(); await drain(); assert.equal(calls, 0);
assert.equal(alerts.length, 1, "Detection off sends normal notification");
env.ROBOFLOW_API_KEY = 'test-only-key';
assert.equal((await setting(true)).status, 200);
let etag = await upload(1); await drain();
assert.deepEqual((await state(etag)).result, { status: 'complete', mailPresent: true });
assert.equal((await state('wrong-photo')).result, null);
assert.equal(alerts.length, 2, 'Mail detected sends notification');
payload = { outputs: [{ mail_present: false }] };
etag = await upload(2); await drain();
assert.deepEqual((await state(etag)).result, { status: 'complete', mailPresent: false });
assert.equal(alerts.length, 2, 'Empty image must not send a notification');
for (const invalid of [[{ mail_present: 'false' }], {}, [{ mail_present: null }], { outputs: [{}], profiler_trace: [] }]) {
    const before = alerts.length;
    payload = invalid;
    etag = await upload(3); await drain();
    assert.deepEqual((await state(etag)).result, { status: 'unavailable', mailPresent: null });
    assert.equal(alerts.length, before + 1, 'Malformed detection keeps normal alert');
}
const beforeTimeout = alerts.length;
infer = async () => { throw new Error('timeout'); };
etag = await upload(4); await drain();
assert.equal((await state(etag)).result.status, 'unavailable');
assert.equal(alerts.length, beforeTimeout + 1, 'Detection failure keeps normal alert');
// Opting out invalidates in-flight jobs, including after a later re-enable.
let finish;
infer = () => new Promise(resolve => { finish = resolve; });
etag = await upload(5);
while (!finish) await new Promise(resolve => setTimeout(resolve, 0));
assert.equal((await state(etag)).result.status, 'pending');
db.prepare("UPDATE detection_results SET created_at = 0 WHERE status = 'pending'").run();
assert.equal((await state(etag)).result.status, 'unavailable');
await setting(false);
assert.equal((await state(etag)).result, null);
await setting(true);
finish(Response.json([{ mail_present: true }])); await drain();
assert.equal((await state(etag)).result, null);
// A new photo must never inherit a slow previous photo's result.
let release;
infer = () => new Promise(resolve => { release = resolve; });
const beforeDelayed = alerts.length;
const oldEtag = await upload(6);
while (!release) await new Promise(resolve => setTimeout(resolve, 0));
const oldRelease = release; release = null;
const newEtag = await upload(7);
while (!release) await new Promise(resolve => setTimeout(resolve, 0));
assert.equal(alerts.length, beforeDelayed, 'No alert until inference completes');
oldRelease(Response.json([{ mail_present: true }]));
release(Response.json([{ mail_present: false }])); await drain();
assert.equal((await state(oldEtag)).result, null);
assert.equal((await state(newEtag)).result.mailPresent, false);
assert.equal(alerts.length, beforeDelayed + 1, 'Only the occupied photo alerts across out-of-order inference');
await setting(false);
let forbidden = 0;
infer = async () => { forbidden++; throw new Error('Must not send'); };
await upload(8); await drain(); assert.equal(forbidden, 0);
db.prepare('UPDATE mailbox_credentials SET revoked = 1').run();
assert.equal((await call()).status, 401);
console.log('Mail detection and notification filtering checks passed: off, occupied, empty, failures, delayed inference, consent and photo races.');
