#!/bin/bash
# Путь к дот-сорсимому скрипту вычисляется в рантайме — следовать за `source`
# статический анализатор не может по определению (SC1090).
# shellcheck disable=SC1090
# ============================================================
# test_07_integration.sh — Интеграционный тест FFmpeg пайплайна
# Создаёт реальный MP4, запускает script.sh с прямыми переменными,
# проверяет что mock ffmpeg вызван с правильными аргументами.
# Примечание: run.sh пропускается (слишком медленный на Windows из-за sed).
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
SCRIPT="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.sh"
MOCKS_DIR="$TESTS_DIR/mocks"

source "$TESTS_DIR/lib/framework.sh"

INPUT_DIR="/tmp/test_ffmpeg_input_$$"
OUTPUT_DIR="/tmp/test_ffmpeg_output_$$"
FFMPEG_LOG="/tmp/mock_ffmpeg_int_$$.txt"

mkdir -p "$INPUT_DIR" "$OUTPUT_DIR"

# Создаём крошечный тестовый MP4 (1 сек, 64x64, чёрный, синус)
HAS_TEST_VIDEO=0
REAL_FFMPEG=$(which ffmpeg 2>/dev/null || echo "")
if [ -n "$REAL_FFMPEG" ] && command -v ffmpeg &>/dev/null; then
    "$REAL_FFMPEG" -y \
        -f lavfi -i "color=c=black:s=64x64:d=1:r=25" \
        -f lavfi -i "sine=frequency=440:d=1" \
        -c:v libx264 -c:a aac -shortest \
        "$INPUT_DIR/test_video.mp4" \
        -loglevel quiet 2>/dev/null
    [ -f "$INPUT_DIR/test_video.mp4" ] && HAS_TEST_VIDEO=1
fi

# Установить базовые переменные и запустить script.sh напрямую
# Значения читает ДОТ-СОРСНУТЫЙ production-скрипт, а не сам тест: связи между
# присваиванием здесь и чтением там shellcheck не видит и объявляет каждую
# переменную неиспользуемой. Директива стоит на функции, а не на файле, чтобы
# настоящая неиспользуемая переменная в остальном тесте по-прежнему ловилась.
# shellcheck disable=SC2034
default_vars() {
    folder_sources="$INPUT_DIR"
    folder_destination="$OUTPUT_DIR"
    ffmpeg="$MOCKS_DIR/ffmpeg"
    audio_codec=":+:aac"; audio_number_channels=":+:2"; audio_bitrate=":+:128"
    audio_sampling_rate=":+:44100"; audio_normalize=":-:loudnorm"
    video_codec=":+:libx264"; video_resolution=":-:1280x720"; video_bitrate=":-:2000"
    video_number_frames=":-:25"; video_rotation=":-:2"; video_subtitles=":-:burn"
    video_quality=":+:23"; keep_aspect_ratio=":+:yes"; output_container=":+:mp4"
    multithreads=":+:4"; parallel_files=":-:2"
    hw_accel=":-:nvidia"; gpu_preset=":-:p5"; gpu_tune=":-:hq"; gpu_rc=":-:vbr"
    playback_speed=":-:1.0"; start_coding=":-:01-00-00"; length_coding=":-:00-05-00"
    split_by_silence="no"; silence_duration="2.0"; silence_threshold="-30dB"
    save_old_extension="no"; format_files_in="mp4,mkv,avi"
    subtitles_style=""; dry_run="no"; enable_log="no"; log_file=""
    audio_only="no"; merge_files="no"; create_frame="no"
    copy_codecs="no"; extract_audio_copy="no"
    remote_enabled="no"; remote_endpoint=""; remote_api_key=""
    remote_api_key_command=""; remote_on_failure="abort"
    remote_prefer="auto"; remote_wait_timeout="1800"
}

