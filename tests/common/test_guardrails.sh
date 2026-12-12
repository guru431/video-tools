#!/bin/bash
# Тест дот-сорсит настоящий production-скрипт: переменные, которые здесь только
# присваиваются, читает он (SC2034).
# shellcheck disable=SC2034
# ============================================================
# test_guardrails.sh — статические guardrail'ы (read-only grep по исходникам).
# Ловят повторное появление опасных паттернов ДО ревью: ручная сборка argv-строки,
# temp-dir на %RANDOM%, бинарь без резолвинга рядом со скриптом, отключение TLS и т.п.
# Чистый bash, без PowerShell/cmd — идёт на любой платформе.
# ============================================================

TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"
source "$TESTS_DIR/lib/framework.sh"

YT_PS1="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v21.ps1"
YT_CMD="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v21.cmd"
YT_SH="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v21.sh"
FF_CMD="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd"

ps1="$(cat "$YT_PS1")"
ycmd="$(cat "$YT_CMD")"
ysh="$(cat "$YT_SH")"
ffcmd="$(cat "$FF_CMD")"

# ── yt-dlp PS1: единый argv-квотер, не ручная сборка строки ────────────────
suite "guardrails: yt-dlp PS1 argv/квотирование"
assert_not_contains "нет ручного \$command -join (argv)"  '$command -join'  "$ps1"
assert_contains "Quote-WinArg присутствует"               "function Quote-WinArg"  "$ps1"
assert_contains "Join-WinArgs присутствует"               "function Join-WinArgs"  "$ps1"
# ffmpeg для мержа — через резолвер \$ffmpegBin, не bare `& ffmpeg`.
assert_not_contains "нет bare '& ffmpeg @ffArgs'"         '& ffmpeg @ffArgs'  "$ps1"
assert_contains "мерж через \$ffmpegBin"                  '& $ffmpegBin @ffArgs'  "$ps1"

# ── yt-dlp CMD: GUID temp-dir, резолвер ffmpeg ────────────────────────────
suite "guardrails: yt-dlp CMD temp-dir/ffmpeg"
assert_contains "temp-dir через GUID (не голый %RANDOM%)"  "[guid]::NewGuid"  "$ycmd"
# %~dp0 снимается ДО setlocal EnableDelayedExpansion (иначе путь скрипта с «!»
# теряет эти символы, и бинарники рядом со скриптом молча игнорируются), поэтому
# дальше по файлу используется !SCRIPT_DIR!.
assert_contains "путь скрипта снят до setlocal"          'set "SCRIPT_DIR=%~dp0"'  "$ycmd"
assert_contains "ffmpeg-резолвер (рядом со скриптом)"    '!SCRIPT_DIR!ffmpeg.exe'  "$ycmd"
assert_contains "мерж через !ff_cmd!"                     '"!ff_cmd!" -y'  "$ycmd"

# ── ffmpeg CMD: детект имён с '!' ─────────────────────────────────────────
suite "guardrails: ffmpeg CMD '!'-детект"
assert_contains "подпрограмма :warn_bang_names"           ":warn_bang_names"  "$ffcmd"
assert_contains "вызов детекта перед циклом"              "call :warn_bang_names"  "$ffcmd"

# ── Security-инварианты (все yt-dlp платформы) ────────────────────────────
suite "guardrails: security"
assert_not_contains "PS1: нет --no-check-certificate"     "--no-check-certificate"  "$ps1"
assert_not_contains "CMD: нет --no-check-certificate"     "--no-check-certificate"  "$ycmd"
assert_not_contains "SH: нет --no-check-certificate"      "--no-check-certificate"  "$ysh"
# TLS отключается только для vot-cli-live и ОБЯЗАТЕЛЬНО сбрасывается назад.
assert_contains "CMD: NODE_TLS сбрасывается"              'set "NODE_TLS_REJECT_UNAUTHORIZED="'  "$ycmd"

# ── yt-dlp PS1: подписки событий чистятся и на пути исключения (finally) ───
# Register-ObjectEvent создаётся на каждый URL. Штатная очистка живёт в цикле,
# но при исключении между Register и очисткой (напр. Start() без yt-dlp.exe)
# управление ушло бы в catch/finally — поэтому те же Unregister-Event должны
# присутствовать ВТОРОЙ раз в finally (belt-and-suspenders), иначе подписки и
# PSEventJob текут до закрытия GUI.
suite "guardrails: yt-dlp PS1 event-leak (cleanup в finally)"
n_out=$(printf '%s\n' "$ps1" | grep -cF -- 'Unregister-Event -SourceIdentifier $evtOut.Name')
n_err=$(printf '%s\n' "$ps1" | grep -cF -- 'Unregister-Event -SourceIdentifier $evtErr.Name')
assert_eq "evtOut: очистка и в цикле, и в finally"  "2"  "$n_out"
assert_eq "evtErr: очистка и в цикле, и в finally"  "2"  "$n_err"

# ══════════════════════════════════════════════════════════════
suite "Runner не маскирует ненулевой exit suite"
# ══════════════════════════════════════════════════════════════
# Вызываем НАСТОЯЩУЮ run_suite, вырезанную из run_tests.sh: инлайн-копия логики
# подсчёта проходила бы, даже если продакшн-runner снова начнёт врать. Вырезаем
# все функции раннера: run_suite зовёт его же хелперы (время, поиск timeout).
RUNNER="$TESTS_DIR/run_tests.sh"
RUN_SUITE_SRC=$(sed -n '/^[a-z_]*() {/,/^}/p' "$RUNNER")
if ! grep -q '^run_suite() {' <<< "$RUN_SUITE_SRC"; then
    fail "run_suite найдена в run_tests.sh" "найдена" "не найдена"
fi

# Прогоняет один временный suite через настоящую run_suite и печатает итог счётчиков.
# PROBE_OUT=1 — добавить в конец вывод самой run_suite (маркеры TESTS_*).
probe_runner() {
    local body="$1"
    (
        TMPD=$(mktemp -d /tmp/rs_probe_XXXXXX)
        mkdir -p "$TMPD/probe"
        printf '#!/bin/bash\nsource "%s/lib/framework.sh"\n%s\n' "$TESTS_DIR" "$body" > "$TMPD/probe/probe.sh"
        RED=''; GREEN=''; YELLOW=''; CYAN=''; BOLD=''; NC=''
        TOTAL_PASS=0; TOTAL_FAIL=0; TOTAL_SKIP=0
        SUITE_RESULTS=(); SUITES_FULLY_SKIPPED=0; FULLY_SKIPPED_NAMES=()
        eval "$RUN_SUITE_SRC"
        TIMEOUT_BIN=$(find_timeout_bin) || TIMEOUT_BIN=""
        run_suite "$TMPD/probe/probe.sh" > "$TMPD/out.txt" 2>&1
        echo "pass=$TOTAL_PASS fail=$TOTAL_FAIL"
        [ "${PROBE_OUT:-0}" = "1" ] && cat "$TMPD/out.txt"
        rm -rf "$TMPD"
    )
}

