#!/bin/bash
# ============================================================
# test_05_cmd.sh — Тест CMD yt-dlp: формат, cookies, перевод, Bug 7
# Тестирует: quality×format матрицу, cookie_choice→cookie_arg,
# translate_choice→translate_lang/mode, Bug7 (dl_errorlevel fix).
# Использует cmd.exe через inline .cmd скрипты.
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"

source "$TESTS_DIR/lib/framework.sh"

# Проверяем доступность cmd (Git Bash на Windows)
if ! cmd //c "exit 0" &>/dev/null; then
    suite "CMD yt-dlp тесты"
    skip_required "Все CMD тесты" "cmd.exe не доступен"
    summary
    exit 0
fi

# ── Реальная таблица форматов CMD: сканируем исходник, а не дублируем ──────
# Раньше здесь был свой захардкоженный (и протухший) дубликат format/quality
# таблицы с битыми itag (20/18, 24, 26, 28). После фикса F21/F31 проверяем
# непосредственно production-исходник, чтобы тест не расходился с кодом.
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
DLP_CMD="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v22.cmd"
CMD_SRC="$(cat "$DLP_CMD")"

# ══════════════════════════════════════════════════════════════
suite "CMD yt-dlp: avc1_best (ext=m4a workaround)"
# ══════════════════════════════════════════════════════════════
# CMD использует плейсхолдеры Q (кавычка) и LE (<=), декодируемые в рантайме.

assert_contains "audio → bestaudio[ext=m4a]"  "save_settings=-f bestaudio[ext=m4a]/bestaudio"  "$CMD_SRC"
assert_contains "720p → heightLE720"          "heightLE720"          "$CMD_SRC"
assert_contains "720p → vcodec^=avc1"         "vcodec^=avc1"         "$CMD_SRC"
assert_contains "2160p → heightLE2160"        "heightLE2160"         "$CMD_SRC"

# ══════════════════════════════════════════════════════════════
suite "CMD yt-dlp: avc1_https (исправленные itag)"
# ══════════════════════════════════════════════════════════════

assert_contains "audio → 140"               "save_settings=-f 140\""  "$CMD_SRC"
# Аудио повторяется в КАЖДОЙ альтернативе: в yt-dlp «+» связывает сильнее «/»,
# поэтому 140+136/135/134 = (140+136)/135/134 — без 136 качалось ТОЛЬКО 135,
# то есть видео без звука с кодом возврата 0.
assert_contains "720p → 140+136/140+135/140+134"    "140+136/140+135/140+134"  "$CMD_SRC"
assert_contains "1440p → 140+264 (не битый 140+138)"  "140+264"  "$CMD_SRC"
assert_contains "2160p → 140+266 (не битый 140+139)"  "140+266"  "$CMD_SRC"
assert_not_contains "нет битого аудио-itag 138"  "140+138"  "$CMD_SRC"
assert_not_contains "нет битого аудио-itag 139"  "140+139"  "$CMD_SRC"

# ══════════════════════════════════════════════════════════════
suite "CMD yt-dlp: avc1_m3u8 (исправленные itag)"
# ══════════════════════════════════════════════════════════════

assert_contains "720p → 234+232/234+231/234+230"  "234+232/234+231/234+230"  "$CMD_SRC"
assert_contains "1080p → 270+234 (не битый 234+233)"  "270+234"  "$CMD_SRC"
assert_not_contains "нет битого 234+233"  "234+233"  "$CMD_SRC"

# ══════════════════════════════════════════════════════════════
suite "CMD yt-dlp: old_combo (исправленные legacy itag — F21)"
# ══════════════════════════════════════════════════════════════
# F21: old_combo чинится на 140 / 18 / 59/22/18 / 22/18 / 37/22/18 / 38/37/22/18.

