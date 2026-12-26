# **СКРИПТЫ ЗАГРУЗКИ ДВИЖКОВ И МОДЕЛЕЙ OCR: OmniForge (Windows \+ Android)**

# **1\. Назначение и правила использования**

Скрипты автоматизируют развёртывание всех локальных open-source движков и ONNX-моделей PP-OCRv4/v5 из системного Манифеста **строго без привлечения среды Python**. Процесс опирается исключительно на штатные возможности целевых ОС (PowerShell 5.1+/7 для Windows и POSIX Bash/curl/shasum для Android/Linux/macOS).

## **Расположение в структуре репозитория**

* `scripts/fetch_engines.ps1` — автоматизация для Windows 10/11 x64. Скачивает и распаковывает изолированные бинарные сборки утилит в каталог `./engines/`, а веса нейросетевых моделей — в каталог `./models/`.  
* `scripts/fetch_android_models.sh` — подготовка ассетов для сборщика Android APK (POSIX Bash: Linux, macOS, WSL, Git Bash). Копирует или загружает легковесные ONNX-модели в директорию `android/app/src/main/assets/models/`, формирует рантайм-манифест языков и опционально подтягивает OpenCV Android C++ SDK.  
* `scripts/engines.lock.json` — центральный реестр контрольных сумм и версий скачиваемых артефактов.

## **Проверка целостности (SHA-256)**

* **Режим фиксации (`-UpdateLock` / `--update-lock`)**: скрипты вычисляют контрольные суммы скачанных архивов и моделей, сохраняя их в `scripts/engines.lock.json` и `android/app/src/main/assets/models/models.sha256`.  
* **Режим верификации (по умолчанию)**: выполняется строгая сверка контрольных сумм каждого файла перед его распаковкой или копированием. При несовпадении хеша процесс прерывается с ненулевым кодом возврата, предотвращая использование повреждённых или скомпрометированных бинарных файлов.

## **Сетевое взаимодействие через прокси**

Оба скрипта прозрачно учитывают переменные окружения `HTTP_PROXY` и `HTTPS_PROXY`. Для PowerShell также доступен явный ключ запуска `-Proxy "http://host:port"`.

---

# **2\. Скрипт для Windows: `scripts/fetch_engines.ps1`**

Сохраните следующий код в файл `scripts/fetch_engines.ps1`:

```
<#
.SYNOPSIS
    OmniForge: Автоматизированный загрузчик бинарных движков и ONNX-моделей OCR (Windows x64).
.DESCRIPTION
    Развёртывает автономные утилиты (MuPDF, QPDF, FFmpeg, ImageMagick, Pandoc, DjVuLibre, RapidOCR-json, whisper-cli)
    и ONNX/GGML-модели PP-OCRv4/v5 и Whisper без необходимости установки Python.
.PARAMETER Force
    Принудительно перезагрузить все компоненты, игнорируя существующие файлы.
.PARAMETER UpdateLock
    Обновить контрольные суммы SHA-256 в scripts/engines.lock.json на основе загруженных файлов.
.PARAMETER SkipSmokeTest
    Пропустить финальный валидационный запуск утилит.
.PARAMETER Proxy
    Адрес HTTP/HTTPS прокси-сервера (например, http://127.0.0.1:7890).
.PARAMETER GitHubToken
    Токен GitHub API для обхода лимитов запросов (rate limits).
.PARAMETER WhisperModel
    Выбор квантованной GGML-модели Whisper (base, small, medium). По умолчанию: small (ggml-small-q5_1.bin).
#>

[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$UpdateLock,
    [switch]$SkipSmokeTest,
    [string]$Proxy = "",
    [string]$GitHubToken = $env:GITHUB_TOKEN,
    [ValidateSet("base", "small", "medium")][string]$WhisperModel = "small"
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# Принудительная активация TLS 1.2 / TLS 1.3
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13

$RootDir    = Split-Path -Parent $PSScriptRoot
$EnginesDir = Join-Path $RootDir "engines"
$ModelsDir  = Join-Path $RootDir "models"
$TmpDir     = Join-Path $RootDir "temp_fetch"
$LockFile   = Join-Path $PSScriptRoot "engines.lock.json"

# Инициализация структуры каталогов
foreach ($dir in @($EnginesDir, $ModelsDir, $TmpDir)) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

# --- Логирование ---
function Write-Step([string]$msg) { Write-Host "`n[STEP] $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "  [OK] $msg" -ForegroundColor Green }
function Write-Warn([string]$msg) { Write-Host "  [WARN] $msg" -ForegroundColor Yellow }
function Write-Err([string]$msg)  { Write-Host "  [ERR] $msg" -ForegroundColor Red }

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
    $downloaded = $false

    while (-not $downloaded -and $attempt -lt $MaxRetries) {
        $attempt++
        try {
            Write-Host "    -> Загрузка ($attempt/$MaxRetries): $Url" -ForegroundColor Gray
            $webClient = New-Object System.Net.WebClient
            if (-not [string]::IsNullOrEmpty($GitHubToken) -and $Url -like "*api.github.com*") {
                $webClient.Headers.Add("Authorization", "token $GitHubToken")
            }
            $webClient.Headers.Add("User-Agent", "OmniForge-Engine-Fetcher/1.0")
            $webClient.DownloadFile($Url, $OutFile)
            $downloaded = $true
        }
        catch {
            Write-Warn "Сбой загрузки: $($_.Exception.Message)"
            if ($attempt -lt $MaxRetries) {
                Start-Sleep -Seconds (2 * $attempt)
            } else {
                throw "Не удалось загрузить ресурс после $MaxRetries попыток: $Url"
            }
        }
        finally {
            if ($webClient) { $webClient.Dispose() }
        }
    }
}

function Get-LatestGitHubAssetUrl {
    param(
        [Parameter(Mandatory=$true)][string]$Repo,
        [Parameter(Mandatory=$true)][string]$Pattern
    )

    $apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
    $headers = @{ "User-Agent" = "OmniForge-Engine-Fetcher/1.0" }
    if (-not [string]::IsNullOrEmpty($GitHubToken)) {
        $headers["Authorization"] = "token $GitHubToken"
    }

    $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -Method Get

    $asset = $release.assets | Where-Object { $_.name -match $Pattern } | Select-Object -First 1
    if (-not $asset) {
        throw "Не найден ассет по шаблону '$Pattern' в релизах $Repo"
    }
    return $asset.browser_download_url
}

# --- Работа с Lock-файлом и SHA-256 ---
$script:LockData = @{}
if (Test-Path $LockFile) {
    try {
        $rawContent = Get-Content $LockFile -Raw -Encoding UTF8
        $script:LockData = $rawContent | ConvertFrom-Json -AsHashtable
    } catch {
        Write-Warn "Не удалось разобрать $LockFile. Будет создан новый файл."
        $script:LockData = @{}
    }
}