# Суть находки: assertions прошли, summary напечатан, но suite умер с exit 7.
r=$(probe_runner 'suite "x"; pass "a"; pass "b"
summary
exit 7')
assert_contains "exit 7 после успешного summary → провал" "fail=1" "$r"
assert_contains "exit 7: успешные assertions не потеряны"  "pass=2" "$r"

# Настоящие провалы не должны задваиваться: summary сам возвращает 1 из-за них.
r=$(probe_runner 'suite "x"; pass "a"; fail "b" "ожид" "получ"
summary')
assert_contains "реальный провал считается один раз (без +1 за rc)" "fail=1" "$r"

# Чистый suite остаётся зелёным.
r=$(probe_runner 'suite "x"; pass "a"; pass "b"
summary')
assert_contains "чистый suite → нет провалов" "fail=0" "$r"

# Крах ДО summary (маркера нет вообще) — тоже провал.
r=$(probe_runner 'suite "x"; pass "a"
exit 3')
assert_contains "крах до summary → провал" "fail=1" "$r"

# ══════════════════════════════════════════════════════════════
suite "Runner: время файла, таймаут на файл, уровни (контракт с внешним свипом)"
# ══════════════════════════════════════════════════════════════
# Внешний ночной свип тестов читает из вывода раннера три маркера: TESTS_DURATION (пять
# самых долгих файлов — в находку о бюджете), TESTS_TIMEOUT (зависание) и последнюю
# строку TESTS_RESULT. Зависший файл раньше держал прогон до таймаута агента.
r=$(PROBE_OUT=1 probe_runner 'suite "x"; pass "a"
summary')
if grep -qE '^TESTS_DURATION [0-9]+\.[0-9]s probe/probe\.sh$' <<< "$r"; then
    pass "каждый файл печатает TESTS_DURATION <сек>s <модуль>/<файл>"
else
    fail "каждый файл печатает TESTS_DURATION" "TESTS_DURATION N.Ns probe/probe.sh" "$r"
fi

if (eval "$RUN_SUITE_SRC"; find_timeout_bin) > /dev/null 2>&1; then
    _t0=$SECONDS
    r=$(TEST_FILE_TIMEOUT=1 PROBE_OUT=1 probe_runner 'suite "x"; pass "a"
sleep 30
summary')
    _el=$((SECONDS - _t0))
    assert_contains "зависший файл снят по таймауту → провал" "fail=1" "$r"
    if grep -qE '^TESTS_TIMEOUT probe/probe\.sh after=1s$' <<< "$r"; then
        pass "снятый файл печатает TESTS_TIMEOUT <файл> after=<N>s"
    else
        fail "снятый файл печатает TESTS_TIMEOUT" "TESTS_TIMEOUT probe/probe.sh after=1s" "$r"
    fi
    if [ "$_el" -lt 20 ]; then pass "раннер не ждёт зависший файл до конца"; else fail "раннер не ждёт зависший файл" "< 20 с" "${_el} с"; fi
    # Свой `exit 124` у быстрого файла — не зависание: время меньше лимита.
    r=$(TEST_FILE_TIMEOUT=30 PROBE_OUT=1 probe_runner 'suite "x"; pass "a"
summary
exit 124')
    assert_not_contains "exit 124 без превышения лимита — не таймаут" "TESTS_TIMEOUT" "$r"
    assert_contains     "exit 124 без превышения лимита — всё равно провал" "fail=1" "$r"
else
    skip "таймаут на файл" "GNU timeout недоступен"
fi

# Быстрый уровень = ровно файлы FAST_LEVEL. Запись о переименованном файле иначе
# молча выпала бы из быстрого уровня (раннер прошёл бы мимо), а файл, поднимающий
# PowerShell/CMD, сорвал бы бюджет и параллель (они не для одновременного запуска).
_all_list=$(bash "$RUNNER" --list)
_fast_list=$(bash "$RUNNER" --list --fast)
_fast_decl=$(sed -n '/^FAST_LEVEL="/,/^"/p' "$RUNNER" | grep -E '^[a-z-]+/test_[a-z0-9_]+\.sh$')
assert_not_empty "FAST_LEVEL не пуст" "$_fast_decl"
_stale=""; _missing=""; _winproc=""
for _f in $_fast_decl; do
    grep -qxF -- "$_f" <<< "$_all_list" || _stale="$_stale $_f"
    grep -qxF -- "$_f" <<< "$_fast_list" || _missing="$_missing $_f"
    grep -qE '(^|[^a-z_])(powershell|pwsh|cmd //c)([^a-z_]|$)' <<< "$(grep -v '^[[:space:]]*#' "$TESTS_DIR/$_f" 2>/dev/null)" \
        && _winproc="$_winproc $_f"
done
assert_empty "каждый файл FAST_LEVEL зарегистрирован в раннере" "$_stale"
assert_empty "--fast запускает каждый файл FAST_LEVEL" "$_missing"
assert_empty "файлы FAST_LEVEL не поднимают PowerShell/CMD" "$_winproc"
_n_fast=$(grep -c . <<< "$_fast_list"); _n_decl=$(grep -c . <<< "$_fast_decl")
assert_eq "--fast = ровно FAST_LEVEL" "$_n_decl" "$_n_fast"
_rc=0; bash "$RUNNER" --no-such-flag > /dev/null 2>&1 || _rc=$?
assert_eq "неизвестный ключ раннера → exit 2" "2" "$_rc"

# ══════════════════════════════════════════════════════════════
suite "Сетевой guard: тесты не имеют права ходить в сеть"
# ══════════════════════════════════════════════════════════════
# Суть находки: у YTDLP_BIN был env-override «для тестов», а у VOT_BIN его не было —
# check_translate_deps безусловно перезатирал переменную бинарём рядом со скриптом.
# Тест перевода запустил настоящий vot-cli-live и ~22 секунды ходил во внешний сервис.
# Ниже — три уровня защиты, чтобы это не вернулось незамеченным.

# 1. Каждый внешний бинарь обязан иметь env-override, иначе тест не сможет его подменить.
assert_contains "yt-dlp SH: YTDLP_BIN перекрывается из окружения" 'resolve_bin "${YTDLP_BIN:-}" yt-dlp' "$ysh"
assert_contains "yt-dlp SH: VOT_BIN перекрывается из окружения"   'if [ -n "${VOT_BIN:-}" ]; then'      "$ysh"
# Override обязан стоять ПЕРВЫМ в цепочке резолва: если сначала берётся бинарь рядом
# со скриптом, переменная будет перезатёрта и override уже ничего не решит.
vot_ov_ln=$(grep -n 'if \[ -n "${VOT_BIN:-}" \]; then' "$YT_SH" | head -1 | cut -d: -f1)
vot_sd_ln=$(grep -n 'script_dir/vot-cli-live' "$YT_SH" | head -1 | cut -d: -f1)
if [ -n "$vot_ov_ln" ] && [ -n "$vot_sd_ln" ] && [ "$vot_ov_ln" -lt "$vot_sd_ln" ]; then
    pass "yt-dlp SH: VOT_BIN override проверяется ДО бинаря рядом со скриптом"
else
    fail "yt-dlp SH: VOT_BIN override проверяется первым" "override раньше script_dir" "override=$vot_ov_ln script_dir=$vot_sd_ln"
fi

# 2. Deny-stub в tests/mocks перехватывает резолв через PATH и падает громко.
VOT_STUB="$TESTS_DIR/mocks/vot-cli-live"
assert_file_exists "deny-stub vot-cli-live лежит в tests/mocks" "$VOT_STUB"
if [ -x "$VOT_STUB" ]; then pass "deny-stub исполняемый"; else fail "deny-stub исполняемый" "+x" "нет"; fi
stub_rc=0; stub_out=$("$VOT_STUB" --output=/dev/null "https://example.com" 2>&1) || stub_rc=$?
assert_eq       "deny-stub падает вместо сетевого вызова" "97" "$stub_rc"
assert_contains "deny-stub объясняет причину"             "СЕТЕВОЙ GUARD" "$stub_out"

# 3. Ни один тест не имеет права звать сетевые бинари напрямую по имени.
#    (Настоящий vot-cli-live/curl/wget мимо мока — это и есть выход в сеть.)
#
# Списки тест-файлов собираются один раз, а проверки ниже — одним grep по всем
# файлам, а не grep на каждую пару «файл × имя»: процесс в Git Bash стоит
# 30–250 мс, и прежние вложенные циклы занимали больше половины времени файла.
_all_sh=(); _all_tests=()
for _t in "$TESTS_DIR"/ffmpeg/*.sh "$TESTS_DIR"/yt-dlp/*.sh "$TESTS_DIR"/common/*.sh; do
    [ -f "$_t" ] || continue
    case "${_t##*/}" in test_guardrails.sh) continue ;; esac
    _all_sh+=("$_t")
    case "${_t##*/}" in test_*.sh) _all_tests+=("$_t") ;; esac
done
# Имена файлов из вывода `grep -l` — через пробел, как прежде собирал цикл.
_basenames() {
    local _p _out=""
    while IFS= read -r _p; do [ -n "$_p" ] && _out="$_out ${_p##*/}"; done <<< "$1"
    printf '%s' "$_out"
}
# Ищем вызов команды в начале строки/после ; или && — не упоминание в строке/комментарии.
net_offenders="$(_basenames "$(grep -lE '(^|[;&|]|\$\()[[:space:]]*(vot-cli-live|curl|wget)[[:space:]]' "${_all_sh[@]}" 2>/dev/null)")"
assert_empty "ни один тест не зовёт сетевые бинари напрямую" "$net_offenders"

# ══════════════════════════════════════════════════════════════
suite "Тесты не держат собственных копий production-функций"
# ══════════════════════════════════════════════════════════════
# Суть находки: тесты переопределяли у себя функции production и проверяли КОПИЮ.
# Копии тихо расходились с оригиналом, и расхождение работало в обе стороны:
#   • yt-dlp read_config — копия резала значение по любому '#' (старый жадный regex),
#     то есть закрепляла баг, который production уже исправил;
#   • yt-dlp build_cookie_args — копия собирала argv СТРОКОЙ с кавычками, хотя
#     production давно перешёл на массив (строчный билдер запрещён guardrail'ом выше);
#   • ffmpeg read_config — в копии не было подстановки ${ENV_VAR} вовсе.
# Во всех трёх случаях production можно было сломать при зелёных тестах. Проверка ниже
# не даёт копиям вернуться: тест обязан дот-сорсить production (main гардится
# BASH_SOURCE) или вырезать нужный кусок из настоящего файла.
PROD_FUNCS="read_config to_flag build_cookie_args build_format_args detect_platform resolve_bin canon_path manifest_is_complete manifest_write partial_path"

# Нарушители «файл:ПРЕФИКС:имя» по выводу `grep -oHE` с альтернацией имён: один
# grep на весь набор вместо grep на каждую пару «файл × имя». Имя вынимается из
# совпадения раскрытием параметров: снимаются отступ, слово `function`, ведущие
# `\`, `$` и `:`, а конец — по первому пробелу, `(` или `{`. $2 — префикс в отчёте.
_def_offenders() {
    local _line _file _m _out=""
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        _file="${_line%%:*}"; _m="${_line#*:}"
        # Windows-путь «C:/…» сам содержит двоеточие — тогда имя файла до второго.
        case "$_file" in ?) _file="$_file:${_m%%:*}"; _m="${_m#*:}" ;; esac
        _m="${_m#"${_m%%[![:space:]]*}"}"
        case "$_m" in function[[:space:]]*) _m="${_m#function}"; _m="${_m#"${_m%%[![:space:]]*}"}" ;; esac
        _m="${_m#\\}"; _m="${_m#\$}"; _m="${_m#:}"
        _m="${_m%%[[:space:](\{]*}"
        case "$_out " in *" ${_file##*/}:$2$_m "*) ;; *) _out="$_out ${_file##*/}:$2$_m" ;; esac
    done <<< "$1"
    printf '%s' "$_out"
}

# Определение функции в тесте: `name() {` или `function name`.
copy_offenders="$(_def_offenders "$(grep -oHE \
    "^[[:space:]]*(function[[:space:]]+)?(${PROD_FUNCS// /|})[[:space:]]*\(\)[[:space:]]*\{" \
    "${_all_tests[@]}" 2>/dev/null)" "")"
assert_empty "ни один тест не переопределяет production-функцию" "$copy_offenders"

# Та же проверка для PS1 и CMD. Прежняя версия знала только bash-синтаксис `name() {`,
# поэтому мимо неё спокойно прошли:
#   • test_02 — inline `function Read-Config`/`To-Flag`, разошедшиеся с production
#     в четырёх местах (жадный '\s*#.*', нет ${ENV_VAR}, '^\[(.+)\]$', нет .Trim());
#   • test_10 — inline-пересказ подпрограммы :to_flag, терявший ветку пустого значения.
# Оба «зелёно» проверяли копию. Здесь ловим определения в тестах, а не вызовы.
PROD_PS_FUNCS="Read-Config To-Flag Parse-Flag Quote-WinArg Join-WinArgs Get-Platform Get-VideoFilterChain Get-AudioFilterChain Resolve-HwEncoder"
PROD_CMD_LABELS="to_flag resolve_hw build_atempo kbps_from_line trim_val trim_key strip_inline_comment expand_env assign_var log_msg warn_bang_names"
# `function Read-Config {` — определение. Вызов `Read-Config 'k' 's'` не совпадёт.
# Перед именем допустимы `\` и `$` — оба ЛИТЕРАЛОМ (`\$?`). Голый `$?` GNU grep
# читает как якорь конца строки: с -q такое выражение ещё совпадает, а с -o не
# печатает ничего, и нарушитель пропал бы из отчёта.
ps_cmd_offenders="$(_def_offenders "$(grep -oHE \
    "function[[:space:]]+\\\\?\\\$?(${PROD_PS_FUNCS// /|})[[:space:]]*\{" \
    "${_all_tests[@]}" 2>/dev/null)" "PS1:")"
# Определение метки в теле теста (`:to_flag` в начале строки). Вырезание
# настоящей подпрограммы через awk из production-файла сюда не попадает:
# там метка приходит из переменной, а не написана literal'ом в тесте.
ps_cmd_offenders="$ps_cmd_offenders$(_def_offenders "$(grep -oHE \
    "^[[:space:]]*:(${PROD_CMD_LABELS// /|})[[:space:]]*\$" \
    "${_all_tests[@]}" 2>/dev/null)" "CMD:")"
assert_empty "ни один тест не держит PS1/CMD-копию production-подпрограммы" "$ps_cmd_offenders"

# PS1-тесты парсера обязаны дот-сорсить production под гардом FFCONV_TEST/YTDLP_TEST.
for _pair in "ffmpeg/test_02_config_ps1.sh:ffmpeg/FFmpeg_Converter_run_v21.ps1" \
             "ffmpeg/test_13_parser_parity.sh:ffmpeg/FFmpeg_Converter_run_v21.ps1"; do
    _tf="${_pair%%:*}"; _pf="${_pair#*:}"
    if grep -q "$(basename "$_pf")" "$TESTS_DIR/$_tf" 2>/dev/null; then
        pass "$(basename "$_tf") ссылается на настоящий $(basename "$_pf")"
    else
        fail "$(basename "$_tf") ссылается на настоящий $(basename "$_pf")" "дот-сорсинг production" "ссылки нет"
    fi
done

# PS1-точка входа обязана иметь тест-гард, иначе дот-сорсинг запустит загрузку настроек.
if grep -qE '\$env:FFCONV_TEST' "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v21.ps1" 2>/dev/null; then
    pass "FFmpeg_Converter_run_v21.ps1: тест-гард FFCONV_TEST на месте"
else
    fail "FFmpeg_Converter_run_v21.ps1: тест-гард FFCONV_TEST на месте" '$env:FFCONV_TEST' "гарда нет — дот-сорсинг запустит конвейер"
fi

# Тесты, разбирающие config.ini, обязаны брать парсер из production, а не свой.
for _pair in "ffmpeg/test_01_config_sh.sh:ffmpeg/FFmpeg_Converter_run_v21.sh" \
             "yt-dlp/test_01_read_config.sh:yt-dlp/Downloading_from_YouTube_v21.sh" \
             "yt-dlp/test_03_cookie_args.sh:yt-dlp/Downloading_from_YouTube_v21.sh"; do
    _tf="${_pair%%:*}"; _pf="${_pair#*:}"
    if grep -q "$(basename "$_pf")" "$TESTS_DIR/$_tf" 2>/dev/null; then
        pass "$(basename "$_tf") ссылается на настоящий $(basename "$_pf")"
    else
        fail "$(basename "$_tf") ссылается на настоящий $(basename "$_pf")" "дот-сорсинг production" "ссылки нет"
    fi
done

# Обе точки входа обязаны иметь main-гард, иначе дот-сорсинг запустит конвейер.
for _g in "ffmpeg/FFmpeg_Converter_run_v21.sh" "yt-dlp/Downloading_from_YouTube_v21.sh"; do
    if grep -qE '\[ "\$\{BASH_SOURCE\[0\]\}" = "\$\{?0\}?" \]' "$PROJECT_DIR/$_g" 2>/dev/null; then
        pass "$(basename "$_g"): main-гард на месте (дот-сорсинг безопасен)"
    else
        fail "$(basename "$_g"): main-гард на месте" 'if [ "${BASH_SOURCE[0]}" = "$0" ]' "гарда нет — дот-сорсинг запустит конвейер"
    fi
done

# Ссылки на исчезнувшие версии: тест на v11 молча «проверял» несуществующий файл.
# Диапазон растёт вместе с текущей версией: иначе после бампа ссылка на прежнюю
# версию перестаёт ловиться — ровно та дыра, ради которой проверка и написана.
stale_refs="$(_basenames "$(grep -lE '_v(1[0-9]|20)\.(sh|ps1|cmd)' "${_all_tests[@]}" 2>/dev/null)")"
assert_empty "нет ссылок на устаревшие версии скриптов (v10..v20)" "$stale_refs"

# Подстановка вплотную к не-ASCII символу («$var»). В локали, где старший байт считается
# буквой (macOS + bash 3.2), он утягивается в имя переменной — та пуста, значение из
# сообщения пропадает. Ловится только на macOS-джобе, поэтому нужен статический гард.
_bare_subst=""
# $'...' — чтобы табуляция попала в класс литералом (её после $var исключаем: это
# разделитель полей, а не текст). LC_ALL=C: класс должен работать по байтам.
_bare_re=$'\\$[A-Za-z_][A-Za-z0-9_]*[^\t -~]'
for _s in "$PROJECT_DIR"/ffmpeg/*.sh "$PROJECT_DIR"/yt-dlp/*.sh; do
    [ -f "$_s" ] || continue
    if LC_ALL=C grep -qE "$_bare_re" "$_s" 2>/dev/null; then
        _bare_subst="$_bare_subst $(basename "$_s")"
    fi
done
assert_empty "нет \$var вплотную к не-ASCII символу (нужны скобки: \${var})" "$_bare_subst"

# ══════════════════════════════════════════════════════════════
suite "Допустимые значения config.ini задокументированы"
# ══════════════════════════════════════════════════════════════
# Находка: `default_quality = audio` работал, но config.ini.example перечислял только
# 360..2160 — пользователь не мог узнать о валидном значении. Единственный источник
# истины — validate_enum в SH; example обязан перечислять ровно его значения.
YT_EXAMPLE="$PROJECT_DIR/yt-dlp/config.ini.example"
quality_enum=$(grep -oE 'validate_enum "\$1" "\$2" [0-9a-z ]+' "$YT_SH" 2>/dev/null | head -1 | sed 's/.*"\$2" //')
if [ -z "$quality_enum" ]; then
    fail "enum качества найден в production SH" "validate_enum со списком" "не найден"
else
    quality_doc=$(grep -A1 '^# Качество по умолчанию' "$YT_EXAMPLE" 2>/dev/null | head -2)
    missing=""
    for _v in $quality_enum; do
        case "$quality_doc" in *"$_v"*) ;; *) missing="$missing $_v" ;; esac
    done
    assert_empty "все значения --quality перечислены в config.ini.example" "$missing"
fi

# ══════════════════════════════════════════════════════════════
suite "Документы не расходятся с реальным набором тестов"
# ══════════════════════════════════════════════════════════════
# Находка: README/TESTING заявляли 917 тестов и 14/7 файлов, когда runner
# регистрировал другое. Числа, которые никто не сверяет, устаревают молча.
# Источник истины — регистрация в run_tests.sh; ниже сверяем с ней.
RUNNER_F="$TESTS_DIR/run_tests.sh"
n_ff=$(grep -c 'TESTS_DIR/ffmpeg/' "$RUNNER_F")
n_yt=$(grep -c 'TESTS_DIR/yt-dlp/' "$RUNNER_F")
n_cm=$(grep -c 'TESTS_DIR/common/' "$RUNNER_F")

README_F="$PROJECT_DIR/README.md"
TESTING_F="$TESTS_DIR/TESTING.md"

# Числа ИЗВЛЕКАЕМ и сравниваем численно. Прежняя версия этой проверки искала
# подстроку ("$n файлов") и была фиктивной: "6 файлов" находится внутри
# "16 файлов", поэтому она не могла упасть и давала ложную уверенность.
# Дерево структуры (строки вида "# N тест-файлов" / "# N файлов (").
# Окончание зависит от самого числа (19 файлов, 23 файла, 21 файл), поэтому
# шаблон принимает все три формы: иначе он вынуждал бы писать в README неграмотно.
readme_ff=$(grep -oE '# [0-9]+ тест-файл(ов|а)?' "$README_F" | sed -n 1p | grep -oE '[0-9]+')
readme_yt=$(grep -oE '# [0-9]+ тест-файл(ов|а)?' "$README_F" | sed -n 2p | grep -oE '[0-9]+')
readme_cm=$(grep -oE '# [0-9]+ файл(ов|а)?' "$README_F" | sed -n 1p | grep -oE '[0-9]+')
assert_eq "README (дерево): ffmpeg-файлов = runner" "$n_ff" "${readme_ff:-НЕ_НАЙДЕНО}"
assert_eq "README (дерево): yt-dlp-файлов = runner" "$n_yt" "${readme_yt:-НЕ_НАЙДЕНО}"
assert_eq "README (дерево): common-файлов = runner" "$n_cm" "${readme_cm:-НЕ_НАЙДЕНО}"

# Блок примеров запуска (строки "bash tests/run_tests.sh <модуль> ... N файлов").
# Запятая перед числом НЕ обязательна: раньше числа файлов стояли после числа тестов
# ("(617 тестов, 18 файлов)"), теперь тестов в документах нет — см. проверку ниже.
usage_ff=$(grep -oE 'run_tests\.sh ffmpeg[^#]*#[^)]*[0-9]+ файл(ов|а)?' "$README_F" | grep -oE '[0-9]+ файл(ов|а)?' | grep -oE '[0-9]+')
usage_yt=$(grep -oE 'run_tests\.sh yt-dlp[^#]*#[^)]*[0-9]+ файл(ов|а)?' "$README_F" | grep -oE '[0-9]+ файл(ов|а)?' | grep -oE '[0-9]+')
usage_cm=$(grep -oE 'run_tests\.sh common[^#]*#[^)]*[0-9]+ файл(ов|а)?' "$README_F" | grep -oE '[0-9]+ файл(ов|а)?' | grep -oE '[0-9]+')
assert_eq "README (примеры): ffmpeg-файлов = runner" "$n_ff" "${usage_ff:-НЕ_НАЙДЕНО}"
assert_eq "README (примеры): yt-dlp-файлов = runner" "$n_yt" "${usage_yt:-НЕ_НАЙДЕНО}"
assert_eq "README (примеры): common-файлов = runner" "$n_cm" "${usage_cm:-НЕ_НАЙДЕНО}"

# Заголовки таблиц («### Тест-модули Common (N файлов)») тоже несут числа, и они
# расходились при зелёном guardrail'е: сверялись только дерево и usage-строки.
hdr_ff=$(grep -oE '### Тест-модули FFmpeg \([0-9]+ файл(ов|а)?\)' "$README_F" | grep -oE '[0-9]+')
hdr_yt=$(grep -oE '### Тест-модули YT-DLP \([0-9]+ файл(ов|а)?\)' "$README_F" | grep -oE '[0-9]+')
hdr_cm=$(grep -oE '### Тест-модули Common \([0-9]+ файл(ов|а)?\)' "$README_F" | grep -oE '[0-9]+')
assert_eq "README (заголовок): ffmpeg-файлов = runner" "$n_ff" "${hdr_ff:-НЕ_НАЙДЕНО}"
assert_eq "README (заголовок): yt-dlp-файлов = runner" "$n_yt" "${hdr_yt:-НЕ_НАЙДЕНО}"
assert_eq "README (заголовок): common-файлов = runner" "$n_cm" "${hdr_cm:-НЕ_НАЙДЕНО}"

# Обратная проверка: КАЖДЫЙ зарегистрированный в раннере файл упомянут в таблице
# README. Числовой сверки для этого мало — именно она была зелёной, когда из
# таблицы Common пропал test_docs_links: количество совпадало, строки не было.
_missing_rows=""
for _reg in $(grep -oE '\$TESTS_DIR/(ffmpeg|yt-dlp|common)/test_[a-z0-9_]+\.sh' "$TESTS_DIR/run_tests.sh" | sed 's#.*/##; s#\.sh$##' | sort -u); do
    grep -qF -- "\`$_reg\`" "$README_F" || _missing_rows="$_missing_rows $_reg"
done
assert_empty "каждый зарегистрированный тест упомянут в таблице README" "$_missing_rows"

# Числа ТЕСТОВ (в отличие от числа файлов) не сверяет никто и сверить статически нечем:
# итог зависит от платформы — без CMD/PowerShell suite'ы пропускаются целиком, и один
# `skip` заменяет десятки assert'ов. Поэтому контракт такой: конкретных чисел тестов в
# документах нет вовсе, источник истины — вывод раннера. Раньше README трижды, TESTING
# и CLAUDE.md повторяли «1479/617/454/408», и эти числа устаревали при каждом новом
# assert — ровно тот дефект, ради которого писалась проверка числа файлов выше.
_stale_counts=""
for _d in "$README_F" "$TESTING_F" "$PROJECT_DIR/CLAUDE.md" "$PROJECT_DIR/AGENTS.md"; do
    [ -f "$_d" ] || continue
    if ! { : < "$_d"; } 2>/dev/null; then
        fail "документ читается: ${_d#$PROJECT_DIR/}" "доступен" "отказ чтения"
        continue
    fi
    _hit=$(grep -oiE '[0-9]{3,}[[:space:]]+(тест|test)[a-zа-я]*' "$_d" | head -1)
    [ -n "$_hit" ] && _stale_counts="$_stale_counts $(basename "$_d"):$_hit"
done
assert_empty "в документах нет захардкоженных чисел тестов (источник — раннер)" "$_stale_counts"

# То же и для числа ФАЙЛОВ, но только в CLAUDE.md/AGENTS.md. В README числа файлов
# остаются: там их сверяют три пары assert'ов выше. В агентских документах сверять
# было нечем, и они разошлись молча — CLAUDE.md заявлял ffmpeg/yt-dlp/common одними
# числами, раннер регистрировал другие, причём внутри одного файла два места
# противоречили друг другу. Дешевле запретить число, чем сверять его в двух местах.
_stale_files=""
for _d in "$PROJECT_DIR/CLAUDE.md" "$PROJECT_DIR/AGENTS.md"; do
    [ -f "$_d" ] && { : < "$_d"; } 2>/dev/null || continue
    _hit=$(grep -oiE '[0-9]+[[:space:]]+(файл|file)[a-zа-я]*' "$_d" | head -1)
    [ -n "$_hit" ] && _stale_files="$_stale_files $(basename "$_d"):$_hit"
done
assert_empty "CLAUDE/AGENTS: нет чисел тест-файлов (сверяются только в README)" "$_stale_files"

readme_txt="$(cat "$README_F")"

# Устаревшие версии скриптов в документации: ссылка на v11 «объясняла» файл,
# которого нет начиная с v12.
for _d in "$README_F" "$TESTING_F"; do
    if grep -qE '_v(1[0-9]|20)\.(sh|ps1|cmd)' "$_d" 2>/dev/null; then
        fail "$(basename "$_d"): нет ссылок на версии v10..v20" "нет" "$(grep -oE '[A-Za-z_]+_v(1[0-9]|20)\.(sh|ps1|cmd)' "$_d" | head -1)"
    else
        pass "$(basename "$_d"): нет ссылок на версии v10..v20"
    fi
done

# Доктрина инлайн-копий вычищена: TESTING больше не учит копировать production-функции
# в тест — это прямо запрещено guardrail'ом выше.
assert_not_contains "TESTING не рекомендует копировать функции в тест" "функции копируются прямо в тест-файл" "$(cat "$TESTING_F")"

# ══════════════════════════════════════════════════════════════
suite "PowerShell: Test-Path/Get-Content по пути только с -LiteralPath"
# ══════════════════════════════════════════════════════════════
# Класс дефекта разобран в wiki (solution-literalpath-square-brackets) и закрыт тестом
# test_17, но фикс применялся точечно. Позиционный -Path глоббит: каталог установки с
# [ ] ? * (типично для распакованных архивов — video[1], Downloads[2]) трактуется как
# маска, Test-Path возвращает $false на существующем файле. Последствия по месту:
# портативный yt-dlp.exe/ffmpeg.exe «не находится» и подменяется голым именем из PATH,
# run_v21.ps1 печатает «не найден script.ps1» при существующем файле.
# Контракт: в продуктовых .ps1 у Test-Path всегда -LiteralPath (вендоренный ps2exe.ps1
# исключён — сторонний код со своим стилем).
_np_hits=""
while IFS= read -r _f; do
    case "$(basename "$_f")" in ps2exe.ps1) continue ;; esac
    # Ловим `Test-Path $var` / `Test-Path "..."` без -LiteralPath сразу после команды.
    # Комментарии режем: строки вида «# Test-Path ниже дал бы ложный SUCCESS»
    # описывают ровно этот класс дефекта и не являются вызовом.
    _h=$(sed 's/#.*//' "$_f" | grep -nE 'Test-Path[[:space:]]+[^-]' | head -1)
    [ -n "$_h" ] && _np_hits="$_np_hits $(basename "$_f"):${_h%%:*}"
