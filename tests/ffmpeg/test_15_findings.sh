#!/bin/bash
# Тест дот-сорсит настоящий production-скрипт: переменные, которые здесь только
# присваиваются, читает он (SC2034).
# Путь к дот-сорсимому скрипту вычисляется в рантайме — следовать за `source`
# статический анализатор не может по определению (SC1090).
# shellcheck disable=SC1090,SC2034
# ============================================================
# test_15_findings.sh — Фиксы аудита F5/F6/F7/F8 (уровень SH):
#   F5 — dry_run НЕ исполняет спецрежимы (extract/frame/merge), только печатает команды;
#   F6 — извлечение кадров пишет маркер завершения, провал удаляет каталог (повтор возможен);
#   F7 — overwrite_existing=yes перекодирует готовый файл, иначе пропускает;
#   F8 — предпусковая проверка совместимости webm + кодек субтитров meta по контейнеру;
#   D2 — overwrite_existing=yes убирает выходы прошлого прогона по manifest после успеха
#        всех частей, при провале не трогает (SH/PS1/CMD); неудаляемый битый выход в CMD
#        перекодируется, а не засчитывается в «пропущено»;
#   F10 — порядок merge один на трёх платформах (код символа пути с '/');
#   фрагмент start+length по тишине — конец у паузы около start+length (SH/PS1).
# Использует mock ffmpeg (touch выходов); фейковые входы — реальный ffmpeg не нужен.
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
SCRIPT="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.sh"
MOCKS_DIR="$TESTS_DIR/mocks"
source "$TESTS_DIR/lib/framework.sh"

WORK=$(mktemp -d /tmp/test_ff_find_XXXXXX)
IN="$WORK/in"; DST="$WORK/out"; FFMPEG_LOG="$WORK/mock.log"
MF_DST=$(manifest_fixture_dir "$DST")
W_MF_DST=""; if command -v cygpath >/dev/null 2>&1; then W_MF_DST=$(cygpath -w "$MF_DST"); fi
mkdir -p "$IN" "$DST"

# Значения читает ДОТ-СОРСНУТЫЙ production-скрипт, а не сам тест: связи между
# присваиванием здесь и чтением там shellcheck не видит и объявляет каждую
# переменную неиспользуемой. Директива стоит на функции, а не на файле, чтобы
# настоящая неиспользуемая переменная в остальном тесте по-прежнему ловилась.
# shellcheck disable=SC2034
default_vars() {
    folder_sources="$IN"; folder_destination="$DST"
    ffmpeg="$MOCKS_DIR/ffmpeg"
    audio_codec=":+:aac"; audio_number_channels=":+:2"; audio_bitrate=":+:128"
    audio_sampling_rate=":+:44100"; audio_normalize=":-:loudnorm"
    video_codec=":+:libx264"; video_resolution=":-:1280x720"; video_bitrate=":-:2000"
    video_number_frames=":-:25"; video_rotation=":-:2"; video_subtitles=":-:burn"
    video_quality=":+:23"; keep_aspect_ratio=":+:yes"; output_container=":+:mp4"
    multithreads=":+:4"; parallel_files=":-:2"
    hw_accel=":-:nvidia"; gpu_preset=":-:p5"; gpu_tune=":-:hq"; gpu_rc=":-:vbr"
    playback_speed=":-:1.0"; start_coding=":-:01-00-00"; length_coding=":-:00-05-00"
    split_by_silence="no"; silence_duration="2.0"; silence_threshold="-30dB"
    save_old_extension="no"; format_files_in="mp4,mkv,avi,webm"
    subtitles_style=""; dry_run="no"; enable_log="no"; log_file=""
    audio_only="no"; merge_files="no"; create_frame="no"
    copy_codecs="no"; extract_audio_copy="no"; overwrite_existing="no"
}

# Запускает script.sh, захватывает stdout+stderr в OUT_TEXT и код возврата в RC.
run_capture() {
    # Усечение вместо rm: для log_has пустой лог и отсутствующий равнозначны, а
    # rm — процесс на каждый из десятков прогонов файла.
    : > "$FFMPEG_LOG"
    # `exec < /dev/null` ВНУТРИ подоболочки, а не редирект на присваивании снаружи:
    # редирект у простой команды без имени сбрасывает $? в 0, и RC был всегда 0 —
    # любая проверка кода возврата проходила бы независимо от исхода скрипта.
    OUT_TEXT=$(
        exec < /dev/null
        export PATH="$MOCKS_DIR:$PATH"
        export MOCK_FFMPEG_ENCODERS=""
        export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
        default_vars
        for ov in "$@"; do eval "$ov"; done
        source "$SCRIPT" 2>&1
    )
    RC=$?
}
log_has() { [ -f "$FFMPEG_LOG" ] && grep -qF -- "$1" "$FFMPEG_LOG"; }

# ══════════════════════════════════════════════════════════════
suite "F5: dry_run не исполняет спецрежимы ffmpeg"
# ══════════════════════════════════════════════════════════════

# --- extract_audio_copy ---
touch "$IN/a.mp4"
run_capture 'extract_audio_copy="yes"' 'dry_run="yes"'
assert_contains "extract dry-run: метка [DRY-RUN]" "[DRY-RUN]" "$OUT_TEXT"
if log_has "-vn -c:a copy"; then fail "extract dry-run: реальное извлечение пропущено" "нет -vn -c:a copy" "найдено в логе"; else pass "extract dry-run: реальное извлечение пропущено"; fi
if [ ! -f "$DST/a.m4a" ]; then pass "extract dry-run: аудиофайл не создан"; else fail "extract dry-run: аудиофайл не создан" "нет a.m4a" "создан"; fi
rm -f "$IN/a.mp4" "$DST/a.m4a"

# --- create_frame ---
touch "$IN/b.mp4"
run_capture 'create_frame="yes"' 'dry_run="yes"'
assert_contains "frame dry-run: метка [DRY-RUN]" "[DRY-RUN]" "$OUT_TEXT"
if log_has "fps=1/1"; then fail "frame dry-run: ffmpeg не запущен" "нет fps=1/1" "найдено в логе"; else pass "frame dry-run: ffmpeg не запущен"; fi
if [ ! -d "$DST/b" ]; then pass "frame dry-run: каталог кадров не создан"; else fail "frame dry-run: каталог не создан" "нет каталога" "создан"; fi
rm -f "$IN/b.mp4"; rm -rf "$DST/b"

# --- merge_files ---
touch "$IN/m1.mp4" "$IN/m2.mp4"
run_capture 'merge_files="yes"' 'dry_run="yes"'
assert_contains "merge dry-run: метка [DRY-RUN]" "[DRY-RUN]" "$OUT_TEXT"
if log_has "-f concat"; then fail "merge dry-run: concat не запущен" "нет -f concat" "найдено в логе"; else pass "merge dry-run: concat не запущен"; fi
if [ ! -f "$DST/m1.mp4" ]; then pass "merge dry-run: объединённый файл не создан"; else fail "merge dry-run: файл не создан" "нет m1.mp4" "создан"; fi
rm -f "$IN/m1.mp4" "$IN/m2.mp4" "$DST/m1.mp4"

# ══════════════════════════════════════════════════════════════
suite "F25: потолок битрейта берётся из видеопотока, а не из контейнера"
# ══════════════════════════════════════════════════════════════
# Суть: мок отдаёт контейнер 2000 kb/s при видеопотоке 1808 kb/s (разница — аудио
# 192k + overhead). Настройка обещает «не повышать исходный видеобитрейт», но
# сравнивала с 2000 и потому поднимала видео с 1808 до 1900.
touch "$IN/br.mp4"
rm -f "$DST/br.mp4"; run_capture 'video_bitrate=":+:1900"' 'video_quality=":-:23"'
if log_has "-b:v 1808k"; then pass "запрошено 1900 > видео 1808 → ограничено 1808k"; else fail "потолок = битрейт видеопотока" "-b:v 1808k" "$(grep -o '\-b:v [0-9]*k' "$FFMPEG_LOG" | head -1)"; fi
if log_has "-b:v 1900k"; then fail "битрейт видео не повышен до запрошенного" "нет -b:v 1900k" "видео поднято 1808 → 1900"; else pass "битрейт видео не повышен до запрошенного"; fi

# Запрос ниже исходного — берётся запрошенный, потолок не мешает.
rm -f "$DST/br.mp4"; run_capture 'video_bitrate=":+:1000"' 'video_quality=":-:23"'
if log_has "-b:v 1000k"; then pass "запрошено 1000 < видео 1808 → используется 1000k"; else fail "запрос ниже исходного" "-b:v 1000k" "$(grep -o '\-b:v [0-9]*k' "$FFMPEG_LOG" | head -1)"; fi

# Контейнер без per-stream битрейта (MKV/WebM): честный fallback + явный WARN,
# а не молчаливая выдача битрейта контейнера за битрейт видео.
OLD_VB="${MOCK_FFMPEG_VIDEO_BITRATE-}"
export MOCK_FFMPEG_VIDEO_BITRATE=""
rm -f "$DST/br.mp4"; run_capture 'video_bitrate=":+:1900"' 'video_quality=":-:23"'
if log_has "-b:v 1900k"; then pass "fallback: контейнер 2000 > запрос 1900 → 1900k"; else fail "fallback на контейнер" "-b:v 1900k" "$(grep -o '\-b:v [0-9]*k' "$FFMPEG_LOG" | head -1)"; fi
assert_contains "fallback: предупреждение о битрейте контейнера" "битрейт видеопотока не сообщён" "$OUT_TEXT"
unset MOCK_FFMPEG_VIDEO_BITRATE
rm -f "$IN/br.mp4" "$DST/br.mp4"

# ══════════════════════════════════════════════════════════════
suite "F23: merge не зависает на существующем выходе и не оставляет partial"
# ══════════════════════════════════════════════════════════════
# Суть находки: concat шёл БЕЗ -y прямо поверх цели. Существующий выход → ffmpeg
# спрашивает «File exists. Overwrite? [y/N]» и ждёт stdin, которого в batch/GUI нет.
# Упавший мерж оставлял partial под именем цели, и следующий запуск считал его готовым.
MW=$(mktemp -d /tmp/test_ff_merge_XXXXXX)
mkdir -p "$MW/bin"
HANG_LOG="$MW/hang.log"

# Мок воспроизводит поведение настоящего ffmpeg: пишем в существующий файл без -y —
# значит, повисли бы на запросе. Вместо реального зависания фиксируем факт в лог,
# чтобы тест оставался быстрым и детерминированным.
cat > "$MW/bin/ffmpeg" <<'MEOF'
#!/bin/bash
case "$*" in *"-f null"*) exit 0 ;; esac   # валидация выхода — всегда успех
has_y=no; has_nostdin=no
for a in "$@"; do
    [ "$a" = "-y" ] && has_y=yes
    [ "$a" = "-nostdin" ] && has_nostdin=yes
done
for out in "$@"; do :; done               # выход — последний аргумент
if [ -e "$out" ] && [ "$has_y" = "no" ]; then
    echo "WOULD_HANG:$out (нет -y, nostdin=$has_nostdin)" >> "$MOCK_HANG_LOG"
    exit 1
fi
if [ "${MOCK_MERGE_FAIL:-0}" = "1" ]; then printf 'partial' > "$out"; exit 1; fi
if [ "${MOCK_MERGE_FAIL:-0}" = "2" ]; then echo "Impossible to open second input" >&2; printf partial > "$out"; exit 0; fi
printf 'merged' > "$out"
exit 0
MEOF
chmod +x "$MW/bin/ffmpeg"
export MOCK_HANG_LOG="$HANG_LOG"

# Обёртка прокидывает "$@" дальше; часть вызовов идёт без аргументов, и это
# нормально — SC2120 здесь не о дефекте.
# shellcheck disable=SC2120
merge_run() {
    rm -f "$HANG_LOG"
    run_capture 'merge_files="yes"' 'overwrite_existing="yes"' "ffmpeg=\"$MW/bin/ffmpeg\"" "$@"
}

touch "$IN/z1.mp4" "$IN/z2.mp4"
# Цель уже существует — ровно тот случай, где старый код вставал намертво.
printf 'старое содержимое' > "$DST/z1.mp4"
export MOCK_MERGE_FAIL=0
merge_run
if [ -s "$HANG_LOG" ]; then
    fail "merge поверх существующего файла не зависает" "нет запроса Overwrite" "$(cat "$HANG_LOG")"
else
    pass "merge поверх существующего файла не зависает"
fi
assert_eq "merge: цель заменена результатом" "merged" "$(cat "$DST/z1.mp4" 2>/dev/null)"
if ls "$DST"/.*.partial >/dev/null 2>&1; then fail "merge успех: partial убран" "нет .partial" "остался"; else pass "merge успех: partial убран"; fi

# Провал мержа: цель обязана остаться прежней, partial — исчезнуть.
printf 'старое содержимое' > "$DST/z1.mp4"
export MOCK_MERGE_FAIL=1
merge_run
assert_eq "merge провал: цель НЕ затёрта partial'ом" "старое содержимое" "$(cat "$DST/z1.mp4" 2>/dev/null)"
if ls "$DST"/.*.partial >/dev/null 2>&1; then fail "merge провал: partial удалён" "нет .partial" "остался: $(ls "$DST"/.*.partial)"; else pass "merge провал: partial удалён"; fi
assert_contains "merge провал: залогирован FAIL" "FAIL" "$OUT_TEXT"
export MOCK_MERGE_FAIL=2
merge_run
assert_eq "merge: ошибка чтения при коде 0 сохраняет старый результат" "старое содержимое" "$(<"$DST/z1.mp4")"
assert_contains "merge: ошибка чтения отражена в отчёте" "FAIL" "$OUT_TEXT"
export MOCK_MERGE_FAIL=0
unset MOCK_HANG_LOG
rm -f "$IN/z1.mp4" "$IN/z2.mp4" "$DST/z1.mp4"; rm -rf "$MW"

# Паритет PS1/CMD (source-scan): тот же транзакционный контракт мержа, что проверен
# поведенчески для SH выше. Поведенческий прогон SH — это source "$SCRIPT"; для PS1/CMD
# он потребовал бы полного запуска worker'а, поэтому здесь фиксируем, что все четыре
# элемента контракта присутствуют и не разойдутся между платформами.
PS1_MERGE="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1"
CMD_MERGE="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd"
ps1_m="$(cat "$PS1_MERGE")"; cmd_m="$(cat "$CMD_MERGE")"
# 1) concat идёт с -nostdin -y (не висит на «Overwrite? [y/N]»).
assert_contains "PS1 merge: -nostdin -y при concat" '-hide_banner -nostdin -loglevel error -strict -2 -f concat -safe 0' "$ps1_m"
assert_contains "CMD merge: -nostdin -y при concat" '-hide_banner -nostdin -loglevel error -strict -2 -f concat -safe 0' "$cmd_m"
# 2) мерж в соседний temp (.ffconv-partial-), а не сразу поверх цели.
assert_contains "PS1 merge: temp через Get-PartialPath" 'Get-PartialPath $mergeTarget' "$ps1_m"
assert_contains "CMD merge: temp .ffconv-partial-"      '.ffconv-partial-!fname!'       "$cmd_m"
# 3) валидация -f null - до подмены цели.
assert_contains "PS1 merge: валидация -f null - перед move" '-v error -i $mergeTmp -f null -' "$ps1_m"
assert_contains "CMD merge: валидация -f null - перед move" '-v error -i "!_merge_tmp!" -f null -' "$cmd_m"
# 4) atomic move поверх цели.
assert_contains "PS1 merge: Move-Item поверх цели"  'Move-Item -LiteralPath $mergeTmp -Destination $mergeTarget -Force' "$ps1_m"
assert_contains "CMD merge: move /y поверх цели"    'move /y "!_merge_tmp!" "!_merge_target!"' "$cmd_m"

# ══════════════════════════════════════════════════════════════
suite "F6: извлечение кадров — маркер завершения и retry-безопасность"
# ══════════════════════════════════════════════════════════════

touch "$IN/c.mp4"
run_capture 'create_frame="yes"'
if [ -f "$DST/c/.frames_complete" ]; then pass "frame успех: маркер .frames_complete создан"; else fail "frame успех: маркер создан" "есть" "нет"; fi
if log_has "fps=1/1"; then pass "frame успех: ffmpeg извлёк кадры"; else fail "frame успех: ffmpeg вызван" "вызван" "нет"; fi
# повтор — пропуск по маркеру (ffmpeg не вызывается снова)
run_capture 'create_frame="yes"'
if log_has "fps=1/1"; then fail "frame повтор: пропущен по маркеру" "ffmpeg не вызван" "вызван снова"; else pass "frame повтор: пропущен по маркеру"; fi
printf keep > "$DST/c/note.txt"
printf keep > "$DST/c/c_00042.png"
printf keep > "$DST/c/c_000001.png"
printf stale > "$DST/c/c_00002.png"
printf '2 1\n' > "$DST/c/.frames_complete"
rm -f "$DST/c/c_00001.png"
run_capture 'create_frame="yes"'
assert_file_exists "пустой комплект восстанавливается" "$DST/c/c_00001.png"
assert_eq "чужие файлы на месте" keep "$(<"$DST/c/note.txt")"
assert_eq "PNG за пределами прежнего комплекта сохранён" keep "$(cat "$DST/c/c_00042.png" 2>/dev/null)"
assert_eq "нестандартная нумерация сохранена" keep "$(cat "$DST/c/c_000001.png" 2>/dev/null)"
if [ ! -e "$DST/c/c_00002.png" ]; then pass "устаревший кадр удалён"; else fail "устаревший кадр удалён" "нет" "остался"; fi
printf '2 1\n' > "$DST/c/.frames_complete"
run_capture 'create_frame="yes"'
assert_contains "потеря одного кадра обнаружена" "Неполный набор" "$OUT_TEXT"
rm -f "$IN/c.mp4"; rm -rf "$DST/c"

