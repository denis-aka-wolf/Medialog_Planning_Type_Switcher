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
$BridgeProject = Join-Path $RepoRoot "tools\sql_server_bridge\Medialog.SqlBridge.csproj"
$BridgePublish = Join-Path $RepoRoot "tools\sql_server_bridge\bin\Release\net10.0-windows\win-x64\publish"
$BridgeExecutable = Join-Path $BridgePublish "Medialog.SqlBridge.exe"

Write-Host ""
Write-Host "==> Release version: $ReleaseVersion" -ForegroundColor Cyan
Write-Host "==> Output: out\$ReleaseFolderName" -ForegroundColor Cyan

if (-not (Test-Path (Join-Path $RepoRoot "windows\runner\Runner.rc"))) {
    throw "Windows runner is missing. Run .\scripts\bootstrap_windows.ps1 first."
}
if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
    throw ".NET 10 SDK is required to publish the self-contained SQL Bridge."
}

Write-Host ""
Write-Host "==> Prepare and verify pinned FreeTDS runtime"
& (Join-Path $PSScriptRoot "prepare_freetds.ps1")

Write-Host ""
Write-Host "==> Publish SQL Bridge (self-contained win-x64)"
dotnet publish $BridgeProject -c Release -r win-x64 --self-contained true
if ($LASTEXITCODE -ne 0) { throw "SQL Bridge publish failed." }
if (-not (Test-Path $BridgeExecutable)) {
    throw "SQL Bridge publish reported success, but Medialog.SqlBridge.exe was not found."
}
# .NET single-file publish does not reliably preserve the native/ subdirectory
# for Content items. Stage the verified runtime payload explicitly so the
# resolver in FreeTdsConnection can load AppContext.BaseDirectory/native/sybdb.dll.
$NativeSource = Join-Path $RepoRoot "tools\sql_server_bridge\native"
$NativeDllSource = Join-Path $NativeSource "sybdb.dll"
if (-not (Test-Path -LiteralPath $NativeDllSource)) {
    throw "Prepared FreeTDS runtime is missing: $NativeDllSource"
}
$BridgeNative = Join-Path $BridgePublish "native"
if (Test-Path -LiteralPath $BridgeNative) {
    Remove-Item -LiteralPath $BridgeNative -Recurse -Force
}
New-Item -ItemType Directory -Path $BridgeNative -Force | Out-Null
Copy-Item -Path (Join-Path $NativeSource "*") -Destination $BridgeNative -Recurse -Force

if (-not (Test-Path (Join-Path $BridgeNative "sybdb.dll"))) {
    throw "Failed to stage native\sybdb.dll beside the SQL Bridge publish output."
}
foreach ($RequiredNativeFile in @(
    "FreeTDS-COPYING.LIB.txt",
    "OpenSSL-LICENSE.txt",
    "THIRD_PARTY_NOTICES.txt",
    "FreeTDS-source-patches\\bcp.c"
)) {
    if (-not (Test-Path (Join-Path $BridgeNative $RequiredNativeFile))) {
        throw "SQL Bridge publish did not stage required native file: $RequiredNativeFile"
    }
}
Write-Host "==> Load-test the bundled FreeTDS DB-Library"
$ProbeLine = '{"id":"build-probe","method":"verifyFreeTds","args":{}}'
$ProbeOutput = $ProbeLine | & $BridgeExecutable
if ($LASTEXITCODE -ne 0) { throw "SQL Bridge FreeTDS runtime probe process failed." }
$Probe = $ProbeOutput | ConvertFrom-Json
if ($Probe.ok -ne $true -or [string]::IsNullOrWhiteSpace($Probe.result.freeTdsVersion)) {
    throw "SQL Bridge could not load and initialize the bundled FreeTDS runtime. Output: $ProbeOutput"
}
Write-Host "FreeTDS loaded: $($Probe.result.freeTdsVersion)" -ForegroundColor Green

Write-Host ""
Write-Host "==> Resolve Flutter dependencies"
flutter pub get
if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed." }

Write-Host ""
Write-Host "==> Run tests"
flutter test
if ($LASTEXITCODE -ne 0) { throw "Flutter tests failed." }

Write-Host ""
Write-Host "==> Analyze"
flutter analyze
if ($LASTEXITCODE -ne 0) { throw "flutter analyze failed." }

Write-Host ""
Write-Host "==> Remove stale Windows CMake build directory"
$WindowsBuild = Join-Path $RepoRoot "build\windows"
if (Test-Path $WindowsBuild) {
    Remove-Item -LiteralPath $WindowsBuild -Recurse -Force
}

Write-Host ""
Write-Host "==> Build Windows release"
flutter build windows --release
if ($LASTEXITCODE -ne 0) { throw "Flutter release build failed." }

if (-not (Test-Path $FlutterRelease)) {
    throw "Build reported success, but release directory was not found: $FlutterRelease"
}

$MainExecutable = Join-Path $FlutterRelease "Medialog.PlanningTypeSwitcher.exe"
if (-not (Test-Path $MainExecutable)) {
    throw "Build output does not contain Medialog.PlanningTypeSwitcher.exe."
}

Write-Host ""
Write-Host "==> Assemble complete release in out\$ReleaseFolderName"
if (Test-Path $ReleaseOutput) {
    Remove-Item -LiteralPath $ReleaseOutput -Recurse -Force
}
New-Item -ItemType Directory -Path $ReleaseOutput -Force | Out-Null
Copy-Item -Path (Join-Path $FlutterRelease "*") -Destination $ReleaseOutput -Recurse -Force
Copy-Item -LiteralPath $BridgeExecutable -Destination (Join-Path $ReleaseOutput "Medialog.SqlBridge.exe") -Force
$BridgeNative = Join-Path $BridgePublish "native"
if (-not (Test-Path (Join-Path $BridgeNative "sybdb.dll"))) {
    throw "SQL Bridge publish output does not contain native\\sybdb.dll."
}
$ReleaseNative = Join-Path $ReleaseOutput "native"
New-Item -ItemType Directory -Path $ReleaseNative -Force | Out-Null
Copy-Item -Path (Join-Path $BridgeNative "*") -Destination $ReleaseNative -Recurse -Force

$ReleaseMain = Join-Path $ReleaseOutput "Medialog.PlanningTypeSwitcher.exe"
$ReleaseBridge = Join-Path $ReleaseOutput "Medialog.SqlBridge.exe"
if (-not (Test-Path $ReleaseMain)) {
    throw "Release verification failed: main application executable is missing."
}
if (-not (Test-Path $ReleaseBridge)) {
    throw "Release verification failed: SQL Bridge executable is missing."
}
if (-not (Test-Path (Join-Path $ReleaseNative "sybdb.dll"))) {
    throw "Release verification failed: FreeTDS sybdb.dll is missing."
}
foreach ($RequiredNativeFile in @(
    "FreeTDS-COPYING.LIB.txt",
    "OpenSSL-LICENSE.txt",
    "THIRD_PARTY_NOTICES.txt",
    "FreeTDS-source-patches\\bcp.c"
)) {
    if (-not (Test-Path (Join-Path $ReleaseNative $RequiredNativeFile))) {
        throw "Release verification failed: required native file is missing: $RequiredNativeFile"
    }
}
if ((Get-Item -LiteralPath $ReleaseMain).Length -le 0 -or
    (Get-Item -LiteralPath $ReleaseBridge).Length -le 0) {
    throw "Release verification failed: an executable is empty."
}

Write-Host ""
Write-Host "==> Build and artifact verification succeeded. Increment version."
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
