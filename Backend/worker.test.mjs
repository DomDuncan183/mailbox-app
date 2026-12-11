import assert from 'node:assert/strict';
import { webcrypto } from 'node:crypto';
import worker from './worker.js';
globalThis.crypto ??= webcrypto;
const devices = new Map();
const env = {
  ENROLLMENT_TOKEN: 'mock-enrollment-secret',
  DB: {
    prepare(sql) {
      let values;
      return {
        bind(...args) { values = args; return this; },
        async run() {
          assert.match(sql, /INSERT INTO devices/);
          if (!devices.has(values[0])) devices.set(values[0], values[1]);
          return { success: true };
        },
        async first() {
          assert.match(sql, /SELECT token_hash FROM devices/);
          return devices.has(values[0]) ? { token_hash: devices.get(values[0]) } : null;
        },
      };
    },
  },
};
async function enroll(body, secret = env.ENROLLMENT_TOKEN) {
  return worker.fetch(new Request('https://worker.example/device/enroll', {
    method: 'POST', headers: { Authorization: `Bearer ${secret}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  }), env);
}
const token = 'a'.repeat(64);
assert.equal((await enroll({ mailboxId: 'MB-A3F2', deviceToken: token }, 'wrong')).status, 401);
assert.equal(devices.size, 0);
assert.equal((await enroll({ mailboxId: 'bad', deviceToken: token })).status, 400);
assert.equal((await enroll({ mailboxId: 'MB-A3F2', deviceToken: 'bad' })).status, 400);
assert.equal((await enroll({ mailboxId: 'MB-A3F2', deviceToken: token })).status, 200);
const expectedHash = Buffer.from(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(token))).toString('hex');
assert.equal(devices.get('MB-A3F2'), expectedHash);
assert.equal((await enroll({ mailboxId: 'MB-A3F2', deviceToken: token })).status, 200);
assert.equal((await enroll({ mailboxId: 'MB-A3F2', deviceToken: 'b'.repeat(64) })).status, 409);
assert.equal(devices.get('MB-A3F2'), expectedHash);
console.log('Worker enrollment checks passed (authorization, validation, hashing, idempotence, conflict protection).');