run_script() {
    local dump
    dump=$(mktemp_suffix /tmp/test_dump_ .txt)
    rm -f "$FFMPEG_LOG"
    (
        export PATH="$MOCKS_DIR:$PATH"
        export MOCK_FFMPEG_ENCODERS=""
        export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
        default_vars
        for ov in "$@"; do eval "$ov"; done
        _dump() { echo "done" > "$1"; }
        # Путь дампа передаём АРГУМЕНТОМ через строку trap (раскрывается здесь и сейчас),
        # а не читаем $dump внутри хендлера: bash 3.2 (системный на macOS) сбрасывает
        # local-контекст вызывающей функции ДО запуска EXIT-трапа, и $dump там пуст.
        # shellcheck disable=SC2064
        trap "_dump '$dump'" EXIT
        source "$SCRIPT" > /dev/null 2>&1
    ) < /dev/null
    rm -f "$dump"
}

# Как run_script, но возвращает вывод скрипта: проверки удалённого бэкенда
# смотрят именно на сообщения, а не на вызовы ffmpeg.
run_script_out() {
    local dump; dump=$(mktemp_suffix /tmp/test_dump_ .txt)
    rm -f "$FFMPEG_LOG"
    (
        export PATH="$MOCKS_DIR:$PATH"
        export MOCK_FFMPEG_ENCODERS=""
        export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
        export CURL_BIN="$MOCKS_DIR/curl"
        default_vars
        for ov in "$@"; do eval "$ov"; done
        _dump() { echo "done" > "$1"; }
        # shellcheck disable=SC2064
        trap "_dump '$dump'" EXIT
        source "$SCRIPT" 2>&1
    ) < /dev/null
    rm -f "$dump"
}

# ══════════════════════════════════════════════════════════════
suite "Интеграция: базовый запуск (libx264 + aac)"
# ══════════════════════════════════════════════════════════════

if [ "$HAS_TEST_VIDEO" = "1" ]; then
    run_script
    if [ -f "$FFMPEG_LOG" ]; then
        pass "mock ffmpeg был вызван"
        call_args=$(cat "$FFMPEG_LOG")
        assert_contains "содержит входной файл"  "test_video.mp4"  "$call_args"
        assert_contains "содержит -c:v libx264"  "-c:v libx264"    "$call_args"
        assert_contains "содержит -c:a aac"      "-c:a aac"        "$call_args"
        assert_contains "содержит -crf 23"       "-crf 23"         "$call_args"
    else
        fail "mock ffmpeg был вызван" "лог создан" "лог не найден"
    fi
else
    skip_required "Базовый запуск" "ffmpeg не установлен для создания тестового файла"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: dry_run режим"
# ══════════════════════════════════════════════════════════════

if [ "$HAS_TEST_VIDEO" = "1" ]; then
    run_script 'dry_run="yes"'
    # dry_run: ffmpeg вызывается для проверки вывода (-f null), но НЕ для кодирования
    # Проверяем что в логе НЕТ вызова с ключами кодирования (-crf/-c:v/-c:a)
    if [ ! -f "$FFMPEG_LOG" ]; then
        pass "dry_run: кодирующий вызов ffmpeg пропущен"
    elif grep -qF -- "-crf" "$FFMPEG_LOG" 2>/dev/null || grep -qF -- "-c:v" "$FFMPEG_LOG" 2>/dev/null; then
        fail "dry_run: кодирующий вызов ffmpeg пропущен" \
             "нет флагов -crf/-c:v" "найдены флаги кодирования в логе"
    else
        pass "dry_run: кодирующий вызов ffmpeg пропущен"
    fi
else
    skip_required "dry_run тест" "нет тестового MP4"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: выходной формат mkv + libx265"
# ══════════════════════════════════════════════════════════════

if [ "$HAS_TEST_VIDEO" = "1" ]; then
    run_script 'output_container=":+:mkv"' 'video_codec=":+:libx265"' 'video_quality=":-:23"'
    if [ -f "$FFMPEG_LOG" ]; then
        call_args=$(cat "$FFMPEG_LOG")
        assert_contains "mkv container"   "mkv"          "$call_args"
        assert_contains "libx265 codec"   "-c:v libx265" "$call_args"
    else
        fail "mkv/libx265 тест" "лог mock ffmpeg создан" "mock не был вызван"
    fi
