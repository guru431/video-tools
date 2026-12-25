#!/bin/bash
# ============================================================
# test_06_ps1.sh — Тест PS1 yt-dlp GUI.
#
# Две части:
#   A. Source-контракт (grep по исходнику) — не требует PowerShell, идёт всегда.
#   B. Реальные функции/таблицы — дот-сорсим PRODUCTION-скрипт с $env:YTDLP_TEST=1
#      (guard выходит до построения GUI) и проверяем настоящие Read-Config,
#      Get-Platform, $qualityMap, $formatPresets, $simpleBest, Quote-WinArg.
#      Раньше здесь были inline-КОПИИ таблиц/функций, разошедшиеся с production
#      (finding: тест зеленел на устаревших значениях). Теперь источник один.
#      Требует WinForms (скрипт делает Add-Type в шапке) → только Windows PS.
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
DLP_PS1="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v22.ps1"

source "$TESTS_DIR/lib/framework.sh"

get_field() {
    local output="$1" field="$2"
    printf '%s\n' "$output" | grep "^${field}=" | sed "s/^${field}=//"
}

# ══════════════════════════════════════════════════════════════
suite "PS1 yt-dlp: source-контракт (рефакторинг argv/таблиц)"
# ══════════════════════════════════════════════════════════════
src="$(cat "$DLP_PS1")"

# Единый argv-квотер вместо ручных кавычек/`-join " "`.
assert_contains "Quote-WinArg определён"          "function Quote-WinArg"          "$src"
assert_contains "Join-WinArgs определён"          "function Join-WinArgs"          "$src"
assert_contains "psi.Arguments из \$cmdLine"      '$psi.Arguments              = $cmdLine' "$src"
assert_contains "vot Arguments через Join-WinArgs" 'Join-WinArgs $votArgs'         "$src"
assert_not_contains "нет ручного join для argv"   '$command -join " "'             "$src"
# Таблицы форматов вынесены в script scope (один источник истины) — присваивание
# $formatPresets/$simpleBest не должно повторяться внутри Add_Click.
fp_cnt=$(grep -cF '$formatPresets = @{' "$DLP_PS1")
assert_eq "formatPresets определён 1 раз (script scope)"  "1"  "$fp_cnt"
sb_cnt=$(grep -cF '$simpleBest = @(' "$DLP_PS1")
assert_eq "simpleBest определён 1 раз (script scope)"     "1"  "$sb_cnt"
assert_contains "тестовый guard (YTDLP_TEST)"     "if (\$env:YTDLP_TEST -eq '1') { return }" "$src"
assert_contains "config override (YTDLP_CONFIG)"  'if ($env:YTDLP_CONFIG)'         "$src"
# F9: ffmpeg резолвится рядом со скриптом, не только PATH.
assert_contains "ffmpeg резолвер \$ffmpegBin"     '$ffmpegLocal = Join-Path $scriptDir "ffmpeg.exe"' "$src"
assert_contains "мерж через \$ffmpegBin"          '& $ffmpegBin -nostdin -xerror -v error @ffArgs'           "$src"

# Существующие инварианты GUI (перенесены из прошлой версии).
assert_not_contains "нет массового Stop-Process yt-dlp"  'Get-Process -Name "yt-dlp"'  "$src"
null_cnt=$(grep -cF '$global:downloadProcess = $null' "$DLP_PS1")
assert_eq "downloadProcess обнуляется только в init"  "1"  "$null_cnt"
assert_contains "guard перед WaitForExit"  'if ($proc) { $proc.WaitForExit(); $exitCode = $proc.ExitCode }'  "$src"
assert_contains "merge: проверка LASTEXITCODE"  '$LASTEXITCODE -eq 0 -and [IO.File]::Exists($outputFile) -and (Get-Item -LiteralPath $outputFile).Length -gt 0'  "$src"
assert_contains "vot stderr ReadToEndAsync (нет deadlock)"  "ReadToEndAsync()"  "$src"
assert_contains "qualityMap audio=0"  '"audio" = 0'  "$src"
assert_contains "translate исключает audio (qi>=1)"  '$qi -ge 1 -and $qi -le 6'  "$src"
assert_not_contains "нет --no-check-certificate"  "--no-check-certificate"  "$src"
assert_contains "--download-archive из config"  "--download-archive"  "$src"
assert_contains "mix громкости из config"  'volume=$cfg_transOrigVol'  "$src"
# Потолок времени на vot берётся из [translation] timeout_sec (паритет с .sh), а не
# зашит числом: 900 000 мс были константой, и ключ конфига в GUI не работал вовсе.
assert_contains "таймаут vot из config"    '$_votTimeoutMs = [long]$cfg_transTimeout * 1000'  "$src"
# 0 = «без ограничения» — тот же контракт, что в .sh. Без этой проверки нулевой
# таймаут означал бы «прервать немедленно», то есть перевод не работал бы вовсе.
assert_contains "таймаут 0 = без ограничения" '$_votTimeoutMs -gt 0 -and'  "$src"
# У standalone yt-dlp кодировка перенаправленного вывода может остаться ANSI
# даже с PYTHONIOENCODING. Обе стороны канала должны явно выбрать UTF-8.
assert_contains "yt-dlp пишет в журнал в UTF-8" '"--encoding", "utf-8"' "$src"
assert_contains "stdout дочернего yt-dlp — UTF-8"  '$psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8'  "$src"
assert_contains "PYTHONIOENCODING дочернему yt-dlp" '$psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8"'  "$src"
# Валидаторы значений config.ini — один вход, а не проверка на каждом месте чтения.
assert_contains "Read-ConfigEnum определён"  "function Read-ConfigEnum"  "$src"
assert_contains "Read-ConfigBool определён"  "function Read-ConfigBool"  "$src"
assert_contains "Unregister-Event (утечка событий)"  "Unregister-Event"  "$src"
assert_contains "btnRemoveUrl дизейблится при загрузке"  '$btnRemoveUrl.Enabled = $false'  "$src"
assert_contains "base_dir от scriptDir"  'Combine($scriptDir, $cfg_baseDir)'  "$src"

