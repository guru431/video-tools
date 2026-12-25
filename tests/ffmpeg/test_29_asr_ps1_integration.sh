#!/bin/bash
# ============================================================
# test_29_asr_ps1_integration.sh — режим распознавания сквозь настоящий
# FFmpeg_Converter_script.ps1: мок ffmpeg.cmd и подменённый Invoke-AsrCurl,
# настоящие выборка входов, зеркало подпапок, пропуск готового, конфликт
# выходов, исходы «файл / прогон», части, сводка и код возврата. Те же
# сценарии, что test_28 для .sh: файловый цикл .ps1 — основной путь в
# Windows (GUI и EXE). Один процесс PowerShell на сценарий: воркер кончается exit.
# Harness передаёт код воркера процессу так же, как FFmpeg_Converter_run_v22.ps1
# (`exit` дот-сорснутого скрипта под -File иначе даёт 0); последний сюит
# проверяет код возврата самого run_v22.ps1.
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
source "$TESTS_DIR/lib/framework.sh"

PS_BIN=""
for _c in powershell.exe powershell; do
    command -v "$_c" >/dev/null 2>&1 && PS_BIN="$_c" && break
done
# Мок ffmpeg для воркера .ps1 — это .cmd: вне Windows его не запустить.
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) ;; *) PS_BIN="" ;; esac
if [ -z "$PS_BIN" ]; then
    suite "ASR PS1: сквозной прогон воркера"
    skip_required "сквозной прогон воркера .ps1" "нужен Windows PowerShell (мок ffmpeg — .cmd)"
    summary
    exit 0
fi

_w() { cygpath -w "$1" 2>/dev/null || echo "$1"; }
FIX="$TESTS_DIR/fixtures/asr"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/test_asr_ps1int_XXXXXX")"
IN="$WORK/in"; OUT="$WORK/out"
HARNESS="$(mktemp_suffix "${TMPDIR:-/tmp}/asr_ps1int_" .ps1)"