else
    skip_required "Выходной формат" "нет тестового MP4"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: audio_only режим"
# ══════════════════════════════════════════════════════════════

if [ "$HAS_TEST_VIDEO" = "1" ]; then
    # F06: audio_only выводит контейнер+кодек из [audio] codec. default_vars
    # задаёт codec=aac → ожидаем -c:a aac и m4a-выход (а не форсированный libmp3lame).
    run_script 'audio_only="yes"'
    if [ -f "$FFMPEG_LOG" ]; then
        call_args=$(cat "$FFMPEG_LOG")
        assert_contains "audio_only: содержит -vn"       "-vn"      "$call_args"
        assert_contains "audio_only aac: содержит -c:a aac"  "-c:a aac"  "$call_args"
        assert_contains "audio_only aac: выход .m4a"     ".m4a"     "$call_args"
        assert_not_contains "audio_only: нет -b:v"       "-b:v"     "$call_args"
    else
        fail "audio_only тест" "лог mock ffmpeg создан" "mock не был вызван"
    fi

    # F06: явный libmp3lame → сегодняшнее поведение (libmp3lame + mp3-выход).
    run_script 'audio_only="yes"' 'audio_codec=":+:libmp3lame"'
    if [ -f "$FFMPEG_LOG" ]; then
        call_args=$(cat "$FFMPEG_LOG")
        assert_contains "audio_only libmp3lame: содержит libmp3lame" "libmp3lame" "$call_args"
        assert_contains "audio_only libmp3lame: выход .mp3"          ".mp3"       "$call_args"
    else
        fail "audio_only libmp3lame тест" "лог mock ffmpeg создан" "mock не был вызван"
    fi
else
    skip_required "audio_only тест" "нет тестового MP4"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: GPU + burn субтитры → hwdownload перед subtitles"
# ══════════════════════════════════════════════════════════════
# Регрессия: scale_cuda/hwaccel_output_format даёт GPU-кадры; subtitles —
# CPU-фильтр и падает с "Impossible to convert between the formats".
# Перед прожигом нужен hwdownload,format=nv12. Проверено на RTX 5060 Ti.

if [ "$HAS_TEST_VIDEO" = "1" ]; then
    printf '1\n00:00:00,000 --> 00:00:01,000\nTEST\n' > "$INPUT_DIR/test_video.srt"

    # GPU включён → hwdownload,format=nv12 ДОЛЖЕН стоять перед subtitles
    rm -rf "$OUTPUT_DIR"; mkdir -p "$OUTPUT_DIR"
    run_script 'export MOCK_FFMPEG_ENCODERS=nvenc' 'hw_accel=":+:nvidia"' 'video_subtitles=":+:burn"'
    if [ -f "$FFMPEG_LOG" ]; then
        call_args=$(cat "$FFMPEG_LOG")
        assert_contains "GPU+burn: hwdownload,format=nv12 перед subtitles" \
            "hwdownload,format=nv12,subtitles" "$call_args"
    else
        fail "GPU+burn тест" "лог mock ffmpeg создан" "mock не был вызван"
    fi

    # GPU выключен → subtitles без hwdownload (CPU-кадры, скачивать нечего)
    rm -rf "$OUTPUT_DIR"; mkdir -p "$OUTPUT_DIR"
    run_script 'hw_accel=":-:nvidia"' 'video_subtitles=":+:burn"'
    if [ -f "$FFMPEG_LOG" ]; then
        call_args=$(cat "$FFMPEG_LOG")
        assert_contains     "CPU burn: есть subtitles"   "subtitles"  "$call_args"
        assert_not_contains "CPU burn: нет hwdownload"   "hwdownload" "$call_args"
    else
        fail "CPU burn тест" "лог mock ffmpeg создан" "mock не был вызван"
    fi

    rm -f "$INPUT_DIR/test_video.srt"
