<#
.SYNOPSIS
    OmniForge: автоматизированный загрузчик бинарных движков и ONNX/GGML-моделей (Windows x64).
.DESCRIPTION
    Развёртывает автономные утилиты (7-Zip CLI, MuPDF, QPDF, FFmpeg, ImageMagick, Pandoc, DjVuLibre,
    RapidOCR-json, whisper.cpp) в ./engines/ и модели (PP-OCRv4 ONNX, GGML Whisper) в ./models/.
    Строго без Python. Совместим с PowerShell 5.1 и PowerShell 7.
.PARAMETER Force
    Принудительно перезагрузить все компоненты, игнорируя существующие файлы.
.PARAMETER UpdateLock
    Обновить контрольные суммы SHA-256 и источники в scripts/engines.lock.json на основе загруженных файлов.
.PARAMETER SkipSmokeTest
    Пропустить финальный валидационный запуск утилит.
.PARAMETER Proxy
    Адрес HTTP/HTTPS прокси-сервера (например, http://127.0.0.1:7890).
.PARAMETER GitHubToken
    Токен GitHub API для обхода лимитов запросов (rate limits).
.PARAMETER WhisperModel
    Квантованная GGML-модель Whisper: base, small, medium или none. По умолчанию: small (ggml-small-q5_1.bin).
#>
[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$UpdateLock,
    [switch]$SkipSmokeTest,
    [string]$Proxy = "",
    [string]$GitHubToken = $env:GITHUB_TOKEN,
    [ValidateSet("base", "small", "medium", "none")][string]$WhisperModel = "small"
)

$ErrorActionPreference = 'Stop'

# Принудительная активация TLS 1.2 (и TLS 1.3, если поддерживается)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$RootDir    = Split-Path -Parent $PSScriptRoot
$EnginesDir = Join-Path $RootDir "engines"
$ModelsDir  = Join-Path $RootDir "models"
$TmpDir     = Join-Path $RootDir "temp_fetch"
$LockFile   = Join-Path $PSScriptRoot "engines.lock.json"

foreach ($dir in @($EnginesDir, $ModelsDir, $TmpDir)) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

# --- Логирование ---
function Write-Step([string]$msg) { Write-Host "`n[STEP] $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "  [OK] $msg" -ForegroundColor Green }
function Write-Warn2([string]$msg) { Write-Host "  [WARN] $msg" -ForegroundColor Yellow }
function Write-Err2([string]$msg)  { Write-Host "  [ERR] $msg" -ForegroundColor Red }

# --- Прокси ---
if (-not [string]::IsNullOrEmpty($Proxy)) {
    $proxyUri = New-Object System.Uri($Proxy)
    [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy($proxyUri, $true)
} elseif (-not [string]::IsNullOrEmpty($env:HTTPS_PROXY)) {
    $proxyUri = New-Object System.Uri($env:HTTPS_PROXY)
    [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy($proxyUri, $true)
}

# --- Сетевые функции ---
function Invoke-DownloadFile {
    param(
        [Parameter(Mandatory=$true)][string]$Url,
        [Parameter(Mandatory=$true)][string]$OutFile,
        [int]$MaxRetries = 3
    )
    $attempt = 0
    while ($attempt -lt $MaxRetries) {
        $attempt++
        try {
            Write-Host "    -> Загрузка ($attempt/$MaxRetries): $Url" -ForegroundColor DarkGray
            $webClient = New-Object System.Net.WebClient
            try {
                if (-not [string]::IsNullOrEmpty($GitHubToken) -and $Url -like "*api.github.com*") {
                    $webClient.Headers.Add("Authorization", "token $GitHubToken")
                }
                $webClient.Headers.Add("User-Agent", "OmniForge-Engine-Fetcher/1.0")
                $webClient.DownloadFile($Url, $OutFile)
            } finally {
                $webClient.Dispose()
            }
            return
        } catch {
            if ($attempt -ge $MaxRetries) {
                throw "Не удалось загрузить $Url после $MaxRetries попыток: $($_.Exception.Message)"
            }
            Start-Sleep -Seconds (2 * $attempt)
        }
    }
}

function Invoke-DownloadFirst {
    param(
        [Parameter(Mandatory=$true)][string[]]$Urls,
        [Parameter(Mandatory=$true)][string]$OutFile,
        [int]$MaxRetries = 2
    )
    $lastError = ""
    foreach ($u in $Urls) {
        if ([string]::IsNullOrEmpty($u)) { continue }
        try {
            Invoke-DownloadFile -Url $u -OutFile $OutFile -MaxRetries $MaxRetries
            return $u
        } catch {
            $lastError = $_.Exception.Message
            Write-Warn2 "Источник недоступен: $u"
        }
    }
    throw "Все источники недоступны. Последняя ошибка: $lastError"
}

function Get-GitHubReleaseAssets {
    param([Parameter(Mandatory=$true)][string]$Repo)
    $apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
    $headers = @{ "User-Agent" = "OmniForge-Engine-Fetcher/1.0" }
    if (-not [string]::IsNullOrEmpty($GitHubToken)) {
        $headers["Authorization"] = "token $GitHubToken"
    }
    try {
        $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -Method Get -TimeoutSec 40
        return $release.assets
    } catch {
        Write-Warn2 "GitHub API ($Repo) недоступен: $($_.Exception.Message)"
        return @()
    }
}

function Get-LatestGitHubAssetUrl {
    param(
        [Parameter(Mandatory=$true)][string]$Repo,
        [Parameter(Mandatory=$true)][string]$Pattern,
        [string]$FallbackUrl = ""
    )
    $assets = Get-GitHubReleaseAssets -Repo $Repo
    foreach ($a in @($assets)) {
        if ($a.name -match $Pattern) { return $a.browser_download_url }
    }
    if (-not [string]::IsNullOrEmpty($FallbackUrl)) {
        Write-Warn2 "Ассет по шаблону '$Pattern' не найден в $Repo — используется запасной URL"
        return $FallbackUrl
    }
    throw "Не найден ассет по шаблону '$Pattern' в релизах $Repo"
}

# --- Работа с Lock-файлом и SHA-256 ---
$script:LockData = @{}
if (Test-Path $LockFile) {
    try {
        $rawContent = Get-Content -Path $LockFile -Raw -Encoding UTF8
        $parsed = $rawContent | ConvertFrom-Json
        foreach ($prop in $parsed.PSObject.Properties) {
            $entry = @{}
            foreach ($inner in $prop.Value.PSObject.Properties) {
                $entry[$inner.Name] = [string]$inner.Value
            }
            $script:LockData[$prop.Name] = $entry
        }
    } catch {
        Write-Warn2 "Не удалось разобрать $LockFile — будет создан новый файл. $($_.Exception.Message)"
        $script:LockData = @{}
    }
}

function Get-LockSha {
    param([Parameter(Mandatory=$true)][string]$Key)
    if ($script:LockData.ContainsKey($Key)) {
        $entry = $script:LockData[$Key]
        if ($entry.ContainsKey("sha256")) {
            $value = [string]$entry["sha256"]
            if ($value -ne "" -and $value -ne "auto_update_on_first_run") {
                return $value.ToLowerInvariant()
            }
        }
    }
    return ""
}

function Set-LockEntry {
    param(
        [Parameter(Mandatory=$true)][string]$Key,
        [Parameter(Mandatory=$true)][string]$Sha256,
        [string]$SourceUrl = "",
        [string]$File = "",
        [long]$Size = 0
    )
    $now = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    $entry = @{ sha256 = $Sha256; updated_at = $now }
    if ($SourceUrl) { $entry["source_url"] = $SourceUrl }
    if ($File) { $entry["file"] = $File }
    if ($Size -gt 0) { $entry["size_bytes"] = $Size }
    $script:LockData[$Key] = $entry
}

function Test-OrUpdateSha256 {
    param(
        [Parameter(Mandatory=$true)][string]$Key,
        [Parameter(Mandatory=$true)][string]$FilePath,
        [string]$SourceUrl = "",
        [string]$File = ""
    )
    $hash = (Get-FileHash -Path $FilePath -Algorithm SHA256).Hash.ToLowerInvariant()
    $size = (Get-Item $FilePath).Length

    if ($UpdateLock) {
        Set-LockEntry -Key $Key -Sha256 $hash -SourceUrl $SourceUrl -File $File -Size $size
        Write-Ok "SHA-256 зафиксирован [$Key]: $hash"
        return $true
    }

    $expected = Get-LockSha -Key $Key
    if ($expected -ne "") {
        if ($hash -ne $expected) {
            Write-Err2 "КРИТИЧЕСКИЙ СБОЙ ЦЕЛОСТНОСТИ ДЛЯ $Key!"
            Write-Err2 "  Ожидалось: $expected"
            Write-Err2 "  Получено:  $hash"
            throw "Нарушение контрольной суммы SHA-256 для $Key"
        }
        Write-Ok "Целостность подтверждена [$Key]: $hash"
        return $true
    }

    Write-Warn2 "Пропуск проверки SHA-256: хэш не зафиксирован в lock-файле для [$Key]. Запустите с -UpdateLock."
    return $true
}

# --- Архивы ---
function Expand-ZipTo {
    param([string]$ZipPath, [string]$DestDir)
    if (Test-Path $DestDir) { Remove-Item -Path $DestDir -Recurse -Force }
    New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
    Expand-Archive -Path $ZipPath -DestinationPath $DestDir -Force
}

function Expand-SevenZip {
    param([string]$SevenZipExe, [string]$ArchivePath, [string]$DestDir)
    if (Test-Path $DestDir) { Remove-Item -Path $DestDir -Recurse -Force }
    New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
    & $SevenZipExe x $ArchivePath ("-o" + $DestDir) -y | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "7-Zip не смог распаковать $ArchivePath (exit $LASTEXITCODE)" }
}

function Find-FirstFile {
    param([string]$Dir, [string]$Filter)
    $found = Get-ChildItem -Path $Dir -Filter $Filter -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
    return $found
}

function Copy-DirectoryContents {
    param([string]$SourceDir, [string]$DestDir)
    foreach ($item in Get-ChildItem -Path $SourceDir -Force) {
        Copy-Item -Path $item.FullName -Destination $DestDir -Recurse -Force
    }
}

$script:Failures = @()
$script:Warnings = @()

# ==============================================================================
# 1. 7-Zip CLI (7z.exe + 7z.dll, 26.06) — нужен также для распаковки .7z
# ==============================================================================
Write-Step "1/12: 7-Zip CLI (7z.exe + 7z.dll)"
$sevenZipExe = Join-Path $EnginesDir "7z.exe"
$sevenZipDll = Join-Path $EnginesDir "7z.dll"
if ($Force -or (-not (Test-Path $sevenZipExe)) -or (-not (Test-Path $sevenZipDll))) {
    $sevenZipUrl = "https://www.7-zip.org/a/7z2606-x64.exe"
    $sevenZipFile = Join-Path $TmpDir "7z2606-x64.exe"
    Invoke-DownloadFile -Url $sevenZipUrl -OutFile $sevenZipFile
    Test-OrUpdateSha256 -Key "7zip_cli" -FilePath $sevenZipFile -SourceUrl $sevenZipUrl -File "7z.exe"
    # Установщик 7-Zip 26.06 — самораспаковывающийся 7z-архив; распаковываем
    # официальным минимальным standalone 7zr.exe (умеет только 7z).
    $sevenZrUrl = "https://www.7-zip.org/a/7zr.exe"
    $sevenZrFile = Join-Path $TmpDir "7zr.exe"
    Invoke-DownloadFile -Url $sevenZrUrl -OutFile $sevenZrFile
    Test-OrUpdateSha256 -Key "7zip_bootstrap" -FilePath $sevenZrFile -SourceUrl $sevenZrUrl -File "7zr.exe"
    $sevenZipDir = Join-Path $TmpDir "7zip"
    Expand-SevenZip -SevenZipExe $sevenZrFile -ArchivePath $sevenZipFile -DestDir $sevenZipDir
    $foundSevenZipExe = Find-FirstFile -Dir $sevenZipDir -Filter "7z.exe"
    $foundSevenZipDll = Find-FirstFile -Dir $sevenZipDir -Filter "7z.dll"
    if (-not $foundSevenZipExe -or -not $foundSevenZipDll) {
        throw "Не удалось обнаружить 7z.exe и 7z.dll в установщике 7-Zip."
    }
    Copy-Item $foundSevenZipExe.FullName -Destination $sevenZipExe -Force
    Copy-Item $foundSevenZipDll.FullName -Destination $sevenZipDll -Force
    Write-Ok "7z.exe и 7z.dll (7-Zip 26.06) установлены."
} else { Write-Ok "7z.exe и 7z.dll уже существуют." }

# ==============================================================================
# 2. MuPDF (mutool.exe)
# ==============================================================================
Write-Step "2/12: MuPDF CLI (mutool.exe)"
$mutoolExe = Join-Path $EnginesDir "mutool.exe"
if ($Force -or (-not (Test-Path $mutoolExe))) {
    $muUrls = @(
        "https://casper.mupdf.com/downloads/archive/mupdf-1.28.5-windows.zip",
        "https://mupdf.com/downloads/archive/mupdf-1.28.5-windows.zip"
    )
    $muZip = Join-Path $TmpDir "mupdf.zip"
    $muUrl = Invoke-DownloadFirst -Urls $muUrls -OutFile $muZip
    Test-OrUpdateSha256 -Key "mupdf" -FilePath $muZip -SourceUrl $muUrl -File "mutool.exe"
    $muDir = Join-Path $TmpDir "mupdf"
    Expand-ZipTo -ZipPath $muZip -DestDir $muDir
    $foundMutool = Find-FirstFile -Dir $muDir -Filter "mutool.exe"
    if ($foundMutool) {
        Copy-DirectoryContents -SourceDir $foundMutool.DirectoryName -DestDir $EnginesDir
        Write-Ok "mutool.exe установлен."
    } else { throw "Не удалось обнаружить mutool.exe в архиве." }
} else { Write-Ok "mutool.exe уже установлен." }

# ==============================================================================
# 3. QPDF (qpdf.exe + DLL)
# ==============================================================================
Write-Step "3/12: QPDF"
$qpdfExe = Join-Path $EnginesDir "qpdf.exe"
if ($Force -or (-not (Test-Path $qpdfExe))) {
    $qpdfUrl = Get-LatestGitHubAssetUrl -Repo "qpdf/qpdf" -Pattern "msvc64\.zip$" -FallbackUrl "https://github.com/qpdf/qpdf/releases/download/v12.4.4/qpdf-12.4.4-msvc64.zip"
    $qpdfZip = Join-Path $TmpDir "qpdf.zip"
    Invoke-DownloadFile -Url $qpdfUrl -OutFile $qpdfZip
    Test-OrUpdateSha256 -Key "qpdf" -FilePath $qpdfZip -SourceUrl $qpdfUrl -File "qpdf.zip"
    $qpdfDir = Join-Path $TmpDir "qpdf"
    Expand-ZipTo -ZipPath $qpdfZip -DestDir $qpdfDir
    $qpdfBinExe = Find-FirstFile -Dir $qpdfDir -Filter "qpdf.exe"
    if ($qpdfBinExe) {
        Copy-DirectoryContents -SourceDir $qpdfBinExe.DirectoryName -DestDir $EnginesDir
        Write-Ok "QPDF бинарники скопированы."
    } else { throw "Структура архива QPDF не распознана." }
} else { Write-Ok "qpdf.exe уже установлен." }

# ==============================================================================
# 4. FFmpeg / FFprobe
# ==============================================================================
Write-Step "4/12: FFmpeg & FFprobe"
$ffmpegExe = Join-Path $EnginesDir "ffmpeg.exe"
$ffprobeExe = Join-Path $EnginesDir "ffprobe.exe"
if ($Force -or (-not (Test-Path $ffmpegExe)) -or (-not (Test-Path $ffprobeExe))) {
    $ffmpegUrl = "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip"
    $ffmpegZip = Join-Path $TmpDir "ffmpeg.zip"
    Invoke-DownloadFile -Url $ffmpegUrl -OutFile $ffmpegZip
    Test-OrUpdateSha256 -Key "ffmpeg" -FilePath $ffmpegZip -SourceUrl $ffmpegUrl -File "ffmpeg.zip"
    $ffDir = Join-Path $TmpDir "ffmpeg"
    Expand-ZipTo -ZipPath $ffmpegZip -DestDir $ffDir
    $foundFfmpeg = Find-FirstFile -Dir $ffDir -Filter "ffmpeg.exe"
    $foundFfprobe = Find-FirstFile -Dir $ffDir -Filter "ffprobe.exe"
    if ($foundFfmpeg -and $foundFfprobe) {
        Copy-Item $foundFfmpeg.FullName -Destination $ffmpegExe -Force
        Copy-Item $foundFfprobe.FullName -Destination $ffprobeExe -Force
        Write-Ok "FFmpeg и FFprobe успешно установлены."
    } else { throw "Не удалось обнаружить бинарники FFmpeg." }
} else { Write-Ok "FFmpeg/FFprobe уже установлены." }

# ==============================================================================
# 5. ImageMagick Portable (.7z → 7z.exe)
# ==============================================================================
Write-Step "5/12: ImageMagick Portable (magick.exe)"
$magickExe = Join-Path $EnginesDir "magick.exe"
if ($Force -or (-not (Test-Path $magickExe))) {
    $imUrl = Get-LatestGitHubAssetUrl -Repo "ImageMagick/ImageMagick" -Pattern "portable-Q16-x64\.7z$" -FallbackUrl "https://github.com/ImageMagick/ImageMagick/releases/download/7.1.2-39/ImageMagick-7.1.2-39-portable-Q16-x64.7z"
    $imArchive = Join-Path $TmpDir "imagemagick.7z"
    Invoke-DownloadFile -Url $imUrl -OutFile $imArchive
    Test-OrUpdateSha256 -Key "imagemagick" -FilePath $imArchive -SourceUrl $imUrl -File "imagemagick.7z"
    $imDir = Join-Path $TmpDir "imagemagick"
    Expand-SevenZip -SevenZipExe $sevenZipExe -ArchivePath $imArchive -DestDir $imDir
    $imFound = Find-FirstFile -Dir $imDir -Filter "magick.exe"
    if ($imFound) {
        Copy-DirectoryContents -SourceDir $imFound.DirectoryName -DestDir $EnginesDir
        Write-Ok "ImageMagick развёрнут."
    } else { throw "magick.exe не обнаружен после распаковки." }
} else { Write-Ok "magick.exe уже установлен." }

# ==============================================================================
# 6. Pandoc
# ==============================================================================
Write-Step "6/12: Pandoc CLI"
$pandocExe = Join-Path $EnginesDir "pandoc.exe"
if ($Force -or (-not (Test-Path $pandocExe))) {
    $pandocUrl = Get-LatestGitHubAssetUrl -Repo "jgm/pandoc" -Pattern "windows-x86_64\.zip$" -FallbackUrl "https://github.com/jgm/pandoc/releases/download/3.15/pandoc-3.15-windows-x86_64.zip"
    $pandocZip = Join-Path $TmpDir "pandoc.zip"
    Invoke-DownloadFile -Url $pandocUrl -OutFile $pandocZip
    Test-OrUpdateSha256 -Key "pandoc" -FilePath $pandocZip -SourceUrl $pandocUrl -File "pandoc.zip"
    $pandocDir = Join-Path $TmpDir "pandoc"
    Expand-ZipTo -ZipPath $pandocZip -DestDir $pandocDir
    $pdFound = Find-FirstFile -Dir $pandocDir -Filter "pandoc.exe"
    if ($pdFound) {
        Copy-Item $pdFound.FullName -Destination $pandocExe -Force
        Write-Ok "pandoc.exe развёрнут."
    } else { throw "pandoc.exe не найден в архиве." }
} else { Write-Ok "pandoc.exe уже установлен." }

# ==============================================================================
# 7. DjVuLibre (ddjvu.exe)
# ==============================================================================
Write-Step "7/12: DjVuLibre (ddjvu.exe)"
$ddjvuExe = Join-Path $EnginesDir "ddjvu.exe"
if ($Force -or (-not (Test-Path $ddjvuExe))) {
    # SourceForge публикует DjVuLibre только как NSIS-установщик (zip 3.5.27 удалён — 404).
    # Тихая установка в temp-каталог с /D= не требует прав администратора; затем копируем exe + DLL.
    $djvuUrl = "https://sourceforge.net/projects/djvu/files/DjVuLibre_Windows/3.5.29%2B4.12/DjVuLibre-3.5.29_DjView-4.12_Setup.exe/download"
    $djvuSetup = Join-Path $TmpDir "djvulibre-setup.exe"
    try {
        Invoke-DownloadFile -Url $djvuUrl -OutFile $djvuSetup -MaxRetries 2
        Test-OrUpdateSha256 -Key "djvulibre" -FilePath $djvuSetup -SourceUrl $djvuUrl -File "djvulibre-setup.exe"
        $djvuDir = Join-Path $TmpDir "djvulibre"
        if (Test-Path $djvuDir) { Remove-Item -Path $djvuDir -Recurse -Force }
        New-Item -ItemType Directory -Path $djvuDir -Force | Out-Null
        $setupProc = Start-Process -FilePath $djvuSetup -ArgumentList @("/S", "/D=$djvuDir") -PassThru -Wait
        if ($setupProc.ExitCode -ne 0) { throw "Установщик DjVuLibre завершился с кодом $($setupProc.ExitCode)" }
        $djvuBin = Find-FirstFile -Dir $djvuDir -Filter "ddjvu.exe"
        if ($djvuBin) {
            Copy-Item $djvuBin.FullName -Destination $ddjvuExe -Force
            foreach ($dll in (Get-ChildItem -Path $djvuBin.DirectoryName -Filter "*.dll" -ErrorAction SilentlyContinue)) {
                Copy-Item $dll.FullName -Destination $EnginesDir -Force
            }
            Write-Ok "DjVuLibre (ddjvu.exe + DLL) успешно установлен."
        } else { throw "ddjvu.exe не найден после установки" }
    } catch {
        $script:Warnings += "DjVuLibre не установлен: $($_.Exception.Message)"
        Write-Warn2 "Не удалось автоматически установить DjVuLibre: $($_.Exception.Message)"
        Write-Warn2 "Поместите ddjvu.exe, libdjvulibre.dll и сопутствующие DLL вручную в папку engines/."
    }
} else { Write-Ok "ddjvu.exe уже установлен." }

# ==============================================================================
# 8. RapidOCR-json v1.1.0 (ONNX Runtime + C++ runner из Umi-OCR Rapid 2.1.5)
# ==============================================================================
Write-Step "8/12: RapidOCR-json v1.1.0 Native Runner & ONNX Runtime"
$rapidOcrExe = Join-Path $EnginesDir "RapidOCR-json.exe"
if ($Force -or (-not (Test-Path $rapidOcrExe))) {
    $rapidUrl = "https://github.com/hiroi-sora/Umi-OCR/releases/download/v2.1.5/Umi-OCR_Rapid_v2.1.5.7z.exe"
    $rapidArchive = Join-Path $TmpDir "Umi-OCR_Rapid_v2.1.5.7z.exe"
    Invoke-DownloadFile -Url $rapidUrl -OutFile $rapidArchive
    Test-OrUpdateSha256 -Key "rapidocr_json" -FilePath $rapidArchive -SourceUrl $rapidUrl -File "Umi-OCR_Rapid_v2.1.5.7z.exe"
    $rapidDir = Join-Path $TmpDir "rapidocr"
    Expand-SevenZip -SevenZipExe $sevenZipExe -ArchivePath $rapidArchive -DestDir $rapidDir
    $roFound = Find-FirstFile -Dir $rapidDir -Filter "RapidOCR-json.exe"
    if ($roFound) {
        $roHash = (Get-FileHash -Path $roFound.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        $expectedExeHash = "616bd43a4672ee9fcf4d1ca607d7d9ec413b45d489482064d97e00a7efa9d76e"
        if ($roHash -ne $expectedExeHash) {
            throw "Неожиданный SHA-256 RapidOCR-json.exe: $roHash (ожидалось $expectedExeHash)"
        }
        Copy-Item -Path $roFound.FullName -Destination $rapidOcrExe -Force
        Write-Ok "RapidOCR-json v1.1.0 установлен (SHA-256 616bd43a…)."
    } else { throw "RapidOCR-json.exe не найден в скачанном пакете Umi-OCR Rapid 2.1.5." }
} else { Write-Ok "RapidOCR-json уже установлен." }

# ==============================================================================
# 9. whisper.cpp CLI (whisper-cli.exe)
# ==============================================================================
Write-Step "9/12: whisper.cpp CLI (whisper-cli.exe)"
$whisperCliExe = Join-Path $EnginesDir "whisper-cli.exe"
if ($Force -or (-not (Test-Path $whisperCliExe))) {
    $whisperZipUrl = Get-LatestGitHubAssetUrl -Repo "ggml-org/whisper.cpp" -Pattern "^whisper-bin-x64\.zip$" -FallbackUrl "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip"
    $whisperZip = Join-Path $TmpDir "whisper-bin-x64.zip"
    Invoke-DownloadFile -Url $whisperZipUrl -OutFile $whisperZip
    Test-OrUpdateSha256 -Key "whisper_cpp_win64" -FilePath $whisperZip -SourceUrl $whisperZipUrl -File "whisper-bin-x64.zip"
    $whisperDir = Join-Path $TmpDir "whisper"
    Expand-ZipTo -ZipPath $whisperZip -DestDir $whisperDir
    $wcFound = Find-FirstFile -Dir $whisperDir -Filter "whisper-cli.exe"
    if (-not $wcFound) { $wcFound = Find-FirstFile -Dir $whisperDir -Filter "main.exe" }
    if ($wcFound) {
        Copy-Item $wcFound.FullName -Destination $whisperCliExe -Force
        foreach ($dll in (Get-ChildItem -Path $wcFound.DirectoryName -Filter "*.dll" -ErrorAction SilentlyContinue)) {
            Copy-Item $dll.FullName -Destination $EnginesDir -Force
        }
        Write-Ok "whisper-cli.exe развёрнут."
    } else { throw "whisper-cli.exe (или main.exe) не найден в скачанном архиве whisper.cpp." }
} else { Write-Ok "whisper-cli.exe уже установлен." }

# ==============================================================================
# 10. GGML-модель Whisper
# ==============================================================================
Write-Step "10/12: GGML-модель Whisper ($WhisperModel)"
$whisperModelsDir = Join-Path $ModelsDir "whisper"
if (-not (Test-Path $whisperModelsDir)) { New-Item -ItemType Directory -Path $whisperModelsDir -Force | Out-Null }

$whisperModelFiles = @{
    "base"   = @{ File = "ggml-base.bin";       Key = "model_whisper_base" }
    "small"  = @{ File = "ggml-small-q5_1.bin";  Key = "model_whisper_small_q5_1" }
    "medium" = @{ File = "ggml-medium-q5_0.bin"; Key = "model_whisper_medium_q5_0" }
}
if ($WhisperModel -eq "none") {
    Write-Ok "Загрузка модели Whisper пропущена (-WhisperModel none)."
} else {
    $sel = $whisperModelFiles[$WhisperModel]
    $wmFile = $sel.File
    $wmKey = $sel.Key
    $wmDest = Join-Path $whisperModelsDir $wmFile
    $wmUrls = @(
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$wmFile",
        "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/$wmFile"
    )
    try {
        if ($Force -or (-not (Test-Path $wmDest))) {
            $wmUrl = Invoke-DownloadFirst -Urls $wmUrls -OutFile $wmDest -MaxRetries 2
            Test-OrUpdateSha256 -Key $wmKey -FilePath $wmDest -SourceUrl $wmUrl -File "whisper/$wmFile"
            Write-Ok "Модель Whisper загружена: $wmFile"
        } else {
            Test-OrUpdateSha256 -Key $wmKey -FilePath $wmDest -SourceUrl $wmUrls[0] -File "whisper/$wmFile"
            Write-Ok "Модель Whisper актуальна: $wmFile"
        }
    } catch {
        $script:Warnings += "Модель Whisper ($wmFile) не загружена: $($_.Exception.Message)"
        Write-Warn2 "Модель Whisper не загружена: $($_.Exception.Message)"
    }
}

# ==============================================================================
# 11. ONNX-модели PP-OCRv4 и словари (best-effort: источники RapidOCR)
# ==============================================================================
Write-Step "11/12: ONNX-модели PP-OCRv4 и словари"
$modelSpecs = @(
    @{ Name = "ch_PP-OCRv4_det_infer.onnx";          Key = "model_ch_ppocr_v4_det";
       Urls = @(
         "https://huggingface.co/SWHL/RapidOCR/resolve/main/PP-OCRv4/ch_PP-OCRv4_det_infer.onnx",
         "https://huggingface.co/ph99/rapidocr-ppocrv4-mobile/resolve/main/ch_PP-OCRv4_det_infer.onnx",
         "https://hf-mirror.com/SWHL/RapidOCR/resolve/main/PP-OCRv4/ch_PP-OCRv4_det_infer.onnx"
       ) },
    @{ Name = "ch_ppocr_mobile_v2.0_cls_infer.onnx"; Key = "model_cls_v2";
       Urls = @(
         "https://huggingface.co/SWHL/RapidOCR/resolve/main/PP-OCRv1/ch_ppocr_mobile_v2.0_cls_infer.onnx",
         "https://hf-mirror.com/SWHL/RapidOCR/resolve/main/PP-OCRv1/ch_ppocr_mobile_v2.0_cls_infer.onnx"
       ) },
    @{ Name = "cyrillic_PP-OCRv3_rec_infer.onnx";    Key = "model_cyrillic_v3_rec";
       Urls = @(
         "https://huggingface.co/ml-resources/RapidOCR/resolve/main/onnx/PP-OCRv4/rec/cyrillic_PP-OCRv3_rec_mobile.onnx"
       ) },
    @{ Name = "en_PP-OCRv4_rec_infer.onnx";          Key = "model_en_v4_rec";
       Urls = @(
         "https://huggingface.co/ml-resources/RapidOCR/resolve/main/onnx/PP-OCRv4/rec/en_PP-OCRv4_rec_mobile.onnx"
       ) },
    @{ Name = "slanet_plus.onnx";                    Key = "model_slanet_plus";
       Urls = @(
         "https://huggingface.co/opticsWolf/slanet-plus-onnx/resolve/main/slanet-plus.onnx"
       ) },
    @{ Name = "cyrillic_dict.txt";                   Key = "dict_cyrillic";
       Urls = @(
         "https://huggingface.co/ml-resources/RapidOCR/resolve/main/paddle/PP-OCRv4/rec/cyrillic_PP-OCRv3_rec_mobile/cyrillic_dict.txt"
       ) },
    @{ Name = "en_dict.txt";                         Key = "dict_en";
       Urls = @(
         "https://huggingface.co/ml-resources/RapidOCR/resolve/main/paddle/PP-OCRv4/rec/en_PP-OCRv4_rec_mobile/en_dict.txt"
       ) },
    @{ Name = "ppocr_keys_v1.txt";                   Key = "dict_ppocr_keys";
       Urls = @(
         "https://huggingface.co/ph99/rapidocr-ppocrv4-mobile/resolve/main/ppocr_keys_v1.txt",
         "https://huggingface.co/ml-resources/RapidOCR/resolve/main/paddle/PP-OCRv4/rec/ch_PP-OCRv4_rec_mobile/ppocr_keys_v1.txt"
       ) }
)

foreach ($m in $modelSpecs) {
    $dest = Join-Path $ModelsDir $m.Name
    try {
        if ($Force -or (-not (Test-Path $dest))) {
            $mUrl = Invoke-DownloadFirst -Urls $m.Urls -OutFile $dest -MaxRetries 1
            Test-OrUpdateSha256 -Key $m.Key -FilePath $dest -SourceUrl $mUrl -File $m.Name
            Write-Ok "Модель/словарь сохранён: $($m.Name)"
        } else {
            Test-OrUpdateSha256 -Key $m.Key -FilePath $dest -SourceUrl $m.Urls[0] -File $m.Name
            Write-Ok "Модель/словарь актуален: $($m.Name)"
        }
    } catch {
        $script:Warnings += "Модель $($m.Name) не загружена: $($_.Exception.Message)"
        Write-Warn2 "Не удалось получить $($m.Name): $($_.Exception.Message)"
    }
}

# ==============================================================================
# 12. Проверка LibreOffice (soffice.exe)
# ==============================================================================
Write-Step "12/12: Проверка окружения LibreOffice"
$sofficePaths = @(
    "C:\Program Files\LibreOffice\program\soffice.exe",
    "C:\Program Files (x86)\LibreOffice\program\soffice.exe",
    (Join-Path $EnginesDir "libreoffice\program\soffice.exe")
)
$foundSoffice = $null
foreach ($sp in $sofficePaths) {
    if (Test-Path $sp) { $foundSoffice = $sp; break }
}
if ($foundSoffice) {
    Write-Ok "LibreOffice обнаружен: $foundSoffice"
} else {
    Write-Warn2 "LibreOffice не обнаружен в штатных директориях (опционально, нужен для офисных форматов этапа 5)."
    Write-Warn2 "Установите LibreOffice или распакуйте Portable-версию в ./engines/libreoffice/."
}

# Сохранение обновлённого Lock-файла
if ($UpdateLock) {
    $script:LockData | ConvertTo-Json -Depth 10 | Set-Content -Path $LockFile -Encoding UTF8
    Write-Ok "Реестр целостности сохранён: $LockFile"
}

# Очистка временных архивов
if (Test-Path $TmpDir) {
    Remove-Item -Path $TmpDir -Recurse -Force -ErrorAction SilentlyContinue
}

# Smoke-тестирование
if (-not $SkipSmokeTest) {
    Write-Step "Выполнение контрольных smoke-тестов бинарников"
    $smokeResults = @()
    $tests = @(
        @{ Name = "7-Zip CLI";   Path = $sevenZipExe;  Args = "i" },
        @{ Name = "MuPDF Tool";  Path = $mutoolExe;    Args = "-v" },
        @{ Name = "QPDF CLI";    Path = $qpdfExe;      Args = "--version" },
        @{ Name = "FFmpeg Core"; Path = $ffmpegExe;    Args = "-version" },
        @{ Name = "FFprobe";     Path = $ffprobeExe;   Args = "-version" },
        @{ Name = "ImageMagick"; Path = $magickExe;    Args = "--version" },
        @{ Name = "Pandoc";      Path = $pandocExe;    Args = "--version" },
        @{ Name = "RapidOCR-json"; Path = $rapidOcrExe; Args = "--version" },
        @{ Name = "Whisper CLI"; Path = $whisperCliExe; Args = "--help" }
    )
    if (Test-Path $ddjvuExe) { $tests += @{ Name = "DjVuLibre"; Path = $ddjvuExe; Args = "-v" } }

    $outFile = Join-Path $TmpDir "smoke_out.txt"
    $errFile = Join-Path $TmpDir "smoke_err.txt"
    New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

    foreach ($t in $tests) {
        $status = "FAIL"
        $sizeMb = 0
        if (Test-Path $t.Path) {
            $sizeMb = [math]::Round(((Get-Item $t.Path).Length / 1MB), 2)
            try {
                $proc = Start-Process -FilePath $t.Path -ArgumentList $t.Args -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
                $exited = $proc.WaitForExit(6000)
                if (-not $exited) {
                    try { $proc.Kill() } catch { Write-Verbose "Процесс уже завершён" }
                    $status = "TIMEOUT"
                } else {
                    if ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 1 -or $t.Name -eq "MuPDF Tool" -or $t.Name -eq "Whisper CLI") {
                        $status = "READY"
                    } else {
                        $status = "EXIT=$($proc.ExitCode)"
                    }
                }
            } catch {
                $status = "ERROR"
            }
        } else {
            $status = "MISSING"
        }
        $smokeResults += New-Object PSObject -Property @{
            "Компонент"   = $t.Name
            "Файл"        = Split-Path -Leaf $t.Path
            "Размер (МБ)" = $sizeMb
            "Статус"      = $status
        }
        if ($status -eq "MISSING" -and $t.Name -ne "DjVuLibre") {
            $script:Failures += "Не установлен обязательный движок: $($t.Name) ($($t.Path))"
        }
    }
    Remove-Item $outFile -Force -ErrorAction SilentlyContinue
    Remove-Item $errFile -Force -ErrorAction SilentlyContinue
    if (Test-Path $TmpDir) { Remove-Item -Path $TmpDir -Recurse -Force -ErrorAction SilentlyContinue }

    Write-Host "`nРезультаты валидации движков:" -ForegroundColor White
    $smokeResults | Format-Table -AutoSize
}

if ($script:Warnings.Count -gt 0) {
    Write-Host "`nПредупреждения ($($script:Warnings.Count)):" -ForegroundColor Yellow
    foreach ($w in $script:Warnings) { Write-Host "  - $w" -ForegroundColor Yellow }
}
if ($script:Failures.Count -gt 0) {
    Write-Host "`nОшибки ($($script:Failures.Count)):" -ForegroundColor Red
    foreach ($f in $script:Failures) { Write-Host "  - $f" -ForegroundColor Red }
    exit 1
}
Write-Ok "Развёртывание платформы OmniForge (Windows x64) завершено.`n"
exit 0
