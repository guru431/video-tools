#!/bin/bash
# ============================================================
# test_08_ps1_audio_video.sh — Тест PS1: аудио/видео аргументы
# Тестирует построение аргументов -c:a, -b:a, -ac, -ar,
# -c:v, -r, -crf, -b:v, а также copy_codecs + фильтры.
# Использует inline PowerShell без запуска полного скрипта.
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"

source "$TESTS_DIR/lib/framework.sh"

# PS1 тесты — только Windows (Windows PowerShell semantics, cygpath-пути). На Linux/CI пропускаем.
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*|*NT*) : ;; *) _ps_skip=1 ;; esac
if [ -n "${_ps_skip:-}" ] || { ! command -v powershell &>/dev/null && ! command -v pwsh &>/dev/null; }; then
    suite "PS1 audio/video аргументы"
    skip_required "Все PS1 тесты" "PowerShell не найден"
    summary
    exit 0
fi

PS_CMD="powershell"
command -v pwsh &>/dev/null && PS_CMD="pwsh"

suite "PS1: реальные аргументы конвертера"
work=$(mktemp -d "${TMPDIR:-/tmp}/ffargs.XXXXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
mkdir "$work/in"
printf video > "$work/in/sample.mp4"
cp "$PROJECT_DIR"/ffmpeg/*.ps1 "$work/"
cp "$TESTS_DIR/mocks/ffmpeg.cmd" "$work/"
win=$(cygpath -aw "$work")
run_ps1_args() {
    cat > "$work/config.ini" <<EOF
[folders]
source=in
destination=out
[audio]
codec=$1
channels=$2
bitrate=$3
sampling_rate=$4
[video]
codec=$5
framerate=$6
quality=$7
bitrate=$8
[options]
copy_codecs=$9
[other]
dry_run=yes
EOF
    FFCONV_STATE_DIR="$win\\state" MOCK_FFMPEG_DUMP="$(cygpath -aw "$TESTS_DIR/fixtures/ffmpeg-probe.txt")" \
        $PS_CMD -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command \
        "\$env:FFCONV_TEST='1'; . '$win\\FFmpeg_Converter_run_v22.ps1'; \$ffmpeg='$win\\ffmpeg.cmd'; . '$win\\FFmpeg_Converter_script.ps1'" </dev/null 2>&1 | tr -d '\r'
}
out=$(run_ps1_args +aac +2 +128 +48000 +libx264 +30 +23 -3000 no)
for arg in '-c:a aac' '-ac 2' '-b:a 128k' '-ar 48000' '-c:v libx264' '-r 30' '-crf 23'; do
    assert_contains "включено $arg" "$arg" "$out"
done
assert_not_contains "качество отключает битрейт" '-b:v ' "$out"
out=$(run_ps1_args -aac -2 -128 -48000 -libx264 -30 -23 +3000 no)
assert_contains "ограничение битрейта по видеопотоку" '-b:v 1808k' "$out"
for arg in -c:a -ac -b:a -ar -c:v -r -crf; do assert_not_contains "выключено $arg" " $arg " "$out"; done
out=$(run_ps1_args +aac +2 +128 +48000 +libx264 +30 +23 -3000 yes)
assert_contains "копирование без перекодирования" '-c copy' "$out"
out=$(run_ps1_args +libmp3lame +1 +192 -44100 +libx265 -25 +28 -2000 no)
for arg in '-c:a libmp3lame' '-ac 1' '-b:a 192k' '-c:v libx265' '-crf 28'; do
    assert_contains "другие кодеки $arg" "$arg" "$out"
done
assert_not_contains "частота отключена" '-ar 44100' "$out"

suite "remote PS1: локальные режимы и preflight"
_ffdir="$(cd "$PROJECT_DIR/ffmpeg" && pwd -W 2>/dev/null || echo "$PROJECT_DIR/ffmpeg")"
out="$($PS_CMD -NoProfile -NonInteractive -Command "
  \$remote_enabled='yes'; \$remote_endpoint=''; \$remote_api_key=''
  \$copy_codecs='yes'; \$merge_files='no'; \$create_frame='no'
  \$audio_only='no'; \$extract_audio_copy='no'
  . '$_ffdir/remote_client.ps1'
  Set-RemoteActive | Out-Null
  Write-Output \$script:remote_active
" 2>&1 | tr -d '\r' | tail -1)"
assert_eq "copy_codecs не уезжает" "no" "$out"

# Два разных «нет» обязаны различаться: локальный по замыслу режим и отказ
# preflight, после которого работать нельзя вовсе. Иначе прогон с пустым ключом
# тихо ушёл бы на локальный процессор — молчаливый откат, которого здесь нет.
out="$($PS_CMD -NoProfile -NonInteractive -Command "
  \$remote_enabled='yes'; \$remote_endpoint=''; \$remote_api_key=''
  \$copy_codecs='no'; \$merge_files='no'; \$create_frame='no'
  \$audio_only='no'; \$extract_audio_copy='no'
  . '$_ffdir/remote_client.ps1'
  Set-RemoteActive | Out-Null
  Write-Output \"fatal=\$(\$script:remote_fatal)\"
" 2>&1 | tr -d '\r')"
assert_contains "пустой адрес — это отказ, а не локальный режим" "fatal=True" "$out"
assert_contains "названа переменная" "TRANSCODE_URL" "$out"

summary