else
    skip_required "GPU+burn субтитры" "нет тестового MP4"
fi

# ══════════════════════════════════════════════════════════════
suite "F4: keep_aspect + GPU → CPU scale+pad (одинаковая геометрия с CPU-путём)"
# ══════════════════════════════════════════════════════════════
# scale_cuda/scale_qsv не умеют pad hw-кадры → GPU-путь давал бы иную геометрию.
# Форсим CPU scale+pad; hwdownload,format=nv12 качает кадры в RAM перед CPU-фильтрами.

if [ "$HAS_TEST_VIDEO" = "1" ]; then
    rm -rf "$OUTPUT_DIR"; mkdir -p "$OUTPUT_DIR"
    run_script 'export MOCK_FFMPEG_ENCODERS=nvenc' 'hw_accel=":+:nvidia"' \
               'video_resolution=":+:1280x720"' 'keep_aspect_ratio=":+:yes"'
    if [ -f "$FFMPEG_LOG" ]; then
        call_args=$(cat "$FFMPEG_LOG")
        # force_divisible_by=2: без него decrease на нестандартных пропорциях даёт
        # нечётную сторону (1366×768 → 1280×719), и yuv420p-энкодер падает.
        assert_contains     "keep_aspect+GPU: CPU scale+pad"          "scale=trunc(min(1280\,720*dar)/2)*2:trunc(min(720\,1280/dar)/2)*2,setsar=1,pad=" "$call_args"
        assert_contains     "keep_aspect+GPU: hwdownload перед scale"  "hwdownload,format=nv12,scale=" "$call_args"
        assert_not_contains "keep_aspect+GPU: не scale_cuda"           "scale_cuda" "$call_args"
    else
        fail "F4 keep_aspect+GPU" "лог mock ffmpeg создан" "mock не вызван"
    fi
else
    skip_required "F4 keep_aspect+GPU" "нет тестового MP4"
fi

# ══════════════════════════════════════════════════════════════
suite "F19: audio_only + subtitles=burn → -vn без -vf (нет падения filtergraph)"
# ══════════════════════════════════════════════════════════════

if [ "$HAS_TEST_VIDEO" = "1" ]; then
    printf '1\n00:00:00,000 --> 00:00:01,000\nTEST\n' > "$INPUT_DIR/test_video.srt"
    rm -rf "$OUTPUT_DIR"; mkdir -p "$OUTPUT_DIR"
    run_script 'audio_only="yes"' 'video_subtitles=":+:burn"'
    if [ -f "$FFMPEG_LOG" ]; then
        call_args=$(cat "$FFMPEG_LOG")
        assert_contains     "audio_only+burn: есть -vn"        "-vn"        "$call_args"
        assert_not_contains "audio_only+burn: нет -vf"         "-vf"        "$call_args"
        assert_not_contains "audio_only+burn: нет subtitles="  "subtitles=" "$call_args"
    else
        fail "F19 audio_only+burn" "лог mock ffmpeg создан" "mock не вызван"
    fi
    rm -f "$INPUT_DIR/test_video.srt"
else
    skip_required "F19 audio_only+burn" "нет тестового MP4"
fi

# ══════════════════════════════════════════════════════════════
suite "split_by_silence: граница сдвигается к ближайшей паузе (mock silencedetect)"
# ══════════════════════════════════════════════════════════════
# duration=30, length=10 → временные границы 0/10/20. Паузы mid=12 и 26.
# part_start=10 → пауза 12 (diff 2 <= half 5) → сдвиг на 12.
# part_start=20 → пауза 26 (diff 6 > 5) → остаётся 20. Итог: -ss 12 есть, -ss 10 нет.
rm -rf "$INPUT_DIR" "$OUTPUT_DIR"; mkdir -p "$INPUT_DIR" "$OUTPUT_DIR"
: > "$INPUT_DIR/silence_test.mp4"
run_script 'export MOCK_FFMPEG_DURATION=00:00:30.00' 'export MOCK_FFMPEG_SILENCE="11:13 25:27"' \
           'length_coding=":+:00-00-10"' 'split_by_silence=yes'
