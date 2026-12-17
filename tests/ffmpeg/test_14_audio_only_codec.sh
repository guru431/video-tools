#!/bin/bash
# Путь к дот-сорсимому скрипту вычисляется в рантайме — следовать за `source`
# статический анализатор не может по определению (SC1090).
# shellcheck disable=SC1090
# ============================================================
# test_14_audio_only_codec.sh — F06: audio_only выводит контейнер+кодек
# из настроенного [audio] codec (а не форсит mp3/libmp3lame всегда).
#
# Маппинг (SPEC F06):
#   libmp3lame|mp3 -> mp3  / -c:a libmp3lame
#   aac            -> m4a  / -c:a aac
#   libopus|opus   -> opus / -c:a libopus
#   flac           -> flac / -c:a flac
#   libvorbis|vorbis -> ogg / -c:a libvorbis
#   unset/unknown  -> mp3  / -c:a libmp3lame (сегодняшнее поведение)
# При audio_only=yes: video_settings=-vn и НЕТ -b:v (set_video_bitrate_final пуст).
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
SCRIPT="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.sh"

source "$TESTS_DIR/lib/framework.sh"

EMPTY_DIR=$(mktemp -d /tmp/test_f06_XXXXXX)

# Значения читает ДОТ-СОРСНУТЫЙ production-скрипт, а не сам тест: связи между
# присваиванием здесь и чтением там shellcheck не видит и объявляет каждую
# переменную неиспользуемой. Директива стоит на функции, а не на файле, чтобы
# настоящая неиспользуемая переменная в остальном тесте по-прежнему ловилась.
# shellcheck disable=SC2034
default_vars() {
    folder_sources="$EMPTY_DIR"; folder_destination="$EMPTY_DIR"
    ffmpeg="$TESTS_DIR/mocks/ffmpeg"
    audio_number_channels=":+:2"; audio_bitrate=":+:128"
    audio_sampling_rate=":+:44100"; audio_normalize=":-:loudnorm"
    # video_bitrate включён — проверяем что в audio_only режиме он НЕ даёт -b:v
    video_codec=":+:libx264"; video_resolution=":-:1280x720"; video_bitrate=":+:2000"
    video_number_frames=":-:25"; video_rotation=":-:2"; video_subtitles=":-:burn"
    video_quality=":-:23"; keep_aspect_ratio=":+:yes"; output_container=":-:mp4"
    multithreads=":+:4"; parallel_files=":-:2"
    hw_accel=":-:nvidia"; gpu_preset=":-:p5"; gpu_tune=":-:hq"; gpu_rc=":-:vbr"
    playback_speed=":-:1.0"; start_coding=":-:01-00-00"; length_coding=":-:00-05-00"
    split_by_silence="no"; silence_duration="2.0"; silence_threshold="-30dB"
    save_old_extension="no"; format_files_in="mp4,mkv,avi"
    subtitles_style=""; dry_run="no"; enable_log="no"; log_file=""
    audio_only="yes"; merge_files="no"; create_frame="no"
    copy_codecs="no"; extract_audio_copy="no"
}

dump_audio_args() {
    # Сохраняем stdout для дампа: production вызывает exit даже на пустом входе.
    exec 3>&1 < /dev/null
    export PATH="$TESTS_DIR/mocks:$PATH"
    export MOCK_FFMPEG_ENCODERS=""
    export MOCK_FFMPEG_LOG=/dev/null
    default_vars
    # FFmpeg_Converter_script.sh читает audio_codec и выставляет переменные дампа.
    # shellcheck disable=SC2034
    audio_codec=":+:$1"
    # shellcheck disable=SC2154
    trap 'printf "%s\n" "${format_files_out:-}" "${set_audio_codec:-}" "${video_settings:-}" "${set_video_bitrate_final:-}" "${audio_settings:-}" >&3' EXIT
    source "$SCRIPT" > /dev/null 2>&1
}

run_case() {
    {
        IFS= read -r FORMAT
        IFS= read -r AUDIO_CODEC_ARG
        IFS= read -r VIDEO_SETTINGS
        IFS= read -r VIDEO_BITRATE
        IFS= read -r AUDIO_SETTINGS
    } <<< "$(dump_audio_args "$1")"
}

# ══════════════════════════════════════════════════════════════
suite "F06: aac → m4a / -c:a aac (НЕ форсированный mp3)"
# ══════════════════════════════════════════════════════════════

run_case aac
assert_eq "aac: format=m4a"     "m4a"      "$FORMAT"
assert_eq "aac: -c:a aac"       "-c:a aac" "$AUDIO_CODEC_ARG"
assert_eq "aac: video_settings=-vn"  "-vn" "$VIDEO_SETTINGS"
assert_empty "aac: НЕТ -b:v в audio_only"  "$VIDEO_BITRATE"
assert_not_contains "aac: audio_settings без -b:v"  "-b:v"  "$AUDIO_SETTINGS"

# ══════════════════════════════════════════════════════════════
suite "F06: libmp3lame / mp3 → mp3 / -c:a libmp3lame"
# ══════════════════════════════════════════════════════════════

run_case libmp3lame
assert_eq "libmp3lame: format=mp3"        "mp3"             "$FORMAT"
assert_eq "libmp3lame: -c:a libmp3lame"   "-c:a libmp3lame" "$AUDIO_CODEC_ARG"

run_case mp3
assert_eq "mp3: format=mp3"        "mp3"             "$FORMAT"
assert_eq "mp3: -c:a libmp3lame"   "-c:a libmp3lame" "$AUDIO_CODEC_ARG"

# ══════════════════════════════════════════════════════════════
suite "F06: opus / libopus → opus / -c:a libopus"
# ══════════════════════════════════════════════════════════════

run_case libopus
assert_eq "libopus: format=opus"    "opus"        "$FORMAT"
assert_eq "libopus: -c:a libopus"   "-c:a libopus" "$AUDIO_CODEC_ARG"

run_case opus
assert_eq "opus: format=opus"    "opus"         "$FORMAT"
assert_eq "opus: -c:a libopus"   "-c:a libopus" "$AUDIO_CODEC_ARG"

# ══════════════════════════════════════════════════════════════
suite "F06: flac → flac / -c:a flac"
# ══════════════════════════════════════════════════════════════

run_case flac
assert_eq "flac: format=flac"   "flac"      "$FORMAT"
assert_eq "flac: -c:a flac"     "-c:a flac" "$AUDIO_CODEC_ARG"

# ══════════════════════════════════════════════════════════════
suite "F06: libvorbis / vorbis → ogg / -c:a libvorbis"
# ══════════════════════════════════════════════════════════════

run_case libvorbis
assert_eq "libvorbis: format=ogg"     "ogg"           "$FORMAT"
assert_eq "libvorbis: -c:a libvorbis" "-c:a libvorbis" "$AUDIO_CODEC_ARG"

run_case vorbis
assert_eq "vorbis: format=ogg"     "ogg"            "$FORMAT"
assert_eq "vorbis: -c:a libvorbis" "-c:a libvorbis" "$AUDIO_CODEC_ARG"

# ══════════════════════════════════════════════════════════════
suite "F06: неизвестный/unset codec → mp3 / -c:a libmp3lame (fallback)"
# ══════════════════════════════════════════════════════════════

run_case somethingweird
assert_eq "unknown: format=mp3"        "mp3"             "$FORMAT"
assert_eq "unknown: -c:a libmp3lame"   "-c:a libmp3lame" "$AUDIO_CODEC_ARG"

rm -rf "$EMPTY_DIR"
summary
