# OmniForge helper: runs `flutter pub get` on Windows machines where Developer Mode
# (symlink privilege) is not available. Flutter's plugin injection insists on creating
# directory symlinks under windows/flutter/ephemeral/.plugin_symlinks, which fails with
# ERROR_PRIVILEGE_NOT_HELD (1314) without Developer Mode.
#
# Workaround: temporarily hide the windows/ folder from `flutter pub get`, then restore it
# and create directory junctions (mklink /J, no admin rights required) for every Windows
# plugin listed in .flutter-plugins-dependencies. Flutter treats junctions as links and
# reuses them (createPluginSymlinks(force: false)) during builds.
#
# Usage: powershell -ExecutionPolicy Bypass -File scripts/flutter_pub_get.ps1 [flutter pub get args]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$FlutterArgs
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    $windowsDir = Join-Path $root 'windows'
    $hiddenDir = Join-Path $root 'windows.__off'
    $moved = $false
    if ((Test-Path $windowsDir) -and (-not (Test-Path $hiddenDir))) {
        Move-Item -Path $windowsDir -Destination $hiddenDir
        $moved = $true
    }
    try {
        $argsList = @('pub', 'get') + $FlutterArgs
        Write-Host ("[flutter_pub_get] flutter " + ($argsList -join ' '))
        & flutter @argsList
        $code = $LASTEXITCODE
    } finally {
        if ($moved) {
            if (Test-Path $hiddenDir) { Move-Item -Path $hiddenDir -Destination $windowsDir }
        }
    }
    if ($code -ne 0) { exit $code }

    $depFile = Join-Path $root '.flutter-plugins-dependencies'
    if (-not (Test-Path $depFile)) {
        Write-Host '[flutter_pub_get] no .flutter-plugins-dependencies - skipping junctions'
        exit 0
    }
    $deps = Get-Content -Path $depFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $winPlugins = @($deps.plugins.windows)
    $linksDir = Join-Path $root 'windows\flutter\ephemeral\.plugin_symlinks'
    if (-not (Test-Path $linksDir)) { New-Item -ItemType Directory -Path $linksDir -Force | Out-Null }

    # Remove stale links / plain directories that are not junctions pointing to the right target.
    $expected = @{}
    foreach ($p in $winPlugins) {
        if ($null -eq $p) { continue }
        $expected[[string]$p.name] = [string]$p.path
    }
    foreach ($entry in Get-ChildItem -Path $linksDir -Force -ErrorAction SilentlyContinue) {
        if (-not $expected.ContainsKey($entry.Name)) {
            cmd /c rmdir "`"$($entry.FullName)`"" 2>$null | Out-Null
        }
    }
    $created = 0
    $replaced = 0
    foreach ($name in $expected.Keys) {
        $link = Join-Path $linksDir $name
        $target = $expected[$name]
        if (Test-Path $link) {
            # Ссылка уже есть: проверяем, что она указывает на актуальный путь пакета.
            $existing = $null
            try { $existing = [string](Get-Item -LiteralPath $link -Force).Target } catch { $existing = $null }
            if ($existing) {
                $existingNorm = $existing.TrimEnd('\')
                $targetNorm = $target.TrimEnd('\')
                if ($existingNorm.Equals($targetNorm, [StringComparison]::OrdinalIgnoreCase)) {
                    continue
                }
            }
            cmd /c rmdir "`"$link`"" 2>$null | Out-Null
            $replaced++
        }
        cmd /c mklink /J "`"$link`"" "`"$target`"" | Out-Null
        if ($LASTEXITCODE -eq 0) { $created++ }
    }
    Write-Host ("[flutter_pub_get] windows plugin junctions: {0} total, {1} created, {2} replaced" -f $expected.Count, $created, $replaced)
} finally {
    Pop-Location
}
