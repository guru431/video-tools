#!/bin/bash
# ============================================================
# test_04_integration.sh — Интеграционный тест YT-DLP пайплайна
# Запускает настоящий скрипт с mock yt-dlp
# Проверяет что аргументы передаются корректно
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
MOCKS_DIR="$TESTS_DIR/mocks"

source "$TESTS_DIR/lib/framework.sh"

YTDLP_SCRIPT="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v22.sh"
YTDLP_LOG="/tmp/mock_ytdlp_int_$$.txt"
OUTPUT_DIR="/tmp/test_ytdlp_out_$$"
FAKE_URL="https://www.youtube.com/watch?v=dQw4w9WgXcQ"

# Отсутствие production-скрипта — это ПРОВАЛ, а не пропуск. Раньше здесь были
# skip + exit 0: переименованный или удалённый entrypoint давал зелёный тест,
# ничего при этом не проверив, — то есть suite молча переставал что-либо охранять.
if [ ! -f "$YTDLP_SCRIPT" ]; then
    suite "Интеграция: yt-dlp script"
    fail "production-скрипт на месте" "$YTDLP_SCRIPT" "файл не найден — интеграционный тест ничего не проверяет"
    summary
    exit 1
fi

mkdir -p "$OUTPUT_DIR"

# ── Вспомогательная: запуск скрипта с конкретными аргументами ───────────────
# timeout 10s — защита от зависания (если mock не подхватился и скрипт пошёл в реальную сеть).
# command -v timeout: на Windows Git Bash coreutils-timeout есть; если нет — без таймаута.
TIMEOUT_BIN=""
if command -v timeout >/dev/null 2>&1; then TIMEOUT_BIN="timeout 10"; fi

run_script() {
    rm -f "$YTDLP_LOG"
    # YTDLP_BIN форсирует mock даже если рядом со скриптом лежит реальный yt-dlp.exe
    # (иначе скрипт берёт локальный бинарь и тест уходит в реальную сеть)
    MOCK_YTDLP_LOG="$YTDLP_LOG" \
    YTDLP_BIN="$MOCKS_DIR/yt-dlp" \
    PATH="$MOCKS_DIR:$PATH" \
    $TIMEOUT_BIN bash "$YTDLP_SCRIPT" --config "$TEST_CONFIG" "$@" </dev/null 2>/dev/null
}

# ── Тестовый config во ВРЕМЕННОМ файле (передаётся скрипту через --config) ──
# Раньше тест перезаписывал боевой yt-dlp/config.ini и восстанавливал в конце —
# при падении между записью и restore репозиторный конфиг оставался затёртым.
# Теперь репозиторий не трогаем: --config указывает скрипт на temp-файл.
TEST_CONFIG=$(mktemp_suffix "${TMPDIR:-/tmp}/ytdlp_test_config_" .ini)

write_test_config() {
    cat > "$TEST_CONFIG" << EOF
[proxy]
url =

[cookies]
method = none
browser = chrome
file =

[output]
base_dir = $OUTPUT_DIR
template = %(title)s.%(ext)s
playlist_template = %(playlist_title)s/%(title)s.%(ext)s

[download]
default_quality = 720
continue_on_error = true
use_archive = false
archive_file =

[subtitles]
lang = ru
format = vtt

[batch]
date_range =
sleep_requests = 0
sleep_interval = 0
max_sleep_interval = 0
sleep_subtitles = 0

[translation]
enabled = false
target_lang = ru
voice_style = live
mode = dual_track
EOF
}

write_test_config

# ══════════════════════════════════════════════════════════════
suite "Интеграция: базовый вызов (URL + качество 720)"
# ══════════════════════════════════════════════════════════════

run_script --quality 720 "$FAKE_URL"

# Отсутствие лога — это ПРОВАЛ, а не пропуск. Прежняя ветка `skip` ссылалась на
# sed-форки в read_config, которых нет с тех пор, как парсер переписан: прогон
# production-скрипта с моком занимает ~2 с и на этой Windows-машине. Пока ветка
# существовала, любая регрессия ДО вызова yt-dlp (--config, load_config, parse_args,
# build_format_args) давала pass=1..2 skip=5..6 fail=0 — зелёный suite на всех линиях
# CI, а STRICT_SKIP считает только целиком пропущенные файлы. Тот же выбор уже сделан
# в tests/ffmpeg/test_07_integration.sh.
if [ -f "$YTDLP_LOG" ]; then
    pass "mock yt-dlp был вызван"
    CALL=$(cat "$YTDLP_LOG")
    assert_contains "URL передан в mock"           "$FAKE_URL"          "$CALL"
    assert_contains "качество 720 → height<=720"   "height<=720"        "$CALL"