if [ -f "$FFMPEG_LOG" ]; then
    call_args=$(cat "$FFMPEG_LOG")
    assert_contains     "split_silence: silencedetect вызван"             "silencedetect"  "$call_args"
    assert_contains     "split_silence: граница сдвинута к паузе (-ss 12)" "-ss 12"         "$call_args"
    assert_not_contains "split_silence: временная граница 10 заменена"     "-ss 10"         "$call_args"
else
    fail "split_silence: mock вызван" "лог создан" "нет лога"
fi

# ══════════════════════════════════════════════════════════════
suite "remote: локальные режимы остаются локальными"
# ══════════════════════════════════════════════════════════════
CURL_LOG="/tmp/mock_curl_int_$$.txt"
for _m in copy_codecs merge_files create_frame audio_only extract_audio_copy; do
    rm -f "$CURL_LOG"
    _out="$(MOCK_CURL_LOG="$CURL_LOG" run_script_out \
        'remote_enabled="yes"' \
        'remote_endpoint="http://mock.invalid/v1"' \
        'remote_api_key="k"' \
        "${_m}=\"yes\"" \
        'dry_run="yes"')"
    assert_contains "$_m: сказано, что считается локально" "локально" "$_out"
    if [ -s "$CURL_LOG" ]; then
        fail "$_m: в сеть не ходим" "лог curl пуст" "$(cat "$CURL_LOG")"
    else
        pass "$_m: в сеть не ходим"
    fi
done
rm -f "$CURL_LOG"

suite "remote: preflight обрывает прогон до первого файла"
_out="$(run_script_out 'remote_enabled="yes"' 'remote_endpoint=""' 'remote_api_key=""')"
assert_contains "названа переменная адреса" "TRANSCODE_URL" "$_out"
assert_not_contains "ни один файл не тронут" "Кодирование:" "$_out"

suite "remote: обычное перекодирование уезжает"
rm -f "$CURL_LOG"
_out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_CODE=200 \
    MOCK_CURL_BODY='{"args_version":"1","chunk_size":1048576,"job_id":"j1","upload_id":"u1","state":"done","received":0}' \
    run_script_out \
        'remote_enabled="yes"' \
        'remote_endpoint="http://mock.invalid/v1"' \
        'remote_api_key="k"' \
        'dry_run="yes"')"
assert_contains "сказано о включении" "Удалённый бэкенд включён" "$_out"
assert_contains "preflight спросил возможности" "/v1/capabilities" "$(cat "$CURL_LOG")"
rm -f "$CURL_LOG"

# ══════════════════════════════════════════════════════════════
suite "remote: адрес без версии API назван до запроса"
# ══════════════════════════════════════════════════════════════
# Клиент собирает «<endpoint>/capabilities», служба слушает «/v1/capabilities».
# Адрес без /v1 давал HTTP 404 и сообщение, из которого причина не следует.
_out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_CODE=200     MOCK_CURL_BODY='{"args_version":"1","chunk_size":1048576}'     run_script_out         'remote_enabled="yes"'         'remote_endpoint="http://mock.invalid"'         'remote_api_key="k"'         'dry_run="yes"')"
assert_contains "предупреждение про /v1" "не оканчивается версией API" "$_out"
rm -f "$CURL_LOG"

# ══════════════════════════════════════════════════════════════
suite "remote: on_failure = local — откат шумный, а не молчаливый"
# ══════════════════════════════════════════════════════════════
# Отказ от МОЛЧАЛИВОГО отката остаётся в силе. on_failure = local снимает потерю
# работы, но не тишину: причина печатается, файл считается локально, и это видно
# в вызове mock ffmpeg. Служба отвечает 500 на всё, кроме /capabilities.
if [ "$HAS_TEST_VIDEO" = "1" ]; then
    rm -f "$CURL_LOG" "$FFMPEG_LOG"
    _routes="$(printf 'GET /v1/capabilities	200	{"args_version":"1","chunk_size":1048576}
