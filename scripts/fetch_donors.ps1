<#
.SYNOPSIS
    OmniForge: загрузчик исходных кодов проектов-доноров в ./donors/.
.DESCRIPTION
    Клонирует (shallow clone, depth 1) либо скачивает ZIP-архивы 9 проектов-доноров для исследования.
    Каталог donors/ добавляется в .gitignore и никогда не коммитится.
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

$ErrorActionPreference = 'Continue'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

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

$gitExe = Get-Command git -ErrorAction SilentlyContinue
$hasGit = (-not $UseZip) -and ($null -ne $gitExe)

$repos = @(
    @{ Name = "ImageToolbox";  Repo = "T8RIN/ImageToolbox" },
    @{ Name = "Stirling-PDF";  Repo = "Stirling-Tools/Stirling-PDF" },
    @{ Name = "Umi-OCR";       Repo = "hiroi-sora/Umi-OCR" },
    @{ Name = "OneBox";        Repo = "wangzhishou/OneBox" },
    @{ Name = "Thumbwright";   Repo = "DailenG/Thumbwright" },
    @{ Name = "FileConverter"; Repo = "Tichau/FileConverter" },
    @{ Name = "SnapOtter";     Repo = "snapotter-hq/SnapOtter" },
    @{ Name = "VERT";          Repo = "VERT-sh/VERT" },
    @{ Name = "ConvertX";      Repo = "C4illin/ConvertX" }
)

$results = @()

foreach ($r in $repos) {
    $targetDir = Join-Path $DonorsDir $r.Name
    Write-Host "`n=== Загрузка донора: $($r.Repo) ===" -ForegroundColor Cyan
    $status = "FAIL"

    if ($hasGit) {
        $prev = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        if (Test-Path (Join-Path $targetDir ".git")) {
            Write-Host "Обновление существующего репозитория (git pull)..." -ForegroundColor Gray
            & git -C $targetDir pull --ff-only 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { $status = "UPDATED (git)" }
        } else {
            if (Test-Path $targetDir) { Remove-Item -Path $targetDir -Recurse -Force }
            Write-Host "Выполнение shallow clone (depth 1)..." -ForegroundColor Gray
            & git clone --depth 1 --single-branch "https://github.com/$($r.Repo).git" $targetDir 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { $status = "CLONED (git)" }
        }
        $ErrorActionPreference = $prev
    }

    if ($status -eq "FAIL") {
        # Резервный механизм: скачивание архива ZIP
        if (-not (Test-Path $TmpDir)) { New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null }
        $zipPath = Join-Path $TmpDir "$($r.Name).zip"
        $branches = @("main", "master")
        $downloaded = $false

        foreach ($branch in $branches) {
            $zipUrl = "https://github.com/$($r.Repo)/archive/refs/heads/$branch.zip"
            try {
                Write-Host "Попытка загрузки архива ветки $branch ($zipUrl)..." -ForegroundColor Gray
                $wc = New-Object System.Net.WebClient
                $wc.Headers.Add("User-Agent", "OmniForge-Donor-Fetcher/1.0")
                try {
                    $wc.DownloadFile($zipUrl, $zipPath)
                } finally {
                    $wc.Dispose()
                }
                $downloaded = $true
                break
            } catch {
                Write-Host "Ветка $branch недоступна в архивах." -ForegroundColor Gray
            }
        }

        if ($downloaded) {
            $extractTmp = Join-Path $TmpDir "extract_$($r.Name)"
            if (Test-Path $extractTmp) { Remove-Item -Path $extractTmp -Recurse -Force }
            try {
                Expand-Archive -Path $zipPath -DestinationPath $extractTmp -Force
                $innerDir = Get-ChildItem -Path $extractTmp -Directory | Select-Object -First 1
                if ($innerDir) {
                    if (Test-Path $targetDir) { Remove-Item $targetDir -Recurse -Force }
                    Move-Item -Path $innerDir.FullName -Destination $targetDir -Force
                    $status = "EXTRACTED (zip)"
                }
            } catch {
                Write-Warning "Не удалось распаковать архив $($r.Name): $($_.Exception.Message)"
            }
            Remove-Item $extractTmp -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
        }
    }

    $itemCount = 0
    if (Test-Path $targetDir) {
        $itemCount = (Get-ChildItem -Path $targetDir -Recurse -File -ErrorAction SilentlyContinue).Count
    }
    $results += New-Object PSObject -Property @{
        "Проект"      = $r.Name
        "Репозиторий" = $r.Repo
        "Статус"      = $status
        "Файлов"      = $itemCount
    }
}

if (Test-Path $TmpDir) { Remove-Item -Path $TmpDir -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host "`nСводка загрузки проектов-доноров:" -ForegroundColor White
$results | Format-Table -AutoSize

$failed = @($results | Where-Object { $_.Статус -eq "FAIL" })
if ($failed.Count -gt 0) {
    Write-Warning "Не загружено доноров: $($failed.Count)"
    exit 1
}
exit 0
