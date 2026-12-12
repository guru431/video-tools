#!/bin/bash
# Путь к дот-сорсимому скрипту вычисляется в рантайме — следовать за `source`
# статический анализатор не может по определению (SC1090).
# shellcheck disable=SC1090
# test_05_filters.sh — Тест цепочек фильтров (transpose, scale, setpts, atempo)

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
SCRIPT="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.sh"
source "$TESTS_DIR/lib/framework.sh"

EMPTY_DIR=$(mktemp -d /tmp/test_flt_XXXXXX)

# Значения читает ДОТ-СОРСНУТЫЙ production-скрипт, а не сам тест: связи между
# присваиванием здесь и чтением там shellcheck не видит и объявляет каждую
# переменную неиспользуемой. Директива стоит на функции, а не на файле, чтобы
# настоящая неиспользуемая переменная в остальном тесте по-прежнему ловилась.
# shellcheck disable=SC2034
default_vars() {
    folder_sources="$EMPTY_DIR"; folder_destination="$EMPTY_DIR"
    ffmpeg="$TESTS_DIR/mocks/ffmpeg"
    audio_codec=":+:aac"; audio_number_channels=":+:2"; audio_bitrate=":+:128"
    audio_sampling_rate=":+:44100"; audio_normalize=":-:loudnorm"
    video_codec=":+:libx264"; video_resolution=":-:1280x720"; video_bitrate=":-:2000"
    video_number_frames=":-:25"; video_rotation=":-:2"; video_subtitles=":-:burn"
    video_quality=":-:23"; keep_aspect_ratio=":+:yes"; output_container=":-:mp4"
    multithreads=":+:4"; parallel_files=":-:2"
    hw_accel=":-:nvidia"; gpu_preset=":-:p5"; gpu_tune=":-:hq"; gpu_rc=":-:vbr"
    playback_speed=":-:1.0"; start_coding=":-:01-00-00"; length_coding=":-:00-05-00"
    split_by_silence="no"; silence_duration="2.0"; silence_threshold="-30dB"
    save_old_extension="no"; format_files_in="mp4,mkv,avi"
    subtitles_style=""; dry_run="no"; enable_log="no"; log_file=""
    audio_only="no"; merge_files="no"; create_frame="no"
    copy_codecs="no"; extract_audio_copy="no"
}

run_script() {
    local dump
    dump=$(mktemp_suffix /tmp/test_dump_ .txt)
    (
        export PATH="$TESTS_DIR/mocks:$PATH"
        export MOCK_FFMPEG_ENCODERS=""
        default_vars
        for ov in "$@"; do eval "$ov"; done
        _dump() { { echo "vf_chain=${vf_chain:-}"; echo "af_chain=${af_chain:-}"; } > "$1"; }
        # Путь дампа передаём АРГУМЕНТОМ через строку trap (раскрывается здесь и сейчас),
        # а не читаем $dump внутри хендлера: bash 3.2 (системный на macOS) сбрасывает
        # local-контекст вызывающей функции ДО запуска EXIT-трапа, и $dump там пуст.
        # shellcheck disable=SC2064
        trap "_dump '$dump'" EXIT
        source "$SCRIPT" > /dev/null 2>&1
    ) < /dev/null
    cat "$dump"; rm -f "$dump"
}

# Значения ключа из дампа: все строки «ключ=…», часть после первого «=» — как
# прежний `echo | grep | cut`, но без трёх процессов на каждое чтение.
getv() { local l; while IFS= read -r l; do case "$l" in "$2="*) printf '%s\n' "${l#*=}" ;; esac; done <<< "$1"; }

suite "Фильтры: поворот (transpose)"
OUT=$(run_script 'video_rotation=":+:1"')
VF=$(getv "$OUT" vf_chain)
assert_contains "rotation +1 -> transpose=1"  "transpose=1"  "$VF"
assert_not_contains "rotation +1: нет =2"     "transpose=2"  "$VF"

OUT=$(run_script 'video_rotation=":+:2"')
assert_contains "rotation +2 -> transpose=2"  "transpose=2"  "$(getv "$OUT" vf_chain)"

OUT=$(run_script 'video_rotation=":-:1"')
assert_not_contains "rotation - -> нет transpose"  "transpose"  "$(getv "$OUT" vf_chain)"

suite "Фильтры: масштабирование (scale)"
OUT=$(run_script 'video_resolution=":+:1280x720"' 'keep_aspect_ratio=":+:yes"')
VF=$(getv "$OUT" vf_chain)
assert_contains "1280x720 + aspect: scale"      "scale=trunc(min(1280"                   "$VF"
assert_contains "1280x720 + aspect: DAR"   "720*dar" "$VF"

OUT=$(run_script 'video_resolution=":+:1280x720"' 'keep_aspect_ratio=":-:yes"')
VF=$(getv "$OUT" vf_chain)
assert_contains "1280x720 no aspect: scale"      "scale=1280:720"  "$VF"
assert_not_contains "1280x720 no aspect: no ar"  "force_original_aspect_ratio"  "$VF"

