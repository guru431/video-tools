#!/bin/bash
# ============================================================
# test_11_cmd_smoke.sh — End-to-end smoke-тест FFmpeg_Converter_script.cmd
# Полный прогон script.cmd (dry_run=yes) на временной папке с фейковым
# sample.mp4 и мок-ffmpeg.exe. Ловит фатальные parse errors CMD
# (":: внутри блоков", label внутри for /r), из-за которых скрипт
# умирал с ". was unexpected at this time." до обработки первого файла.
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"

source "$TESTS_DIR/lib/framework.sh"

# Проверяем доступность cmd (Git Bash на Windows)
if ! cmd //c "exit 0" &>/dev/null; then
    suite "CMD smoke-тест"
    skip_required "Все CMD smoke-тесты" "cmd.exe не доступен"
    summary
    exit 0
fi

# ══════════════════════════════════════════════════════════════
suite "CMD: end-to-end smoke (script.cmd, dry_run)"
# ══════════════════════════════════════════════════════════════

TMP_DIR=$(mktemp -d /tmp/test_cmd_smoke_XXXXXX)
mkdir -p "$TMP_DIR/src" "$TMP_DIR/dst" "$TMP_DIR/bin"
printf 'fake video data' > "$TMP_DIR/src/sample.mp4"
# Файл с литеральным % в имени — регресс-кейс: call :process_file "%%~fa"
# повторно прогонял аргумент через %-expansion и съедал знак процента.
printf 'fake video data' > "$TMP_DIR/src/50% off.mp4"

# ── Мок ffmpeg.exe / ffprobe.exe ──
# ВАЖНО: мок обязан быть exe, а не .bat — script.cmd вызывает "!ffmpeg!"
# без call, а вызов батника без call в CMD обрывает вызывающий скрипт.
# Собираем крошечный exe через PowerShell Add-Type (.NET csc).
WIN_BIN_FOR_PS=$(cygpath -w "$TMP_DIR/bin")
powershell -NoProfile -Command "Add-Type -TypeDefinition 'public class M{public static int Main(string[] a){System.Console.Error.WriteLine(\"    title: Audio: not_a_stream\");System.Console.Error.WriteLine(\"  Duration: 00:00:10.00, start: 0.000000, bitrate: 1000 kb/s\");System.Console.Error.WriteLine(\"    Stream #0:1(und): Audio: aac (LC), 48000 Hz, stereo, fltp, 128 kb/s\");System.Console.Error.WriteLine(\"    Stream #0:2(eng): Audio: mp3, 48000 Hz, stereo, fltp, 128 kb/s\");System.Console.WriteLine(\"ffmpeg version 6.0-mock\");return 0;}}' -OutputAssembly '$WIN_BIN_FOR_PS\\ffmpeg.exe' -OutputType ConsoleApplication" >/dev/null 2>&1
if [ ! -f "$TMP_DIR/bin/ffmpeg.exe" ]; then
    skip_required "Все CMD smoke-тесты" "не удалось собрать мок ffmpeg.exe (Add-Type)"
    rm -rf "$TMP_DIR"
    summary
    exit 0
fi
cp "$TMP_DIR/bin/ffmpeg.exe" "$TMP_DIR/bin/ffprobe.exe"

WIN_SRC=$(cygpath -w "$TMP_DIR/src")
WIN_DST=$(cygpath -w "$TMP_DIR/dst")
WIN_BIN=$(cygpath -w "$TMP_DIR/bin")
WIN_FFMPEG=$(cygpath -w "$TMP_DIR/bin/ffmpeg.exe")
WIN_SCRIPT=$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd")