done < <(find "$PROJECT_DIR/ffmpeg" "$PROJECT_DIR/yt-dlp" "$PROJECT_DIR/tools" -name '*.ps1' 2>/dev/null)
assert_empty "нет Test-Path без -LiteralPath в продуктовых .ps1" "$_np_hits"

# Обратная сторона того же контракта. У Test-Path -LiteralPath есть, у New-Item — НЕТ
# (ни в одной версии PowerShell). Точечная правка «дописать -LiteralPath рядом стоящим
# командам» даёт ParameterBindingException прямо в рантайме: «Не удается найти параметр,
# соответствующий имени параметра "LiteralPath"». Опаснее всего то, что ветка создания
# каталога исполняется только когда его ещё нет — на машине с уже созданной папкой
# загрузок баг невидим, на свежей установке GUI падает на первом же запуске.
# Контракт: каталоги по пользовательским путям создаются через New-DirLiteral
# ([IO.Directory]::CreateDirectory), New-Item в продуктовых .ps1 не используется вовсе.
_ni_hits=""
while IFS= read -r _f; do
    _h=$(sed 's/#.*//' "$_f" | grep -nE 'New-Item' | head -1)
    [ -n "$_h" ] && _ni_hits="$_ni_hits $(basename "$_f"):${_h%%:*}"
