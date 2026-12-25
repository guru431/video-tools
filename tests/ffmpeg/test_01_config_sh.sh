#!/bin/bash
# Путь к дот-сорсимому скрипту вычисляется в рантайме — следовать за `source`
# статический анализатор не может по определению (SC1090).
# shellcheck disable=SC1090
# ============================================================
# test_01_config_sh.sh — Тест парсинга config.ini (Bash)
# Тестирует: read_config(), to_flag() из FFmpeg_Converter_run.sh
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"

source "$TESTS_DIR/lib/framework.sh"

# ── Настоящие read_config/to_flag из production-скрипта ───────────────────
# Раньше здесь лежали inline-копии. Копия успела разойтись с оригиналом: в ней не
# было подстановки ${ENV_VAR} и иначе обрезался инлайн-комментарий — то есть тест
# «парсера config.ini» проверял НЕ ТОТ парсер, и сломать настоящий можно было незаметно.
# Дот-сорсим production; его main-гард (BASH_SOURCE == $0) не даёт запустить конвейер.
PARSER_DIR=$(mktemp -d "${TMPDIR:-/tmp}/ffmpeg_parser_XXXXXX") || exit 1
trap 'rm -rf "$PARSER_DIR"' EXIT
cp "$PROJECT_DIR"/ffmpeg/FFmpeg_Converter_run_v22.* "$PARSER_DIR/" || exit 1
RUN_SH="$PARSER_DIR/FFmpeg_Converter_run_v22.sh"
if [ ! -f "$RUN_SH" ]; then
    suite "Парсер config.ini (SH)"
    fail "production-скрипт на месте" "$RUN_SH" "файл не найден — тест проверял бы копию, а не production"
    summary
    exit 1
fi
cp "$PROJECT_DIR/ffmpeg/state_paths.sh" "$PARSER_DIR/"
source "$RUN_SH"

# ── Единый тестовый config.ini на все тесты ──────────────────────────────────
# Во временном каталоге, а не рядом с тестом: read_config получает путь явно
# (CONFIG_FILE), а файл внутри репозитория переживал прерванный прогон как
# неотслеживаемый — «грязное дерево» для выпуска и добыча для авто-коммита.
CONFIG_FILE="$(mktemp_suffix "${TMPDIR:-/tmp}/test_ffcfg_" .ini)"
cat > "$CONFIG_FILE" << 'EOCONFIG'
# Тестовый config.ini
[folders]
source = input
destination = output
[options]
audio_only = no
[audio]
codec = +libmp3lame
channels = +1
bitrate = +192
sampling_rate = +48000
normalize = +loudnorm
[video]
codec = +libx265
resolution = +1920x1080
bitrate = +4000
framerate = +30
rotation = +1
quality = +23
keep_aspect_ratio = +yes
container = +mkv
[performance]
threads = +8
parallel_files = -2
[gpu]
hw_accel = +nvidia
preset = +p5
tune = +hq
rc = +vbr
[speed]
playback_speed = +2.0
[other]
dry_run = yes
enable_log = yes
log_file = test.log
EOCONFIG

# ══════════════════════════════════════════════════════════════
suite "to_flag: конвертация +/- префиксов"
# ══════════════════════════════════════════════════════════════

assert_eq "+value → :+:value"    ":+:libx264"    "$(to_flag '+libx264' '')"
assert_eq "-value → :-:value"    ":-:libx264"    "$(to_flag '-libx264' '')"
assert_eq "bare value → :+:val"  ":+:libx264"    "$(to_flag 'libx264' '')"
assert_eq "пустое → default"     ":+:default"    "$(to_flag '' ':+:default')"

# ══════════════════════════════════════════════════════════════
suite "read_config: секция [audio]"
# ══════════════════════════════════════════════════════════════

assert_eq "codec"         "+libmp3lame"  "$(read_config 'codec' 'audio' '')"
assert_eq "channels"      "+1"           "$(read_config 'channels' 'audio' '')"
assert_eq "bitrate"       "+192"         "$(read_config 'bitrate' 'audio' '')"
assert_eq "sampling_rate" "+48000"       "$(read_config 'sampling_rate' 'audio' '')"
assert_eq "normalize"     "+loudnorm"    "$(read_config 'normalize' 'audio' '')"

# ══════════════════════════════════════════════════════════════
suite "read_config: секция [video]"
# ══════════════════════════════════════════════════════════════

assert_eq "codec"          "+libx265"    "$(read_config 'codec' 'video' '')"
assert_eq "resolution"     "+1920x1080"  "$(read_config 'resolution' 'video' '')"
assert_eq "framerate"      "+30"         "$(read_config 'framerate' 'video' '')"
assert_eq "rotation"       "+1"          "$(read_config 'rotation' 'video' '')"
assert_eq "quality"        "+23"         "$(read_config 'quality' 'video' '')"
assert_eq "keep_aspect"    "+yes"        "$(read_config 'keep_aspect_ratio' 'video' '')"
assert_eq "container"      "+mkv"        "$(read_config 'container' 'video' '')"