# провал ffmpeg — частичный каталог удаляется, маркера нет (повтор возможен)
touch "$IN/d.mp4"
run_capture 'create_frame="yes"' 'export MOCK_FFMPEG_FAIL=1'
if [ ! -d "$DST/d" ]; then pass "frame провал: частичный каталог удалён"; else fail "frame провал: каталог удалён" "нет каталога" "остался"; fi
if [ ! -f "$DST/d/.frames_complete" ]; then pass "frame провал: маркера нет"; else fail "frame провал: маркера нет" "нет" "есть"; fi
rm -f "$IN/d.mp4"; rm -rf "$DST/d"

# ══════════════════════════════════════════════════════════════
suite "F7: overwrite_existing перекодирует готовый файл"
# ══════════════════════════════════════════════════════════════

touch "$IN/e.mp4"
: > "$DST/e.mp4"   # готовый валидный выход (mock -f null → exit 0)
run_capture 'overwrite_existing="no"'
if log_has "-c:v libx264"; then fail "skip: готовый валидный файл пропущен" "нет перекодирования" "encode запущен"; else pass "skip: готовый валидный файл пропущен"; fi
run_capture 'overwrite_existing="yes"'
if log_has "-c:v libx264"; then pass "overwrite: файл перекодирован заново"; else fail "overwrite: перекодирование" "encode запущен" "пропущен"; fi
rm -f "$IN/e.mp4" "$DST/e.mp4"

# ══════════════════════════════════════════════════════════════
suite "F8: совместимость контейнера webm и кодек субтитров meta"
# ══════════════════════════════════════════════════════════════

touch "$IN/f.mp4"
run_capture 'output_container=":+:webm"'   # дефолтные libx264 + aac — несовместимы
assert_contains "webm+libx264: сообщение о видеокодеке" "WebM не поддерживает видеокодек" "$OUT_TEXT"
# Прерывание ДО пакета: итоговая сводка не печатается (exit до цикла файлов).
assert_not_contains "webm+libx264: пакет прерван до сводки" "Опубликовано результатов:" "$OUT_TEXT"
if log_has "-c:v libx264"; then fail "webm abort: перекодирование не запущено" "нет encode" "запущено"; else pass "webm abort: перекодирование не запущено"; fi

run_capture 'output_container=":+:webm"' 'video_codec=":+:libvpx-vp9"' 'audio_codec=":+:libopus"'
assert_contains "webm+vp9+opus: валидная комбинация доходит до сводки" "Опубликовано результатов:" "$OUT_TEXT"

# F24: отключённый аудиокодек (статус '-') не передаётся в ffmpeg как -c:a вовсе,
# поэтому отклонять его как «несовместимый с WebM» не за что — контейнер сам
# выберет дефолт. Проверка смотрела на значение из конфига, игнорируя статус.
run_capture 'output_container=":+:webm"' 'video_codec=":+:libvpx-vp9"' 'audio_codec=":-:aac"'
assert_not_contains "webm + отключённый aac: НЕ отклонён" "WebM не поддерживает аудиокодек" "$OUT_TEXT"
assert_contains     "webm + отключённый aac: доходит до сводки" "Опубликовано результатов:" "$OUT_TEXT"
if log_has "-c:a aac"; then fail "webm + отключённый aac: -c:a не передан" "нет -c:a aac" "передан в ffmpeg"; else pass "webm + отключённый aac: -c:a не передан"; fi
# Включённый несовместимый кодек по-прежнему обязан отклоняться.
run_capture 'output_container=":+:webm"' 'video_codec=":+:libvpx-vp9"' 'audio_codec=":+:aac"'
assert_contains "webm + включённый aac: отклонён" "WebM не поддерживает аудиокодек" "$OUT_TEXT"
rm -f "$IN/f.mp4" "$DST/f.webm"

# F24 (паритет PS1/CMD): source-scan — проверка обязана смотреть на сформированный
# аргумент, а не на *_codec_value. В CMD дополнительно нужен guard `if defined`:
# `!undefined:-c:a =!` раскрывается в литерал `-c:a =`, а не в пустую строку.
PS1_SRC="$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")"
CMD_SRC="$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd")"
assert_contains     "PS1: webm-проверка использует set_audio_codec"  '$_effAudioCodec = $set_audio_codec' "$PS1_SRC"
assert_not_contains "PS1: не проверяет audio_codec_value напрямую"   'if ($audio_codec_value -and $audio_codec_value.ToLower() -notmatch' "$PS1_SRC"
assert_contains     "PS1: video-набор заякорен с конца"              'libaom-av1)$'      "$PS1_SRC"
assert_contains     "CMD: webm-проверка использует set_audio_codec"  'set "_eff_ac=!set_audio_codec:-c:a =!"' "$CMD_SRC"
assert_contains     "CMD: guard 'if defined' перед подстановкой"     'if defined set_audio_codec set "_eff_ac='  "$CMD_SRC"
assert_not_contains "CMD: не сверяет audio_codec_value со списком"   'if /i "!audio_codec_value!"=="%%c" set "_ac_ok=1"' "$CMD_SRC"

# --- кодек субтитров meta по контейнеру ---
touch "$IN/g.mp4"; printf '1\n00:00:00,000 --> 00:00:01,000\nX\n' > "$IN/g.srt"
run_capture 'video_subtitles=":+:meta"' 'output_container=":+:mkv"'
if log_has "-c:s srt"; then pass "meta mkv → -c:s srt"; else fail "meta mkv → -c:s srt" "-c:s srt" "нет"; fi
run_capture 'video_subtitles=":+:meta"' 'output_container=":+:mp4"'
if log_has "-c:s mov_text"; then pass "meta mp4 → -c:s mov_text"; else fail "meta mp4 → -c:s mov_text" "-c:s mov_text" "нет"; fi
run_capture 'video_subtitles=":+:meta"' 'output_container=":+:webm"' 'video_codec=":+:libvpx-vp9"' 'audio_codec=":+:libopus"'
if log_has "-c:s webvtt"; then pass "meta webm → -c:s webvtt"; else fail "meta webm → -c:s webvtt" "-c:s webvtt" "нет"; fi
# Метка языка — на sidecar: -map 0 кладёт субтитры источника ПЕРВЫМИ, и s:s:0 метил
# встроенную дорожку, а добавленная оставалась без языка.
run_capture 'video_subtitles=":+:meta"' 'output_container=":+:mkv"' 'overwrite_existing="yes"'
if log_has "-metadata:s:s:0 language=rus"; then pass "meta, у источника нет субтитров → s:s:0"; else fail "meta, у источника нет субтитров → s:s:0" "-metadata:s:s:0 language=rus" "$(cat "$FFMPEG_LOG")"; fi
run_capture 'video_subtitles=":+:meta"' 'output_container=":+:mkv"' 'overwrite_existing="yes"' 'export MOCK_FFMPEG_SUBS=2'
if log_has "-metadata:s:s:2 language=rus"; then pass "meta, 2 встроенные дорожки → метка на третьей (sidecar)"; else fail "meta, 2 встроенные дорожки → s:s:2" "-metadata:s:s:2 language=rus" "$(cat "$FFMPEG_LOG")"; fi
rm -f "$IN/g.mp4" "$IN/g.srt" "$DST/g.mkv" "$DST/g.mp4" "$DST/g.webm"

# ══════════════════════════════════════════════════════════════
suite "F12: выход не может совпасть со входом (оригинал не удаляется)"
# ══════════════════════════════════════════════════════════════

# source == destination, тот же контейнер, без префикса → out_file == full_path.
# MOCK_FFMPEG_INVALID заставляет валидацию существующего выхода провалиться: без F12
# ветка «удаление битого файла» стёрла бы оригинал ещё до кодирования.
printf 'ORIGINAL-BYTES' > "$IN/same.mp4"
run_capture 'folder_destination="$IN"' 'output_container=":+:mp4"' 'overwrite_existing="yes"'
if [ -f "$IN/same.mp4" ]; then pass "in==out + overwrite=yes: оригинал не удалён"; else fail "in==out + overwrite=yes: оригинал не удалён" "файл на месте" "удалён"; fi
assert_contains "in==out + overwrite=yes: помечен как FAIL" "выход совпадает с входом" "$OUT_TEXT"

run_capture 'folder_destination="$IN"' 'output_container=":+:mp4"'
assert_contains "in==out: файл помечен как FAIL" "выход совпадает с входом" "$OUT_TEXT"
if log_has "-c:v libx264"; then fail "in==out: ffmpeg не запускается" "нет encode" "запущено"; else pass "in==out: ffmpeg не запускается"; fi
if [ -f "$IN/same.mp4" ]; then pass "in==out: оригинал не удалён"; else fail "in==out: оригинал не удалён" "файл на месте" "удалён"; fi
assert_eq "in==out: содержимое оригинала не тронуто" "ORIGINAL-BYTES" "$(cat "$IN/same.mp4" 2>/dev/null)"

# Смена контейнера снимает коллизию — та же папка, но другое расширение.
run_capture 'folder_destination="$IN"' 'output_container=":+:mkv"'
if log_has "-c:v libx264"; then pass "in!=out (другой контейнер): кодирование идёт"; else fail "in!=out (другой контейнер): кодирование идёт" "encode" "нет"; fi
rm -f "$IN/same.mp4" "$IN/same.mkv"

# ══════════════════════════════════════════════════════════════
suite "F15: невалидная playback_speed отвергается, а не вешает каскад"
# ══════════════════════════════════════════════════════════════
touch "$IN/spd.mp4"

# Каждый прогон под timeout: суть бага — бесконечный цикл, поэтому «не завис» это
# часть проверки. Без фикса run_capture здесь не возвращался бы никогда.
# GNU `timeout` есть не везде (на macOS его нет вовсе, brew ставит как `gtimeout`).
# Просто выкинуть его нельзя — тест ловит именно зависание. Поэтому фолбэк: сторож
# в фоне + kill -9, а код завершения приводим к 124, как у GNU timeout.
if command -v timeout >/dev/null 2>&1; then
    _timeout() { timeout "$@"; }
elif command -v gtimeout >/dev/null 2>&1; then
    _timeout() { gtimeout "$@"; }
else
    _timeout() {
        local secs="$1"; shift
        "$@" &
        local pid=$!
        ( sleep "$secs"; kill -9 "$pid" 2>/dev/null ) &
        local watchdog=$!
        wait "$pid"; local rc=$?
        kill "$watchdog" 2>/dev/null; wait "$watchdog" 2>/dev/null
        # >=128 = убит сигналом; для этого теста это и есть «завис и был снят».
        [ "$rc" -ge 128 ] && rc=124
        return "$rc"
    }
fi

run_speed() {
    local val="$1"
    OUT_TEXT=$(
        exec < /dev/null
        export PATH="$MOCKS_DIR:$PATH"; export MOCK_FFMPEG_ENCODERS=""; export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
        # set -a: скрипт запускается подпроцессом (иначе timeout не поймает зависание),
        # поэтому конфиг должен уехать в окружение.
        set -a; default_vars; playback_speed=":+:$val"; set +a
        _timeout 15 bash "$SCRIPT" 2>&1
    )
    RC=$?
}

for bad in 0 -1 -2.5 abc 0.0 150; do
    run_speed "$bad"
    if [ "$RC" -eq 124 ]; then
        fail "speed='$bad': не зависает" "завершение" "таймаут 15с (бесконечный цикл)"
    else
        pass "speed='$bad': не зависает"
    fi
    assert_contains "speed='$bad': явная ошибка диапазона" "playback_speed должен быть числом" "$OUT_TEXT"
done

# Валидные значения по-прежнему строят каскад.
run_speed "3.0"
assert_not_contains "speed='3.0': принято" "playback_speed должен быть числом" "$OUT_TEXT"
run_speed "0.25"
assert_not_contains "speed='0.25': принято" "playback_speed должен быть числом" "$OUT_TEXT"
rm -f "$IN/spd.mp4" "$DST/spd.mp4"

# ══════════════════════════════════════════════════════════════
suite "F16: split по тишине — границы монотонны, без зазоров и потери хвоста"
# ══════════════════════════════════════════════════════════════
# Файл 120с, шаг 30с → номинальные границы 0/30/60/90.
# Тишины: 28-32 (центр 30, сдвига нет), 55-59 (центр 57 → 60 уезжает назад),
# 94-98 (центр 96 → 90 уезжает вперёд). Итоговые границы: 0/30/57/96.
# Длительности как разности: 30, 27, 39, и последняя — до конца файла.
# Старый код считал длину от НОМИНАЛЬНОЙ следующей границы: part2 получал -t 30
# (перекрытие 3с с part3), part3 получал -t 27 и обрывался на 84с — 12 секунд
# исходника между 84 и 96 не попадали НИ В ОДНУ часть.
# Вход ровно 4 KB — этот же прогон проверяет учёт размера входа (бывший F29): при
# разбиении на N частей вход обязан засчитаться ОДИН раз, а не N раз (см. ниже).
dd if=/dev/zero of="$IN/split.mp4" bs=1024 count=4 2>/dev/null
OUT_TEXT=$(
    export PATH="$MOCKS_DIR:$PATH"; export MOCK_FFMPEG_ENCODERS=""; export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
    export MOCK_FFMPEG_DURATION="00:02:00.00"
    export MOCK_FFMPEG_SILENCE="28:32 55:59 94:98"
    rm -f "$FFMPEG_LOG"
    default_vars
    length_coding=":+:00-00-30"; split_by_silence="yes"
    source "$SCRIPT" 2>&1
) < /dev/null

# Берём только строки кодирования (в логе есть и вызовы -i для probe/silencedetect).
ENC_LINES=$(grep -F -- "-c:v libx264" "$FFMPEG_LOG" 2>/dev/null)

assert_contains "part.1: стартует с 0 (начало не срезано)"  "(part.1)"      "$ENC_LINES"
assert_contains "part.2: -ss 30"                            "-ss 30"        "$ENC_LINES"
assert_contains "part.3: -ss 57 (граница сдвинута к тишине)" "-ss 57"       "$ENC_LINES"
assert_contains "part.4: -ss 96 (граница сдвинута к тишине)" "-ss 96"       "$ENC_LINES"

# Длительности — разности соседних границ, а не номинальные 30.
assert_contains "part.2: -t 27 = 57-30 (нет перекрытия)"    "-t 27"         "$ENC_LINES"
assert_contains "part.3: -t 39 = 96-57 (нет 12с зазора)"     "-t 39"        "$ENC_LINES"
if [ "$(grep -cF -- "-t 30" <<< "$ENC_LINES")" -le 1 ]; then
    pass "номинальные -t 30 не применяются к сдвинутым частям"
else
    fail "номинальные -t 30 не применяются к сдвинутым частям" "не более одной части с -t 30" "$(grep -cF -- "-t 30" <<< "$ENC_LINES")"
fi

# Последняя часть идёт до конца файла: -t обрезал бы хвост.
LAST_LINE=$(grep -F -- "(part.4)" <<< "$ENC_LINES" | head -1)
if grep -qE -- "-t [0-9]" <<< "$LAST_LINE"; then
    fail "последняя часть без -t (хвост не обрезан)" "нет -t" "$LAST_LINE"
else
    pass "последняя часть без -t (хвост не обрезан)"
fi

# F29 (объединено с F16 — тот же split×4, чтобы не гонять тяжёлый прогон дважды):
# вход 4 KB обязан засчитаться ОДИН раз. Раньше "ok" писалась на каждую часть с полным
# размером источника → сводка показывала 4×4 = 16 KB и завышенное сжатие.
assert_contains     "F29: вход засчитан один раз (4 KB, не 16 KB)" "Вход:        4 KB"  "$OUT_TEXT"
assert_not_contains "F29: вход НЕ умножен на число частей"          "Вход:        16 KB" "$OUT_TEXT"
rm -f "$IN/split.mp4" "$DST"/split*.mp4

