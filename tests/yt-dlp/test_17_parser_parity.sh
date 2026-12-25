#!/bin/bash
TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
source "$TESTS_DIR/lib/framework.sh"
source "$TESTS_DIR/lib/rust_parity.sh"
source "$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v22.sh" < /dev/null
suite "Загрузчик: общий INI с BOM, комментариями и повторами"
CONFIG_FILE="$TESTS_DIR/fixtures/config_parity.ini"
export VIDEO_EXPAND_LIMIT='${VIDEO_EXPAND_LIMIT}x'
export VIDEO_EXPAND_DOUBLE='${VIDEO_EXPAND_DOUBLE}${VIDEO_EXPAND_DOUBLE}'
assert_eq "кавычки и первый дубликат" "title # part" "$(read_config template output)"
assert_eq "табуляция не открывает комментарий" $'folder\t# retained' "$(read_config base_dir output)"
assert_empty "рекурсивное удвоение ограничено" "$(read_config double probe 2>/dev/null)"
assert_contains "предупреждение о 32 шагах" "32" "$(read_config limit probe 2>&1)"
if command -v powershell.exe >/dev/null; then
    actual=$(YTDLP_CONFIG="$(cygpath -aw "$CONFIG_FILE")" YTDLP_TEST=1 powershell.exe -NoProfile -NonInteractive -Command "
        [Console]::OutputEncoding=[Text.Encoding]::UTF8
        . '$(cygpath -aw "$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v22.ps1")'
        Read-Config template output
        Read-Config base_dir output
        Write-Output (\$cfg_transOrigVol + '|' + \$cfg_transTransVol)
        Write-Output \$script:startupWarnings" </dev/null | tr -d '\r')
    assert_contains "PowerShell: кавычки и дубликат" "title # part" "$actual"
    assert_contains "PowerShell: табуляция" $'folder\t# retained' "$actual"
    assert_contains "PowerShell: громкость" '0.3|1.25' "$actual"
    assert_contains "PowerShell: лимит" '32' "$actual"
else skip_required "PowerShell INI" "нужна Windows"; fi
check_rust_fixture yt-dlp tests::config_parity
summary