OUT=$(run_script 'video_resolution=":+:1920x1080"' 'keep_aspect_ratio=":+:yes"')
assert_contains "1920x1080"  "scale=trunc(min(1920"  "$(getv "$OUT" vf_chain)"

OUT=$(run_script 'video_resolution=":-:1280x720"')
assert_not_contains "resolution - -> нет scale"  "scale="  "$(getv "$OUT" vf_chain)"

suite "Фильтры: скорость воспроизведения"
OUT=$(run_script 'playback_speed=":+:2.0"')
assert_contains "speed 2.0: setpts"  "setpts=PTS/2.0"  "$(getv "$OUT" vf_chain)"
assert_contains "speed 2.0: atempo"  "atempo=2"         "$(getv "$OUT" af_chain)"

OUT=$(run_script 'playback_speed=":+:1.0"')
assert_not_contains "speed 1.0: нет setpts"  "setpts"  "$(getv "$OUT" vf_chain)"
assert_not_contains "speed 1.0: нет atempo"  "atempo"  "$(getv "$OUT" af_chain)"

OUT=$(run_script 'playback_speed=":-:1.0"')
assert_not_contains "speed disabled: нет setpts"  "setpts"  "$(getv "$OUT" vf_chain)"

suite "Фильтры: atempo каскад (> 2.0)"
OUT=$(run_script 'playback_speed=":+:4.0"')
assert_contains "speed 4.0 -> каскад 2x2"  "atempo=2.0,atempo=2"  "$(getv "$OUT" af_chain)"

OUT=$(run_script 'playback_speed=":+:3.0"')
AF=$(getv "$OUT" af_chain)
assert_contains "speed 3.0: atempo=2.0"  "atempo=2.0"  "$AF"
assert_contains "speed 3.0: atempo=1.5"  "atempo=1.5"  "$AF"

suite "Фильтры: atempo каскад (< 0.5)"
OUT=$(run_script 'playback_speed=":+:0.25"')
assert_contains "speed 0.25 -> каскад 0.5x0.5"  "atempo=0.5,atempo=0.5"  "$(getv "$OUT" af_chain)"

suite "Фильтры: комбо rotate + scale"
OUT=$(run_script 'video_rotation=":+:1"' 'video_resolution=":+:1280x720"' 'keep_aspect_ratio=":-:yes"')
VF=$(getv "$OUT" vf_chain)
assert_contains "комбо: transpose=1"    "transpose=1"    "$VF"
assert_contains "комбо: scale=1280:720" "scale=1280:720" "$VF"
t_pos=$(echo "$VF" | grep -bo "transpose" | head -1 | cut -d: -f1)
s_pos=$(echo "$VF" | grep -bo "scale" | head -1 | cut -d: -f1)
if [ -n "$t_pos" ] && [ -n "$s_pos" ] && [ "$t_pos" -lt "$s_pos" ]; then
    pass "комбо: transpose стоит перед scale"
else
    fail "комбо: transpose перед scale" "transpose раньше" "vf=$VF"
fi

suite "Фильтры: rotation + GPU → CPU fallback (Task 4)"
# transpose_cuda не существует: при rotation+GPU вся цепочка должна быть на CPU
OUT=$(run_script 'MOCK_FFMPEG_ENCODERS="V..... h264_nvenc"' 'hw_accel=":+:nvidia"' \
    'video_rotation=":+:2"' 'video_resolution=":+:1280x720"' 'keep_aspect_ratio=":+:yes"')
VF=$(getv "$OUT" vf_chain)
assert_contains "rotation+nvidia → transpose=2"  "transpose=2"  "$VF"
assert_not_contains "rotation+nvidia → нет transpose_cuda"  "transpose_cuda"  "$VF"
assert_contains "rotation+nvidia → CPU scale"  "scale=trunc(min(1280"  "$VF"
assert_not_contains "rotation+nvidia → нет scale_cuda"  "scale_cuda"  "$VF"
assert_contains "rotation+nvidia → hwdownload в цепочке"  "hwdownload"  "$VF"

suite "script.sh: фиксы Task 4 (анализ исходника)"
src_sh="$(cat "$SCRIPT")"
# Muxer map: mkv/ts — расширения файла, не имена форматов ffmpeg
assert_contains "muxer map: matroska"  "matroska"  "$src_sh"
assert_contains "muxer map: mpegts"  "mpegts"  "$src_sh"
assert_contains "-f использует \$muxer_out"  '-f $muxer_out'  "$src_sh"
# transpose_cuda удалён из всего скрипта
assert_not_contains "нет несуществующего transpose_cuda"  "transpose_cuda"  "$src_sh"
# -nostdin в главном вызове ffmpeg (иначе ffmpeg съедает NUL-список из stdin цикла)
assert_contains "-nostdin в main ffmpeg"  '"$ffmpeg" -nostdin -hide_banner'  "$src_sh"
# Цикл чтения файлов: read -r -d '' (без -r теряются backslash в путях)
assert_not_contains "нет read без -r (буквальный \$'\\\\0')"  "while read -d \$'\\0' full_path"  "$src_sh"
# Экранирование субтитров: backslash → forward slash перед остальным.
# Сделано подстановкой параметра, а не sed: правило для апострофа (' → \'\'')
# внутри sed-скрипта в кавычках нечитаемо и ломается при малейшей правке.
assert_contains "субтитры: backslash → slash"  'sub_escaped="${sub_file//\\//}"'  "$src_sh"
# Апостроф требует ДВУХ уровней экранирования (граф фильтров → опции фильтра).
# Проверено на настоящем ffmpeg 8.1.2: и \' , и '\'' по отдельности дают
# «Unable to open …/its video» — файл в папке вроде «John's videos» падал всегда.
assert_contains "субтитры: апостроф экранирован двухуровнево" '_sq_esc="\\'"'"'\\'"'"''"'"'"'  "$src_sh"