done < <(find "$PROJECT_DIR/ffmpeg" "$PROJECT_DIR/yt-dlp" -name '*.ps1' 2>/dev/null)
assert_empty "нет New-Item в продуктовых .ps1 (у него нет -LiteralPath)" "$_ni_hits"

# Третья сторона того же контракта — удаление. Тут цена ошибки тише и потому дольше
# живёт: -Path трактует путь как маску, Remove-Item на %TEMP% с '[' или ']' (имя
# учётной записи, распакованный архив) не находит НИЧЕГО и молча оставляет каталог
# перевода и concat-списки лежать до ручной чистки. Ошибку не видно в логе вовсе:
# -ErrorAction SilentlyContinue рядом гасит и её.
_ri_hits=""
while IFS= read -r _f; do
    case "$(basename "$_f")" in ps2exe.ps1) continue ;; esac
    _h=$(sed 's/#.*//' "$_f" | grep -nE 'Remove-Item[[:space:]]+([^-]|-Path)' | head -1)
    [ -n "$_h" ] && _ri_hits="$_ri_hits $(basename "$_f"):${_h%%:*}"
done < <(find "$PROJECT_DIR/ffmpeg" "$PROJECT_DIR/yt-dlp" "$PROJECT_DIR/tools" -name '*.ps1' 2>/dev/null)
assert_empty "нет Remove-Item без -LiteralPath в продуктовых .ps1" "$_ri_hits"

# ══════════════════════════════════════════════════════════════
suite "GUI ffmpeg: следы отладки, детект curl, умолчание parallel_files"
# ══════════════════════════════════════════════════════════════
# Три находки одного происхождения: проверить их иначе нельзя — код исполняется
# только в живом окне, поэтому инвариант держится статически.
_gui_ff="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_win_v21.ps1"
_gui_src="$(sed 's/#.*//' "$_gui_ff")"
# 1. Отладочный диалог в production-обработчике: пользователь EXE видел
# «DEBUG: Click Error» с номером строки вместо внятного сообщения.
assert_not_contains "нет отладочного заголовка в MessageBox" "DEBUG:" "$_gui_src"
assert_not_contains "нет номера строки в пользовательском диалоге" 'InvocationInfo.ScriptLineNumber' "$_gui_src"
# 2. `curl` в Windows PowerShell 5.1 — АЛИАС на Invoke-WebRequest, и он резолвится
# раньше исполняемого файла: doctor печатал «curl: есть» на машине без curl.exe.
assert_contains "doctor ищет именно curl.exe как приложение" 'Get-Command curl.exe -CommandType Application' "$_gui_src"
assert_not_contains "нет резолва голого curl" 'Get-Command curl -ErrorAction' "$_gui_src"
# 3. Умолчание parallel_files обязано совпадать у всех четырёх ридеров: значение
# уезжает в воркер и печатается в предупреждении, поэтому config.ini без ключа
# давал на GUI другой текст, чем в CLI на тех же данных.
_pf_gui=$(printf '%s\n' "$_gui_src" | grep -oE 'Read-Config "parallel_files" "performance" "[^"]*"' | grep -oE '"-?[0-9]+"$' | tr -d '"')
_pf_cli=$(sed 's/#.*//' "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v21.ps1" | grep -oE 'Read-Config "parallel_files" "performance" "[^"]*"' | grep -oE '"-?[0-9]+"$' | tr -d '"')
_pf_sh=$(sed 's/#.*//' "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v21.sh" | grep -oE 'read_config "parallel_files" "performance" "[^"]*"' | grep -oE '"-?[0-9]+"$' | tr -d '"')
_pf_cmd=$(grep -viE '^[[:space:]]*(rem|::)' "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_v21.cmd" | grep -oE 'parallel_files=:[-+]:[0-9]+' | grep -oE ':[-+]:[0-9]+' | sed 's/:\(.\):/\1/')
assert_eq "умолчание parallel_files: GUI = CLI-PS1" "$_pf_cli" "$_pf_gui"
assert_eq "умолчание parallel_files: GUI = SH"      "$_pf_sh"  "$_pf_gui"
assert_eq "умолчание parallel_files: GUI = CMD"     "$_pf_cmd" "$_pf_gui"

# ══════════════════════════════════════════════════════════════
suite "yt-dlp CMD: из манифеста берётся МЕДИАфайл, а не первая строка"
# ══════════════════════════════════════════════════════════════
# Манифест yt-dlp содержит и sidecar-субтитры. Пока `set /p` читал первую строку
# вообще, первым мог оказаться *.vtt — расширение не опознавалось, video_file
# сбрасывался, и перевод падал с «не сообщил ни одного медиафайла» при медиафайле,
# лежащем второй строкой. Отбор отдан findstr: он читает файл сам, поэтому '!' и
# '%' в именах не проходят фаз раскрытия cmd (в .sh/.ps1 фильтр по тем же
# расширениям уже был).
_ycmd_code="$(grep -viE '^[[:space:]]*(rem|::)' "$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v21.cmd")"
assert_contains "манифест фильтруется по расширениям" 'findstr /i /e /c:".mp4" /c:".mkv" /c:".webm"' "$_ycmd_code"
assert_not_contains "первая строка манифеста не читается напрямую" '<"!_dl_manifest!" set /p "video_file="' "$_ycmd_code"
assert_contains "читается уже отфильтрованный список" '<"!_dl_media!" set /p "video_file="' "$_ycmd_code"
# Временные имена: одиночный %RANDOM% (0..32767) как единственный дискриминатор
# допускает коллизию параллельных запусков — они скармливали бы друг другу чужой
# ввод валидации. Остальные temp-файлы этого скрипта уже используют GUID либо
# !random!!random!.
assert_not_contains "нет одиночного %random% в именах temp-файлов" 'ytdlp_trimchk_%random%' "$_ycmd_code"
# Тот же стандарт для обоих .cmd целиком: у ffmpeg-скрипта concat-список merge,
# ffinfo_ и ffbang_ жили на ОДНОМ random (0..32767) после того, как yt-dlp уже
# перешёл на пару. Пара random подряд или GUID — иначе строка считается нарушением.
_single_rand=$(grep -hviE '^[[:space:]]*(rem|::)' \
        "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.cmd" \
        "$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v21.cmd" \
    | grep -iE 'set "[^=]+=%temp%' | grep -iE 'random' | grep -viE 'random[!%]{2}random')
assert_empty "temp-имена в .cmd не держатся на одиночном random" "$_single_rand"

# ══════════════════════════════════════════════════════════════
suite "yt-dlp SH: ffmpeg-мерж перевода с -nostdin"
# ══════════════════════════════════════════════════════════════
# Цикл перевода читает список медиафайлов со СВОЕГО stdin (< <(sort -u "$dl_manifest")),
# а ffmpeg без -nostdin входит в transcode-режим и вычитывает stdin — остаток манифеста
# съедался, и второй/третий файл молча оставался без перевода. Тот же инвариант уже
# закреплён для главного вызова ffmpeg в ffmpeg/test_05_filters.sh.
n_merge=$(printf '%s\n' "$ysh" | grep -cF -- '"$FFMPEG" -nostdin -y -i "$video_file"')
assert_eq "все три ветки мержа (dual_track/replace/mix) с -nostdin" "3" "$n_merge"
assert_not_contains "нет вызова мержа без -nostdin" '"$FFMPEG" -y -i "$video_file"' "$ysh"

# ══════════════════════════════════════════════════════════════
suite "ffmpeg CMD: пути в PowerShell-однострочники только через окружение"
# ══════════════════════════════════════════════════════════════
# Путь с апострофом (D:\it's video) рвал PS-строку при текстовой подстановке
# ($src='%folder_sources%'): в лучшем случае синтаксическая ошибка и пустой результат,
# в общем случае — исполнение произвольного PowerShell из значения config.ini.
# Комментарии (rem/::) исключаем: они цитируют старый паттерн, объясняя дефект.
ffcmd_code="$(grep -viE '^[[:space:]]*(rem|::)' "$FF_CMD")"
assert_not_contains "нет \$src='%folder_sources%' (текстовая подстановка)" "\$src='%folder_sources%'" "$ffcmd_code"
assert_not_contains "нет -LiteralPath '%folder_sources%'"                  "-LiteralPath '%folder_sources%'" "$ffcmd_code"
assert_contains "пути уходят через \$env:FFCONV_SRC"                      '$env:FFCONV_SRC' "$ffcmd_code"
assert_contains "проверка доступности PowerShell (_ps_ok)"                'set "_ps_ok=1"'  "$ffcmd_code"

