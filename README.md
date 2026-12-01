# Zymo Call

**Private video calls and end-to-end encrypted messaging that work where mainstream apps are blocked.**

Zymo Call is a cross-platform (Web/PWA, Android, iOS) calling and messaging app built with Flutter and WebRTC. It was created for people in Iran, where FaceTime, WhatsApp calls and many other services are blocked or throttled. A single self-hosted server on an ordinary domain is enough for people to reach each other — no VPN required.

Live instance: <https://call.zymoweb.com> · Downloads: <https://zymoweb.com/downloads/>

---

## Features

- **1-on-1 video and voice calls** over WebRTC (peer-to-peer, with TURN fallback on port 443 for restrictive networks).
- **End-to-end encrypted chat and file sharing.** Messages and attachments are encrypted on the device; the server only relays ciphertext. See [SECURITY.md](SECURITY.md) for the protocol.
- **Safety numbers** to verify a contact's identity key, with trust-on-first-use key pinning and blocking on key change.
- **Personal IDs** instead of phone numbers — no SIM, email or account with a third party needed.
- **Account recovery codes** to move an ID to a new phone or browser, with the same encryption identity.
- **Any-to-any:** Web ↔ Android ↔ iOS.
- **Installable PWA** with automatic updates, plus native Android APK and iOS builds that prompt when a new version is available.
- **Push wake-up** for incoming calls (Web Push, FCM, APNs VoIP) — optional.
- **Privacy-preserving notifications:** push payloads never contain message content, only "New message".

## Why it works under censorship

Zymo Call deliberately avoids depending on large, well-known platforms that are easy to block. Signaling runs over Socket.io (WebSocket with HTTP long-polling fallback) on standard HTTPS, and media relays use TURN over TLS on port 443. Anyone can run their own instance on a new domain, so blocking one server does not block the project.

## Architecture

```text
┌──────────────┐   Socket.io (HTTPS/WSS)   ┌──────────────────────────┐
│ Flutter app  │ ◄───────────────────────► │ Node.js server           │
│ Web/Android/ │    signaling, ciphertext  │ - signaling & ID registry│
│ iOS          │    relay, key directory   │ - static host for PWA    │
└──────┬───────┘                           │ - encrypted file uploads │
       │                                   │ - push wake-up (optional)│
       │  WebRTC media (DTLS-SRTP)         └──────────────────────────┘
       ▼
  peer device (direct, or via TURN relay)
```

```text
zymo-call/
├── app/                 Flutter app (lib/, web/, android/, ios/, test/)
│   └── lib/services/    e2ee_crypto.dart, e2ee_service.dart, secure_messaging.dart,
│                        signaling_service.dart, webrtc_service.dart, ...
├── server/              Node.js + Express + Socket.io
│   ├── index.js         signaling, identity, uploads, deploy hook
│   ├── push_service.js  Web Push / FCM / APNs
│   ├── tests/           security regression tests
│   └── public/          compiled Flutter web build
├── docs/DEPLOYMENT.md   detailed cPanel / push setup guide
├── RELEASING.md         release checklist
└── SECURITY.md          encryption protocol and vulnerability reporting
```

## Getting started

### Requirements

- Flutter 3.19+ (with web enabled)
- Node.js 18+

### Run locally

```bash
# server
cd server
npm install
npm start                # http://localhost:3000

# app (in another terminal)
cd app
flutter pub get
flutter run -d chrome    # or an Android/iOS device
```

### Tests

```bash
cd app && flutter test       # includes E2EE crypto tests
# server security tests: see the header of server/tests/security_test.js
# (they run against a local scratch server, never production)
```

## Self-hosting

Build the web app into `server/public/`, then run the server behind HTTPS (any Node host works; the reference deployment uses cPanel with Phusion Passenger behind Cloudflare). Full step-by-step instructions are in [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

```bash
cd app
flutter build web --release
cp -R build/web/* ../server/public/
```

### Configuration (environment variables)

| Variable | Purpose |
|---|---|
| `PORT` | HTTP port (default `3000`) |
| `TURN_URLS`, `TURN_USERNAME`, `TURN_CREDENTIAL` | TURN relay(s), comma-separated URLs. Strongly recommended for restrictive networks. |
| `ICE_SERVERS_JSON` | Alternative: full ICE server list as JSON |
| `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`, `VAPID_KEYS_PATH` | Web Push (optional) |
| `FIREBASE_SERVICE_ACCOUNT_JSON` / `FIREBASE_SERVICE_ACCOUNT_PATH` | FCM for Android (optional) |
| `APNS_KEY_PATH`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID`, `APNS_PRODUCTION` | APNs VoIP for iOS (optional) |
| `DEPLOY_SECRET`, `REPO_PATH` | Optional git-pull deploy hook (`POST /api/deploy` with `x-deploy-secret` header) |

Never commit credentials (`.p8` keys, service-account JSON, VAPID private keys, deploy secrets). Keep them in environment variables or files outside the repository.

## Security

Messages and files are end-to-end encrypted with X25519, HKDF-SHA256 and AES-256-GCM. The protocol, threat model and known limitations are documented in [SECURITY.md](SECURITY.md). **Please report vulnerabilities privately** as described there — not in public issues.

## Contributing

Issues and pull requests are welcome. For anything touching cryptography, signaling authentication or file handling, please open an issue first to discuss the approach. Run both test suites before submitting.

## License

Copyright © 2026 Mostafa Khadem Hosseini.

Zymo Call is free software: you can redistribute it and/or modify it under the terms of the **GNU Affero General Public License v3.0 or later**. See [LICENSE](LICENSE).

If you run a modified version of the server for others, the AGPL requires you to offer them the source code of your modifications.
