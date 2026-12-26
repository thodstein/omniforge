# Генерация синтетических OCR-фикстур для тестов OmniForge (Этап 4).
# Требования: PowerShell 5.1+, engines/magick.exe (ImageMagick), assets/fonts/Roboto-Regular.ttf.
# Запуск из корня репозитория: powershell -ExecutionPolicy Bypass -File scripts/make_ocr_fixtures.ps1
# Файл сохранён в UTF-8 с BOM (требование PowerShell 5.1 для кириллицы).

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$magick = Join-Path $root 'engines/magick.exe'
$font = (Join-Path $root 'assets/fonts/Roboto-Regular.ttf').Replace('\', '/')
$outDir = Join-Path $root 'test/fixtures/ocr'

if (-not (Test-Path -LiteralPath $magick)) {
    throw "Не найден ImageMagick: $magick (запустите scripts/fetch_engines.ps1)"
}
if (-not (Test-Path -LiteralPath $font)) {
    throw "Не найден шрифт: $font"
}
if (-not (Test-Path -LiteralPath $outDir)) {
    New-Item -ItemType Directory -Path $outDir | Out-Null
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Invoke-Magick {
    param([string[]]$MagickArgs)
    & $magick @MagickArgs
    if ($LASTEXITCODE -ne 0) {
        throw "ImageMagick завершился с кодом $LASTEXITCODE"
    }
}

function Write-Utf8File {
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8NoBom)
}

function Write-TextImage {
    param(
        [string]$Path,
        [int]$Width,
        [int]$Height,
        [int]$PointSize,
        [string[]]$Lines
    )
    $annotateArgs = @(
        '-size', "${Width}x${Height}", 'xc:white',
        '-font', $font, '-pointsize', "$PointSize",
        '-fill', 'black', '-stroke', 'none'
    )
    $lineHeight = [int]($PointSize * 2.5)
    $y = [int]($PointSize * 2.0)
    foreach ($line in $Lines) {
        $annotateArgs += @('-annotate', "+40+$y", $line)
        $y += $lineHeight
    }
    $annotateArgs += @($Path)
    Invoke-Magick $annotateArgs
}

# --- mixed_ru_en.png: смешанный русско-английский документ ------------------
$mixedLines = @(
    'Здравствуйте, мир!',
    'Это тестовый документ OmniForge.',
    'OCR распознаёт русский и английский текст.',
    'Передаём привет и поклон.',
    'Дата: 27.12.2026',
    'Сумма: 12 345,67 руб.',
    'ИНН 7707083893',
    'КПП 770701001',
    'БИК 044525225',
    'Счёт 40702810100000012345',
    'ООО «Ромашка»',
    'Иванов Иван Иванович',
    'Hello World',
    'Invoice INN 7707083893'
)
$mixedPath = Join-Path $outDir 'mixed_ru_en.png'
Write-TextImage -Path $mixedPath -Width 1200 -Height 1080 -PointSize 30 -Lines $mixedLines
Write-Utf8File -Path (Join-Path $outDir 'mixed_ru_en.expected.txt') -Text (($mixedLines -join "`n") + "`n")

# --- requisites_doc.png: платёжные реквизиты --------------------------------
$requisitesLines = @(
    'ПЛАТЁЖНОЕ ПОРУЧЕНИЕ № 15',
    'от 27 декабря 2026 г.',
    'Получатель: ООО «Ромашка»',
    'ИНН 7707083893',
    'КПП 770701001',
    'БИК 044525225',
    'Счёт получателя: 40702810100000012345',
    'Банк: ПАО Сбербанк',
    'Сумма: 125 000,00 руб.',
    'Назначение платежа: оплата по договору 15/2026'
)
$requisitesPath = Join-Path $outDir 'requisites_doc.png'
Write-TextImage -Path $requisitesPath -Width 1100 -Height 820 -PointSize 30 -Lines $requisitesLines
Write-Utf8File -Path (Join-Path $outDir 'requisites_doc.expected.txt') -Text (($requisitesLines -join "`n") + "`n")

# --- table_3x4.png + table_3x4.expected.csv ---------------------------------
$tableRows = @(
    @('Наименование', 'Кол-во', 'Цена', 'Сумма'),
    @('Бумага А4', '10', '350.00', '3500.00'),
    @('Тонер', '2', '1200.00', '2400.00')
)
$colX = @(40, 340, 480, 620, 840)
$rowY = @(40, 150, 260, 370)
$tablePath = Join-Path $outDir 'table_3x4.png'

$tableArgs = @(
    '-size', '900x430', 'xc:white',
    '-stroke', 'black', '-strokewidth', '2', '-fill', 'none'
)
for ($r = 0; $r -lt $tableRows.Count; $r++) {
    $y1 = $rowY[$r]
    $y2 = $rowY[$r + 1]
    $tableArgs += @('-draw', "rectangle $($colX[0]),$y1 $($colX[4]),$y2")
    for ($c = 1; $c -lt $colX.Count - 1; $c++) {
        $tableArgs += @('-draw', "line $($colX[$c]),$y1 $($colX[$c]),$y2")
    }
}
$tableArgs += @(
    '-font', $font, '-pointsize', '26',
    '-fill', 'black', '-stroke', 'none'
)
for ($r = 0; $r -lt $tableRows.Count; $r++) {
    $textY = $rowY[$r] + 68
    for ($c = 0; $c -lt $tableRows[$r].Count; $c++) {
        $textX = $colX[$c] + 12
        $tableArgs += @('-annotate', "+$textX+$textY", $tableRows[$r][$c])
    }
}
$tableArgs += @($tablePath)
Invoke-Magick $tableArgs

$csvLines = @()
foreach ($row in $tableRows) {
    $csvLines += ($row -join ',')
}
Write-Utf8File -Path (Join-Path $outDir 'table_3x4.expected.csv') -Text (($csvLines -join "`n") + "`n")

# --- skew_2deg.jpg: наклон 2 градуса ----------------------------------------
Invoke-Magick @(
    $mixedPath,
    '-background', 'white',
    '-rotate', '2',
    '-quality', '86',
    (Join-Path $outDir 'skew_2deg.jpg')
)

# --- low_quality.jpg: уменьшенное и сжатое изображение ----------------------
Invoke-Magick @(
    $mixedPath,
    '-resize', '60%',
    '-blur', '0x0.4',
    '-quality', '45',
    (Join-Path $outDir 'low_quality.jpg')
)

# --- empty.png: пустое белое изображение без текста -------------------------
Invoke-Magick @(
    '-size', '400x200', 'xc:white',
    (Join-Path $outDir 'empty.png')
)

Write-Host "OCR-фикстуры сгенерированы в $outDir"
Get-ChildItem -LiteralPath $outDir -File |
    Where-Object { $_.Name -ne 'README.md' } |
    Sort-Object Name |
    ForEach-Object { Write-Host ("  {0} ({1} байт)" -f $_.Name, $_.Length) }
