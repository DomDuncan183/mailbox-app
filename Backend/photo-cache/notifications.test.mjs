import assert from 'node:assert/strict';
import { webcrypto, createHash } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import workerDefault from './worker.js';

const worker = process.argv[2] ? (await import(pathToFileURL(process.argv[2]))).default : workerDefault;
globalThis.crypto ??= webcrypto;
const db = new DatabaseSync(':memory:');
db.exec(readFileSync(new URL('../schema.sql', import.meta.url), 'utf8'));
db.exec(readFileSync(new URL('./notifications.sql', import.meta.url), 'utf8'));
db.exec(readFileSync(new URL('./detection.sql', import.meta.url), 'utf8'));
const hash = text => createHash('sha256').update(text).digest('hex');
const first = 'a'.repeat(64), second = 'b'.repeat(64), device = 'c'.repeat(64);
for (const token of [first, second]) db.prepare('INSERT INTO mailbox_credentials VALUES (?, ?, ?, 0)').run(hash(token), 'MB-A3F2', 1);
db.prepare('INSERT INTO devices VALUES (?, ?)').run('MB-A3F2', hash(device));
const DB = { prepare(sql) { return { bind(...args) { return {
    async first() { return db.prepare(sql).get(...args) ?? null; },
    async all() { return { results: db.prepare(sql).all(...args) }; },
    async run() { return { meta: db.prepare(sql).run(...args) }; },
}; } }; } };
const key = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
const pem = Buffer.from(await crypto.subtle.exportKey('pkcs8', key.privateKey)).toString('base64');
const env = { DB, APNS_PRIVATE_KEY: `-----BEGIN PRIVATE KEY-----\n${pem}\n-----END PRIVATE KEY-----`,
    APNS_TEAM_ID: 'TESTTEAM01', APNS_KEY_ID: 'TESTKEY001', APNS_TOPIC: 'eecs.Maillbox' };
const tokenA = '1'.repeat(64), tokenB = '2'.repeat(64), rotated = '3'.repeat(64);
const setting = (token, body, mailbox = 'MB-A3F2') => worker.fetch(new Request(`https://worker.example/mailboxes/${mailbox}/notifications`, {
    method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: JSON.stringify(body),
}), env);
const register = (token, deviceToken, environment = 'sandbox') => setting(token, { enabled: true, environment, deviceToken });
assert.equal((await register(first, tokenA)).status, 200);
assert.equal((await register(second, tokenB, 'production')).status, 200);
assert.equal((await register(first, rotated)).status, 200);
assert.equal(db.prepare('SELECT device_token FROM push_subscriptions WHERE credential_hash = ?').get(hash(first)).device_token, rotated);
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM push_subscriptions').get().n, 2);
assert.equal((await register(first, 'invalid')).status, 400);
assert.equal((await register(first, tokenA, 'arbitrary-host')).status, 400);
assert.equal((await setting(first, { enabled: 'yes', environment: 'sandbox', deviceToken: tokenA })).status, 400);
assert.equal((await register('d'.repeat(64), tokenA)).status, 401);
assert.equal((await setting(first, { enabled: false, environment: 'sandbox' }, 'MB-FFFF')).status, 401);
assert.equal((await setting(first, { enabled: false, environment: 'sandbox' })).status, 200);
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM push_subscriptions').get().n, 1);
await register(first, rotated);

