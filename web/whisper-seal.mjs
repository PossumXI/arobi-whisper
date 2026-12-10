/**
 * Arobi Whisper sealed envelopes for the browser playground (and Node 20+, which has the same WebCrypto).
 *
 * One construction, the same bytes as bridge/whisper-agent-bus.mjs, so an envelope sealed here opens with the bridge
 * CLI and the other way round:
 *   1. a fresh ephemeral X25519 key pair per message; shared = X25519(ephemeral private, recipient public) (RFC 7748);
 *   2. a 24-byte wire nonce: bytes 0-11 are the ChaCha20-Poly1305 IV, bytes 12-23 are salt entropy;
 *   3. key = HKDF-SHA256(shared, salt = SHA-256(ephemeral public || recipient public || nonce[12..24]), info, 32);
 *   4. ciphertext = ChaCha20-Poly1305 (RFC 8439, 12-byte IV, no AAD) with the 16-byte tag appended;
 *   5. commitment = SHA-256(ciphertext || ephemeral public || nonce), which the realm records.
 * X25519, HKDF and SHA-256 are the platform's WebCrypto. WebCrypto has no ChaCha20-Poly1305, so the cipher is written
 * out below from RFC 8439 and pinned against Node's OpenSSL implementation in whisper-seal.test.mjs.
 *
 * The recipient's private key never leaves the recipient's browser: identity keys are generated non-extractable.
 */

/** HKDF info of chat messages sealed by the playground. */
export const CHAT_INFO = 'arobi-whisper-chat-x25519-v1';
/** HKDF info of Agent Bus packets: the bridge's own label, so the bridge CLI opens what the playground seals. */
export const AGENT_BUS_INFO = 'arobi-whisper-agent-bus-x25519-v1';

const subtle = globalThis.crypto?.subtle;
const utf8 = new TextEncoder();
const PKCS8_X25519_PREFIX = '302e020100300506032b656e04220420';

export function toHex(bytes) {
  let out = '';
  for (const b of bytes) out += b.toString(16).padStart(2, '0');
  return out;
}

export function fromHex(hex) {
  if (typeof hex !== 'string' || hex.length % 2 !== 0 || !/^[0-9a-f]*$/i.test(hex)) throw new Error('not a hex string');
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

export function toB64(bytes) {
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s);
}

export function fromB64(b64) {
  return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
}

async function sha256(bytes) {
  return new Uint8Array(await subtle.digest('SHA-256', bytes));
}

function requireX25519() {
  if (!subtle) throw new Error('This browser has no WebCrypto. Open the playground over https in a current browser.');
}

// ---- ChaCha20-Poly1305, RFC 8439 ------------------------------------------------------------------------------------

function rotl(v, c) {
  return ((v << c) | (v >>> (32 - c))) >>> 0;
}

function quarterRound(s, a, b, c, d) {
  s[a] = s[a] + s[b]; s[d] = rotl(s[d] ^ s[a], 16);
  s[c] = s[c] + s[d]; s[b] = rotl(s[b] ^ s[c], 12);
  s[a] = s[a] + s[b]; s[d] = rotl(s[d] ^ s[a], 8);
  s[c] = s[c] + s[d]; s[b] = rotl(s[b] ^ s[c], 7);
}

function word(bytes, i) {
  return (bytes[i] | (bytes[i + 1] << 8) | (bytes[i + 2] << 16) | (bytes[i + 3] << 24)) >>> 0;
}

/** One 64-byte ChaCha20 block (RFC 8439 2.3). */
export function chacha20Block(key, counter, nonce) {
  if (key.length !== 32 || nonce.length !== 12) throw new Error('ChaCha20 needs a 32-byte key and a 12-byte nonce');
  const init = new Uint32Array(16);
  init[0] = 0x61707865; init[1] = 0x3320646e; init[2] = 0x79622d32; init[3] = 0x6b206574;
  for (let i = 0; i < 8; i++) init[4 + i] = word(key, i * 4);
  init[12] = counter >>> 0;
  for (let i = 0; i < 3; i++) init[13 + i] = word(nonce, i * 4);
  const s = new Uint32Array(init);
  for (let i = 0; i < 10; i++) {
    quarterRound(s, 0, 4, 8, 12); quarterRound(s, 1, 5, 9, 13); quarterRound(s, 2, 6, 10, 14); quarterRound(s, 3, 7, 11, 15);
    quarterRound(s, 0, 5, 10, 15); quarterRound(s, 1, 6, 11, 12); quarterRound(s, 2, 7, 8, 13); quarterRound(s, 3, 4, 9, 14);
  }
  const out = new Uint8Array(64);
  for (let i = 0; i < 16; i++) {
    const v = (s[i] + init[i]) >>> 0;
    out[i * 4] = v & 0xff;
    out[i * 4 + 1] = (v >>> 8) & 0xff;
    out[i * 4 + 2] = (v >>> 16) & 0xff;
    out[i * 4 + 3] = v >>> 24;
  }
  return out;
}