# ══════════════════════════════════════════════════════════════
suite "read_config: секции [gpu] [other] [speed]"
# ══════════════════════════════════════════════════════════════

assert_eq "hw_accel"       "+nvidia"    "$(read_config 'hw_accel' 'gpu' '')"
assert_eq "preset"         "+p5"        "$(read_config 'preset' 'gpu' '')"
assert_eq "dry_run"        "yes"        "$(read_config 'dry_run' 'other' '')"
assert_eq "log_file"       "test.log"   "$(read_config 'log_file' 'other' '')"
assert_eq "playback_speed" "+2.0"       "$(read_config 'playback_speed' 'speed' '')"
assert_eq "parallel (-)"   "-2"         "$(read_config 'parallel_files' 'performance' '')"

# ══════════════════════════════════════════════════════════════
suite "read_config: edge cases"
# ══════════════════════════════════════════════════════════════

assert_eq "несуществующий ключ → default"    "my_def"   "$(read_config 'nonexistent' 'audio' 'my_def')"
assert_eq "несуществующая секция → default"  "sec_def"  "$(read_config 'codec' 'nosection' 'sec_def')"

_bkp="$CONFIG_FILE"
CONFIG_FILE="/tmp/no_config_$$.ini"
assert_eq "нет файла → default"  "fallback"  "$(read_config 'codec' 'audio' 'fallback')"
CONFIG_FILE="$_bkp"

# ══════════════════════════════════════════════════════════════
suite "to_flag + read_config: полный цикл (как в run.sh)"
# ══════════════════════════════════════════════════════════════

assert_eq "audio codec → :+:libmp3lame"  ":+:libmp3lame"  "$(to_flag "$(read_config 'codec' 'audio' '+aac')" ':+:aac')"
assert_eq "video codec → :+:libx265"     ":+:libx265"     "$(to_flag "$(read_config 'codec' 'video' '+libx264')" ':+:libx264')"
assert_eq "parallel (-) → :-:2"          ":-:2"           "$(to_flag "$(read_config 'parallel_files' 'performance' '-2')" ':-:2')"
assert_eq "hw_accel (+) → :+:nvidia"     ":+:nvidia"      "$(to_flag "$(read_config 'hw_accel' 'gpu' '-nvidia')" ':-:nvidia')"

# ══════════════════════════════════════════════════════════════
suite "read_config: Task 8 — инлайн # и регистр ключей"
# ══════════════════════════════════════════════════════════════
cat > "$CONFIG_FILE" << 'EOCONFIG'
[audio]
Codec = +aac
[other]
log_file = my#file.log
note = value # это комментарий
EOCONFIG
# Капитализация ключа (Codec) — регистронезависимо
assert_eq "Codec (капитал) распознан"  "+aac"  "$(read_config 'codec' 'audio' '')"
# # без пробела слева — часть значения, не комментарий
assert_eq "my#file.log сохранён целиком"  "my#file.log"  "$(read_config 'log_file' 'other' '')"
# ' #' (пробел+решётка) — инлайн-комментарий срезан
assert_eq "инлайн ' #' срезан"  "value"  "$(read_config 'note' 'other' '')"

# ══════════════════════════════════════════════════════════════
suite "read_config: подстановка \${ENV_VAR} (inline-копия её не покрывала)"
# ══════════════════════════════════════════════════════════════
# Эта ветка есть в production, но её не было в inline-копии — то есть до перехода на
# дот-сорсинг тест «парсера конфига» не проверял её ВООБЩЕ, и сломать её можно было
# незаметно. Ровно тот класс дефекта, ради которого копии и убираются.
cat > "$CONFIG_FILE" << 'EOCONFIG'
[folders]
source = ${FFCONV_TEST_SRC}/videos
[other]
log_file = ${FFCONV_TEST_SRC}/logs/${FFCONV_TEST_NAME}.log
EOCONFIG
export FFCONV_TEST_SRC="/tmp/ffconv_env"
export FFCONV_TEST_NAME="batch7"
assert_eq "одна \${VAR} подставлена"  "/tmp/ffconv_env/videos"  "$(read_config 'source' 'folders' '')"
assert_eq "две \${VAR} в одной строке" "/tmp/ffconv_env/logs/batch7.log" "$(read_config 'log_file' 'other' '')"

# Незаданная переменная → пусто + WARN в stderr (а не литерал ${VAR} в пути).
unset FFCONV_TEST_NAME
_env_warn_file="$CONFIG_FILE.warn"
_env_out=$(read_config 'log_file' 'other' '' 2>"$_env_warn_file")
_env_warn=$(cat "$_env_warn_file"); rm -f "$_env_warn_file"
assert_eq       "незаданная \${VAR} → пусто, не литерал" "/tmp/ffconv_env/logs/.log" "$_env_out"
assert_contains "незаданная \${VAR} → WARN в stderr"     "FFCONV_TEST_NAME не задана" "$_env_warn"
unset FFCONV_TEST_SRC