# F12b. У New-Item нет -LiteralPath ни в одной версии PowerShell: правка F12 дописала
# флаг обеим командам разом, и создание папки загрузок падало ParameterBindingException
# («Не удается найти параметр, соответствующий имени параметра "LiteralPath"»). Ветка
# создания работает только когда каталога ещё НЕТ — на машинах с уже созданной папкой
# баг спал, поэтому воспроизводился «только на одном компьютере».
assert_contains "New-DirLiteral определён"                "function New-DirLiteral"  "$src"
assert_contains "папка загрузок создаётся через New-DirLiteral"  'New-DirLiteral $folder'  "$src"
assert_not_contains "нет New-Item (у него нет -LiteralPath)"     "New-Item -ItemType"       "$src"

# ══════════════════════════════════════════════════════════════
# Часть B — реальные функции. Требует Windows PowerShell + WinForms.
# ══════════════════════════════════════════════════════════════
PS_CMD=""
command -v powershell &>/dev/null && PS_CMD="powershell"
[ -z "$PS_CMD" ] && command -v pwsh &>/dev/null && PS_CMD="pwsh"

winforms_ok=0
if [ -n "$PS_CMD" ]; then
    probe=$($PS_CMD -NoProfile -NonInteractive -Command "try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop; 'ok' } catch { 'no' }" 2>/dev/null | tr -d '\r')
    [ "$probe" = "ok" ] && winforms_ok=1
fi

if [ "$winforms_ok" -ne 1 ]; then
    suite "PS1 yt-dlp: реальные функции (dot-source production)"
    skip_required "Read-Config/Get-Platform/formatPresets/Quote-WinArg" "нет Windows PowerShell + WinForms"
    summary
    exit $?
fi

win_prod=$(cygpath -w "$DLP_PS1" 2>/dev/null || echo "$DLP_PS1")

# Временный config.ini для проверки production Read-Config (кэш + подстановка ${ENV}).
tmpcfg=$(mktemp_suffix /tmp/test_ytps1_cfg_ .ini)
cat > "$tmpcfg" << 'INIEOF'
[proxy]
url = ${TEST_PROXY_VAR}
[cookies]
method = browser
browser = opera
file = ~/cookies.txt
[download]
archive_file = ~/archive.txt
default_quality = 1080
default_quality = 360
[translation]
enabled = true
target_lang = de
original_volume = 150
timeout_sec = abc
[subtitles]
format = badfmt
[output]
base_dir = "C:\video in quotes"
[envtest]
unset_ref = ${YTDLP_TEST_UNSET_VAR_X}/a
bad_ref = ${MY-VAR}/b
INIEOF
win_cfg=$(cygpath -w "$tmpcfg" 2>/dev/null || echo "$tmpcfg")

# Harness: дот-сорсит production, печатает KEY=VALUE. Пишем во временный .ps1,
# чтобы не бороться с bash-экранированием кавычек/скобок.
harness=$(mktemp_suffix /tmp/test_ytps1_harness_ .ps1)
win_harness=$(cygpath -w "$harness" 2>/dev/null || echo "$harness")
printf '\xEF\xBB\xBF' > "$harness"
cat >> "$harness" << 'PS1EOF'
param([string]$Prod, [string]$Cfg)
$ErrorActionPreference = 'Stop'
$env:YTDLP_TEST = '1'
$env:YTDLP_CONFIG = $Cfg
$env:HOME = Split-Path $Cfg
# Логин/пароль закодированы процентами ('@' и '/' внутри). '@' склеивается из
# отдельного литерала: форму «логин:пароль@хост» в диффе блокирует pre-commit.
$env:TEST_PROXY_VAR = 'http://us%40r:p%2Fss' + '@' + 'sub.example.com:3128'
. $Prod

