# Downloads and extracts LibreOffice for Windows x64 into engines\LibreOfficePortable
# using an administrative MSI install (no administrator rights required).
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File scripts/install_libreoffice.ps1
#   powershell -ExecutionPolicy Bypass -File scripts/install_libreoffice.ps1 -Force
#
# The script is ASCII-only for Windows PowerShell 5.1 compatibility.

param(
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$version = '26.8.4'
$url = "https://download.documentfoundation.org/libreoffice/stable/$version/win/x86_64/LibreOffice_${version}_Win_x86-64.msi"
$expectedSha256 = 'ee44cbdb322e78eb730ccc4f6a3363443f71918b8ac7970dd3297a44da4588db'

$target = Join-Path $root 'engines\LibreOfficePortable'
$soffice = Join-Path $target 'program\soffice.exe'
$downloadDir = Join-Path $root 'engines\.download'
$msi = Join-Path $downloadDir "LibreOffice_${version}_Win_x86-64.msi"

if ((Test-Path $soffice) -and -not $Force) {
    Write-Host "LibreOffice already present: $soffice"
    exit 0
}

New-Item -ItemType Directory -Force -Path $downloadDir | Out-Null
$needDownload = -not (Test-Path $msi)
if (-not $needDownload) {
    $existingHash = (Get-FileHash -Path $msi -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($existingHash -ne $expectedSha256) {
        Write-Host "Cached MSI checksum mismatch; downloading again."
        Remove-Item -Force $msi
        $needDownload = $true
    }
}
if ($needDownload) {
    Write-Host "Downloading LibreOffice $version (about 360 MB)..."
    & curl.exe -L --fail --retry 3 --retry-delay 3 -o $msi $url
    if ($LASTEXITCODE -ne 0) {
        throw "LibreOffice download failed with exit code $LASTEXITCODE"
    }
}
$hash = (Get-FileHash -Path $msi -Algorithm SHA256).Hash.ToLowerInvariant()
if ($hash -ne $expectedSha256) {
    throw "LibreOffice MSI SHA-256 mismatch: $hash (expected $expectedSha256)"
}

$extract = Join-Path $root 'engines\lo_admin'
if (Test-Path $extract) { Remove-Item -Recurse -Force $extract }
New-Item -ItemType Directory -Force -Path $extract | Out-Null
Write-Host "Extracting LibreOffice into engines\LibreOfficePortable..."
$process = Start-Process -FilePath 'msiexec.exe' -ArgumentList '/a', "`"$msi`"", '/qn', "TARGETDIR=`"$extract`"" -PassThru -Wait
if ($process.ExitCode -ne 0) {
    throw "msiexec failed with exit code $($process.ExitCode)"
}
$extractedExe = Join-Path $extract 'program\soffice.exe'
if (-not (Test-Path $extractedExe)) {
    $found = Get-ChildItem -Path $extract -Recurse -Filter 'soffice.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $found) {
        throw "soffice.exe not found in extracted LibreOffice image"
    }
    $programDir = $found.Directory.FullName
    if ((Split-Path $programDir -Leaf) -eq 'program') {
        $srcRoot = Split-Path $programDir -Parent
        if (Test-Path $target) { Remove-Item -Recurse -Force $target }
        Move-Item -Path $srcRoot -Destination $target
    } else {
        throw "Unexpected LibreOffice layout: $programDir"
    }
} else {
    if (Test-Path $target) { Remove-Item -Recurse -Force $target }
    Move-Item -Path $extract -Destination $target
}
if (Test-Path $extract) { Remove-Item -Recurse -Force $extract -ErrorAction SilentlyContinue }

if (-not (Test-Path $soffice)) {
    throw "Installation failed: $soffice not found"
}
Write-Host "LibreOffice installed: $soffice"
exit 0
