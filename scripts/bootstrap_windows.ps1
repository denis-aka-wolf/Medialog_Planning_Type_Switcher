$ErrorActionPreference = "Stop"

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw "Flutter SDK was not found in PATH."
}

flutter create --platforms=windows --project-name planning_type_switcher .
if ($LASTEXITCODE -ne 0) {
    throw "Flutter Windows project generation failed."
}

flutter pub get
if ($LASTEXITCODE -ne 0) {
    throw "Flutter dependency resolution failed."
}

Write-Host ""
Write-Host "Windows project scaffold is ready." -ForegroundColor Green