# ── Обёртка: все переменные окружения, которые ждёт script.cmd ──
# (список из блока дефолтов FFmpeg_Converter_run_v22.cmd). $1 — доп. set-строки
# для конкретного режима (создаются ПОСЛЕ дефолтов → переопределяют их).
TMP_CMD="$TMP_DIR/run_smoke.cmd"
build_and_run() {
    local extra="$1"
    cat > "$TMP_CMD" << CMDEOF
@echo off
chcp 65001 >nul 2>&1
set "PATH=$WIN_BIN;%PATH%"
set "ffmpeg=$WIN_FFMPEG"
set "folder_sources=$WIN_SRC"
set "folder_destination=$WIN_DST"
set "audio_only=no"
set "merge_files=no"
set "create_frame=no"
set "copy_codecs=no"
set "extract_audio_copy=no"
set "overwrite_existing=no"
set "audio_codec=:+:aac"
set "audio_number_channels=:+:2"
set "audio_bitrate=:+:128"
set "audio_sampling_rate=:+:48000"
set "audio_normalize=:-:loudnorm"
set "video_codec=:+:libx264"
set "video_resolution=:+:1280x720"
set "video_bitrate=:-:3000"
set "video_number_frames=:+:30"
set "video_rotation=:-:2"
set "video_subtitles=:-:burn"
set "video_quality=:-:23"
set "keep_aspect_ratio=:+:yes"
set "output_container=:+:mp4"
set "multithreads=:+:4"
set "parallel_files=:-:2"
set "hw_accel=:-:intel"
set "gpu_preset=:-:p5"
set "gpu_tune=:-:hq"
set "gpu_rc=:-:vbr"
set "playback_speed=:-:1.0"
set "start_coding=:-:01-00-00"
set "length_coding=:-:00-05-00"
set "split_by_silence=no"
set "silence_duration=2.0"
set "silence_threshold=-30dB"
set "save_old_extension=no"
set "format_files_in=3gp,avi,flv,mp4,mpg,mpeg,wmv,mov,asf,mkv,m4v,webm,mts,vob,m4b,mp3,wma,ogg,m4a,aac"
set "subtitles_style=FontName=Arial,FontSize=24,PrimaryColour=&HFFFFFF&"
set "dry_run=yes"
set "enable_log=no"
set "log_file=ffmpeg_convert.log"
$extra
call "$WIN_SCRIPT"
exit /b %ERRORLEVEL%
CMDEOF
    sed -i 's/$/\r/' "$TMP_CMD"
    local wc; wc=$(cygpath -w "$TMP_CMD")
    SMOKE_OUT=$(cmd //c "$wc" < /dev/null 2>&1)
    SMOKE_RC=$?
}

# ── Базовый режим (кодирование, dry_run) ──
build_and_run ""
output="$SMOKE_OUT"; exit_code="$SMOKE_RC"
assert_not_contains "нет parse error 'was unexpected at this time'" "was unexpected at this time" "$output"
assert_eq "exit code 0" "0" "$exit_code"
assert_contains "вывод содержит DRY-RUN (файл дошёл до обработки)" "DRY-RUN" "$output"
assert_contains "DRY-RUN команда содержит входной sample.mp4" "sample.mp4" "$output"
assert_contains "DRY-RUN сохраняет литеральный % в имени файла" "50% off.mp4" "$output"
assert_not_contains "имя с % не искажено (нет '50 off.mp4')" "50 off.mp4" "$output"
assert_contains "DRY-RUN команда содержит -c:v libx264" "-c:v libx264" "$output"
assert_contains "keep_aspect: CPU scale+pad с force_divisible_by=2" "scale=trunc(min(1280\,720*dar)/2)*2:trunc(min(720\,1280/dar)/2)*2,setsar=1,pad=1280:720" "$output"
assert_contains "включён AAC" "-c:a aac" "$output"
assert_contains "аудиобитрейт" "-b:a 128k" "$output"
assert_contains "частота кадров" "-r 30" "$output"
build_and_run 'set "keep_aspect_ratio=:-:yes"
set "audio_bitrate=:-:128"
set "video_quality=:+:23"'
assert_contains "без сохранения пропорций" "scale=1280:720" "$SMOKE_OUT"
assert_not_contains "битрейт выключен" "-b:a 128k" "$SMOKE_OUT"
assert_contains "качество" "-crf 23" "$SMOKE_OUT"
build_and_run 'set "copy_codecs=yes"
set "audio_normalize=:+:loudnorm"'
assert_contains "копирование потоков" "-c copy" "$SMOKE_OUT"
for opt in -vf -af -ss; do assert_not_contains "copy без $opt" " $opt " "$SMOKE_OUT"; done
build_and_run 'set "start_coding=:+:01-00-00"'
assert_contains "ненулевое начало" "-ss 3600" "$SMOKE_OUT"

assert_contains "итоговая сводка напечатана" "Опубликовано результатов:" "$output"

# D7. dry_run только печатает команды: корень destination создавался до и вне
# проверки dry_run, и холостой прогон оставлял каталог назначения на диске.
build_and_run "set \"folder_destination=$WIN_DST\\not-yet\""
assert_eq "dry_run без каталога назначения: exit code 0" "0" "$SMOKE_RC"
assert_contains "dry_run без каталога назначения: команда напечатана" "DRY-RUN" "$SMOKE_OUT"
if [ -e "$TMP_DIR/dst/not-yet" ]; then
    fail "dry_run не создал корень destination" "нет dst/not-yet" "создан"
else
    pass "dry_run не создал корень destination"
fi

# ══════════════════════════════════════════════════════════════
suite "CMD: спецрежимы (dry_run) — parse-безопасность F5/F6/F7/F8"
# ══════════════════════════════════════════════════════════════

# F5+F6: create_frame — dry-run печатает команду, не создаёт кадры
build_and_run 'set "create_frame=yes"'
assert_not_contains "create_frame: нет parse error" "was unexpected at this time" "$SMOKE_OUT"
assert_contains "create_frame dry-run: метка DRY-RUN" "DRY-RUN" "$SMOKE_OUT"
assert_contains "create_frame dry-run: -r 1/1" "-r 1/1" "$SMOKE_OUT"

# F5: merge_files — dry-run печатает concat-команду.
# «Нет файлов» здесь принималось за норму и списывалось на 8.3-пути temp, а на деле
# однострочник выбора имени цели передавал PowerShell литеральный "^|" и падал
# всегда: CMD-merge не работал ни на одном наборе файлов. Порядок склейки на трёх
# платформах сверяет test_18 (F10).
build_and_run 'set "merge_files=yes"'
assert_not_contains "merge: нет parse error" "was unexpected at this time" "$SMOKE_OUT"
assert_contains "merge dry-run: напечатана concat-команда" "-f concat" "$SMOKE_OUT"
assert_not_contains "merge dry-run: входы найдены" "Нет файлов для объединения" "$SMOKE_OUT"

# F5: extract_audio_copy — dry-run печатает извлечение
build_and_run 'set "extract_audio_copy=yes"'
assert_not_contains "extract: нет parse error" "was unexpected at this time" "$SMOKE_OUT"
assert_contains "extract dry-run: метка DRY-RUN" "DRY-RUN" "$SMOKE_OUT"
assert_contains "extract dry-run: -c:a copy" "-c:a copy" "$SMOKE_OUT"
# Расширение — по кодеку из строки Audio. PATH здесь унаследован от Git Bash, где
# первым стоит MSYS find (так же у пользователя с «Unix tools» Git в PATH): голый
# `find "Audio:"` искал ФАЙЛ с таким именем, строка терялась, и выход шёл в .mka.
assert_contains "extract dry-run: первая Audio-дорожка aac → .m4a, метаданные пропущены" "sample.m4a" "$SMOKE_OUT"

# F7: overwrite_existing=yes — блок удаления парсится, обработка доходит
build_and_run 'set "overwrite_existing=yes"'
assert_not_contains "overwrite: нет parse error" "was unexpected at this time" "$SMOKE_OUT"
assert_contains "overwrite: обработка дошла до DRY-RUN" "DRY-RUN" "$SMOKE_OUT"

# F8: webm + libx264 — предпусковая валидация отклоняет комбинацию
build_and_run 'set "output_container=:+:webm"'
assert_not_contains "webm-валидация: нет parse error" "was unexpected at this time" "$SMOKE_OUT"
assert_contains "webm+libx264: сообщение о несовместимости" "WebM не поддерживает" "$SMOKE_OUT"

# ══════════════════════════════════════════════════════════════
suite "CMD: [audio] normalize — неизвестное значение не молчит"
# ══════════════════════════════════════════════════════════════
# Значение вне loudnorm/dynaudnorm раньше молча не делало ничего (как и в SH/PS1).
build_and_run 'set "audio_normalize=:+:loudness"'
assert_not_contains "normalize = loudness: нет parse error" "was unexpected at this time" "$SMOKE_OUT"
assert_contains "normalize = loudness: предупреждение (текст как в SH/PS1)" \
    "[ПРЕДУПРЕЖДЕНИЕ] Неизвестное значение [audio] normalize = 'loudness' (ожидается loudnorm или dynaudnorm). Нормализация звука не применяется." "$SMOKE_OUT"
assert_not_contains "normalize = loudness: фильтра нет" "loudnorm=I=" "$SMOKE_OUT"
build_and_run 'set "audio_normalize=:+:dynaudnorm"'
assert_not_contains "normalize = dynaudnorm: без предупреждения" "[audio] normalize" "$SMOKE_OUT"
assert_contains "normalize = dynaudnorm: фильтр в команде" "dynaudnorm" "$SMOKE_OUT"
# Регистр не важен — как в SH/PS1.
build_and_run 'set "audio_normalize=:+:LoudNorm"'
assert_not_contains "normalize = LoudNorm: без предупреждения" "[audio] normalize" "$SMOKE_OUT"
assert_contains "normalize = LoudNorm: фильтр в команде" "loudnorm=I=" "$SMOKE_OUT"

# ══════════════════════════════════════════════════════════════
suite "CMD: '!' в пути ffmpeg не теряется"
# ══════════════════════════════════════════════════════════════
# run_v22 находит ffmpeg.exe рядом со скриптом, и каталог скрипта может содержать
# '!'. script.cmd подставлял "%ffmpeg%" под EnableDelayedExpansion — '!' пропадали,
# и ffmpeg «не найден» при лежащем рядом exe.
BANG_BIN="$TMP_DIR/bin"'!'"x"
mkdir -p "$BANG_BIN"; cp "$TMP_DIR/bin/ffmpeg.exe" "$BANG_BIN/"
WIN_BANG_FFMPEG=$(cygpath -w "$BANG_BIN/ffmpeg.exe")
build_and_run "set \"ffmpeg=$WIN_BANG_FFMPEG\""
assert_eq "ffmpeg из каталога с '!': exit code 0" "0" "$SMOKE_RC"
assert_contains "DRY-RUN зовёт ffmpeg по пути с '!'" "\"$WIN_BANG_FFMPEG\" -hide_banner" "$SMOKE_OUT"

# ══════════════════════════════════════════════════════════════
suite "CMD: '!' в пути [folders] — явный отказ"
# ══════════════════════════════════════════════════════════════
# Пути [folders] подставляются в script.cmd как %folder_*% под EnableDelayedExpansion,
# и '!' пропадали молча: источник «не найден» по чужому пути, выходы уезжали мимо
# destination. Это санкционированное ограничение CMD, но оно называется явно.
BANG_SRC="$TMP_DIR/src"'!'"x"; BANG_DST="$TMP_DIR/dst"'!'"y"
mkdir -p "$BANG_SRC"; printf 'fake video data' > "$BANG_SRC/sample.mp4"
WIN_BANG_SRC=$(cygpath -w "$BANG_SRC"); WIN_BANG_DST=$(cygpath -w "$BANG_DST")
build_and_run "set \"folder_sources=$WIN_BANG_SRC\""
assert_eq "source с '!': exit code 1" "1" "$SMOKE_RC"
assert_contains "source с '!': отказ назван" "не поддерживается CMD-версией" "$SMOKE_OUT"
assert_contains "source с '!': путь напечатан целиком" "$WIN_BANG_SRC" "$SMOKE_OUT"
assert_not_contains "source с '!': кодирование не начиналось" "DRY-RUN" "$SMOKE_OUT"
build_and_run "set \"folder_destination=$WIN_BANG_DST\""
assert_eq "destination с '!': exit code 1" "1" "$SMOKE_RC"
assert_contains "destination с '!': путь напечатан целиком" "$WIN_BANG_DST" "$SMOKE_OUT"
if [ ! -e "$BANG_DST" ]; then pass "destination с '!': каталог не создан"; else fail "destination с '!': каталог не создан" "нет $BANG_DST" "создан"; fi

rm -rf "$TMP_DIR"

summary