function chacha20Xor(key, counter, nonce, input) {
  const out = new Uint8Array(input.length);
  for (let off = 0, block = counter; off < input.length; off += 64, block++) {
    const stream = chacha20Block(key, block, nonce);
    const n = Math.min(64, input.length - off);
    for (let i = 0; i < n; i++) out[off + i] = input[off + i] ^ stream[i];
  }
  return out;
}

const P1305 = (1n << 130n) - 5n;
const MASK128 = (1n << 128n) - 1n;
const CLAMP = 0x0ffffffc0ffffffc0ffffffc0fffffffn;

function littleEndian(bytes) {
  let v = 0n;
  for (let i = bytes.length - 1; i >= 0; i--) v = (v << 8n) | BigInt(bytes[i]);
  return v;
}

/** Poly1305 one-time authenticator (RFC 8439 2.5). */
export function poly1305(message, key) {
  const r = littleEndian(key.subarray(0, 16)) & CLAMP;
  const s = littleEndian(key.subarray(16, 32));
  let acc = 0n;
  for (let off = 0; off < message.length; off += 16) {
    const block = message.subarray(off, Math.min(off + 16, message.length));
    acc = ((acc + (littleEndian(block) | (1n << BigInt(8 * block.length)))) * r) % P1305;
  }
  acc = (acc + s) & MASK128;
  const tag = new Uint8Array(16);
  for (let i = 0; i < 16; i++) {
    tag[i] = Number(acc & 0xffn);
    acc >>= 8n;
  }
  return tag;
}

const pad16 = (n) => (16 - (n % 16)) % 16;

function macInput(aad, ciphertext) {
  const aadEnd = aad.length + pad16(aad.length);
  const ctEnd = aadEnd + ciphertext.length + pad16(ciphertext.length);
  const m = new Uint8Array(ctEnd + 16);
  m.set(aad, 0);
  m.set(ciphertext, aadEnd);
  const view = new DataView(m.buffer);
  view.setUint32(ctEnd, aad.length >>> 0, true);
  view.setUint32(ctEnd + 4, Math.floor(aad.length / 2 ** 32), true);
  view.setUint32(ctEnd + 8, ciphertext.length >>> 0, true);
  view.setUint32(ctEnd + 12, Math.floor(ciphertext.length / 2 ** 32), true);
  return m;
}

/** AEAD_CHACHA20_POLY1305 seal (RFC 8439 2.8): ciphertext with its 16-byte tag appended. */
export function chacha20Poly1305Seal(key, nonce, plaintext, aad = new Uint8Array(0)) {
  const oneTimeKey = chacha20Block(key, 0, nonce).subarray(0, 32);
  const ciphertext = chacha20Xor(key, 1, nonce, plaintext);
  const tag = poly1305(macInput(aad, ciphertext), oneTimeKey);
  const out = new Uint8Array(ciphertext.length + 16);
  out.set(ciphertext, 0);
  out.set(tag, ciphertext.length);
  return out;
}

/** AEAD_CHACHA20_POLY1305 open: checks the tag before it decrypts anything. */
export function chacha20Poly1305Open(key, nonce, sealed, aad = new Uint8Array(0)) {
  if (sealed.length < 16) throw new Error('ciphertext too short');
  const ciphertext = sealed.subarray(0, sealed.length - 16);
  const tag = sealed.subarray(sealed.length - 16);
  const expected = poly1305(macInput(aad, ciphertext), chacha20Block(key, 0, nonce).subarray(0, 32));
  let diff = 0;
  for (let i = 0; i < 16; i++) diff |= expected[i] ^ tag[i];
  if (diff !== 0) throw new Error('authentication failed: this envelope was not sealed for this key, or it was altered');
  return chacha20Xor(key, 1, nonce, ciphertext);
}

// ---- X25519 + HKDF envelopes ------------------------------------------------------------------------------------------

async function importPublic(raw) {
  return subtle.importKey('raw', raw, { name: 'X25519' }, true, []);
}

async function envelopeKey(shared, ephemeralPub, recipientPub, saltTail, info) {
  const saltInput = new Uint8Array(76);
  saltInput.set(ephemeralPub, 0);
  saltInput.set(recipientPub, 32);
  saltInput.set(saltTail, 64);
  const ikm = await subtle.importKey('raw', shared, 'HKDF', false, ['deriveBits']);
  const bits = await subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt: await sha256(saltInput), info: utf8.encode(info) }, ikm, 256);
  return new Uint8Array(bits);
}

/** SHA-256(ciphertext || ephemeral public || nonce), as the realm records it. */
export async function envelopeCommitment(ciphertextB64, ephemeralPubHex, nonceHex) {
  const ct = fromB64(ciphertextB64);
  const eph = fromHex(ephemeralPubHex);
  const nonce = fromHex(nonceHex);
  const input = new Uint8Array(ct.length + eph.length + nonce.length);
  input.set(ct, 0);
  input.set(eph, ct.length);
  input.set(nonce, ct.length + eph.length);
  return toHex(await sha256(input));
}