POST /v1/uploads	500	{"error":"нет места"}
')"
    _out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_ROUTES="$_routes"         REMOTE_RETRY_SECONDS=0         run_script_out             'remote_enabled="yes"'             'remote_endpoint="http://mock.invalid/v1"'             'remote_api_key="k"'             'remote_on_failure="local"')"
    assert_contains "причина отката названа"     "считаем локально"   "$_out"
    assert_contains "счётчик в сводке"           "Посчитано локально" "$_out"
    if [ -f "$FFMPEG_LOG" ] && grep -qF -- "-c:v libx264" "$FFMPEG_LOG"; then
        pass "файл действительно посчитан локальным ffmpeg"
    else
        fail "файл действительно посчитан локальным ffmpeg" "вызов ffmpeg с -c:v" "вызова нет"
    fi

    # Умолчание abort обязано остаться прежним поведением до буквы.
    rm -f "$CURL_LOG" "$FFMPEG_LOG"
    _out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_ROUTES="$_routes"         run_script_out             'remote_enabled="yes"'             'remote_endpoint="http://mock.invalid/v1"'             'remote_api_key="k"')"
    assert_not_contains "abort не откатывается" "считаем локально" "$_out"
    assert_contains     "abort сообщает об ошибке" "Ошибки:" "$_out"
    if [ -f "$FFMPEG_LOG" ] && grep -qF -- "-c:v libx264" "$FFMPEG_LOG"; then
        fail "abort не зовёт локальный ffmpeg для кодирования" "вызова нет" "вызов есть"
    else
        pass "abort не зовёт локальный ffmpeg для кодирования"
    fi
else
    skip_required "on_failure = local" "ffmpeg не установлен для создания тестового файла"
fi
rm -f "$CURL_LOG"

# ══════════════════════════════════════════════════════════════
suite "remote: без локального ffmpeg прогон не обрывается"
# ══════════════════════════════════════════════════════════════
# Заявленный сценарий «тонкий клиент»: слабая машина гонит пакет, не имея ffmpeg
# вовсе. Проверка ffmpeg стоит раньше, чем что-либо знает про [remote], и раньше
# обрывала запуск. Отключённое при этом обязано быть названо вслух.
_out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_CODE=200     MOCK_CURL_BODY='{"args_version":"1","chunk_size":1048576}'     run_script_out         'ffmpeg="/nonexistent/ffmpeg-does-not-exist"'         'remote_enabled="yes"'         'remote_endpoint="http://mock.invalid/v1"'         'remote_api_key="k"'         'dry_run="yes"')"
assert_contains "прогон продолжен"       "Удалённый бэкенд включён" "$_out"
assert_contains "об отключённом сказано" "Без локального ffmpeg отключены" "$_out"

# split_by_silence без ffmpeg — явный отказ, а не тихое разбиение не там.
_out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_CODE=200     MOCK_CURL_BODY='{"args_version":"1","chunk_size":1048576}'     run_script_out         'ffmpeg="/nonexistent/ffmpeg-does-not-exist"'         'remote_enabled="yes"'         'remote_endpoint="http://mock.invalid/v1"'         'remote_api_key="k"'         'split_by_silence="yes"'         'length_coding=":+:00-05-00"')"
assert_contains "split_by_silence отклонён явно" "требует локального ffmpeg" "$_out"

# Локальный режим без ffmpeg обязан отказать: считать нечем.
_out="$(run_script_out         'ffmpeg="/nonexistent/ffmpeg-does-not-exist"'         'remote_enabled="yes"'         'remote_endpoint="http://mock.invalid/v1"'         'remote_api_key="k"'         'copy_codecs="yes"')"
assert_contains "локальный режим без ffmpeg отвергнут" "считается локально" "$_out"
rm -f "$CURL_LOG"

