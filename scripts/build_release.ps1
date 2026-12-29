$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

function Get-PubspecVersion {
    param([string]$Path)

    $content = Get-Content -LiteralPath $Path -Raw
    if ($content -notmatch '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$') {
        throw "Cannot read version from pubspec.yaml. Expected MAJOR.MINOR.PATCH+BUILD."
    }

    return [pscustomobject]@{
        Major = [int]$Matches[1]
        Minor = [int]$Matches[2]
        Patch = [int]$Matches[3]
        Build = [int]$Matches[4]
    }
}

$PubspecPath = Join-Path $RepoRoot "pubspec.yaml"
$Version = Get-PubspecVersion -Path $PubspecPath
$ReleaseVersion = "$($Version.Major).$($Version.Minor).$($Version.Patch)"
$ReleaseFolderName = "Medialog_Planning_Type_Switcher_v$ReleaseVersion"
$OutputRoot = Join-Path $RepoRoot "out"
$ReleaseOutput = Join-Path $OutputRoot $ReleaseFolderName
$FlutterRelease = Join-Path $RepoRoot "build\windows\x64\runner\Release"

Write-Host ""
Write-Host "==> Release version: $ReleaseVersion" -ForegroundColor Cyan
Write-Host "==> Output: out\$ReleaseFolderName" -ForegroundColor Cyan

if (-not (Test-Path (Join-Path $RepoRoot "windows\runner\Runner.rc"))) {
    throw "Windows runner is missing. Run .\scripts\bootstrap_windows.ps1 first."
}

Write-Host ""
Write-Host "==> Resolve dependencies"
flutter pub get
if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed." }

Write-Host ""
Write-Host "==> Analyze"
flutter analyze
if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed." }

Write-Host ""
Write-Host "==> Build Windows release"
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "Flutter release build failed." }

if (-not (Test-Path $FlutterRelease)) {
    throw "Build reported success, but release directory was not found: $FlutterRelease"
}

$Executable = Join-Path $FlutterRelease "Medialog.PlanningTypeSwitcher.exe"
if (-not (Test-Path $Executable)) {
    $Executable = Get-ChildItem -LiteralPath $FlutterRelease -Filter "*.exe" -File |
        Select-Object -First 1 -ExpandProperty FullName
}
if (-not $Executable) {
    throw "Build output does not contain an executable."
}

Write-Host ""
Write-Host "==> Copy release files to out\$ReleaseFolderName"
if (Test-Path $ReleaseOutput) {
    Remove-Item -LiteralPath $ReleaseOutput -Recurse -Force
}
New-Item -ItemType Directory -Path $ReleaseOutput -Force | Out-Null
Copy-Item -Path (Join-Path $FlutterRelease "*") -Destination $ReleaseOutput -Recurse -Force
Copy-Item -LiteralPath $BridgeExecutable -Destination (Join-Path $ReleaseOutput "Medialog.SqlBridge.exe") -Force

if (-not (Get-ChildItem -LiteralPath $ReleaseOutput -File -Recurse | Where-Object { $_.Extension -eq ".exe" })) {
    throw "Release copy verification failed: no EXE found in $ReleaseOutput"
}

Write-Host ""
Write-Host "==> Build succeeded. Increment pubspec version and publish the version change."

$NextPatch = $Version.Patch + 1
$NextBuild = $Version.Build + 1
$NextVersion = "$($Version.Major).$($Version.Minor).$NextPatch"
$PubspecContent = Get-Content -LiteralPath $PubspecPath -Raw
$PubspecContent = [regex]::Replace(
    $PubspecContent,
    '(?m)^version:\s*\d+\.\d+\.\d+\+\d+\s*$',
    "version: $NextVersion+$NextBuild",
    1
)
Set-Content -LiteralPath $PubspecPath -Value $PubspecContent -Encoding utf8

git add -- pubspec.yaml
if ($LASTEXITCODE -ne 0) { throw "git add pubspec.yaml failed." }

git commit -m "chore: prepare version $NextVersion"
if ($LASTEXITCODE -ne 0) { throw "Git commit failed. Build is available, but version bump was not committed." }

git push
if ($LASTEXITCODE -ne 0) { throw "Git push failed. Build is available and version bump is committed locally, but was not pushed." }

Write-Host ""
Write-Host "Release build completed successfully." -ForegroundColor Green
Write-Host "Release directory: $ReleaseOutput"
Write-Host "Built version: $ReleaseVersion"
Write-Host "pubspec.yaml advanced to: $NextVersion+$NextBuild"