# ══════════════════════════════════════════════════════════════
suite "split по тишине: порог притяжения одинаков в SH и PS1 (нечётная длина)"
# ══════════════════════════════════════════════════════════════
# Порог — половина длины части. SH делит нацело (7/2 = 3), а PS1 брал [int](7/2),
# и .NET округлял 3.5 банковски до 4: пауза на расстоянии 4 с притягивалась в PS1
# и не притягивалась в SH. Файл 30 с, шаг 7 с, центр паузы 11 с. SH: границы
# 0/7/11/21/28 (7 → 11 не тянется, diff 4 > 3; 14 → 11 тянется, diff 3).
# Прежний PS1: 0/11/14/21/28 — части «7» не было вовсе.
: > "$IN/odd.mp4"
(
    export PATH="$MOCKS_DIR:$PATH"; export MOCK_FFMPEG_ENCODERS=""; export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
    export MOCK_FFMPEG_DURATION="00:00:30.00"; export MOCK_FFMPEG_SILENCE="10:12"
    rm -f "$FFMPEG_LOG"
    default_vars
    length_coding=":+:00-00-07"; split_by_silence="yes"
    source "$SCRIPT" >/dev/null 2>&1
) < /dev/null
SH_SS=$(grep -F -- "-c:v libx264" "$FFMPEG_LOG" 2>/dev/null | grep -oE -- '-ss [0-9]+' | sort -u | tr '\n' ' ')
assert_eq "SH: границы 7/11/21/28" "-ss 11 -ss 21 -ss 28 -ss 7 " "$SH_SS"
rm -f "$DST"/odd*.mp4

case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*|*NT*) _ps_ok=1 ;; *) _ps_ok="" ;; esac
_ps_bin=""
for _c in powershell pwsh; do command -v "$_c" >/dev/null 2>&1 && _ps_bin="$_c" && break; done
if [ -z "$_ps_ok" ] || [ -z "$_ps_bin" ]; then
    skip_required "PS1: те же границы, что у SH" "нужен Windows PowerShell (мок ffmpeg — .cmd)"
else
    # Мок обязан печатать строки silencedetect целиком в stderr, как настоящий ffmpeg.
    # Хвост «silence_duration: 5>&2» cmd читал как перенаправление потока 5, и
    # silence_end уходил в stdout: PowerShell с 2>&1 читает потоки разными нитями,
    # под нагрузкой silence_end опережал silence_start, пауза пропадала, и сюит ниже
    # изредка получал -ss 14 вместо -ss 11 (замер: 25 из 480 вызовов при 6 параллельных).
    _mock_stdout=$(MOCK_FFMPEG_SILENCE="10:12" cmd //c "$(cygpath -w "$MOCKS_DIR/ffmpeg.cmd") -i x.mp4 -af silencedetect=n=-30dB:d=2.0 -f null -" 2>/dev/null < /dev/null)
    assert_not_contains "мок ffmpeg.cmd: строки silencedetect — только в stderr" "silence_" "$_mock_stdout"
    _ps_log="$WORK/mock_ps.log"; rm -f "$_ps_log"
    MOCK_FFMPEG_ENCODERS="" MOCK_FFMPEG_LOG="$(cygpath -w "$_ps_log")" \
    MOCK_FFMPEG_DURATION="00:00:30.00" MOCK_FFMPEG_SILENCE="10:12" \
    "$_ps_bin" -NoProfile -NonInteractive -Command "
\$ErrorActionPreference='Continue'
\$folder_sources=(Get-Item -LiteralPath '$(cygpath -w "$IN")').FullName + [IO.Path]::DirectorySeparatorChar
\$folder_destination=(Get-Item -LiteralPath '$(cygpath -w "$DST")').FullName + [IO.Path]::DirectorySeparatorChar
\$ffmpeg='$(cygpath -w "$MOCKS_DIR/ffmpeg.cmd")'; \$ffprobe=\$ffmpeg
\$audio_codec=':+:aac'; \$audio_number_channels=':-:2'; \$audio_bitrate=':-:128'
\$audio_sampling_rate=':-:44100'; \$audio_normalize=':-:loudnorm'
\$video_codec=':+:libx264'; \$video_resolution=':-:1280x720'; \$video_bitrate=':-:2000'
\$video_number_frames=':-:25'; \$video_rotation=':-:2'; \$video_subtitles=':-:burn'
\$video_quality=':+:23'; \$keep_aspect_ratio=':+:yes'; \$output_container=':+:mp4'
\$multithreads=':-:4'; \$parallel_files=':-:2'
\$hw_accel=':-:nvidia'; \$gpu_preset=':-:p5'; \$gpu_tune=':-:hq'; \$gpu_rc=':-:vbr'
\$playback_speed=':-:1.0'; \$start_coding=':-:01-00-00'; \$length_coding=':+:00-00-07'
\$split_by_silence='yes'; \$silence_duration='2.0'; \$silence_threshold='-30dB'
\$save_old_extension='no'; \$format_files_in='mp4'
\$subtitles_style=''; \$dry_run='no'; \$enable_log='no'; \$log_file=''
\$audio_only='no'; \$merge_files='no'; \$create_frame='no'
\$copy_codecs='no'; \$extract_audio_copy='no'; \$overwrite_existing='yes'
. '$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")'
" >/dev/null 2>&1 < /dev/null
    PS_SS=$(grep -F -- "-c:v libx264" "$_ps_log" 2>/dev/null | grep -oE -- '-ss [0-9]+' | sort -u | tr '\n' ' ')
    assert_eq "PS1: те же границы, что у SH" "$SH_SS" "$PS_SS"
fi
rm -f "$IN/odd.mp4" "$DST"/odd*.mp4

# ══════════════════════════════════════════════════════════════
suite "Фрагмент start+length по тишине: конец — у паузы около start+length"
# ══════════════════════════════════════════════════════════════
# Включённый start — один фрагмент [start, start+length] на всех платформах. Длину
# ему давал length_silent[0] — первая часть разбиения ОТ НУЛЯ: конец притягивался к
# паузе у length, а не у start+length. Файл 60 с, start 30, length 20, центры пауз 26
# и 48: было -t 26 (пауза 26 у отметки 20), верно -t 18 (пауза 48 у конца 50).
: > "$IN/frag.mp4"
frag_t() {  # $1 — паузы мока; печатает -ss/-t строки кодирования
    (
        export PATH="$MOCKS_DIR:$PATH"; export MOCK_FFMPEG_ENCODERS=""; export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
        export MOCK_FFMPEG_DURATION="00:01:00.00"; export MOCK_FFMPEG_SILENCE="$1"
        rm -f "$FFMPEG_LOG"
        default_vars
        start_coding=":+:00-00-30"; length_coding=":+:00-00-20"; split_by_silence="yes"
        source "$SCRIPT" >/dev/null 2>&1
    ) < /dev/null
    grep -F -- "-c:v libx264" "$FFMPEG_LOG" 2>/dev/null | grep -oE -- '-(ss|t) [0-9]+' | tr '\n' ' '
}
assert_eq "SH: конец фрагмента притянут к паузе 48" "-ss 30 -t 18 " "$(frag_t "24:28 47:49")"
rm -f "$DST"/frag*.mp4
# Паузы у конца нет (26 — до начала фрагмента): номинальная длина.
assert_eq "SH: нет паузы у конца — номинальные 20 с" "-ss 30 -t 20 " "$(frag_t "24:28")"
rm -f "$DST"/frag*.mp4
if [ -z "$_ps_ok" ] || [ -z "$_ps_bin" ]; then
    skip_required "PS1: конец фрагмента у паузы около start+length" "нужен Windows PowerShell (мок ffmpeg — .cmd)"
else
    _ps_log="$WORK/mock_ps.log"; rm -f "$_ps_log"
    MOCK_FFMPEG_ENCODERS="" MOCK_FFMPEG_LOG="$(cygpath -w "$_ps_log")" \
    MOCK_FFMPEG_DURATION="00:01:00.00" MOCK_FFMPEG_SILENCE="24:28,47:49" \
    "$_ps_bin" -NoProfile -NonInteractive -Command "
\$ErrorActionPreference='Continue'
\$folder_sources=(Get-Item -LiteralPath '$(cygpath -w "$IN")').FullName + [IO.Path]::DirectorySeparatorChar
\$folder_destination=(Get-Item -LiteralPath '$(cygpath -w "$DST")').FullName + [IO.Path]::DirectorySeparatorChar
\$ffmpeg='$(cygpath -w "$MOCKS_DIR/ffmpeg.cmd")'; \$ffprobe=\$ffmpeg
\$audio_codec=':+:aac'; \$audio_number_channels=':-:2'; \$audio_bitrate=':-:128'
\$audio_sampling_rate=':-:44100'; \$audio_normalize=':-:loudnorm'
\$video_codec=':+:libx264'; \$video_resolution=':-:1280x720'; \$video_bitrate=':-:2000'
\$video_number_frames=':-:25'; \$video_rotation=':-:2'; \$video_subtitles=':-:burn'
\$video_quality=':+:23'; \$keep_aspect_ratio=':+:yes'; \$output_container=':+:mp4'
\$multithreads=':-:4'; \$parallel_files=':-:2'
\$hw_accel=':-:nvidia'; \$gpu_preset=':-:p5'; \$gpu_tune=':-:hq'; \$gpu_rc=':-:vbr'
\$playback_speed=':-:1.0'; \$start_coding=':+:00-00-30'; \$length_coding=':+:00-00-20'
\$split_by_silence='yes'; \$silence_duration='2.0'; \$silence_threshold='-30dB'
\$save_old_extension='no'; \$format_files_in='mp4'
\$subtitles_style=''; \$dry_run='no'; \$enable_log='no'; \$log_file=''
\$audio_only='no'; \$merge_files='no'; \$create_frame='no'
\$copy_codecs='no'; \$extract_audio_copy='no'; \$overwrite_existing='yes'
. '$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")'
" >/dev/null 2>&1 < /dev/null
    PS_FT=$(grep -F -- "-c:v libx264" "$_ps_log" 2>/dev/null | grep -oE -- '-(ss|t) [0-9]+' | tr '\n' ' ')
    assert_eq "PS1: конец фрагмента притянут к паузе 48" "-ss 30 -t 18 " "$PS_FT"
fi
rm -f "$IN/frag.mp4" "$DST"/frag*.mp4

# ══════════════════════════════════════════════════════════════
suite "F26: имя temp сохраняет расширение (иначе ffmpeg не выводит muxer)"
# ══════════════════════════════════════════════════════════════
# Суть: temp назывался `.movie.mp4.partial` — расширение стало `.partial`. Режимы
# merge и copy_codecs идут с `-c copy` БЕЗ выходного -f, а без него настоящий ffmpeg
# выводит muxer из расширения и падает: "Error initializing the muxer ... Invalid
# argument". Общий мок этого не проверял (писал в любой файл), поэтому merge был
# сломан незаметно. Мок с тех пор ужесточён — тест намеренно идёт через ОБЩИЙ мок,
# так что заодно проверяет, что тот воспроизводит контракт настоящего ffmpeg.

# --- merge (-c copy, выходного -f нет; `-f concat` относится ко ВХОДУ) ---
touch "$IN/q1.mp4" "$IN/q2.mp4"; rm -f "$DST/q1.mp4"
run_capture 'merge_files="yes"'
assert_not_contains "merge: muxer инициализируется (temp сохранил расширение)" "Error initializing the muxer" "$OUT_TEXT"
if [ -f "$DST/q1.mp4" ]; then pass "merge: цель создана"; else fail "merge: цель создана" "есть q1.mp4" "нет"; fi
rm -f "$IN/q1.mp4" "$IN/q2.mp4" "$DST/q1.mp4"

# --- copy_codecs (-c copy -map 0, без -f) ---
touch "$IN/cc.avi"; rm -f "$DST/cc.avi"
run_capture 'copy_codecs="yes"'
assert_not_contains "copy_codecs: muxer инициализируется" "Error initializing the muxer" "$OUT_TEXT"
if [ -f "$DST/cc.avi" ]; then pass "copy_codecs: выход создан"; else fail "copy_codecs: выход создан" "есть cc.avi" "нет"; fi
rm -f "$IN/cc.avi" "$DST/cc.avi" "$MF_DST/.cc.ffconv"

# ══════════════════════════════════════════════════════════════
suite "F27: параллельный режим не отклоняет файлы ложной коллизией"
# ══════════════════════════════════════════════════════════════
# Суть: encode_file уходил в дочернюю оболочку через `xargs bash -c`, а canon_path не
# был в списке export -f. Обе стороны сравнения «выход == вход» становились пустыми
# строками — то есть равными — и КАЖДЫЙ файл отклонялся как ложная коллизия.
# Второй акт той же истории: на Windows-раннере CI сам xargs падал ассертом
# «bc_ctl.arg_max >= LINE_MAX» — окружение раннера плюс экспортированные функции
# съедали его бюджет аргументов, и не обрабатывалось НИ ОДНОГО файла. Ветка
# переписана на пул фоновых подоболочек: экспорт не нужен, потолка окружения нет.
touch "$IN/par1.mp4" "$IN/par2.mp4"; rm -f "$DST/par1.mp4" "$DST/par2.mp4"
run_capture 'parallel_files=":+:2"'
assert_not_contains "параллель: нет ложной коллизии in==out" "выход совпадает с входом" "$OUT_TEXT"
assert_not_contains "параллель: canon_path доступен в дочерней оболочке" "canon_path: command not found" "$OUT_TEXT"
assert_not_contains "параллель: планировщик не падает на лимите окружения" "arg_max" "$OUT_TEXT"
# При провале печатаем и вывод скрипта: по одному `ls` целевой папки причину
# (ассерт xargs, «command not found» из чужого bash) не отличить.
if [ -f "$DST/par1.mp4" ] && [ -f "$DST/par2.mp4" ]; then pass "параллель: оба файла перекодированы"; else fail "параллель: оба файла перекодированы" "par1.mp4 + par2.mp4" "в $DST: [$(ls "$DST" 2>/dev/null | tr '\n' ' ')]; вывод скрипта: $(printf '%s' "$OUT_TEXT" | tr '\n' '|')"; fi
rm -f "$IN"/par*.mp4 "$DST"/par*.mp4 "$MF_DST"/.par*.ffconv

# ══════════════════════════════════════════════════════════════
suite "F17: готовность многочастного выхода подтверждает manifest, а не (part.1)"
# ══════════════════════════════════════════════════════════════
# Суть: наличие ОДНОЙ лишь `(part.1)` трактовалось как «файл целиком готов». Если
# остальные части не создались (обрыв, падение, нехватка места), весь input молча
# пропускался, и хвост исходника терялся навсегда.
# Обёртка прокидывает "$@" дальше; часть вызовов идёт без аргументов, и это
# нормально — SC2120 здесь не о дефекте.
# shellcheck disable=SC2120
split_run() {
    OUT_TEXT=$(
        export PATH="$MOCKS_DIR:$PATH"; export MOCK_FFMPEG_ENCODERS=""; export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
        export MOCK_FFMPEG_DURATION="00:02:00.00"
        rm -f "$FFMPEG_LOG"
        default_vars; length_coding=":+:00-00-30"
        for ov in "$@"; do eval "$ov"; done
        source "$SCRIPT" 2>&1
    ) < /dev/null
}

touch "$IN/sp.mp4"; rm -f "$DST"/sp*.mp4 "$MF_DST"/.sp.ffconv
split_run 'length_coding=":+:00-00-01"' 'MOCK_FFMPEG_DURATION=00:16:41.00' 'dry_run=yes'
assert_contains "1001 часть отклонена заранее" "более 1000" "$OUT_TEXT"
assert_not_contains "хвост нельзя потерять" "-c:v libx264" "$OUT_TEXT"
split_run 'length_coding=":+:00-00-01"' 'MOCK_FFMPEG_DURATION=00:16:41.00' 'start_coding=":+:00-00-02"' 'dry_run=yes'
assert_not_contains "одиночная вырезка не превышает лимит" "1000 частей" "$OUT_TEXT"
# Неподтверждённая часть может принадлежать другому заданию.
printf 'previous' > "$DST/sp (part.1).mp4"
split_run
assert_eq "чужая часть без manifest сохранена" previous "$(<"$DST/sp (part.1).mp4")"
if log_has "-c:v libx264" || [ -e "$DST/sp (part.2).mp4" ]; then fail "проверка всех целей до старта" "нет кодирования" "началось"; else pass "проверка всех целей до старта"; fi

# Успешный полный прогон → manifest complete со всеми частями.
rm -f "$DST"/sp*.mp4 "$MF_DST"/.sp.ffconv
split_run
if [ -f "$MF_DST/.sp.ffconv" ]; then pass "полный прогон: manifest записан"; else fail "полный прогон: manifest записан" "есть .sp.ffconv" "нет"; fi
assert_contains "manifest: помечен complete" "state=complete" "$(cat "$MF_DST/.sp.ffconv" 2>/dev/null)"
MF_PARTS=$(grep -c '^output=' "$MF_DST/.sp.ffconv" 2>/dev/null || echo 0)
assert_eq "manifest: перечислены все 4 части" "4" "$MF_PARTS"

# Старый полный manifest читается при dry-run и переносится при обычном повторе.
if [ ! -e "$DST/.sp.ffconv" ]; then pass "новый manifest лежит вне назначения"; else fail "manifest вне назначения" "нет в назначении" "найден"; fi
mv "$MF_DST/.sp.ffconv" "$DST/.sp.ffconv"
split_run 'dry_run="yes"'
assert_file_exists "dry-run: старый manifest остался на месте" "$DST/.sp.ffconv"
split_run
if log_has "-c:v libx264"; then fail "полный manifest: повтор пропущен" "ffmpeg не вызван" "перекодировал заново"; else pass "полный manifest: повтор пропущен"; fi
assert_file_exists "повтор: manifest перенесён в служебный каталог" "$MF_DST/.sp.ffconv"
if [ ! -e "$DST/.sp.ffconv" ]; then pass "перенос очистил папку назначения"; else fail "перенос очистил папку назначения" "нет старого файла" "найден"; fi

# Удалили одну часть → manifest есть, но выход неполон → доработать, а не пропустить.
rm -f "$DST/sp (part.3).mp4"
split_run
if log_has "-c:v libx264"; then pass "пропавшая часть: manifest обесценен, файл переработан"; else fail "пропавшая часть: файл переработан" "ffmpeg вызван" "пропущен"; fi

# Источник изменился → manifest обесценен (сверка по размеру). Полный manifest уже
# есть от прогона «пропавшей части» выше (тот перекодировал все части заново) —
# лишний rebuild не гоняем, сразу меняем источник.
printf 'ИЗМЕНЁННЫЙ ИСТОЧНИК' > "$IN/sp.mp4"
split_run
if log_has "-c:v libx264"; then pass "изменённый источник: manifest обесценен"; else fail "изменённый источник: manifest обесценен" "ffmpeg вызван" "пропущен"; fi
rm -f "$IN/sp.mp4" "$DST"/sp*.mp4 "$MF_DST"/.sp.ffconv

# ══════════════════════════════════════════════════════════════
suite "F17b: manifest обесценивается при смене настроек выхода"
# ══════════════════════════════════════════════════════════════
# Manifest, привязанный только к источнику, пропустил бы файл при смене контейнера —
# запрошенный выход так и не был бы создан.
touch "$IN/sig.mp4"; rm -f "$DST"/sig.* "$MF_DST"/.sig.ffconv
run_capture 'output_container=":+:mkv"'
if [ -f "$DST/sig.mkv" ]; then pass "первый прогон: mkv создан"; else fail "первый прогон: mkv создан" "есть sig.mkv" "нет"; fi
run_capture 'output_container=":+:mkv"'
if log_has "-c:v libx264"; then fail "те же настройки: повтор пропущен" "ffmpeg не вызван" "вызван"; else pass "те же настройки: повтор пропущен"; fi
run_capture 'output_container=":+:mp4"'
if [ -f "$DST/sig.mp4" ]; then pass "смена контейнера: mp4 создан (manifest обесценен)"; else fail "смена контейнера: mp4 создан" "есть sig.mp4" "нет"; fi
rm -f "$IN/sig.mp4" "$DST"/sig.* "$MF_DST"/.sig.ffconv

# ══════════════════════════════════════════════════════════════
suite "F18: прерванное кодирование не оставляет файл под финальным именем"
# ══════════════════════════════════════════════════════════════
# Суть: ffmpeg писал сразу в out_file. Обрыв БЕЗ шанса на очистку (kill -9, пропажа
# питания, переполнение диска) оставлял обрезанный файл под финальным именем, и
# следующий запуск принимал его за готовый результат. Ветка `rm -f` от этого не
# спасает — она просто не успевает выполниться. Проверяем структурное свойство,
# которое и даёт гарантию: имя цели не передаётся ffmpeg вовсе, оно появляется
# только атомарным переименованием уже дописанного файла.
touch "$IN/tx.mp4"; rm -f "$DST/tx.mp4" "$DST"/.ffconv-partial-* "$MF_DST"/.tx.ffconv
run_capture
if log_has ".ffconv-partial-"; then pass "ffmpeg пишет во временное имя, а не в цель"; else fail "ffmpeg пишет во временное имя" "аргумент .ffconv-partial-tx.mp4" "ffmpeg получил финальное имя"; fi
ENC_ARGS=$(grep -F -- "-c:v libx264" "$FFMPEG_LOG" 2>/dev/null | head -1)
if grep -qE -- "(^| )$DST/tx\.mp4( |$)" <<< "$ENC_ARGS"; then fail "финальное имя не передаётся ffmpeg" "нет $DST/tx.mp4 в аргументах" "$ENC_ARGS"; else pass "финальное имя не передаётся ffmpeg"; fi
rm -f "$DST/tx.mp4" "$MF_DST/.tx.ffconv"

run_capture 'export MOCK_FFMPEG_FAIL=1'
if [ ! -f "$DST/tx.mp4" ]; then pass "провал: финального имени нет"; else fail "провал: финального имени нет" "нет tx.mp4" "создан обрезанный"; fi
if ls "$DST"/.ffconv-partial-* >/dev/null 2>&1; then fail "провал: temp убран" "нет temp" "остался: $(ls "$DST"/.ffconv-partial-* 2>/dev/null)"; else pass "провал: temp убран"; fi
if [ ! -f "$MF_DST/.tx.ffconv" ]; then pass "провал: manifest не записан"; else fail "провал: manifest не записан" "нет" "есть"; fi

# Успех: финальное имя появляется, temp исчезает.
run_capture
if [ -f "$DST/tx.mp4" ]; then pass "успех: финальный файл на месте"; else fail "успех: финальный файл на месте" "есть tx.mp4" "нет"; fi
if ls "$DST"/.ffconv-partial-* >/dev/null 2>&1; then fail "успех: temp убран" "нет temp" "остался"; else pass "успех: temp убран"; fi
rm -f "$IN/tx.mp4" "$DST/tx.mp4" "$MF_DST/.tx.ffconv"

# ══════════════════════════════════════════════════════════════
suite "F17/F18/F23/F26 (паритет PS1/CMD): transactional + manifest + merge"
# ══════════════════════════════════════════════════════════════
# SH проверен поведенчески выше. Для PS1/CMD (нет кроссплатформенного раннера в
# Git Bash) держим source-scan на те же инварианты — иначе платформы разъедутся.
PS1_SRC2="$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")"
CMD_SRC2="$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd")"

