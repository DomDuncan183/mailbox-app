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
db.exec(readFileSync(new URL('./battery.sql', import.meta.url), 'utf8'));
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


let alerts = [];
globalThis.fetch = async (url, options) => {
    const payload = JSON.parse(options.body);
    assert.equal(payload.event, 'battery');
    assert.equal(payload.mailbox_id, 'MB-A3F2');
    assert.equal(payload.image_filename, undefined);
    alerts.push(payload.aps.alert.body);
    return new Response(null, { status: 200 });
};
const sample = 'kind=battery;v=1;vbat_mV=3293;vsys_mV=3284;vbus_mV=0;ibat_mA=0;ibus_mA=0;bat_temp_dC=205;die_temp_dC=135;sun=0;pg=0;charge_state=not charging;charge_enabled=0;inhibit=allowed;low=0;critical=0;fault=0000;events=000020000000';
const send = async (text = sample, token = device) => {
    const pending = [];
    const response = await worker.fetch(new Request('https://worker.example/mailboxes/MB-A3F2/battery', {
        method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'text/plain' }, body: text,
    }), env, { waitUntil(promise) { pending.push(promise); } });
    await Promise.all(pending);
    return response;
};
const get = (token = first, id = 'MB-A3F2') => worker.fetch(new Request(`https://worker.example/mailboxes/${id}/battery`, {
    headers: { authorization: `Bearer ${token}` },
}), env);
assert.equal((await get()).status, 200);
assert.equal((await (await get()).json()).battery, null);
assert.equal((await send(sample, first)).status, 401);
assert.equal((await get(device)).status, 401);
assert.equal((await get(first, 'MB-FFFF')).status, 401);
for (const invalid of [sample.replace('v=1;', 'v=2;'), sample.replace('3293', '-1'), sample.replace('3293', '20001'),
    sample.replace('low=0', 'low=maybe'), sample.replace('fault=0000', 'fault=oops'), sample + ';low=1', 'x'.repeat(481)]) {
    assert.equal((await send(invalid)).status, 400);
}
assert.equal((await send()).status, 200);
let state = await (await get()).json();
assert.equal(state.battery.voltageMillivolts, 3293);
assert.equal(state.battery.chargingState, 'not charging');
assert.equal(state.battery.fault, '0000');
assert.ok(state.battery.updatedAt > 0);
assert.equal(alerts.length, 0);
const low = sample.replace('low=0', 'low=1');
await send(low); assert.equal(alerts.length, 2); // two subscribed phones
assert.match(alerts[0], /charge is low/);
await send(low); assert.equal(alerts.length, 2);
const critical = low.replace('critical=0', 'critical=1');
await send(critical); assert.equal(alerts.length, 4);
assert.match(alerts[2], /critically low/);
await send(critical); assert.equal(alerts.length, 4);
const bad = critical.replace('fault=0000', 'fault=0001');
await send(bad); assert.equal(alerts.length, 6);
assert.match(alerts[4], /reports a fault/);
await send(bad); assert.equal(alerts.length, 6);
await send(); await send(low); assert.equal(alerts.length, 8, 'Recovery rearms low alert');
await worker.fetch(new Request('https://worker.example/mailboxes/MB-A3F2/unpair', {
    method: 'POST', headers: { authorization: `Bearer ${first}` },
}), env);
assert.equal((await get()).status, 401);
await send(bad); assert.equal(alerts.length, 9, 'Revoked phone is excluded');
await send();
globalThis.fetch = async () => { throw new Error('APNs unavailable'); };
assert.equal((await send(bad)).status, 200, 'Push failure must not lose telemetry');
state = await (await get(second)).json();
assert.equal(state.battery.critical, true);
assert.equal(state.battery.fault, '0001');
console.log('Battery telemetry, authorization, persistence, alert transitions, retry deduplication, recovery and push failure isolation passed.');
