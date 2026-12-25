#!/bin/bash
TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
source "$TESTS_DIR/lib/framework.sh"
suite "Общее состояние Bash, PowerShell, CMD и Rust"
case "$OSTYPE" in msys*|cygwin*) ;; *) skip "состояние" "нужна Windows"; summary; exit 0 ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/state_parity.XXXXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
cp "$PROJECT_DIR"/ffmpeg/*.{ps1,sh,cmd} "$work/" || exit 1
win=$(cygpath -aw "$work")
export FFCONV_STATE_DIR="$win\state" MOCK_FFMPEG_LOG="$win\argv"
if ! powershell -NoProfile -Command "Add-Type -Path '$(cygpath -aw "$TESTS_DIR/mocks/ffmpeg.cs")' -OutputAssembly '$win\ffmpeg.exe' -OutputType ConsoleApplication"; then
    fail "сборка мока" "успех" "Add-Type"
    summary; exit 1
fi
engines=(sh ps1 cmd)
if command -v cargo >/dev/null; then
    project="$PROJECT_DIR/ffmpeg/rust"
    if cargo build --locked --manifest-path "$project/Cargo.toml" &&
        cp "$(cygpath -au "${CARGO_TARGET_DIR:-$project/target}")/debug/video-converter.exe" "$work/converter.exe"; then
        engines+=(rust)
    else fail "сборка конвертера" "успех" "cargo build"; fi
else skip "проверка Rust" "cargo не установлен"; fi

invoke_converter() {
    case "$1" in
        sh) bash "$work/FFmpeg_Converter_run_v22.sh" ;;
        ps1) powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$win\FFmpeg_Converter_run_v22.ps1" ;;
        cmd) cmd //c "$win\FFmpeg_Converter_run_v22.cmd" ;;
        rust) "$work/converter.exe" --run ;;
    esac
}

for scenario in nested local split; do
    mkdir "$work/$scenario"
    printf 'source' > "$work/$scenario/movie.avi"
    dest="$scenario"; length=-00-00-05
    if [ "$scenario" = nested ]; then dest="$scenario/result"; fi
    if [ "$scenario" = split ]; then length=+00-00-05; fi
    pass_number=0
    for engine in "${engines[@]}" "${engines[@]}" sh; do
        overwrite=no
        if [ "$engine" = sh ]; then pass_number=$((pass_number + 1)); fi
        if [ "$pass_number" -eq 2 ]; then overwrite=yes; fi
        cat > "$work/config.ini" <<EOF
[folders]
source=$scenario
destination=$dest
[options]
overwrite_existing=$overwrite
[other]
format_files_in=avi
[video]
resolution=-1280x720
[split]
length=$length
EOF
        : > "$work/argv"
        result=$(invoke_converter "$engine" < /dev/null 2>&1); rc=$?
        if [ "$rc" != 0 ]; then fail "$scenario $engine" "успех" "$result"; continue; fi
        recorded=$(<"$work/argv")
        if [ "$overwrite" = no ] && [ -n "${done_once:-}" ]; then
            assert_not_contains "$scenario $engine: готовый файл не перекодирован" "-c:v libx264" "$recorded"
        fi
        done_once=1
        expected=movie.mp4
        if [ "$scenario" = split ]; then expected='movie (part.2).mp4'; fi
        assert_file_exists "$scenario $engine: результат" "$work/$dest/$expected"
        assert_eq "$scenario $engine: исходник" source "$(<"$work/$scenario/movie.avi")"
    done
    done_once=
done
summary
