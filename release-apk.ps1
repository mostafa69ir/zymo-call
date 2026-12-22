<#
  Zymo Call: build the Android release APK and publish its checksums
  on the download page (zymoweb.com/downloads).

  What it does:
    1. flutter build apk --release   (skipped with -ApkPath)
    2. copies the APK to dist\ZymoCall-v<version>.apk (and to the website's downloads\ folder)
    3. SHA-256 of the APK
    4. SHA-256 of the signing certificate (apksigner), and checks it against
       release-signing-cert.txt so a wrong key (debug or new) is never published
    5. writes the values into <website>\downloads\index.html and downloads\release.json

  Usage (from the zymo-call folder):
    .\release-apk.ps1
    .\release-apk.ps1 -ApkPath "C:\path\ZymoCall-v2.8.3.apk" -Version 2.8.3 -Build 20
    .\release-apk.ps1 -SitePath "C:\path\zymoweb-redesign"
#>
param(
  [string]$SitePath = (Join-Path $PSScriptRoot '..\zymoweb-redesign'),
  [string]$ApkPath,
  [string]$Version,
  [int]$Build = 0
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

function Write-Step([string]$text) { Write-Host "==> $text" -ForegroundColor Cyan }
function Write-Utf8([string]$path, [string]$text) {
  [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))
}

# --- Version -----------------------------------------------------------------
if (-not $Version) {
  $m = Select-String -Path (Join-Path $root 'app\pubspec.yaml') -Pattern '^version:\s*([0-9.]+)\+(\d+)' | Select-Object -First 1
  if (-not $m) { throw 'Could not read version from app\pubspec.yaml' }
  $Version = $m.Matches[0].Groups[1].Value
  if ($Build -eq 0) { $Build = [int]$m.Matches[0].Groups[2].Value }
}
$fileName = "ZymoCall-v$Version.apk"
Write-Step "Version $Version (build $Build)"

# --- Website folder ------------------------------------------------------------
$SitePath = (Resolve-Path $SitePath).Path
$page = Join-Path $SitePath 'downloads\index.html'
if (-not (Test-Path $page)) { throw "Download page not found: $page  (use -SitePath)" }

# --- Build or take the given APK -------------------------------------------------
if ($ApkPath) {
  $source = (Resolve-Path $ApkPath).Path
  Write-Step "Using existing APK: $source"
} else {
  Write-Step 'flutter build apk --release'
  Push-Location (Join-Path $root 'app')
  try {
    flutter build apk --release
    if ($LASTEXITCODE -ne 0) { throw 'flutter build apk failed' }
  } finally { Pop-Location }
  $source = Join-Path $root 'app\build\app\outputs\flutter-apk\app-release.apk'
}
if (-not (Test-Path $source)) { throw "APK not found: $source" }

$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null
$apk = Join-Path $dist $fileName
if ((Resolve-Path $source).Path -ne $apk) { Copy-Item $source $apk -Force }
$sizeBytes = (Get-Item $apk).Length
if ($sizeBytes -lt 5MB) { throw "APK is only $sizeBytes bytes, something is wrong." }

# --- SHA-256 of the file -----------------------------------------------------------
$sha = (Get-FileHash $apk -Algorithm SHA256).Hash.ToLower()
Write-Step "APK SHA-256: $sha"

# --- Signing certificate (apksigner from the Android SDK) ----------------------------
$sdkRoots = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk')) |
  Where-Object { $_ -and (Test-Path $_) }
$apksigner = $null
foreach ($sdk in $sdkRoots) {
  $bt = Join-Path $sdk 'build-tools'
  if (-not (Test-Path $bt)) { continue }
  $apksigner = Get-ChildItem $bt -Directory |
    Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending |
    ForEach-Object { Join-Path $_.FullName 'apksigner.bat' } |
    Where-Object { Test-Path $_ } | Select-Object -First 1
  if ($apksigner) { break }
}
if (-not $apksigner) { throw 'apksigner not found. Install "Android SDK Build-Tools" in Android Studio (SDK Manager).' }

# apksigner needs Java; use Android Studio's bundled one if JAVA_HOME is not set.
if (-not $env:JAVA_HOME) {
  foreach ($jbr in @('C:\Program Files\Android\Android Studio\jbr', 'C:\Program Files\Android\Android Studio\jre')) {
    if (Test-Path (Join-Path $jbr 'bin\java.exe')) { $env:JAVA_HOME = $jbr; break }
  }
}

# Java prints harmless warnings on stderr; in Windows PowerShell 5 that would stop
# the script while ErrorActionPreference is Stop, so relax it for this one call.
$prevPref = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
  $certOut = (& $apksigner verify --print-certs $apk 2>&1 | ForEach-Object { "$_" } | Out-String)
  $signerExit = $LASTEXITCODE
} finally { $ErrorActionPreference = $prevPref }
if ($signerExit -ne 0) { throw "apksigner says the signature is NOT valid:`n$certOut" }
if ($certOut -match 'CN=Android Debug') { throw 'This APK is signed with the DEBUG key. Check android\key.properties.' }
$cm = [regex]::Match($certOut, 'Signer #1 certificate SHA-256 digest:\s*([0-9a-fA-F]{64})')
if (-not $cm.Success) { throw "Could not read the certificate fingerprint:`n$certOut" }
$cert = $cm.Groups[1].Value.ToLower()
Write-Step "Signing certificate SHA-256: $cert"