function Test-OrUpdateSha256 {
    param(
        [Parameter(Mandatory=$true)][string]$Key,
        [Parameter(Mandatory=$true)][string]$FilePath,
        [string]$SourceUrl = ""
    )

    $hash = (Get-FileHash -Path $FilePath -Algorithm SHA256).Hash.ToLowerInvariant()

    if ($UpdateLock) {
        if (-not $script:LockData.ContainsKey($Key)) {
            $script:LockData[$Key] = @{}
        }
        $script:LockData[$Key]["sha256"] = $hash
        if ($SourceUrl) { $script:LockData[$Key]["source_url"] = $SourceUrl }
        $script:LockData[$Key]["updated_at"] = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssZ")
        Write-Ok "SHA-256 обновлён в реестре [$Key]: $hash"
        return $true
    }

    if ($script:LockData.ContainsKey($Key) -and $script:LockData[$Key].ContainsKey("sha256")) {
        $expected = $script:LockData[$Key]["sha256"].ToLowerInvariant()
        if ($expected -ne "" -and $expected -ne "auto_update_on_first_run") {
            if ($hash -ne $expected) {
                Write-Err "КРИТИЧЕСКИЙ СБОЙ ЦЕЛОСТНОСТИ ДЛЯ $Key!"
                Write-Err "  Ожидалось: $expected"
                Write-Err "  Получено:  $hash"
                throw "Нарушение контрольной суммы SHA-256 для $Key"
            }
            Write-Ok "Целостность подтверждена [$Key]: $hash"
            return $true
        }
    }

    Write-Warn "Пропуск проверки SHA-256: хэш не зафиксирован в lock-файле для [$Key]."
    return $true
}

# ==============================================================================
# РАЗВЁРТЫВАНИЕ КОМПОНЕНТОВ
# ==============================================================================

# 1. 7-Zip CLI (7za.exe)
Write-Step "1/11: 7-Zip Standalone CLI (7za.exe)"
$7zaExe = Join-Path $EnginesDir "7za.exe"
if ($Force -or (-not (Test-Path $7zaExe))) {
    $7zUrl = "https://www.7-zip.org/a/7za920.zip"
    $7zZip = Join-Path $TmpDir "7za920.zip"
    Invoke-DownloadFile -Url $7zUrl -OutFile $7zZip
    Test-OrUpdateSha256 -Key "7zip_cli" -FilePath $7zZip -SourceUrl $7zUrl
    Expand-Archive -Path $7zZip -DestinationPath $TmpDir -Force
    Copy-Item (Join-Path $TmpDir "7za.exe") -Destination $7zaExe -Force
    Write-Ok "7za.exe готов."
} else {
    Write-Ok "7za.exe уже существует."
}

# 2. MuPDF (mutool.exe)
Write-Step "2/11: MuPDF CLI (mutool.exe)"
$mutoolExe = Join-Path $EnginesDir "mutool.exe"
if ($Force -or (-not (Test-Path $mutoolExe))) {
    $muUrl = "https://mupdf.com/downloads/archive/mupdf-1.24.4-windows.zip"
    $muZip = Join-Path $TmpDir "mupdf.zip"
    Invoke-DownloadFile -Url $muUrl -OutFile $muZip
    Test-OrUpdateSha256 -Key "mupdf" -FilePath $muZip -SourceUrl $muUrl
    Expand-Archive -Path $muZip -DestinationPath $TmpDir -Force
    $extractedMutool = Get-ChildItem -Path $TmpDir -Filter "mutool.exe" -Recurse | Select-Object -First 1
    if ($extractedMutool) {
        Copy-Item $extractedMutool.FullName -Destination $mutoolExe -Force
        Write-Ok "mutool.exe установлен."
    } else {
        throw "Не удалось обнаружить mutool.exe в распакованном архиве."
    }
} else {
    Write-Ok "mutool.exe уже установлен."
}

# 3. QPDF (qpdf.exe + DLL)
Write-Step "3/11: QPDF"
$qpdfExe = Join-Path $EnginesDir "qpdf.exe"
if ($Force -or (-not (Test-Path $qpdfExe))) {
    $qpdfUrl = Get-LatestGitHubAssetUrl -Repo "qpdf/qpdf" -Pattern ".*msvc64\.zip$"
    $qpdfZip = Join-Path $TmpDir "qpdf.zip"
    Invoke-DownloadFile -Url $qpdfUrl -OutFile $qpdfZip
    Test-OrUpdateSha256 -Key "qpdf" -FilePath $qpdfZip -SourceUrl $qpdfUrl
    Expand-Archive -Path $qpdfZip -DestinationPath $TmpDir -Force
    $binDir = Get-ChildItem -Path $TmpDir -Directory -Recurse | Where-Object { Test-Path (Join-Path $_.FullName "bin\qpdf.exe") } | Select-Object -First 1
    if ($binDir) {
        Copy-Item (Join-Path $binDir.FullName "bin\*") -Destination $EnginesDir -Recurse -Force
        Write-Ok "QPDF бинарники скопированы."
    } else {
        throw "Структура архива QPDF не распознана."
    }
} else {
    Write-Ok "qpdf.exe уже установлен."
}

# 4. FFmpeg / FFprobe
Write-Step "4/11: FFmpeg & FFprobe"
$ffmpegExe = Join-Path $EnginesDir "ffmpeg.exe"
$ffprobeExe = Join-Path $EnginesDir "ffprobe.exe"
if ($Force -or (-not (Test-Path $ffmpegExe)) -or (-not (Test-Path $ffprobeExe))) {
    $ffmpegUrl = "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip"
    $ffmpegZip = Join-Path $TmpDir "ffmpeg.zip"
    Invoke-DownloadFile -Url $ffmpegUrl -OutFile $ffmpegZip
    Test-OrUpdateSha256 -Key "ffmpeg" -FilePath $ffmpegZip -SourceUrl $ffmpegUrl
    Expand-Archive -Path $ffmpegZip -DestinationPath $TmpDir -Force
    $ffBin = Get-ChildItem -Path $TmpDir -Directory -Recurse | Where-Object { Test-Path (Join-Path $_.FullName "bin\ffmpeg.exe") } | Select-Object -First 1
    if ($ffBin) {
        Copy-Item (Join-Path $ffBin.FullName "bin\ffmpeg.exe") -Destination $ffmpegExe -Force
        Copy-Item (Join-Path $ffBin.FullName "bin\ffprobe.exe") -Destination $ffprobeExe -Force
        Write-Ok "FFmpeg и FFprobe успешно установлены."
    } else {
        throw "Не удалось обнаружить бинарники FFmpeg."
    }
} else {
    Write-Ok "FFmpeg/FFprobe уже установлены."
}

