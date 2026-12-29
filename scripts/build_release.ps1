$ErrorActionPreference = "Stop"

if (-not (Test-Path "windows\runner\Runner.rc")) {
    throw "Windows runner is missing. Run .\scripts\bootstrap_windows.ps1 first."
}

flutter pub get
if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed." }

flutter analyze
if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed." }

flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "Flutter release build failed." }

Write-Host ""
Write-Host "Release build completed: build\windows\x64\runner\Release" -ForegroundColor Green
