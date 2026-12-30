<#
.SYNOPSIS
    OmniForge: packs local engines/models into self-hosted component archives
    (neutral names, hosted in our repository release `deps-latest`).
.DESCRIPTION
    Creates build/deps/of-dep-<id>.zip with `engines/...` and `models/...`
    entries and build/deps/dependencies.json manifest (format 1) consumed by
    the in-app dependency installer. No Python.
.PARAMETER OutputDir
    Output directory (default: <repo>/build/deps).
.PARAMETER ManifestOnly
    Rebuild only dependencies.json from existing zip files.
#>
[CmdletBinding()]
param(
    [string]$OutputDir = "",
    [switch]$ManifestOnly
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$RootDir = Split-Path -Parent $PSScriptRoot
$EnginesDir = Join-Path $RootDir 'engines'
$ModelsDir = Join-Path $RootDir 'models'
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $RootDir 'build\deps'
}
$OutputDir = [System.IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$StageRoot = Join-Path $OutputDir 'stage'
$ReleaseUrlBase = 'https://github.com/thodstein/omniforge/releases/download/deps-latest'

function Copy-FileIfExists {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$DestinationDirectory
    )
    if (-not (Test-Path -LiteralPath $Source)) {
        Write-Warning "Missing file: $Source"
        return
    }
    New-Item -ItemType Directory -Path $DestinationDirectory -Force | Out-Null
    Copy-Item -LiteralPath $Source -Destination $DestinationDirectory -Force
}

function Copy-MatchingFiles {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDirectory,
        [Parameter(Mandatory = $true)][string]$Pattern,
        [Parameter(Mandatory = $true)][string]$DestinationDirectory
    )
    if (-not (Test-Path -LiteralPath $SourceDirectory)) { return }
    Get-ChildItem -LiteralPath $SourceDirectory -File -Filter $Pattern | ForEach-Object {
        Copy-FileIfExists -Source $_.FullName -DestinationDirectory $DestinationDirectory
    }
}

function New-DependencyArchive {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][scriptblock]$Populate
    )
    $stage = Join-Path $StageRoot $Id
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    $enginesStage = Join-Path $stage 'engines'
    $modelsStage = Join-Path $stage 'models'
    New-Item -ItemType Directory -Path $enginesStage -Force | Out-Null
    New-Item -ItemType Directory -Path $modelsStage -Force | Out-Null
    & $Populate $enginesStage $modelsStage
    $zipName = "of-dep-$Id.zip"
    $zipPath = Join-Path $OutputDir $zipName
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $stage,
        $zipPath,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $false
    )
    Remove-Item -LiteralPath $stage -Recurse -Force
    return @{ Id = $Id; FileName = $zipName; Path = $zipPath }
}

$created = @()

if (-not $ManifestOnly) {
    if (Test-Path -LiteralPath $StageRoot) { Remove-Item -LiteralPath $StageRoot -Recurse -Force }
    New-Item -ItemType Directory -Path $StageRoot -Force | Out-Null

    $created += New-DependencyArchive -Id 'archive' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir '7z.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir '7z.dll') $e
    }

    $created += New-DependencyArchive -Id 'pdf' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'mutool.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'qpdf.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'qpdf30.dll') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'fix-qdf.exe') $e
        Copy-MatchingFiles $EnginesDir 'msvcp140*.dll' $e
        Copy-MatchingFiles $EnginesDir 'vcruntime140*.dll' $e
    }

    $created += New-DependencyArchive -Id 'graphics' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'magick.exe') $e
        foreach ($pattern in @('concrt140.dll','msvcp140*.dll','vcruntime140*.dll')) {
            Copy-MatchingFiles $EnginesDir $pattern $e
        }
        foreach ($name in @('colors.xml','configure.xml','delegates.xml','english.xml','locale.xml','log.xml','mime.xml','policy.xml','thresholds.xml','type-ghostscript.xml','type.xml')) {
            Copy-FileIfExists (Join-Path $EnginesDir $name) $e
        }
        Copy-FileIfExists (Join-Path $EnginesDir 'sRGB.icc') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'COPYING.txt') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'NOTICE.txt') $e
    }

    $created += New-DependencyArchive -Id 'media' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'ffmpeg.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'ffprobe.exe') $e
    }

    $created += New-DependencyArchive -Id 'documents' -Populate {
        param($e, $m)
        $lo = Join-Path $EnginesDir 'LibreOfficePortable'
        if (-not (Test-Path -LiteralPath $lo)) {
            throw "LibreOfficePortable not found at $lo. Run scripts/install_libreoffice.ps1 first."
        }
        $loStage = Join-Path $e 'LibreOfficePortable'
        Copy-Item -LiteralPath $lo -Destination $loStage -Recurse -Force
    }

    $created += New-DependencyArchive -Id 'markup' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'pandoc.exe') $e
    }

    $created += New-DependencyArchive -Id 'djvu' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'ddjvu.exe') $e
        foreach ($name in @('libdjvulibre.dll','libjpeg.dll','libtiff.dll','libz.dll','msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')) {
            Copy-FileIfExists (Join-Path $EnginesDir $name) $e
        }
        Copy-MatchingFiles $EnginesDir 'msvcp140*.dll' $e
        Copy-MatchingFiles $EnginesDir 'vcruntime140*.dll' $e
    }

    $created += New-DependencyArchive -Id 'ocr' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'RapidOCR-json.exe') $e
        Copy-MatchingFiles $EnginesDir 'onnxruntime*.dll' $e
        foreach ($name in @('ch_PP-OCRv4_det_infer.onnx','ch_ppocr_mobile_v2.0_cls_infer.onnx','cyrillic_PP-OCRv3_rec_infer.onnx','en_PP-OCRv4_rec_infer.onnx','cyrillic_dict.txt','en_dict.txt','ppocr_keys_v1.txt','slanet_plus.onnx')) {
            Copy-FileIfExists (Join-Path $ModelsDir $name) $m
        }
    }

    $created += New-DependencyArchive -Id 'speech' -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'whisper-cli.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'whisper.dll') $e
        Copy-MatchingFiles $EnginesDir 'ggml*.dll' $e
        Copy-FileIfExists (Join-Path $EnginesDir 'llama.dll') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'parakeet.dll') $e
        $whisperModels = Join-Path $m 'whisper'
        Copy-FileIfExists (Join-Path $ModelsDir 'whisper\ggml-small-q5_1.bin') $whisperModels
    }

    if (Test-Path -LiteralPath $StageRoot) { Remove-Item -LiteralPath $StageRoot -Recurse -Force }
}

$packages = @()
foreach ($id in @('archive','pdf','graphics','media','documents','markup','djvu','ocr','speech')) {
    $zipName = "of-dep-$id.zip"
    $zipPath = Join-Path $OutputDir $zipName
    if (-not (Test-Path -LiteralPath $zipPath)) {
        Write-Warning "Archive not found for package '$id': $zipPath"
        continue
    }
    $file = Get-Item -LiteralPath $zipPath
    $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $url = "$ReleaseUrlBase/$zipName"
    $packages += [ordered]@{
        id = $id
        version = '1.0.0'
        file_name = $zipName
        size = $file.Length
        sha256 = $hash
        url = $url
        urls = @($url)
        notes = 'OmniForge component package (neutral name)'
    }
}

$manifest = [ordered]@{
    format = 1
    release_tag = 'deps-latest'
    updated_at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    packages = $packages
}
$manifestPath = Join-Path $OutputDir 'dependencies.json'
$json = $manifest | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($manifestPath, $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "Packed $($packages.Count) dependency archives into $OutputDir"
Write-Host "Manifest: $manifestPath"