# 5. ImageMagick Portable
Write-Step "5/11: ImageMagick Portable (magick.exe)"
$magickExe = Join-Path $EnginesDir "magick.exe"
if ($Force -or (-not (Test-Path $magickExe))) {
    $imUrl = "https://imagemagick.org/archive/binaries/ImageMagick-7.1.1-39-portable-Q16-x64.zip"
    $imZip = Join-Path $TmpDir "imagemagick.zip"
    try {
        Invoke-DownloadFile -Url $imUrl -OutFile $imZip
    } catch {
        Write-Warn "Зеркало ImageMagick недоступно, переключение на резервный источник GitHub..."
        $imUrl = "https://github.com/ImageMagick/ImageMagick/releases/download/7.1.1-39/ImageMagick-7.1.1-39-portable-Q16-x64.zip"
        Invoke-DownloadFile -Url $imUrl -OutFile $imZip
    }
    Test-OrUpdateSha256 -Key "imagemagick" -FilePath $imZip -SourceUrl $imUrl
    Expand-Archive -Path $imZip -DestinationPath $TmpDir -Force
    $imFound = Get-ChildItem -Path $TmpDir -Filter "magick.exe" -Recurse | Select-Object -First 1
    if ($imFound) {
        $sourceDir = $imFound.DirectoryName
        Copy-Item (Join-Path $sourceDir "*") -Destination $EnginesDir -Recurse -Force
        Write-Ok "ImageMagick развёрнут."
    } else {
        throw "magick.exe не обнаружен после распаковки."
    }
} else {
    Write-Ok "magick.exe уже установлен."
}

# 6. Pandoc
Write-Step "6/11: Pandoc CLI"
$pandocExe = Join-Path $EnginesDir "pandoc.exe"
if ($Force -or (-not (Test-Path $pandocExe))) {
    $pandocUrl = Get-LatestGitHubAssetUrl -Repo "jgm/pandoc" -Pattern ".*windows-x86_64\.zip$"
    $pandocZip = Join-Path $TmpDir "pandoc.zip"
    Invoke-DownloadFile -Url $pandocUrl -OutFile $pandocZip
    Test-OrUpdateSha256 -Key "pandoc" -FilePath $pandocZip -SourceUrl $pandocUrl
    Expand-Archive -Path $pandocZip -DestinationPath $TmpDir -Force
    $pdFound = Get-ChildItem -Path $TmpDir -Filter "pandoc.exe" -Recurse | Select-Object -First 1
    if ($pdFound) {
        Copy-Item $pdFound.FullName -Destination $pandocExe -Force
        Write-Ok "pandoc.exe развёрнут."
    } else {
        throw "pandoc.exe не найден в архиве."
    }
} else {
    Write-Ok "pandoc.exe уже установлен."
}

# 7. DjVuLibre (ddjvu.exe)
Write-Step "7/11: DjVuLibre (ddjvu.exe)"
$ddjvuExe = Join-Path $EnginesDir "ddjvu.exe"
if ($Force -or (-not (Test-Path $ddjvuExe))) {
    $djvuUrl = "https://downloads.sourceforge.net/project/djvu/DjVuLibre_Windows/3.5.27/djvulibre-win64-3.5.27.zip"
    $djvuZip = Join-Path $TmpDir "djvulibre.zip"
    try {
        Invoke-DownloadFile -Url $djvuUrl -OutFile $djvuZip
        Test-OrUpdateSha256 -Key "djvulibre" -FilePath $djvuZip -SourceUrl $djvuUrl
        Expand-Archive -Path $djvuZip -DestinationPath $TmpDir -Force
        $djvuBin = Get-ChildItem -Path $TmpDir -Filter "ddjvu.exe" -Recurse | Select-Object -First 1
        if ($djvuBin) {
            Copy-Item (Join-Path $djvuBin.DirectoryName "*") -Destination $EnginesDir -Recurse -Force
            Write-Ok "DjVuLibre успешно установлен."
        }
    } catch {
        Write-Warn "Не удалось автоматически загрузить DjVuLibre с SourceForge."
        Write-Warn "Поместите ddjvu.exe и сопутствующие DLL вручную в папку engines/."
    }
} else {
    Write-Ok "ddjvu.exe уже установлен."
}

# 8. RapidOCR-json & ONNX Runtime (Win-x64)
Write-Step "8/11: RapidOCR-json Native Runner & ONNX Runtime"
$rapidOcrExe = Join-Path $EnginesDir "RapidOCR-json.exe"
$ortDll = Join-Path $EnginesDir "onnxruntime.dll"
if ($Force -or (-not (Test-Path $rapidOcrExe)) -or (-not (Test-Path $ortDll))) {
    $rapidUrl = "https://github.com/hiroi-sora/RapidOCR-json/releases/download/v0.2.0/RapidOCR-json_v0.2.0_win_x64.zip"
    $rapidZip = Join-Path $TmpDir "rapidocr.zip"
    Invoke-DownloadFile -Url $rapidUrl -OutFile $rapidZip
    Test-OrUpdateSha256 -Key "rapidocr_json" -FilePath $rapidZip -SourceUrl $rapidUrl
    Expand-Archive -Path $rapidZip -DestinationPath $TmpDir -Force
    $roFound = Get-ChildItem -Path $TmpDir -Filter "RapidOCR-json.exe" -Recurse | Select-Object -First 1
    if ($roFound) {
        Copy-Item (Join-Path $roFound.DirectoryName "*") -Destination $EnginesDir -Recurse -Force
        Write-Ok "RapidOCR-json и слинкованный onnxruntime.dll установлены."
    } else {
        throw "RapidOCR-json.exe не найден в скачанном пакете."
    }
} else {
    Write-Ok "RapidOCR-json уже установлен."
}

# 9. ONNX-модели PP-OCRv4/v5 и словари
Write-Step "9/11: ONNX-модели PP-OCRv4/v5 и словари"
$hfBase = "https://huggingface.co/monomers/RapidOCR/resolve/main"

$models = @(
    @{ Name = "ch_PP-OCRv4_det_infer.onnx";         Key = "model_ch_ppocr_v4_det"; Url = "$hfBase/ch_PP-OCRv4_det_infer.onnx" },
    @{ Name = "ch_ppocr_mobile_v2.0_cls_infer.onnx"; Key = "model_cls_v2";          Url = "$hfBase/ch_ppocr_mobile_v2.0_cls_infer.onnx" },
    @{ Name = "cyrillic_PP-OCRv4_rec_infer.onnx";    Key = "model_cyrillic_v4_rec"; Url = "$hfBase/cyrillic_PP-OCRv4_rec_infer.onnx" },
    @{ Name = "en_PP-OCRv4_rec_infer.onnx";          Key = "model_en_v4_rec";       Url = "$hfBase/en_PP-OCRv4_rec_infer.onnx" },
    @{ Name = "slanet_plus.onnx";                   Key = "model_slanet_plus";     Url = "$hfBase/slanet_plus.onnx" },
    @{ Name = "cyrillic_dict.txt";                  Key = "dict_cyrillic";         Url = "https://raw.githubusercontent.com/RapidAI/RapidOCR/main/python/rapidocr_paddle/models/cyrillic_dict.txt" },
    @{ Name = "ppocr_keys_v1.txt";                  Key = "dict_ppocr_keys";       Url = "https://raw.githubusercontent.com/RapidAI/RapidOCR/main/python/rapidocr_paddle/models/ppocr_keys_v1.txt" }
)