/** A new identity key: the private half cannot be exported by any script; the public half is what RegisterIdentity publishes. */
export async function generateIdentityKey() {
  requireX25519();
  let pair;
  try {
    pair = await subtle.generateKey({ name: 'X25519' }, false, ['deriveBits']);
  } catch {
    throw new Error('This browser has no WebCrypto X25519. Use a current Chrome, Edge, Firefox or Safari.');
  }
  const encPubHex = toHex(new Uint8Array(await subtle.exportKey('raw', pair.publicKey)));
  return { privateKey: pair.privateKey, publicKey: pair.publicKey, encPubHex };
}

/** A raw 32-byte private key in hex (as the bridge CLI prints it), imported non-extractable. */
export async function importPrivateKeyHex(privHex) {
  requireX25519();
  if (!/^[0-9a-f]{64}$/.test(privHex)) throw new Error('the private key must be 64 lowercase hex characters');
  const pkcs8 = new Uint8Array(48);
  pkcs8.set(fromHex(PKCS8_X25519_PREFIX), 0);
  pkcs8.set(fromHex(privHex), 16);
  return subtle.importKey('pkcs8', pkcs8, { name: 'X25519' }, false, ['deriveBits']);
}

/** Seal bytes for a recipient's published X25519 key. Returns exactly the four fields SendMessage takes. */
export async function sealEnvelope(recipientEncPubHex, plaintext, info = CHAT_INFO) {
  requireX25519();
  if (!/^[0-9a-f]{64}$/.test(recipientEncPubHex)) throw new Error('the recipient X25519 public key must be 64 lowercase hex characters');
  const bytes = typeof plaintext === 'string' ? utf8.encode(plaintext) : plaintext;
  const recipientPub = fromHex(recipientEncPubHex);
  const ephemeral = await subtle.generateKey({ name: 'X25519' }, false, ['deriveBits']);
  const ephemeralPub = new Uint8Array(await subtle.exportKey('raw', ephemeral.publicKey));
  const shared = new Uint8Array(await subtle.deriveBits({ name: 'X25519', public: await importPublic(recipientPub) }, ephemeral.privateKey, 256));
  const nonce = globalThis.crypto.getRandomValues(new Uint8Array(24));
  const key = await envelopeKey(shared, ephemeralPub, recipientPub, nonce.subarray(12, 24), info);
  const ciphertextB64 = toB64(chacha20Poly1305Seal(key, nonce.subarray(0, 12), bytes));
  const ephemeralPubHex = toHex(ephemeralPub);
  const nonceHex = toHex(nonce);
  return { ephemeralPubHex, nonceHex, ciphertextB64, commitmentHex: await envelopeCommitment(ciphertextB64, ephemeralPubHex, nonceHex) };
}

/** Open an envelope with the recipient's private key (a CryptoKey) and the matching public key. Returns the bytes. */
export async function openEnvelope(envelope, privateKey, ownEncPubHex, info = CHAT_INFO) {
  requireX25519();
  const { ephemeralPubHex, nonceHex, ciphertextB64, commitmentHex } = envelope || {};
  if (!/^[0-9a-f]{64}$/.test(ephemeralPubHex || '')) throw new Error('ephemeralPubHex must be 64 lowercase hex characters');
  if (!/^[0-9a-f]{48}$/.test(nonceHex || '')) throw new Error('nonceHex must be 48 lowercase hex characters');
  if (typeof ciphertextB64 !== 'string' || !ciphertextB64) throw new Error('ciphertextB64 is missing');
  if (!/^[0-9a-f]{64}$/.test(ownEncPubHex || '')) throw new Error('the own X25519 public key must be 64 lowercase hex characters');
  if (await envelopeCommitment(ciphertextB64, ephemeralPubHex, nonceHex) !== commitmentHex) {
    throw new Error('commitment mismatch: the envelope was altered after it was sealed');
  }
  const ephemeralPub = fromHex(ephemeralPubHex);
  const shared = new Uint8Array(await subtle.deriveBits({ name: 'X25519', public: await importPublic(ephemeralPub) }, privateKey, 256));
  const nonce = fromHex(nonceHex);
  const key = await envelopeKey(shared, ephemeralPub, fromHex(ownEncPubHex), nonce.subarray(12, 24), info);
  return chacha20Poly1305Open(key, nonce.subarray(0, 12), fromB64(ciphertextB64));
}

/** A fresh HTLC secret: 32 random bytes as 64 hex characters, and the hash lock the realm checks (SHA-256 of its text). */
export async function newHtlcSecret() {
  const preimage = toHex(globalThis.crypto.getRandomValues(new Uint8Array(32)));
  return { preimage, hashLockHex: await htlcHashLock(preimage) };
}

export async function htlcHashLock(preimage) {
  return toHex(await sha256(utf8.encode(preimage)));
}
