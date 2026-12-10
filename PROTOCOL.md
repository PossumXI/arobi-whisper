# Arobi Whisper on gno.land: record encodings

The realm's evidence accumulator stores RFC 6962 leaves, `LeafHash(Encode())` through `gno.land/p/arobi/assurance`. There are two record types, and each encoding begins with its own domain tag, so a leaf of one kind can never be read as the other.

Every encoding is:
- the domain tag, as a string;
- `EncodingVersion`, one byte, currently 1;
- the record's fields, in the order below.

Strings are a big-endian `uint32` length followed by the bytes. Integers are big-endian `uint64`.

| Record | Domain tag | Fields after the tag and the version byte |
|---|---|---|
| `SealedEnvelope` | `arobi-whisper-gno-envelope-v1` | `ID`, `ChainID`, `Realm`, `From`, `To`, `EphemeralPubHex`, `NonceHex`, SHA-256 of `CiphertextB64` (32 raw bytes), `CommitmentHex`, `TipUgnot`, `EscrowID`, `Height` |
| `EscrowRecord` | `arobi-whisper-gno-escrow-v2` | `ID`, `MessageID`, `Sender`, `Recipient`, `AmountUgnot`, `FeeBps`, `HashLockHex`, `ExpiryHeight`, `Status`, `CreatedHeight`, `SettledHeight` |

The source of truth is `gno.land/p/arobi/whisper/whisper.gno` (`SealedEnvelope.Encode`, `EscrowRecord.Encode`).

## Escrow v2 (2026-11-24)

The escrow record now carries `FeeBps`, the settlement fee fixed when the escrow opens. A later `SetPricing` therefore cannot change what an open escrow pays.

Because the encoding changed, its domain tag moved from `arobi-whisper-gno-escrow-v1` to `arobi-whisper-gno-escrow-v2`. A digest of the old encoding and one of the new can never be confused.

No realm was deployed under v1, so no record migrates.

The envelope encoding did not change and keeps `-v1`. `EncodingVersion` is shared by both records and stays 1.

## Sealing (2026-12-10)

The realm never sees plaintext or keys; it records what the sender's client sealed. The browser playground
(`web/whisper-seal.mjs`) and the bridge CLI (`bridge/whisper-agent-bus.mjs`) seal the same bytes, and each opens the
other's envelopes (`web/whisper-seal.test.mjs` proves both directions):

1. A fresh ephemeral X25519 key pair per message; `shared = X25519(ephemeral private, recipient public)` (RFC 7748).
   The recipient public key is the `EncPubHex` the recipient published with `RegisterIdentity`; the playground reads it
   with `ResolveRecipient`.
2. A 24-byte wire nonce (`NonceHex`): bytes 0-11 are the cipher IV, bytes 12-23 are salt entropy.
3. `key = HKDF-SHA256(shared, salt = SHA-256(ephemeral public || recipient public || nonce[12..24]), info, 32 bytes)`.
   `info` is `arobi-whisper-chat-x25519-v1` for chat messages and `arobi-whisper-agent-bus-x25519-v1` for Agent Bus
   packets.
4. `CiphertextB64` is ChaCha20-Poly1305 (RFC 8439, the 12-byte IV, no associated data) with its 16-byte tag appended.
5. `CommitmentHex = SHA-256(ciphertext || ephemeral public || nonce)`.

The playground creates the identity key with WebCrypto as non-extractable and keeps it in the browser's IndexedDB, so
only that browser can open messages sealed to it. Escrow secrets are 32 random bytes as 64 hex characters, made in
the browser for each escrow; only `SHA-256(secret)` (the hash lock `pw.ComputeHashLock` checks) goes on chain.

Text in the deployed realms that says `XChaCha20-Poly1305` predates this section; the construction above is what
clients use.
