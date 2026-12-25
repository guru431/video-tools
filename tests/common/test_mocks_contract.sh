#!/bin/bash
TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
source "$TESTS_DIR/lib/framework.sh"
suite "Контракт моков FFmpeg"
work=$(mktemp -d "${TMPDIR:-/tmp}/mock_contract.XXXXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
unset MOCK_FFMPEG_LOG
mocks=(sh)
case "$OSTYPE" in msys*|cygwin*) mocks+=(cmd) ;; esac
run_mock() {
    if [ "$mock" = sh ]; then "$TESTS_DIR/mocks/ffmpeg" "$@"
    else cmd //c "$(cygpath -aw "$TESTS_DIR/mocks/ffmpeg.cmd")" "$@"
    fi
}
for mock in "${mocks[@]}"; do
    enc=$(MOCK_FFMPEG_ENCODERS=nvenc run_mock -encoders)
    for codec in h264_nvenc hevc_nvenc av1_nvenc; do
        assert_contains "$mock: описание $codec" " $codec " "$enc"
    done
    file="$work/$mock"
    if [ "$mock" = cmd ]; then file=$(cygpath -aw "$file"); fi
    if run_mock -i in.mp4 "$file.xyz" >/dev/null 2>&1; then fail "$mock: неизвестное расширение" "отказ" "успех"
    else pass "$mock: неизвестное расширение"; fi
    run_mock -i in.mp4 -f mp4 "$file.xyz" >/dev/null 2>&1
    assert_file_exists "$mock: явный формат" "$work/$mock.xyz"
    run_mock -i in.mp4 "${file}_%05d.png" >/dev/null 2>&1
    run_mock -i in.mp4 "${file}_sheet.png" >/dev/null 2>&1
    assert_file_exists "$mock: шаблон кадра" "$work/${mock}_00001.png"
    assert_file_exists "$mock: имя листа" "$work/${mock}_sheet.png"
done
if command -v ffmpeg >/dev/null; then
    enc=$(ffmpeg -hide_banner -encoders 2>/dev/null)
    if [[ $enc =~ [[:space:]]mpeg4[[:space:]]+[^[:space:]] ]]; then pass "FFmpeg: имя и описание в отдельных столбцах"
    else fail "реальный формат -encoders" "mpeg4 и описание" "не найдено"; fi
fi
summary
