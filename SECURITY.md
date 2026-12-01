# Security Policy

Zymo Call is used by people in countries with heavy internet censorship and surveillance. We take security reports seriously and appreciate responsible disclosure.

## Reporting a vulnerability

**Please do not open a public GitHub issue for security problems.**

Report privately by either:

- GitHub's **"Report a vulnerability"** button on the repository's *Security* tab (private advisory), or
- email **info@zymoweb.com** with the subject line `[SECURITY] Zymo Call`.

Please include the affected component (app / server), version, steps to reproduce, and impact. You can expect an acknowledgement within **5 days** and a status update within **14 days**. We will credit reporters in the release notes unless you prefer to stay anonymous.

### Scope

In scope: the Flutter app (`app/`), the server (`server/`), the encryption protocol below, and the reference deployment at `call.zymoweb.com`.

Out of scope: denial-of-service through traffic volume, social engineering, vulnerabilities in third-party services (TURN provider, Cloudflare, push services) unless caused by how Zymo Call uses them, and findings that require a rooted/jailbroken device or physical access to an unlocked device.

Please do not test against other users' accounts or data on the public instance.

## Supported versions

Only the latest released version receives security fixes. The web app updates itself automatically; native apps prompt users to update.

---

## End-to-end encryption — protocol v1

Text messages and file attachments are encrypted on the sender's device. The server relays and stores only ciphertext and cannot read message content. Chat is **encrypted-only**: the server rejects plaintext messages and refuses to deliver to recipients that have not published an identity key.

Implementation: [`app/lib/services/e2ee_crypto.dart`](app/lib/services/e2ee_crypto.dart), [`e2ee_service.dart`](app/lib/services/e2ee_service.dart), [`secure_messaging.dart`](app/lib/services/secure_messaging.dart), using the Dart [`cryptography`](https://pub.dev/packages/cryptography) package. Tests: [`app/test/e2ee_crypto_test.dart`](app/test/e2ee_crypto_test.dart).

### Primitives

| Purpose | Algorithm |
|---|---|
| Identity and ephemeral keys | X25519 |
| Key derivation | HKDF-SHA256 |
| Message and file encryption | AES-256-GCM (96-bit random nonce, 128-bit tag) |
| Safety numbers | SHA-256 |

### Keys

- Each device generates a long-term **identity key pair** (X25519) on first run and stores it locally.
- The public key is published to the server when the user registers their ID; other clients fetch it with the `get-identity-key` request.

### Sending a message

For every message the sender (`S`, identity key) to recipient (`R`, identity public key):

1. Generates a fresh **ephemeral** X25519 key pair `E`.
2. Computes `ikm = X25519(E, R) ‖ X25519(S, R)`.
   The first term gives per-message freshness; the second authenticates the sender.
3. Derives a 256-bit key:
   `HKDF-SHA256(ikm, salt = "zymo-e2ee-v1", info = "msg|<fromId>|<toId>|<epk>")`.
4. Encrypts with AES-256-GCM using `AAD = "zymo-e2ee-v1|<fromId>|<toId>"`, binding the ciphertext to both IDs.
5. Sends the envelope:

```json
{ "v": 1, "spk": "<sender identity pub>", "epk": "<ephemeral pub>",
  "n": "<nonce>", "ct": "<ciphertext>", "tag": "<GCM tag>" }
```

All fields are base64. The server validates the envelope shape only.

### Attachments

Each file is encrypted with a fresh random AES-256-GCM key and uploaded as an opaque `.enc` blob. The file key and nonce travel inside the encrypted message, so the server never sees them. Uploaded blobs are served with `Content-Security-Policy: sandbox` and `X-Content-Type-Options: nosniff`.

### Identity verification

- **Trust on first use (TOFU):** the first identity key seen for a contact is pinned on the device.
- **Key change:** if a contact's key later differs from the pinned key, sending is **blocked**, incoming messages are **held** unread, and the chat shows a warning. The user can review the new safety number and, after comparing it with the contact, accept the new key; held messages are then decrypted and shown. Nothing is trusted silently.
- **Safety number:** both users can compare a 60-digit code (SHA-256 of both IDs and public keys, shown as 12 groups of 5 digits) in person or over a call to rule out a man-in-the-middle.

### Account recovery

Users can create a **recovery code**: 24 characters from a 31-character alphabet (about 119 bits), generated on the device. From the code and the Personal ID the app derives, with HKDF-SHA256 (salt `zymo-recovery-v1`):

- an **auth token** (`info = "auth|<id>"`). The server stores only `SHA-256(token)`;
- an **encryption key** (`info = "enc|<id>"`), used with AES-256-GCM (AAD `zymo-recovery-v1|<id>`) to seal a backup containing the device ID and the identity key seed.

The server stores the hash and the sealed backup, which it cannot open. To recover, a new device sends the ID and the auth token; if `SHA-256(token)` matches, the server returns the sealed backup, and the device decrypts it and becomes the same account **with the same identity key**, so contacts see no security-code change. Recovery attempts are rate limited per IP and per ID. Chat history is stored only on devices and is not part of the backup.

Anyone who has both the Personal ID and the recovery code can take over the account and read new messages, so users are told to store the code privately. The code is also kept on the device so it can be shown again from Settings.

### Calls

Audio and video use WebRTC, which always encrypts media with DTLS-SRTP. When a TURN relay is used, it forwards encrypted packets and cannot decrypt them. Call signaling (SDP/ICE) passes through the server and is authenticated but not end-to-end encrypted.

### Notifications

Push notifications never include message content or sender-supplied text — only a generic "New message".

## Known limitations

We prefer to state these openly:

- **No forward secrecy for the sender's identity key.** Because `ikm` includes `X25519(S, R)` and the ephemeral key only covers the sender side, compromise of the **recipient's** long-term identity key allows decryption of past captured messages. A move to a Double Ratchet / X3DH-style protocol is planned.
- **TOFU** means the very first key fetch trusts the server. Users who need strong assurance should compare safety numbers.
- **Single device per ID.** Each device has its own identity key; multi-device sync is not supported.
- **Local key storage.** Identity keys and pins are stored in app storage (`SharedPreferences`, i.e. `localStorage` on the web), not in a hardware-backed keystore. Malware or someone with access to the unlocked device can read them.
- **Metadata is visible to the server:** who talks to whom, when, message sizes and IP addresses (IP addresses may also be visible to the CDN). Content is not.
- **No independent audit yet.** The protocol and implementation have not been reviewed by a third party. Reviews are very welcome.

## Server hardening (summary)

- Socket identity is bound to a per-device secret; IDs cannot be claimed or impersonated by other sockets.
- Call rooms are locked to their participants.
- Rate limiting on registration, key lookups, messaging and uploads.
- Upload extension allowlist; uploaded content served sandboxed.
- Deploy hook requires a secret header compared in constant time.
- Regression tests: [`server/tests/security_test.js`](server/tests/security_test.js) (run against a local scratch server).