# --- Транзакционная запись: ffmpeg получает temp, цель появляется переименованием ---
assert_contains     "PS1: есть Get-PartialPath"                 'function Get-PartialPath'          "$PS1_SRC2"
assert_contains     "PS1: temp — префикс (расширение сохранено)" '".ffconv-partial-" + [Guid]::NewGuid()'          "$PS1_SRC2"
assert_contains     "PS1: ffmpeg пишет в out_tmp"               '$ffmpegArgs += @($out_tmp, "-y")'  "$PS1_SRC2"
# Переименование живёт в Publish-EncodedResult — общей функции локального и
# удалённого путей, поэтому имена параметров, а не $out_tmp/$out_file.
assert_contains     "PS1: цель появляется переименованием"      '[IO.File]::Move($part.Tmp, $part.Path)' "$PS1_SRC2"
assert_not_contains "PS1: цель не передаётся ffmpeg напрямую"   '$ffmpegArgs += @($out_file, "-y")' "$PS1_SRC2"
assert_contains     "CMD: temp — префикс (расширение сохранено)" 'set "out_tmp=%folder_destination%!file_path!.ffconv-partial-!random!' "$CMD_SRC2"
assert_contains     "CMD: ffmpeg пишет в out_tmp"               '-abort_on empty_output "!out_tmp!" -n'         "$CMD_SRC2"
assert_contains     "CMD: цель появляется переименованием"      'move /y "!out_tmp!" "!out_file!"'  "$CMD_SRC2"

# --- Manifest вместо (part.1) ---
assert_contains     "PS1: есть Test-ManifestComplete"           'function Test-ManifestComplete'    "$PS1_SRC2"
assert_contains     "PS1: manifest сверяет подпись настроек"    'settings=*'                        "$PS1_SRC2"
assert_not_contains "PS1: (part.1) больше не признак готовности" 'Test-Path "$out_base (part.1).$current_format_out"' "$PS1_SRC2"
assert_contains     "CMD: есть :manifest_is_complete"           ':manifest_is_complete'             "$CMD_SRC2"
assert_contains     "CMD: state=complete дописывается последней" '>>"!_cm_mf!.tmp" echo state=complete' "$CMD_SRC2"
assert_not_contains "CMD: (part.1) больше не признак готовности" 'if not exist "%folder_destination%!file_path!!file_name! (part.1).!current_format_out!" (' "$CMD_SRC2"

# --- merge: -nostdin -y + temp + валидация (F23 был закрыт только в SH) ---
assert_contains     "PS1: merge с -nostdin -y"                  '-nostdin -loglevel error -strict -2 -f concat -safe 0 -i $tmpFile -c copy -map 0 -y $mergeTmp' "$PS1_SRC2"
assert_contains     "PS1: merge валидирует до подмены цели"     '& $ffmpeg -nostdin -v error -i $mergeTmp -f null -' "$PS1_SRC2"
assert_contains     "PS1: merge подменяет цель переименованием" 'Move-Item -LiteralPath $mergeTmp -Destination $mergeTarget -Force' "$PS1_SRC2"
assert_not_contains "PS1: merge не пишет прямо в цель"          '-c copy -map 0 "$folder_destination\$fname"' "$PS1_SRC2"
assert_contains     "CMD: merge с -nostdin -y"                  '-nostdin -loglevel error -strict -2 -f concat -safe 0 -i "!full_path!" -c copy -map 0 -y "!_merge_tmp!"' "$CMD_SRC2"
assert_contains     "CMD: merge валидирует до подмены цели"     '-i "!_merge_tmp!" -f null -'       "$CMD_SRC2"
assert_contains     "CMD: merge подменяет цель переименованием" 'move /y "!_merge_tmp!" "!_merge_target!"' "$CMD_SRC2"

# --- silencedetect кодирует в null, то есть опрашивает stdin: -nostdin, как в SH ---
assert_contains     "PS1: silencedetect с -nostdin"             '& $ffmpeg -nostdin -i $full_path -nostats -af "silencedetect=' "$PS1_SRC2"

# --- Ни одна платформа не должна вернуться к суффиксному .partial ---
# Это и есть тот дефект, что ломал muxer: расширением становилось `.partial`.
for _f in FFmpeg_Converter_script.sh FFmpeg_Converter_script.ps1 FFmpeg_Converter_script.cmd; do
    if grep -qE '\.(partial)"?$|\{fname\}\.partial|\$fname\.partial|!fname!\.partial' "$PROJECT_DIR/ffmpeg/$_f" 2>/dev/null; then
        fail "$_f: нет суффиксного .partial" "temp только префиксом" "найден суффикс .partial"
    else
        pass "$_f: нет суффиксного .partial"
    fi
done

# ══════════════════════════════════════════════════════════════
suite "F32: sidecar-субтитры находятся и при save_old_extension=yes"
# ══════════════════════════════════════════════════════════════
# Суть: имя выхода и стем входа жили в одной переменной. При save_old_extension=yes
# она становилась "movie.mp4", поэтому sidecar искался как "movie.mp4.srt" вместо
# "movie.srt" — прожиг/метаданные субтитров молча пропускались.
touch "$IN/sub.mp4"
printf '1\n00:00:00,000 --> 00:00:01,000\nX\n' > "$IN/sub.srt"

# save_old_extension=no — работало и раньше, фиксируем как контроль.
run_capture 'video_subtitles=":+:burn"'
if log_has "subtitles="; then pass "save_old_extension=no: субтитры прожигаются"; else fail "save_old_extension=no: субтитры прожигаются" "фильтр subtitles=" "нет"; fi

# save_old_extension=yes — суть находки: sidecar обязан найтись по стему.
run_capture 'video_subtitles=":+:burn"' 'save_old_extension="yes"'
if log_has "subtitles="; then pass "save_old_extension=yes: субтитры прожигаются (F32)"; else fail "save_old_extension=yes: субтитры прожигаются (F32)" "фильтр subtitles=" "нет — sidecar не найден"; fi
# Имя выхода при этом обязано сохранить расширение источника: sub.mp4 -> sub.mp4.mp4
if log_has "sub.mp4.mp4"; then pass "save_old_extension=yes: имя выхода несёт расширение источника"; else fail "save_old_extension=yes: имя выхода несёт расширение источника" "sub.mp4.mp4" "нет"; fi
rm -f "$IN/sub.mp4" "$IN/sub.srt" "$DST"/sub*

# ══════════════════════════════════════════════════════════════
suite "F33: hardware включается только при наличии ТОЧНОГО энкодера"
# ══════════════════════════════════════════════════════════════
# Раньше проверка была подстрочной (grep -q nvenc) — достаточно ЛЮБОГО nvenc.
touch "$IN/gpu.mp4"

run_gpu() {
    local encoders="$1"; shift
    # Чистим выход: overwrite_existing=no, и готовый gpu.mp4 от прошлого прогона
    # пропустил бы файл — ffmpeg не вызвался бы вовсе, а лог остался пустым.
    rm -f "$DST"/gpu*
    OUT_TEXT=$(
        export PATH="$MOCKS_DIR:$PATH"; export MOCK_FFMPEG_LOG="$FFMPEG_LOG"
        export MOCK_FFMPEG_ENCODERS="$encoders"
        rm -f "$FFMPEG_LOG"
        default_vars
        for ov in "$@"; do eval "$ov"; done
        source "$SCRIPT" 2>&1
    ) < /dev/null
}

# Сборка без av1_nvenc, кодек libsvtav1 → раньше подставлялся несуществующий
# av1_nvenc и падал каждый файл. Теперь — явный WARN и программное кодирование.
run_gpu "h264_nvenc hevc_nvenc" 'hw_accel=":+:nvidia"' 'video_codec=":+:libsvtav1"'
assert_contains "нет av1_nvenc → явный WARN" "Энкодер av1_nvenc отсутствует" "$OUT_TEXT"
if log_has "-c:v av1_nvenc"; then fail "нет av1_nvenc → несуществующий энкодер не подставлен" "нет av1_nvenc в argv" "подставлен"; else pass "нет av1_nvenc → несуществующий энкодер не подставлен"; fi
if log_has "-hwaccel cuda"; then fail "нет av1_nvenc → hardware-кадры отключены" "нет -hwaccel" "включён"; else pass "нет av1_nvenc → hardware-кадры отключены"; fi

# Тот же список, но кодек libx264 → h264_nvenc ЕСТЬ, hardware обязан включиться.
run_gpu "h264_nvenc hevc_nvenc" 'hw_accel=":+:nvidia"' 'video_codec=":+:libx264"'
if log_has "-c:v h264_nvenc"; then pass "есть h264_nvenc → hardware включён"; else fail "есть h264_nvenc → hardware включён" "-c:v h264_nvenc" "нет"; fi
if log_has "-hwaccel cuda"; then pass "есть h264_nvenc → hardware-декод включён"; else fail "есть h264_nvenc → hardware-декод включён" "-hwaccel cuda" "нет"; fi

# Кодек без GPU-варианта: софт НЕ должен получить hardware-кадры.
run_gpu "nvenc" 'hw_accel=":+:nvidia"' 'video_codec=":+:libvpx-vp9"' 'output_container=":+:webm"' 'audio_codec=":+:libopus"'
assert_contains "кодек без GPU-варианта → явный WARN" "нет NVENC-варианта" "$OUT_TEXT"
if log_has "-hwaccel cuda"; then fail "кодек без GPU-варианта → нет hardware-кадров" "нет -hwaccel" "включён — софт получил бы hw-кадры"; else pass "кодек без GPU-варианта → нет hardware-кадров"; fi
rm -f "$IN/gpu.mp4" "$DST"/gpu*

# Паритет PS1/CMD (source-scan): тот же контракт — сначала кандидат, потом точная
# проверка. Подстрочные -match "nvenc" / findstr "nvenc" вернуться не должны.
PS1_FF="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1"
CMD_FF="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd"
ps1_ff="$(cat "$PS1_FF")"; cmd_ff="$(cat "$CMD_FF")"
assert_contains     "PS1: кандидат энкодера разрешается до проверки" 'hw_candidate' "$ps1_ff"
assert_not_contains "PS1: нет подстрочного -match \"nvenc\""        '-match "nvenc"' "$ps1_ff"
assert_not_contains "PS1: нет подстрочного -match \"qsv\""          '-match "qsv"'   "$ps1_ff"
assert_contains     "CMD: кандидат энкодера разрешается до проверки" 'hw_candidate' "$cmd_ff"
assert_not_contains "CMD: нет findstr по семейству nvenc"            'findstr /i "h264_nvenc hevc_nvenc av1_nvenc"' "$cmd_ff"
assert_not_contains "CMD: нет findstr по семейству qsv"              'findstr /i "h264_qsv hevc_qsv av1_qsv"'       "$cmd_ff"

# ══════════════════════════════════════════════════════════════
suite "F-modes: взаимоисключающие режимы → явный WARN, extract уважает overwrite"
# ══════════════════════════════════════════════════════════════
# Несколько спецрежимов сразу → часть опций молча игнорировалась. Теперь активный режим
# по приоритету называется явно, остальные помечаются проигнорированными.
touch "$IN/m.mp4"
run_capture 'copy_codecs="yes"' 'audio_only="yes"' 'dry_run="yes"'
assert_contains "конфликт режимов → WARN" "взаимоисключающих режимов" "$OUT_TEXT"
assert_contains "WARN называет активный режим (copy>audio)" "Активен «copy»" "$OUT_TEXT"
rm -f "$IN/m.mp4"