suite "script.sh: фиксы Task 6 (copy_codecs ext, Duration N/A)"
# copy_codecs: current_format_out из источника ДО existence-check
cc_ln=$(grep -nF 'current_format_out="${full_path##*.}"' "$SCRIPT" | head -1 | cut -d: -f1)
# Ищем именно existence-check (он читает готовый файл в folder_destination), а не
# любой `-f null -`: такой же проверкой пользуются publish_result и merge, и якорь
# «первое вхождение» указывал бы на них, а не на проверяемое место.
chk_ln=$(grep -nF -- '-f null - 2>/dev/null' "$SCRIPT" | grep -F 'folder_destination' | head -1 | cut -d: -f1)
order="bad"; [ -n "$cc_ln" ] && [ -n "$chk_ln" ] && [ "$cc_ln" -lt "$chk_ln" ] && order="ok"
assert_eq "copy_codecs ext вычислен ДО existence-check"  "ok"  "$order"
# Duration N/A → num=(0) fallback
assert_contains "Duration N/A → num fallback"  'if [ ${#num[@]} -eq 0 ]; then'  "$src_sh"

suite "script.sh: out_time только в формате ffmpeg"
# Определение берётся из production, как show_progress_bar в test_21.
eval "$(sed -n -e '/^progress_time_us() {/,/^}/p' -e '/^progress_duration_us() {/,/^}/p' "$SCRIPT")"
progress_time_us '01:05:30.123456'
assert_eq "часы, минуты, секунды и микросекунды" "3930123456" "$PROGRESS_US"
progress_time_us '00:08:09'
assert_eq "ведущие нули — десятичные" "489000000" "$PROGRESS_US"
progress_time_us '00:00:00.25'
assert_eq "прогресс субсекундного сегмента" "250000" "$PROGRESS_US"
for _bad_time in '05:30' 'N/A' '00::01' ''; do
    if progress_time_us "$_bad_time"; then
        fail "неполное время '$_bad_time' пропущено" "отказ" "$PROGRESS_US"
    else
        assert_eq "неполное время '$_bad_time' пропущено" "0" "$PROGRESS_US"
    fi
done
progress_duration_us 1 4
assert_eq "ускорение сохраняет длительность меньше секунды" "250000" "$PROGRESS_DURATION_US"
progress_duration_us 3 0.5
assert_eq "замедление удлиняет шкалу прогресса" "6000000" "$PROGRESS_DURATION_US"

suite "Размер в сводке: повреждённое значение безопасно"
eval "$(sed -n '/^human_size() {/,/^}/p' "$SCRIPT")"
for _bad_size in '' bad '-1'; do
    assert_eq "размер '$_bad_size' → 0 KB без ошибок" "0 KB" "$(human_size "$_bad_size" 2>&1)"
done
assert_eq "размер 1 MiB" "1.0 MB" "$(human_size 1048576)"

suite "Медиа-информация: Audio в метаданных не является дорожкой"
eval "$(sed -n '/^parse_media_info() {/,/^}/p' "$SCRIPT")"
parse_media_info $'    title: Audio: bogus\n  Duration: 01:02:03.45, bitrate: 1000 kb/s\n    Stream #0:0: Video: h264, Audio: fake\n    Stream #0:1(eng): Audio: aac, 48000 Hz'
assert_eq "кодек взят из аудиодорожки" "aac" "$MI_ACODEC"
assert_eq "дробная часть Duration сохранена" "01:02:03.45" "$MI_DUR"

suite "Сводка размеров: рост и округление"
_size_block=$(sed -n '/^if \[ "$total_in_bytes" -gt 0 \]; then/,/^fi/p' "$SCRIPT")
# Счётчики читает извлечённый из production блок сводки через eval.
# shellcheck disable=SC2034
total_in_bytes=1000; total_out_bytes=1156
_size_out=$(eval "$_size_block")
assert_contains "рост объёма назван увеличением" "увеличение 16%" "$_size_out"
# shellcheck disable=SC2034
total_out_bytes=756
_size_out=$(eval "$_size_block")
assert_contains "сжатие округляется" "сжатие 24%" "$_size_out"
# shellcheck disable=SC2034
total_out_bytes=744
_size_out=$(eval "$_size_block")
assert_contains "дробь больше половины округляется вверх" "сжатие 26%" "$_size_out"

rm -rf "$EMPTY_DIR"
summary
