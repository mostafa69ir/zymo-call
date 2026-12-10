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

Write-Host "==> 3/4 Committing & pushing to GitHub..." -ForegroundColor Cyan
Push-Location $RootDir
try {
    git add server/public server/index.js server/push_service.js server/package.json .cpanel.yml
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