# Harness ASCII-only: пишется без BOM, а PowerShell 5.1 читает такой файл в ANSI.
cat > "$HARNESS" <<'PSEOF'
param([string]$Module, [string]$Worker, [string]$MockFf, [string]$Fix, [string]$In, [string]$Out, [string]$Overwrite = 'no')
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$folder_sources = $In; $folder_destination = $Out
$audio_only = 'no'; $merge_files = 'no'; $create_frame = 'no'; $copy_codecs = 'no'
$extract_audio_copy = 'no'; $overwrite_existing = $Overwrite
$multithreads = ':+:4'; $parallel_files = ':-:1'
$audio_codec = ':+:aac'; $audio_number_channels = ':+:2'; $audio_bitrate = ':+:128'
$audio_sampling_rate = ':+:48000'; $audio_normalize = ':-:loudnorm'
$video_codec = ':+:libx264'; $video_resolution = ':-:1280x720'; $video_bitrate = ':-:3000'
$video_number_frames = ':-:30'; $video_rotation = ':-:2'; $video_subtitles = ':-:burn'
$video_quality = ':+:23'; $keep_aspect_ratio = ':+:yes'; $output_container = ':+:mp4'
$hw_accel = ':-:intel'; $gpu_preset = ':-:p5'; $gpu_tune = ':-:hq'; $gpu_rc = ':-:vbr'
$playback_speed = ':-:1.0'
$start_coding = ':-:01-00-00'; $length_coding = ':-:00-05-00'; $split_by_silence = 'no'
$silence_duration = '2.0'; $silence_threshold = '-30dB'
$ffmpeg = $MockFf; $save_old_extension = 'no'
$format_files_in = 'mp4,mkv,avi'; $subtitles_style = ''
$dry_run = 'no'; $enable_log = 'no'; $log_file = (Join-Path $Out 'x.log')
$remote_enabled = 'no'; $remote_endpoint = ''; $remote_api_key = ''
$remote_api_key_command = ''; $remote_prefer = 'auto'; $remote_wait_timeout = '1800'
$remote_stall_timeout = '900'; $remote_on_failure = 'abort'
$asr_enabled = 'yes'; $asr_endpoint = 'https://asr.example:30010'; $asr_api_key = 'int-secret-key'
$asr_api_key_command = ''; $asr_pinned_pubkey = ''; $asr_language = 'ru'; $asr_diarize = 'yes'; $asr_num_speakers = ''
# Conversion settings that used to stop the run before the first file, though ASR does not use them.
if ($env:ASR_T_BADCONV) { $start_coding = ':+:1:00:00'; $length_coding = ':+:00-00-00'; $playback_speed = ':+:0'; $output_container = ':+:webm' }
# A key with a line feed (from ${ASR_API_KEY}): refused before the first request.
if ($env:ASR_T_CTLKEY) { $asr_api_key = "k1`noutput = x" }
. $Module
# The network: limits from the fixture; transcription answers with ASR_T_CODE.
# A pressed Stop (GUI cancel file) is honoured like the real Invoke-AsrCurl does.
function Invoke-AsrCurl {
    param([string]$Dir, [string[]]$CurlArgs)
    $url = $CurlArgs[-1]
    Add-Content -LiteralPath $env:ASR_T_LOG -Value $url
    if ($script:AsrCancelCheck -and (& $script:AsrCancelCheck)) { return [pscustomobject]@{ Rc = -1; Code = '000'; Err = 'cancelled'; Cancelled = $true } }
    $i = [array]::IndexOf($CurlArgs, '-o')
    $o = Join-Path $Dir $CurlArgs[$i + 1]
    if ($url -like '*/speech/limits') {
        [System.IO.File]::WriteAllText($o, [System.IO.File]::ReadAllText((Join-Path $Fix 'limits.json')).Replace('524288000','0'))
        return [pscustomobject]@{ Rc = 0; Code = '200'; Err = ''; Cancelled = $false }
    }
    $code = $env:ASR_T_CODE
    $body = if ($code -eq '200') { [System.IO.File]::ReadAllText((Join-Path $Fix 'basic.json')) } else { '{"detail":"bad-thing"}' }
    [System.IO.File]::WriteAllText($o, $body)
    # Stop pressed while the first part was being recognised.
    if ($env:ASR_T_CANCEL_AFTER_POST) { [System.IO.File]::WriteAllText($env:FFMPEG_GUI_CANCEL_FILE, '') }
    return [pscustomobject]@{ Rc = 0; Code = $code; Err = ''; Cancelled = $false }
}
$global:LASTEXITCODE = 0
. $Worker
exit $LASTEXITCODE
PSEOF