# ══════════════════════════════════════════════════════════════
suite "release helper: явный Git-bash + STRICT_SKIP (не WSL, не partial)"
# ══════════════════════════════════════════════════════════════
# Находка: `& bash tests/run_tests.sh` на Windows резолвится в WSL (иное окружение —
# release-проверка не работает), а без STRICT_SKIP=1 частичный прогон (пропущены
# CMD/PS1 suite'ы) уходил бы зелёным — слабее Windows CI-гейта.
CHK="$PROJECT_DIR/tools/check_release.ps1"
if [ -f "$CHK" ]; then
    chk="$(cat "$CHK")"
    assert_not_contains "нет голого '& bash tests/' (резолвится в WSL)" '& bash tests/' "$chk"
    assert_contains "есть резолвер Git-for-Windows bash" "function Resolve-GitBash" "$chk"
    assert_contains "тесты запускаются через резолвнутый \$bash" '& $bash tests/run_tests.sh' "$chk"
    assert_contains "STRICT_SKIP=1 выставляется как в CI" "STRICT_SKIP" "$chk"
    # Совпадение SHA256 с sidecar'ом означает лишь «EXE не подменён после сборки» и
    # ничего не говорит о том, собран ли он из ТЕКУЩИХ исходников. Пара «правка в
    # script.ps1 + старый EXE» проходила все проверки: тесты гоняют .ps1, манифест
    # сходится сам с собой. Провенанс должен сверяться с git-историей исходников.
    assert_contains "есть проверка свежести EXE" "function Get-StaleExeSources" "$chk"
    assert_contains "свежесть считается по git-предку" "merge-base --is-ancestor" "$chk"
    # Список зависимостей обязан быть полным: воркер и клиент удалённого бэкенда
    # вкомпилированы в тот же EXE, что и GUI, — правка в них так же его устаревает.
    assert_contains "зависимость: GUI ffmpeg"       "ffmpeg/FFmpeg_Converter_run_win_v21.ps1" "$chk"
    assert_contains "зависимость: воркер ffmpeg"    "ffmpeg/FFmpeg_Converter_script.ps1"      "$chk"
    assert_contains "зависимость: клиент remote"    "ffmpeg/remote_client.ps1"                "$chk"
    assert_contains "зависимость: клиент asr"       "ffmpeg/asr_client.ps1"                   "$chk"
    assert_contains "зависимость: GUI yt-dlp"       "yt-dlp/Downloading_from_YouTube_v21.ps1" "$chk"

    # Проверка свежести обязана отказывать, когда git не ответил: пустой ответ
    # `git log` (dubious ownership, нет репозитория) раньше ПРОПУСКАЛ зависимость,
    # и устаревший EXE проходил проверку вхолостую — ровно тот случай, ради
    # которого она заведена. Функция берётся из настоящего исходника разбором AST,
    # git подменён функцией. Harness — ASCII: он пишется без BOM.
    _ps_chk=""
    for _c in powershell powershell.exe; do
        if command -v "$_c" >/dev/null 2>&1; then _ps_chk="$_c"; break; fi
    done
    if [ -z "$_ps_chk" ]; then
        skip_required "Get-StaleExeSources: поведение при сбое git" "powershell не доступен"
    else
        _stale_ps=$(mktemp_suffix "${TMPDIR:-/tmp}/chk_stale_" .ps1)
        cat > "$_stale_ps" << 'PS1EOF'
param([string]$Chk)
$ErrorActionPreference = 'Stop'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Chk, [ref]$null, [ref]$null)
$fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-StaleExeSources' }, $true)
if (-not $fn) { Write-Output 'NOFUNC'; exit 1 }
. ([scriptblock]::Create($fn.Extent.Text))
$root = 'C:\repo'
$exes = @(@{ Path = 'a/x.exe'; Source = 'a/x.ps1' })
$exeDeps = @{ 'a/x.exe' = @('a/x.ps1', 'a/y.ps1') }
$commonDeps = @()
function git {
    if ($args -contains 'log') {
        switch ($script:logMode) {
            'ok'    { $global:LASTEXITCODE = 0; return 'aaaaaaaa11111111' }
            'empty' { $global:LASTEXITCODE = 0; return }
            'throw' { throw 'fatal: detected dubious ownership in repository' }
        }
    }
    switch ($script:mbMode) {
        'ancestor' { $global:LASTEXITCODE = 0 }
        'newer'    { $global:LASTEXITCODE = 1 }
        'error'    { $global:LASTEXITCODE = 128 }
        'throw'    { throw 'fatal: bad object' }
    }
}
# TAG=<stale entries>|<1 when the first entry blames git, not a newer source>
function Probe([string]$Tag, [string]$L, [string]$M) {
    $script:logMode = $L; $script:mbMode = $M
    $s = @(Get-StaleExeSources 'bbbbbbbb22222222')
    Write-Output ("{0}={1}|{2}" -f $Tag, $s.Count, [int]([string]$s[0] -match 'git'))
}
Probe 'FRESH' 'ok' 'ancestor'
Probe 'NEWER' 'ok' 'newer'
Probe 'LOGFAIL' 'throw' 'ancestor'
Probe 'LOGEMPTY' 'empty' 'ancestor'
Probe 'MBERR' 'ok' 'error'
Probe 'MBTHROW' 'ok' 'throw'
PS1EOF
        _stale_out=$("$_ps_chk" -NoProfile -NonInteractive -ExecutionPolicy Bypass \
            -File "$(cygpath -w "$_stale_ps" 2>/dev/null || echo "$_stale_ps")" \
            -Chk "$(cygpath -w "$CHK" 2>/dev/null || echo "$CHK")" 2>&1 | tr -d '\r')
        rm -f "$_stale_ps"
        assert_contains "исходники не новее сборки — EXE свежий"          "FRESH=0|0"    "$_stale_out"
        assert_contains "исходник изменён после сборки — EXE устарел"     "NEWER=2|0"    "$_stale_out"
        assert_contains "git log упал — отказ, а не пропуск зависимости"  "LOGFAIL=2|1"  "$_stale_out"
        assert_contains "git log промолчал — отказ, а не пропуск"         "LOGEMPTY=2|1" "$_stale_out"
        assert_contains "merge-base с ошибкой — отказ с причиной «git»"   "MBERR=2|1"    "$_stale_out"
        assert_contains "merge-base упал — отказ с причиной «git»"        "MBTHROW=2|1"  "$_stale_out"
    fi
else
    fail "check_release.ps1 на месте" "$CHK" "не найден"
fi

# ══════════════════════════════════════════════════════════════
suite "tools/README.md: зеркало пинов ps2exe"
# ══════════════════════════════════════════════════════════════
# README цитирует SHA256 и коммит вендоренного ps2exe и сам просит держать их в
# синхроне с _build_common.ps1 — но просьбу ничто не исполняло: пин менялся вместе с
# локальными патчами, а в README оставался прежний хеш. Читателю публичного
# репозитория такое расхождение говорит «файл не тот, что описан» — ровно тот сигнал
# подмены, ради которого пин заведён. Пины читаются встроенным read, без процессов.
_pin_sha=""; _pin_commit=""
while IFS= read -r _l; do
    case "$_l" in
        '$script:Ps2ExeSha'*)    _t="${_l#*\'}"; _pin_sha="${_t%%\'*}" ;;
        '$script:Ps2ExeCommit'*) _t="${_l#*\'}"; _pin_commit="${_t%%\'*}" ;;
    esac
done < "$PROJECT_DIR/tools/_build_common.ps1"
assert_not_empty "пин SHA256 прочитан из _build_common.ps1" "$_pin_sha"
assert_not_empty "пин коммита прочитан из _build_common.ps1" "$_pin_commit"
_tools_readme="$(cat "$PROJECT_DIR/tools/README.md")"
assert_contains "README называет действующий SHA256 ps2exe" "${_pin_sha:-<нет пина>}"    "$_tools_readme"
assert_contains "README называет действующий коммит ps2exe" "${_pin_commit:-<нет пина>}" "$_tools_readme"

# ══════════════════════════════════════════════════════════════
suite "Сборка EXE: значок приложения"
# ══════════════════════════════════════════════════════════════
# Без -iconFile ps2exe собирает EXE с безликим значком, а форма без .Icon показывает
# в заголовке и на панели задач стандартный значок WinForms. Значок — такая же
# зависимость EXE, как исходник: файл обязан лежать в репозитории (иначе сборка в CI
# падает), быть настоящим ICO со всеми размерами, которые просит оболочка Windows,
# и числиться в $exeDeps — иначе перерисованный значок не устаревает EXE.
# Заголовок читает один od на файл: ICONDIR (6 байт) + по 16 байт на кадр, ширина
# кадра — первый байт записи, 0 означает 256. Размеры кадров — в $ICO_SIZES.
_ico_sizes() {
    local _b _i
    ICO_SIZES=""
    [ -f "$1" ] || return 0
    # shellcheck disable=SC2207
    _b=( $(od -An -v -tu1 -N 262 "$1") )
    [ "${_b[0]} ${_b[1]} ${_b[2]} ${_b[3]}" = "0 0 1 0" ] || return 0
    for ((_i = 0; _i < ${_b[4]}; _i++)); do
        ICO_SIZES="$ICO_SIZES ${_b[$((6 + 16 * _i))]}"
    done
}
for _spec in "ffmpeg:converter.ico:FFmpeg_Converter_run_win_v21.ps1" \
             "yt-dlp:downloader.ico:Downloading_from_YouTube_v21.ps1"; do
    _dir="${_spec%%:*}"; _rest="${_spec#*:}"; _ico="${_rest%%:*}"; _gui_name="${_rest#*:}"
    _build="$(cat "$PROJECT_DIR/$_dir/build_exe.ps1")"
    assert_contains "$_dir: сборка передаёт значок в ps2exe" "-iconFile" "$_build"
    assert_contains "$_dir: сборка называет файл значка"     "'$_ico'"   "$_build"
    _ico_sizes "$PROJECT_DIR/$_dir/$_ico"
    assert_eq "$_dir/$_ico: ICO с кадрами 16–256" " 16 24 32 48 64 0" "$ICO_SIZES"
    assert_contains "$_dir/$_ico числится зависимостью EXE" "'$_dir/$_ico'" "$chk"
    assert_contains "$_dir: GUI ставит значок окна" '$form.Icon = ' "$(cat "$PROJECT_DIR/$_dir/$_gui_name")"
done

# ══════════════════════════════════════════════════════════════
suite "ffmpeg: интерпретатор параллели, пауза и метки времени"
# ══════════════════════════════════════════════════════════════
FF_SH="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.sh"
FF_PS1="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1"
GUI_PS1="$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_win_v21.ps1"
ffsh="$(cat "$FF_SH")"; ffps1="$(cat "$FF_PS1")"; gui="$(cat "$GUI_PS1")"