# extract_audio_copy при overwrite_existing=yes перезаписывает готовый выход, а не
# пропускает молча (раньше пропуск был безусловным — overwrite для режима не работал).
touch "$IN/ea.mp4"; mkdir -p "$DST"; : > "$DST/ea.m4a"
run_capture 'extract_audio_copy="yes"' 'overwrite_existing="yes"'
if log_has "-vn -c:a copy"; then pass "extract+overwrite=yes → перекодирование выполнено"; else fail "extract+overwrite=yes → перекодирование" "ffmpeg -vn -c:a copy" "пропущен"; fi
: > "$DST/ea.m4a"
run_capture 'extract_audio_copy="yes"' 'overwrite_existing="no"'
if log_has "-vn -c:a copy"; then fail "extract+overwrite=no → пропуск" "нет извлечения" "перекодировал"; else pass "extract+overwrite=no → готовый выход пропущен"; fi
rm -f "$IN/ea.mp4" "$DST/ea.m4a"

# ══════════════════════════════════════════════════════════════
suite "F-collision: dest ВНУТРИ source не перекодирует собственные выходы"
# ══════════════════════════════════════════════════════════════
# Каталог назначения внутри источника: рекурсивный find подхватывал уже сконвертированные
# файлы и гнал их по кругу. Теперь файлы, физически лежащие внутри dest, пропускаются.
mkdir -p "$IN/nested"
touch "$IN/real_src.mp4"          # нормальный источник — обрабатывается
touch "$IN/nested/own_output.mp4" # лежит в dest — собственный выход, пропускается
run_capture 'folder_sources="$IN"' 'folder_destination="$IN/nested"'
assert_contains "собственный выход пропущен с пометкой" "внутри каталога назначения" "$OUT_TEXT"
if log_has "own_output"; then fail "выход внутри dest не перекодирован" "нет ffmpeg на own_output" "перекодирован по кругу"; else pass "выход внутри dest не перекодирован"; fi
if log_has "real_src"; then pass "нормальный источник обработан"; else fail "нормальный источник обработан" "ffmpeg на real_src" "пропущен"; fi
rm -rf "$IN/nested"; rm -f "$IN/real_src.mp4"

# ══════════════════════════════════════════════════════════════
suite "F-collision-map: два входа на один выход → вся группа FAIL, а не тихое затирание"
# ══════════════════════════════════════════════════════════════
# save_old_extension=no: movie.avi и movie.mp4 оба дают movie.mp4. Раньше второй молча
# затирал результат первого — потеря данных без единого сообщения.
touch "$IN/movie.avi" "$IN/movie.mp4" "$IN/solo.mkv"
run_capture 'save_old_extension="no"'
assert_contains "конфликт выходов назван явно" "Конфликт выходов" "$OUT_TEXT"
assert_contains "оба конкурента перечислены (avi)" "movie.avi" "$OUT_TEXT"
assert_contains "оба конкурента перечислены (mp4)" "movie.mp4" "$OUT_TEXT"
if log_has "movie.avi"; then fail "конфликтующий вход не кодируется" "нет ffmpeg на movie.avi" "закодирован"; else pass "конфликтующий вход movie.avi не кодируется"; fi
if log_has "solo.mkv"; then pass "неконфликтующий файл обработан"; else fail "неконфликтующий файл обработан" "ffmpeg на solo.mkv" "пропущен"; fi

# save_old_extension=yes снимает коллизию: movie.avi.mp4 и movie.mp4.mp4 различны.
run_capture 'save_old_extension="yes"'
assert_not_contains "save_old_extension=yes → коллизии нет" "Конфликт выходов" "$OUT_TEXT"
if log_has "movie.avi"; then pass "save_old_extension=yes → оба входа кодируются"; else fail "save_old_extension=yes → оба входа кодируются" "ffmpeg на movie.avi" "пропущен"; fi
rm -f "$IN/movie.avi" "$IN/movie.mp4" "$IN/solo.mkv"

# Один файл — карта не должна давать ложных срабатываний.
touch "$IN/only.mp4"
run_capture 'save_old_extension="no"'
assert_not_contains "одиночный файл → нет ложной коллизии" "Конфликт выходов" "$OUT_TEXT"
rm -f "$IN/only.mp4"

# --- Паритет PS1/CMD (source-scan): карта обязана быть во всех трёх платформах ---
src_ps1_col="$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")"
src_cmd_col="$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd")"

assert_contains "PS1: карта коллизий строится"        'collision_outputs'        "$src_ps1_col"
assert_contains "PS1: группа конфликта помечается"    'Конфликт выходов'         "$src_ps1_col"
assert_contains "PS1: проверка в Encode-File"         'ContainsKey((Get-CollisionKey $canon_out))' "$src_ps1_col"
# Регистр — по ФС, как collision_key в .sh: обычная @{} сравнивала ключи без учёта
# регистра, и на Linux pwsh X.mp4/x.mp4 давали ложный конфликт (поведение — test_29).
assert_contains "PS1: карта выходов — Ordinal-таблица" '$collision_outputs = New-CollisionMap' "$src_ps1_col"
assert_contains "PS1: карта входов — Ordinal-таблица"  '$_cmap = New-CollisionMap' "$src_ps1_col"
# Карта не должна строиться в режимах с другой формулой выхода.
assert_contains "PS1: извлечение аудио участвует в карте коллизий"  '$_fmt = Get-AudioCopyExtension $_f.FullName' "$src_ps1_col"

assert_contains "CMD: карта коллизий строится"        '_col_file'                "$src_cmd_col"
assert_contains "CMD: группа конфликта помечается"    'Конфликт выходов'         "$src_cmd_col"
assert_contains "CMD: проверка через findstr /x"      'findstr /l /i /x /c:"!_canon_find!"' "$src_cmd_col"
assert_contains "CMD: temp-файл карты удаляется"      'if defined _col_file del' "$src_cmd_col"
# Отсутствие PowerShell не должно молча выключать защиту.
assert_contains "CMD: нет PowerShell → явный WARN"    'Не удалось построить карту конфликтов' "$src_cmd_col"

# ══════════════════════════════════════════════════════════════
suite "Метка времени чч-мм-сс: битое значение отсекается до кодирования"
# ══════════════════════════════════════════════════════════════
# Суть: "1:00:00" (двоеточия вместо дефисов) уходило прямо в арифметику. В PS1 каст
# [int]"1:00:00" бросал исключение, trap рвал ВЕСЬ батч невнятной ошибкой; в SH
# $(( )) печатал сырую "syntax error in expression" и оставлял значение пустым —
# разбиение молча шло не по тем границам. Проверяем внятный отказ и отсутствие запуска.
touch "$IN/hms.mp4"; rm -f "$DST/hms.mp4"
run_capture 'start_coding=":+:1:00:00"'
assert_contains "start: названо поле и ожидаемый формат" "[split] start: ожидается чч-мм-сс" "$OUT_TEXT"
assert_not_contains "start: нет сырой ошибки арифметики" "syntax error" "$OUT_TEXT"
assert_eq "start: батч останавливается с кодом 1" "1" "$RC"
if log_has "-i"; then fail "start: ffmpeg не запускался" "лог пуст" "ffmpeg вызван"; else pass "start: ffmpeg не запускался"; fi

run_capture 'length_coding=":+:00-05"'
assert_contains "length: неполная метка тоже отсекается" "[split] length: ожидается чч-мм-сс" "$OUT_TEXT"

# Корректное значение проходит насквозь — валидатор не должен ломать рабочий путь.
run_capture 'start_coding=":+:00-00-10"'
assert_not_contains "корректная метка не отвергается" "ожидается чч-мм-сс" "$OUT_TEXT"
if log_has "-ss 10"; then pass "корректная метка доезжает до ffmpeg (-ss 10)"; else fail "корректная метка доезжает до ffmpeg" "-ss 10 в логе" "нет"; fi
rm -f "$IN/hms.mp4" "$DST"/hms*.mp4 "$MF_DST"/.hms*.ffconv

# ══════════════════════════════════════════════════════════════
suite "D2: overwrite_existing=yes убирает выходы прошлого прогона по manifest"
# ══════════════════════════════════════════════════════════════
# Прошлый прогон дал 3 части, новый — один выход. Без очистки старые (part.2)/(part.3)
# оставались рядом с новым результатом вне нового manifest — смесь двух прогонов.
# Удаляется только перечисленное в manifest ЭТОГО входа, в каталоге manifest и в
# текущем формате; сам вход не удаляется никогда; dry_run лишь называет файлы.
# Три платформы — одни и те же сценарии; manifest пишется в форме путей платформы.
D2_OTHER="$WORK/d2other"; D2_IP="$WORK/d2inplace"
mkdir -p "$D2_OTHER"
W_DST=""; W_OTHER=""; W_IP=""; W_IN=""
if command -v cygpath >/dev/null 2>&1; then
    W_DST=$(cygpath -w "$DST"); W_OTHER=$(cygpath -w "$D2_OTHER"); W_IP=$(cygpath -w "$D2_IP"); W_IN=$(cygpath -w "$IN")
fi

# Сценарий A: вход ov.mp4, в manifest — 3 части mp4 (удаляются), часть в прежнем
# формате mkv и часть в чужом каталоге (обе остаются). $1 = posix|posixcrlf|win|winlf.
# Manifest в форме платформы: Windows-пути и CRLF, как пишут его .ps1 и .cmd.
# winlf — Windows-пути с LF-концами (manifest от .sh): CMD обязан понимать и его;
# posixcrlf — пути .sh с CRLF-концами: .sh обязан понимать manifest от .ps1/.cmd.
d2_setup() {
    local dd="$DST" od="$D2_OTHER" sep="/" eol="" k
    case "$1" in win|winlf) dd="$W_DST"; od="$W_OTHER"; sep='\' ;; esac
    case "$1" in win|posixcrlf) eol=$'\r' ;; esac
    mkdir -p "$MF_DST"
    rm -f "$DST"/ov* "$MF_DST/.ov.ffconv" "$MF_DST/.ov.ffconv.tmp" "$D2_OTHER"/ov*
    : > "$IN/ov.mp4"
    for k in 1 2 3; do : > "$DST/ov (part.$k).mp4"; done
    : > "$DST/ov (part.2).mkv"; : > "$D2_OTHER/ov (part.3).mp4"
    printf "%s$eol\n" "# ffconv-manifest v1" "source=x" "source_size=0" "settings=old" \
        "output=0|$dd${sep}ov (part.1).mp4" "output=0|$dd${sep}ov (part.2).mp4" "output=0|$dd${sep}ov (part.3).mp4" \
        "output=0|$dd${sep}ov (part.2).mkv" "output=0|$od${sep}ov (part.3).mp4" "state=complete" > "$MF_DST/.ov.ffconv"
}
# Проверки сценария A. $1 = платформа, $2 = dry|real, $3 = вывод прогона.
d2_check() {
    local p="$1" k left=""
    for k in 1 2 3; do [ -f "$DST/ov (part.$k).mp4" ] && left="$left part.$k"; done
    if [ "$2" = "dry" ]; then
        assert_eq "$p dry_run: части прошлого прогона на месте" " part.1 part.2 part.3" "$left"
        # Сверка по ASCII-части строки: консоль PowerShell 5.1 печатает кириллицу в OEM-кодировке.
        assert_contains "$p dry_run: названа (part.2)" "ov (part.2).mp4" "$3"
        assert_contains "$p dry_run: названа (part.3)" "ov (part.3).mp4" "$3"
        assert_not_contains "$p dry_run: выход в прежнем формате не назван" "ov (part.2).mkv" "$3"
    else
        assert_eq "$p: части прошлого прогона удалены" "" "$left"
        if [ -f "$DST/ov.mp4" ]; then pass "$p: новый выход создан"; else fail "$p: новый выход создан" "есть ov.mp4" "нет; вывод: $(printf '%s' "$3" | tr '\n' '|')"; fi
        assert_eq "$p: новый manifest перечисляет один выход" "1" "$(grep -c '^output=' "$MF_DST/.ov.ffconv" 2>/dev/null)"
    fi
    if [ -f "$DST/ov (part.2).mkv" ]; then pass "$p $2: выход в прежнем формате не тронут"; else fail "$p $2: выход в прежнем формате не тронут" "есть ov (part.2).mkv" "удалён"; fi
    if [ -f "$D2_OTHER/ov (part.3).mp4" ]; then pass "$p $2: файл вне каталога manifest не тронут"; else fail "$p $2: файл вне каталога manifest не тронут" "есть" "удалён"; fi
}
# Сценарий B: destination == source, [split] start → выход «ip (part.1).mp4» проходит
# F12, а manifest (от прошлого ip.avi → ip.mp4) перечисляет ip.mp4 — текущий ВХОД.
d2_inplace() {
    local d="$D2_IP/ip.mp4"
    [ "$1" = "win" ] && d="$W_IP\\ip.mp4"
    rm -rf "$D2_IP"; mkdir -p "$D2_IP"; printf 'ORIGINAL' > "$D2_IP/ip.mp4"
    printf '%s\n' "# ffconv-manifest v1" "source=x" "source_size=0" "settings=old" "output=8|$d" "state=complete" > "$D2_IP/.ip.ffconv"
}
# S11. overwrite_existing=no. Manifest сценария A обесценен подписью (settings=old), и
# файл перекодируется — хвост убирается так же (d2_check с overwrite=no). Ещё два исхода:
# валидный готовый выход пропускается, и его соседи не трогаются; manifest при прежних
# источнике и подписи, у которого пропал выход, обесцененным не считается — файл
# перекодируется, а прочее перечисленное в нём не удаляется.
d2_skip_setup() { d2_setup "$1"; printf 'MOCK' > "$DST/ov.mp4"; }
d2_skip_check() {   # $1 = платформа
    local k left=""
    for k in 1 2 3; do [ -f "$DST/ov (part.$k).mp4" ] && left="$left part.$k"; done
    assert_eq "$1 overwrite=no: валидный выход пропущен, части прошлого прогона не тронуты" " part.1 part.2 part.3" "$left"
}
# Зовётся после настоящего прогона: его manifest действителен. Убираем выход и дописываем
# в manifest ещё один (part.9) — подпись и источник прежние, manifest лишь неполон.
d2_incomplete_setup() {   # $1 = posix|win
    local dd="$DST" sep="/" eol="" body
    if [ "$1" = "win" ]; then dd="$W_DST"; sep='\'; eol=$'\r'; fi
    rm -f "$DST/ov.mp4"; : > "$DST/ov (part.9).mp4"
    body=$(grep -v '^state=complete' "$MF_DST/.ov.ffconv")
    printf '%s\n' "$body" "output=0|$dd${sep}ov (part.9).mp4$eol" "state=complete$eol" > "$MF_DST/.ov.ffconv"
}
# Сценарий C: новый прогон ([split] start) даёт ОДНУ часть «ov (part.1).mp4» — её имя
# есть и в старом manifest сценария A. Очистка идёт ПОСЛЕ успеха всех частей: удаление до
# кодирования при провале (ffmpeg, диск, служба, Ctrl+C) оставляло пользователя без
# единого выхода. Успех — (part.1) заменена новой, (part.2)/(part.3) удалены; провал
# кодирования — все старые выходы и manifest на месте; dry_run — ничего не удалено,
# названы только (part.2)/(part.3): (part.1) новый прогон пересоздаёт. Строки dry_run
# сверяются по «: <путь>» — ASCII-части, отличной от команды ffmpeg («"<путь>"»).
d2_part_check() {   # $1 = платформа, $2 = ok|fail|dry, $3 = вывод прогона, $4 = posix|win
    local p="$1" k left="" dd="$DST" sep="/"
    if [ "$4" = "win" ]; then dd="$W_DST"; sep='\'; fi
    for k in 1 2 3; do [ -f "$DST/ov (part.$k).mp4" ] && left="$left part.$k"; done
    case "$2" in
        ok)
            assert_eq "$p, одна новая часть: (part.2)/(part.3) удалены, (part.1) на месте" " part.1" "$left"
            if [ -s "$DST/ov (part.1).mp4" ]; then pass "$p, одна новая часть: (part.1) заменена новой"; else fail "$p, одна новая часть: (part.1) заменена новой" "непустая (part.1)" "пустая — старая; вывод: $(printf '%s' "$3" | tr '\n' '|')"; fi
            assert_eq "$p, одна новая часть: manifest перечисляет её одну" "1" "$(grep -c '^output=' "$MF_DST/.ov.ffconv" 2>/dev/null)"
            ;;
        fail)
            assert_eq "$p, провал кодирования: выходы прошлого прогона на месте" " part.1 part.2 part.3" "$left"
            if [ ! -s "$DST/ov (part.1).mp4" ]; then pass "$p, провал кодирования: (part.1) прошлого прогона не подменена"; else fail "$p, провал кодирования: (part.1) прошлого прогона не подменена" "пустая (part.1)" "перезаписана"; fi
            assert_eq "$p, провал кодирования: manifest прошлого прогона не тронут" "5" "$(grep -c '^output=' "$MF_DST/.ov.ffconv" 2>/dev/null)"
            ;;
        dry)
            assert_eq "$p dry_run, одна новая часть: ничего не удалено" " part.1 part.2 part.3" "$left"
            assert_contains "$p dry_run, одна новая часть: названа (part.2)" ": $dd${sep}ov (part.2).mp4" "$3"
            assert_contains "$p dry_run, одна новая часть: названа (part.3)" ": $dd${sep}ov (part.3).mp4" "$3"
            assert_not_contains "$p dry_run, одна новая часть: пересоздаваемая (part.1) не названа" ": $dd${sep}ov (part.1).mp4" "$3"
            ;;
    esac
}
d2_incomplete_check() {   # $1 = платформа, $2 = вывод прогона
    if [ -f "$DST/ov (part.9).mp4" ]; then pass "$1 overwrite=no, прежние настройки: прочие выходы manifest не удалены"; else fail "$1 overwrite=no, прежние настройки: прочие выходы manifest не удалены" "есть ov (part.9).mp4" "удалён"; fi
    if [ -f "$DST/ov.mp4" ]; then pass "$1 overwrite=no, прежние настройки: пропавший выход перекодирован"; else fail "$1 overwrite=no, прежние настройки: пропавший выход перекодирован" "есть ov.mp4" "нет; вывод: $(printf '%s' "$2" | tr '\n' '|')"; fi
}

