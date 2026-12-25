#!/bin/bash
# Сверяем секцию и ключ каждого читателя с шаблоном и исключениями YAML.
TESTS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(cd "$TESTS_DIR/.." && pwd)"

source "$TESTS_DIR/lib/framework.sh"

# Имена ключей из config.ini (строки "key = ..." вне комментариев/секций)
keys_of() { grep -oE '^[[:space:]]*[a-z_]+[[:space:]]*=' "$1" | sed 's/[[:space:]=]//g'; }

# Пустой список ключей означал бы «всё в порядке» при полностью отсутствующем
# шаблоне — проверяем, что читать вообще есть что.
assert_nonempty_keys() {
    local label="$1" file="$2" n
    n="$(keys_of "$file" 2>/dev/null | grep -c .)"
    if [ "$n" -gt 0 ]; then pass "$label: шаблон читается ($n ключей)"
    else fail "$label: шаблон читается" "ключи найдены" "нет файла или ключей: $file"; fi
}

keys_sec_of() {
    awk '/^[[:space:]]*\[[^]]+\][[:space:]]*$/ { s = $0; gsub(/^[[:space:]]*\[|\][[:space:]]*$/, "", s); s = tolower(s); next }
         /^[[:space:]]*[a-z_]+[[:space:]]*=/ { k = $0; sub(/^[[:space:]]*/, "", k); sub(/[[:space:]]*=.*/, "", k); print s "/" k }' "$1"
}
_rs_files=(); _rs_lists=()
key_sec_is_read() {
    local file="$1" pair="$2" list="" i
    for i in "${!_rs_files[@]}"; do
        [ "${_rs_files[i]}" = "$file" ] && { list="${_rs_lists[i]}"; break; }
    done
    if [ -z "$list" ]; then
        case "$file" in
            *.sh)  list=$'\n'"$(grep -oE 'read_config[[:space:]]+"[a-z_]+"[[:space:]]+"[a-z_]+"' "$file" | awk -F'"' '{print $4 "/" $2}')"$'\n' ;;
            *.ps1) list=$'\n'"$(grep -oE 'Read-Config(Enum|Bool)?[[:space:]]+"[a-z_]+"[[:space:]]+"[a-z_]+"' "$file" | awk -F'"' '{print $4 "/" $2}')"$'\n' ;;
            *.cmd) list=$'\n'"$(awk 'match($0, /"!_section!"=="[a-z_]+"/) { s = substr($0, RSTART + 15, RLENGTH - 16) }
                                     match($0, /_key!"=="[a-z_]+"/) { print s "/" substr($0, RSTART + 9, RLENGTH - 10) }' "$file")"$'\n' ;;
            */rust) list=$'\n'"$(find "$file/src" -name '*.rs' ! -name tests.rs -exec grep -hoE '"[a-z_]+\.[a-z_]+"' {} + | tr -d '"' | tr . /)"$'\n' ;;
        esac
        _rs_files+=("$file"); _rs_lists+=("$list")
    fi
    case "$list" in *$'\n'"$pair"$'\n'*) return 0 ;; esac
    return 1
}

suite "ffmpeg: каждый ключ config.ini читается в run.sh/run.cmd/run.ps1 (с секцией)"
FF="$PROJECT_DIR/ffmpeg"
assert_nonempty_keys "ffmpeg" "$FF/config.ini.example"
while IFS= read -r pair; do
    [ -z "$pair" ] && continue
    for plat in FFmpeg_Converter_run_v22.sh FFmpeg_Converter_run_v22.cmd FFmpeg_Converter_run_v22.ps1 FFmpeg_Converter_run_win_v22.ps1 rust; do
        if key_sec_is_read "$FF/$plat" "$pair"; then pass "ffmpeg '$pair' в $plat"
        else fail "ffmpeg '$pair' в $plat" "читается" "отсутствует"; fi
    done
done < <(keys_sec_of "$FF/config.ini.example")

# Негативная самопроверка: ключ, прочитанный в ДРУГОЙ секции, не засчитывается.
if key_sec_is_read "$FF/FFmpeg_Converter_run_v22.sh" "nosuch/enabled"; then
    fail "чтение [remote] enabled не засчитывается за [nosuch] enabled" "не засчитано" "засчитано"
else
    pass "чтение [remote] enabled не засчитывается за [nosuch] enabled"
fi

# ── yt-dlp: минимум один читатель (нет мёртвых ключей) ────────────────────
suite "yt-dlp: читается каждая пара секция/ключ, исключения только по YAML"
YT="$PROJECT_DIR/yt-dlp"
assert_nonempty_keys "yt-dlp" "$YT/config.ini.example"
only=$(awk '/^    sh_only:/{p=1;next} p && $1=="-" {print "batch/" $2}' "$TESTS_DIR/config-key-contract.yaml")
while IFS= read -r pair; do
    for plat in Downloading_from_YouTube_v22.sh Downloading_from_YouTube_v22.ps1 rust; do
        if [[ $plat != *.sh && $'\n'$only$'\n' == *$'\n'"$pair"$'\n'* ]]; then continue; fi
        if key_sec_is_read "$YT/$plat" "$pair"; then pass "yt-dlp '$pair' в $plat"
        else fail "yt-dlp '$pair' в $plat" "читается" "отсутствует"; fi
    done
done < <(keys_sec_of "$YT/config.ini.example")

summary