# msys2-xargs считает доступную длину аргументов как ARG_MAX минус размер окружения и
# падает ассертом «bc_ctl.arg_max >= LINE_MAX failed», когда окружение велико: раннер CI
# приносит свои переменные, а `export -f` девяти функций добавляет десятки килобайт.
# Параллель обязана идти пулом фоновых подоболочек — они наследуют функции и переменные
# напрямую, без сериализации в окружение (и без зависимости от `bash` из PATH).
# Комментарии исключаем: они цитируют старый паттерн, объясняя, почему он убран.
ffsh_code="$(grep -v '^[[:space:]]*#' "$FF_SH")"
assert_not_contains "параллель не идёт через xargs"        "xargs -0 -P"  "$ffsh_code"
assert_not_contains "функции не экспортируются в окружение" "export -f encode_file" "$ffsh_code"
assert_contains     "параллель — пул фоновых подоболочек"   "jobs -rp | wc -l" "$ffsh"
assert_contains     "задача уходит в подоболочку со своим trap" \
    '( trap _cleanup_child_on_int INT TERM; encode_file "$full_path" ) &' "$ffsh"

# Пауза перед выходом обязана быть под проверкой интерактивности: скрипт отдаёт
# exit code для cron/CI, а безусловный read/Read-Host вешает джобу до EOF.
assert_not_contains "SH: нет безусловного read -p"     'read -p "Нажмите' "$ffsh"
assert_contains     "SH: пауза через pause_prompt"     "pause_prompt()"   "$ffsh"
assert_contains     "SH: пауза проверяет терминал"     'if [ -t 0 ]; then read -p' "$ffsh"
assert_not_contains "PS1: нет безусловного Read-Host"  'Read-Host "Нажмите' "$ffps1"
assert_contains     "PS1: пауза через Pause-Prompt"    "function Pause-Prompt" "$ffps1"
assert_contains     "PS1: пауза проверяет stdin"       "IsInputRedirected" "$ffps1"

# Каждый отказ воркера (строка из одного `exit 1`) идёт сразу после паузы: окно
# консоли, открытое двойным щелчком, иначе закрывается раньше, чем прочитана
# причина. Так PS1 молча закрывался на неверной playback_speed, хотя SH и CMD
# держали паузу. Номера строк-нарушителей — в $_EWP (без $( ) и без grep).
_exit_without_pause() {
    local _l _t _prev="" _n=0
    _EWP=""
    while IFS= read -r _l; do
        _n=$((_n + 1)); _l="${_l%$'\r'}"
        _t="${_l#"${_l%%[![:space:]]*}"}"
        [ -n "$_t" ] || continue
        if [ "$_t" = "exit 1" ]; then
            case "$_prev" in "$2 "*) ;; *) _EWP="$_EWP $_n" ;; esac
        fi
        _prev="$_t"
    done < "$1"
}
_exit_without_pause "$FF_SH" "pause_prompt"
assert_empty "SH: каждый exit 1 воркера — после pause_prompt" "$_EWP"
_exit_without_pause "$FF_PS1" "Pause-Prompt"
assert_empty "PS1: каждый exit 1 воркера — после Pause-Prompt" "$_EWP"

# Метки чч-мм-сс проверяются ДО арифметики на всех платформах: [int]"1:00:00" бросает
# исключение (trap рвал весь батч), set /a молча даёт 0, $(( )) оставляет пустое.
assert_contains "SH: валидатор check_hms"            "check_hms()"                "$ffsh"
assert_contains "PS1: валидатор ConvertTo-Seconds"   "function ConvertTo-Seconds" "$ffps1"
assert_contains "CMD: валидатор :check_hms"          ":check_hms"                 "$ffcmd"
assert_contains "GUI валидирует поле начала"         'textStartTime.Text       -notmatch' "$gui"
assert_contains "GUI валидирует поле длительности"   'textDuration.Text        -notmatch' "$gui"

# parallel_files есть только в SH — PS1/CMD обязаны сказать это вслух, а не молчать.
assert_contains "PS1: предупреждение про parallel_files" "parallel_files=\$parallel_files_value игнорируется" "$ffps1"
assert_contains "CMD: предупреждение про parallel_files" "parallel_files=!parallel_files_value! игнорируется" "$ffcmd"

# Прогресс для GUI пишется через подмену файла целиком: прямая запись отдавала
# таймеру GUI полу-записанный JSON, и прогресс замирал до следующего тика.
assert_not_contains "PS1: прогресс не пишется прямо в цель" 'Set-Content -Path $guiProgressFile' "$ffps1"
assert_contains     "PS1: прогресс пишется через .tmp"      '$_tmp = "$guiProgressFile.tmp"'     "$ffps1"
assert_contains     "PS1: подмена через File::Replace"      '[System.IO.File]::Replace($_tmp'    "$ffps1"
# Резервный путь Replace обязан быть НЕПУСТЫМ: PowerShell превращает $null в пустую
# строку, и вызов падает «The path is not of a legal form» — прогресс замирает совсем.
assert_not_contains "Replace не зовётся с \$null-бэкапом" '[System.IO.File]::Replace($_tmp, $guiProgressFile, $null)' "$ffps1"

# Ожидание воркера при закрытии формы качает очередь сообщений: голый Start-Sleep
# в UI-потоке рисует «Не отвечает», и пользователь снимает процесс, оставляя ffmpeg.
assert_contains "GUI: ожидание при закрытии качает сообщения" 'Application]::DoEvents()' "$gui"

# ══════════════════════════════════════════════════════════════
suite "GUI: без рефлексии к защищённым членам (AMSI блокирует скрипт целиком)"
# ══════════════════════════════════════════════════════════════
# Оба GUI включали DoubleBuffered через `GetType().GetProperty(...,'Instance,NonPublic')`
# + SetValue — ради устранения мерцания. Форма записи структурно совпадает с приёмом
# отключения AMSI, и эвристика Касперского «PowerShell исполняет обфусцированный код»
# блокировала ВЕСЬ скрипт: PowerShell отдаёт текст в AMSI перед исполнением, получает
# вердикт и отказывается запускать — EXE падает с «This script contains malicious
# content and has been blocked by your antivirus software» на первой строке.
#
# Проверяем ТОЧНУЮ конструкцию, а не набор «опасных» слов. Тест-файл с батареей вроде
# AmsiUtils|GetField|EncodedCommand сам стал бы проблемой: паттерн уходит в командную
# строку grep, и поведенческий анализатор ловит уже её (проверено на Defender —
# Trojan:PowerShell/PsAttack.R на строку запуска поиска, 2026-08-19).
YT_GUI="$PROJECT_DIR/yt-dlp/Downloading_from_YouTube_v21.ps1"
for _g in "$YT_GUI" "$GUI_PS1"; do
    _n="$(basename "$_g")"
    _src="$(grep -v '^[[:space:]]*#' "$_g")"
    assert_not_contains "$_n: нет рефлексии к DoubleBuffered" "GetProperty('DoubleBuffered'" "$_src"
    assert_not_contains "$_n: нет BindingFlags к непубличным членам" "BindingFlags]'Instance," "$_src"
    # Add-Type с C# — альтернатива, которая лечит мерцание, но поднимает heuristic score
    # у того же Касперского (см. kaspersky-workaround в вики). Тоже не пускаем.
    # Позиционная форма `Add-Type @"…"@` (без -TypeDefinition) — та же компиляция и тот
    # же heuristic score, но литерал выше её не ловил, и в GUI ffmpeg полтора года жил
    # C#-подкласс TimeoutWebClient. Regex покрывает обе формы и оба вида here-string.
    _addtype="$(printf '%s\n' "$_src" | grep -nE 'Add-Type[[:space:]]+(-TypeDefinition[[:space:]]+)?@["'"'"']' || true)"
    assert_empty "$_n: нет компиляции C# на лету (ни -TypeDefinition, ни позиционная)" "$_addtype"
done

# ══════════════════════════════════════════════════════════════
suite "PS1-воркер ffmpeg: без \$PSScriptRoot (GUI подаёт скрипт строкой)"
# ══════════════════════════════════════════════════════════════
# GUI запускает воркер через PowerShell.AddScript(<строка>). У строкового скрипта
# автоматическая $PSScriptRoot равна пустой строке И ПЕРЕКРЫВАЕТ значение, выставленное
# через SessionStateProxy: `Join-Path $PSScriptRoot 'remote_client.ps1'` бросал
# «Cannot bind argument to parameter 'Path'», top-level trap делал break, и воркер
# умирал до первого файла — во всех режимах, и в .ps1-GUI, и в собранном EXE.
# Каталог приложения приходит отдельной переменной $guiAppDir.
for _w in "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1" "$PROJECT_DIR/ffmpeg/remote_client.ps1" "$PROJECT_DIR/ffmpeg/asr_client.ps1"; do
    _wn="$(basename "$_w")"
    _whits="$(grep -vE '^[[:space:]]*#' "$_w" | grep -nF '$PSScriptRoot' | grep -v 'guiAppDir' || true)"
    assert_empty "$_wn: \$PSScriptRoot не используется в одиночку" "$_whits"
done
assert_contains "script.ps1 берёт каталог из \$guiAppDir" '$guiAppDir' \
    "$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_script.ps1")"
assert_contains "GUI передаёт guiAppDir в runspace" 'SetVariable("guiAppDir"' \
    "$(cat "$PROJECT_DIR/ffmpeg/FFmpeg_Converter_run_win_v21.ps1")"

