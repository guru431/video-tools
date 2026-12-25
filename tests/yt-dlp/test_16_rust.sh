#!/bin/bash
# Native Rust GUI tests share the Windows-only production modules.
TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$TESTS_DIR/lib/framework.sh"
suite "Video Downloader R — Windows"
case "$OSTYPE" in
    msys*|cygwin*)
        if ! command -v cargo >/dev/null 2>&1; then
            if [ "${CI:-}" = true ]; then skip_required "Rust GUI" "cargo не установлен"; else skip "Rust GUI" "cargo не установлен"; fi
        elif cargo test --locked --manifest-path "$TESTS_DIR/../yt-dlp/rust/Cargo.toml"; then
            pass "Rust GUI: cargo test --locked"
        else
            fail "Rust GUI: cargo test --locked" "exit 0" "ошибка сборки или тестов"
        fi
        if [ "${VIDEO_TEST_PORTABLE:-0}" = "1" ]; then
            if python "$TESTS_DIR/../yt-dlp/rust/check_gui.py"; then
                pass "Rust GUI, поиск внешних программ и загрузка через локальный HTTP"
            else
                fail "Проверка Rust GUI с внешними программами" "exit 0" "ошибка проверки GUI"
            fi
        fi
        ;;
    *) skip "Rust GUI" "нужна Windows" ;;
esac
summary