let writes = [];
env.MAILBOX_BUCKET = { async put(key) { writes.push(key); } };
let sent = [], reply = () => new Response(null, { status: 200 });
globalThis.fetch = async (url, options) => {
    assert.equal(writes.length, 2, 'Only notify after both photo writes finish');
    assert.equal(options.redirect, 'error');
    assert.equal(options.headers['apns-topic'], env.APNS_TOPIC);
    assert.equal(options.headers['apns-push-type'], 'alert');
    const jwt = options.headers.authorization.slice(7).split('.');
    const header = JSON.parse(Buffer.from(jwt[0], 'base64url'));
    const claims = JSON.parse(Buffer.from(jwt[1], 'base64url'));
    assert.deepEqual(header, { alg: 'ES256', kid: env.APNS_KEY_ID });
    assert.equal(claims.iss, env.APNS_TEAM_ID);
    assert.ok(Math.abs(claims.iat - Date.now() / 1000) < 10);
    assert.ok(await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key.publicKey,
        Buffer.from(jwt[2], 'base64url'), Buffer.from(jwt.slice(0, 2).join('.'))));
    const body = JSON.parse(options.body);
    assert.equal(body.mailbox_id, 'MB-A3F2');
    assert.match(body.image_filename, /\.jpg$/);
    assert.equal(body.aps.sound, 'default');
    assert.equal(body.image_url, undefined, 'Photos must remain authenticated');
    assert.ok(!options.body.includes(first));
    sent.push(url);
    return reply(url);
};
const upload = async () => {
    writes = []; sent = [];
    const pending = [];
    const response = await worker.fetch(new Request('https://worker.example/mailboxes/MB-A3F2/upload', {
        method: 'POST', headers: { authorization: `Bearer ${device}`, 'content-type': 'image/jpeg' },
        body: new Uint8Array([0xff, 0xd8, 0xff, 0xd9]),
    }), env, { waitUntil(promise) { pending.push(promise); } });
    assert.equal(response.status, 200);
    await Promise.all(pending);
};
await upload();
assert.equal(sent.length, 2);
assert.ok(sent.includes(`https://api.sandbox.push.apple.com/3/device/${rotated}`));
assert.ok(sent.includes(`https://api.push.apple.com/3/device/${tokenB}`));

// Revocation through the existing unpair API must suppress delivery immediately.
assert.equal((await worker.fetch(new Request('https://worker.example/mailboxes/MB-A3F2/unpair', {
    method: 'POST', headers: { authorization: `Bearer ${first}` },
}), env)).status, 200);
assert.equal((await register(first, tokenA)).status, 401);
await upload();
assert.equal(sent.length, 1);
assert.ok(sent[0].endsWith(tokenB));

reply = () => Response.json({ reason: 'Unregistered', timestamp: Date.now() - 60000 }, { status: 410 });
await upload();
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM push_subscriptions WHERE credential_hash = ?').get(hash(second)).n, 1,
    'An older invalidation must preserve a newly registered token');
reply = () => Response.json({ reason: 'Unregistered', timestamp: Date.now() + 1000 }, { status: 410 });
await upload();
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM push_subscriptions WHERE credential_hash = ?').get(hash(second)).n, 0);
await register(second, tokenB, 'production');
reply = () => Response.json({ reason: 'BadDeviceToken' }, { status: 400 });
await upload();
assert.equal(db.prepare('SELECT COUNT(*) AS n FROM push_subscriptions WHERE credential_hash = ?').get(hash(second)).n, 0);
await register(second, tokenB, 'production');
const originalError = console.error;
const transportErrors = [];
console.error = (...args) => transportErrors.push(args.join(' '));
try {
    reply = () => { throw new Error(`APNs network failure https://api.push.apple.com/3/device/${tokenB}`); };
    await upload(); // Notification outages must not fail successful hardware uploads.
} finally {
    console.error = originalError;
}
assert.ok(transportErrors.some(message => message.includes('APNs network failure')));
assert.ok(transportErrors.every(message => !message.includes(tokenB) && !message.includes('/3/device/')),
    'Transport diagnostics must redact device tokens and request URLs');
delete env.APNS_PRIVATE_KEY;
await upload();
assert.equal(sent.length, 0, 'Photo uploads work before APNs secrets are installed');
console.log('Notification auth, SQL migration/upsert, token rotation, ES256 signing, environments, unpair, stale-token cleanup and upload isolation passed.');