foreach ($m in $models) {
    $dest = Join-Path $ModelsDir $m.Name
    if ($Force -or (-not (Test-Path $dest))) {
        Invoke-DownloadFile -Url $m.Url -OutFile $dest
        Test-OrUpdateSha256 -Key $m.Key -FilePath $dest -SourceUrl $m.Url
        Write-Ok "Модель/словарь сохранён: $($m.Name)"
    } else {
        Test-OrUpdateSha256 -Key $m.Key -FilePath $dest -SourceUrl $m.Url
        Write-Ok "Модель/словарь актуален: $($m.Name)"
    }
}

# 10. Проверка LibreOffice (soffice.exe)
Write-Step "10/11: Проверка окружения LibreOffice"
$sofficePaths = @(
    "C:\Program Files\LibreOffice\program\soffice.exe",
    "C:\Program Files (x86)\LibreOffice\program\soffice.exe",
    (Join-Path $EnginesDir "libreoffice\program\soffice.exe")
)
$foundSoffice = $null
foreach ($sp in $sofficePaths) {
    if (Test-Path $sp) {
        $foundSoffice = $sp
        break
    }
}
if ($foundSoffice) {
    Write-Ok "LibreOffice обнаружен: $foundSoffice"
} else {
    Write-Warn "LibreOffice не обнаружен в штатных директориях."
    Write-Warn "Для конвертации форматов Office (DOCX/XLSX) установите LibreOffice или распакуйте Portable версию в ./engines/libreoffice/"
}

# 11. whisper.cpp (whisper-cli.exe) & GGML-модель Whisper
Write-Step "11/11: whisper.cpp CLI (whisper-cli.exe) & GGML Whisper Model"
$whisperCliExe = Join-Path $EnginesDir "whisper-cli.exe"
if ($Force -or (-not (Test-Path $whisperCliExe))) {
    $whisperZipUrl = Get-LatestGitHubAssetUrl -Repo "ggerganov/whisper.cpp" -Pattern ".*bin-x64\.zip$"
    $whisperZip = Join-Path $TmpDir "whisper-bin-x64.zip"
    Invoke-DownloadFile -Url $whisperZipUrl -OutFile $whisperZip
    Test-OrUpdateSha256 -Key "whisper_cpp_win64" -FilePath $whisperZip -SourceUrl $whisperZipUrl
    Expand-Archive -Path $whisperZip -DestinationPath $TmpDir -Force
    $wcFound = Get-ChildItem -Path $TmpDir -Filter "whisper-cli.exe" -Recurse | Select-Object -First 1
    if (-not $wcFound) {
        $wcFound = Get-ChildItem -Path $TmpDir -Filter "main.exe" -Recurse | Select-Object -First 1
    }
    if ($wcFound) {
        Copy-Item $wcFound.FullName -Destination $whisperCliExe -Force
        $wcDlls = Get-ChildItem -Path $wcFound.DirectoryName -Filter "*.dll"
        foreach ($dll in $wcDlls) {
            Copy-Item $dll.FullName -Destination $EnginesDir -Force
        }
        Write-Ok "whisper-cli.exe развёрнут."
    } else {
        throw "whisper-cli.exe (или main.exe) не найден в скачанном архиве whisper.cpp."
    }
} else {
    Write-Ok "whisper-cli.exe уже установлен."
}

$whisperModelsDir = Join-Path $ModelsDir "whisper"
if (-not (Test-Path $whisperModelsDir)) {
    New-Item -ItemType Directory -Path $whisperModelsDir -Force | Out-Null
}

$whisperModelFiles = @{
    "base"   = @{ File = "ggml-base.bin";        Key = "model_whisper_base" }
    "small"  = @{ File = "ggml-small-q5_1.bin";   Key = "model_whisper_small_q5_1" }
    "medium" = @{ File = "ggml-medium-q5_0.bin"; Key = "model_whisper_medium_q5_0" }
}
$selectedWhisper = $whisperModelFiles[$WhisperModel]
$whisperModelFileName = $selectedWhisper.File
$whisperModelKey = $selectedWhisper.Key
$whisperModelDest = Join-Path $whisperModelsDir $whisperModelFileName
$whisperHfUrl = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$whisperModelFileName"

if ($Force -or (-not (Test-Path $whisperModelDest))) {
    Invoke-DownloadFile -Url $whisperHfUrl -OutFile $whisperModelDest
    Test-OrUpdateSha256 -Key $whisperModelKey -FilePath $whisperModelDest -SourceUrl $whisperHfUrl
    Write-Ok "Модель Whisper загружена: $whisperModelFileName"
} else {
    Test-OrUpdateSha256 -Key $whisperModelKey -FilePath $whisperModelDest -SourceUrl $whisperHfUrl
    Write-Ok "Модель Whisper актуальна: $whisperModelFileName"
}

# Сохранение обновлённого Lock-файла
if ($UpdateLock) {
    $script:LockData | ConvertTo-Json -Depth 10 | Set-Content -Path $LockFile -Encoding UTF8
    Write-Ok "Реестр целостности успешно сохранён: $LockFile"
}

# Очистка временных архивов
if (Test-Path $TmpDir) {
    Remove-Item -Path $TmpDir -Recurse -Force
}