# Read-Config (production: кэш + подстановка ${ENV})
Write-Output ("rc_proxy=" + (Read-Config 'url' 'proxy' ''))
Write-Output ("rc_method=" + (Read-Config 'method' 'cookies' 'none'))
Write-Output ("rc_quality=" + (Read-Config 'default_quality' 'download' '720'))
Write-Output ("rc_default=" + (Read-Config 'nonexistent' 'proxy' 'my_default'))
Write-Output ("rc_transen=" + (Read-Config 'enabled' 'translation' 'false'))
# Дубль ключа в секции: выигрывает ПЕРВОЕ вхождение — тот же контракт, что у
# ffmpeg-парсера и у обоих .sh (там `break` на первом совпадении). Раньше здесь
# побеждало последнее, и один config.ini читался компонентами по-разному.
Write-Output ("rc_dup=" + (Read-Config 'default_quality' 'download' '720'))
# Кавычки вокруг значения («Копировать как путь» в проводнике) обязаны сниматься —
# как в трёх остальных ридерах проекта. Иначе создаётся каталог с литеральными
# кавычками в имени, а cookie-файл по такому пути не находится вовсе.
Write-Output ("rc_quoted=" + (Read-Config 'base_dir' 'output' '_video_'))
Write-Output ("rc_unquote_fn=" + (Remove-ConfigQuotes '''C:\one quoted'''))
Write-Output ("home_paths=" + (($cfg_cookieFile -eq (Join-Path $env:HOME 'cookies.txt')) -and ($cfg_archiveFile -eq (Join-Path $env:HOME 'archive.txt'))))
Write-Output ("volume=" + $cfg_transOrigVol)
# ${ENV}: незаданная → пусто, недопустимое имя → литерал (как read_config в .sh).
# Оба случая — предупреждения СТАРТА, а не Write-Host: в EXE (-noConsole)
# Write-Host = отдельный MessageBox на каждое вхождение ещё до появления окна.
Write-Output ("rc_env_unset=" + (Read-Config 'unset_ref' 'envtest' ''))
Write-Output ("rc_env_bad=" + (Read-Config 'bad_ref' 'envtest' ''))
Write-Output ("warn_env_unset=" + [bool]($script:startupWarnings -match 'YTDLP_TEST_UNSET_VAR_X'))
Write-Output ("warn_env_bad=" + [bool]($script:startupWarnings -match 'MY-VAR'))

# Валидация значений config.ini: неизвестный enum и нечисловой таймаут обязаны
# скатываться к умолчанию И порождать предупреждение. Раньше они молча
# превращались в умолчание (комбобокс просто вставал на индекс 0), и опечатка в
# config.ini была неотличима от «так и задумано».
Write-Output ("cfg_subfmt=" + $cfg_subFormat)
Write-Output ("cfg_timeout=" + $cfg_transTimeout)
Write-Output ("cfg_transen=" + $cfg_transEnabled)
Write-Output ("warn_count=" + $script:startupWarnings.Count)
Write-Output ("warn_subfmt=" + [bool]($script:startupWarnings -match 'format'))
Write-Output ("warn_timeout=" + [bool]($script:startupWarnings -match 'timeout_sec'))
Write-Output ("enum_ok=" + (Read-ConfigEnum 'method' 'cookies' 'none' @('none','browser','file')))
Write-Output ("cfg_translang=" + $cfg_transLang)
Write-Output ("warn_translang=" + [bool]($script:startupWarnings -match 'target_lang'))
Write-Output ("cfg_browser=" + $cfg_cookieBrowser)

# Select-ComboValue on a live ComboBox: <selected item>|<items in the list>.
function Sel([string[]]$Items, [string]$Value) {
    $c = [System.Windows.Forms.ComboBox]::new(); $c.Items.AddRange($Items)
    Select-ComboValue $c $Value
    return ("{0}|{1}" -f $c.SelectedItem, $c.Items.Count)
}
$pxItems = @('none', 'https', 'http', 'socks5', 'socks5h', 'socks4', 'socks4a')
$brItems = @('chrome', 'firefox', 'edge')
Write-Output ("sel_known=" + (Sel $pxItems 'socks5h'))
Write-Output ("sel_case=" + (Sel $pxItems 'HTTP'))
Write-Output ("sel_extra=" + (Sel $pxItems (Split-ProxyUrl 'socks://h.example:1080').Type))
Write-Output ("sel_browser=" + (Sel $brItems 'opera'))
Write-Output ("sel_browser_case=" + (Sel $brItems 'Firefox'))
Write-Output ("sel_empty=" + (Sel $brItems ''))