# --- SH ---
d2_setup posix
run_capture 'overwrite_existing="yes"' 'dry_run="yes"'
d2_check "SH" dry "$OUT_TEXT"
run_capture 'overwrite_existing="yes"'
d2_check "SH" real "$OUT_TEXT"
d2_setup posix
mkdir -p "$MF_DST/.ov.ffconv.tmp"
run_capture 'dry_run="no"; overwrite_existing="yes"; format_files_in="mp4"'
assert_file_exists "SH: ошибка manifest сохраняет старую часть" "$DST/ov (part.3).mp4"
assert_contains "SH: ошибка manifest видна" "Не удалось записать manifest" "$OUT_TEXT"
assert_contains "SH: старый manifest сохранён" "settings=old" "$(cat "$MF_DST/.ov.ffconv")"
rmdir "$MF_DST/.ov.ffconv.tmp"
d2_inplace posix
run_capture 'folder_sources="$D2_IP"' 'folder_destination="$D2_IP"' 'start_coding=":+:00-00-10"' 'overwrite_existing="yes"' 'format_files_in="mp4"'
assert_eq "SH in-place: входной файл, перечисленный в manifest, не удалён" "ORIGINAL" "$(cat "$D2_IP/ip.mp4" 2>/dev/null)"
if log_has "-c:v libx264"; then pass "SH in-place: вход перекодирован"; else fail "SH in-place: вход перекодирован" "ffmpeg вызван" "нет"; fi
d2_setup posix
run_capture 'dry_run="yes"'
d2_check "SH overwrite=no" dry "$OUT_TEXT"
run_capture
d2_check "SH overwrite=no" real "$OUT_TEXT"
d2_incomplete_setup posix
run_capture
d2_incomplete_check "SH" "$OUT_TEXT"
d2_skip_setup posix
run_capture
d2_skip_check "SH"
d2_setup posix
run_capture 'overwrite_existing="yes"' 'start_coding=":+:00-00-10"' 'dry_run="yes"'
d2_part_check "SH" dry "$OUT_TEXT" posix
assert_contains "SH dry_run: строка говорит, что удаление — после успеха" "после успешного кодирования был бы удалён выход прошлого прогона: $DST/ov (part.2).mp4" "$OUT_TEXT"
run_capture 'overwrite_existing="yes"' 'start_coding=":+:00-00-10"' 'export MOCK_FFMPEG_FAIL=1'
d2_part_check "SH" fail "$OUT_TEXT" posix
run_capture 'overwrite_existing="yes"' 'start_coding=":+:00-00-10"'
d2_part_check "SH" ok "$OUT_TEXT" posix
# Manifest с CRLF-концами (так его пишут .ps1 и .cmd): `state=complete\r` .sh не
# узнавал, и законченный manifest для него не был законченным никогда. Обесцененный
# (settings=old) — хвост убирается, то есть пути выходов прочитаны без `\r`.
d2_setup posixcrlf
run_capture
d2_check "SH overwrite=no, manifest с CRLF" real "$OUT_TEXT"
# Действительный (только что записан .sh), переведённый в CRLF, — пропуск: и
# state=complete, и пути выходов (их наличие сверяется) прочитаны без `\r`. Выход
# перечислен под другим именем, базового нет — пропуск решает manifest, а не F7.
# Встроенными средствами bash: `sed -i` без суффикса и `\r` в замене BSD sed не знает.
mv "$DST/ov.mp4" "$DST/ov (part.1).mp4"
D2_CRLF=""
while IFS= read -r _l || [ -n "$_l" ]; do
    case "$_l" in output=*ov.mp4) _l="${_l%ov.mp4}ov (part.1).mp4" ;; esac
    D2_CRLF="$D2_CRLF$_l"$'\r\n'
done < "$MF_DST/.ov.ffconv"
printf '%s' "$D2_CRLF" > "$MF_DST/.ov.ffconv"
run_capture
if log_has "-c:v libx264"; then fail "SH: законченный manifest с CRLF — файл пропущен" "ffmpeg не вызван" "перекодирован; вывод: $(printf '%s' "$OUT_TEXT" | tr '\n' '|')"; else pass "SH: законченный manifest с CRLF — файл пропущен"; fi

# --- PS1 (настоящий воркер, мок ffmpeg.cmd) ---
d2_ps1() {   # $1 = source, $2 = destination (Windows-пути), дальше — PS-присваивания
    local src="$1" dst="$2"; shift 2
    D2_OUT=$(MOCK_FFMPEG_ENCODERS="" MOCK_FFMPEG_LOG="$(cygpath -w "$WORK/mock_d2.log")" \
    "$_ps_bin" -NoProfile -NonInteractive -Command "
\$ErrorActionPreference='Continue'
\$folder_sources='$src'; \$folder_destination='$dst'
\$ffmpeg='$(cygpath -w "$MOCKS_DIR/ffmpeg.cmd")'; \$ffprobe=\$ffmpeg
\$audio_codec=':+:aac'; \$audio_number_channels=':-:2'; \$audio_bitrate=':-:128'
\$audio_sampling_rate=':-:44100'; \$audio_normalize=':-:loudnorm'
\$video_codec=':+:libx264'; \$video_resolution=':-:1280x720'; \$video_bitrate=':-:2000'
\$video_number_frames=':-:25'; \$video_rotation=':-:2'; \$video_subtitles=':-:burn'
\$video_quality=':+:23'; \$keep_aspect_ratio=':+:yes'; \$output_container=':+:mp4'
\$multithreads=':-:4'; \$parallel_files=':-:2'
\$hw_accel=':-:nvidia'; \$gpu_preset=':-:p5'; \$gpu_tune=':-:hq'; \$gpu_rc=':-:vbr'
\$playback_speed=':-:1.0'; \$start_coding=':-:01-00-00'; \$length_coding=':-:00-05-00'
\$split_by_silence='no'; \$silence_duration='2.0'; \$silence_threshold='-30dB'
\$save_old_extension='no'; \$format_files_in='mp4'
\$subtitles_style=''; \$dry_run='no'; \$enable_log='no'; \$log_file=''
\$audio_only='no'; \$merge_files='no'; \$create_frame='no'
\$copy_codecs='no'; \$extract_audio_copy='no'; \$overwrite_existing='yes'
$*
. '$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")'
" 2>&1 < /dev/null)
}
if [ -z "$_ps_ok" ] || [ -z "$_ps_bin" ]; then
    skip_required "PS1: D2 — очистка по manifest" "нужен Windows PowerShell (мок ffmpeg — .cmd)"
else
    d2_setup win
    d2_ps1 "$W_IN" "$W_DST" "\$dry_run='yes'"
    d2_check "PS1" dry "$D2_OUT"
    d2_ps1 "$W_IN" "$W_DST"
    d2_check "PS1" real "$D2_OUT"
    d2_inplace win
    # Мок ffmpeg.cmd на информационном `-i вход` вход не трогает, поэтому содержимое —
    # улика; лог (UTF-8) дополнительно показывает, что удаление входа не начиналось.
    rm -f "$WORK/d2_ps1.log"
    d2_ps1 "$W_IP" "$W_IP" "\$start_coding=':+:00-00-10'" "; \$enable_log='yes'; \$log_file='$(cygpath -w "$WORK/d2_ps1.log")'"
    assert_eq "PS1 in-place: входной файл, перечисленный в manifest, не удалён и не изменён" "ORIGINAL" "$(cat "$D2_IP/ip.mp4" 2>/dev/null)"
    assert_not_contains "PS1 in-place: вход, перечисленный в manifest, не удалялся" "Удаление выхода прошлого прогона" "$(cat "$WORK/d2_ps1.log" 2>/dev/null)"
    assert_contains "PS1 in-place: лог записан (проверка выше не пустая)" "Кодирование" "$(cat "$WORK/d2_ps1.log" 2>/dev/null)"
    if [ -f "$D2_IP/ip (part.1).mp4" ]; then pass "PS1 in-place: вход перекодирован"; else fail "PS1 in-place: вход перекодирован" "есть ip (part.1).mp4" "нет; вывод: $(printf '%s' "$D2_OUT" | tr '\n' '|')"; fi
    d2_setup win
    d2_ps1 "$W_IN" "$W_DST" "\$overwrite_existing='no'; \$dry_run='yes'"
    d2_check "PS1 overwrite=no" dry "$D2_OUT"
    d2_ps1 "$W_IN" "$W_DST" "\$overwrite_existing='no'"
    d2_check "PS1 overwrite=no" real "$D2_OUT"
    mv "$MF_DST/.ov.ffconv" "$DST/.ov.ffconv"
    d2_ps1 "$W_IN" "$W_DST" "\$overwrite_existing='no'"
    assert_file_exists "PS1: готовый manifest перенесён" "$MF_DST/.ov.ffconv"
    if [ -e "$DST/.ov.ffconv" ]; then fail "PS1: папка назначения очищена" "нет старого manifest" "остался"; else pass "PS1: папка назначения очищена"; fi
    d2_incomplete_setup win
    d2_ps1 "$W_IN" "$W_DST" "\$overwrite_existing='no'"
    d2_incomplete_check "PS1" "$D2_OUT"
    d2_skip_setup win
    d2_ps1 "$W_IN" "$W_DST" "\$overwrite_existing='no'"
    d2_skip_check "PS1"
    d2_setup win
    d2_ps1 "$W_IN" "$W_DST" "\$start_coding=':+:00-00-10'; \$dry_run='yes'"
    d2_part_check "PS1" dry "$D2_OUT" win
    d2_ps1 "$W_IN" "$W_DST" "\$start_coding=':+:00-00-10'; \$env:MOCK_FFMPEG_FAIL='1'"
    d2_part_check "PS1" fail "$D2_OUT" win
    d2_ps1 "$W_IN" "$W_DST" "\$start_coding=':+:00-00-10'"
    d2_part_check "PS1" ok "$D2_OUT" win
    d2_setup win
    mkdir -p "$MF_DST/.ov.ffconv.tmp"
    d2_ps1 "$W_IN" "$W_DST"
    assert_file_exists "PS1: ошибка manifest сохраняет старую часть" "$DST/ov (part.3).mp4"
    assert_contains "PS1: ошибка manifest видна" "Не удалось записать manifest" "$D2_OUT"
    assert_contains "PS1: старый manifest сохранён" "settings=old" "$(cat "$MF_DST/.ov.ffconv")"
    rmdir "$MF_DST/.ov.ffconv.tmp"
    # Метка языка meta — на sidecar (паритет с .sh): -map 0 кладёт встроенные субтитры первыми.
    MS_DIR="$WORK/ms_ps1"; rm -rf "$MS_DIR"; mkdir -p "$MS_DIR/in" "$MS_DIR/out"
    : > "$MS_DIR/in/sm.mp4"; printf '1\n00:00:00,000 --> 00:00:01,000\nX\n' > "$MS_DIR/in/sm.srt"
    rm -f "$WORK/mock_d2.log"
    d2_ps1 "$(cygpath -w "$MS_DIR/in")" "$(cygpath -w "$MS_DIR/out")" "\$video_subtitles=':+:meta'; \$output_container=':+:mkv'; \$env:MOCK_FFMPEG_SUBS='2'"
    assert_contains "PS1 meta, 2 встроенные дорожки → метка на третьей (sidecar)" "-metadata:s:s:2 language=rus" "$(cat "$WORK/mock_d2.log" 2>/dev/null)"
    rm -rf "$MS_DIR"
    # Сверка путей очистки — по Get-CollisionKey, как в .sh: на Linux старый X.mp4 и
    # новый x.mp4 — разные файлы, и X.mp4 обязан уйти. На NTFS двух таких файлов не
    # бывает, поэтому — сами функции воркера (разбор AST), $IsLinux и Test-Path подменены.
    _mo_ps="$(mktemp_suffix "${TMPDIR:-/tmp}/purge_ck_" .ps1)"
    cat > "$_mo_ps" <<'PSEOF'
param([string]$Worker, [string]$StateModule)
. $StateModule
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Worker, [ref]$null, [ref]$null)
foreach ($name in 'Get-CanonPath', 'Get-CollisionKey', 'New-CollisionMap', 'Remove-ManifestOutputs') {
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { Write-Output "NOFUNC=$name"; exit 1 }
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Test-Path { return $true }
function Log-Msg { param([string]$Level, [string]$Msg) Write-Output "LOG=$Msg" }
$dry_run = 'yes'
function Purge { Remove-ManifestOutputs -OldOutputs @('C:\out\X.mp4') -OutputDirectory 'C:\out' -Source 'C:\in\a.avi' -Ext 'mp4' -NewOutputs @('C:\out\x.mp4') }
Write-Output ("WIN=" + ((Purge) -join '|'))
$IsLinux = $true
Write-Output ("LINUX=" + ((Purge) -join '|'))
PSEOF
    _mo_out="$("$_ps_bin" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$(cygpath -w "$_mo_ps")" \
        -Worker "$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")" \
        -StateModule "$(cygpath -w "$PROJECT_DIR/ffmpeg/state_paths.ps1")" 2>&1 | tr -d '\r')"
    rm -f "$_mo_ps"
    assert_contains "PS1 очистка, Windows: X.mp4 и x.mp4 — один выход, не удаляется" "WIN=" "$_mo_out"
    assert_not_contains "PS1 очистка, Windows: удаление не названо" "WIN=LOG=" "$_mo_out"
    assert_contains "PS1 очистка, Linux: старый X.mp4 при новом x.mp4 удаляется" 'LINUX=LOG=[DRY-RUN]' "$_mo_out"
fi

# --- CMD (настоящий script.cmd, мок ffmpeg.exe) ---
# Мок обязан быть exe: script.cmd зовёт "!ffmpeg!" без call, а батник без call
# обрывает вызывающий скрипт. Выход создаётся, когда последний аргумент — -y.
# MOCK_FFMPEG_BROKEN — проверка валидности выхода (-f null) проваливается.
if ! cmd //c "exit 0" >/dev/null 2>&1 || [ -z "$_ps_bin" ]; then
    skip_required "CMD: D2 — очистка по manifest" "нужны cmd.exe и PowerShell (сборка мока)"
else
    D2_BIN="$WORK/d2bin"; mkdir -p "$D2_BIN"
    cat > "$D2_BIN/mock.cs" << 'CSEOF'