# ══════════════════════════════════════════════════════════════
suite "CMD: '::' не используется как комментарий внутри блоков"
# ══════════════════════════════════════════════════════════════
# `::` — это МЕТКА, а не комментарий. В колонке 0 она безвредна, но внутри
# скобочного блока `( … )` cmd разбирает блок целиком: несколько `::` подряд
# исполняют следующую строку как команду, а `::` последней строкой блока даёт
# «) was unexpected at this time» и rc=255 — так CMD-загрузчик yt-dlp падал после
# каждой загрузки, начиная с v15, и AI-перевод в нём был недостижим.
# Отступ — надёжный признак «внутри блока»: на верхнем уровне метки пишутся с колонки 0.
_colon_offenders=""
for _c in "$PROJECT_DIR"/ffmpeg/*.cmd "$PROJECT_DIR"/yt-dlp/*.cmd; do
    [ -f "$_c" ] || continue
    if grep -qE '^[[:space:]]+::' "$_c"; then
        _colon_offenders="$_colon_offenders $(basename "$_c")"
    fi
done
assert_empty "ни один .cmd не содержит отступной '::' (нужен rem)" "$_colon_offenders"

# Негативная самопроверка: правило обязано ловить нарушителя, иначе оно вечнозелёное.
_colon_probe="$(mktemp_suffix "${TMPDIR:-/tmp}/gr_colon_" .cmd)"
printf '@echo off\r\nif 1==1 (\r\n    :: comment\r\n)\r\n' > "$_colon_probe"
if grep -qE '^[[:space:]]+::' "$_colon_probe"; then
    pass "правило ловит отступной '::' в синтетическом файле"
else
    fail "правило ловит отступной '::' в синтетическом файле" "совпадение" "совпадения нет"
fi
rm -f "$_colon_probe"

# ══════════════════════════════════════════════════════════════
suite "CMD: значение переменной не уходит в конвейер через echo"
# ══════════════════════════════════════════════════════════════
# Левую сторону `echo !v!| findstr` исполняет дочерний cmd и разбирает раскрытый
# текст ЗАНОВО: «01-00-00&команда» из config.ini исполняла команду при любой форме
# раскрытия, %v% или !v!, а вывод вставки уходил в findstr — значение ещё и
# проходило проверку (:check_hms, :build_atempo, поиск фильтров в цепочке).
# Форма проверяется в самой оболочке. Не этот класс: FOR-переменная (%%a) и значение
# в кавычках, где кавычку запрещает валидатор (`echo "!url!" |` загрузчика).
_pipe_re='echo[ (]+(!|%[^%])[^|]*[|]'
_pipe_offenders=""
for _c in "$PROJECT_DIR"/ffmpeg/*.cmd "$PROJECT_DIR"/yt-dlp/*.cmd; do
    [ -f "$_c" ] || continue
    _hits=$(grep -nE "$_pipe_re" "$_c" | grep -vE '^[0-9]+:[[:space:]]*(rem|::)')
    [ -n "$_hits" ] && _pipe_offenders="$_pipe_offenders $(basename "$_c"):${_hits%%:*}"
done
assert_empty "ни один .cmd не отдаёт переменную в конвейер через echo" "$_pipe_offenders"
# Негативная самопроверка: правило обязано ловить нарушителя, иначе оно вечнозелёное.
if grep -qE "$_pipe_re" <<< 'echo !_chv!| findstr /r /c:"^[0-9]" >nul'; then
    pass "правило ловит echo !v!| findstr"
else
    fail "правило ловит echo !v!| findstr" "совпадение" "совпадения нет"
fi
if grep -qE "$_pipe_re" <<< 'echo "!url!" | findstr /R /C:"[?&]list=" >nul'; then
    fail "значение в кавычках не считается нарушением" "нет совпадения" "совпадение"
else
    pass "значение в кавычках не считается нарушением"
fi

# ══════════════════════════════════════════════════════════════
suite "docs: каждый план помечен архивным баннером"
# ══════════════════════════════════════════════════════════════
# Планы — исторические документы: они предписывают действия, которые реализация
# позже отвергла (возврат через stdout, `dd skip`, коммит приватного config.ini).
# Агент или человек, исполнивший такой план буквально, вернёт уже исправленные
# дефекты. test_docs_links исключает plans/ из проверки ссылок, но сам файл об
# этом ничего не говорил — баннер обязателен и проверяется здесь.
_plan_offenders=""
for _p in "$PROJECT_DIR"/docs/superpowers/plans/*.md; do
    [ -f "$_p" ] || continue
    if ! head -20 "$_p" | grep -q 'АРХИВ'; then
        _plan_offenders="$_plan_offenders $(basename "$_p")"
    fi
done
assert_empty "все планы в docs/superpowers/plans/ несут баннер АРХИВ" "$_plan_offenders"

# ══════════════════════════════════════════════════════════════
suite "mktemp: шаблон обязан оканчиваться на XXXXXX"
# ══════════════════════════════════════════════════════════════
# У BSD mktemp (macOS) шаблон, у которого после иксов стоит расширение, не
# подставляется вовсе: создаётся буквальный файл с шестью иксами в имени, второй
# вызов подряд падает «File exists», переменная остаётся пустой — и тест молча
# проверяет не то, что собирался. GNU mktemp такой шаблон принимает, поэтому на
# Linux/Windows дефект невидим и всплывает только на macOS-джобе CI.
# Расширение добавляет mktemp_suffix из framework.sh.
_mt_files=("${_all_sh[@]}")
for _t in "$TESTS_DIR"/lib/*.sh "$TESTS_DIR"/run_tests.sh; do
    [ -f "$_t" ] && _mt_files+=("$_t")
done
# Код, а не комментарии: те цитируют дефектный шаблон, объясняя его. Строка-
# комментарий отсекается самим выражением (первый непробельный символ строки —
# не `#`), поэтому хватает одного grep на все файлы вместо пары на каждый.
mktemp_offenders="$(_basenames "$(grep -lE \
    '^[[:space:]]*([^#[:space:]].*)?mktemp( -d)? "?[^"]*XXXXXX\.' "${_mt_files[@]}" 2>/dev/null)")"
assert_empty "ни один тест не ставит расширение после XXXXXX" "$mktemp_offenders"
assert_contains "framework отдаёт хелпер mktemp_suffix" "mktemp_suffix()" "$(cat "$TESTS_DIR/lib/framework.sh")"

# Хелпер обязан реально создавать файл с нужным расширением и уникальным именем —
# инвариант проверяем вызовом, а не чтением исходника.
_mt1=$(mktemp_suffix "${TMPDIR:-/tmp}/gr_mktemp_" .ini)
_mt2=$(mktemp_suffix "${TMPDIR:-/tmp}/gr_mktemp_" .ini)
if [ -f "$_mt1" ]; then pass "mktemp_suffix создаёт файл"; else fail "mktemp_suffix создаёт файл" "$_mt1" "файла нет"; fi
case "$_mt1" in *.ini) pass "mktemp_suffix сохраняет расширение" ;; *) fail "mktemp_suffix сохраняет расширение" "*.ini" "$_mt1" ;; esac
case "$_mt1" in *XXXXXX*) fail "mktemp_suffix подставляет иксы" "случайное имя" "$_mt1" ;; *) pass "mktemp_suffix подставляет иксы" ;; esac
if [ "$_mt1" != "$_mt2" ]; then pass "два вызова подряд дают разные имена"; else fail "два вызова подряд дают разные имена" "разные" "$_mt1"; fi
rm -f "$_mt1" "$_mt2"

# ══════════════════════════════════════════════════════════════
suite "silencedetect: отрицательные метки не теряются"
# ══════════════════════════════════════════════════════════════
# ffmpeg печатает и "silence_start: -0.0261224". Шаблон без знака давал ПУСТОЕ
# значение (SH ронял awk на "(+12.3)/2", PS1 молча выбрасывал всю паузу).
assert_contains "SH: шаблон silence_start учитывает знак"  "silence_start: -?[0-9.]+" "$ffsh"
assert_contains "SH: шаблон silence_end учитывает знак"    "silence_end: -?[0-9.]+"   "$ffsh"
assert_contains "PS1: шаблон silence_start учитывает знак" 'silence_start:\s+(-?[\d.]+)' "$ffps1"
assert_contains "PS1: шаблон silence_end учитывает знак"   'silence_end:\s+(-?[\d.]+)'   "$ffps1"

# ══════════════════════════════════════════════════════════════
suite "переносимость: моки исполняемы, sed без GNU-расширений"
# ══════════════════════════════════════════════════════════════
# Права на файл хранит git, а не рабочая копия: на Windows core.filemode=false,
# поэтому новый мок коммитится с режимом 100644 и локально это незаметно — bash
# запускает его по имени файла. На Linux/macOS такой файл не исполняется вовсе:
# `command -v "$MOCKS_DIR/curl"` возвращает неуспех, и продакшн-скрипт честно
# сообщает «нужен curl, но он не найден» — падает не один assert, а весь suite,
# который через мок ходит (test_21 — 34 провала, test_07 — 2).
_nonexec_mocks=""
while IFS= read -r _ln; do
    [ -n "$_ln" ] || continue
    _mode="${_ln%% *}"; _path="${_ln##*	}"
    # .cmd исполняется через cmd.exe и на Unix не запускается в принципе.
    case "$_path" in *.cmd) continue ;; esac
    [ "$_mode" = "100755" ] || _nonexec_mocks="$_nonexec_mocks $(basename "$_path"):$_mode"
done <<EOF
$(git -C "$PROJECT_DIR" ls-files -s tests/mocks 2>/dev/null)
EOF
assert_empty "все моки (кроме .cmd) записаны в git с +x" "$_nonexec_mocks"

# `\|` внутри BRE — расширение GNU sed. BSD sed (macOS) трактует его как литерал,
# подстановка молча не срабатывает и функция возвращает пустое значение вместо
# найденного. Ошибки при этом нет: разбор JSON просто отдавал пустоту для чисел и
# true/false, и падало это только на macOS-джобе. Альтернатива — класс символов
# или отдельный вызов sed.
_sed_alt=""
for _s in "$PROJECT_DIR"/ffmpeg/*.sh "$PROJECT_DIR"/yt-dlp/*.sh; do
    [ -f "$_s" ] || continue
    if grep -v '^[[:space:]]*#' "$_s" | grep -F 'sed' | grep -qF '\|'; then
        _sed_alt="$_sed_alt $(basename "$_s")"
    fi
done
assert_empty "нет BRE-альтернации '\\|' в sed (BSD sed её не понимает)" "$_sed_alt"

# ══════════════════════════════════════════════════════════════
suite "функции, печатающие в stdout, не зовутся через \$( )"
# ══════════════════════════════════════════════════════════════
# Класс дефекта, сработавший в этом проекте дважды. Шапка remote_client.sh
# разбирает его на примере remote_http («подстановка команд выполнит функцию в
# подоболочке»), а соседний remote_upload в него же и провалился: печатал
# прогресс-бар и одновременно возвращал upload_id через stdout — служба получала
# идентификатор вместе с баром и обязана была отвечать 400 на каждом файле.
# Тест этого не увидел, потому что подменил show_progress_bar пустышкой.
#
# Проверка статическая и потому не зависит от того, что подменили моки: строим
# транзитивное замыкание «функция печатает» от корневого набора и запрещаем
# любое её появление внутри $( ). Три прохода: цепочки глубже трёх в этих
# файлах нет (show_progress_bar → remote_report_upload → remote_upload).
_scan_sources=()
for _s in "$PROJECT_DIR"/ffmpeg/*.sh "$PROJECT_DIR"/yt-dlp/*.sh; do
    [ -f "$_s" ] && _scan_sources+=("$_s")
done

# Все объявленные функции — чтобы рёбра графа вызовов не забивались именами
# переменных. Полный перебор «функция × печатающая» на каждом проходе стоил бы
# десятки тысяч форков grep; здесь два прохода awk и замыкание в памяти.
_all_fns="$(grep -hoE '^[a-z_][a-z0-9_]*\(\)[[:space:]]*\{' "${_scan_sources[@]}" | sed 's/().*$//' | sort -u | tr '\n' ' ')"
_fn_edges="$(awk -v known=" $_all_fns " '
    /^[a-z_][a-z0-9_]*\(\)[[:space:]]*\{/ { fn = $0; sub(/\(\).*/, "", fn); next }
    /^\}/ { fn = ""; next }
    fn != "" {
        line = $0
        sub(/#.*/, "", line)
        # Вызов с перенаправлением в stderr не загрязняет stdout — такие рёбра
        # не строим, иначе расширенный regex выше дал бы ложные срабатывания
        # на limit_output_template и его соседях.
        # Проверяем ИСХОДНУЮ строку ($0), а не очищенную от комментариев: наивный
        # sub(/#.*/) режет и по решётке внутри ${#var}, унося с собой >&2 в конце.
        # Апострофов здесь быть не может: awk-программа лежит в одинарных кавычках
        # оболочки, и любой апостроф закрыл бы её (проверено — рёбра исчезали все).
        if ($0 ~ />&2/) next
        n = split(line, tok, /[^A-Za-z0-9_]+/)
        for (i = 1; i <= n; i++) {
            if (tok[i] == "" || tok[i] == fn) continue
            if (index(known, " " tok[i] " ") > 0) print fn "\t" tok[i]
        }
    }
' "${_scan_sources[@]}" | sort -u)"

_printers=" show_progress_bar log_msg log_info log_ok log_warn log_error log_header "
_changed=1
while [ "$_changed" = "1" ]; do
    _changed=0
    while IFS=$'\t' read -r _caller _callee; do
        [ -n "$_caller" ] || continue
        case "$_printers" in *" $_caller "*) continue ;; esac
        case "$_printers" in *" $_callee "*) _printers="$_printers$_caller "; _changed=1 ;; esac
    done <<< "$_fn_edges"
done

# Одна альтернация на файл вместо grep'а на каждую функцию.
_printers_re="$(printf '%s' "$_printers" | sed -e 's/^ //' -e 's/ $//' -e 's/ /|/g')"
_subst_offenders=""
for _s in "${_scan_sources[@]}"; do
    _hit="$(grep -v '^[[:space:]]*#' "$_s" | grep -oE "\\\$\([[:space:]]*($_printers_re)([[:space:]]|\))" | head -1)"
    [ -n "$_hit" ] && _subst_offenders="$_subst_offenders $(basename "$_s"):$_hit"