else
    fail "mock yt-dlp был вызван" "лог мока создан" "лога нет — скрипт упал до вызова yt-dlp"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: качество 1080"
# ══════════════════════════════════════════════════════════════

run_script --quality 1080 "$FAKE_URL"

if [ -f "$YTDLP_LOG" ]; then
    CALL=$(cat "$YTDLP_LOG")
    assert_contains "1080 → height<=1080"  "height<=1080"  "$CALL"
else
    fail "mock yt-dlp вызван при --quality 1080" "лог мока создан" "лога нет — скрипт упал до вызова yt-dlp"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: пресет avc1_https"
# ══════════════════════════════════════════════════════════════

run_script --quality 720 --format avc1_https "$FAKE_URL"

if [ -f "$YTDLP_LOG" ]; then
    CALL=$(cat "$YTDLP_LOG")
    # avc1_https + 720 = "-f 140+136/135/134"
    assert_contains "avc1_https 720 → числовые ID"  "140+136"  "$CALL"
else
    fail "avc1_https 720 → числовые ID" "лог мока создан" "лога нет — скрипт упал до вызова yt-dlp"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: cookies browser"
# ══════════════════════════════════════════════════════════════

run_script --cookies browser --quality 720 "$FAKE_URL"

if [ -f "$YTDLP_LOG" ]; then
    CALL=$(cat "$YTDLP_LOG")
    # Должен быть --cookies-from-browser chrome (из config)
    assert_contains "cookies browser → --cookies-from-browser"  \
        "--cookies-from-browser"  "$CALL"
else
    fail "cookies browser → --cookies-from-browser" "лог мока создан" "лога нет — скрипт упал до вызова yt-dlp"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: субтитры (--subs)"
# ══════════════════════════════════════════════════════════════

run_script --subs "$FAKE_URL"

if [ -f "$YTDLP_LOG" ]; then
    CALL=$(cat "$YTDLP_LOG")
    assert_contains "subs → --write-auto-sub"   "--write-auto-sub"   "$CALL"
    assert_contains "subs → --skip-download"    "--skip-download"    "$CALL"
    assert_contains "subs → --sub-langs ru"     "--sub-langs ru"     "$CALL"
else
    fail "subs → --write-auto-sub" "лог мока создан" "лога нет — скрипт упал до вызова yt-dlp"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: --help не вызывает yt-dlp"
# ══════════════════════════════════════════════════════════════

rm -f "$YTDLP_LOG"
run_script --help

if [ ! -f "$YTDLP_LOG" ]; then
    pass "--help: yt-dlp НЕ вызывается"
else
    fail "--help: yt-dlp НЕ должен вызываться" "нет лога" "лог создан"
fi

# ══════════════════════════════════════════════════════════════
suite "Интеграция: --dry-run печатает команду и НЕ вызывает yt-dlp"
# ══════════════════════════════════════════════════════════════

rm -f "$YTDLP_LOG"
DRY_OUT=$(MOCK_YTDLP_LOG="$YTDLP_LOG" YTDLP_BIN="$MOCKS_DIR/yt-dlp" PATH="$MOCKS_DIR:$PATH" \
    $TIMEOUT_BIN bash "$YTDLP_SCRIPT" --config "$TEST_CONFIG" --dry-run --quality 1080 "$FAKE_URL" </dev/null 2>/dev/null)

if echo "$DRY_OUT" | grep -qF -- "[DRY-RUN]"; then
    assert_contains "dry-run: метка [DRY-RUN]"   "[DRY-RUN]"      "$DRY_OUT"
    assert_contains "dry-run: URL в команде"     "$FAKE_URL"     "$DRY_OUT"
    assert_contains "dry-run: качество 1080"     "height<=1080"  "$DRY_OUT"
    if [ ! -f "$YTDLP_LOG" ]; then
        pass "dry-run: yt-dlp НЕ вызван"
    else
        fail "dry-run: yt-dlp НЕ должен вызываться" "нет лога" "лог создан"
    fi