# ══════════════════════════════════════════════════════════════
suite "remote: тонкий клиент + [split] length — субтитры уезжают с каждой частью"
# ══════════════════════════════════════════════════════════════
# Без локального ffmpeg длительность знает только служба, поэтому видео грузится
# ещё ДО цикла по частям. Загрузка субтитров жила внутри ветки «видео ещё не
# загружено» и не исполнялась ни для одной части: задачи уходили без
# subtitle_upload_id, и burn приезжал без титров со статусом OK.
# Служба здесь проваливает каждую задачу — проверяется только тело запроса.
_tc_in="$(mktemp -d /tmp/test_tc_in_XXXXXX)"; _tc_out="$(mktemp -d /tmp/test_tc_out_XXXXXX)"
printf 'video-bytes' > "$_tc_in/clip.mp4"
printf '1\n00:00:01,000 --> 00:00:02,000\nhello\n' > "$_tc_in/clip.srt"
_routes="$(printf '%s\n' \
    'GET /v1/capabilities|200|{"args_version":"2","chunk_size":1048576}' \
    'POST /v1/uploads|200|{"upload_id":"up-1"}' \
    'PATCH /v1/uploads/up-1|200|{"received":0}' \
    'POST /v1/uploads/up-1/complete|200|{"upload_id":"up-1","status":"complete"}' \
    'GET /v1/uploads/up-1/probe|200|{"duration":20}' \
    'POST /v1/jobs|200|{"job_id":"job-1","state":"queued"}' \
    'GET /v1/jobs/job-1|200|{"job_id":"job-1","state":"failed","error":"test"}' \
    'DELETE /v1/jobs/job-1|200|{"ok":true}' | sed 's/|/\t/g')"
rm -f "$CURL_LOG"
_out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_ROUTES="$_routes" REMOTE_RETRY_SECONDS=0 REMOTE_POLL_SECONDS=1 \
    run_script_out \
        "folder_sources=\"$_tc_in\"" "folder_destination=\"$_tc_out\"" \
        'ffmpeg="/nonexistent/ffmpeg-does-not-exist"' \
        'remote_enabled="yes"' 'remote_endpoint="http://mock.invalid/v1"' 'remote_api_key="k"' \
        'video_subtitles=":+:burn"' 'length_coding=":+:00-00-10"')"
_jobs="$(grep -F -- 'mock.invalid/v1/jobs' "$CURL_LOG" 2>/dev/null | grep -F -- '-X POST')"
assert_eq "задач создано по числу частей" "2" "$(printf '%s\n' "$_jobs" | grep -c 'mock.invalid')"
assert_eq "каждая задача несёт subtitle_upload_id" "2" "$(printf '%s\n' "$_jobs" | grep -c 'subtitle_upload_id')"

# ══════════════════════════════════════════════════════════════
suite "remote: тонкий клиент + [split] length — сбой ранней загрузки проваливает файл"
# ══════════════════════════════════════════════════════════════
# Ранняя загрузка (ради длительности) на сбое только печатала перевод строки: прогон
# шёл дальше без длительности, цикл по частям грузил файл ВТОРОЙ раз и при удаче
# отправлял его одной задачей целиком — вместо разбиения, о котором просил
# config.ini. Сбой загрузки — отказ службы, и решает его on_failure.
# Коды по порядку запросов: /capabilities — 200, первый POST /uploads — 500; дальше
# действуют маршруты, то есть повторная загрузка удалась бы.
# Отдельное назначение даёт отдельное состояние загрузки для этого сценария.
rm -f "$CURL_LOG"
_tc_seq="$(mktemp /tmp/test_tc_seq_XXXXXX)"; printf '200\n500\n' > "$_tc_seq"
_out="$(MOCK_CURL_LOG="$CURL_LOG" MOCK_CURL_ROUTES="$_routes" MOCK_CURL_CODE_SEQ_FILE="$_tc_seq" \
    REMOTE_HTTP_RETRIES=1 REMOTE_RETRY_SECONDS=0 REMOTE_POLL_SECONDS=1 \
    run_script_out \
        "folder_sources=\"$_tc_in\"" "folder_destination=\"$_tc_out/fresh\"" \
        'ffmpeg="/nonexistent/ffmpeg-does-not-exist"' \
        'remote_enabled="yes"' 'remote_endpoint="http://mock.invalid/v1"' 'remote_api_key="k"' \
        'video_subtitles=":+:burn"' 'length_coding=":+:00-00-10"')"