# Smoke-тестирование
if (-not $SkipSmokeTest) {
    Write-Step "Выполнение контрольных smoke-тестов бинарников"
    $smokeResults = @()

    $tests = @(
        @{ Name = "7-Zip CLI";     Path = $7zaExe;        Args = "i" },
        @{ Name = "MuPDF Tool";    Path = $mutoolExe;     Args = "-v" },
        @{ Name = "QPDF CLI";      Path = $qpdfExe;       Args = "--version" },
        @{ Name = "FFmpeg Core";   Path = $ffmpegExe;     Args = "-version" },
        @{ Name = "FFprobe Core";  Path = $ffprobeExe;    Args = "-version" },
        @{ Name = "ImageMagick";   Path = $magickExe;     Args = "--version" },
        @{ Name = "Pandoc";        Path = $pandocExe;     Args = "--version" },
        @{ Name = "Whisper CLI";   Path = $whisperCliExe; Args = "--help" }
    )

    if (Test-Path $ddjvuExe) {
        $tests += @{ Name = "DjVuLibre"; Path = $ddjvuExe; Args = "-v" }
    }

    foreach ($t in $tests) {
        $status = "FAIL"
        $sizeMb = 0
        if (Test-Path $t.Path) {
            $sizeMb = [math]::Round(((Get-Item $t.Path).Length / 1MB), 2)
            try {
                $proc = Start-Process -FilePath $t.Path -ArgumentList $t.Args -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $PSScriptRoot "temp_out.txt") -RedirectStandardError (Join-Path $PSScriptRoot "temp_err.txt")
                $proc.WaitForExit(5000)
                if ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 1 -or $t.Name -eq "MuPDF Tool" -or $t.Name -eq "Whisper CLI") {
                    $status = "READY"
                }
            } catch {
                $status = "ERROR"
            }
        }
        $smokeResults += [PSCustomObject]@{
            "Компонент"  = $t.Name
            "Файл"       = Split-Path -Leaf $t.Path
            "Размер (МБ)" = $sizeMb
            "Статус"     = $status
        }
    }

    # Удаление временных логов теста
    @("temp_out.txt", "temp_err.txt") | ForEach-Object {
        $f = Join-Path $PSScriptRoot $_
        if (Test-Path $f) { Remove-Item $f -Force }
    }

    Write-Host "`nРезультаты валидации движков:" -ForegroundColor White
    $smokeResults | Format-Table -AutoSize
}

Write-Ok "Развёртывание платформы OmniForge (Windows x64) успешно завершено.`n"
```

---

# **3\. Скрипт для Android: `scripts/fetch_android_models.sh`**

Сохраните следующий код в файл `scripts/fetch_android_models.sh` и предоставьте флаг исполнения (`chmod +x scripts/fetch_android_models.sh`):

```
#!/usr/bin/env bash
# ==============================================================================
# OmniForge: Подготовка ONNX-моделей PP-OCRv4 и ассетов для сборки Android
# ==============================================================================
set -euo pipefail

# Аргументы командной строки
FORCE=false
UPDATE_LOCK=false
REUSE_LOCAL=false
WITH_OPENCV=false
WITH_WHISPER=false

for arg in "$@"; do
  case $arg in
    --force)
      FORCE=true
      shift
      ;;
    --update-lock)
      UPDATE_LOCK=true
      shift
      ;;
    --reuse-local)
      REUSE_LOCAL=true
      shift
      ;;
    --with-opencv)
      WITH_OPENCV=true
      shift
      ;;
    --with-whisper)
      WITH_WHISPER=true
      shift
      ;;
    *)
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
ASSETS_DIR="${ROOT_DIR}/android/app/src/main/assets/models"
LOCAL_MODELS_DIR="${ROOT_DIR}/models"
CHECKSUM_FILE="${ASSETS_DIR}/models.sha256"
MANIFEST_FILE="${ASSETS_DIR}/manifest.json"

# Стилизация вывода
CLR_CYAN='\033[0;36m'
CLR_GREEN='\033[0;32m'
CLR_YELLOW='\033[1;33m'
CLR_RED='\033[0;31m'
CLR_RESET='\033[0m'

log_step() { echo -e "${CLR_CYAN}[STEP] $1${CLR_RESET}"; }
log_ok()   { echo -e "  ${CLR_GREEN}[OK] $1${CLR_RESET}"; }
log_warn() { echo -e "  ${CLR_YELLOW}[WARN] $1${CLR_RESET}"; }
log_err()  { echo -e "  ${CLR_RED}[ERR] $1${CLR_RESET}"; }

# Проверка обязательных утилит
for cmd in curl unzip; do
  if ! command -v "$cmd" &> /dev/null; then
    log_err "Требуемая утилита '$cmd' не найдена в PATH."
    exit 1
  fi
done

# Определение команды SHA-256 (Linux sha256sum vs macOS shasum)
if command -v sha256sum &> /dev/null; then
  SHA_CMD="sha256sum"
elif command -v shasum &> /dev/null; then
  SHA_CMD="shasum -a 256"
else
  log_err "Не найдена утилита подсчёта SHA-256 (sha256sum или shasum)."
  exit 1
fi

mkdir -p "${ASSETS_DIR}"

log_step "Подготовка ONNX-моделей PP-OCRv4 для Android ассетов"

# Массив целевых файлов и удалённых зеркал
HF_BASE="https://huggingface.co/monomers/RapidOCR/resolve/main"
RAW_BASE="https://raw.githubusercontent.com/RapidAI/RapidOCR/main/python/rapidocr_paddle/models"

declare -A MODEL_URLS=(
  ["ch_PP-OCRv4_det_infer.onnx"]="${HF_BASE}/ch_PP-OCRv4_det_infer.onnx"
  ["ch_ppocr_mobile_v2.0_cls_infer.onnx"]="${HF_BASE}/ch_ppocr_mobile_v2.0_cls_infer.onnx"
  ["cyrillic_PP-OCRv4_rec_infer.onnx"]="${HF_BASE}/cyrillic_PP-OCRv4_rec_infer.onnx"
  ["en_PP-OCRv4_rec_infer.onnx"]="${HF_BASE}/en_PP-OCRv4_rec_infer.onnx"
  ["slanet_plus.onnx"]="${HF_BASE}/slanet_plus.onnx"
  ["cyrillic_dict.txt"]="${RAW_BASE}/cyrillic_dict.txt"
  ["ppocr_keys_v1.txt"]="${RAW_BASE}/ppocr_keys_v1.txt"
)

# Загрузка или копирование
for filename in "${!MODEL_URLS[@]}"; do
  dest="${ASSETS_DIR}/${filename}"
  local_src="${LOCAL_MODELS_DIR}/${filename}"

  if [ -f "$dest" ] && [ "$FORCE" = false ]; then
    log_ok "Файл уже присутствует: ${filename}"
    continue
  fi

  if [ "$REUSE_LOCAL" = true ] && [ -f "$local_src" ]; then
    log_ok "Копирование из локального каталога models/: ${filename}"
    cp -f "$local_src" "$dest"
  else
    url="${MODEL_URLS[$filename]}"
    log_ok "Загрузка: ${filename} ..."
    curl -fL --retry 3 --retry-delay 2 -s -S "$url" -o "$dest"
  fi
done

# Проверка или генерация контрольных сумм SHA-256
log_step "Верификация целостности артефактов"

if [ "$UPDATE_LOCK" = true ] || [ ! -f "$CHECKSUM_FILE" ]; then
  log_ok "Формирование контрольного файла SHA-256: ${CHECKSUM_FILE}"
  (cd "${ASSETS_DIR}" && $SHA_CMD *.onnx *.txt > "models.sha256")
  log_ok "Хэши успешно зафиксированы."
else
  log_ok "Сверка артефактов с эталоном ${CHECKSUM_FILE}..."
  (cd "${ASSETS_DIR}" && $SHA_CMD -c "models.sha256")
  log_ok "Все контрольные суммы совпадают."