assert_contains "audio → 140"          "save_settings=-f 140\""  "$CMD_SRC"
assert_contains "360p → 18"            "save_settings=-f 18\""    "$CMD_SRC"
assert_contains "480p → 59/22/18"      "59/22/18"                 "$CMD_SRC"
assert_contains "720p → 22/18"         "save_settings=-f 22/18\"" "$CMD_SRC"
assert_contains "1080p → 37/22/18"     "37/22/18"                 "$CMD_SRC"
assert_contains "1440p → 38/37/22/18"  "38/37/22/18"              "$CMD_SRC"
# Битые/несуществующие itag из протухшей таблицы должны отсутствовать.
assert_not_contains "нет битого itag-комбо 20/18"  "20/18"  "$CMD_SRC"
assert_not_contains "нет битого itag-комбо 24/22"  "24/22"  "$CMD_SRC"
assert_not_contains "нет битого itag-комбо 26/24"  "26/24"  "$CMD_SRC"
assert_not_contains "нет битого itag-комбо 28/26"  "28/26"  "$CMD_SRC"

# ══════════════════════════════════════════════════════════════
suite "CMD yt-dlp: субтитры (качество 91/92)"
# ══════════════════════════════════════════════════════════════

assert_contains "quality=91 → --sub-langs ru"  "--sub-langs ru"  "$CMD_SRC"
assert_contains "quality=92 → --sub-langs en"  "--sub-langs en"  "$CMD_SRC"
assert_contains "субтитры → --skip-download"   "--skip-download" "$CMD_SRC"

# ══════════════════════════════════════════════════════════════
suite "Task 10: CMD yt-dlp фиксы (анализ исходника)"
# ══════════════════════════════════════════════════════════════
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
DLP_CMD="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v22.cmd"
src="$(cat "$DLP_CMD")"

# URL через delayed expansion (!url!), не %url% — сохраняет ! и & в URL
assert_contains "main download использует !url!"  '"!url!"'  "$src"
assert_not_contains "нет %url% в get-title"  '--get-title "%url%"'  "$src"
# Бинарь yt-dlp в кавычках (пути с пробелами)
assert_contains "yt-dlp в кавычках"  '"!dlp!"'  "$src"
# vot errorlevel сохранён ДО сброса NODE_TLS
votrc_ln=$(grep -nF 'set "vot_rc=!errorlevel!"' "$DLP_CMD" | head -1 | cut -d: -f1)
nrst_ln=$(grep -nF 'set "NODE_TLS_REJECT_UNAUTHORIZED="' "$DLP_CMD" | head -1 | cut -d: -f1)
order="bad"; [ -n "$votrc_ln" ] && [ -n "$nrst_ln" ] && [ "$votrc_ln" -lt "$nrst_ln" ] && order="ok"
assert_eq "vot_rc сохранён ДО сброса NODE_TLS"  "ok"  "$order"
# merge: проверка ff_rc + удаление битого
assert_contains "merge: ff_rc проверяется"  'set "ff_rc=!errorlevel!"'  "$src"
assert_contains "merge: битый выход удаляется"  'del /q "!output_file!"'  "$src"
# Выходная папка от папки скрипта
# %~dp0 снимается ДО setlocal EnableDelayedExpansion: под ним путь скрипта с «!»
# (C:\...\bang!dir\) терял эти символы, и бинарники рядом со скриптом молча
# игнорировались. Дальше по файлу используется !SCRIPT_DIR!.
assert_contains "путь скрипта снят до setlocal"  'set "SCRIPT_DIR=%~dp0"'  "$src"
assert_contains "folder от !SCRIPT_DIR!"  'set "folder=!SCRIPT_DIR!_video_"'  "$src"
_dp0_after=$(awk '/^setlocal EnableDelayedExpansion/{f=1; next} f && /%~dp0/{print NR": "$0}' "$DLP_CMD")
assert_empty "после setlocal %~dp0 не используется" "$_dp0_after"
# Убран безусловный --no-check-certificate (паритет с SH)
assert_not_contains "нет --no-check-certificate"  "--no-check-certificate"  "$src"

summary