assert_contains "сбой загрузки назван" "загрузка не удалась" "$_out"
assert_contains "файл попал в ошибки сводки" "Ошибки:" "$_out"
assert_not_contains "файл не уходит целиком под видом «длительность неизвестна»" "разбиение пропущено" "$_out"
assert_eq "повторной загрузки нет" "1" "$(grep -F -- '-X POST' "$CURL_LOG" 2>/dev/null | grep -c 'mock.invalid/v1/uploads$')"
assert_eq "ни одной задачи не создано" "0" "$(grep -F -- '-X POST' "$CURL_LOG" 2>/dev/null | grep -c 'mock.invalid/v1/jobs$')"
rm -rf "$_tc_in" "$_tc_out"; rm -f "$CURL_LOG" "$_tc_seq"

suite "Содержимое опубликованных частей"
if [ "$HAS_TEST_VIDEO" = 1 ]; then
    media_dir=$(mktemp -d "${TMPDIR:-/tmp}/ff_media_XXXXXX")
    mkdir -p "$media_dir/in"
    if "$REAL_FFMPEG" -hide_banner -loglevel error -y \
        -f lavfi -i "color=red:s=64x48:r=25:d=1.2" -f lavfi -i "color=blue:s=64x48:r=25:d=1.2" \
        -f lavfi -i "sine=frequency=440:duration=2.4" -filter_complex '[0:v][1:v]concat=n=2:v=1:a=0[v]' \
        -map '[v]' -map 2:a -c:v libx264 -c:a aac "$media_dir/in/clip.mp4"; then
        printf '1\n00:00:00,200 --> 00:00:00,600\nfirst cue\n\n2\n00:00:02,200 --> 00:00:02,360\nlast cue\n' > "$media_dir/in/clip.srt"
        run_script_out 'ffmpeg="$REAL_FFMPEG"' 'folder_sources="$media_dir/in"' 'folder_destination="$media_dir/parts"' \
            'length_coding=":+:00-00-01"' 'video_subtitles=":+:meta"' > "$media_dir/run.log"
        tail_part="$media_dir/parts/clip (part.3).mp4"
        assert_file_exists "дробный хвост опубликован" "$tail_part"
        cues=$("$REAL_FFMPEG" -v error -i "$tail_part" -map 0:s:0 -f srt - 2>/dev/null)
        assert_contains "в последней части сохранена её реплика" "last cue" "$cues"
        assert_not_contains "первая реплика не повторилась" "first cue" "$cues"
        run_script_out 'ffmpeg="$REAL_FFMPEG"' 'folder_sources="$media_dir/in"' 'folder_destination="$media_dir/fast"' \
            'start_coding=":+:00-00-00"' 'length_coding=":+:00-00-01"' 'playback_speed=":+:2"' > "$media_dir/run.log"
        fast_info=$("$REAL_FFMPEG" -hide_banner -i "$media_dir/fast/clip.mp4" 2>&1)
        if [[ $fast_info =~ Duration:[[:space:]]00:00:00\.[456][0-9] ]]; then
            pass "секунда источника после ускорения длится около 0.5 с"
        else
            fail "секунда источника после ускорения длится около 0.5 с" "0.5 с" "$fast_info"
        fi
        assert_contains "ускоренный фрагмент содержит звук" "Audio:" "$fast_info"
    else
        fail "создание цветного клипа" "успех FFmpeg" "не удалось"
    fi
    rm -rf -- "$media_dir"
else
    skip_required "проверка содержимого опубликованных частей" "не удалось создать тестовый MP4"
fi

# ── Cleanup ───────────────────────────────────────────────────
rm -f "$FFMPEG_LOG"
rm -rf "$INPUT_DIR" "$OUTPUT_DIR"

summary
