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

function Copy-RuntimeDll {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$DestinationDirectory
    )
    $candidate = Join-Path $EnginesDir $Name
    if (-not (Test-Path -LiteralPath $candidate)) {
        $candidate = Join-Path $env:SystemRoot "System32\$Name"
    }
    if (-not (Test-Path -LiteralPath $candidate)) {
        throw "Required runtime DLL not found: $Name"
    }
    New-Item -ItemType Directory -Path $DestinationDirectory -Force | Out-Null
    Copy-Item -LiteralPath $candidate -Destination $DestinationDirectory -Force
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
        [Parameter(Mandatory = $true)][scriptblock]$Populate,
        [string[]]$Required = @()
    )
    $stage = Join-Path $StageRoot $Id
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    $enginesStage = Join-Path $stage 'engines'
    $modelsStage = Join-Path $stage 'models'
    New-Item -ItemType Directory -Path $enginesStage -Force | Out-Null
    New-Item -ItemType Directory -Path $modelsStage -Force | Out-Null
    & $Populate $enginesStage $modelsStage
    foreach ($rel in $Required) {
        $full = Join-Path $stage ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $full)) {
            throw "Package '$Id' is missing required file: $rel"
        }
    }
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

    $created += New-DependencyArchive -Id 'archive' -Required @('engines/7z.exe', 'engines/7z.dll') -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir '7z.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir '7z.dll') $e
    }

    $created += New-DependencyArchive -Id 'pdf' -Required @('engines/mutool.exe', 'engines/qpdf.exe') -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'mutool.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'qpdf.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'qpdf30.dll') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'fix-qdf.exe') $e
        foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
            Copy-RuntimeDll $dll $e
        }
    }

    $created += New-DependencyArchive -Id 'graphics' -Required @('engines/magick.exe', 'engines/configure.xml') -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'magick.exe') $e
        foreach ($pattern in @('concrt140.dll','msvcp140*.dll','vcruntime140*.dll')) {
            Copy-MatchingFiles $EnginesDir $pattern $e
        }
        Copy-RuntimeDll 'vcomp140.dll' $e
        foreach ($name in @('colors.xml','configure.xml','delegates.xml','english.xml','locale.xml','log.xml','mime.xml','policy.xml','thresholds.xml','type-ghostscript.xml','type.xml')) {
            Copy-FileIfExists (Join-Path $EnginesDir $name) $e
        }
        Copy-FileIfExists (Join-Path $EnginesDir 'sRGB.icc') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'COPYING.txt') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'NOTICE.txt') $e
    }

    $created += New-DependencyArchive -Id 'media' -Required @('engines/ffmpeg.exe', 'engines/ffprobe.exe') -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'ffmpeg.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'ffprobe.exe') $e
    }

    $created += New-DependencyArchive -Id 'documents' -Required @('engines/LibreOfficePortable/program/soffice.com') -Populate {
        param($e, $m)
        $lo = Join-Path $EnginesDir 'LibreOfficePortable'
        if (-not (Test-Path -LiteralPath $lo)) {
            throw "LibreOfficePortable not found at $lo. Run scripts/install_libreoffice.ps1 first."
        }
        $loStage = Join-Path $e 'LibreOfficePortable'
        Copy-Item -LiteralPath $lo -Destination $loStage -Recurse -Force
    }

    $created += New-DependencyArchive -Id 'markup' -Required @('engines/pandoc.exe') -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'pandoc.exe') $e
    }

    $created += New-DependencyArchive -Id 'djvu' -Required @('engines/ddjvu.exe') -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'ddjvu.exe') $e
        foreach ($name in @('libdjvulibre.dll','libjpeg.dll','libtiff.dll','libz.dll')) {
            Copy-FileIfExists (Join-Path $EnginesDir $name) $e
        }
        foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
            Copy-RuntimeDll $dll $e
        }
    }

    $created += New-DependencyArchive -Id 'ocr' -Required @(
        'engines/RapidOCR-json.exe',
        'models/ch_PP-OCRv4_det_infer.onnx',
        'models/ch_ppocr_mobile_v2.0_cls_infer.onnx',
        'models/cyrillic_PP-OCRv3_rec_infer.onnx',
        'models/en_PP-OCRv4_rec_infer.onnx',
        'models/cyrillic_dict.txt',
        'models/en_dict.txt'
    ) -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'RapidOCR-json.exe') $e
        Copy-MatchingFiles $EnginesDir 'onnxruntime*.dll' $e
        foreach ($name in @('ch_PP-OCRv4_det_infer.onnx','ch_ppocr_mobile_v2.0_cls_infer.onnx','cyrillic_PP-OCRv3_rec_infer.onnx','en_PP-OCRv4_rec_infer.onnx','cyrillic_dict.txt','en_dict.txt','ppocr_keys_v1.txt','slanet_plus.onnx')) {
            Copy-FileIfExists (Join-Path $ModelsDir $name) $m
        }
    }

    $created += New-DependencyArchive -Id 'speech' -Required @('engines/whisper-cli.exe', 'models/whisper/ggml-small-q5_1.bin') -Populate {
        param($e, $m)
        Copy-FileIfExists (Join-Path $EnginesDir 'whisper-cli.exe') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'whisper.dll') $e
        Copy-MatchingFiles $EnginesDir 'ggml*.dll' $e
        Copy-FileIfExists (Join-Path $EnginesDir 'llama.dll') $e
        Copy-FileIfExists (Join-Path $EnginesDir 'parakeet.dll') $e
        foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
            Copy-RuntimeDll $dll $e
        }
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
