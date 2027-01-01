# Builds the Google Play release of Zymo Call: an Android App Bundle (.aab)
# for uploading in Play Console. It is the same app as the website APK, but
# built with STORE=play so it never offers APK downloads (Google Play policy:
# apps from Play may only be updated through Play).
#
#   .\release-play.ps1
#
# Output: dist\ZymoCall-v<version>-play.aab
# Signed with the same upload key as the APK (android\key.properties).
# In Play Console, use Play App Signing; this key becomes the upload key.

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$app = Join-Path $root 'app'

function Write-Step($text) { Write-Host "==> $text" -ForegroundColor Cyan }

if (-not (Test-Path (Join-Path $app 'android\key.properties'))) {
  throw 'android\key.properties is missing: the bundle would be signed with the debug key, which Play rejects.'
}

$pubspec = Get-Content (Join-Path $app 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*([0-9.]+)\+([0-9]+)') { throw 'Could not read version from pubspec.yaml' }
$version = $Matches[1]
$build = $Matches[2]

Write-Step "flutter build appbundle --release --dart-define=STORE=play  (v$version, build $build)"
Push-Location $app
try {
  flutter build appbundle --release --dart-define=STORE=play
  if ($LASTEXITCODE -ne 0) { throw 'flutter build appbundle failed' }
} finally {
  Pop-Location
}

# The Play manifest must not ask for what Google Play reviews strictly.
$merged = Get-ChildItem -Path (Join-Path $app 'build\app\intermediates') -Recurse -Filter 'AndroidManifest.xml' -ErrorAction SilentlyContinue |
  Where-Object { $_.FullName -match 'merged_manifest' -and $_.FullName -match 'release' } |
  Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($merged) {
  # Look only at real elements: comments (such as the one in
  # src/play/AndroidManifest.xml) also name these and are not part of the app.
  $text = (Get-Content $merged.FullName -Raw) -replace '(?s)<!--.*?-->', ''
  $checks = [ordered]@{
    'FOREGROUND_SERVICE_SPECIAL_USE permission' = '<uses-permission[^>]*FOREGROUND_SERVICE_SPECIAL_USE'
    'REQUEST_IGNORE_BATTERY_OPTIMIZATIONS permission' = '<uses-permission[^>]*REQUEST_IGNORE_BATTERY_OPTIMIZATIONS'
    'REQUEST_INSTALL_PACKAGES permission' = '<uses-permission[^>]*REQUEST_INSTALL_PACKAGES'
    'KeepAliveService' = '<service[^>]*KeepAliveService'
  }
  foreach ($name in $checks.Keys) {
    if ($text -match $checks[$name]) { throw "Play manifest still contains $name ($($merged.FullName))" }
  }
  Write-Host "Manifest check: OK (no special-use service, battery or install permissions)" -ForegroundColor Green
} else {
  Write-Host 'Manifest check: merged manifest not found, skipped' -ForegroundColor Yellow
}

$aab = Join-Path $app 'build\app\outputs\bundle\release\app-release.aab'
if (-not (Test-Path $aab)) { throw "Bundle not found: $aab" }

# Both ARM ABIs must be in the bundle, each with Flutter and WebRTC, or 32-bit
# phones cannot install (or the app crashes at launch).
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($aab)
try {
  $names = $zip.Entries | ForEach-Object { $_.FullName }
} finally { $zip.Dispose() }
foreach ($abi in 'arm64-v8a', 'armeabi-v7a') {
  foreach ($lib in 'libflutter.so', 'libjingle_peerconnection_so.so') {
    if (-not ($names -contains "base/lib/$abi/$lib")) { throw "Bundle is missing base/lib/$abi/$lib" }
  }
}
Write-Host 'ABI check: OK (arm64-v8a and armeabi-v7a, each with Flutter and WebRTC)' -ForegroundColor Green

$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$out = Join-Path $dist "ZymoCall-v$version-play.aab"
Copy-Item $aab $out -Force

$sizeMb = [math]::Round((Get-Item $out).Length / 1MB, 1)
$sha = (Get-FileHash $out -Algorithm SHA256).Hash.ToLower()

Write-Step 'Done'
Write-Host "Bundle : $out ($sizeMb MB)"
Write-Host "SHA-256: $sha"
Write-Host "Version: $version (versionCode $build)"
Write-Host ''
Write-Host 'Upload this .aab in Play Console (Testing > Internal testing first).' -ForegroundColor Yellow
Write-Host 'Every upload needs a higher build number in pubspec.yaml than the last one.' -ForegroundColor Yellow