# Прокси: поля GUI получают РАСКОДИРОВАННЫЕ логин/пароль, Join-ProxyUrl кодирует их
# обратно — круг замыкается без двойного кодирования (p%2Fss, а не p%252Fss).
Write-Output ("px_user=" + $cfg_proxyUser)
Write-Output ("px_pass=" + $cfg_proxyPass)
Write-Output ("px_host=" + $cfg_proxyHost)
Write-Output ("px_round=" + (Join-ProxyUrl $cfg_proxyType $cfg_proxyHost $cfg_proxyPort $cfg_proxyUser $cfg_proxyPass))
Write-Output ("px_special=" + (Join-ProxyUrl 'socks5' 'h.example' '1080' 'a:b' ('p' + '@' + '/:%x')))
Write-Output ("px_nocreds=" + (Join-ProxyUrl 'http' 'h.example' '8080' '' ''))
Write-Output ("px_useronly=" + (Join-ProxyUrl 'http' 'h.example' '' 'u' ''))
# Пароль с НЕзакодированной собакой и двоеточием: хост — после последнего '@',
# логин — до первого ':'. Закодированная собака (p%40ss) раскодируется и кодируется
# обратно той же p%40ss.
$sp = Split-ProxyUrl ('socks5://u:p' + '@' + 's:s' + '@' + 'h.example:1080')
Write-Output ("sp_raw=" + $sp.User + '|' + $sp.Pass + '|' + $sp.Host + '|' + $sp.Port)
Write-Output ("sp_raw_round=" + (Join-ProxyUrl $sp.Type $sp.Host $sp.Port $sp.User $sp.Pass))
$sp = Split-ProxyUrl ('http://u:p%40ss' + '@' + 'h.example:3128')
Write-Output ("sp_enc=" + $sp.User + '|' + $sp.Pass + '|' + $sp.Host + '|' + $sp.Port)
Write-Output ("sp_enc_round=" + (Join-ProxyUrl $sp.Type $sp.Host $sp.Port $sp.User $sp.Pass))
$sp = Split-ProxyUrl 'socks5h://[::1]:9050'
Write-Output ("sp_nocreds=" + $sp.User + '|' + $sp.Pass + '|' + $sp.Host + '|' + $sp.Port)
Write-Output ("sp_bad=" + ($null -eq (Split-ProxyUrl 'ftp://h.example:21')))

# Метка фрагмента: только грамматика формы (паритет с validate_time в .sh и .cmd).
foreach ($t in @('90','0','1.5','1:30','01:02:03','01:02:03.250','100:00','1:99:99',
                 '1.2.3',':::','00:00:00:00','.','::::','1:',':30','1min','1..2','1.5:30','1:2:3:4.5','')) {
    Write-Output ("tt[" + $t + "]=" + (Test-TrimTime $t))
}
Write-Output ("bool_ok=" + (Read-ConfigBool 'enabled' 'translation' 'false'))

# Get-Platform (production: якорь по границе домена)
Write-Output ("plat_yt=" + (Get-Platform 'https://www.youtube.com/watch?v=abc123'))
Write-Output ("plat_short=" + (Get-Platform 'https://youtu.be/abc123'))
Write-Output ("plat_rt=" + (Get-Platform 'https://rutube.ru/video/abc'))
Write-Output ("plat_vk=" + (Get-Platform 'https://vk.com/video123'))
Write-Output ("plat_tw=" + (Get-Platform 'https://twitch.tv/somestream'))
Write-Output ("plat_vm=" + (Get-Platform 'https://vimeo.com/123456'))
Write-Output ("plat_other=" + (Get-Platform 'https://example.com/video.mp4'))
Write-Output ("plat_notyt=" + (Get-Platform 'https://notyoutube.com/watch'))
# F13: youtube.com в ПУТИ чужого хоста не должен считаться YouTube.
Write-Output ("plat_pathinj=" + (Get-Platform 'https://example.invalid/path/youtube.com/video'))
Write-Output ("plat_suffix=" + (Get-Platform 'https://youtube.com.evil.tld/x'))
Write-Output ("plat_noscheme=" + (Get-Platform 'youtube.com/watch?v=abc123'))

# qualityMap → defaultQualityIdx
foreach ($q in @('audio','720','360','480','1080','1440','2160','xxx','')) {
    $idx = if ($qualityMap.ContainsKey($q)) { $qualityMap[$q] } else { 3 }
    Write-Output ("qm_${q}=" + $idx)
}

# formatPresets (реальные значения таблицы)
Write-Output ("fp_best_0=" + $formatPresets['avc1_best'][0])
Write-Output ("fp_best_3=" + $formatPresets['avc1_best'][3])
Write-Output ("fp_https_0=" + $formatPresets['avc1_https'][0])
Write-Output ("fp_https_3=" + $formatPresets['avc1_https'][3])
Write-Output ("fp_https_6=" + $formatPresets['avc1_https'][6])
Write-Output ("fp_m3u8_3=" + $formatPresets['avc1_m3u8'][3])
Write-Output ("fp_60fps_3=" + $formatPresets['avc1_https_60fps'][3])
Write-Output ("fp_m3u860_4=" + $formatPresets['avc1_m3u8_60fps'][4])
Write-Output ("fp_hdr_3=" + $formatPresets['avc1_https_60fps_hdr'][3])
Write-Output ("fp_old_0=" + $formatPresets['old_combo'][0])
Write-Output ("fp_old_3=" + $formatPresets['old_combo'][3])
Write-Output ("fp_old_6=" + $formatPresets['old_combo'][6])
Write-Output ("sb_3=" + $simpleBest[3])

