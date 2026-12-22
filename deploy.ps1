$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$AppDir = Join-Path $RootDir "app"
$WebBuildDir = Join-Path $AppDir "build\web"
$ServerPublicDir = Join-Path $RootDir "server\public"
$TokenFile = Join-Path $RootDir ".deploy_token"

Write-Host "==> 1/4 Building Flutter Web (release)..." -ForegroundColor Cyan
Push-Location $AppDir
try {
    # --no-web-resources-cdn: serve CanvasKit from our own server instead of
    # www.gstatic.com, which is blocked in Iran (the app stayed a white page).
    flutter build web --release --no-tree-shake-icons --no-web-resources-cdn
} finally {
    Pop-Location
}

# Never publish a half-built web app: on 2026-12-20 build/web was missing
# index.html and main.dart.js, the sync wiped server/public and the site went
# white. Stop here unless every file the app needs is present.
$Required = @("index.html", "main.dart.js", "flutter_bootstrap.js", "flutter.js", "manifest.json",
    "app-version.json", "web_push.js", "zymo_push_sw.js", "ringtone.js", "update.js", "assets\FontManifest.json")
$Missing = $Required | Where-Object { -not (Test-Path (Join-Path $WebBuildDir $_)) }
if ($Missing) {
    Write-Host "Stopped: build/web is incomplete, nothing was published. Missing: $($Missing -join ', ')" -ForegroundColor Red
    Write-Host "Try: cd app; flutter clean; flutter pub get; then run .\deploy.ps1 again." -ForegroundColor Yellow
    exit 1
}
$MainJs = Get-Item (Join-Path $WebBuildDir "main.dart.js")
if ($MainJs.Length -lt 1MB) {
    Write-Host "Stopped: main.dart.js is only $($MainJs.Length) bytes, nothing was published." -ForegroundColor Red
    exit 1
}

Write-Host "==> 2/4 Syncing build/web -> server/public..." -ForegroundColor Cyan
if (Test-Path $ServerPublicDir) {
    # Keep files that are not part of the Flutter build: the /tv/ pairing page
    # for Zymo Player and the old push worker zip.
    $Keep = @(".gitkeep", "tv", "zymo_push_sw.zip")
    Get-ChildItem -Path $ServerPublicDir -Force | Where-Object { $Keep -notcontains $_.Name } | Remove-Item -Recurse -Force
} else {
    New-Item -ItemType Directory -Path $ServerPublicDir | Out-Null
}
Copy-Item -Path (Join-Path $WebBuildDir "*") -Destination $ServerPublicDir -Recurse -Force
$NotCopied = $Required | Where-Object { -not (Test-Path (Join-Path $ServerPublicDir $_)) }
if ($NotCopied) {
    Write-Host "Stopped: copy to server/public failed for: $($NotCopied -join ', '). Nothing was committed." -ForegroundColor Red
    Write-Host "Undo with: git checkout -- server/public; git clean -fd server/public" -ForegroundColor Yellow
    exit 1
}

Write-Host "==> 3/4 Committing & pushing to GitHub..." -ForegroundColor Cyan
Push-Location $RootDir
try {
    git add server/public server/index.js server/push_service.js server/link_preview.js server/package.json .cpanel.yml
    $status = git status --porcelain
    if ($status) {
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm"
        git commit -m "Deploy web build & server ($timestamp)"
        git push origin main
    } else {
        Write-Host "No git changes to commit." -ForegroundColor Yellow
    }
} finally {
    Pop-Location
}

Write-Host "==> 4/4 Triggering remote cPanel deploy (/api/deploy)..." -ForegroundColor Cyan
$deploySecret = $env:ZYMO_DEPLOY_SECRET
if (-not $deploySecret -and (Test-Path $TokenFile)) {
    $deploySecret = (Get-Content -Path $TokenFile -Raw).Trim()
}

if ($deploySecret) {
    $response = Invoke-RestMethod -Uri "https://call.zymoweb.com/api/deploy" -Method Post -Headers @{ "x-deploy-secret" = $deploySecret }
    Write-Host "Remote deploy succeeded at $($response.deployedAt)!" -ForegroundColor Green
} else {
    Write-Host "Skipped remote trigger: save your DEPLOY_SECRET into .deploy_token (git-ignored) or set ZYMO_DEPLOY_SECRET env var." -ForegroundColor Yellow
}