done
assert_empty "ни одна печатающая функция не вызвана через \$( )" "$_subst_offenders"

# Каждая log_*-функция production обязана быть корнем: иначе добавленный log_debug
# молча выпадет из графа, и правило ослабнет тем же способом, каким уже ослабло.
_missing_roots=""
for _lf in $(printf '%s' "$_all_fns" | tr ' ' '\n' | grep -E '^log_' | sort -u); do
    case "$_printers" in *" $_lf "*) ;; *) _missing_roots="$_missing_roots $_lf" ;; esac
done
assert_empty "все log_*-функции production перечислены в корнях замыкания" "$_missing_roots"

# Негативная самопроверка: синтетический нарушитель ОБЯЗАН ловиться. Без неё
# правило зеленело бы и при сломанном построении графа.
_neg_probe="$(mktemp_suffix "${TMPDIR:-/tmp}/gr_closure_" .sh)"
cat > "$_neg_probe" <<'NEGEOF'
#!/bin/bash
log_warn()  { echo "[WARN] $*"; }
helper() {
    log_warn "печатает в stdout"
    printf 'value'
}
main() {
    x=$(helper)
    echo "$x"
}
NEGEOF
_neg_fns="$(grep -hoE '^[a-z_][a-z0-9_]*\(\)[[:space:]]*\{' "$_neg_probe" | sed 's/().*$//' | sort -u | tr '\n' ' ')"
_neg_edges="$(awk -v known=" $_neg_fns " '
    /^[a-z_][a-z0-9_]*\(\)[[:space:]]*\{/ { fn = $0; sub(/\(\).*/, "", fn); next }
    /^\}/ { fn = ""; next }
    fn != "" {
        line = $0
        sub(/#.*/, "", line)
        if ($0 ~ />&2/) next
        n = split(line, tok, /[^A-Za-z0-9_]+/)
        for (i = 1; i <= n; i++) {
            if (tok[i] == "" || tok[i] == fn) continue
            if (index(known, " " tok[i] " ") > 0) print fn "\t" tok[i]
        }
    }
' "$_neg_probe" | sort -u)"
_neg_printers=" log_warn "
_neg_changed=1
while [ "$_neg_changed" = "1" ]; do
    _neg_changed=0
    while IFS=$'\t' read -r _c1 _c2; do
        [ -n "$_c1" ] || continue
        case "$_neg_printers" in *" $_c1 "*) continue ;; esac
        case "$_neg_printers" in *" $_c2 "*) _neg_printers="$_neg_printers$_c1 "; _neg_changed=1 ;; esac
    done <<< "$_neg_edges"
done
_neg_re="$(printf '%s' "$_neg_printers" | sed -e 's/^ //' -e 's/ $//' -e 's/ /|/g')"
_neg_hit="$(grep -v '^[[:space:]]*#' "$_neg_probe" | grep -oE "\\\$\([[:space:]]*($_neg_re)([[:space:]]|\))" | head -1)"
rm -f "$_neg_probe"
if [ -n "$_neg_hit" ]; then
    pass "синтетический нарушитель \$(helper) ловится замыканием"
else
    fail "синтетический нарушитель \$(helper) ловится замыканием" "совпадение" "совпадения нет"
fi

# Замыкание обязано что-то находить: пустой список печатающих функций сделал бы
# проверку выше вечнозелёной (ровно тот дефект, что и у барьера приватности).
case "$_printers" in
    *" remote_upload "*) pass "замыкание доходит до remote_upload (через remote_report_upload)" ;;
    *) fail "замыкание доходит до remote_upload" "remote_upload в списке печатающих" "$_printers" ;;
esac
case "$_printers" in
    *" remote_submit "*) pass "замыкание доходит до remote_submit (через log_msg)" ;;
    *) fail "замыкание доходит до remote_submit" "remote_submit в списке печатающих" "$_printers" ;;
esac

# ══════════════════════════════════════════════════════════════
suite "приватность: адрес и ключ службы не в репозитории"
# ══════════════════════════════════════════════════════════════
# Литеральный адрес службы или ключ в коммитимом файле — это утечка, а
# репозиторий публичный. Ищем по форме, а не по конкретному значению:
# конкретные значения нельзя записать в тест по той же причине.
_priv_hits="$(git -C "$PROJECT_DIR" grep -nIE \
    'https?://(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9]+\.[0-9]+' \
    -- ':!tests/*' ':!docs/*' 2>/dev/null || true)"
assert_empty "нет приватных IP в URL" "$_priv_hits"

# Схема хранения та же, что у yt-dlp: рабочий config.ini не коммитится, а в
# репозитории лежит config.ini.example. Поэтому адрес и ключ пишутся в личный
# config.ini открытым текстом, а барьер приватности смотрит в шаблон.
#
# Сначала — что шаблон вообще отслеживается, а рабочий конфиг нет. Без этой пары
# проверок обе следующие бессмысленны: `git grep` по нетрекаемому пути молча
# возвращает пусто, assert_empty проходит, и барьер становится вечнозелёным.
# Именно так он и сломался бы, если бы ffmpeg/config.ini просто ушёл в .gitignore.
_tracked_example="$(git -C "$PROJECT_DIR" ls-files -- 'ffmpeg/config.ini.example' 2>/dev/null || true)"
assert_contains "ffmpeg/config.ini.example отслеживается" "ffmpeg/config.ini.example" "$_tracked_example"

_tracked_cfg="$(git -C "$PROJECT_DIR" ls-files -- 'ffmpeg/config.ini' 2>/dev/null || true)"
assert_empty "ffmpeg/config.ini НЕ отслеживается" "$_tracked_cfg"

_key_hits="$(git -C "$PROJECT_DIR" grep -nIE \
    '^[[:space:]]*api_key[[:space:]]*=[[:space:]]*[^$[:space:]].*' \
    -- 'ffmpeg/config.ini.example' 'yt-dlp/config.ini.example' 2>/dev/null || true)"
assert_empty "api_key в шаблоне пуст" "$_key_hits"

# endpoint — тем же правилом: подставлять туда живой адрес нельзя даже разово.
_ep_hits="$(git -C "$PROJECT_DIR" grep -nIE \
    '^[[:space:]]*endpoint[[:space:]]*=[[:space:]]*[^$[:space:]].*' \
    -- 'ffmpeg/config.ini.example' 2>/dev/null || true)"
assert_empty "endpoint в шаблоне пуст" "$_ep_hits"

# ══════════════════════════════════════════════════════════════
suite "bash 3.2: фигурные скобки с запятой внутри \"\$( … \" … \" … )\""
# ══════════════════════════════════════════════════════════════
# В bash 3.2 (системный на macOS) внутри `"$( … )"` вложенные двойные кавычки не
# образуют строку: содержимое оказывается голым и попадает под brace expansion.
# Шаблон вида `@{gpu=@('a','b');cpu=@('c')}` теряет фигурные скобки, и PowerShell
# получает синтаксический мусор. Ловится ТОЛЬКО когда внутри скобок есть запятая,
# поэтому соседние строки без неё проходят — дефект жил в macOS-линии CI
# незамеченным, пока весь набор стоял красным по другой причине.
#
# Сам этот файл исключён из обхода: ниже лежит синтетический нарушитель для
# негативной самопроверки, и без исключения правило ловило бы собственную улику.
_brace_offenders=""
while IFS= read -r _hit; do
    [ -n "$_hit" ] || continue
    _brace_offenders="$_brace_offenders ${_hit%%:*}"
done <<EOF
$(grep -rnE --exclude=test_guardrails.sh '"\$\([a-zA-Z_][a-zA-Z_0-9]* "[^"]*\{[^}]*,[^}]*\}' "$TESTS_DIR" 2>/dev/null || true)
EOF
assert_empty "ни один тест не прячет {a,b} во вложенных кавычках подстановки" "$_brace_offenders"

# Негативная самопроверка: синтетический нарушитель обязан ловиться, иначе правило
# зеленело бы и при сломанном grep'е.
_brace_probe="$(mktemp_suffix "${TMPDIR:-/tmp}/gr_brace_" .sh)"
cat > "$_brace_probe" <<'BRACEEOF'
assert_eq "x" "y" "$(run_ps "([pscustomobject]@{gpu=@('a','b');cpu=@('c')})")"
BRACEEOF
_brace_neg="$(grep -nE '"\$\([a-zA-Z_][a-zA-Z_0-9]* "[^"]*\{[^}]*,[^}]*\}' "$_brace_probe" || true)"
assert_not_empty "синтетический нарушитель ловится" "$_brace_neg"
rm -f "$_brace_probe"

# ══════════════════════════════════════════════════════════════
suite "config.ini: \${ENV} во всех PS1-ридерах по одному алгоритму"
# ══════════════════════════════════════════════════════════════
# Прежний '\$\{(\w+)\}' молча оставлял ${MY-VAR} литералом и подставлял ${1X},
# тогда как SH и CMD требуют идентификатор — один config.ini давал разное.
# В обоих GUI предупреждение не имеет права идти через Write-Host: в EXE
# (-noConsole) это отдельный MessageBox на каждое вхождение.
for _f in ffmpeg/FFmpeg_Converter_run_v21.ps1 ffmpeg/FFmpeg_Converter_run_win_v21.ps1 \
          yt-dlp/Downloading_from_YouTube_v21.ps1; do
    _src="$(cat "$PROJECT_DIR/$_f")"
    assert_not_contains "$_f: нет прежнего \\w+-шаблона" "'\\\$\\{(\\w+)\\}'" "$_src"
    assert_contains     "$_f: подстановка через Expand-ConfigEnv" 'Expand-ConfigEnv $val' "$_src"
done
for _f in ffmpeg/FFmpeg_Converter_run_win_v21.ps1 yt-dlp/Downloading_from_YouTube_v21.ps1; do
    assert_not_contains "$_f: WARN подстановки не через Write-Host" 'Write-Host "WARN: переменная' \
        "$(cat "$PROJECT_DIR/$_f")"
done

# ══════════════════════════════════════════════════════════════
suite "тесты не трогают рабочие конфиги пользователя"
# ══════════════════════════════════════════════════════════════
# ffmpeg/config.ini и yt-dlp/config.ini — рабочие файлы: адрес и ключ службы, прокси,
# cookies. test_13 на время прогона ПОДМЕНЯЛ ffmpeg/config.ini, откладывая настоящий в
# config.ini.parity-bak (не закрыт .gitignore): оборванный прогон оставлял заглушку на
# месте конфига, а конфиг с ключом — добычей авто-коммита в публичный репозиторий.
# Тест, которому нужен config.ini рядом со скриптом, копирует скрипт во временный
# каталог (test_12, test_13). Строки-комментарии не считаются.
_cfg_re='\$PROJECT_DIR/(ffmpeg|yt-dlp)/(config\.ini|channels\.txt)(["'"'"' ;)]|$)'
_cfg_offenders="$(grep -rnE --include='*.sh' --exclude=test_guardrails.sh "$_cfg_re" "$TESTS_DIR" 2>/dev/null \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
assert_empty "ни один тест не обращается к рабочему config.ini / channels.txt" "$_cfg_offenders"
# Негативная самопроверка: синтетический нарушитель обязан ловиться.
_cfg_probe="$(mktemp_suffix "${TMPDIR:-/tmp}/gr_cfg_" .sh)"
printf '%s\n' 'cp "$BOM_CFG" "$PROJECT_DIR/ffmpeg/config.ini"' > "$_cfg_probe"
assert_not_empty "синтетический нарушитель ловится" "$(grep -nE "$_cfg_re" "$_cfg_probe" || true)"
rm -f "$_cfg_probe"

summary
