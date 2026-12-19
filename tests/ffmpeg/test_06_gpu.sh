#!/bin/bash
# Путь к дот-сорсимому скрипту вычисляется в рантайме — следовать за `source`
# статический анализатор не может по определению (SC1090).
# shellcheck disable=SC1090
# ============================================================
# test_06_gpu.sh — Тест GPU (NVIDIA NVENC / Intel QSV)
# Управляется через MOCK_FFMPEG_ENCODERS=nvenc|qsv|""
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
SCRIPT="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.sh"

source "$TESTS_DIR/lib/framework.sh"

EMPTY_DIR=$(mktemp -d /tmp/test_gpu_XXXXXX)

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
    local encoders="$1"; shift
    # run_script вызывается через $(...), поэтому exit из production и trap
    # остаются в подоболочке. stdout содержит и предупреждения, и дамп.
    exec < /dev/null 2>&1
    export PATH="$TESTS_DIR/mocks:$PATH"
    export MOCK_FFMPEG_ENCODERS="$encoders"
    export MOCK_FFMPEG_LOG=/dev/null
    default_vars
    for ov in "$@"; do eval "$ov"; done
    # Переменные дампа выставляет подключаемый FFmpeg_Converter_script.sh.
    # shellcheck disable=SC2154
    trap 'printf "%s\n" "use_hw_accel=${use_hw_accel:-no}" "hw_accel_type=${hw_accel_type:-}" "set_video_codec=${set_video_codec:-}" "gpu_args=${gpu_args:-}" "crf_args=${crf_args:-}"' EXIT
    source "$SCRIPT"
}

read_dump_value() {
    local line
    DUMP_VALUE=""
    while IFS= read -r line; do
        case "$line" in
            "$1="*) DUMP_VALUE="${line#*=}"; return ;;
        esac
    done <<< "$OUT"
}

assert_gpu_var() {
    read_dump_value "$3"
    assert_eq "$1" "$2" "$DUMP_VALUE"
}

# ══════════════════════════════════════════════════════════════
suite "GPU NVIDIA: замена кодека"
# ══════════════════════════════════════════════════════════════

OUT=$(run_script "nvenc" 'hw_accel=":+:nvidia"' 'video_codec=":+:libx264"')
assert_gpu_var "nvidia: use_hw_accel=yes" "yes" use_hw_accel
assert_gpu_var "nvidia: hw_accel_type=nvidia" "nvidia" hw_accel_type
assert_gpu_var "nvidia: libx264 → h264_nvenc" "h264_nvenc" set_video_codec

OUT=$(run_script "nvenc" 'hw_accel=":+:nvidia"' 'video_codec=":+:libx265"')
assert_gpu_var "nvidia: libx265 → hevc_nvenc" "hevc_nvenc" set_video_codec

OUT=$(run_script "nvenc" 'hw_accel=":+:nvidia"' 'video_codec=":+:libsvtav1"')
assert_gpu_var "nvidia: libsvtav1 → av1_nvenc" "av1_nvenc" set_video_codec

# ══════════════════════════════════════════════════════════════
suite "GPU NVIDIA: параметры качества"
# ══════════════════════════════════════════════════════════════

OUT=$(run_script "nvenc" \
    'hw_accel=":+:nvidia"' 'video_codec=":+:libx264"' \
    'video_quality=":+:28"' 'gpu_preset=":+:p5"' 'gpu_tune=":+:hq"' 'gpu_rc=":+:vbr"')

read_dump_value gpu_args; GP=$DUMP_VALUE
read_dump_value crf_args; CR=$DUMP_VALUE
# F6: флаг качества выбирается по суффиксу энкодера и живёт в crf_args (nvenc → -cq);
# gpu_args держит только preset/tune/rc. Итоговая команда содержит -cq в любом случае.
assert_contains "nvidia: -cq 28 (crf_args)"  "-cq 28"     "$CR"
assert_contains "nvidia: -preset p5"  "-preset p5" "$GP"
assert_contains "nvidia: -tune hq"    "-tune hq"   "$GP"
assert_contains "nvidia: -rc vbr"     "-rc vbr"    "$GP"
assert_not_contains "nvidia: -cq не в gpu_args" "-cq" "$GP"

# ══════════════════════════════════════════════════════════════
suite "GPU Intel QSV: замена кодека"
# ══════════════════════════════════════════════════════════════

OUT=$(run_script "qsv" 'hw_accel=":+:intel"' 'video_codec=":+:libx264"')
assert_gpu_var "intel: use_hw_accel=yes" "yes" use_hw_accel
assert_gpu_var "intel: hw_accel_type=intel" "intel" hw_accel_type
assert_gpu_var "intel: libx264 → h264_qsv" "h264_qsv" set_video_codec

OUT=$(run_script "qsv" 'hw_accel=":+:intel"' 'video_codec=":+:libx265"')
assert_gpu_var "intel: libx265 → hevc_qsv" "hevc_qsv" set_video_codec

OUT=$(run_script "qsv" 'hw_accel=":+:intel"' 'video_codec=":+:libsvtav1"')
assert_gpu_var "intel: libsvtav1 → av1_qsv" "av1_qsv" set_video_codec

# ══════════════════════════════════════════════════════════════
suite "GPU Intel QSV: параметры качества"
# ══════════════════════════════════════════════════════════════

OUT=$(run_script "qsv" \
    'hw_accel=":+:intel"' 'video_codec=":+:libx264"' \
    'video_quality=":+:23"' 'gpu_preset=":+:fast"')