# The certificate must never change between versions.
$pinFile = Join-Path $root 'release-signing-cert.txt'
if (Test-Path $pinFile) {
  $pinned = (Get-Content $pinFile -Raw).Trim().ToLower()
  if ($pinned -ne $cert) {
    throw "SIGNING CERTIFICATE CHANGED!`n  expected: $pinned`n  this APK: $cert`nUsers could not update over the old app. Nothing was published."
  }
  Write-Host '    matches release-signing-cert.txt' -ForegroundColor Green
} else {
  Write-Utf8 $pinFile "$cert`n"
  Write-Host '    first run: saved to release-signing-cert.txt (commit this file)' -ForegroundColor Yellow
}

# --- Update the download page --------------------------------------------------------
$date = (Get-Date).ToString('yyyy-MM-dd')
$sizeText = '{0} MB' -f [math]::Round($sizeBytes / 1MB)
$vtUrl = "https://www.virustotal.com/gui/file/$sha"

$html = [IO.File]::ReadAllText($page)
function Set-Marker([string]$text, [string]$key, [string]$value) {
  $pattern = '(data-release="' + $key + '"[^>]*>)[^<]*'
  if (-not [regex]::IsMatch($text, $pattern)) { throw "Marker data-release=""$key"" missing in index.html" }
  return [regex]::Replace($text, $pattern, { param($mm) $mm.Groups[1].Value + $value }.GetNewClosure())
}
function Set-Href([string]$text, [string]$id, [string]$value) {
  $pattern = '(id="' + $id + '"\s+href=")[^"]*'
  if (-not [regex]::IsMatch($text, $pattern)) { throw "Link id=""$id"" missing in index.html" }
  return [regex]::Replace($text, $pattern, { param($mm) $mm.Groups[1].Value + $value }.GetNewClosure())
}
$html = Set-Marker $html 'version' "v$Version"
$html = Set-Marker $html 'size' $sizeText
$html = Set-Marker $html 'sha256' $sha
$html = Set-Marker $html 'cert' $cert
$html = Set-Marker $html 'date' $date
$html = Set-Marker $html 'file' $fileName
$html = Set-Href $html 'apk-link' "/downloads/$fileName"
$html = Set-Href $html 'vt-link' $vtUrl
Write-Utf8 $page $html

$release = [ordered]@{
  app               = 'Zymo Call'
  platform          = 'android'
  version           = $Version
  build             = $Build
  file              = $fileName
  url               = "https://zymoweb.com/downloads/$fileName"
  sizeBytes         = $sizeBytes
  sha256            = $sha
  signingCertSha256 = $cert
  publishedAt       = $date
  virusTotal        = $vtUrl
}
Write-Utf8 (Join-Path $SitePath 'downloads\release.json') (($release | ConvertTo-Json) + "`n")

# Copy next to the page too (git-ignored there), handy for the cPanel upload.
Copy-Item $apk (Join-Path $SitePath "downloads\$fileName") -Force

Write-Host ''
Write-Host 'Done. Next:' -ForegroundColor Green
Write-Host "  1. Upload $apk in cPanel to public_html/downloads/"
Write-Host "  2. Check the online copy:  (Get-FileHash (Join-Path `$env:TEMP 'zc.apk') -Algorithm SHA256).Hash  after downloading https://zymoweb.com/downloads/$fileName"
Write-Host "  3. Publish the page:  cd `"$SitePath`"; git add downloads/index.html downloads/release.json; git commit -m `"Zymo Call $Version checksums`"; git push"
Write-Host "  4. Optional: upload the APK at https://www.virustotal.com so the scan link shows results."
