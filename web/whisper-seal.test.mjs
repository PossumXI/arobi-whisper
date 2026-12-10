import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { readFileSync } from 'node:fs';
import {
  AGENT_BUS_INFO,
  CHAT_INFO,
  chacha20Poly1305Open,
  chacha20Poly1305Seal,
  envelopeCommitment,
  fromB64,
  generateIdentityKey,
  htlcHashLock,
  importPrivateKeyHex,
  newHtlcSecret,
  openEnvelope,
  sealEnvelope,
  toB64,
} from './whisper-seal.mjs';
import { generateAgentBusKeys, openAgentMessage, sealAgentMessage } from '../bridge/whisper-agent-bus.mjs';

const decoder = new TextDecoder();

test('ChaCha20-Poly1305 matches OpenSSL byte for byte, across block boundaries, with and without AAD', () => {
  for (const length of [0, 1, 15, 16, 17, 63, 64, 65, 127, 128, 129, 255, 256, 1000]) {
    for (const aadLength of [0, 12, 33]) {
      const key = crypto.randomBytes(32);
      const nonce = crypto.randomBytes(12);
      const plaintext = crypto.randomBytes(length);
      const aad = crypto.randomBytes(aadLength);
      const cipher = crypto.createCipheriv('chacha20-poly1305', key, nonce, { authTagLength: 16 });
      if (aadLength) cipher.setAAD(aad, { plaintextLength: length });
      const expected = Buffer.concat([cipher.update(plaintext), cipher.final(), cipher.getAuthTag()]);
      const sealed = chacha20Poly1305Seal(new Uint8Array(key), new Uint8Array(nonce), new Uint8Array(plaintext), new Uint8Array(aad));
      assert.equal(Buffer.from(sealed).toString('hex'), expected.toString('hex'), `length ${length}, aad ${aadLength}`);
      const opened = chacha20Poly1305Open(new Uint8Array(key), new Uint8Array(nonce), new Uint8Array(expected), new Uint8Array(aad));
      assert.equal(Buffer.from(opened).toString('hex'), plaintext.toString('hex'));
    }
  }
});

test('ChaCha20-Poly1305 refuses a changed tag, ciphertext or AAD', () => {
  const key = new Uint8Array(crypto.randomBytes(32));
  const nonce = new Uint8Array(crypto.randomBytes(12));
  const sealed = chacha20Poly1305Seal(key, nonce, new TextEncoder().encode('release the escrow at height 1200'));
  for (const index of [0, 5, sealed.length - 1]) {
    const bent = sealed.slice();
    bent[index] ^= 0x01;
    assert.throws(() => chacha20Poly1305Open(key, nonce, bent), /authentication failed/);
  }
  assert.throws(() => chacha20Poly1305Open(key, nonce, sealed, new Uint8Array([1])), /authentication failed/);
});

test('a chat message sealed in the browser opens with the recipient key, and only with it', async () => {
  const recipient = await generateIdentityKey();
  const stranger = await generateIdentityKey();
  assert.match(recipient.encPubHex, /^[0-9a-f]{64}$/);
  assert.equal(recipient.privateKey.extractable, false, 'the identity private key cannot be exported');
  const envelope = await sealEnvelope(recipient.encPubHex, 'gm from the playground');
  assert.match(envelope.ephemeralPubHex, /^[0-9a-f]{64}$/);
  assert.match(envelope.nonceHex, /^[0-9a-f]{48}$/);
  assert.match(envelope.commitmentHex, /^[0-9a-f]{64}$/);
  assert.notEqual(envelope.ephemeralPubHex, recipient.encPubHex);
  assert.equal(envelope.commitmentHex, await envelopeCommitment(envelope.ciphertextB64, envelope.ephemeralPubHex, envelope.nonceHex));
  const opened = await openEnvelope(envelope, recipient.privateKey, recipient.encPubHex);
  assert.equal(decoder.decode(opened), 'gm from the playground');
  await assert.rejects(() => openEnvelope(envelope, stranger.privateKey, stranger.encPubHex), /authentication failed/);
  await assert.rejects(() => openEnvelope(envelope, recipient.privateKey, recipient.encPubHex, AGENT_BUS_INFO), /authentication failed/);
});