read_dump_value gpu_args; GP=$DUMP_VALUE
read_dump_value crf_args; CR=$DUMP_VALUE
assert_contains "intel: -global_quality 23 (crf_args)"  "-global_quality 23"  "$CR"
assert_contains "intel: -preset fast"        "-preset fast"        "$GP"
assert_not_contains "intel: -global_quality не в gpu_args" "-global_quality" "$GP"

# ══════════════════════════════════════════════════════════════
suite "GPU: NVENC не поддерживается (нет nvenc в mock)"
# ══════════════════════════════════════════════════════════════

OUT=$(run_script "" 'hw_accel=":+:nvidia"' 'video_codec=":+:libx264"')
assert_gpu_var "no nvenc: use_hw_accel=no" "no" use_hw_accel
assert_gpu_var "no nvenc: кодек без замены" "libx264" set_video_codec

# ══════════════════════════════════════════════════════════════
suite "GPU: hw_accel отключён (-)"
# ══════════════════════════════════════════════════════════════

OUT=$(run_script "nvenc" \
    'hw_accel=":-:nvidia"' 'video_codec=":+:libx264"' 'video_quality=":+:23"')
assert_gpu_var "hw disabled: use_hw_accel=no" "no" use_hw_accel
assert_gpu_var "hw disabled: кодек без замены" "libx264" set_video_codec
assert_gpu_var "hw disabled: crf_args=-crf 23" "-crf 23" crf_args

# ══════════════════════════════════════════════════════════════
suite "GPU: значение hw_accel (off и опечатка)"
# ══════════════════════════════════════════════════════════════
# off документирован в config.ini.example, но печатал «неизвестное значение»;
# в тексте предупреждения стояла секция [performance], а ключ живёт в [gpu].
OUT=$(run_script "nvenc" 'hw_accel=":+:off"' 'video_codec=":+:libx264"')
assert_gpu_var "hw_accel = +off: use_hw_accel=no" "no" use_hw_accel
assert_gpu_var "hw_accel = +off: кодек без замены" "libx264" set_video_codec
assert_not_contains "hw_accel = +off: без предупреждения" "Неизвестное значение" "$OUT"
OUT=$(run_script "nvenc" 'hw_accel=":+:nvidia"' 'video_codec=":-:libx264"')
assert_gpu_var "выключенный кодек остаётся пустым" "" set_video_codec
assert_not_contains "кодек выбирает FFmpeg без предупреждения о NVENC" "У кодека" "$OUT"
OUT=$(run_script "nvenc" 'hw_accel=":+:nvida"' 'video_codec=":+:libx264"')
assert_gpu_var "hw_accel = +nvida: use_hw_accel=no" "no" use_hw_accel
assert_contains "hw_accel = +nvida: предупреждение с [gpu] hw_accel" \
    "Неизвестное значение [gpu] hw_accel = 'nvida' (ожидается nvidia, intel или off)" "$OUT"
# Регистр значения не важен — как в .ps1 (switch) и GUI: «+NVIDIA» молча уводил на процессор.
OUT=$(run_script "nvenc" 'hw_accel=":+:NVIDIA"' 'video_codec=":+:libx264"')
assert_gpu_var "hw_accel = +NVIDIA: регистр не важен → GPU" "yes" use_hw_accel
assert_gpu_var "hw_accel = +NVIDIA: libx264 → h264_nvenc" "h264_nvenc" set_video_codec
assert_not_contains "hw_accel = +NVIDIA: без предупреждения" "Неизвестное значение" "$OUT"

# ══════════════════════════════════════════════════════════════
suite "F6: прямой hw-кодек при выключенном hw_accel → -cq/-global_quality, не -crf"
# ══════════════════════════════════════════════════════════════
# nvenc/qsv отвергают -crf; если пользователь указал h264_nvenc напрямую, а hw_accel
# выключен (или backend недоступен), флаг качества всё равно должен быть -cq/-global_quality.

OUT=$(run_script "" 'hw_accel=":-:nvidia"' 'video_codec=":+:h264_nvenc"' 'video_quality=":+:23"')
assert_gpu_var "h264_nvenc+hwoff: use_hw_accel=no" "no" use_hw_accel
assert_gpu_var "h264_nvenc+hwoff: crf_args=-cq 23" "-cq 23" crf_args

OUT=$(run_script "" 'hw_accel=":-:intel"' 'video_codec=":+:h264_qsv"' 'video_quality=":+:23"')
assert_gpu_var "h264_qsv+hwoff: crf_args=-global_quality 23" "-global_quality 23" crf_args

# ══════════════════════════════════════════════════════════════
suite "AMF: constant-quality через cqp + qp_i/qp_p/qp_b, а не несуществующий -qp"
# ══════════════════════════════════════════════════════════════
# AMD AMF (h264_amf/hevc_amf/av1_amf) не принимает одиночный `-qp N` — ffmpeg падал
# "Unrecognized option qp". CQP задаётся режимом cqp и отдельными -qp_i/-qp_p/-qp_b.
OUT=$(run_script "" 'hw_accel=":-:"' 'video_codec=":+:h264_amf"' 'video_quality=":+:23"')
assert_gpu_var "h264_amf: crf_args=cqp+qp_i/qp_p/qp_b" "-rc cqp -qp_i 23 -qp_p 23 -qp_b 23" crf_args
read_dump_value crf_args
assert_not_contains "h264_amf: нет одиночного -qp 23" "-qp 23" "$DUMP_VALUE"

# ── Cleanup ───────────────────────────────────────────────────
rm -rf "$EMPTY_DIR"

summary
