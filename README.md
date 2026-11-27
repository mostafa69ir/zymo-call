# Zymo Call — Cross-Platform P2P Video Calling (`call.zymoweb.com`)

A unified **peer-to-peer (P2P) 1-on-1 WebRTC video calling** solution built with **Flutter** (iOS, Android, and Web) and a **Node.js + Socket.io** signaling & static web server designed for **cPanel (Phusion Passenger)** at `https://call.zymoweb.com`.

Supports any-to-any calling: **iOS ↔ iOS**, **Android ↔ Android**, **iOS ↔ Android**, **Mobile ↔ Web**, and **Web ↔ Web**.

---

## Project Structure

```text
zymo-call/
├── server/                       # Node.js signaling + Flutter Web static host
│   ├── index.js                  # Express + Socket.io server (PORT || 3000)
│   ├── package.json              # express, socket.io, cors
│   └── public/                   # Destination for `flutter build web` output
└── app/                          # Unified Flutter codebase (Android, iOS, Web)
    ├── pubspec.yaml
    ├── lib/
    │   ├── main.dart             # Material 3 light/dark theme + ?room= deep-link parser
    │   ├── config/
    │   │   └── webrtc_config.dart # Domain & Google STUN servers
    │   ├── services/
    │   │   ├── signaling_service.dart # Socket.io client (websocket + polling)
    │   │   └── webrtc_service.dart    # Media streams, permissions, RTCPeerConnection
    │   └── screens/
    │       ├── home_screen.dart  # Create Room (6-digit ID + link) & Join Room
    │       └── call_screen.dart  # Full-screen remote, draggable PiP, controls
    ├── web/
    │   ├── index.html
    │   └── manifest.json
    ├── android/app/src/main/AndroidManifest.xml
    └── ios/Runner/Info.plist
```

---

## Phase 1: Build Flutter Web & Copy to `/server/public`

1. Make sure Flutter SDK (3.19+) is installed and Web is enabled:
   ```bash
   flutter config --enable-web
   ```
2. Install packages and initialize any missing platform runner files (if building on a fresh machine):
   ```bash
   cd app
   flutter pub get
   ```
   > **Note:** If you haven't generated the full Xcode/Gradle wrapper files yet, run `flutter create . --platforms=android,ios,web` inside `app/` — it will fill in boilerplate without overwriting your `lib/`, `AndroidManifest.xml`, `Info.plist`, or `web/index.html` (or back them up first just in case).
3. Build the production Flutter Web bundle:
   ```bash
   flutter build web --release
   ```
4. Copy the compiled web assets into `server/public/`:
   - **Windows (PowerShell):**
     ```powershell
     Copy-Item -Path .\build\web\* -Destination ..\server\public\ -Recurse -Force
     ```
   - **macOS / Linux:**
     ```bash
     cp -R build/web/* ../server/public/
     ```

---

## Phase 2: Deploy `/server` to cPanel (`https://call.zymoweb.com`)

1. Open **cPanel → File Manager** and navigate to your subdomain folder:
   `/home/<cpanel-user>/call.zymoweb.com` (or `/call.zymoweb.com`).
2. Upload the contents of `server/`:
   - `index.js`
   - `package.json`
   - `public/` (containing the entire Flutter Web build output, including `index.html` and `flutter_bootstrap.js`)
   - *Do not upload `node_modules/` — cPanel will install them cleanly on the server.*
3. Open **cPanel → Setup Node.js App**:
   - Click **Create Application** (or edit your existing app for `call.zymoweb.com`).
   - **Node.js version:** `18.x` or `20.x` (or latest LTS available).
   - **Application mode:** `Production`.
   - **Application root:** `call.zymoweb.com`.
   - **Application URL:** `call.zymoweb.com`.
   - **Application startup file:** `index.js`.
   - Click **Save**, then click **Run NPM Install**.
   - Click **Restart** to start the server.
4. Verify the deployment:
   - Open `https://call.zymoweb.com/health` in your browser.
   - Expected JSON response:
     ```json
     {
       "status": "ok",
       "service": "WebRTC Signaling & Web App",
       "domain": "call.zymoweb.com"
     }
     ```
   - Open `https://call.zymoweb.com` — the Flutter Web app should load over HTTPS.
   - Test a direct room link: `https://call.zymoweb.com/?room=123456` — the 6-digit Room ID should auto-fill.

> **Why both `websocket` and `polling`?**
> cPanel's Phusion Passenger reverse proxy can occasionally restrict or timeout raw WebSocket upgrades. Both `server/index.js` and `SignalingService` enable `['websocket', 'polling']` so signaling falls back seamlessly without dropping calls.

---

## Phase 3: Build Android APK & iOS App

### Android APK
```bash
cd app
flutter pub get
flutter build apk --release
```
The release APK will be generated at:
`app/build/app/outputs/flutter-apk/app-release.apk`

- Minimum Android SDK is set to **24** (required by `flutter_webrtc`).
- `AndroidManifest.xml` is pre-configured with `CAMERA`, `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS`, `INTERNET`, `ACCESS_NETWORK_STATE`, `BLUETOOTH_CONNECT`, and `WAKE_LOCK`.

### iOS (macOS + Xcode required)
```bash
cd app
flutter pub get
cd ios && pod install && cd ..
flutter build ios --release
```
Then open `app/ios/Runner.xcworkspace` in **Xcode** to configure signing (Team & Bundle Identifier) and archive/deploy to TestFlight or a physical device.

- `Info.plist` is pre-configured with `NSCameraUsageDescription`, `NSMicrophoneUsageDescription`, `NSLocalNetworkUsageDescription`, and `UIBackgroundModes` (`audio`, `voip`).

---

## Local Development & Testing

```bash
# Run signaling server locally on http://localhost:3000
cd server
npm install
npm start
```

> **Note on HTTPS for WebRTC:** Browsers only expose `navigator.mediaDevices.getUserMedia` on `https://` origins (or `http://localhost`). Always test Web calls on `localhost` or `https://call.zymoweb.com`.