public class M {
    public static int Main(string[] a) {
        // Metadata deliberately precedes the real audio stream.
        System.Console.Error.WriteLine("    title: Audio: not_a_stream");
        System.Console.Error.WriteLine("  Duration: 00:00:10.00, start: 0.000000, bitrate: 1000 kb/s");
        string log = System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_LOG");
        if (log != null) System.IO.File.AppendAllText(log, string.Join(" ", a) + System.Environment.NewLine);
        string ac = System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_AUDIO_CODEC");
        if (ac != null) System.Console.Error.WriteLine("    Stream #0:1(und): Audio: " + ac + ", 48000 Hz, stereo, fltp, 128 kb/s");
        int ns = 0; int.TryParse(System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_SUBS") ?? "0", out ns);
        for (int i = 0; i < ns; i++) System.Console.Error.WriteLine("    Stream #0:" + (i + 2) + "(eng): Subtitle: subrip");
        if (System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_BROKEN") != null && System.Array.IndexOf(a, "null") >= 0) return 1;
        bool encode = a.Length > 1 && (a[a.Length - 1] == "-y" || a[a.Length - 1] == "-n");
        if (System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_FAIL") != null && encode) return 1;
        if (encode) System.IO.File.WriteAllText(a[a.Length - 2], "MOCK");
        if (a.Length > 1 && a[a.Length - 1].EndsWith(".png")) System.IO.File.WriteAllText(a[a.Length - 1].Replace("%05d", "00001").Replace("%%", "%"), "MOCK");
        return 0;
    }
}
CSEOF
    "$_ps_bin" -NoProfile -Command "Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath '$(cygpath -w "$D2_BIN/mock.cs")') -OutputAssembly '$(cygpath -w "$D2_BIN/ffmpeg.exe")' -OutputType ConsoleApplication" >/dev/null 2>&1
    if [ ! -f "$D2_BIN/ffmpeg.exe" ]; then
        skip_required "CMD: D2 — очистка по manifest" "не удалось собрать мок ffmpeg.exe (Add-Type)"
    else
        d2_cmd() {   # $1 = source, $2 = destination (Windows-пути), $3 = доп. set-строки
            local w="$WORK/d2_run.cmd" v
            {
                echo "@echo off"; echo "chcp 65001 >nul 2>&1"
                echo "set \"ffmpeg=$(cygpath -w "$D2_BIN/ffmpeg.exe")\""
                echo "set \"folder_sources=$1\""; echo "set \"folder_destination=$2\""
                for v in audio_only=no merge_files=no create_frame=no copy_codecs=no extract_audio_copy=no \
                    overwrite_existing=yes audio_codec=:+:aac audio_number_channels=:-:2 audio_bitrate=:-:128 \
                    audio_sampling_rate=:-:48000 audio_normalize=:-:loudnorm video_codec=:+:libx264 \
                    video_resolution=:-:1280x720 video_bitrate=:-:3000 video_number_frames=:-:30 \
                    video_rotation=:-:2 video_subtitles=:-:burn video_quality=:+:23 keep_aspect_ratio=:+:yes \
                    output_container=:+:mp4 multithreads=:-:4 parallel_files=:-:2 hw_accel=:-:intel \
                    gpu_preset=:-:p5 gpu_tune=:-:hq gpu_rc=:-:vbr playback_speed=:-:1.0 \
                    start_coding=:-:01-00-00 length_coding=:-:00-05-00 split_by_silence=no \
                    silence_duration=2.0 silence_threshold=-30dB save_old_extension=no format_files_in=mp4 \
                    subtitles_style= dry_run=no enable_log=no log_file=; do
                    echo "set \"$v\""
                done
                printf '%s\n' "$3"
                echo "call \"$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd")\""
            } | sed 's/$/\r/' > "$w"
            D2_OUT=$(cmd //c "$(cygpath -w "$w")" < /dev/null 2>&1)
        }
        d2_setup win
        d2_cmd "$W_IN" "$W_DST" 'set "dry_run=yes"'
        d2_check "CMD" dry "$D2_OUT"
        d2_cmd "$W_IN" "$W_DST" ''
        d2_check "CMD" real "$D2_OUT"
        d2_inplace win
        d2_cmd "$W_IP" "$W_IP" 'set "start_coding=:+:00-00-10"'
        assert_eq "CMD in-place: входной файл, перечисленный в manifest, не удалён" "ORIGINAL" "$(cat "$D2_IP/ip.mp4" 2>/dev/null)"
        if [ -f "$D2_IP/ip (part.1).mp4" ]; then pass "CMD in-place: вход перекодирован"; else fail "CMD in-place: вход перекодирован" "есть ip (part.1).mp4" "нет; вывод: $(printf '%s' "$D2_OUT" | tr '\n' '|')"; fi
        d2_setup win
        d2_cmd "$W_IN" "$W_DST" $'set "overwrite_existing=no"\nset "dry_run=yes"'
        d2_check "CMD overwrite=no" dry "$D2_OUT"
        d2_cmd "$W_IN" "$W_DST" 'set "overwrite_existing=no"'
        d2_check "CMD overwrite=no" real "$D2_OUT"
        d2_incomplete_setup win
        d2_cmd "$W_IN" "$W_DST" 'set "overwrite_existing=no"'
        d2_incomplete_check "CMD" "$D2_OUT"
        d2_skip_setup win
        d2_cmd "$W_IN" "$W_DST" 'set "overwrite_existing=no"'
        d2_skip_check "CMD"
        d2_setup win
        d2_cmd "$W_IN" "$W_DST" $'set "start_coding=:+:00-00-10"\nset "dry_run=yes"'
        d2_part_check "CMD" dry "$D2_OUT" win
        d2_cmd "$W_IN" "$W_DST" $'set "start_coding=:+:00-00-10"\nset "MOCK_FFMPEG_FAIL=1"'
        d2_part_check "CMD" fail "$D2_OUT" win
        d2_cmd "$W_IN" "$W_DST" 'set "start_coding=:+:00-00-10"'
        d2_part_check "CMD" ok "$D2_OUT" win
        d2_setup win
        mkdir -p "$MF_DST/.ov.ffconv.tmp"
        d2_cmd "$W_IN" "$W_DST"
        assert_file_exists "CMD: ошибка manifest сохраняет старую часть" "$DST/ov (part.3).mp4"
        assert_contains "CMD: ошибка manifest видна" "Не удалось записать manifest" "$D2_OUT"
        assert_contains "CMD: старый manifest сохранён" "settings=old" "$(cat "$MF_DST/.ov.ffconv")"
        rmdir "$MF_DST/.ov.ffconv.tmp"
        d2_setup win
        printf 'state=complete\r\n' > "$MF_DST/.ov.ffconv.tmp"
        d2_cmd "$W_IN" "$W_DST" "attrib +R \"$W_MF_DST\\.ov.ffconv.tmp\""
        cmd //c attrib -R "$W_MF_DST\\.ov.ffconv.tmp" > /dev/null 2>&1
        assert_file_exists "CMD: readonly manifest сохраняет старую часть" "$DST/ov (part.3).mp4"
        assert_contains "CMD: readonly manifest — явный отказ" "Не удалось записать manifest" "$D2_OUT"
        assert_contains "CMD: readonly manifest не подменяет старый" "settings=old" "$(cat "$MF_DST/.ov.ffconv")"
        # Битый выход, который не удаляется (только чтение; так же — открытый в плеере):
        # del печатал ошибку, ворота «выхода нет» оставались закрыты, и битый файл
        # молча засчитывался в «пропущено». SH и PS1 после удаления кодируют всегда —
        # провал виден на публикации. Признак — вызов кодирования в логе мока.
        RO_SRC="$WORK/rosrc"; RO_DST="$WORK/rodst"; mkdir -p "$RO_SRC" "$RO_DST"
        : > "$RO_SRC/ro.mp4"; printf 'BROKEN' > "$RO_DST/ro.mp4"
        cmd //c "attrib +r $(cygpath -w "$RO_DST/ro.mp4")" >/dev/null 2>&1
        RO_LOG="$WORK/ro_mock.log"; rm -f "$RO_LOG"
        d2_cmd "$(cygpath -w "$RO_SRC")" "$(cygpath -w "$RO_DST")" \
            $'set "overwrite_existing=no"\nset "MOCK_FFMPEG_BROKEN=1"\nset "MOCK_FFMPEG_LOG='"$(cygpath -w "$RO_LOG")"'"'
        if grep -qF -- "-c:v libx264" "$RO_LOG" 2>/dev/null; then pass "CMD: неудаляемый битый выход перекодируется, а не пропускается"
        else fail "CMD: неудаляемый битый выход перекодируется, а не пропускается" "вызов кодирования" "нет; вывод: $(printf '%s' "$D2_OUT" | tr '\n' '|')"; fi
        cmd //c "attrib -r $(cygpath -w "$RO_DST/ro.mp4")" >/dev/null 2>&1
        rm -rf "$RO_SRC" "$RO_DST" "$RO_LOG"
        # S15. Manifest с LF-концами (так его пишет .sh): findstr /x строку state=complete
        # с одним LF не находил, и законченный manifest для CMD не был законченным никогда.
        # Обесцененный (settings=old) — хвост прошлого прогона убирается.
        d2_setup winlf
        d2_cmd "$W_IN" "$W_DST" 'set "overwrite_existing=no"'
        d2_check "CMD overwrite=no, manifest с LF" real "$D2_OUT"
        # Действительный (подпись — из manifest, только что записанного CMD), переведённый
        # в LF. Выход перечислен под другим именем, базового нет — пропуск решает manifest.
        mv "$DST/ov.mp4" "$DST/ov (part.1).mp4"
        sed -i -e 's/\r$//' -e 's/ov\.mp4$/ov (part.1).mp4/' "$MF_DST/.ov.ffconv"
        mv "$MF_DST/.ov.ffconv" "$DST/.ov.ffconv"
        d2_cmd "$W_IN" "$W_DST" 'set "overwrite_existing=no"'
        if [ ! -f "$DST/ov.mp4" ]; then pass "CMD: законченный manifest с LF — файл пропущен"; else fail "CMD: законченный manifest с LF — файл пропущен" "ov.mp4 не создан" "перекодирован; вывод: $(printf '%s' "$D2_OUT" | tr '\n' '|')"; fi
        assert_file_exists "CMD: готовый manifest перенесён" "$MF_DST/.ov.ffconv"
        if [ -e "$DST/.ov.ffconv" ]; then fail "CMD: папка назначения очищена" "нет старого manifest" "остался"; else pass "CMD: папка назначения очищена"; fi
        # S13. F12 в CMD сверял %~f: длинное и 8.3-написание одного каталога давали
        # «разные» пути, и in-place с destination в 8.3-форме источника (или наоборот)
        # не отклонялся. Маркер — ASCII-часть строки FAIL: «[FAIL] same.mp4:».
        F12_DIR="$WORK/Long Dir F12"; mkdir -p "$F12_DIR"; printf 'ORIGINAL' > "$F12_DIR/same.mp4"
        W_F12_LONG=$(cygpath -w "$F12_DIR"); W_F12_SHORT=$(cygpath -d "$F12_DIR")
        if [ "$W_F12_SHORT" = "$W_F12_LONG" ]; then
            skip "CMD F12: длинный и 8.3-путь одного каталога" "на томе нет 8.3-имён"
        else
            d2_cmd "$W_F12_LONG" "$W_F12_SHORT" ''
            assert_contains "CMD F12: destination — 8.3-форма каталога источника → FAIL" "[FAIL] same.mp4:" "$D2_OUT"
            d2_cmd "$W_F12_SHORT" "$W_F12_LONG" ''
            assert_contains "CMD F12: source — 8.3-форма каталога назначения → FAIL" "[FAIL] same.mp4:" "$D2_OUT"
            assert_eq "CMD F12: оригинал не тронут" "ORIGINAL" "$(cat "$F12_DIR/same.mp4" 2>/dev/null)"
        fi
        rm -rf "$F12_DIR"
        # S16. «Назначение внутри источника» сверяло %~f — тот же класс, что F12: при
        # destination в 8.3-форме подкаталога источника (или source в 8.3-форме) прошлый
        # выход old.mp4 в destination становился входом и уезжал в "Out Sub\Out Sub".
        DI_DIR="$WORK/Long Dir DI"
        di_setup() { rm -rf "$DI_DIR"; mkdir -p "$DI_DIR/Out Sub"; : > "$DI_DIR/a.mp4"; printf 'OLD' > "$DI_DIR/Out Sub/old.mp4"; }
        di_check() {   # $1 = название сценария
            assert_contains "CMD $1: прошлый выход в destination пропущен" "[SKIP]" "$D2_OUT"
            if [ ! -e "$DI_DIR/Out Sub/Out Sub" ]; then pass "CMD $1: выход не перекодирован по кругу"; else fail "CMD $1: выход не перекодирован по кругу" "нет Out Sub/Out Sub" "создан; вывод: $(printf '%s' "$D2_OUT" | tr '\n' '|')"; fi
            if [ -f "$DI_DIR/Out Sub/a.mp4" ]; then pass "CMD $1: вход источника закодирован"; else fail "CMD $1: вход источника закодирован" "есть Out Sub/a.mp4" "нет"; fi
        }
        di_setup
        W_DI_LONG=$(cygpath -w "$DI_DIR"); W_DI_SHORT=$(cygpath -d "$DI_DIR")
        W_DIO_LONG=$(cygpath -w "$DI_DIR/Out Sub"); W_DIO_SHORT=$(cygpath -d "$DI_DIR/Out Sub")
        if [ "$W_DI_SHORT" = "$W_DI_LONG" ] || [ "$W_DIO_SHORT" = "$W_DIO_LONG" ]; then
            skip "CMD: destination внутри источника, длинный и 8.3-путь" "на томе нет 8.3-имён"
        else
            d2_cmd "$W_DI_LONG" "$W_DIO_SHORT" ''
            di_check "destination внутри source в 8.3-форме"
            di_setup
            d2_cmd "$W_DI_SHORT" "$W_DIO_LONG" ''
            di_check "source в 8.3-форме, destination внутри"
        fi
        rm -rf "$DI_DIR"
        # S18. dry_run оставляет на месте выход, который настоящий прогон убрал бы, и CMD
        # пропускал файл, а SH/PS1 показывают команду кодирования: битый выход при
        # overwrite=no и любой существующий при overwrite=yes. Выход не трогается.
        DR_IN="$WORK/dr_in"; DR_OUT="$WORK/dr_out"
        rm -rf "$DR_IN" "$DR_OUT"; mkdir -p "$DR_IN" "$DR_OUT"; : > "$DR_IN/dr.mp4"
        W_DR_IN=$(cygpath -w "$DR_IN"); W_DR_OUT=$(cygpath -w "$DR_OUT")
        printf 'BROKEN' > "$DR_OUT/dr.mp4"
        d2_cmd "$W_DR_IN" "$W_DR_OUT" $'set "overwrite_existing=no"\nset "dry_run=yes"\nset "MOCK_FFMPEG_BROKEN=1"'
        assert_contains "CMD dry_run, битый выход: назван" "dr.mp4" "$D2_OUT"
        assert_contains "CMD dry_run, битый выход: команда кодирования показана" "-c:v libx264" "$D2_OUT"
        assert_eq "CMD dry_run, битый выход: файл не тронут" "BROKEN" "$(cat "$DR_OUT/dr.mp4" 2>/dev/null)"
        printf 'MOCK' > "$DR_OUT/dr.mp4"
        d2_cmd "$W_DR_IN" "$W_DR_OUT" $'set "overwrite_existing=no"\nset "dry_run=yes"'
        assert_not_contains "CMD dry_run, валидный выход, overwrite=no: пропущен" "-c:v libx264" "$D2_OUT"
        d2_cmd "$W_DR_IN" "$W_DR_OUT" 'set "dry_run=yes"'
        assert_contains "CMD dry_run, overwrite=yes: команда кодирования показана" "-c:v libx264" "$D2_OUT"
        assert_eq "CMD dry_run, overwrite=yes: файл не тронут" "MOCK" "$(cat "$DR_OUT/dr.mp4" 2>/dev/null)"
        rm -rf "$DR_IN" "$DR_OUT"
        # Метка языка meta — на sidecar (паритет с .sh/.ps1): -map 0 кладёт встроенные
        # субтитры первыми, и s:s:0 метил первую из них.
        CX_IN="$WORK/cx_in"; CX_OUT="$WORK/cx_out"; CX_LOG="$WORK/cx_mock.log"
        cx_reset() { rm -rf "$CX_IN" "$CX_OUT" "$CX_LOG"; mkdir -p "$CX_IN" "$CX_OUT"; }
        W_CX_IN=$(cygpath -w "$CX_IN"); W_CX_OUT=$(cygpath -w "$CX_OUT"); W_CX_LOG=$(cygpath -w "$CX_LOG")
        cx_reset; : > "$CX_IN/sm.mp4"; printf '1\r\n00:00:00,000 --> 00:00:01,000\r\nX\r\n' > "$CX_IN/sm.srt"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" $'set "video_subtitles=:+:meta"\nset "output_container=:+:mkv"\nset "MOCK_FFMPEG_SUBS=2"\nset "MOCK_FFMPEG_LOG='"$W_CX_LOG"'"'
        assert_contains "CMD meta, 2 встроенные дорожки → метка на третьей (sidecar)" "-metadata:s:s:2 language=rus" "$(cat "$CX_LOG" 2>/dev/null)"
        # Кодек при извлечении звука — первое слово после «Audio: », как в .sh/.ps1:
        # подстрока «Audio: aac» принимала и aac_latm (выход .m4a вместо .mka).
        for _ac in aac:m4a aac_latm:mka pcm_s16le:wav mp3:mp3; do
            cx_reset; : > "$CX_IN/ea.mp4"
            d2_cmd "$W_CX_IN" "$W_CX_OUT" $'set "extract_audio_copy=yes"\nset "MOCK_FFMPEG_AUDIO_CODEC='"${_ac%%:*}"'"'
            if [ -f "$CX_OUT/ea.${_ac##*:}" ]; then pass "CMD extract: ${_ac%%:*} → .${_ac##*:}"
            else fail "CMD extract: ${_ac%%:*} → .${_ac##*:}" "ea.${_ac##*:}" "$(ls "$CX_OUT")"; fi
        done
        # Каталог кадров с чужими файлами не сносится (паритет с .sh/.ps1): при in-place
        # clip.mp4 рядом с пользовательским clip\ тот раньше вычищался молча.
        cx_reset; : > "$CX_IN/fr.mp4"; mkdir -p "$CX_OUT/fr"; printf 'USER' > "$CX_OUT/fr/notes.txt"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" 'set "create_frame=yes"'
        assert_contains "CMD кадры: занятый каталог — FAIL" "[FAIL] fr:" "$D2_OUT"
        assert_eq "CMD кадры: чужой файл не тронут" "USER" "$(cat "$CX_OUT/fr/notes.txt" 2>/dev/null)"
        # Свой частичный каталог (маркер .frames_partial) пересоздаётся.
        cx_reset; : > "$CX_IN/fr.mp4"; mkdir -p "$CX_OUT/fr"; : > "$CX_OUT/fr/.frames_partial"; : > "$CX_OUT/fr/fr_00001.png"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" 'set "create_frame=yes"'
        if [ -f "$CX_OUT/fr/.frames_complete" ] && [ ! -e "$CX_OUT/fr/.frames_partial" ] && [ "$(cat "$CX_OUT/fr/fr_00001.png")" = MOCK ]; then
            pass "CMD кадры: свой частичный каталог пересоздан, маркер завершения есть"
        else fail "CMD кадры: свой частичный каталог пересоздан" ".frames_complete без .frames_partial и старых кадров" "$(ls -A "$CX_OUT/fr" 2>/dev/null | tr '\n' ' ')"; fi
        printf '2 1\n' > "$CX_OUT/fr/.frames_complete"
        printf stale > "$CX_OUT/fr/fr_00002.png"
        printf keep > "$CX_OUT/fr/fr_00042.png"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" 'set "create_frame=yes"'
        assert_eq "CMD кадры: посторонний PNG не удалён" keep "$(cat "$CX_OUT/fr/fr_00042.png" 2>/dev/null)"
        if [ ! -e "$CX_OUT/fr/fr_00002.png" ]; then pass "CMD кадры: удалён хвост прошлого набора"; else fail "CMD кадры: удалён хвост прошлого набора" "нет" "остался"; fi
        printf current > "$CX_OUT/fr/fr_00001.png"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" $'set "create_frame=yes"\nset "overwrite_existing=no"'
        assert_eq "CMD кадры: чужой PNG не приводит к перезаписи набора" current "$(<"$CX_OUT/fr/fr_00001.png")"
        # '%' из имени в шаблоне image2 удваивается (как в .sh/.ps1): «50% off_%05d.png»
        # ffmpeg отвергает — «% o» не спецификатор, — и кадры не извлекались.
        cx_reset; : > "$CX_IN/50% off.mp4"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" $'set "create_frame=yes"\nset "MOCK_FFMPEG_LOG='"$W_CX_LOG"'"'
        assert_contains "CMD кадры: '%' имени удвоен в шаблоне image2" '50%% off_%05d.png' "$(cat "$CX_LOG" 2>/dev/null)"
        # dry_run + overwrite_existing=yes при готовом выходе извлечения: команда, как в
        # .sh/.ps1, а не «пропущено» (del при dry_run не выполняется, и ворота «выхода
        # нет» оставались закрыты). Выход не трогается; без overwrite — пропуск.
        cx_reset; : > "$CX_IN/ea.mp4"; printf 'OLD' > "$CX_OUT/ea.m4a"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" $'set "extract_audio_copy=yes"\nset "dry_run=yes"\nset "MOCK_FFMPEG_AUDIO_CODEC=aac"'
        assert_contains "CMD dry_run, extract, overwrite=yes: команда показана" "-vn -c:a copy" "$D2_OUT"
        assert_eq "CMD dry_run, extract: готовый выход не тронут" "OLD" "$(cat "$CX_OUT/ea.m4a" 2>/dev/null)"
        d2_cmd "$W_CX_IN" "$W_CX_OUT" $'set "extract_audio_copy=yes"\nset "dry_run=yes"\nset "overwrite_existing=no"\nset "MOCK_FFMPEG_AUDIO_CODEC=aac"'
        assert_not_contains "CMD dry_run, extract, overwrite=no: готовый выход пропущен" "-vn -c:a copy" "$D2_OUT"
        rm -rf "$CX_IN" "$CX_OUT" "$CX_LOG"
        # Источник — корень диска (source = Q:\, subst на временный каталог). norm_folder
        # оставляет '\' корня, и вычитание источника съедало ведущий разделитель подпапки:
        # выход уезжал в «...\rt_outsub\m.mp4». Карта коллизий считала так же — правятся обе.
        RT_SRC="$WORK/rt_src"; RT_OUT="$WORK/rt_out"
        rm -rf "$RT_SRC" "$RT_OUT"*; mkdir -p "$RT_SRC/sub" "$RT_OUT"; : > "$RT_SRC/sub/m.mp4"; : > "$RT_SRC/r.mp4"
        _rt_drv=""
        for _l in Q R T U V W X Y; do
            cmd //c "if exist $_l:\\ (exit 1) else (exit 0)" >/dev/null 2>&1 || continue
            cmd //c "subst $_l: $(cygpath -w "$RT_SRC")" >/dev/null 2>&1 && { _rt_drv="$_l"; break; }
        done
        if [ -z "$_rt_drv" ]; then
            skip "CMD: источник — корень диска" "subst не подключился ни на одну свободную букву"
        else
            d2_cmd "$_rt_drv:\\" "$(cygpath -w "$RT_OUT")" ''
            cmd //c "subst $_rt_drv: /d" >/dev/null 2>&1
            if [ -f "$RT_OUT/sub/m.mp4" ] && [ -f "$RT_OUT/r.mp4" ]; then pass "CMD: источник — корень диска, подпапка зеркалится внутрь destination"
            else fail "CMD: источник — корень диска, подпапка зеркалится внутрь destination" "rt_out/sub/m.mp4 и rt_out/r.mp4" "$(cd "$WORK" && ls -d rt_out* 2>/dev/null | tr '\n' ' '); вывод: $(printf '%s' "$D2_OUT" | tr '\n' '|')"; fi
            if ls -d "$RT_OUT"?* >/dev/null 2>&1; then fail "CMD: источник — корень диска, рядом с destination ничего не создано" "нет rt_out*" "$(cd "$WORK" && ls -d rt_out?* | tr '\n' ' ')"
            else pass "CMD: источник — корень диска, рядом с destination ничего не создано"; fi
        fi
        rm -rf "$RT_SRC" "$RT_OUT"*
    fi
fi
rm -rf "$D2_IP" "$D2_OTHER" "$IN/ov.mp4" "$DST"/ov* "$MF_DST/.ov.ffconv"

# ══════════════════════════════════════════════════════════════
suite "Разбиение: исходник с именем части не затирает выход другого исходника"
# ══════════════════════════════════════════════════════════════
# Длинный movie.avi и короткий movie (part.N).mkv могут дать один выход.
# Длительность ещё неизвестна карте, поэтому такие пары отклоняются заранее.
PC_IN="$WORK/part_collision/in"; PC_OUT="$WORK/part_collision/out"
mkdir -p "$PC_IN/p1" "$PC_IN/p2" "$PC_IN/p1000" "$PC_IN/elsewhere" "$PC_OUT"
: > "$PC_IN/p1/alpha.avi"; : > "$PC_IN/p1/alpha (part.1).mkv"
# Обратный порядок создания и другое расширение родителя.
: > "$PC_IN/p2/omega (part.2).avi"; : > "$PC_IN/p2/omega.mkv"
: > "$PC_IN/p1000/dotted.name.avi"; : > "$PC_IN/p1000/dotted.name (part.1000).mkv"
# Без родителя соседние part.N безопасны; разные каталоги тоже не пересекаются.
: > "$PC_IN/sibling (part.1).avi"; : > "$PC_IN/sibling (part.2).mkv"
: > "$PC_IN/remote.avi"; : > "$PC_IN/elsewhere/remote (part.1).mkv"

pc_run() {
    local platform="$1" mode="$2" src="$PC_IN" start=':-:00-00-00' old=no copy=no
    if [ "$mode" != split ]; then src="$PC_IN/p1"; fi
    case "$mode" in start0) start=':+:00-00-00' ;; old) old=yes ;; copy) copy=yes ;; esac
    case "$platform" in
        SH)
            run_capture "folder_sources=\"$src\"" "folder_destination=\"$PC_OUT\"" \
                'dry_run="yes"' 'overwrite_existing="yes"' 'length_coding=":+:00-01-00"' \
                "start_coding=\"$start\"" "save_old_extension=\"$old\"" "copy_codecs=\"$copy\""
            PC_TEXT="$OUT_TEXT" ;;
        PS1)
            d2_ps1 "$(cygpath -w "$src")" "$(cygpath -w "$PC_OUT")" \
                "\$dry_run='yes'; \$format_files_in='avi,mkv'; \$length_coding=':+:00-01-00'; \$start_coding='$start'; \$save_old_extension='$old'; \$copy_codecs='$copy'"
            PC_TEXT="$D2_OUT" ;;
        CMD)
            d2_cmd "$(cygpath -w "$src")" "$(cygpath -w "$PC_OUT")" \
                $'set "dry_run=yes"\nset "format_files_in=avi,mkv"\nset "length_coding=:+:00-01-00"\n'"set \"start_coding=$start\""$'\n'"set \"save_old_extension=$old\""$'\n'"set \"copy_codecs=$copy\""
            PC_TEXT="$D2_OUT" ;;
    esac
}
for pc_platform in SH PS1 CMD; do
    if [ "$pc_platform" = PS1 ] && { [ -z "$_ps_ok" ] || [ -z "$_ps_bin" ]; }; then continue; fi
    if [ "$pc_platform" = CMD ] && ! declare -f d2_cmd >/dev/null; then continue; fi
    pc_run "$pc_platform" split
    for pc_name in 'alpha.avi' 'alpha (part.1).mkv' 'omega.mkv' 'omega (part.2).avi' \
        'dotted.name.avi' 'dotted.name (part.1000).mkv'; do
        assert_contains "$pc_platform: $pc_name отклонён до кодирования" "$pc_name: конфликт выходов" "$PC_TEXT"
    done
    assert_contains "$pc_platform: безопасные соседи обработаны" 'sibling (part.1).mp4' "$PC_TEXT"
    assert_contains "$pc_platform: разные подпапки не конфликтуют" 'remote.mp4' "$PC_TEXT"
    for pc_mode in start0 old copy; do
        pc_run "$pc_platform" "$pc_mode"
        assert_not_contains "$pc_platform $pc_mode: нет ложного конфликта" 'Конфликт выходов' "$PC_TEXT"
        assert_contains "$pc_platform $pc_mode: команда запланирована" '[DRY-RUN]' "$PC_TEXT"
    done
