$ErrorActionPreference = "Stop"

$RootDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$AppDir = Join-Path $RootDir "app"
$WebBuildDir = Join-Path $AppDir "build\web"
$ServerPublicDir = Join-Path $RootDir "server\public"

Write-Host "==> 1/3 Building Flutter Web (release)..." -ForegroundColor Cyan
Push-Location $AppDir
try {
    flutter build web --release
} finally {
    Pop-Location
}

Write-Host "==> 2/3 Syncing build/web -> server/public..." -ForegroundColor Cyan
if (Test-Path $ServerPublicDir) {
    Get-ChildItem -Path $ServerPublicDir -Force | Where-Object { $_.Name -ne ".gitkeep" } | Remove-Item -Recurse -Force
} else {
    New-Item -ItemType Directory -Path $ServerPublicDir | Out-Null
}
Copy-Item -Path (Join-Path $WebBuildDir "*") -Destination $ServerPublicDir -Recurse -Force

Write-Host "==> 3/3 Committing & pushing to GitHub..." -ForegroundColor Cyan
Push-Location $RootDir
try {
    git add server/public server/index.js server/push_service.js server/package.json .cpanel.yml
    $status = git status --porcelain
    if ($status) {
        $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm"
        git commit -m "Deploy web build & server ($timestamp)"
        git push origin main
        Write-Host "`nDone! Now click 'Update from Remote' -> 'Deploy HEAD Commit' in cPanel Git Version Control." -ForegroundColor Green
    } else {
        Write-Host "No changes to deploy." -ForegroundColor Yellow
    }
} finally {
    Pop-Location
}
