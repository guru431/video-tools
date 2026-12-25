#!/bin/bash
# Этот файл — первая половина одной программы: он читает config.ini в переменные
# и в самом конце `source`-ит FFmpeg_Converter_script.sh, который их потребляет.
# Для ShellCheck это два несвязанных файла, а присваивания через printf -v
# он также не видит (SC2034 и SC2154).
# shellcheck disable=SC2034,SC2154

# ============================================================
# FFmpeg Converter — Конфигурация (Bash / Linux)
# ============================================================

# BASH_SOURCE[0], а не $0: при прямом запуске они совпадают, но при дот-сорсинге из
# теста $0 — это уже путь тестового файла, и SCRIPT_DIR указал бы не туда.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/config.ini"

# --- Авто-определение ffmpeg рядом со скриптом ---
if [ -x "$SCRIPT_DIR/ffmpeg" ]; then
	ffmpeg="$SCRIPT_DIR/ffmpeg"
elif [ -f "$SCRIPT_DIR/ffmpeg.exe" ]; then
	ffmpeg="$SCRIPT_DIR/ffmpeg.exe"
else
	ffmpeg="ffmpeg"
fi

# --- Чтение config.ini ---
# Индексированные массивы поддерживает и системный bash 3.2 на macOS.
CONFIG_SECTIONS=()
CONFIG_KEYS=()
CONFIG_VALUES=()
CONFIG_LOADED_FILE=""