suite "read_config: регистр подстановок окружения"
cat > "$CONFIG_FILE" << 'EOCONFIG'
[Other]
Mixed_Refs = ${FFCONV_CASE}/${ffconv_case}
EOCONFIG
# Переменные читает read_config через косвенное ${!_vn}.
# shellcheck disable=SC2034
FFCONV_CASE="upper"
# shellcheck disable=SC2034
ffconv_case="lower"
assert_eq "ключ без учёта регистра, placeholders с учётом регистра" "upper/lower" \
    "$(read_config mixed_refs other '')"
unset FFCONV_CASE ffconv_case

suite "config.ini: один снимок на запуск"
cat > "$CONFIG_FILE" <<'EOCONFIG'
[other]
log_file = ${FFCONV_MISSING_LOG}base.log
LOG_FILE = ${FFCONV_IGNORED_DUP}
note =
NOTE = не заменяет пустую строку
[REMOTE]
endpoint = ${FFCONV_MISSING_ENDPOINT}
EOCONFIG
_snapshot=$(
  {
    unset FFCONV_MISSING_LOG FFCONV_IGNORED_DUP FFCONV_MISSING_ENDPOINT
    first='' second='' empty=''
    read_config log_file other default first
    # Смена файла на диске после запуска не меняет снимок.
    printf '[other]\nlog_file = replaced.log\n' > "$CONFIG_FILE"
    read_config LOG_FILE OTHER default second
    read_config note other default empty
    printf '%s|%s|%s\n' "$first" "$second" "$empty"
  } 2>&1
)
assert_contains "оба чтения из одного снимка, пустое значение сохранено" 'base.log|base.log|' "$_snapshot"
assert_eq "предупреждение напечатано ровно один раз" "1" "$(printf '%s\n' "$_snapshot" | grep -c 'WARN: переменная FFCONV_MISSING_LOG')"
assert_not_contains "дубликат не подставляется" 'FFCONV_IGNORED_DUP' "$_snapshot"
assert_not_contains "[REMOTE] не предупреждает о пустом адресе" 'FFCONV_MISSING_ENDPOINT' "$_snapshot"

# ══════════════════════════════════════════════════════════════
suite "run_v22.sh: Task 8 (анализ исходника)"
# ══════════════════════════════════════════════════════════════
RUN_SH="$PARSER_DIR/FFmpeg_Converter_run_v22.sh"
src_run="$(cat "$RUN_SH")"
assert_contains "nocasematch для регистра ключей"  "shopt -s nocasematch"  "$src_run"
assert_contains "backslash → slash в путях"  '${folder_sources//\\//}'  "$src_run"
assert_contains "Windows-диск как абсолютный путь"  '/*|[A-Za-z]:*)'  "$src_run"

# ══════════════════════════════════════════════════════════════
suite "run_v22.sh: воркер не найден — причина, код 1, пауза только при tty"
# ══════════════════════════════════════════════════════════════
# Как у ранних отказов воркера: окно, запущенное из файлового менеджера, иначе
# закрывалось, не показав причину. Неинтерактивный stdin не ждёт (здесь </dev/null).
_lone=$(mktemp -d "${TMPDIR:-/tmp}/ffconv_lone_XXXXXX")
cp "$RUN_SH" "$_lone/"
_lone_out=$(bash "$_lone/FFmpeg_Converter_run_v22.sh" 2>&1 < /dev/null); _lone_rc=$?
rm -rf "$_lone"
assert_eq       "воркер не найден — код 1"          "1"                                   "$_lone_rc"
assert_contains "воркер не найден — причина"        "не найден FFmpeg_Converter_script.sh" "$_lone_out"
assert_not_contains "без tty — приглашения к Enter нет" "Нажмите [Enter]"                  "$_lone_out"
assert_contains "пауза — только при интерактивном stdin" \
    'if [ -t 0 ]; then read -r -p "Нажмите [Enter], чтобы выйти..." _; fi' "$src_run"

# ── Cleanup ───────────────────────────────────────────────────
suite "doctor: выбранный локальный ffmpeg.exe найден без command -v"
_doctor_file="$(mktemp "${TMPDIR:-/tmp}/doctor_exe_XXXXXX")"
_doctor_out=$(
    # Эти значения читает ffconv_doctor из дот-сорснутого production-скрипта.
    # shellcheck disable=SC2034
    ffmpeg="$_doctor_file"
    # shellcheck disable=SC2034
    remote_enabled=no
    command() { if [ "${2:-}" = "$ffmpeg" ]; then return 1; fi; builtin command "$@"; }
    ffconv_doctor
); _doctor_rc=$?
assert_eq "локальный файл — код 0" "0" "$_doctor_rc"
assert_not_contains "ffmpeg не объявлен отсутствующим" "КОНВЕРТАЦИЯ НЕВОЗМОЖНА" "$_doctor_out"
rm -f "$_doctor_file"

rm -f "$CONFIG_FILE"

summary
