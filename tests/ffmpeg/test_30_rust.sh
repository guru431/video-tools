#!/bin/bash
TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$TESTS_DIR/lib/framework.sh"
suite "Video Converter R — Windows"
case "$OSTYPE" in
    msys*|cygwin*)
        project="$TESTS_DIR/../ffmpeg/rust"
        if ! command -v cargo >/dev/null 2>&1; then
            if [ "${CI:-}" = true ]; then skip_required "Video Converter R" "cargo не установлен"; else skip "Video Converter R" "cargo не установлен"; fi
        elif cargo test --locked --manifest-path "$project/Cargo.toml"; then
            pass "Video Converter R: cargo test --locked"
        else
            fail "Video Converter R" "exit 0" "ошибка сборки или тестов"
        fi
        if [ "${VIDEO_TEST_PORTABLE:-0}" = "1" ]; then
            if python "$project/check_gui.py"; then
                pass "Video Converter R: GUI, FFmpeg и локальные службы"
            else
                fail "Video Converter R: сквозная проверка" "exit 0" "ошибка"
            fi
        fi
        ;;
    *) skip "Video Converter R" "нужна Windows" ;;
esac
summary
