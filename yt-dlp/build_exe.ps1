$src      = Join-Path $PSScriptRoot 'Downloading_from_YouTube_v21.ps1'
$out      = Join-Path $PSScriptRoot '_VideoDownloader_v21.exe'
$ps2exePs = Join-Path $PSScriptRoot '..\tools\ps2exe.ps1'
$icon     = Join-Path $PSScriptRoot 'downloader.ico'

# Общие константы (SHA-пин ps2exe + версия) и проверка — один источник на оба build-скрипта.
. (Join-Path $PSScriptRoot '../tools/_build_common.ps1')
Assert-Ps2Exe $ps2exePs
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $icon -PathType Leaf)) { throw "Не найден значок: $icon" }
$buildPath = Join-Path $PSScriptRoot ('.build-' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($buildPath)
$tmpSrc = Join-Path $buildPath 'source.ps1'
$tmpExe = Join-Path $buildPath (Split-Path -Leaf $out)
try {

# Комментарии в бинарь не попадают: их текст входит в сумму признаков, по которой
# антивирус выносит вердикт (docs/knowledge-base.md; Remove-PsComments в
# tools/_build_common.ps1). Собираем из временной копии, исходник не трогаем.
Write-Host "Stripping comments for the packaged copy..."
[System.IO.File]::WriteAllText(
    $tmpSrc,
    (Remove-PsComments ([System.IO.File]::ReadAllText($src, [System.Text.Encoding]::UTF8))),
    (New-Object System.Text.UTF8Encoding $true))

Write-Host "Loading ps2exe function..."
. $ps2exePs

Write-Host "Running Invoke-ps2exe..."
    Invoke-ps2exe `
        -inputFile  $tmpSrc `
        -outputFile $tmpExe `
        -iconFile   $icon `
        -noConsole `
        -STA `
        -x64 `
        -title   "Video Downloader (yt-dlp) v21" `
        -version $script:BuildVersion
    Publish-BuiltExe $tmpExe $out
    Write-Host "SUCCESS: $out"
} finally {
    Remove-Item -LiteralPath $buildPath -Recurse -Force -ErrorAction SilentlyContinue
}
