# Arobi Whisper: end-to-end testnet proof (gno.land onyx-1)

Run on 2026-12-14 (12:27:39Z to 12:28:42Z) against the deployed realm
`gno.land/r/g1jkstuy23a8e44jvdjajc5gjjry9vwevmkvmdak/whisper/v3`. Every step below is a transaction on onyx-1; the heights and hashes can be checked on any onyx RPC
node. Result: **verified**.

What it proves:

1. Two accounts register their X25519 public keys on chain.
2. A message is sealed in the client (X25519 + HKDF-SHA256 + ChaCha20-Poly1305) and sent. Only ciphertext, the
   ephemeral key, the nonce and a SHA-256 commitment reach the chain.
3. The envelope is read back from chain state and opened with the recipient's key, offline. The opened text equals what
   was sealed, and the commitment matches, so the ciphertext was not altered.
4. The message is a leaf in the realm's RFC 6962 Merkle log: message 2 is leaf 1, log root `5f5bc2a18ec7c95fa10cf6323ea7718fbfe3d031d9f56793b02965a3bad664b2` at size 2.
5. A Pro subscription, then a hash-locked GNOT escrow that the recipient claims with the preimage.
6. A second escrow with a 5-block TTL that the sender refunds after it expires.

The operator lowered the Pro price to 1 GNOT for this run (testnet funds) and restored 25 GNOT in the same run; both
calls are in the table.

| # | Call | What it does | Height | Tx hash |
|---|---|---|---|---|
| 1 | `fund operator 1.2 GNOT` | Test funds for the recipient account (fees only) | 1854554 | `XU7RKcH/AuyEP2GM0kvtfX9Cw2unITZfuAWgGHazUio=` |
| 2 | `RegisterIdentity` | Sender publishes its X25519 key | 1854555 | `D0Tork/gLmQ0JJXyWR/IJ16XZDL2fNOdIYtYD/L+lkY=` |
| 3 | `RegisterIdentity` | Recipient publishes its X25519 key | 1854556 | `86X7daJrSzAhtW812Ikzmdn2L/PHTUZAfluaeN8Rr0I=` |
| 4 | `SendMessage` | Sender sends the client-sealed envelope | 1854557 | `CFSIPF97Bq6vzkSvBkVtkaUClWUVPYPY3xLuEHQTzfk=` |
| 5 | `SetPricing` | Operator sets the Pro price to 1 GNOT for this run | 1854558 | `VeYn3ANOkPviN/q/ACzu6VG6JLBj4nBZ343qMHrzGu4=` |
| 6 | `Subscribe` | Sender subscribes to Pro (escrows need Pro) | 1854559 | `0g55BsgJe4nhpvfrSIDxbs3TKcz6tiJqqpfNjJO2YZE=` |
| 7 | `SendEscrowMessage` | Sender locks 1 GNOT behind a SHA-256 hash lock (escrow 1) | 1854560 | `U8uXAHjSas8mUNDIhtr9bB0/NCjIuGTmi8jRWIfsJr8=` |
| 8 | `ClaimEscrow` | Recipient claims escrow 1 with the preimage | 1854561 | `16BMy7T0xR5GL9VwEBYVVN7KbOftSKUVOsP6wlOfeso=` |
| 9 | `SendEscrowMessage` | Sender locks 1 GNOT with a 5-block TTL (escrow 2) | 1854562 | `lCl9UkWwi01QV3KBhvyj25OPeLH9KSZ0yLEffQqQ7os=` |
| 10 | `RefundEscrow` | Sender refunds escrow 2 after its 5-block TTL | 1854569 | `Vba6bPO9MsqPnoipNQQmD6Mw8proD2j2wCjiJMLDfVE=` |
| 11 | `SetPricing` | Operator restores the Pro price to 25 GNOT | 1854570 | `wIFpuScD/eaTU4QEV+uhGJPhnzd0F88kLvoQsD0jE0M=` |

Message 2: leaf `abb97a0ac51f15ad6f38f9342e340af8002d3ba654a8714fe041cbfb89c75d9e`, commitment `8708a8fa6da3dacd0807aa696614e3676a8be947760f40484cb1f36da70c7518`, recipient inbox `2,1`.
Escrow 1 hash lock: `8395d33593bd409e3253375f551bf22c6e86b7c0026b335e529b35883d14acfc`.

## Check it yourself (read-only)

```sh
R=gno.land/r/g1jkstuy23a8e44jvdjajc5gjjry9vwevmkvmdak/whisper/v3
gnokey query vm/qeval -data "$R.Envelope(2)"        -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qeval -data "$R.MessageLeafHex(2)"  -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qeval -data "$R.Root()"                   -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qeval -data "$R.EscrowCount()"            -remote https://rpc.onyx.testnets.gno.land:443
gnokey query vm/qeval -data "$R.SubscriptionPriceUgnot()" -remote https://rpc.onyx.testnets.gno.land:443
curl -s "https://rpc.onyx.testnets.gno.land/tx?hash=0x<hex of a tx hash above>"
```

The envelope carries only ciphertext; opening it needs the recipient's private key, which never left the client that
generated it.
