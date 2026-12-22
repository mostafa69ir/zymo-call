# Releasing a new version

Web/PWA users update automatically. Android users see an **Update available** prompt
once a newer APK is listed in `app/web/app-version.json`. Both depend on the build
number going up, so **bump it for every release**.

## 1. Bump the version (every deploy)

Change both, keeping them in sync:

- `app/pubspec.yaml` → `version: 2.5.3+10` (`<version>+<build>`)
- `app/lib/config/app_info.dart` → `version` and `buildNumber`

## 2. Android APK (only when you ship a new APK)

1. Build, hash and update the download page in one step (website repo next to this one,
   in `..\zymoweb-redesign`; otherwise add `-SitePath`):
   ```
   .\release-apk.ps1
   ```
   It builds the release APK, saves it as `dist\ZymoCall-v<version>.apk`, computes its
   SHA-256 and the signing-certificate SHA-256 (apksigner), refuses to continue if the
   certificate differs from `release-signing-cert.txt` or is the debug key, and writes the
   values into the website's `downloads/index.html` and `downloads/release.json`.
   For an APK you already built: `.\release-apk.ps1 -ApkPath <file> -Version 2.8.3 -Build 20`.
2. Upload `dist\ZymoCall-v<version>.apk` in cPanel File Manager to `public_html/downloads/`
   on **zymoweb.com** (not into `call.zymoweb.com/public`, because every deploy wipes that folder).
   A new file name per version means Cloudflare never serves an old cached APK.
3. Check that `https://zymoweb.com/downloads/ZymoCall-v<version>.apk` downloads and that its
   SHA-256 matches the one the script printed.
4. Commit and push the website changes (`downloads/index.html`, `downloads/release.json`).
5. Update the `android` entry in `app/web/app-version.json` (`build`, `version`, `url`).
   Only change it **after** the APK is online; otherwise users get a broken link.

## 3. Deploy

```
.\deploy.ps1
```

## iOS

The `ios` entry stays at `build: 0` (no prompt) until there is a TestFlight / App Store
link. Paid Apple Developer membership is required for that and for VoIP call pushes.