# RUN_OUT ← вывод воркера, RUN_RC ← код процесса; $1 — HTTP-код распознавания,
# $2 — overwrite_existing, $3 — каталог назначения (по умолчанию $OUT).
run_ps() {
    local code="$1" ow="${2:-no}" out="${3:-$OUT}"
    ASR_T_CODE="$code" ASR_T_LOG="$(_w "$WORK/curl.log")" MOCK_FFMPEG_LOG="$WORK/ff.log" \
    FFCONV_ASR_NOW="2026-10-02 12:00" ASR_RETRY_WAIT=0 \
        "$PS_BIN" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(_w "$HARNESS")" \
        -Module "$(_w "$PROJECT_DIR/ffmpeg/asr_client.ps1")" -Worker "$(_w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")" \
        -MockFf "$(_w "$TESTS_DIR/mocks/ffmpeg.cmd")" -Fix "$(_w "$FIX")" \
        -In "$(_w "$IN")" -Out "$(_w "$out")" -Overwrite "$ow" > "$WORK/run.raw" 2>&1 < /dev/null
    RUN_RC=$?
    RUN_OUT="$(tr -d '\r' < "$WORK/run.raw")"
}
reset_dirs() { rm -rf "$IN" "$OUT" "$WORK/ff.log" "$WORK/curl.log"; mkdir -p "$IN" "$OUT"; }
posts() { POSTS=0; [ -f "$WORK/curl.log" ] && POSTS="$(grep -c 'speech/transcriptions' "$WORK/curl.log")"; }

# ══════════════════════════════════════════════════════════════
suite "ASR: неполная пара защищена до отправки"
for ext in txt asr.json; do
    reset_dirs; : > "$IN/a.mp4"
    printf manual > "$OUT/a.$ext"
    run_ps 200
    posts
    assert_eq "одиночный $ext не изменён" manual "$(<"$OUT/a.$ext")"
    assert_eq "одиночный $ext: нет отправки" 0 "$POSTS"
    assert_eq "одиночный $ext: явный отказ" 1 "$RUN_RC"
    if [ "$ext" = asr.json ]; then assert_contains "подсказка восстановления" "--asr-restore" "$RUN_OUT"; fi
done

suite "ASR PS1: файл целиком — кириллица и пробел, зеркало подпапки"
# ══════════════════════════════════════════════════════════════
reset_dirs; mkdir -p "$IN/sub"; : > "$IN/sub/Встреча 1.mp4"
run_ps 200
assert_contains "ошибок нет" "Ошибки:      0" "$RUN_OUT"
assert_eq "код возврата 0" "0" "$RUN_RC"
_txt="$OUT/sub/Встреча 1.txt"
assert_file_exists "расшифровка в зеркале подпапки" "$_txt"
assert_eq "шапка называет исходный файл" "# Расшифровка: Встреча 1.mp4" "$(head -1 "$_txt" 2>/dev/null)"
assert_eq "остальное — как у фикстуры" "$(tail -n +2 "$FIX/basic.txt")" "$(tail -n +2 "$_txt" 2>/dev/null)"
assert_eq "сырой ответ сохранён" "$(cat "$FIX/basic.json")" "$(cat "$OUT/sub/Встреча 1.asr.json" 2>/dev/null)"
posts; assert_eq "один запрос" "1" "$POSTS"
assert_contains "сводка" "Опубликовано результатов: 1" "$RUN_OUT"
assert_not_contains "ключ не печатается" "int-secret-key" "$RUN_OUT"
assert_empty "временных файлов в назначении нет" "$(find "$OUT" -name '.ffconv-partial-*')"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: готовое пропускается; overwrite_existing = yes — пересчёт"
# ══════════════════════════════════════════════════════════════
rm -f "$WORK/curl.log"
run_ps 200
assert_contains "повтор — ошибок нет" "Ошибки:      0" "$RUN_OUT"
assert_contains "пропуск назван" "расшифровка уже есть" "$RUN_OUT"
posts; assert_eq "повтор не отправляет запись" "0" "$POSTS"
rm -f "$WORK/curl.log"
run_ps 200 yes
posts; assert_eq "overwrite — запрос снова" "1" "$POSTS"
assert_contains "overwrite — ошибок нет" "Ошибки:      0" "$RUN_OUT"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: два входа на один .txt"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/x.MP4"; : > "$IN/x.mkv"
run_ps 200
assert_contains "коллизия — одна ошибка" "Ошибки:      1" "$RUN_OUT"
assert_eq "коллизия — код 1" "1" "$RUN_RC"
assert_contains "конфликт назван" "конфликт выходов" "$RUN_OUT"
posts; assert_eq "отправлен только первый" "1" "$POSTS"
assert_contains "байтовый порядок: x.MP4 обрабатывается первым" "x.MP4" "$(cat "$WORK/ff.log")"
# Регистр — как у карты коллизий конвертера: на Windows X.txt и x.txt один файл.
reset_dirs; : > "$IN/X.mp4"; : > "$IN/x.mkv"
run_ps 200
assert_contains "Windows: X.txt и x.txt — конфликт" "конфликт выходов" "$RUN_OUT"
# На Linux — два разных файла. Сквозным прогоном на NTFS этого не показать: там это
# ОДИН файл, а GetFullPath под 8.3-путём (~ в TEMP раннера CI) ещё и отдаёт регистр,
# который уже лежит на диске. Поэтому — сами функции воркера, взятые разбором AST;
# что распознавание зовёт именно их, сверяется по исходнику.
_ck_ps="$(mktemp_suffix "${TMPDIR:-/tmp}/asr_ck_" .ps1)"
cat > "$_ck_ps" <<'PSEOF'
param([string]$Worker, [string]$StateModule)
. $StateModule
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Worker, [ref]$null, [ref]$null)
foreach ($name in 'Get-CollisionKey', 'New-CollisionMap', 'Get-CanonPath', 'Get-RelDir', 'Get-InputPathOrder') {
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { Write-Output "NOFUNC=$name"; exit 1 }
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Test-Clash { $m = New-CollisionMap; $m[(Get-CollisionKey '/out/x.txt')] = $true; return $m.ContainsKey((Get-CollisionKey '/out/X.txt')) }
Write-Output ("WIN=" + (Test-Clash))
$IsLinux = $true
Write-Output ("LINUX=" + (Test-Clash))
$_sep = [IO.Path]::DirectorySeparatorChar
$canon_sources = Get-CanonPath 'C:\data\in'
$pathComparison = [StringComparison]::Ordinal
Write-Output ("REL_OWN=" + (Get-RelDir 'C:\data\in\sub'))
Write-Output ("REL_OTHER=" + (Get-RelDir 'C:\data\IN\sub'))
$bmp = [string][char]0xe000
$supplementary = [char]::ConvertFromUtf32(0x10000)
$files = @(
    [pscustomobject]@{ FullName = "C:\data\$supplementary.mp4"; Name = 'supplementary' }
    [pscustomobject]@{ FullName = "C:\data\$bmp.mp4"; Name = 'bmp' }
)
Write-Output ("UNICODE=" + (Get-InputPathOrder $files)[0].Name)
PSEOF
_ck_out="$("$PS_BIN" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(_w "$_ck_ps")" \
    -Worker "$(_w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")" \
    -StateModule "$(_w "$PROJECT_DIR/ffmpeg/state_paths.ps1")" 2>&1 | tr -d '\r')"
