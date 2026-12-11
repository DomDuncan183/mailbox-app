import assert from 'node:assert/strict';
import { webcrypto } from 'node:crypto';
import worker from './worker.js';

globalThis.crypto ??= webcrypto;
let authorized = true;
let version = '"photo-v1"';
let exists = true;
let reads = 0;
let bodies = 0;
const jpeg = new Uint8Array([0xff, 0xd8, 0xff, 0xd9]);
const env = {
    DB: { prepare(sql) {
        assert.match(sql, /mailbox_credentials/);
        return { bind(id, hash) {
            assert.equal(id, 'MB-A3F2');
            assert.match(hash, /^[0-9a-f]{64}$/);
            return { async first() { return authorized ? { 1: 1 } : null; } };
        } };
    } },
    MAILBOX_BUCKET: { async get(key, options) {
        reads++;
        if (key === 'MB-A3F2/images/history.jpg') return { httpEtag: version, body: jpeg };
        assert.equal(key, 'MB-A3F2/latest.jpg');
        if (!exists) return null;
        if (options.onlyIf.get('If-None-Match') === version) return { httpEtag: version };
        bodies++;
        return { httpEtag: version, body: jpeg };
    } },
};
const request = (etag, token = 'a'.repeat(64)) => new Request('https://worker.example/mailboxes/MB-A3F2/latest', {
    headers: { Authorization: `Bearer ${token}`, ...(etag ? { 'If-None-Match': etag } : {}) },
});
let response = await worker.fetch(request(), env);
assert.equal(response.status, 200);
assert.equal(response.headers.get('ETag'), version);
assert.equal(response.headers.get('Cache-Control'), 'private, no-cache');
assert.deepEqual(new Uint8Array(await response.arrayBuffer()), jpeg);
response = await worker.fetch(request(version), env);
assert.equal(response.status, 304);
assert.equal(response.headers.get('ETag'), version);
assert.equal((await response.arrayBuffer()).byteLength, 0);
assert.equal(bodies, 1);
version = '"photo-v2"';
response = await worker.fetch(request('"photo-v1"'), env);
assert.equal(response.status, 200);
assert.equal(response.headers.get('ETag'), version);
assert.equal(bodies, 2);
authorized = false;
const previousReads = reads;
response = await worker.fetch(request(version), env);
assert.equal(response.status, 401);
assert.equal(reads, previousReads, 'Revoked credentials must not read cached object metadata');
response = await worker.fetch(request(version, 'invalid'), env);
assert.equal(response.status, 401);
authorized = true;
exists = false;
response = await worker.fetch(request(version), env);
assert.equal(response.status, 404);
console.log('Conditional photo download, unchanged response, new upload, revocation and missing-photo checks passed.');

exists = true;
response = await worker.fetch(new Request('https://worker.example/mailboxes/MB-A3F2/images/history.jpg', {
    headers: { Authorization: `Bearer ${'a'.repeat(64)}` },
}), env);
assert.equal(response.status, 200, 'Normal .jpg filenames must be accepted');
assert.deepEqual(new Uint8Array(await response.arrayBuffer()), jpeg);
authorized = false;
response = await worker.fetch(new Request('https://worker.example/mailboxes/MB-A3F2/images/history.jpg', {
    headers: { Authorization: `Bearer ${'a'.repeat(64)}` },
}), env);
assert.equal(response.status, 401);
console.log('Historical photo filenames and authenticated access checks passed.');