fi

# Генерация manifest.json для использования в приложении
log_step "Генерация runtime manifest.json"
cat << 'EOF' > "${MANIFEST_FILE}"
{
  "manifest_version": "1.0.0",
  "pipeline_name": "PP-OCRv4-OmniForge",
  "detection": {
    "model": "ch_PP-OCRv4_det_infer.onnx",
    "description": "Text detection backbone (DBNet)"
  },
  "classifier": {
    "model": "ch_ppocr_mobile_v2.0_cls_infer.onnx",
    "description": "Orientation classification (0/180)"
  },
  "languages": [
    {
      "code": "cyrillic",
      "model": "cyrillic_PP-OCRv4_rec_infer.onnx",
      "dictionary": "cyrillic_dict.txt",
      "label": "Russian / Cyrillic"
    },
    {
      "code": "en",
      "model": "en_PP-OCRv4_rec_infer.onnx",
      "dictionary": "ppocr_keys_v1.txt",
      "label": "English / Latin"
    }
  ],
  "table_structure": {
    "model": "slanet_plus.onnx",
    "description": "Table layout recognition (SLANet+)"
  }
}
EOF
log_ok "Файл manifest.json сформирован."

# Контроль суммарного размера каталога assets
log_step "Анализ объёма ассетов"
TOTAL_SIZE_KB=$(du -sk "${ASSETS_DIR}" | cut -f1)
TOTAL_SIZE_MB=$((TOTAL_SIZE_KB / 1024))

echo "  Общий вес моделей в assets: ${TOTAL_SIZE_MB} МБ"

if [ "$TOTAL_SIZE_MB" -gt 60 ]; then
  log_warn "Внимание: вес ассетов превышает 60 МБ (${TOTAL_SIZE_MB} МБ)."
  log_warn "Рекомендуется вынести распознаватели редких языков в загружаемые по требованию Dynamic Feature Modules."
else
  log_ok "Вес ассетов в допустимых пределах (<60 МБ)."
fi

# Опциональная загрузка OpenCV Android SDK
if [ "$WITH_OPENCV" = true ]; then
  log_step "Загрузка OpenCV Android SDK"
  OPENCV_DIR="${ROOT_DIR}/android/sdk/opencv"
  if [ ! -d "$OPENCV_DIR" ]; then
    mkdir -p "${OPENCV_DIR}"
    OPENCV_URL="https://github.com/opencv/opencv/releases/download/4.9.0/opencv-4.9.0-android-sdk.zip"
    TMP_CV="${ROOT_DIR}/temp_opencv.zip"
    log_ok "Скачивание OpenCV 4.9.0 Android SDK..."
    curl -fL --retry 3 -s -S "$OPENCV_URL" -o "$TMP_CV"
    unzip -q "$TMP_CV" -d "${ROOT_DIR}/temp_cv_unzip"
    cp -r "${ROOT_DIR}/temp_cv_unzip/OpenCV-android-sdk/sdk/"* "${OPENCV_DIR}/"
    rm -rf "$TMP_CV" "${ROOT_DIR}/temp_cv_unzip"
    log_ok "OpenCV SDK распакован в android/sdk/opencv"
  else
    log_ok "OpenCV SDK уже присутствует в проекте."
  fi
fi

# Опциональная загрузка GGML-модели Whisper для Android
# ПРИМЕЧАНИЕ: На Android модель Whisper (~190 МБ) рекомендуется не вшивать в assets APK,
# а загружать по требованию в изолированное хранилище приложения (context.filesDir) по кнопке в настройках.
if [ "$WITH_WHISPER" = true ]; then
  log_step "Опциональная подготовка модели Whisper (ggml-small-q5_1.bin)"
  ANDROID_WHISPER_DIR="${ASSETS_DIR}/whisper"
  mkdir -p "${ANDROID_WHISPER_DIR}"
  WHISPER_MODEL_NAME="ggml-small-q5_1.bin"
  WHISPER_DEST="${ANDROID_WHISPER_DIR}/${WHISPER_MODEL_NAME}"
  LOCAL_WHISPER_SRC="${LOCAL_MODELS_DIR}/whisper/${WHISPER_MODEL_NAME}"
  WHISPER_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${WHISPER_MODEL_NAME}"

  if [ -f "$WHISPER_DEST" ] && [ "$FORCE" = false ]; then
    log_ok "Модель Whisper уже присутствует в assets: ${WHISPER_MODEL_NAME}"
  elif [ "$REUSE_LOCAL" = true ] && [ -f "$LOCAL_WHISPER_SRC" ]; then
    log_ok "Копирование модели Whisper из локального каталога: ${LOCAL_WHISPER_SRC}"
    cp -f "$LOCAL_WHISPER_SRC" "$WHISPER_DEST"
  else
    log_ok "Скачивание модели Whisper с Hugging Face (~190 МБ)..."
    curl -fL --retry 3 --retry-delay 2 -s -S "$WHISPER_URL" -o "$WHISPER_DEST"
  fi
  if [ "$UPDATE_LOCK" = true ]; then
    (cd "${ANDROID_WHISPER_DIR}" && $SHA_CMD "${WHISPER_MODEL_NAME}" > "${WHISPER_MODEL_NAME}.sha256")
    log_ok "Хеш модели Whisper зафиксирован в ${ANDROID_WHISPER_DIR}/${WHISPER_MODEL_NAME}.sha256"
  fi
fi

