$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
$NativeDirectory = Join-Path $RepoRoot "tools\sql_server_bridge\native"
$DllPath = Join-Path $NativeDirectory "sybdb.dll"
$LicensePath = Join-Path $NativeDirectory "FreeTDS-COPYING.LIB.txt"
$DownloadDirectory = Join-Path $RepoRoot ".downloads\freetds"
New-Item -ItemType Directory -Force -Path $NativeDirectory, $DownloadDirectory | Out-Null

# Pinned Windows x64 DB-Library from the FreeTDS 1.5.16 build payload.
# Verify the Git object id, not merely the HTTPS transport.
$BinaryUrl = "https://raw.githubusercontent.com/Aksoyhlc/mssql_native/bf3c9389486a9322c0a95e2bad6c10a21612c1ab/windows/vendor/freetds/bin/sybdb.dll"
$ExpectedBlobSha = "63b53c9d1833b1c0bc1c57f3981e217852aa38e0"
$ArchiveUrl = "https://www.freetds.org/files/stable/freetds-1.5.16.tar.bz2"
$ExpectedArchiveSha = "bc4c8264e8656180eb53e7b08ffcdfca902ceab2dfc6b5c4ef4b2394a263ec42"
$ArchivePath = Join-Path $DownloadDirectory "freetds-1.5.16.tar.bz2"

function Get-GitBlobSha1 {
    param([byte[]]$Bytes)
    $Header = [Text.Encoding]::ASCII.GetBytes("blob $($Bytes.Length)$([char]0)")
    $Stream = New-Object IO.MemoryStream
    try {
        $Stream.Write($Header, 0, $Header.Length)
        $Stream.Write($Bytes, 0, $Bytes.Length)
        $Stream.Position = 0
        $Sha = [Security.Cryptography.SHA1]::Create()
        try {
            return ([BitConverter]::ToString($Sha.ComputeHash($Stream))).Replace("-", "").ToLowerInvariant()
        } finally {
            $Sha.Dispose()
        }
    } finally {
        $Stream.Dispose()
    }
}

$NeedDownload = $true
if (Test-Path $DllPath) {
    $ExistingBytes = [IO.File]::ReadAllBytes($DllPath)
    if ((Get-GitBlobSha1 $ExistingBytes) -eq $ExpectedBlobSha) {
        $NeedDownload = $false
    } else {
        Remove-Item -LiteralPath $DllPath -Force
    }
}

if ($NeedDownload) {
    Write-Host "==> Download pinned FreeTDS DB-Library"
    Invoke-WebRequest -UseBasicParsing -Uri $BinaryUrl -OutFile $DllPath
    $DownloadedBytes = [IO.File]::ReadAllBytes($DllPath)
    $ActualBlobSha = Get-GitBlobSha1 $DownloadedBytes
    if ($ActualBlobSha -ne $ExpectedBlobSha) {
        Remove-Item -LiteralPath $DllPath -Force
        throw "FreeTDS DB-Library integrity check failed. Expected $ExpectedBlobSha, got $ActualBlobSha."
    }
}

# Reject a wrong-architecture DLL before .NET publish succeeds.
$DllBytes = [IO.File]::ReadAllBytes($DllPath)
$PeOffset = [BitConverter]::ToInt32($DllBytes, 0x3c)
if ($PeOffset -lt 64 -or $PeOffset + 6 -gt $DllBytes.Length -or
    [BitConverter]::ToUInt16($DllBytes, $PeOffset + 4) -ne 0x8664) {
    throw "The pinned sybdb.dll is not a valid Windows x64 PE image."
}

if (-not (Test-Path $ArchivePath)) {
    Write-Host "==> Download corresponding FreeTDS 1.5.16 source archive"
    Invoke-WebRequest -UseBasicParsing -Uri $ArchiveUrl -OutFile $ArchivePath
}
$ArchiveSha = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($ArchiveSha -ne $ExpectedArchiveSha) {
    Write-Warning "Cached FreeTDS source archive failed its checksum. Downloading a fresh copy."
    Remove-Item -LiteralPath $ArchivePath -Force
    Invoke-WebRequest -UseBasicParsing -Uri $ArchiveUrl -OutFile $ArchivePath
    $ArchiveSha = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($ArchiveSha -ne $ExpectedArchiveSha) {
        Remove-Item -LiteralPath $ArchivePath -Force
        throw "FreeTDS source archive integrity check failed. Expected $ExpectedArchiveSha, got $ArchiveSha."
    }
}

if (-not (Test-Path $LicensePath)) {
    $Tar = Get-Command tar.exe -ErrorAction SilentlyContinue
    if (-not $Tar) { throw "Windows tar.exe is required to extract the FreeTDS license text." }
    & $Tar.Source -xOf $ArchivePath "freetds-1.5.16/COPYING.LIB" | Set-Content -LiteralPath $LicensePath -Encoding utf8
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $LicensePath) -or
        (Get-Item -LiteralPath $LicensePath).Length -lt 1000) {
        throw "Could not extract the FreeTDS LGPL license from its verified source archive."
    }
}

Write-Host "FreeTDS payload verified: $DllPath" -ForegroundColor Green
Write-Host "Corresponding source archive SHA-256: $ArchiveSha"