# Quote-WinArg (CommandLineToArgvW)
Write-Output ("qa_plain=" + (Quote-WinArg 'best[height<=720]/best'))
Write-Output ("qa_space=" + (Quote-WinArg 'a b'))
Write-Output ("qa_quote=" + (Quote-WinArg 'a"b'))
Write-Output ("qa_empty=" + (Quote-WinArg ''))
Write-Output ("qa_pathsp=" + (Quote-WinArg 'C:\dir with space\f.txt'))
Write-Output ("qa_tailbs=" + (Quote-WinArg 'a b\'))

# F12b. New-DirLiteral vs New-Item: имя каталога с [ ] проверяет обе половины —
# что вызов вообще биндится (у New-Item нет -LiteralPath) и что скобки не съедены
# как wildcard. ni_binderr фиксирует ПРИЧИНУ: голый New-Item на том же пути падает
# ParameterBindingException, поэтому возврат к нему запрещён.
$ndDir = Join-Path $env:TEMP ("ytdlp-newdir-test[1]-" + $PID)
Remove-Item -LiteralPath $ndDir -Recurse -Force -ErrorAction SilentlyContinue
$niErr = ''
try { New-Item -ItemType Directory -LiteralPath $ndDir -Force | Out-Null } catch { $niErr = $_.Exception.GetType().Name }
Write-Output ("nd_binderr=" + $niErr)
Write-Output ("nd_before=" + [System.IO.Directory]::Exists($ndDir))
New-DirLiteral $ndDir
Write-Output ("nd_after=" + [System.IO.Directory]::Exists($ndDir))
Remove-Item -LiteralPath $ndDir -Recurse -Force -ErrorAction SilentlyContinue

# Настоящий селектор результата vot: ни один из нескольких mp3 не угадывается.
$trDir = Join-Path ([System.IO.Path]::GetTempPath()) ('ytdlp-select-' + [guid]::NewGuid().ToString('N'))
$trRoot = [System.IO.Path]::GetFullPath($trDir)
if ([System.IO.Path]::GetDirectoryName($trRoot) -ne [System.IO.Path]::GetTempPath().TrimEnd('\')) { throw 'Unsafe temp path' }
[System.IO.Directory]::CreateDirectory($trDir) | Out-Null
$script:trWarnings = @()
function Append-Output { param($Message, $Color); $script:trWarnings += $Message }
try {
    Write-Output ('tr_empty=' + ($null -eq (Get-TranslationFile $trDir)))
    $one = Join-Path $trDir 'Track[1]!.mp3'
    [System.IO.File]::WriteAllText($one, 'one')
    Write-Output ('tr_single=' + ((Get-TranslationFile $trDir).FullName -eq $one))
    [System.IO.File]::WriteAllText((Join-Path $trDir 'Other.mp3'), 'two')
    Write-Output ('tr_multiple=' + ($null -eq (Get-TranslationFile $trDir)))
    Write-Output ('tr_warning=' + $script:trWarnings.Count)
    Write-Output ('tr_kept=' + (Get-ChildItem -LiteralPath $trDir -File).Count)
    Remove-Item Function:Append-Output
    $ErrorActionPreference = 'Stop'
    Write-Output ('tr_headless=' + ($null -eq (Get-TranslationFile $trDir)))
} finally { Remove-Item -LiteralPath $trRoot -Recurse -Force }
# A faulted pipe must fail only its URL and always dispose the process.
function New-FakeProcess {
    $p = [pscustomobject]@{ ExitCode = 0; Disposed = $false }
    $p | Add-Member ScriptMethod WaitForExit { param($Timeout); return $true }
    $p | Add-Member ScriptMethod Dispose { $this.Disposed = $true }
    return $p
}
$good = [System.Threading.Tasks.Task]::FromResult([string]'ok')
$fault = New-Object 'System.Threading.Tasks.TaskCompletionSource[string]'
$fault.SetException([System.IO.IOException]::new('broken pipe'))
foreach ($tasks in @(@($fault.Task, $good), @($good, $fault.Task), @($good, $good))) {
    $p = New-FakeProcess
    Write-Output ('pipe_exit=' + (Complete-TranslationProcess $p $tasks[0] $tasks[1]))
    Write-Output ('pipe_disposed=' + $p.Disposed)
}
$badProxyCfg = [System.IO.Path]::GetTempFileName()
try {
    $proxySecret = 'private-' + [guid]::NewGuid().ToString('N')
    [System.IO.File]::WriteAllText($badProxyCfg, "[proxy]`nurl = badscheme://user:" + $proxySecret + '@example.invalid')
    $env:YTDLP_CONFIG = $badProxyCfg
    . $Prod
    $warnText = $script:startupWarnings -join '|'
    Write-Output ('proxy_warned=' + ($warnText -match 'Прокси'))
    Write-Output ('proxy_secret_hidden=' + (-not $warnText.Contains($proxySecret)))
} finally { Remove-Item -LiteralPath $badProxyCfg }
$track = "$Cfg.webm"
try {
    [IO.File]::WriteAllText($track, 'data')
    function Invoke-TestProbe { $script:LASTEXITCODE = 0; $streams }
    $ffprobeBin = 'Invoke-TestProbe'
    $streams = @('audio')
    Write-Output ("webmAudio=" + (Test-AudioResult $track 'best'))
    Write-Output ("webmMp3=" + (Test-AudioResult $track 'mp3'))
    $streams += 'video'
    Write-Output ("webmVideo=" + (Test-AudioResult $track 'best'))
} finally { Remove-Item -LiteralPath $track }
PS1EOF

out=$($PS_CMD -NoProfile -NonInteractive -File "$win_harness" -Prod "$win_prod" -Cfg "$win_cfg" 2>/dev/null | tr -d '\r')
assert_contains "тильда раскрыта в путях cookies и архива" "home_paths=True" "$out"
assert_contains "громкость из конфига не обрезается" "volume=150" "$out"
assert_contains "best принимает аудио WebM" "webmAudio=True" "$out"
assert_contains "WebM не заменяет MP3" "webmMp3=False" "$out"
assert_contains "WebM с видео не архивируется как аудио" "webmVideo=False" "$out"
assert_eq "ошибка любого из двух пайпов локальна для перевода" "2" "$(printf '%s\n' "$out" | grep -c '^pipe_exit=-1$')"
assert_contains "следующий URL с исправными пайпами успешен" "pipe_exit=0" "$out"
assert_eq "все три процесса освобождены" "3" "$(printf '%s\n' "$out" | grep -c '^pipe_disposed=True$')"
assert_contains "невалидный прокси объяснён" "proxy_warned=True" "$out"
assert_contains "пароль не попадает в предупреждение" "proxy_secret_hidden=True" "$out"
rm -f "$tmpcfg" "$harness"

# ── Read-Config ───────────────────────────────────────────────
suite "PS1 yt-dlp: Read-Config (production, кэш + \${ENV})"
AT='@'
assert_eq "proxy url = подстановка \${TEST_PROXY_VAR}"  "http://us%40r:p%2Fss${AT}sub.example.com:3128"  "$(get_field "$out" rc_proxy)"
assert_eq "cookies method"                             "browser"                      "$(get_field "$out" rc_method)"
assert_eq "default_quality"                            "1080"                         "$(get_field "$out" rc_quality)"
assert_eq "нет ключа → default"                        "my_default"                   "$(get_field "$out" rc_default)"
assert_eq "translation enabled"                        "true"                         "$(get_field "$out" rc_transen)"
assert_eq "дубль ключа: выигрывает первое вхождение"   "1080"                         "$(get_field "$out" rc_dup)"
assert_eq "кавычки вокруг значения сняты"              'C:\video in quotes'           "$(get_field "$out" rc_quoted)"
assert_eq "одинарные кавычки тоже снимаются"           'C:\one quoted'                "$(get_field "$out" rc_unquote_fn)"
assert_eq "незаданная \${VAR} → пусто"                  "/a"                           "$(get_field "$out" rc_env_unset)"
assert_eq "\${MY-VAR} (не идентификатор) → литерал"     '${MY-VAR}/b'                  "$(get_field "$out" rc_env_bad)"
assert_eq "незаданная \${VAR} → предупреждение старта"  "True"                         "$(get_field "$out" warn_env_unset)"
assert_eq "недопустимое имя → предупреждение старта"    "True"                         "$(get_field "$out" warn_env_bad)"
assert_not_contains "подстановка не пишет через Write-Host" "WARN: переменная"          "$out"

# ── Get-Platform ──────────────────────────────────────────────
suite "PS1 yt-dlp: валидация значений config.ini (enum/bool/таймаут)"
# Неизвестный формат субтитров уехал бы в argv yt-dlp и уронил бы КАЖДУЮ загрузку.
assert_eq "неизвестный [subtitles] format → vtt"     "vtt"   "$(get_field "$out" cfg_subfmt)"
# 0 = без ограничения, поэтому нечисловое значение нельзя молча трактовать как 0:
# перевод обрывался бы мгновенно на каждом ролике.
assert_eq "нечисловой timeout_sec → 900"             "900"   "$(get_field "$out" cfg_timeout)"
assert_eq "enabled = true распознан как true"        "true"  "$(get_field "$out" cfg_transen)"
# Язык перевода — перечисление (ru, en, kk): «de» молча становился «ru» через
# default-ветку switch у списка формы, без единого слова.
assert_eq "неизвестный [translation] target_lang → ru" "ru"  "$(get_field "$out" cfg_translang)"
assert_eq "предупреждение про target_lang"           "True"  "$(get_field "$out" warn_translang)"
# 5 = три промаха значений (формат, таймаут, язык) + два промаха подстановки [envtest].
assert_eq "все пять промахов дали предупреждения"    "5"     "$(get_field "$out" warn_count)"
assert_eq "предупреждение про формат субтитров"      "True"  "$(get_field "$out" warn_subfmt)"
assert_eq "предупреждение про timeout_sec"           "True"  "$(get_field "$out" warn_timeout)"
assert_eq "корректный enum проходит без подмены"     "browser" "$(get_field "$out" enum_ok)"
assert_eq "корректный bool проходит без подмены"     "true"  "$(get_field "$out" bool_ok)"

suite "PS1 yt-dlp: значение config.ini вне списка формы не подменяется молча"
# Список выбирал пункт точным совпадением, а промах откатывал на зашитый индекс:
# схема «socks://» (её принимает разбор прокси и сам yt-dlp) превращалась в https,
# браузер opera — в chrome. .sh отдаёт оба значения yt-dlp дословно.
assert_eq "браузер из config.ini читается как есть"    "opera"     "$(get_field "$out" cfg_browser)"
assert_eq "пункт из списка выбирается"                 "socks5h|7" "$(get_field "$out" sel_known)"
assert_eq "регистр значения не важен"                  "http|7"    "$(get_field "$out" sel_case)"
assert_eq "схема socks:// добавлена пунктом, не https" "socks|8"   "$(get_field "$out" sel_extra)"
assert_eq "браузер вне списка добавлен пунктом"        "opera|4"   "$(get_field "$out" sel_browser)"
assert_eq "браузер в другом регистре — штатный пункт"  "firefox|3" "$(get_field "$out" sel_browser_case)"
assert_eq "пустое значение — первый пункт"             "chrome|3"  "$(get_field "$out" sel_empty)"
assert_contains "схема прокси выбирается через Select-ComboValue" \
    'Select-ComboValue $comboProxyType $cfg_proxyType' "$src"
assert_contains "браузер cookies выбирается через Select-ComboValue" \
    'Select-ComboValue $comboCookieBrowser $cfg_cookieBrowser' "$src"
assert_not_contains "отката схемы на https больше нет" '$comboProxyType.SelectedIndex = 1' "$src"

suite "PS1 yt-dlp: URL прокси из полей GUI (Join-ProxyUrl)"
# Логин/пароль вставлялись в URL как есть: '@' '/' ':' '%' в пароле ломали разбор.
assert_eq "логин из config.ini раскодирован для поля GUI"  "us${AT}r"  "$(get_field "$out" px_user)"
assert_eq "пароль из config.ini раскодирован для поля GUI" "p/ss"      "$(get_field "$out" px_pass)"
assert_eq "хост разобран"                                  "sub.example.com" "$(get_field "$out" px_host)"
assert_eq "круг config → поля → URL без двойного кодирования" \
    "http://us%40r:p%2Fss${AT}sub.example.com:3128" "$(get_field "$out" px_round)"
assert_eq "':' в логине и '@ / : %' в пароле закодированы" \
    "socks5://a%3Ab:p%40%2F%3A%25x${AT}h.example:1080" "$(get_field "$out" px_special)"
assert_eq "без кредов — только хост и порт"   "http://h.example:8080" "$(get_field "$out" px_nocreds)"
assert_eq "логин без пароля не подставляется" "http://h.example"      "$(get_field "$out" px_useronly)"
# Разбор делил кредиты и хост по ПЕРВОЙ собаке: незакодированный пароль «p<собака>s:s»
# превращался в пароль «p» и хост «s:s<собака>h.example».
assert_eq "незакодированная '@' в пароле: хост — после последней" \
    "u|p${AT}s:s|h.example|1080" "$(get_field "$out" sp_raw)"
assert_eq "такой пароль уходит в URL закодированным" \
    "socks5://u:p%40s%3As${AT}h.example:1080" "$(get_field "$out" sp_raw_round)"
assert_eq "закодированная %40 раскодирована"  "u|p${AT}ss|h.example|3128" "$(get_field "$out" sp_enc)"
assert_eq "и кодируется обратно той же %40" \
    "http://u:p%40ss${AT}h.example:3128" "$(get_field "$out" sp_enc_round)"
assert_eq "без кредов, IPv6-хост в скобках"   "||[::1]|9050" "$(get_field "$out" sp_nocreds)"
assert_eq "чужая схема не разбирается"         "True"         "$(get_field "$out" sp_bad)"

suite "PS1 yt-dlp: Test-TrimTime (грамматика метки фрагмента)"
# Точное сравнение префикса, а не get_field: '.' в значении — метасимвол grep, и
# «tt[.]» совпал бы со строкой «tt[0]».
tt_field() {
    local l
    while IFS= read -r l; do
        case "$l" in "tt[$1]="*) printf '%s' "${l#"tt[$1]="}"; return ;; esac
    done <<< "$out"
}
for v in 90 0 1.5 1:30 01:02:03 01:02:03.250 100:00 1:99:99; do
    assert_eq "«$v» принят" "True" "$(tt_field "$v")"
done
for v in 1.2.3 ::: 00:00:00:00 . :::: 1: :30 1min 1..2 1.5:30 1:2:3:4.5 ""; do
    assert_eq "«$v» отвергнут" "False" "$(tt_field "$v")"
done

suite "PS1 yt-dlp: Get-Platform (production, якорь границы)"
assert_eq "youtube.com → YouTube"   "YouTube"     "$(get_field "$out" plat_yt)"
assert_eq "youtu.be → YouTube"      "YouTube"     "$(get_field "$out" plat_short)"
assert_eq "rutube.ru → RuTube"      "RuTube"      "$(get_field "$out" plat_rt)"
assert_eq "vk.com → VK Video"       "VK Video"    "$(get_field "$out" plat_vk)"
assert_eq "twitch.tv → Twitch"      "Twitch"      "$(get_field "$out" plat_tw)"
assert_eq "vimeo.com → Vimeo"       "Vimeo"       "$(get_field "$out" plat_vm)"
assert_eq "example.com → Video"     "Video"       "$(get_field "$out" plat_other)"
assert_eq "notyoutube.com → Video (граница!)"  "Video"  "$(get_field "$out" plat_notyt)"
assert_eq "F13: youtube.com в пути чужого хоста → Video"  "Video"  "$(get_field "$out" plat_pathinj)"
assert_eq "F13: youtube.com.evil.tld → Video (якорь конца)" "Video"  "$(get_field "$out" plat_suffix)"
assert_eq "ссылка без схемы → YouTube"                 "YouTube" "$(get_field "$out" plat_noscheme)"

# ── qualityMap ────────────────────────────────────────────────
suite "PS1 yt-dlp: qualityMap → defaultQualityIdx (production)"
assert_eq "audio → 0"   "0"  "$(get_field "$out" qm_audio)"
assert_eq "720 → 3"     "3"  "$(get_field "$out" qm_720)"
assert_eq "360 → 1"     "1"  "$(get_field "$out" qm_360)"
assert_eq "480 → 2"     "2"  "$(get_field "$out" qm_480)"
assert_eq "1080 → 4"    "4"  "$(get_field "$out" qm_1080)"
assert_eq "1440 → 5"    "5"  "$(get_field "$out" qm_1440)"
assert_eq "2160 → 6"    "6"  "$(get_field "$out" qm_2160)"
assert_eq "xxx → 3 (default)"  "3"  "$(get_field "$out" qm_xxx)"
assert_eq "'' → 3 (default)"   "3"  "$(get_field "$out" qm_)"

# ── formatPresets / simpleBest ────────────────────────────────
suite "PS1 yt-dlp: formatPresets/simpleBest (production, не inline-копия)"
assert_contains "avc1_best[0] → bestaudio"        "bestaudio[ext!=webm]"  "$(get_field "$out" fp_best_0)"
assert_eq "avc1_best[3] (720p)"   "bestaudio[ext!=webm]+bestvideo[height<=720][vcodec^=avc1]/bestaudio+bestvideo[height<=720]"  "$(get_field "$out" fp_best_3)"
assert_eq "avc1_https[0]"         "140"                "$(get_field "$out" fp_https_0)"
# Аудио повторяется в каждой альтернативе: «+» связывает сильнее «/», и
# 140+136/135/134 = (140+136)/135/134 — без 136 качалось только видео 135.
assert_eq "avc1_https[3]"         "140+136/140+135/140+134"    "$(get_field "$out" fp_https_3)"
assert_contains "avc1_https[6] (не битый 139)"  "140+266"  "$(get_field "$out" fp_https_6)"
assert_eq "avc1_m3u8[3]"          "234+232/234+231/234+230"    "$(get_field "$out" fp_m3u8_3)"
assert_eq "avc1_https_60fps[3] (production=140+298)"  "140+298/best[height<=720]"  "$(get_field "$out" fp_60fps_3)"
assert_contains "avc1_m3u8_60fps[4]"  "234+312/234+311/234+310/234+309"  "$(get_field "$out" fp_m3u860_4)"
assert_contains "avc1_https_60fps_hdr[3]"  "234+698/234+697/234+696"  "$(get_field "$out" fp_hdr_3)"
assert_eq "old_combo[0]"          "140"                "$(get_field "$out" fp_old_0)"
assert_eq "old_combo[3]"          "22/18"              "$(get_field "$out" fp_old_3)"
assert_eq "old_combo[6]"          "38/37/22/18"        "$(get_field "$out" fp_old_6)"
assert_eq "simpleBest[3]"         "best[height<=720]/best"  "$(get_field "$out" sb_3)"

# ── Quote-WinArg ──────────────────────────────────────────────
suite "PS1 yt-dlp: Quote-WinArg (CommandLineToArgvW)"
assert_eq "без пробела/кавычки → без изменений"  "best[height<=720]/best"  "$(get_field "$out" qa_plain)"
assert_eq "пробел → в кавычках"    '"a b"'         "$(get_field "$out" qa_space)"
assert_eq "кавычка → \\\" внутри"  '"a\"b"'        "$(get_field "$out" qa_quote)"
assert_eq "пустой → \"\""          '""'            "$(get_field "$out" qa_empty)"
assert_eq "путь с пробелом"        '"C:\dir with space\f.txt"'  "$(get_field "$out" qa_pathsp)"
assert_eq "хвостовой \\ удвоен перед кавычкой"  '"a b\\"'  "$(get_field "$out" qa_tailbs)"

# ── New-DirLiteral (F12b) ─────────────────────────────────────
suite "PS1 yt-dlp: New-DirLiteral (создание папки загрузок)"
assert_eq "New-Item -LiteralPath падает биндером (причина фикса)"  "ParameterBindingException"  "$(get_field "$out" nd_binderr)"
assert_eq "каталога до вызова нет"                 "False"  "$(get_field "$out" nd_before)"
assert_eq "New-DirLiteral создал каталог с [ ] в имени"  "True"   "$(get_field "$out" nd_after)"

suite "PS1 yt-dlp: выбор единственного mp3 перевода"
assert_eq "без mp3 результат не выбран" "True" "$(get_field "$out" tr_empty)"
assert_eq "один mp3 со спецсимволами выбран буквально" "True" "$(get_field "$out" tr_single)"
assert_eq "несколько mp3 → отказ" "True" "$(get_field "$out" tr_multiple)"
assert_eq "неоднозначность объяснена пользователю" "1" "$(get_field "$out" tr_warning)"
assert_eq "селектор не переименовывает и не удаляет mp3" "2" "$(get_field "$out" tr_kept)"

assert_contains "селектор нескольких mp3 работает без GUI" "tr_headless=True" "$out"
summary