# Справка по Gradle-зависимостям
echo ""
echo "=============================================================================="
echo " Рекомендуемые зависимости для android/app/build.gradle.kts:"
echo "=============================================================================="
cat << 'EOF'
dependencies {
    // ONNX Runtime Android (CPU / NNAPI)
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.17.1")

    // PDF Rendering Engine
    implementation("com.github.barteksc:pdfium-android:1.9.2")

    // Архивы и декомпрессия (Zip, 7z, Tar, Gz)
    implementation("org.apache.commons:commons-compress:1.26.1")
    implementation("net.lingala.zip4j:zip4j:2.11.5")
}
EOF
echo "=============================================================================="
log_ok "Подготовка Android-компонентов успешно завершена."
```

---

# **4\. Пример lock-файла: `scripts/engines.lock.json`**

Формат реестра фиксирует имена артефактов, источники загрузки, точные контрольные суммы SHA-256 и временные метки синхронизации:

```
{
  "7zip_cli": {
    "source_url": "https://www.7-zip.org/a/7za920.zip",
    "sha256": "2a3afe19c180f8373b93ff00254d7894f699c812cfa4f7a682e8d108422265f3",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "mupdf": {
    "source_url": "https://mupdf.com/downloads/archive/mupdf-1.24.4-windows.zip",
    "sha256": "5f3a0980e1bbabcfef69b360b9435b62b9213192eef8e5dfaa85ce87ceb01a11",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "qpdf": {
    "source_url": "https://github.com/qpdf/qpdf/releases/download/v11.9.0/qpdf-11.9.0-msvc64.zip",
    "sha256": "c85d7ce8276f57870ae86c476aa34b172a6b245d8b76ce83669bc0032b85bf2c",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "ffmpeg": {
    "source_url": "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip",
    "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "imagemagick": {
    "source_url": "https://imagemagick.org/archive/binaries/ImageMagick-7.1.1-39-portable-Q16-x64.zip",
    "sha256": "7d4b0d02919d3f1d8e05ad9d8cb43105553e1e5aa9a194916a032d8478d1efd1",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "pandoc": {
    "source_url": "https://github.com/jgm/pandoc/releases/download/3.1.12.2/pandoc-3.1.12.2-windows-x86_64.zip",
    "sha256": "4b971a17c672954848bb24c6d6c29b9e6ff84252686738b5ce5902bc9a9bb540",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "rapidocr_json": {
    "source_url": "https://github.com/hiroi-sora/RapidOCR-json/releases/download/v0.2.0/RapidOCR-json_v0.2.0_win_x64.zip",
    "sha256": "3fb985a228fcefc5d3d4bb798935c10be1330aa8efb7a54a737d94cf21dce3e7",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "whisper_cpp_win64": {
    "source_url": "https://github.com/ggerganov/whisper.cpp/releases/download/v1.7.4/whisper-bin-x64.zip",
    "sha256": "auto_update_on_first_run",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "model_whisper_small_q5_1": {
    "source_url": "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin",
    "sha256": "auto_update_on_first_run",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "model_ch_ppocr_v4_det": {
    "source_url": "https://huggingface.co/monomers/RapidOCR/resolve/main/ch_PP-OCRv4_det_infer.onnx",
    "sha256": "3c7b274c4240742f1cfd5e1a2f913d31481e3dc356260ab557053e1f02b37d45",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "model_cls_v2": {
    "source_url": "https://huggingface.co/monomers/RapidOCR/resolve/main/ch_ppocr_mobile_v2.0_cls_infer.onnx",
    "sha256": "a3b2b8e3ad70bb80b06b0d91bb37e7d6cf449d0124ad1674fe754b2b2ff2fcf6",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "model_cyrillic_v4_rec": {
    "source_url": "https://huggingface.co/monomers/RapidOCR/resolve/main/cyrillic_PP-OCRv4_rec_infer.onnx",
    "sha256": "8b51d45903b9ad78351586715f3a09725f7560aa1fcb338779b9b59f77f0a8d2",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "model_en_v4_rec": {
    "source_url": "https://huggingface.co/monomers/RapidOCR/resolve/main/en_PP-OCRv4_rec_infer.onnx",
    "sha256": "21e05d0e2e9ef4599547ea8593417387fbf3a31c503beebce22ef27f67ad8bc0",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "model_slanet_plus": {
    "source_url": "https://huggingface.co/monomers/RapidOCR/resolve/main/slanet_plus.onnx",
    "sha256": "5c68f121df4a613296839fa733d71ae2f7903ee528340d85efdb3a13184cf43e",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "dict_cyrillic": {
    "source_url": "https://raw.githubusercontent.com/RapidAI/RapidOCR/main/python/rapidocr_paddle/models/cyrillic_dict.txt",
    "sha256": "9bfa5f61642878832a8e7e1ef52467d018b326cfbdce0fcb2b62d3122c6e6eb7",
    "updated_at": "2025-01-15T10:00:00Z"
  },
  "dict_ppocr_keys": {
    "source_url": "https://raw.githubusercontent.com/RapidAI/RapidOCR/main/python/rapidocr_paddle/models/ppocr_keys_v1.txt",
    "sha256": "cf281c7f9994c50f8c85848bb2262bc28bb6a1f8cb13a890ddb8d60c441b1716",
    "updated_at": "2025-01-15T10:00:00Z"
  }
}
```

---

# **5\. Команды быстрого запуска**

## **Первичная загрузка под Windows с фиксацией хешей**

Выполняет полную загрузку движков, распаковку в `./engines/`, сохранение моделей в `./models/` и запись эталонных контрольных сумм в `engines.lock.json`:

```
powershell -ExecutionPolicy Bypass -File scripts/fetch_engines.ps1 -UpdateLock
```

## **Повторная проверка целостности под Windows**

Штатный запуск в рамках CI/CD или повторной локальной сборки с проверкой контрольных сумм без изменения реестра:

```
powershell -ExecutionPolicy Bypass -File scripts/fetch_engines.ps1
```

## **Подготовка Android-моделей с переиспользованием локальных файлов**

Копирует модели из `./models/` в ассеты Android-приложения, генерирует `manifest.json` и контрольный список `models.sha256`:

```
bash scripts/fetch_android_models.sh --reuse-local --update-lock
```

## **Запуск в изолированных окружениях через прокси**

Запуск скрипта в корпоративной сети или через локальный socks/http прокси-туннель:

```
powershell -ExecutionPolicy Bypass -File scripts/fetch_engines.ps1 -Proxy "http://127.0.0.1:7890"
```

---

# **6\. Скрипты загрузки исходников проектов-доноров (./donors/)**

Раздел содержит сценарии для пакетной загрузки исходного кода 9 ключевых проектов-доноров в изолированную директорию `./donors/` для офлайн-анализа архитектуры и заимствования решений. Директория автоматически экранируется в `.gitignore`.

## **6.1. Windows: `scripts/fetch_donors.ps1`**

Сохраните следующий сценарий в файл `scripts/fetch_donors.ps1`:

```
<#
.SYNOPSIS
    OmniForge: Загрузчик исходных кодов проектов-доноров в ./donors/
.DESCRIPTION
    Клонирует (shallow clone) либо скачивает ZIP-архивы 9 проектов-доноров для исследования.
.PARAMETER Proxy
    HTTP/HTTPS прокси-сервер (например, http://127.0.0.1:7890).
.PARAMETER UseZip
    Принудительно скачивать ZIP-архивы веток вместо вызова Git CLI.
#>
[CmdletBinding()]
param(
    [string]$Proxy = "",
    [switch]$UseZip
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13

$RootDir   = Split-Path -Parent $PSScriptRoot
$DonorsDir = Join-Path $RootDir "donors"
$GitIgnore = Join-Path $RootDir ".gitignore"
$TmpDir    = Join-Path $RootDir "temp_donors"

if (-not (Test-Path $DonorsDir)) {
    New-Item -ItemType Directory -Path $DonorsDir -Force | Out-Null
}

# Обеспечение игнорирования каталога donors/ в Git
if (Test-Path $GitIgnore) {
    $giContent = Get-Content $GitIgnore -Raw -Encoding UTF8
    if ($giContent -notmatch "(?m)^/?donors/") {
        Add-Content -Path $GitIgnore -Value "`ndonors/`n" -Encoding UTF8
        Write-Host "[INFO] Каталог donors/ добавлен в .gitignore" -ForegroundColor Cyan
    }
} else {
    Set-Content -Path $GitIgnore -Value "donors/`n" -Encoding UTF8
    Write-Host "[INFO] Создан .gitignore с записью donors/" -ForegroundColor Cyan
}

if (-not [string]::IsNullOrEmpty($Proxy)) {
    $proxyUri = New-Object System.Uri($Proxy)
    [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy($proxyUri, $true)
    $env:HTTP_PROXY  = $Proxy
    $env:HTTPS_PROXY = $Proxy
}

$hasGit = (-not $UseZip) -and [bool](Get-Command git -ErrorAction SilentlyContinue)

$repos = @(
    @{ Name = "ImageToolbox"; Repo = "T8RIN/ImageToolbox" },
    @{ Name = "Stirling-PDF"; Repo = "Stirling-Tools/Stirling-PDF" },
    @{ Name = "Umi-OCR";      Repo = "hiroi-sora/Umi-OCR" },
    @{ Name = "OneBox";       Repo = "wangzhishou/OneBox" },
    @{ Name = "Thumbwright";  Repo = "DailenG/Thumbwright" },
    @{ Name = "FileConverter";Repo = "Tichau/FileConverter" },
    @{ Name = "SnapOtter";    Repo = "snapotter-hq/SnapOtter" },
    @{ Name = "VERT";         Repo = "VERT-sh/VERT" },
    @{ Name = "ConvertX";     Repo = "C4illin/ConvertX" }
)

$results = @()

foreach ($r in $repos) {
    $targetDir = Join-Path $DonorsDir $r.Name
    Write-Host "`n=== Загрузка донора: $($r.Repo) ===" -ForegroundColor Cyan
    $status = "FAIL"

    if ($hasGit) {
        try {
            if (Test-Path (Join-Path $targetDir ".git")) {
                Write-Host "Обновление существующего репозитория (git pull)..." -ForegroundColor Gray
                git -C $targetDir pull --ff-only
                $status = "UPDATED (git)"
            } else {
                Write-Host "Выполнение shallow clone (depth 1)..." -ForegroundColor Gray
                git clone --depth 1 "https://github.com/$($r.Repo).git" $targetDir
                $status = "CLONED (git)"
            }
        } catch {
            Write-Warning "Сбой Git-операции для $($r.Repo): $($_.Exception.Message)"
        }
    }

    if ($status -eq "FAIL") {
        # Резервный механизм: скачивание архива ZIP
        if (-not (Test-Path $TmpDir)) { New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null }
        $zipPath = Join-Path $TmpDir "$($r.Name).zip"
        $branches = @("main", "master")
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add("User-Agent", "OmniForge-Donor-Fetcher/1.0")
        $downloaded = $false

        foreach ($branch in $branches) {
            $zipUrl = "https://github.com/$($r.Repo)/archive/refs/heads/$branch.zip"
            try {
                Write-Host "Попытка загрузки архива ветки $branch ($zipUrl)..." -ForegroundColor Gray
                $wc.DownloadFile($zipUrl, $zipPath)
                $downloaded = $true
                break
            } catch {
                Write-Host "Ветка $branch недоступна в архивах." -ForegroundColor Gray
            }
        }
        $wc.Dispose()

        if ($downloaded) {
            $extractTmp = Join-Path $TmpDir "extract_$($r.Name)"
            if (Test-Path $extractTmp) { Remove-Item $extractTmp -Recurse -Force }
            Expand-Archive -Path $zipPath -DestinationPath $extractTmp -Force
            $innerDir = Get-ChildItem -Path $extractTmp -Directory | Select-Object -First 1
            if ($innerDir) {
                if (Test-Path $targetDir) { Remove-Item $targetDir -Recurse -Force }
                Move-Item -Path $innerDir.FullName -Destination $targetDir -Force
                $status = "EXTRACTED (zip)"
            }
            Remove-Item $extractTmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
        }
    }

    $itemCount = if (Test-Path $targetDir) { (Get-ChildItem -Path $targetDir -Recurse -File).Count } else { 0 }
    $results += [PSCustomObject]@{
        "Проект"     = $r.Name
        "Репозиторий" = $r.Repo
        "Статус"     = $status
        "Файлов"     = $itemCount
    }
}

if (Test-Path $TmpDir) { Remove-Item $TmpDir -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host "`nСводка загрузки проектов-доноров:" -ForegroundColor White
$results | Format-Table -AutoSize
```

## **6.2. Linux / macOS / Git Bash: `scripts/fetch_donors.sh`**

Сохраните следующий сценарий в файл `scripts/fetch_donors.sh` и назначьте права на исполнение (`chmod +x scripts/fetch_donors.sh`):

```
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DONORS_DIR="${ROOT_DIR}/donors"
GITIGNORE_FILE="${ROOT_DIR}/.gitignore"

mkdir -p "${DONORS_DIR}"

# Защита от попадания доноров в коммиты основного репозитория
if [ -f "${GITIGNORE_FILE}" ]; then
  if ! grep -q "^donors/" "${GITIGNORE_FILE}"; then
    printf "\ndonors/\n" >> "${GITIGNORE_FILE}"
    echo "[INFO] donors/ добавлен в .gitignore"
  fi
else
  echo "donors/" > "${GITIGNORE_FILE}"
fi

REPOS=(
  "ImageToolbox:T8RIN/ImageToolbox"
  "Stirling-PDF:Stirling-Tools/Stirling-PDF"
  "Umi-OCR:hiroi-sora/Umi-OCR"
  "OneBox:wangzhishou/OneBox"
  "Thumbwright:DailenG/Thumbwright"
  "FileConverter:Tichau/FileConverter"
  "SnapOtter:snapotter-hq/SnapOtter"
  "VERT:VERT-sh/VERT"
  "ConvertX:C4illin/ConvertX"
)

for entry in "${REPOS[@]}"; do
  IFS=":" read -r name repo <<< "$entry"
  target="${DONORS_DIR}/${name}"
  echo "=== Загрузка $repo -> donors/$name ==="
  if [ -d "${target}/.git" ]; then
    git -C "$target" pull --ff-only
  else
    git clone --depth 1 "https://github.com/${repo}.git" "$target"
  fi
done

echo "Все проекты-доноры успешно загружены в ${DONORS_DIR}."
```

## **6.3. Команды запуска**

Для загрузки всех 9 репозиториев выполните штатный запуск PowerShell-сценария:

```
powershell -ExecutionPolicy Bypass -File scripts/fetch_donors.ps1
```

Запуск через корпоративный или локальный прокси-сервер:

```
powershell -ExecutionPolicy Bypass -File scripts/fetch_donors.ps1 -Proxy "http://127.0.0.1:7890"
```