done

# ══════════════════════════════════════════════════════════════
suite "F10: порядок объединения один на трёх платформах"
# ══════════════════════════════════════════════════════════════
# Порядок склейки — по коду символа ПОЛНОГО пути с '/' вместо '\'. Раньше .sh брал
# sort -z в локали пользователя, а PS1 и CMD — культурный Sort-Object: B2.mp4 и a1.mp4,
# каталоги clips\ и clips2\ склеивались в разном порядке на разных машинах. Прогоны
# настоящие, мок ffmpeg на `-f concat` копирует concat-список в выход — по нему
# и читается порядок.
M10="$WORK/m10"
mkdir -p "$M10/in/clips" "$M10/in/clips2" "$M10/in/Clips3" "$M10/sh" "$M10/ps" "$M10/cmd"
for _f in a1 B2 a-3 a_4 clips/x clips2/y Clips3/z; do printf 'v' > "$M10/in/$_f.mp4"; done
# Имя цели — первый файл того же порядка.
M10_WANT="B2.mp4 | B2.mp4 Clips3/z.mp4 a-3.mp4 a1.mp4 a_4.mp4 clips/x.mp4 clips2/y.mp4"
# «имя результата | порядок склейки» единственного выхода в каталоге $1.
merge_order() {
    local line out="" res
    for res in "$1"/*.mp4; do break; done
    [ -f "$res" ] || { printf 'нет результата в %s' "$1"; return; }
    while IFS= read -r line; do
        line="${line%$'\r'}"; line="${line#file \'}"; line="${line%\'}"
        line="${line//\\//}"; line="${line##*/in/}"
        out="${out:+$out }$line"
    done < "$res"
    printf '%s | %s' "${res##*/}" "$out"
}

cat > "$M10/ffmpeg_sh" <<'MOCKEOF'
#!/bin/bash
prev=""; list=""
for a in "$@"; do [ "$prev" = "-i" ] && list="$a"; prev="$a"; done
case " $* " in *" -f concat "*) cp "$list" "${!#}" ;; esac
exit 0
MOCKEOF
chmod +x "$M10/ffmpeg_sh"
# Локаль с «человеческой» сортировкой: прежний `sort -z` давал в ней a1 раньше B2.
run_capture 'export LC_ALL=en_US.UTF-8' "folder_sources=\"$M10/in\"" "folder_destination=\"$M10/sh\"" \
    "ffmpeg=\"$M10/ffmpeg_sh\"" 'merge_files="yes"' 'format_files_in="mp4"'
assert_eq "SH: порядок склейки ordinal" "$M10_WANT" "$(merge_order "$M10/sh")"

_win=0; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) _win=1 ;; esac
if [ "$_win" = 1 ] && command -v powershell >/dev/null 2>&1; then
    cat > "$M10/mock.cs" <<'CSEOF'
using System; using System.IO;
class M { static int Main(string[] a) {
    int f = Array.IndexOf(a, "concat");
    if (f > 0 && a[f - 1] == "-f") { int i = Array.IndexOf(a, "-i", f); File.Copy(a[i + 1], a[a.Length - 1], true); }
    return 0; } }
CSEOF
    powershell -NoProfile -Command "Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath '$(cygpath -w "$M10/mock.cs")') -OutputAssembly '$(cygpath -w "$M10/ffmpeg.exe")' -OutputType ConsoleApplication" >/dev/null 2>&1
fi
if [ -f "$M10/ffmpeg.exe" ]; then
    w_in=$(cygpath -w "$M10/in"); w_ff=$(cygpath -w "$M10/ffmpeg.exe")
    powershell -NoProfile -NonInteractive -Command "
\$ErrorActionPreference='Continue'
\$folder_sources=(Get-Item -LiteralPath '$w_in').FullName
\$folder_destination=(Get-Item -LiteralPath '$(cygpath -w "$M10/ps")').FullName
\$ffmpeg='$w_ff'; \$ffprobe='$w_ff'
\$audio_codec=':+:aac'; \$audio_number_channels=':-:2'; \$audio_bitrate=':-:128'
\$audio_sampling_rate=':-:44100'; \$audio_normalize=':-:loudnorm'
\$video_codec=':+:libx264'; \$video_resolution=':-:1280x720'; \$video_bitrate=':-:2000'
\$video_number_frames=':-:25'; \$video_rotation=':-:2'; \$video_subtitles=':-:burn'
\$video_quality=':+:23'; \$keep_aspect_ratio=':+:yes'; \$output_container=':+:mp4'
\$multithreads=':-:4'; \$parallel_files=':-:2'
\$hw_accel=':-:nvidia'; \$gpu_preset=':-:p5'; \$gpu_tune=':-:hq'; \$gpu_rc=':-:vbr'
\$playback_speed=':-:1.0'; \$start_coding=':-:01-00-00'; \$length_coding=':-:00-05-00'
\$split_by_silence='no'; \$silence_duration='2.0'; \$silence_threshold='-30dB'
\$save_old_extension='no'; \$format_files_in='mp4'
\$subtitles_style=''; \$dry_run='no'; \$enable_log='no'; \$log_file=''
\$audio_only='no'; \$merge_files='yes'; \$create_frame='no'
\$copy_codecs='no'; \$extract_audio_copy='no'; \$overwrite_existing='yes'
. '$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")'
" < /dev/null >/dev/null 2>&1
    assert_eq "PS1: порядок склейки ordinal" "$M10_WANT" "$(merge_order "$M10/ps")"

    cat > "$M10/run.cmd" <<CMDEOF
@echo off
chcp 65001 >nul 2>&1
set "ffmpeg=$w_ff"
set "folder_sources=$w_in"
set "folder_destination=$(cygpath -w "$M10/cmd")"
set "audio_only=no"
set "merge_files=yes"
set "create_frame=no"
set "copy_codecs=no"
set "extract_audio_copy=no"
set "overwrite_existing=yes"
set "audio_codec=:+:aac"
set "audio_number_channels=:+:2"
set "audio_bitrate=:+:128"
set "audio_sampling_rate=:+:48000"
set "audio_normalize=:-:loudnorm"
set "video_codec=:+:libx264"
set "video_resolution=:-:1280x720"
set "video_bitrate=:-:3000"
set "video_number_frames=:-:30"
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
set "format_files_in=mp4"
set "subtitles_style="
set "dry_run=no"
set "enable_log=no"
set "log_file=ffmpeg_convert.log"
call "$(cygpath -w "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd")"
exit /b %ERRORLEVEL%
CMDEOF
    sed -i 's/$/\r/' "$M10/run.cmd"
    M10_CMD_OUT=$(cmd //c "$(cygpath -w "$M10/run.cmd")" < /dev/null 2>&1)
    M10_GOT=$(merge_order "$M10/cmd")
    [ "$M10_GOT" = "$M10_WANT" ] || printf '%s\n' "$M10_CMD_OUT" | tail -15
    assert_eq "CMD: порядок склейки ordinal" "$M10_WANT" "$M10_GOT"
else
    skip_required "PS1/CMD: порядок склейки" "нет Windows PowerShell или не собрался мок ffmpeg.exe"
fi

# ── Cleanup ───────────────────────────────────────────────────
rm -rf "$WORK"

summary