rm -f "$_ck_ps"
assert_contains "Windows: ключи X.txt и x.txt совпадают" "WIN=True" "$_ck_out"
assert_contains "Linux: ключи X.txt и x.txt различны" "LINUX=False" "$_ck_out"
assert_contains "относительная подпапка своего корня" 'REL_OWN=\sub\' "$_ck_out"
assert_contains "корень с другим регистром не вычитается" 'REL_OTHER=\' "$(printf '%s\n' "$_ck_out" | grep -Fx 'REL_OTHER=\')"
assert_contains "BMP сортируется перед дополнительными кодовыми точками" "UNICODE=bmp" "$_ck_out"
_asr_src="$(cat "$PROJECT_DIR/ffmpeg/asr_client.ps1")"
assert_contains "распознавание: карта — New-CollisionMap" '$script:AsrClaimed = New-CollisionMap' "$_asr_src"
assert_contains "распознавание: ключ — Get-CollisionKey" '$claim = Get-CollisionKey (Get-CanonPath $outTxt)' "$_asr_src"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: ключ с переводом строки — отказ до первого запроса"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/a.mp4"
ASR_T_CTLKEY=1 run_ps 200
assert_eq "код 1" "1" "$RUN_RC"
assert_contains "причина названа" "ключ содержит управляющие символы" "$RUN_OUT"
assert_empty "сервер не опрашивался" "$(cat "$WORK/curl.log" 2>/dev/null)"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: 400 — провален файл, прогон продолжается"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/a.mp4"; : > "$IN/b.mp4"
run_ps 400
assert_contains "две ошибки" "Ошибки:      2" "$RUN_OUT"
assert_eq "код 1" "1" "$RUN_RC"
posts; assert_eq "оба файла отправлены" "2" "$POSTS"
assert_contains "detail дословно" "HTTP 400: bad-thing" "$RUN_OUT"
assert_not_contains "прогон не останавливался" "Остановлено:" "$RUN_OUT"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: 401 — прогон остановлен, остаток не тронут"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/a.mp4"; : > "$IN/b.mp4"
run_ps 401
assert_contains "одна ошибка" "Ошибки:      1" "$RUN_OUT"
assert_eq "код 1" "1" "$RUN_RC"
posts; assert_eq "только один запрос" "1" "$POSTS"
assert_contains "причина в сводке" "Остановлено: ключ не принят (HTTP 401)" "$RUN_OUT"
assert_contains "остаток посчитан" "Не обработано: 1" "$RUN_OUT"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: длинная запись — части, смещения, последняя без -t"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/long.mp4"
MOCK_FFMPEG_DURATION=01:00:00.00 run_ps 200
assert_contains "ошибок нет" "Ошибки:      0" "$RUN_OUT"
posts; assert_eq "три запроса" "3" "$POSTS"
_j="$(cat "$OUT/long.asr.json" 2>/dev/null)"
assert_contains "обёртка частей" '{"chunks":[{"offset_seconds":0,"response":' "$_j"
assert_contains "смещение третьей" '"offset_seconds":2402,"response":' "$_j"
assert_contains "шапка о частях" "# Частей: 3 по ≈00:20:01 — метки говорящих в разных частях независимы" "$(cat "$OUT/long.txt" 2>/dev/null)"
_ff="$(cat "$WORK/ff.log" 2>/dev/null)"
assert_contains "вторая часть с длиной" "-ss 1201 -t 1201" "$_ff"
assert_not_contains "у последней части нет -t" "-t 1199" "$_ff"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: destination = source"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/a.mp4"
run_ps 200 no "$IN"
assert_file_exists "рядом с записью" "$IN/a.txt"
rm -f "$WORK/curl.log"
run_ps 200 no "$IN"
posts; assert_eq "повтор in-place не отправляет" "0" "$POSTS"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: сбой извлечения звука — причина из stderr ffmpeg"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/bad.mp4"
MOCK_FFMPEG_FAIL=1 MOCK_FFMPEG_ERR="moov atom not found" run_ps 200
assert_eq "код 1" "1" "$RUN_RC"
assert_contains "причина названа" "не удалось извлечь звук (часть 1/1): moov atom not found" "$RUN_OUT"
posts; assert_eq "запроса нет" "0" "$POSTS"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: настройки конвертации не останавливают распознавание"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/a.mp4"
ASR_T_BADCONV=1 run_ps 200
assert_eq "код 0" "0" "$RUN_RC"
assert_file_exists "расшифровка есть" "$OUT/a.txt"
assert_not_contains "ошибок настроек нет" "[ОШИБКА]" "$RUN_OUT"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: «Остановить» во время выбора адреса — отмена, а не сбой"
# ══════════════════════════════════════════════════════════════
reset_dirs; : > "$IN/a.mp4"; : > "$WORK/cancel"; rm -f "$WORK/progress.json"
FFMPEG_GUI_PROGRESS_FILE="$(_w "$WORK/progress.json")" FFMPEG_GUI_CANCEL_FILE="$(_w "$WORK/cancel")" run_ps 200
# ConvertTo-Json пишет `"state":  "cancelled"` — пробелы снимаются перед сравнением.
_prog="$(tr -d ' \r\n' < "$WORK/progress.json" 2>/dev/null)"
assert_contains "state=cancelled" '"state":"cancelled"' "$_prog"
assert_not_contains "не failed" '"state":"failed"' "$_prog"
assert_eq "опрошен один адрес" "1" "$(grep -c 'speech/limits' "$WORK/curl.log" 2>/dev/null)"
rm -f "$WORK/cancel"
# Отмена во время первой из трёх частей: следующая часть не извлекается и не отправляется.
reset_dirs; : > "$IN/long.mp4"; rm -f "$WORK/progress.json"
MOCK_FFMPEG_DURATION=01:00:00.00 ASR_T_CANCEL_AFTER_POST=1 \
FFMPEG_GUI_PROGRESS_FILE="$(_w "$WORK/progress.json")" FFMPEG_GUI_CANCEL_FILE="$(_w "$WORK/cancel")" run_ps 200
posts; assert_eq "отправлена только первая часть" "1" "$POSTS"
assert_eq "извлечена только первая часть" "1" "$(grep -c -- '-c:a flac' "$WORK/ff.log" 2>/dev/null)"
assert_contains "state=cancelled" '"state":"cancelled"' "$(tr -d ' \r\n' < "$WORK/progress.json" 2>/dev/null)"
rm -f "$WORK/cancel"

