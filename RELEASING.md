# Releasing a new version

Web/PWA users update automatically. Android users see an **Update available** prompt
once a newer APK is listed in `app/web/app-version.json`. Both depend on the build
number going up, so **bump it for every release**.

## 1. Bump the version (every deploy)

Change both, keeping them in sync:

- `app/pubspec.yaml` → `version: 2.5.3+10` (`<version>+<build>`)
- `app/lib/config/app_info.dart` → `version` and `buildNumber`

## 2. Android APK (only when you ship a new APK)

1. Build: `cd app && flutter build apk --release`
2. Rename `build/app/outputs/flutter-apk/app-release.apk` to `ZymoCall-v<version>.apk`
   (a new file name per version, so Cloudflare never serves an old cached APK).
3. Upload it in cPanel File Manager to `public_html/downloads/` on **zymoweb.com**
   (not into `call.zymoweb.com/public`, because every deploy wipes that folder).
4. Check that `https://zymoweb.com/downloads/ZymoCall-v<version>.apk` downloads.
5. Update the `android` entry in `app/web/app-version.json` (`build`, `version`, `url`).
   Only change it **after** the APK is online; otherwise users get a broken link.

## 3. Deploy

```
.\deploy.ps1
```

## iOS

The `ios` entry stays at `build: 0` (no prompt) until there is a TestFlight / App Store
link. Paid Apple Developer membership is required for that and for VoIP call pushes.