config_find_key() {
	local i
	[ "${CONFIG_KEYS[0]+set}" = set ] || return 1
	for ((i=0; i<${#CONFIG_KEYS[@]}; i++)); do
		if [[ "${CONFIG_SECTIONS[i]}" == "$1" && "${CONFIG_KEYS[i]}" == "$2" ]]; then
			CONFIG_INDEX=$i
			return 0
		fi
	done
	return 1
}

load_ffconv_config() {
	CONFIG_LOADED_FILE="$CONFIG_FILE"
	CONFIG_SECTIONS=()
	CONFIG_KEYS=()
	CONFIG_VALUES=()
	[ -f "$CONFIG_FILE" ] || return 0

	local line section="" key value _qhead _q _sub_guard _vn _quiet
	local _ncm_on=false
	if shopt -q nocasematch; then _ncm_on=true; fi
	shopt -s nocasematch
	# bash ≥ 5.2 (patsub_replacement): `&` в строке замены ${v//шаблон/замена}
	# означает найденный текст. Значение переменной окружения с `&` (URL с
	# query `?a=1&b=2`) превращалось в 32 повтора мусора — `&` вставлял обратно
	# ${VAR}, и цикл подстановки ниже крутился до предела. Кавычки вокруг замены
	# тут не выход: на bash 3.2 они уезжают в результат буквально (см. шапку
	# remote_client.sh). До 5.2 опции нет, и `&` там и так обычный символ.
	local _psr_on=false
	if shopt -q patsub_replacement 2>/dev/null; then _psr_on=true; shopt -u patsub_replacement; fi
	while IFS= read -r line || [ -n "$line" ]; do
		# Trim через bash parameter expansion (см. yt-dlp/Downloading_from_YouTube_v22.sh
		# — sed-fork на Windows Git Bash слишком медленный из-за cygwin overhead).
		line="${line#"${line%%[![:space:]]*}"}"
		line="${line%"${line##*[![:space:]]}"}"
		line="${line%$'\r'}"
		# UTF-8 BOM в начале файла. Notepad и часть редакторов Windows сохраняют его по
		# умолчанию, а он приклеивается к ПЕРВОЙ строке: регэксп секции ^\[…\]$ на ней
		# не совпадал, [folders] не находилась вовсе, и скрипт молча брал умолчания —
		# «[ОШИБКА] Папка источника не найдена: …/_video_/0». PS1 читал тот же файл верно.
		line="${line#$'\xEF\xBB\xBF'}"
		[[ -z "$line" || "$line" == \#* ]] && continue

		if [[ "$line" =~ ^\[([^]]+)\]$ ]]; then
			section="${BASH_REMATCH[1]}"
			continue
		fi

		if [ -n "$section" ] && [[ "$line" =~ ^([^=]+)=[[:space:]]*(.*) ]]; then
			key="${BASH_REMATCH[1]}"
			key="${key%"${key##*[![:space:]]}"}"
			value="${BASH_REMATCH[2]}"
			# Первое вхождение ключа побеждает, даже когда его значение пустое.
			if config_find_key "$section" "$key"; then continue; fi
			_qhead=""
			# " #" внутри ведущего значения в кавычках — часть значения: «Копировать
			# как путь» для папки «C:\video #1» даёт "C:\video #1", и срез оставлял
			# "C:\video. Комментарий ищется только после закрывающей кавычки.
			case "$value" in
				'"'*'"'*|"'"*"'"*)
					_q="${value:0:1}"; value="${value:1}"
					_qhead="${_q}${value%%"$_q"*}${_q}"; value="${value#*"$_q"}" ;;
				'"'*|"'"*) _qhead="$value"; value="" ;;
			esac
			if [[ "$value" == *" #"* ]]; then
				value="${value%% #*}"
				value="${value%"${value##*[![:space:]]}"}"
			fi
			value="${_qhead}${value}"
			# Подстановка ${ENV_VAR} из окружения (паритет с yt-dlp). Не задана → пусто + WARN.
			# Кроме секции [remote]: там TRANSCODE_URL/TRANSCODE_API_KEY не заданы у
			# всех, кто удалённым бэкендом не пользуется (а он выключен по умолчанию),
			# и WARN печатался бы на каждом запуске. Про незаданную переменную громко
			# говорит remote_preflight — ровно тогда, когда она действительно нужна.
			# То же для [asr]: ASR_URL/ASR_API_KEY — о пустом адресе говорит asr_preflight.
			# Два ограничителя, и оба обязательны: имя обязано быть валидным
			# идентификатором (`${}` и `${A-B}` роняли `${!_vn}` с «invalid variable
			# name», значение терялось молча), и число итераций ограничено —
			# самоссылка (SELF='${SELF}' в окружении) давала вечный цикл.
			_sub_guard=0
			_quiet=false
			if [[ "$section" == remote || "$section" == asr ]]; then _quiet=true; fi
			# Имена placeholders регистрозависимы, как String.Replace в PS1.
			# nocasematch нужен только ключам/секциям: иначе ${Var}/${VAR}
			# заменяются одновременно значением первой переменной.
			shopt -u nocasematch
			while [[ "$value" == *'${'*'}'* ]] && [ "$_sub_guard" -lt 32 ]; do
				_sub_guard=$((_sub_guard + 1))
				_vn="${value#*\$\{}"; _vn="${_vn%%\}*}"
				if [[ ! "$_vn" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
					echo "WARN: '\${$_vn}' — недопустимое имя переменной окружения, оставлено как есть" >&2
					break
				fi
				[ -n "${!_vn:-}" ] || $_quiet || echo "WARN: переменная $_vn не задана" >&2
				local marker='${'$_vn'}' replacement="${!_vn:-}" remainder
				if [[ $replacement == *"$marker"*"$marker"* ]]; then
					echo 'WARN: рекурсивное удвоение переменной окружения' >&2
					value=""; break
				fi
				remainder="${value//"$marker"/}"
				if (( ${#remainder} + (${#value}-${#remainder}) / ${#marker} * ${#replacement} > 1000000 )); then
					echo 'WARN: подстановка переменных превысила допустимую длину' >&2
					value=""; break
				fi
				value="${value//\$\{$_vn\}/${!_vn:-}}"
			done
			if [ "$_sub_guard" -eq 32 ] && [[ "$value" == *'${'*'}'* ]]; then
				echo 'WARN: превышен лимит подстановок переменных окружения (32), остаток оставлен как есть' >&2
			fi
			shopt -s nocasematch
			# Кавычки вокруг значения — обычный результат «Копировать как путь» в
			# проводнике Windows. Без снятия путь «"C:/video/in"» не находился ни на
			# одной платформе, а PS1 вдобавок падал исключением IsPathRooted.
			if [ ${#value} -ge 2 ]; then
				case "$value" in
					'"'*'"') value="${value#\"}"; value="${value%\"}" ;;
					"'"*"'") value="${value#\'}"; value="${value%\'}" ;;
				esac
			fi
			CONFIG_SECTIONS+=("$section")
			CONFIG_KEYS+=("$key")
			CONFIG_VALUES+=("$value")
		fi
	done < "$CONFIG_FILE"

	if ! $_ncm_on; then shopt -u nocasematch; fi
	if $_psr_on; then shopt -s patsub_replacement; fi
}

read_config() {
	local result="${3:-}" _ncm_on=false
	if [ "$CONFIG_FILE" != "$CONFIG_LOADED_FILE" ]; then load_ffconv_config; fi
	if shopt -q nocasematch; then _ncm_on=true; fi
	shopt -s nocasematch
	if config_find_key "$2" "$1"; then result="${CONFIG_VALUES[CONFIG_INDEX]}"; fi
	if ! $_ncm_on; then shopt -u nocasematch; fi
	# Четвёртый аргумент — переменная результата; пятый задаёт умолчание для флага.
	if [ "$#" -ge 5 ]; then to_flag "$result" "$5" result; fi
	if [ -n "${4:-}" ]; then printf -v "$4" '%s' "$result"; else printf '%s\n' "$result"; fi
}

# Конвертирует формат config.ini (+value / -value) в формат скрипта (:+:value / :-:value)
to_flag() {
	local val="$1"
	local flag_value
	case "$val" in
		'') flag_value="$2" ;;
		+*) flag_value=":+:${val:1}" ;;
		-*) flag_value=":-:${val:1}" ;;
		*) flag_value=":+:$val" ;;
	esac
	if [ -n "${3:-}" ]; then printf -v "$3" '%s' "$flag_value"; else printf '%s\n' "$flag_value"; fi
}

# --- Загрузка настроек из config.ini ---
read_config "source" "folders" "_video_/0" folder_sources
read_config "destination" "folders" "_video_/1" folder_destination
# Нормализуем Windows-разделители (стоковый config содержит "_video_\0").
folder_sources="${folder_sources//\\//}"
folder_destination="${folder_destination//\\//}"
# Абсолютным считаем POSIX-путь (/...) и Windows-диск (C:...); иначе резолвим от папки скрипта.
case "$folder_sources" in
	/*|[A-Za-z]:*) ;;
	*) folder_sources="$SCRIPT_DIR/$folder_sources" ;;
esac
case "$folder_destination" in
	/*|[A-Za-z]:*) ;;
	*) folder_destination="$SCRIPT_DIR/$folder_destination" ;;
esac

read_config "audio_only" "options" "no" audio_only
read_config "merge_files" "options" "no" merge_files
read_config "create_frame" "options" "no" create_frame
read_config "contact_sheet" "options" "0" contact_sheet
read_config "tracks" "audio" "auto" audio_tracks
read_config "frame_interval" "options" "1" frame_interval
read_config "copy_codecs" "options" "no" copy_codecs
read_config "extract_audio_copy" "options" "no" extract_audio_copy
read_config "overwrite_existing" "options" "no" overwrite_existing

read_config "codec" "audio" "+aac" audio_codec ":+:aac"
read_config "channels" "audio" "+2" audio_number_channels ":+:2"
read_config "bitrate" "audio" "+128" audio_bitrate ":+:128"
read_config "sampling_rate" "audio" "+48000" audio_sampling_rate ":+:48000"
read_config "normalize" "audio" "-loudnorm" audio_normalize ":-:loudnorm"

read_config "codec" "video" "+libx264" video_codec ":+:libx264"
read_config "resolution" "video" "+1280x720" video_resolution ":+:1280x720"
read_config "bitrate" "video" "-3000" video_bitrate ":-:3000"
read_config "framerate" "video" "+30" video_number_frames ":+:30"
read_config "rotation" "video" "-2" video_rotation ":-:2"
read_config "subtitles" "video" "-burn" video_subtitles ":-:burn"
read_config "quality" "video" "-23" video_quality ":-:23"
read_config "keep_aspect_ratio" "video" "+yes" keep_aspect_ratio ":+:yes"
read_config "container" "video" "+mp4" output_container ":+:mp4"

read_config "threads" "performance" "+4" multithreads ":+:4"
read_config "parallel_files" "performance" "-2" parallel_files ":-:2"

read_config "hw_accel" "gpu" "-intel" hw_accel ":-:intel"
read_config "preset" "gpu" "-p5" gpu_preset ":-:p5"
read_config "tune" "gpu" "-hq" gpu_tune ":-:hq"
read_config "rc" "gpu" "-vbr" gpu_rc ":-:vbr"

read_config "playback_speed" "speed" "-1.0" playback_speed ":-:1.0"

read_config "start" "split" "-01-00-00" start_coding ":-:01-00-00"
read_config "length" "split" "-00-05-00" length_coding ":-:00-05-00"
read_config "split_by_silence" "split" "no" split_by_silence
read_config "silence_duration" "split" "2.0" silence_duration
read_config "silence_threshold" "split" "-30dB" silence_threshold

read_config "enabled" "remote" "no" remote_enabled
read_config "endpoint" "remote" "" remote_endpoint
read_config "api_key" "remote" "" remote_api_key
read_config "api_key_command" "remote" "" remote_api_key_command
read_config "prefer" "remote" "auto" remote_prefer
read_config "wait_timeout" "remote" "1800" remote_wait_timeout
read_config "stall_timeout" "remote" "900" remote_stall_timeout
read_config "on_failure" "remote" "abort" remote_on_failure

# Распознавание речи. Адрес — списком через пробел; нормализация и проверка —
# в asr_client.sh (asr_split_endpoints / asr_validate_config), как у [remote].
read_config "enabled" "asr" "no" asr_enabled
read_config "endpoint" "asr" "" asr_endpoint
read_config "api_key" "asr" "" asr_api_key
read_config "api_key_command" "asr" "" asr_api_key_command
read_config "pinned_pubkey" "asr" "" asr_pinned_pubkey
read_config "language" "asr" "ru" asr_language
read_config "diarize" "asr" "yes" asr_diarize
read_config "num_speakers" "asr" "" asr_num_speakers
read_config "audio_track" "asr" "1" asr_audio_track
# Нормализация адреса живёт в ОДНОМ месте на платформу — remote_normalize_endpoint
# в remote_client.sh, вызывается из remote_preflight. Здесь её нет намеренно:
# раньше `${x%/}` снимал один хвостовой слэш, TrimEnd в PS1 — все, а Trim пробелов
# был только в GUI, и один config.ini давал разные адреса на разных входах.

read_config "save_old_extension" "other" "no" save_old_extension
read_config "format_files_in" "other" "3gp,avi,flv,mp4,mpg,mpeg,wmv,mov,asf,mkv,m4v,webm,mts,vob,m4b,mp3,wma,ogg,m4a,aac" format_files_in
read_config "subtitles_style" "other" "FontName=Arial,FontSize=24,PrimaryColour=&HFFFFFF&" subtitles_style
read_config "dry_run" "other" "no" dry_run
read_config "enable_log" "other" "no" enable_log
read_config "log_file" "other" "ffmpeg_convert.log" log_file
# F28. Относительный log_file резолвим от папки скрипта — как source/destination выше.
# Иначе лог уезжал в текущий cwd процесса: запуск из другого каталога (ярлык, cron,
# планировщик) раскидывал ffmpeg_convert.log по случайным местам, хотя контракт
# обещает script-relative пути для всех относительных значений config.ini.
log_file="${log_file//\\//}"
case "$log_file" in
	/*|[A-Za-z]:*) ;;
	*) log_file="$SCRIPT_DIR/$log_file" ;;
esac

# --- Диагностика окружения (--doctor) ---
# Одна команда вместо разрозненных отказов на разных стадиях: без ffmpeg прогон
# падает на первом файле, без curl/sha256 — на первой удалённой задаче, а адрес
# службы без /vN даёт 404, о котором сказать больше нечего. Отчёт печатает, ЧТО
# именно перестаёт работать без каждого инструмента, — это и есть недостающее.
ffconv_doctor() {
	echo ""
	echo "═══ Проверка окружения (ffmpeg) ═══"
	echo ""
	echo "Каталог скрипта: $SCRIPT_DIR"
	echo "Конфиг:          $CONFIG_FILE$([ -f "$CONFIG_FILE" ] || printf ' (нет — используются умолчания)')"
	echo ""
	echo "  инструмент     статус   путь / версия · что без него не работает"
	echo "  -------------- -------- -------------------------------------------"

	local rc=0 p v
	local doctor_remote="$remote_enabled"
	[ "$asr_enabled" != "yes" ] || doctor_remote=no
	if p="$(command -v "$ffmpeg" 2>/dev/null)" || { [ -f "$ffmpeg" ] && p="$ffmpeg"; }; then
		v="$("$ffmpeg" -version 2>/dev/null | head -1)"
		printf '  %-14s %-8s %s\n' "ffmpeg" "есть" "${v:-$p}"
	else
		if [ "$doctor_remote" = "yes" ]; then
			printf '  %-14s %-8s %s\n' "ffmpeg" "НЕТ" "тонкий клиент: считает служба; локально недоступны проверка результата и длительность"
		else
			printf '  %-14s %-8s %s\n' "ffmpeg" "НЕТ" "КОНВЕРТАЦИЯ НЕВОЗМОЖНА — это основной инструмент"
			rc=1
		fi
	fi

	if [ "$asr_enabled" = "yes" ]; then
		if p="$(command -v "${CURL_BIN:-curl}" 2>/dev/null)"; then
			printf '  %-14s %-8s %s\n' curl есть "$p"
		else
			printf '  %-14s %-8s %s\n' curl НЕТ "распознавание речи требует curl"
			rc=1
		fi
		if [ -z "$asr_endpoint" ]; then
			echo "  ASR: задайте [asr] endpoint"
			rc=1
		fi
	elif [ "$doctor_remote" = "yes" ]; then
		if p="$(command -v "${CURL_BIN:-curl}" 2>/dev/null)"; then
			printf '  %-14s %-8s %s\n' "curl" "есть" "$p"
		else
			printf '  %-14s %-8s %s\n' "curl" "НЕТ" "удалённый бэкенд не работает вовсе"
			rc=1
		fi
		if p="$(command -v sha256sum 2>/dev/null || command -v shasum 2>/dev/null)"; then
			printf '  %-14s %-8s %s\n' "sha256" "есть" "$p"
		else
			printf '  %-14s %-8s %s\n' "sha256" "НЕТ" "нечем подтвердить загрузку службе (POST /uploads/{id}/complete)"
			rc=1
		fi
	fi

	echo ""
	echo "Настройки, влияющие на раскладку файлов и на то, где идёт счёт:"
	echo "  Источник:    $folder_sources$([ -d "$folder_sources" ] || printf '   ← каталога НЕТ')"
	echo "  Назначение:  $folder_destination"
	if [ -n "$folder_destination" ]; then
		. "$SCRIPT_DIR/state_paths.sh"
		if ffconv_state_paths "$folder_destination"; then ffconv_state_report; else rc=1; fi
	fi
	echo "  Расширения:  $format_files_in"
	echo "  Лог:         $([ "$enable_log" = "yes" ] && printf '%s' "$log_file" || printf 'выключен')"
	echo "  Удалённый:   $remote_enabled$([ "$remote_enabled" = "yes" ] && printf ' → %s' "${remote_endpoint:-<адрес не задан>}")"
	if [ "$remote_enabled" = "yes" ]; then
		case "$remote_endpoint" in
			*/v[0-9]|*/v[0-9][0-9]) ;;
			"") echo "  ВНИМАНИЕ:    адрес службы пуст — задайте [remote] endpoint" ;;
			*)  echo "  ВНИМАНИЕ:    адрес без версии API (/v1) — вероятен HTTP 404 на /capabilities" ;;
		esac
		if [ -n "$remote_api_key_command" ]; then
			echo "  Ключ:        из команды api_key_command (значение не печатаем)"
		elif [ -n "$remote_api_key" ]; then
			echo "  Ключ:        задан (значение не печатаем)"
		else
			echo "  ВНИМАНИЕ:    ключ службы пуст — задайте [remote] api_key или api_key_command"
		fi
	fi
	echo ""
	if [ "$rc" -eq 0 ]; then
		echo "Обязательные инструменты на месте."
	else
		echo "Не хватает обязательных инструментов — см. таблицу выше."
	fi
	return $rc
}

# start coding #
# Гард запускает конвейер только при ПРЯМОМ запуске. Дот-сорсинг отдаёт настоящие
# read_config/to_flag тестам, которые раньше держали у себя inline-копию. Копия успела
# разойтись с оригиналом: в ней не было подстановки ${ENV_VAR}, то есть тест «парсера
# конфига» эту ветку не проверял вовсе, а сломать её в production можно было незаметно.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
	if [ "${1:-}" = "--asr-restore" ]; then
		if [ "$#" -ne 2 ]; then echo "Использование: --asr-restore FILE.asr.json" >&2; exit 1; fi
		source "$SCRIPT_DIR/asr_client.sh" || exit 1
		asr_restore_transcript "$2"
		exit $?
	fi
	# Единственный флаг командной строки. Боевая проверка удалённого пути на
	# пробном ролике: иначе первый настоящий контакт со службой происходит на
	# пакете из двухсот файлов, и всё, что расходится на стыке, выясняется там же.
	for _arg in "$@"; do
		case "$_arg" in
			--remote-selftest) export FFCONV_REMOTE_SELFTEST=1 ;;
			--doctor) ffconv_doctor; exit $? ;;
			-h|--help)
				echo "Использование: $(basename "${BASH_SOURCE[0]}") [--remote-selftest] [--doctor]"
				echo "  --remote-selftest  прогнать удалённый путь целиком на пробном ролике и выйти"
				echo "  --asr-restore FILE.asr.json   восстановить TXT из сохранённых данных"
				echo "  --doctor           отчёт об окружении: что найдено, где и что без него не работает"
				exit 0 ;;
			*)
				echo "Неизвестный аргумент: $_arg (см. --help)" >&2
				exit 1 ;;
		esac
	done
	if [ ! -f "${SCRIPT_DIR}/FFmpeg_Converter_script.sh" ]; then
		echo "Ошибка: не найден FFmpeg_Converter_script.sh рядом с этим файлом." >&2
		# Пауза — как у ранних отказов воркера (pause_prompt живёт в ненайденном
		# воркере): только при интерактивном stdin, cron ждал бы Enter до EOF.
		if [ -t 0 ]; then read -r -p "Нажмите [Enter], чтобы выйти..." _; fi
		exit 1
	fi
	source "${SCRIPT_DIR}/FFmpeg_Converter_script.sh"
fi