test('an altered envelope is refused: by its commitment, or by its tag when the commitment is recomputed', async () => {
  const recipient = await generateIdentityKey();
  const envelope = await sealEnvelope(recipient.encPubHex, 'tip: 50000 ugnot');
  const bytes = fromB64(envelope.ciphertextB64);
  bytes[0] ^= 0x80;
  const bent = { ...envelope, ciphertextB64: toB64(bytes) };
  await assert.rejects(() => openEnvelope(bent, recipient.privateKey, recipient.encPubHex), /commitment mismatch/);
  bent.commitmentHex = await envelopeCommitment(bent.ciphertextB64, bent.ephemeralPubHex, bent.nonceHex);
  await assert.rejects(() => openEnvelope(bent, recipient.privateKey, recipient.encPubHex), /authentication failed/);
});

test('the playground and the bridge CLI open each other\'s Agent Bus envelopes', async () => {
  const keys = generateAgentBusKeys();
  const packet = { version: 'whisper-agent-bus/1', fromHarness: 'ullumii', toHarness: 'gnosh.ai', kind: 'handoff', payload: { task: 'rebalance' } };
  const fromBrowser = await sealEnvelope(keys.encPubHex, JSON.stringify(packet), AGENT_BUS_INFO);
  assert.deepEqual(openAgentMessage(fromBrowser, keys.encPrivHex), packet);

  const fromBridge = sealAgentMessage({ fromHarness: 'gnosh.ai', toHarness: 'ullumii', kind: 'evidence_receipt', payload: { ok: true } }, keys.encPubHex);
  const privateKey = await importPrivateKeyHex(keys.encPrivHex);
  const opened = JSON.parse(decoder.decode(await openEnvelope(fromBridge, privateKey, keys.encPubHex, AGENT_BUS_INFO)));
  assert.equal(opened.kind, 'evidence_receipt');
  assert.deepEqual(opened.payload, { ok: true });
  await assert.rejects(() => openEnvelope(fromBridge, privateKey, keys.encPubHex, CHAT_INFO), /authentication failed/);
});

test('every escrow gets its own random secret, hashed the way the realm checks it', async () => {
  const a = await newHtlcSecret();
  const b = await newHtlcSecret();
  assert.match(a.preimage, /^[0-9a-f]{64}$/);
  assert.notEqual(a.preimage, b.preimage);
  assert.equal(a.hashLockHex, crypto.createHash('sha256').update(a.preimage, 'utf8').digest('hex'));
  assert.equal(await htlcHashLock('abc'), crypto.createHash('sha256').update('abc', 'utf8').digest('hex'));
});

test('the playground page ships no shared secret, no stale realm and no fake key material', () => {
  const html = readFileSync(new URL('./index.html', import.meta.url), 'utf8');
  for (const stale of ['arobi-htlc-secret-2026', 'alice_whisper', 'bob_defi', 'g1jdc6h96he7wf7xfycu6u7wqhv5j762qtxu5k5t', 'qinertpaths']) {
    assert.ok(!html.includes(stale), `index.html still carries ${stale}`);
  }
  assert.ok(html.includes('gno.land/r/g1jkstuy23a8e44jvdjajc5gjjry9vwevmkvmdak/whisper/v2'), 'the live v2 realm is the default');
  assert.ok(html.includes("from './whisper-seal.mjs'"), 'the page seals with whisper-seal.mjs');
  assert.ok(!/AES-GCM/.test(html), 'no throwaway AES-GCM key');
  assert.ok(!/id="(preimage|claimPreimage)"[^>]*value="[^"]+"/.test(html), 'no prefilled escrow secret');
});