# ══════════════════════════════════════════════════════════════
suite "ASR PS1: --remote-selftest при [asr] enabled = yes"
# ══════════════════════════════════════════════════════════════
reset_dirs
FFCONV_REMOTE_SELFTEST=1 run_ps 200
assert_eq "код 1" "1" "$RUN_RC"
assert_contains "распознавание не включено — сказано" "[asr] enabled = yes не действует" "$RUN_OUT"
assert_contains "причина — [remote] выключен" "--remote-selftest требует [remote] enabled = yes" "$RUN_OUT"
assert_not_contains "сервер распознавания не опрашивался" "speech/limits" "$(cat "$WORK/curl.log" 2>/dev/null)"

# ══════════════════════════════════════════════════════════════
suite "CLI .ps1: код возврата воркера доходит до процесса"
# ══════════════════════════════════════════════════════════════
# Настоящая обёртка run_v22.ps1 рядом с настоящим воркером: источник не найден —
# воркер делает `exit 1`. Под -File код дот-сорснутого скрипта терялся, и
# cron/планировщик видели 0 на любом провале.
mkdir -p "$WORK/cli"
cp "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v22.ps1" "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1" "$WORK/cli/"
printf '[folders]\nsource = %s\n' "$(_w "$WORK/no-such-dir")" > "$WORK/cli/config.ini"
"$PS_BIN" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(_w "$WORK/cli/FFmpeg_Converter_run_v22.ps1")" > "$WORK/cli.raw" 2>&1 < /dev/null
_rc=$?
assert_eq "источник не найден — код 1" "1" "$_rc"
assert_contains "причина напечатана" "Папка источника не найдена" "$(tr -d '\r' < "$WORK/cli.raw")"

