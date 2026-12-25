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

$aab = Join-Path $app 'build\app\outputs\bundle\release\app-release.aab'
if (-not (Test-Path $aab)) { throw "Bundle not found: $aab" }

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