else
    fail "dry-run печатает [DRY-RUN]" "метка [DRY-RUN] в выводе" "её нет — скрипт упал до печати команды"
fi

suite "Нативный yt-dlp: CRLF, повтор и два ID с одним заголовком"
case "$OSTYPE" in
msys*|cygwin*)
    if command -v yt-dlp.exe >/dev/null 2>&1 && command -v ffmpeg.exe >/dev/null 2>&1; then
        native=$(mktemp -d "${TMPDIR:-/tmp}/yt_native_XXXXXX")
        native_win=$(cygpath -am "$native")
        manifest="$native/media.txt"
        native_archive="$native/archive.txt"
        native_template='%(title)s [%(file_identity)s].%(ext)s'
        identity_args=(--parse-metadata 'id:%(file_identity)s' --replace-in-metadata file_identity '_' '__' --replace-in-metadata file_identity '([A-Z])' '_\1' --replace-in-metadata file_identity '^' 'v')
        for id in first First; do
            color=red; slot=1; encoded_id=vfirst
            if [ "$id" = First ]; then color=blue; slot=2; encoded_id=v_First; fi
            if ! ffmpeg.exe -hide_banner -loglevel error -f lavfi -i "color=$color:s=32x32:d=0.25" -c:v libx264 -y "$native/fixture-$slot.mp4"; then
                fail "создан MP4 для $id" "успех FFmpeg" "ошибка"
                continue
            fi
            printf '{"id":"%s","title":"fixture","ext":"mp4","protocol":"file","extractor":"generic","extractor_key":"Generic","url":"file:///%s/fixture-%s.mp4","webpage_url":"https://example.invalid/fixture"}\n' \
                "$id" "$native_win" "$slot" > "$native/fixture-$slot.json"
            yt-dlp.exe --ignore-config --enable-file-urls --no-warnings --no-overwrites \
                "${identity_args[@]}" --load-info-json "$native/fixture-$slot.json" -o "$native_win/$native_template" \
                --download-archive "$native_archive" --print-to-file after_move:filepath "$manifest" >/dev/null
            assert_eq "скачан $id" 0 "$?"
            assert_eq "штатное имя различает ID $id" 1 "$(grep -cE "fixture .*${encoded_id}.*\\.mp4" "$manifest")"
        done
        # Путь к проверяемому скрипту вычислен от корня репозитория.
        # shellcheck disable=SC1090
        production_paths=$(source "$YTDLP_SCRIPT"; manifest_video_paths "$manifest")
        assert_eq "Bash прочитал два пути из нативного манифеста" 2 "$(printf '%s\n' "$production_paths" | grep -c 'fixture .*\.mp4$')"
        test_ps="$native/read-manifest.ps1"
        cat > "$test_ps" <<'PS1'
param($Script, $Manifest)
$env:YTDLP_TEST = '1'
. $Script
$actual = @(Get-ManifestMedia $Manifest)
if ($actual.Count -ne 2) { exit 1 }
PS1
        powershell.exe -NoProfile -File "$(cygpath -am "$test_ps")" -Script "$(cygpath -am "$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v22.ps1")" -Manifest "$(cygpath -am "$manifest")"
        assert_eq "PowerShell прочитал оба абсолютных пути" 0 "$?"
        before=$(wc -c < "$manifest")
        yt-dlp.exe --ignore-config --enable-file-urls --no-warnings --no-overwrites \
            "${identity_args[@]}" --load-info-json "$native/fixture-1.json" -o "$native_win/$native_template" \
            --download-archive "$native_archive" --print-to-file after_move:filepath "$manifest" >/dev/null
        assert_eq "архив не выдал повторный after_move" "$before" "$(wc -c < "$manifest")"
        assert_eq "в архиве два ID" 2 "$(wc -l < "$native_archive" | tr -d ' ')"
        rm -rf -- "$native"
    else
        skip_required "стык с нативным yt-dlp" "нужны yt-dlp.exe и ffmpeg.exe"
    fi ;;
*) skip "стык с нативным yt-dlp" "проверка Windows CRLF" ;;
esac

# ── Cleanup (боевой yt-dlp/config.ini не трогали) ─────────────
rm -f "$TEST_CONFIG"
rm -f "$YTDLP_LOG"
rm -rf "$OUTPUT_DIR"

summary