# Флаги — как у run_v22.sh. Опечатка (--remoteselftest) раньше молча запускала полный
# прогон вместо самопроверки, а --doctor и --help не существовали вовсе.
_cli() { "$PS_BIN" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(_w "$WORK/cli/FFmpeg_Converter_run_v22.ps1")" "$@" > "$WORK/cli.raw" 2>&1 < /dev/null; _rc=$?; _co="$(tr -d '\r' < "$WORK/cli.raw")"; }
_cli --remoteselftest
assert_eq "неизвестный аргумент — код 1" "1" "$_rc"
assert_contains "неизвестный аргумент назван" "Неизвестный аргумент: --remoteselftest (см. --help)" "$_co"
assert_not_contains "прогон не запускался" "Папка источника не найдена" "$_co"
_cli --help
assert_eq "--help — код 0" "0" "$_rc"
assert_contains "--help — оба флага" "[--remote-selftest] [--doctor]" "$_co"
_cli --doctor
assert_contains "--doctor — отчёт" "Проверка окружения (ffmpeg)" "$_co"
assert_contains "--doctor — источник без каталога назван" "каталога НЕТ" "$_co"
assert_not_contains "--doctor — прогон не запускался" "Папка источника не найдена" "$_co"
# Без ffmpeg (ни рядом, ни в PATH) — код 1: конвертация невозможна. В PATH — только
# каталог PowerShell (ffmpeg бывает и в System32), сам он — по абсолютному пути.
_ps_abs="$(command -v "$PS_BIN")"
PATH="/c/Windows/System32/WindowsPowerShell/v1.0" "$_ps_abs" -NoProfile -NonInteractive -ExecutionPolicy Bypass \
    -File "$(_w "$WORK/cli/FFmpeg_Converter_run_v22.ps1")" --doctor > "$WORK/cli.raw" 2>&1 < /dev/null
_rc=$?; _co="$(tr -d '\r' < "$WORK/cli.raw")"
assert_eq "--doctor без ffmpeg — код 1" "1" "$_rc"
assert_contains "--doctor без ffmpeg — сказано, что не работает" "КОНВЕРТАЦИЯ НЕВОЗМОЖНА" "$_co"
# ffmpeg.exe рядом, каталог с непарной «[»: Get-Command читает путь как шаблон и
# бросает, а доклад объявлял ffmpeg отсутствующим. -File из такого каталога PowerShell
# не запускает вовсе — только `&` из сессии. Файл-пустышка: версию доклад не прочтёт
# и покажет путь.
mkdir -p "$WORK/br[x"
cp "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v22.ps1" "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1" "$WORK/br[x/"
: > "$WORK/br[x/ffmpeg.exe"
PATH="/c/Windows/System32/WindowsPowerShell/v1.0" "$_ps_abs" -NoProfile -NonInteractive -ExecutionPolicy Bypass \
    -Command "Set-Location -LiteralPath '$(_w "$WORK/br[x")'; & '.\FFmpeg_Converter_run_v22.ps1' --doctor; exit \$LASTEXITCODE" \
    > "$WORK/cli.raw" 2>&1 < /dev/null
_rc=$?; _co="$(tr -d '\r' < "$WORK/cli.raw")"
assert_eq "--doctor, каталог с «[»: ffmpeg рядом найден — код 0" "0" "$_rc"
assert_not_contains "--doctor, каталог с «[»: ffmpeg не объявлен отсутствующим" "КОНВЕРТАЦИЯ НЕВОЗМОЖНА" "$_co"

# Воркера рядом нет: причина, код 1 и пауза только при интерактивном stdin (как у
# ранних отказов воркера; Pause-Prompt живёт в ненайденном файле). Без -NonInteractive:
# Read-Host не бросает, и без проверки IsInputRedirected он ждал бы stdin.
mkdir -p "$WORK/lone"
cp "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v22.ps1" "$WORK/lone/"
"$PS_BIN" -NoProfile -ExecutionPolicy Bypass -File "$(_w "$WORK/lone/FFmpeg_Converter_run_v22.ps1")" > "$WORK/lone.raw" 2>&1 < /dev/null
_rc=$?
assert_eq "воркер не найден — код 1" "1" "$_rc"
# Переводы строк снимаются вместе с CR: Write-Error печатает запись об ошибке с
# переносом по ширине консоли, а строка начинается с полного пути к скрипту — при
# длинном %TEMP% перенос попадал внутрь имени файла («FFm» / «peg_Converter…»).
assert_contains "воркер не найден — причина" "FFmpeg_Converter_script.ps1" "$(tr -d '\r\n' < "$WORK/lone.raw")"
assert_contains "пауза — только при интерактивном stdin" \
    'try { if (-not [Console]::IsInputRedirected) { Read-Host "Нажмите [Enter], чтобы выйти..." | Out-Null } } catch {}' \
    "$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v22.ps1")"

rm -f "$HARNESS"
rm -rf "$WORK"
summary
