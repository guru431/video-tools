#!/bin/bash
# Обратная сторона той же связки: значения настроек приходят из сорсящего файла
# (FFmpeg_Converter_run_v22.sh) или из теста, который дот-сорсит этот скрипт.
# Присваивания в этом файле нет, поэтому shellcheck считает их неопределёнными
# (SC2154); часть переменных, наоборот, читает уже сорснутый remote_client.sh.
# shellcheck disable=SC2034,SC2154

# ============================================================
# FFmpeg Converter Script (Bash)
# ============================================================

# --- Без внешних процессов там, где bash справляется сам ---
# Процесс в Git Bash стоит 30–250 мс (антивирус проверяет каждый запуск), а
# dirname/basename/date стоят на каждом файле пакета по нескольку раз. Обычный
# путь (есть '/', нет хвостового '/', '//' и обратного слэша) разбирается
# раскрытием параметров; любой другой отдаётся настоящим утилитам: у Cygwin они
# считают '\' разделителем и по-своему разбирают «C:file», и граничные случаи
# обязаны вести себя ровно как прежде. Результат — в PATH_DIR / PATH_BASE, а не
# в stdout: вызов через $( ) сам стоил бы процесса.
path_dir() {
	case "$1" in
		*/|*//*|*\\*) PATH_DIR="$(dirname "$1")" ;;
		*/*) PATH_DIR="${1%/*}"; [ -n "$PATH_DIR" ] || PATH_DIR="/" ;;
		*) PATH_DIR="$(dirname "$1")" ;;
	esac
}
path_base() {
	case "$1" in
		*/|*\\*) PATH_BASE="$(basename "$1")" ;;
		*/*) PATH_BASE="${1##*/}" ;;
		*) PATH_BASE="$(basename "$1")" ;;
	esac
}
# LOWER_ASCII ← $1 с латиницей в нижнем регистре — то же, что
# `LC_ALL=C tr '[:upper:]' '[:lower:]'`, но без двух процессов. ${var,,} не годится:
# его нет в bash 3.2, и он понижал бы и кириллицу. Класс букв перечислен явно:
# диапазон [A-Z] в bash 3.2 следует порядку сортировки локали и захватывает строчные.
_ascii_upper="ABCDEFGHIJKLMNOPQRSTUVWXYZ"
_ascii_lower="abcdefghijklmnopqrstuvwxyz"
lower_ascii() {
	local s="$1" out="" c head i
	LOWER_ASCII="$s"
	case "$s" in *[ABCDEFGHIJKLMNOPQRSTUVWXYZ]*) ;; *) return 0 ;; esac
	for ((i = 0; i < ${#s}; i++)); do
		c="${s:i:1}"
		case "$c" in
			[ABCDEFGHIJKLMNOPQRSTUVWXYZ])
				head="${_ascii_upper%%"$c"*}"
				c="${_ascii_lower:${#head}:1}" ;;
		esac
		out="$out$c"
	done
	LOWER_ASCII="$out"
}
# Время — встроенными средствами: EPOCHSECONDS есть с bash 5, printf %(…)T — с
# bash 4.2. Системный bash 3.2 на macOS не знает ни того, ни другого — там date.
now_s() {
	NOW_S="${EPOCHSECONDS:-}"
	[ -n "$NOW_S" ] || NOW_S=$(date +%s)
}

# ffmpeg -progress сообщает чч:мм:сс.мкс. Неполную строку и N/A пропускаем:
# пустое поле в арифметике 10# иначе обрывает обработку файла.
progress_time_us() {
	PROGRESS_US=0
	[[ "$1" =~ ^([0-9]+):([0-9]+):([0-9]+)(\.[0-9]+)?$ ]] || return 1
	local fraction="${BASH_REMATCH[4]:-}"
	fraction="${fraction#.}000000"
	PROGRESS_US=$(( (10#${BASH_REMATCH[1]} * 3600 + 10#${BASH_REMATCH[2]} * 60 + 10#${BASH_REMATCH[3]}) * 1000000 + 10#${fraction:0:6} ))
}

progress_duration_us() {
	local duration="$1" speed="$2"
	PROGRESS_DURATION_US=$((duration * 1000000))
	if [ "$duration" -gt 0 ] && [ "$speed" != 1 ]; then
		PROGRESS_DURATION_US=$(LC_ALL=C awk -v t="$duration" -v s="$speed" 'BEGIN {printf "%.0f", t * 1000000 / s}')
	fi
}

# --- F-path. Нормализация корневых путей ---
# Хвостовой разделитель в [folders] source/destination — обычный пользовательский ввод,
# но относительный путь подпапки считается ВЫЧИТАНИЕМ строки folder_sources из каталога
# файла (${file_path:${#folder_sources}}). Лишний '/' съедал ведущий разделитель, и
# склейка давала `.../outsub/movie.mp4` вместо `.../out/sub/movie.mp4` — каталог молча
# создавался, файлы уезжали рядом с destination. Корень ('/' и 'C:/') не трогаем.
norm_folder() {
	local p="$1"
	while [ ${#p} -gt 1 ] && [ "${p: -1}" = "/" ]; do
		case "$p" in ?:/) break ;; esac
		p="${p%/}"
	done
	NORM_FOLDER="$p"
}
norm_folder "$folder_sources"; folder_sources="$NORM_FOLDER"
norm_folder "$folder_destination"; folder_destination="$NORM_FOLDER"

# --- Пауза «нажмите Enter» — только при интерактивном stdin ---
# Скрипт отдаёт exit code для cron/CI, но безусловный `read` ждал EOF: неинтерактивная
# джоба висела на паузе, а код возврата приходил с опозданием (или не приходил вовсе —
# по таймауту раннера). Терминала нет → паузы нет, поведение в консоли не меняется.
pause_prompt() {
	if [ -t 0 ]; then read -p "$1" _; fi
}

# --- E1. Проверка окружения ---
if [ "${FFCONV_REMOTE_SELFTEST:-}" = 1 ]; then
	folder_sources="${TMPDIR:-/tmp}/"
	folder_destination=$folder_sources
	enable_log=no
fi
if [ ! -d "$folder_sources" ]; then
	echo -e "\n[ОШИБКА] Папка источника не найдена: $folder_sources\n"
	pause_prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
fi

# D7. Dry-run только печатает команды — корень destination тоже не создаём: холостой
# прогон оставлял каталог на диске и этим маскировал ошибку в самом пути.
if [ "$dry_run" != "yes" ] && [ ! -d "$folder_destination" ]; then
	mkdir -p "$folder_destination"
	if [ $? -ne 0 ]; then
		echo -e "\n[ОШИБКА] Не удалось создать папку назначения: $folder_destination\n"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
fi

# Оба корня приводим к канонической форме СРАЗУ, пока не построен ни один путь.
# Карта коллизий выходов строит ключ склейкой `$folder_destination` с относительным
# путём, а пофайловая проверка канонизирует уже созданный каталог: при
# `destination = ../out` (или симлинке `~/Videos -> /mnt/nas`) ключ карты содержал
# `.../e2e/../out/sub/movie.mp4`, а проверка — `.../out/sub/movie.mp4`, и точное
# сравнение не находило совпадения — конфликт печатался, но второй вход всё равно
# кодировался поверх первого. Канонизация одна на прогон снимает весь класс.
_canon_root() {
	CANON_ROOT="$1"
	[ -d "$1" ] || return 0
	CANON_ROOT="$(cd "$1" 2>/dev/null && pwd -P)" || CANON_ROOT="$1"
}
_canon_root "$folder_sources"; norm_folder "$CANON_ROOT"; folder_sources="$NORM_FOLDER"
_canon_root "$folder_destination"; norm_folder "$CANON_ROOT"; folder_destination="$NORM_FOLDER"

# ffmpeg обязателен ровно тогда, когда именно он и считает. При
# [remote] enabled = yes считает служба, и требовать локальный ffmpeg значило бы
# закрывать заявленный сценарий «тонкий клиент»: слабая машина гонит пакет, не
# имея ffmpeg вовсе. Отсутствие при этом НЕ бесплатно — без него недоступны
# проверка скачанного результата и локальное определение длительности, поэтому
# говорим об этом вслух, а ниже отдельно отказываем там, где без него нельзя.
ffmpeg_available="yes"
if ! command -v "$ffmpeg" &> /dev/null; then
	if [ "${remote_enabled:-no}" = "yes" ]; then
		ffmpeg_available="no"
		echo -e "\n[ПРЕДУПРЕЖДЕНИЕ] ffmpeg не найден ($ffmpeg), но [remote] enabled = yes — кодирование считает служба."
		echo -e "[ПРЕДУПРЕЖДЕНИЕ] Без локального ffmpeg отключены: проверка скачанного результата и определение длительности.\n"
	else
		echo -e "\n[ОШИБКА] ffmpeg не найден: $ffmpeg\n"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
fi

# Удалённый бэкенд — отдельный модуль. Подключаем всегда: он ничего не делает
# сам, только объявляет функции, а условие включения проверяется ниже.
# BASH_SOURCE, а не $0: скрипт дот-сорсится и из run.sh, и из тестов — $0 там
# указывает на вызывающий файл, и модуль искался бы не в той папке.
path_dir "${BASH_SOURCE[0]}"
_ffconv_script_dir="$(cd "$PATH_DIR" && pwd)"
if [ -f "${_ffconv_script_dir}/remote_client.sh" ]; then
	source "${_ffconv_script_dir}/remote_client.sh"
fi
# Распознавание речи — второй модуль того же устройства: только функции.
if [ -f "${_ffconv_script_dir}/asr_client.sh" ]; then
	source "${_ffconv_script_dir}/asr_client.sh"
fi

# --remote-selftest проверяет службу конвертации, и распознавание при нём не
# включается: иначе самопроверка отказывала с неверной причиной («[remote]
# выключен» — его выключил режим распознавания) и оставляла каталог прогона.
if [ "${asr_enabled:-no}" = "yes" ] && [ "${FFCONV_REMOTE_SELFTEST:-}" = "1" ]; then
	echo "[ПРЕДУПРЕЖДЕНИЕ] --remote-selftest: [asr] enabled = yes не действует — проверяется служба конвертации."
	asr_enabled="no"
fi
# Распознавание не конвертирует: [split], скорость и контейнер к нему не относятся,
# и их проверки ниже (чч-мм-сс, диапазон скорости, контейнер с кодеками) не должны
# останавливать режим из-за настроек, которые он не применяет.
if [ "${asr_enabled:-no}" = "yes" ]; then
	contact_sheet=0; create_frame=no
	start_coding=":-:"; length_coding=":-:"; playback_speed=":-:1.0"; output_container=":-:mp4"
fi

# --- Парсинг настроек (формат :+:value или :-:value) ---
IFS=':' read -r foo video_codec_status video_codec_value <<< "$video_codec"
IFS=':' read -r foo video_number_frames_status video_number_frames_value <<< "$video_number_frames"
IFS=':' read -r foo video_bitrate_status video_bitrate_value <<< "$video_bitrate"
IFS=':' read -r foo video_resolution_status video_resolution_value <<< "$video_resolution"
IFS=':' read -r foo video_rotation_status video_rotation_value <<< "$video_rotation"
IFS=':' read -r foo video_quality_status video_quality_value <<< "$video_quality"

IFS=':' read -r foo audio_codec_status audio_codec_value <<< "$audio_codec"
IFS=':' read -r foo audio_number_channels_status audio_number_channels_value <<< "$audio_number_channels"
IFS=':' read -r foo audio_bitrate_status audio_bitrate_value <<< "$audio_bitrate"
IFS=':' read -r foo audio_sampling_rate_status audio_sampling_rate_value <<< "$audio_sampling_rate"
IFS=':' read -r foo audio_normalize_status audio_normalize_value <<< "$audio_normalize"

IFS=':' read -r foo multithreads_status multithreads_value <<< "$multithreads"
IFS=':' read -r foo parallel_files_status parallel_files_value <<< "$parallel_files"
IFS=':' read -r foo video_subtitles_status video_subtitles_value <<< "$video_subtitles"
IFS=':' read -r foo hw_accel_status hw_accel_value <<< "$hw_accel"
IFS=':' read -r foo gpu_preset_status gpu_preset_value <<< "$gpu_preset"
IFS=':' read -r foo gpu_tune_status gpu_tune_value <<< "$gpu_tune"
IFS=':' read -r foo gpu_rc_status gpu_rc_value <<< "$gpu_rc"
IFS=':' read -r foo playback_speed_status playback_speed_value <<< "$playback_speed"
IFS=':' read -r foo keep_aspect_ratio_status keep_aspect_ratio_value <<< "$keep_aspect_ratio"
IFS=':' read -r foo output_container_status output_container_value <<< "$output_container"
# Значения-перечисления сравниваются без учёта регистра, как в .ps1 (switch/-eq) и
# GUI: «+NVIDIA» в config.ini молча уводил кодирование на процессор только в .sh.
# Приводим к каноническому виду один раз — дальше (и в JSON удалённой службы) он один.
_ncm=""; shopt -q nocasematch && _ncm=1; shopt -s nocasematch
case "$hw_accel_value" in nvidia) hw_accel_value=nvidia ;; intel) hw_accel_value=intel ;; off) hw_accel_value=off ;; esac
case "$audio_normalize_value" in loudnorm) audio_normalize_value=loudnorm ;; dynaudnorm) audio_normalize_value=dynaudnorm ;; esac
[ -n "$_ncm" ] || shopt -u nocasematch

# --- Формирование аудио-параметров ---
if [ "$audio_codec_status" = "+" ]; then set_audio_codec="-c:a $audio_codec_value"; else set_audio_codec=""; fi
if [ "$audio_number_channels_status" = "+" ]; then set_audio_number_channels="-ac $audio_number_channels_value"; else set_audio_number_channels=""; fi
if [ "$audio_bitrate_status" = "+" ]; then set_audio_bitrate="-b:a ${audio_bitrate_value}k"; else set_audio_bitrate=""; fi
if [ "$audio_sampling_rate_status" = "+" ]; then set_audio_sampling_rate="-ar $audio_sampling_rate_value"; else set_audio_sampling_rate=""; fi

# --- Формирование видео-параметров ---
if [ "$video_codec_status" = "+" ]; then set_video_codec="$video_codec_value"; else set_video_codec=""; fi
if [ "$video_number_frames_status" = "+" ]; then set_video_number_frames="-r $video_number_frames_value"; else set_video_number_frames=""; fi
if [ "$video_bitrate_status" = "+" ]; then set_video_bitrate_orig="$video_bitrate_value"; else set_video_bitrate_orig=""; fi
if [ "$video_resolution_status" = "+" ]; then set_video_resolution="$video_resolution_value"; else set_video_resolution=""; fi

# --- Многопоточность ---
if [ "$multithreads_status" = "+" ]; then threads="$multithreads_value"; else threads=1; fi
if [ "$parallel_files_status" = "+" ]; then parallel_count="$parallel_files_value"; else parallel_count=1; fi

# --- Аппаратное ускорение (nvidia / intel / off) ---
use_hw_accel="no"
hw_accel_type=""
hw_decode_args=""
# F33. Сначала РАЗРЕШАЕМ нужный энкодер, затем проверяем, что он есть в сборке,
# и только тогда включаем hardware. Раньше проверка была подстрочной (grep -q nvenc)
# и давала два скрытых дефекта:
#   • сборка с h264_nvenc, но без av1_nvenc, для libsvtav1 подставляла несуществующий
#     av1_nvenc — падал каждый файл;
#   • кодек вне маппинга (например libvpx-vp9) оставался программным, но
#     -hwaccel_output_format cuda уже включался → софт получал hardware-кадры
#     («Impossible to convert between the formats»).
if [ "$hw_accel_status" = "+" ]; then
	hw_suffix=""; hw_label=""
	case "$hw_accel_value" in
		nvidia) hw_suffix="_nvenc"; hw_label="NVENC"; hw_try_args="-hwaccel cuda -hwaccel_output_format cuda"; hw_try_type="nvidia" ;;
		intel)  hw_suffix="_qsv";   hw_label="QSV";   hw_try_args="-hwaccel qsv -hwaccel_output_format qsv";   hw_try_type="intel" ;;
		# off — документированное значение config.ini.example: процессор, без предупреждения.
		off) ;;
		# Опечатка в значении (+nvida, +amd) означала «считаем на процессоре» — молча,
		# и пользователь узнавал об этом только по времени кодирования.
		*) echo "[ПРЕДУПРЕЖДЕНИЕ] Неизвестное значение [gpu] hw_accel = '$hw_accel_value' (ожидается nvidia, intel или off). Кодирование идёт на процессоре." ;;
	esac
	if [ -n "$hw_suffix" ] && [ -n "$set_video_codec" ]; then
		# Кандидат: маппинг software→GPU либо уже готовое GPU-имя от пользователя.
		hw_candidate=""
		case "$set_video_codec" in
			libx264)   hw_candidate="h264${hw_suffix}" ;;
			libx265)   hw_candidate="hevc${hw_suffix}" ;;
			libsvtav1) hw_candidate="av1${hw_suffix}" ;;
			*${hw_suffix}) hw_candidate="$set_video_codec" ;;
		esac
		if [ -z "$hw_candidate" ]; then
			echo "[ПРЕДУПРЕЖДЕНИЕ] У кодека $set_video_codec нет ${hw_label}-варианта. Используется программное кодирование."
		# Якорим имя по границам столбца: подстрочный grep матчил бы av1_nvenc в
		# строке про av1_nvenc_hypothetical и наоборот.
		elif "$ffmpeg" -encoders 2>/dev/null | grep -qE "^[[:space:]]*[A-Z.]+[[:space:]]+${hw_candidate}([[:space:]]|$)"; then
			use_hw_accel="yes"
			hw_accel_type="$hw_try_type"
			hw_decode_args="$hw_try_args"
			set_video_codec="$hw_candidate"
		else
			echo "[ПРЕДУПРЕЖДЕНИЕ] Энкодер $hw_candidate отсутствует в данной сборке ffmpeg. Используется программное кодирование."
		fi
	fi
fi

# --- Время начала и длительности ---
# Формат проверяем ДО арифметики: "1:00:00" (двоеточия вместо дефисов) или любой другой
# текст уходил прямо в $(( )), давал сырую "syntax error in expression" и оставлял
# значение пустым — разбиение молча работало не по тем границам. Паритет с
# ConvertTo-Seconds в .ps1 и :check_hms в .cmd.
check_hms() {
	local what="$1" val="$2"
	if [[ ! "$val" =~ ^[0-9]{1,2}-[0-9]{1,2}-[0-9]{1,2}$ ]]; then
		echo -e "\n[ОШИБКА] ${what}: ожидается чч-мм-сс (например 00-01-30), получено: '$val'\n"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
}

IFS=':' read -r foo start_coding_status start_coding_value <<< "$start_coding"
if [ "$start_coding_status" = "+" ]; then
	check_hms "[split] start" "$start_coding_value"
	IFS='-' read -r x y z <<< "$start_coding_value"
	# 10# явно объявляет десятичную систему. Прежнее ${x#0} срезало ведущий ноль,
	# чтобы восьмеричная запись не превратила "09" в ошибку, — но на однозначном
	# поле ("0-5-0", валидном по регэкспу) оно давало ПУСТУЮ строку, $(( ))
	# печатал «arithmetic syntax error», значение оставалось текстом «0-5-0»,
	# -ss не подставлялся, а суффикс «(part.1)» ставился: файл кодировался
	# целиком под именем части, «Обработано: 1», rc=0. PS1 тот же ввод считал верно.
	start_coding_value=$((10#$x*3600 + 10#$y*60 + 10#$z))
fi
# Переменной set_start_coding здесь больше нет: она присваивалась и НИКОГДА не
# читалась. Смещение подставляется per-file через in_seek/out_seek (F5: при прожиге
# субтитров -ss обязан стоять на выходе), а призрачная переменная создавала ложное
# впечатление второго, работающего механизма.

IFS=':' read -r foo length_coding_status length_coding_value <<< "$length_coding"
if [ "$length_coding_status" = "+" ]; then
	check_hms "[split] length" "$length_coding_value"
	IFS='-' read -r x y z <<< "$length_coding_value"
	length_coding_value=$((10#$x*3600 + 10#$y*60 + 10#$z))
	# Нулевая длительность (`length = +00-00-00`) проходила валидацию и давала
	# `-t 0`: ffmpeg честно создавал пустые файлы и отчитывался успехом.
	if [ "$length_coding_value" -le 0 ]; then
		echo -e "
[ОШИБКА] [split] length: длительность должна быть больше нуля, получено: '00-00-00'
"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	set_length_coding="-t $length_coding_value"
else
	set_length_coding=""
	split_by_silence="no"
fi

# Суффикс " (part.N)", известный ЗАРАНЕЕ. При [split] start с ненулевым значением
# num = (start), часть всегда одна, и суффикс " (part.1)" добавляется гарантированно —
# значит имя выхода отличается от входа, и проверка «выход == вход» ниже обязана
# сверять имя С суффиксом. Иначе при in-place конвертации (destination == source)
# каждый файл получал ложный FAIL. Для [split] length число частей заранее неизвестно
# (нужна длительность), там проверка остаётся консервативной — см. её комментарий.
part_suffix_known=""
if [ "$start_coding_status" = "+" ] && [ "${start_coding_value:-0}" -ne 0 ] 2>/dev/null; then
	part_suffix_known=" (part.1)"
fi

contact_sheet="${contact_sheet:-0}"
if ! [[ "$contact_sheet" =~ ^(0|[2-9]|[12][0-9]|3[0-6])$ ]]; then
	echo "[ОШИБКА] contact_sheet: укажите 0 или число кадров от 2 до 36." >&2
	pause_prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
fi
[ "$contact_sheet" = 0 ] || create_frame=yes
frame_interval="${frame_interval:-1}"
if [ "$create_frame" = yes ] && [ "$contact_sheet" = 0 ] && ! [[ "$frame_interval" =~ ^[1-9][0-9]{0,4}$ ]]; then
	echo "[ОШИБКА] frame_interval: укажите 1–99999 секунд" >&2
	pause_prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
fi
# --- A1. Формат и настройки видео/аудио ---
if [ "$audio_only" = "yes" ]; then
	# Контейнер и аудио-кодек выводятся из настроенного [audio] codec, а не жёстко mp3.
	# Сравнение регистронезависимо (паритет с PS1 switch): AAC/FLAC не падают в дефолт.
	local_audio_codec=""
	[ "$audio_codec_status" != "+" ] || local_audio_codec="$audio_codec_value"
	lower_ascii "$local_audio_codec"
	case "$LOWER_ASCII" in
		libmp3lame|mp3) format_files_out="mp3";  set_audio_codec="-c:a libmp3lame" ;;
		aac)            format_files_out="m4a";  set_audio_codec="-c:a aac" ;;
		libopus|opus)   format_files_out="opus"; set_audio_codec="-c:a libopus" ;;
		flac)           format_files_out="flac"; set_audio_codec="-c:a flac" ;;
		libvorbis|vorbis) format_files_out="ogg"; set_audio_codec="-c:a libvorbis" ;;
		*)              format_files_out="mp3";  set_audio_codec="-c:a libmp3lame" ;;
	esac
	video_settings="-vn"
else
	# D3. Выходной контейнер.
	#
	# Расширение выхода и имя muxer'а — РАЗНЫЕ вещи, и ffmpeg выводит muxer из
	# расширения. Для части привычных расширений такого muxer'а нет вовсе:
	# `container = +m4v` даёт сырой elementary-stream (файл, который не откроет ни
	# один плеер), `.mpg` и `.wmv` — не те муксеры, `.mts/.m2ts` — не находятся.
	# Отображаем известные случаи и говорим об этом вслух: молча отдать
	# неоткрываемый файл хуже, чем сменить расширение с объяснением.
	if [ "$output_container_status" = "+" ]; then
		format_files_out="$output_container_value"
		case "$format_files_out" in
			m4v)        echo "[ПРЕДУПРЕЖДЕНИЕ] [video] container = m4v: ffmpeg выберет по расширению raw-muxer вместо MP4. Использую mp4."; format_files_out="mp4" ;;
			mpg)        echo "[ПРЕДУПРЕЖДЕНИЕ] [video] container = mpg: корректное имя контейнера — mpeg. Использую mpeg."; format_files_out="mpeg" ;;
			wmv)        echo "[ПРЕДУПРЕЖДЕНИЕ] [video] container = wmv: контейнер называется asf. Использую asf."; format_files_out="asf" ;;
			mts|m2ts)   echo "[ПРЕДУПРЕЖДЕНИЕ] [video] container = $format_files_out: контейнер называется mpegts. Использую mpegts."; format_files_out="mpegts" ;;
		esac
	else
		format_files_out="mp4"
	fi
	# E5. Сборка цепочки видео-фильтров
	vf_chain=""
	af_chain=""
	# rotation+GPU: CUDA-варианта фильтра поворота не существует. Если включён поворот
	# и используется GPU — вся цепочка фильтров переводится на CPU (transpose+scale),
	# иначе получилась бы несовместимая смесь CPU transpose + scale_cuda/scale_qsv.
	# keep_aspect_ratio+GPU: scale_cuda/scale_qsv не умеют pad hw-кадры → GPU-путь дал бы
	# иную геометрию (без letterbox), чем CPU. Тоже форсим CPU scale+pad для паритета.
	scale_backend="$hw_accel_type"
	if [ "$use_hw_accel" = "yes" ]; then
		if [ "$video_rotation_status" = "+" ]; then
			scale_backend="cpu"
		elif [ "$keep_aspect_ratio_status" = "+" ] && [ "$keep_aspect_ratio_value" = "yes" ] && [ -n "$set_video_resolution" ]; then
			scale_backend="cpu"
		fi
	fi
	# Поворот
	if [ "$video_rotation_status" = "+" ]; then
		vf_chain="${vf_chain:+$vf_chain,}transpose=$video_rotation_value"
	fi
	# D4. Масштабирование с сохранением пропорций
	if [ -n "$set_video_resolution" ]; then
		IFS='x' read -r res_w res_h <<< "$set_video_resolution"
		if [ "$keep_aspect_ratio_status" = "+" ] && [ "$keep_aspect_ratio_value" = "yes" ]; then
			# Только CPU scale+pad: keep_aspect с GPU всегда уходит сюда (scale_backend=cpu
			# выше), поэтому вариантов scale_cuda/scale_qsv с decrease здесь нет — не дыра.
			# force_divisible_by=2 обязателен: на нестандартных пропорциях
			# force_original_aspect_ratio=decrease даёт нечётную сторону
			# (1366×768 в рамку 1280×720 → 1280×719), а yuv420p-энкодеры такие
			# кадры не принимают — «height not divisible by 2», файл падает.
			vf_chain="${vf_chain:+$vf_chain,}scale=trunc(min(${res_w}\\,${res_h}*dar)/2)*2:trunc(min(${res_h}\\,${res_w}/dar)/2)*2,setsar=1,pad=${res_w}:${res_h}:(ow-iw)/2:(oh-ih)/2"
		else
			case "$scale_backend" in
				nvidia) vf_chain="${vf_chain:+$vf_chain,}scale_cuda=${res_w}:${res_h},setsar=1" ;;
				intel)  vf_chain="${vf_chain:+$vf_chain,}scale_qsv=${res_w}:${res_h},setsar=1" ;;
				*)      vf_chain="${vf_chain:+$vf_chain,}scale=${res_w}:${res_h},setsar=1" ;;
			esac
		fi
	fi
	# D6. Скорость воспроизведения (видео)
	if [ "$playback_speed_status" = "+" ] && [ "$playback_speed_value" != "1.0" ]; then
		pts_divisor="$playback_speed_value"
		vf_chain="${vf_chain:+$vf_chain,}setpts=PTS/$pts_divisor"
	fi
	# Hwdownload если есть фильтры и GPU. Per-element семантика (идентична PS1):
	# скачиваем кадры в RAM, если есть хотя бы один CPU-фильтр (не scale_cuda/scale_qsv/setpts).
	if [ "$use_hw_accel" = "yes" ] && [ -n "$vf_chain" ]; then
		needs_download="no"
		IFS=',' read -ra _vf_elems <<< "$vf_chain"
		for _el in "${_vf_elems[@]}"; do
			case "$_el" in
				scale_cuda*|scale_qsv*|setsar*|setpts*) ;;
				*) needs_download="yes" ;;
			esac
		done
		if [ "$needs_download" = "yes" ]; then
			vf_chain="hwdownload,format=nv12,${vf_chain}"
		fi
	fi
	# Формирование codec-строки
	if [ -n "$set_video_codec" ]; then
		set_video_codec_arg="-c:v $set_video_codec"
	else
		set_video_codec_arg=""
	fi
	# Настройки GPU-кодека (NVENC / QSV)
	gpu_args=""
	if [ "$use_hw_accel" = "yes" ]; then
		if [ "$gpu_preset_status" = "+" ]; then gpu_args="$gpu_args -preset $gpu_preset_value"; fi
		if [ "$hw_accel_type" = "nvidia" ]; then
			if [ "$gpu_tune_status" = "+" ]; then gpu_args="$gpu_args -tune $gpu_tune_value"; fi
			if [ "$gpu_rc_status" = "+" ]; then gpu_args="$gpu_args -rc $gpu_rc_value"; fi
		fi
	fi
	# Флаг качества по РЕШЁННОМУ энкодеру, а не по use_hw_accel: nvenc/qsv отвергают -crf.
	# Если codec задан напрямую как *_nvenc/*_qsv при выключенном hw_accel, всё равно
	# нужен -cq/-global_quality, иначе ffmpeg падает "Unrecognized option crf".
	crf_args=""
	if [ "$video_quality_status" = "+" ]; then
		case "$set_video_codec" in
			*_nvenc) crf_args="-cq $video_quality_value" ;;
			*_qsv)   crf_args="-global_quality $video_quality_value" ;;
			# AMF (h264_amf/hevc_amf/av1_amf) не имеет одиночного -qp: constant-quality
			# задаётся режимом cqp + отдельными -qp_i/-qp_p/-qp_b. Прежний общий `-qp N`
			# ffmpeg не принимал ("Unrecognized option qp") — каждый AMF-файл падал.
			*_amf)   crf_args="-rc cqp -qp_i $video_quality_value -qp_p $video_quality_value -qp_b $video_quality_value" ;;
			*)       crf_args="-crf $video_quality_value" ;;
		esac
	fi
	# Имя muxer для -f: mkv/ts — это расширения файла, а не имена форматов ffmpeg.
	# Расширение выходного файла не меняется, только аргумент -f.
	case "$format_files_out" in
		mkv) muxer_out="matroska" ;;
		ts)  muxer_out="mpegts" ;;
		*)   muxer_out="$format_files_out" ;;
	esac
	video_settings="-f $muxer_out $set_video_codec_arg $set_video_number_frames $gpu_args $crf_args"
fi

# D6. Скорость воспроизведения (аудио)
af_chain=""
if [ "$playback_speed_status" = "+" ] && [ "$playback_speed_value" != "1.0" ]; then
	speed="$playback_speed_value"
	# F15. Предпусковая валидация: каскад ниже делит remaining на 2.0 (или 0.5), поэтому
	# 0 остаётся нулём, а отрицательное уходит в минус — цикл не сходится и скрипт
	# зависает молча, ещё до первого файла. Допустим только конечный 0 < speed <= 100
	# (верхняя граница — предел одного звена atempo).
	if ! [[ "$speed" =~ ^[0-9]+([.][0-9]+)?$ ]] || ! awk -v v="$speed" 'BEGIN {exit !(v > 0 && v <= 100)}' </dev/null; then
		echo -e "\n[ОШИБКА] playback_speed должен быть числом в диапазоне 0 < speed <= 100 (получено: '$speed')\n"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	# atempo поддерживает 0.5-100.0, для значений >2.0 или <0.5 — каскад
	speed_float=$(awk -v v="$speed" 'BEGIN {printf "%.17g", v+0}')
	if awk "BEGIN {exit !($speed_float > 2.0)}"; then
		# Каскад atempo: 2.0 * 2.0 * остаток
		atempo_chain=""
		remaining="$speed_float"
		while awk "BEGIN {exit !($remaining > 2.0)}"; do
			atempo_chain="${atempo_chain:+$atempo_chain,}atempo=2.0"
			remaining=$(awk "BEGIN {printf \"%.17g\", $remaining/2.0}")
		done
		atempo_chain="${atempo_chain:+$atempo_chain,}atempo=$remaining"
		af_chain="${af_chain:+$af_chain,}$atempo_chain"
	elif awk "BEGIN {exit !($speed_float < 0.5)}"; then
		atempo_chain=""
		remaining="$speed_float"
		while awk "BEGIN {exit !($remaining < 0.5)}"; do
			atempo_chain="${atempo_chain:+$atempo_chain,}atempo=0.5"
			remaining=$(awk "BEGIN {printf \"%.17g\", $remaining/0.5}")
		done
		atempo_chain="${atempo_chain:+$atempo_chain,}atempo=$remaining"
		af_chain="${af_chain:+$af_chain,}$atempo_chain"
	else
		af_chain="${af_chain:+$af_chain,}atempo=$speed_float"
	fi
fi

# D5. Нормализация звука
if [ "$audio_normalize_status" = "+" ]; then
	case "$audio_normalize_value" in
		loudnorm) af_chain="${af_chain:+$af_chain,}loudnorm=I=-16:TP=-1.5:LRA=11" ;;
		dynaudnorm) af_chain="${af_chain:+$af_chain,}dynaudnorm" ;;
		# Иное значение молча не делало ничего. Паритет с .ps1 и .cmd.
		*) echo "[ПРЕДУПРЕЖДЕНИЕ] Неизвестное значение [audio] normalize = '$audio_normalize_value' (ожидается loudnorm или dynaudnorm). Нормализация звука не применяется." ;;
	esac
fi

audio_settings="$set_audio_codec $set_audio_number_channels $set_audio_bitrate $set_audio_sampling_rate"

# --- F8. Кодек субтитров для режима meta зависит от контейнера ---
# mov_text живёт только в mp4/mov; mkv → srt, webm → webvtt. Раньше всегда ставился
# mov_text и ронял mkv/webm-выход. Для прочих контейнеров оставляем mov_text (best-effort).
case "$format_files_out" in
	mkv)  sub_meta_codec="srt" ;;
	webm) sub_meta_codec="webvtt" ;;
	*)    sub_meta_codec="mov_text" ;;
esac

# --- F8. Предпусковая проверка совместимости контейнера и кодеков ---
# Несовместимую пару (напр. webm + libx264/aac) отклоняем ДО пакета с понятной
# причиной, а не роняем каждый файл в процессе. Проверяем только при реальном
# транскодировании в выбранный контейнер (не copy/merge/frame/extract/audio_only).
if [ "$audio_only" != "yes" ] && [ "$copy_codecs" != "yes" ] && [ "$merge_files" != "yes" ] && [ "$create_frame" != "yes" ] && [ "$extract_audio_copy" != "yes" ]; then
	_incompat=""
	case "$format_files_out" in
		webm)
			case "$set_video_codec" in
				""|libvpx|libvpx-vp9|vp8|vp9|av1*|libsvtav1|libaom-av1) ;;
				*) _incompat="  • WebM не поддерживает видеокодек '$set_video_codec' — нужен VP8/VP9/AV1 (смените [video] codec или [video] container)." ;;
			esac
			# Смотрим на РЕАЛЬНО сформированный аргумент, а не на значение из конфига:
			# при `codec = -aac` статус '-' и `-c:a` в ffmpeg не передаётся вовсе —
			# контейнер выберет дефолт сам, отклонять такую конфигурацию не за что.
			_eff_audio_codec="${set_audio_codec#-c:a }"
			lower_ascii "$_eff_audio_codec"
			case "$LOWER_ASCII" in
				""|libopus|opus|libvorbis|vorbis) ;;
				*) _incompat="${_incompat:+$_incompat$'\n'}  • WebM не поддерживает аудиокодек '$_eff_audio_codec' — нужен Opus/Vorbis (смените [audio] codec или [video] container)." ;;
			esac
			;;
	esac
	if [ -n "$_incompat" ]; then
		echo -e "\n[ОШИБКА] Несовместимая комбинация контейнера и кодеков:\n$_incompat\n"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
fi

# --- Потоки ---
thread_args="-threads $threads"

# --- Подпись настроек для manifest ---
# Manifest обязан устаревать при смене ЛЮБОЙ настройки, определяющей содержимое выхода.
# Иначе прогон с другим контейнером/кодеком/фильтрами увидит «complete» от прошлого
# прогона и пропустит файл, так и не создав запрошенный результат. Число потоков и
# overwrite сюда не входят: они влияют на то, КАК считается выход, а не на то, каким он
# получится.
# [video] bitrate входит в подпись ОТДЕЛЬНО: он собирается per-file (потолок по
# исходному битрейту), поэтому в $video_settings его нет. Без него смена
# `bitrate = +3000` на `+1500` не устаревала manifest, и весь пакет отвечал
# «Обработано: 0, Пропущено: N» без единого вызова ffmpeg — при том что
# config.ini.example прямо обещает: при выключенном quality значим битрейт.
# Тот же класс уже закрывали для silence_* — закрываем и здесь.
# Сигнатура использует аргументы без пустых флагов, как в PowerShell и Rust.
read -r -a sig_video <<< "$video_settings"
read -r -a sig_audio <<< "$audio_settings"
settings_sig=$(printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s' \
	"${sig_video[*]}" "${sig_audio[*]}" "$vf_chain" "$af_chain" \
	"$format_files_out" "$sub_meta_codec" "$video_subtitles" "$subtitles_style" \
	"$start_coding" "$length_coding" "$split_by_silence" "$video_bitrate")
# При split_by_silence=yes границы частей задаются порогом/длительностью тишины: их смена
# меняет содержимое выходов, поэтому они обязаны обесценивать manifest. Вне режима split
# эти настройки на выход не влияют — в подпись их не добавляем (как потоки/overwrite).
if [ "$split_by_silence" = "yes" ]; then
	settings_sig="${settings_sig}|sil=${silence_threshold},${silence_duration}"
fi

# --- Формат входных файлов ---
# Предикаты find собираем массивом с quoted-паттернами: строка с *.ext без
# кавычек раскрывается shell-глоббингом по файлам в cwd и ломает выборку find.
#
# Пробелы вокруг элементов снимаются: `format_files_in = mp4, avi` — обычная запись
# через запятую с пробелом, и без trim предикат становился `-iname "*. avi"`, который
# не совпадает ни с чем: расширение молча выпадало из выборки. PS1 триммил, SH и CMD —
# нет; один config.ini обрабатывал разные наборы файлов на разных платформах.
# Ведущая точка тоже снимается (`.mp4` и `mp4` — одно и то же), пустые элементы
# отбрасываются: `mp4,,avi` иначе давал предикат `-iname "*."`.
format_find_pred=()
IFS=',' read -ra _ff_exts <<< "$format_files_in"
for _ff_e in "${_ff_exts[@]}"; do
	_ff_e="${_ff_e#"${_ff_e%%[![:space:]]*}"}"
	_ff_e="${_ff_e%"${_ff_e##*[![:space:]]}"}"
	_ff_e="${_ff_e#.}"
	[ -n "$_ff_e" ] || continue
	[ ${#format_find_pred[@]} -gt 0 ] && format_find_pred+=(-o)
	format_find_pred+=(-iname "*.${_ff_e}")
done
if [ ${#format_find_pred[@]} -eq 0 ]; then
	echo -e "\n[ОШИБКА] [other] format_files_in не содержит ни одного расширения: '$format_files_in'\n"
	pause_prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
fi

# Относительный путь подпапки = каталог файла минус корень источника. Длину корня
# берём БЕЗ хвостового разделителя: у корня диска («D:/») и у POSIX-корня («/») он
# значащий и norm_folder его сохраняет, поэтому вычитание полной длины съедало
# ведущий разделитель относительного пути — склейка давала «E:/outDCIM/movie.mp4»
# вместо «E:/out/DCIM/movie.mp4», а файлы верхнего уровня уезжали в «E:/outmovie.mp4».
# Источником-корнем работает, например, вставленная SD-карта.
_src_prefix_len=${#folder_sources}
case "$folder_sources" in
	*/) _src_prefix_len=$((_src_prefix_len - 1)) ;;
esac

# Единая выборка входов для всех веток (карта коллизий, merge, параллель, цикл).
#   -type f — каталог, чьё имя оканчивается на расширение из format_files_in
#     ("season.mp4"), иначе попадал во вход: ffmpeg падал на нём лишним FAIL, а его
#     «выход» занимал имя, под которым должен быть создан каталог зеркала.
#     Фикс уже был в .ps1 (Get-ChildItem -File) — здесь паритет.
#   ! -name '.ffconv-partial-*' — недобитые temp-файлы прерванного прогона подпадают
#     под -iname "*.mp4" и в in-place режиме (destination == source) становились
#     входами следующего запуска.
find_inputs() {
	[ "${FFCONV_REMOTE_SELFTEST:-}" != 1 ] || return 0
	find "$folder_sources" \( -type d -name '.ffconv-partial-*' -prune \) -o \( -type f ! -name '.ffconv-partial-*' \( "${format_find_pred[@]}" \) -print0 \)
}

# --- D8. Логирование ---
log_msg() {
	local level="$1"
	local msg="$2"
	local timestamp
	# printf %(…)T — bash 4.2+; bash 3.2 (macOS) его не знает и уходит в date.
	printf -v timestamp '%(%Y-%m-%d %H:%M:%S)T' -1 2>/dev/null \
		|| timestamp=$(date '+%Y-%m-%d %H:%M:%S')
	echo "[$timestamp] [$level] $msg"
	if [ "$enable_log" = "yes" ] && [ -n "$log_file" ]; then
		echo "[$timestamp] [$level] $msg" >> "$log_file"
	fi
}

# --- J2. Счётчики и хелперы ---
results_dir=$(mktemp -d "${TMPDIR:-/tmp}/ffconv.XXXXXXXX")
now_s; start_time_global=$NOW_S
_any_input="no"

# Cleanup при Ctrl-C/SIGTERM: убить текущий ffmpeg-процесс и удалить temp-каталог
# результатов, иначе остаётся осиротевший ffmpeg и мусор в /tmp. НЕ ловим EXIT —
# нормальное завершение чистит results_dir явно, а trap EXIT клобберил бы trap теста
# (тесты ставят свой trap EXIT для дампа переменных при source).
_current_ffmpeg_pid=""
_current_out_tmp=""
_ffconv_stage=""
_ffconv_extract_dir=""
publishing_asr=no
committing=no
# Прочие временные файлы прогона: progress/err текущего ffmpeg, карта коллизий,
# concat-список и temp объединения, кусок для отправки на службу. Регистрируются
# по мере создания — иначе Ctrl+C оставлял их в /tmp и в destination.
_tmp_files=()
_register_tmp() { [ -n "$1" ] && _tmp_files+=("$1"); }

# Файл прогона — в $results_dir (свой каталог mktemp -d): итоги файлов и временные
# файлы кодирования. Имя строится без mktemp (процесс на каждый файл пакета), а
# уникальность держит noclobber: `>` под `set -C` создаёт файл через O_EXCL и не
# перезапишет чужой, даже если параллельные подоболочки сошлись в имени (bash 3.2
# без BASHPID, переиспользованный PID в Windows) — тогда берётся следующее имя.
# NEW_FILE ← путь (пусто, если каталога уже нет); $1 — префикс, $2 — содержимое.
new_run_file() {
	local f set_c=""
	NEW_FILE=""
	case "$-" in *C*) ;; *) set -C; set_c=1 ;; esac
	while :; do
		_put_seq=$(( ${_put_seq:-0} + 1 ))
		f="$results_dir/${1}_${BASHPID:-$$}_${_put_seq}_${RANDOM}${3:-}"
		if { printf '%s' "$2" > "$f"; } 2>/dev/null; then NEW_FILE="$f"; break; fi
		# Файла нет, а записать не вышло — каталог пропал; не крутиться вечно.
		[ -e "$f" ] || break
	done
	[ -n "$set_c" ] && set +C
	return 0
}
# Итог файла для сводки. $1 — содержимое, $2 — префикс (r — итог, lf — откат на локальный).
put_result() { new_run_file "${2:-r}" "$1"$'\n'; }
run_ffmpeg_cancellable() {
	local rc=0
	"$ffmpeg" "$@" &
	_current_ffmpeg_pid=$!
	wait "$_current_ffmpeg_pid" || rc=$?
	_current_ffmpeg_pid=""
	return "$rc"
}

probe_media() {
	new_run_file probe ""
	MEDIA_INFO=""
	[ -n "$NEW_FILE" ] || return 1
	run_ffmpeg_cancellable -nostdin -i "$1" > "$NEW_FILE" 2>&1 || :
	MEDIA_INFO=$(< "$NEW_FILE")
	rm -f -- "$NEW_FILE"
	parse_media_info "$MEDIA_INFO"
}

stop_current_process() {
	trap '' INT TERM
	if [ -n "$_current_ffmpeg_pid" ]; then
		kill "$_current_ffmpeg_pid" 2>/dev/null
		wait "$_current_ffmpeg_pid" 2>/dev/null
	fi
	[ -z "${_ffconv_extract_dir:-}" ] || rm -rf -- "$_ffconv_extract_dir"
	if [ "${committing:-no}" = yes ]; then rollback_parts; fi
	if [ -n "${_ffconv_stage:-}" ]; then rm -f -- "$frame_dir/.frames_partial"; clean_frame_stage; fi
	if [ "${publishing_asr:-no}" = yes ] && { [ ! -f "$ASR_TMP_TXT" ] || [ -f "$ASR_TMP_JSON" ]; }; then
		rm -f -- "$backup_json"
	elif [ "${publishing_asr:-no}" = yes ]; then
		if [ -f "$backup_json" ]; then mv -f -- "$backup_json" "$out_json"
		else rm -f -- "$out_json"; fi
	fi
}

_cleanup_on_int() {
	stop_current_process
	# Брошенная задача продолжила бы держать карту на сервере до своего таймаута.
	[ -n "${REMOTE_CURRENT_JOB:-}" ] && remote_cancel "$REMOTE_CURRENT_JOB"
	[ -n "$_current_out_tmp" ] && rm -f "$_current_out_tmp"
	# Параллельный режим: дети не увидят сигнал, если он пришёл только родителю
	# (`kill <pid>` от timeout/systemd, в отличие от Ctrl+C по всей process group).
	# Шлём им TERM явно — каждый выполнит _cleanup_child_on_int и уберёт свой хвост.
	local _kids
	_kids="$(jobs -p 2>/dev/null)"
	if [ -n "$_kids" ]; then
		kill -TERM $_kids 2>/dev/null
		wait 2>/dev/null
	fi
	local _t
	for _t in "${_tmp_files[@]}"; do [ -n "$_t" ] && rm -f "$_t"; done
	[ -n "$results_dir" ] && rm -rf "$results_dir"
	[ -n "${collisions_file:-}" ] && rm -f "$collisions_file"
	[ -n "${ASR_RUN_DIR:-}" ] && rm -rf "$ASR_RUN_DIR"
	# Прерванная публикация расшифровки: .ffconv-partial-* в назначении. Каждое
	# имя проверяется отдельно: сигнал между присваиваниями ASR_TMP_JSON и
	# ASR_TMP_TXT оставлял бы .json-хвост при пустом ASR_TMP_TXT.
	[ -n "${ASR_TMP_JSON:-}" ] && rm -f "$ASR_TMP_JSON"
	[ -n "${ASR_TMP_TXT:-}" ] && rm -f "$ASR_TMP_TXT"
	exit 130
}
trap _cleanup_on_int INT TERM

# Cleanup для дочерних `bash -c` из параллельной ветки. Своего trap'а у них не было:
# при SIGTERM (закрытие из GUI, kill по PID) родитель успевал снести results_dir, а
# осиротевшие ffmpeg продолжали писать .ffconv-partial-* в destination. Ctrl-C спасала
# только доставка сигнала всей process group. results_dir/collisions_file дочерний
# процесс НЕ трогает — они общие, их чистит родитель.
_cleanup_child_on_int() {
	stop_current_process
	[ -n "${REMOTE_CURRENT_JOB:-}" ] && remote_cancel "$REMOTE_CURRENT_JOB"
	[ -n "${_current_out_tmp:-}" ] && rm -f "$_current_out_tmp"
	# Свои temp-файлы (progress/err текущего ffmpeg, кусок для отправки) ребёнок
	# регистрирует в собственной копии массива — родитель их не видит.
	local _t
	for _t in "${_tmp_files[@]}"; do [ -n "$_t" ] && rm -f "$_t"; done
	exit 130
}

file_size() { stat -c%s "$1" 2>/dev/null || stat -f%z "$1" 2>/dev/null || echo 0; }

# --- Транзакционная запись: имя временного файла ---
# Временное имя строится ПРЕФИКСОМ, а не суффиксом, потому что расширение обязано
# сохраниться: без -f ffmpeg выводит muxer из расширения, а режимы copy_codecs и
# merge как раз идут с `-c copy` без -f. Суффиксное `.movie.mp4.partial` давало
# "Error initializing the muxer ... Invalid argument" на настоящем ffmpeg.
partial_path() { path_dir "$1"; path_base "$1"; printf '%s/.ffconv-partial-%s-%s-%s' "$PATH_DIR" "$$" "$RANDOM$RANDOM" "$PATH_BASE"; }

# --- Публикация результата: общая для локального и удалённого путей ---
# Вынесена, чтобы переименование, лог и учёт байтов существовали в ОДНОМ
# экземпляре: разойдись они, «успех» на одном пути значил бы не то же, что на
# другом, и сводка ok/fail перестала бы что-либо значить.
#
# Пятый аргумент — проверять ли содержимое (`-s` и `-f null -`). Он есть только
# у удалённого пути и именно поэтому необязателен: локальный ffmpeg с rc=0
# нулевого или битого файла не оставляет, а оборванная загрузка — запросто.
# Включать проверку и локально значило бы декодировать КАЖДЫЙ выход целиком
# вторым проходом — на многогигабайтном пакете это минуты на файл ни за что.
publish_result() {
	local src="$1" tmp="$2" dst="$3" verify="${5:-no}"

	# Без локального ffmpeg декодировать нечем: остаётся проверка на непустой
	# файл. Пропускать её молча нельзя — оборванная загрузка выглядит успехом.
	# Служба сообщила sha256 (или размер) результата, и скачанное с ним сошлось —
	# это ответ на тот же вопрос, что и `-f null -`, но точнее и почти бесплатно.
	# Второй полный декод трёхгигабайтного выхода стоил бы минут НА ФАЙЛ, и именно
	# поэтому проверка содержимого включена только на удалённом пути.
	if [ "$verify" = "yes" ] && [ "${REMOTE_RESULT_VERIFIED:-no}" = "yes" ]; then
		verify="hash-ok"
	fi
	if [ "$verify" = "yes" ] && [ "$ffmpeg_available" != "yes" ]; then
		verify="size-only"
		log_msg "WARN" "${src##*/}: без локального ffmpeg результат проверен только по размеру"
	fi
	if { [ "$verify" = "hash-ok" ] || [ "$verify" = "size-only" ]; } && [ ! -s "$tmp" ]; then
		log_msg "FAIL" "${src##*/}: скачан пустой результат"
		rm -f "$tmp"
		any_fail="yes"
		put_result "fail"
		return 1
	fi
	if [ "$verify" = "yes" ]; then
		if [ ! -s "$tmp" ] || ! run_ffmpeg_cancellable -nostdin -v error -i "$tmp" -f null - 2>/dev/null; then
			log_msg "FAIL" "${src##*/}: результат не прошёл проверку"
			rm -f "$tmp"
			any_fail="yes"
			put_result "fail"
			return 1
		fi
	fi
	if [ ! -f "$tmp" ]; then
		log_msg FAIL "Нет временного результата: $tmp"
		any_fail=yes
		put_result fail
		return 1
	fi
	local recorded_path="$dst" size
	if [ -n "${manifest_windows_destination:-}" ]; then
		recorded_path="$manifest_windows_destination/${dst#"${folder_destination%/}/"}"
	fi
	size=$(file_size "$tmp")
	produced+=("$size|$recorded_path")
	staged+=("$tmp")
	now_s
	local elapsed=$((NOW_S - $4))
	times+=("$((elapsed / 60))m $((elapsed % 60))s")
	_register_tmp "$tmp"
}

is_batch_input() {
	[ -e "$1" ] || return 1
	local source
	for source in "${batch_inputs[@]}"; do
		[ "$1" -ef "$source" ] && return 0
	done
	return 1
}

rollback_parts() {
	local j dst bak
	for ((j=0; j<${#staged[@]}; j++)); do
		dst=${targets[j]}; bak=${staged[j]}.bak
		if [ -f "$bak" ]; then
			mv -f -- "$bak" "$dst" || log_msg FAIL "Резервная копия: $bak"
		elif (( j < published )); then
			rm -f -- "$dst"
		fi
		rm -f -- "${staged[j]}"
	done
}

clean_frame_stage() {
	local bak
	for bak in "$_ffconv_stage"/*.bak; do
		if [ -f "$bak" ]; then log_msg WARN "Резервная копия: $bak"; return; fi
	done
	rm -rf -- "$_ffconv_stage"
}

publish_frames() {
	local frame published=0 committing=yes
	local -a staged=() targets=() replaceable=()
	[ -s "$1" ] || return 1
	for frame do
		[ -s "$frame" ] || return 1
		staged+=("$frame"); targets+=("$frame_dir/${frame##*/}"); replaceable+=(yes)
	done
	printf '%d %s\n' "$#" "$frame_interval" > "$_ffconv_stage/complete" || return 1
	staged+=("$_ffconv_stage/complete"); targets+=("$frame_done"); replaceable+=(yes)
	local partial="$frame_dir/.frames_partial"
	[ -f "$frame_done" ] || : > "$partial" || return 1
	if ! commit_parts frames; then
		committing=no
		rollback_parts
		rm -f -- "$partial"
		return 1
	fi
	committing=no
	rm -f -- "$partial" "$_ffconv_stage"/*.bak
	return 0
}

commit_parts() {
	local j dst tmp
	for ((j=0; j<${#staged[@]}; j++)); do
		tmp=${staged[j]}; dst=${targets[j]}
		[ ! -d "$dst" ] || return 1
		if [ -f "$dst" ]; then
			[ "${replaceable[j]}" = yes ] || return 1
			mv -- "$dst" "$tmp.bak" || return 1
		fi
		mv -- "$tmp" "$dst" && [ -f "$dst" ] || return 1
		published=$((j+1))
	done
	[ "${1:-}" != frames ] || return 0
	manifest_write "$manifest" "$full_path" "$produced_src_sz" "$file_sig" "${produced[@]}"
}

# --- Откат на локальный ffmpeg: только по ключу и только шумно ---
# Отказ от МОЛЧАЛИВОГО отката остаётся в силе и обоснован: тихий переход на
# процессор на двухстах файлах неотличим от зависания. Но между «тихо считать
# локально» и «бросить остаток пакета, если служба легла на сотом файле» есть
# третье поведение, и выбирает его пользователь, а не мы за него.
#
# Умолчание [remote] on_failure = abort — прежнее поведение до буквы. При
# on_failure = local каждый откат печатает причину, попадает в отдельный счётчик
# сводки и делает код возврата ненулевым: тишины по-прежнему нет ни в одной точке,
# снимается только потеря работы.
remote_fallback_allowed() {
	local src="$1" reason="$2"
	[ "${remote_on_failure:-abort}" = "local" ] || return 1
	# Тонкий клиент без ffmpeg откатываться некуда — честнее сказать это вслух.
	if ! command -v "$ffmpeg" >/dev/null 2>&1; then
		log_msg "WARN" "${src##*/}: $reason, а локального ffmpeg нет — откат невозможен"
		return 1
	fi
	# Отмена пользователем (Stop/Ctrl+C) — не «служба недоступна»: считать файл
	# локально после явной остановки значит проигнорировать саму остановку.
	if [ -n "${guiCancelFile:-}" ] && [ -f "${guiCancelFile:-/dev/null}" ]; then
		log_msg "WARN" "${src##*/}: $reason, но прогон остановлен — локально не считаем"
		return 1
	fi
	echo "[ПРЕДУПРЕЖДЕНИЕ] ${src##*/}: $reason — считаем локально (on_failure = local)."
	log_msg "WARN" "${src##*/}: $reason — откат на локальный ffmpeg"
	# Маркер пишется ЗДЕСЬ, до локального кодирования, и это осознанно: строка сводки
	# называется «Посчитано локально», то есть считает ПЕРЕВЕДЁННЫЕ на локальный путь
	# файлы, а не успешные. Провалившийся откат отдельно попадёт в «Ошибки» — двойного
	# учёта нет, потому что счётчики разные и печатаются разными строками.
	put_result "local" lf
	return 0
}

# --- Manifest готовности: input → outputs → completion state ---
# Ключ назначения общий с PS1 и CMD, чтобы переключение оболочки не теряло состояние.
init_manifest_state() {
	if ! command -v ffconv_state_paths >/dev/null 2>&1; then
		. "${BASH_SOURCE[0]%/*}/state_paths.sh" || return 1
	fi
	ffconv_state_paths "$folder_destination"
}

# Копирование во временную запись в новом каталоге работает и между томами.
migrate_manifest_file() {
	local from="$1" to="$2" tmp="$2.migrate.$$.$RANDOM"
	[ ! -e "$to" ] || return 1
	if cp -- "$from" "$tmp" && mv -n -- "$tmp" "$to" && [ ! -e "$tmp" ]; then
		rm -f -- "$from"
	else
		rm -f -- "$tmp"
		return 1
	fi
}

# Построчный формат (не JSON: CMD его не разберёт), одинаковый на трёх платформах:
#   # ffconv-manifest v1
#   source=<путь>
#   source_size=<байты>
#   output=<байты>|<путь>      ← размер первым: путь может содержать '|'
#   state=complete
# `state=complete` пишется последней строкой и только после успеха ВСЕХ частей,
# поэтому оборванная запись не может выдать себя за готовый результат.
# Сверяем размеры, а не хеши: чтение гигабайтов ради контрольной суммы стоило бы
# сопоставимо с самим перекодированием, а размер ловит обрыв и подмену источника.
# Аргументы: manifest, источник, его размер, подпись настроек, затем выходы в
# виде «<байты>|<путь>» — размеры уже посчитаны при публикации (publish_result).
manifest_write() {
	local mf="$1" src="$2" src_size="$3" sig="$4"; shift 4
	local tmp="${mf}.tmp" o
	[ ! -d "$mf" ] || return 1
	if [ -n "${manifest_windows_destination:-}" ]; then src=$(cygpath -alm "$src") || return 1; fi
	{
		echo "# ffconv-manifest v1"
		echo "source=$src"
		echo "source_size=$src_size"
		echo "settings=$sig"
		for o in "$@"; do echo "output=$o"; done
		echo "state=complete"
	} > "$tmp" && mv -f "$tmp" "$mf"
}

# Помимо кода возврата ставит MANIFEST_STALE=yes, когда manifest законченный, но
# обесценен: источник изменился или подпись настроек не совпала. Только тогда набор
# имён выходов может отличаться от прошлого, и хвост прошлого прогона убирает
# purge_manifest_outputs (см. вызов в encode_file). Пропавший или усечённый выход при
# прежних источнике и настройках обесцененным не считается: те же настройки дают те
# же имена частей, и новый прогон перепишет их сам.
# CR в конце строки снимается при каждом чтении manifest: .ps1 и .cmd пишут его
# с CRLF, и manifest из того же каталога назначения, записанный ими, иначе не был бы
# для .sh законченным никогда (`state=complete\r`), а пути выходов несли бы `\r`.
manifest_is_complete() {
	local mf="$1" src="$2" sig="$3"
	MANIFEST_STALE="no"
	[ -f "$mf" ] || return 1
	# Один проход чтением самого bash вместо трёх grep-конвейеров: проверка стоит
	# на каждом файле повторного прогона. Берутся ПЕРВЫЕ строки source_size= и
	# settings= (как у прежнего `grep | head -1`), state=complete — в любом месте.
	local line complete="no" rec_size="" rec_sig="" seen_size="no" seen_sig="no"
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line%$'\r'}"
		case "$line" in
			state=complete) complete="yes" ;;
			source_size=*)
				if [ "$seen_size" = "no" ]; then
					rec_size="${line#source_size=}"; rec_size="${rec_size%%=*}"; seen_size="yes"
				fi ;;
			settings=*)
				if [ "$seen_sig" = "no" ]; then rec_sig="${line#settings=}"; seen_sig="yes"; fi ;;
		esac
	done < "$mf"
	[ "$complete" = "yes" ] || return 1
	[ "$rec_size" = "$(file_size "$src")" ] || { MANIFEST_STALE="yes"; return 1; }
	# Подпись настроек: смена контейнера/кодека/фильтров обязана обесценить manifest.
	[ "$rec_sig" = "$sig" ] || { MANIFEST_STALE="yes"; return 1; }
	local sz path
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line%$'\r'}"
		case "$line" in output=*) ;; *) continue ;; esac
		line="${line#output=}"
		sz="${line%%|*}"; path="${line#*|}"
		[ -z "${manifest_windows_destination:-}" ] || path="${path//\\//}"
		[ -f "$path" ] || return 1
		[ "$(file_size "$path")" = "$sz" ] || return 1
	done < "$mf"
	return 0
}

# MANIFEST_OUTPUTS ← пути выходов manifest, по одному на строку (пусто — нет manifest).
# Список запоминается ДО кодирования: к моменту очистки (purge_manifest_outputs) на
# месте старого manifest уже лежит новый.
manifest_read_outputs() {
	local line
	MANIFEST_OUTPUTS=""
	[ -f "$1" ] || return 0
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line%$'\r'}"
		case "$line" in output=*) ;; *) continue ;; esac
		line="${line#output=}"
		MANIFEST_OUTPUTS="$MANIFEST_OUTPUTS${line#*|}"$'\n'
	done < "$1"
}

# D2. overwrite_existing = yes: выходы ПРОШЛОГО прогона этого входа, которых нет среди
# выходов нового, удаляются ПОСЛЕ успеха всех частей. Иначе прогон с меньшим числом
# частей оставлял старые «(part.k)» на диске — вне нового manifest, вперемешку с новыми.
# Не раньше: удаление до кодирования при провале (ffmpeg, диск, служба, Ctrl+C)
# оставляло пользователя без единого выхода — ни старого, ни нового. Список берётся из
# manifest (manifest_read_outputs), а не из маски имени: удаляется только то, что этот
# вход действительно создал. Фильтры: каталог выхода (manifest из перенесённого
# дерева назначения указывает в старое место), текущее расширение (выход в прежнем
# формате новым прогоном не пересоздаётся), сам входной файл (при destination == source
# прошлый выход бывает текущим входом) и выходы нового прогона (их только что
# опубликовали). dry_run ничего не удаляет, а называет (D7): ожидаемые имена частей
# известны и холостому прогону. S11: и при overwrite_existing = no, когда manifest
# обесценен (MANIFEST_STALE) и файл перекодируется.
# Аргументы: старые выходы (построчно), каталог выхода, источник, расширение, новые выходы
# (построчно).
purge_manifest_outputs() {
	local old="$1" output_dir="$2" src="$3" ext="$4" new="$5"
	[ -n "$old" ] || return 0
	local path out_dir_key in_key ext_key nl=$'\n' new_keys=$'\n'
	canon_path "${output_dir%/}/."; collision_key "${CANON_PATH%/*}"; out_dir_key="$COLLISION_KEY"
	canon_path "$src"; collision_key "$CANON_PATH"; in_key="$COLLISION_KEY"
	collision_key ".$ext"; ext_key="$COLLISION_KEY"
	while IFS= read -r path; do
		[ -n "$path" ] || continue
		canon_path "$path"; collision_key "$CANON_PATH"; new_keys="$new_keys$COLLISION_KEY$nl"
	done <<< "$new"
	while IFS= read -r path; do
		[ -z "${manifest_windows_destination:-}" ] || path="${path//\\//}"
		[ -n "$path" ] && [ -f "$path" ] || continue
		canon_path "$path"; collision_key "$CANON_PATH"
		[ "${COLLISION_KEY%/*}" = "$out_dir_key" ] || continue
		if [ "$COLLISION_KEY" = "$in_key" ] || is_batch_input "$path"; then continue; fi
		case "$COLLISION_KEY" in *"$ext_key") ;; *) continue ;; esac
		case "$new_keys" in *"$nl$COLLISION_KEY$nl"*) continue ;; esac
		if [ "$dry_run" = "yes" ]; then
			log_msg "INFO" "[DRY-RUN] после успешного кодирования был бы удалён выход прошлого прогона: $path"
		else
			log_msg "INFO" "Удаление выхода прошлого прогона: $path"
			rm -f -- "$path"
		fi
	done <<< "$old"
	return 0
}

human_size() {
	local bytes="${1:-0}"
	case "$bytes" in *[!0-9]*) bytes=0 ;; esac
	if [ "$bytes" -ge $((1024*1024*1024)) ] 2>/dev/null; then
		awk "BEGIN {printf \"%.1f GB\", $bytes/1073741824}"
	elif [ "$bytes" -ge $((1024*1024)) ] 2>/dev/null; then
		awk "BEGIN {printf \"%.1f MB\", $bytes/1048576}"
	else
		awk "BEGIN {printf \"%.0f KB\", $bytes/1024}"
	fi
}

# Ключ карты коллизий. На NTFS (Git Bash) и APFS (macOS) регистр в именах не значим,
# поэтому «Movie.avi» и «movie.mp4» претендуют на ОДИН выход — а точное сравнение строк
# этого не видело: SH кодировал оба в один файл и отчитывался «Обработано: 2», тогда как
# PS1 и CMD давали обоим FAIL. Регистр опускаем ровно там, где ФС его игнорирует, —
# на Linux (case-sensitive) это дало бы ложные конфликты.
# Платформа — по OSTYPE (bash знает её сам), а не по `uname -s` в подоболочке:
# msys/cygwin/darwin — ровно те системы, где uname давал MINGW/MSYS/CYGWIN/Darwin.
_fs_case_insensitive="no"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
	msys*|cygwin*|darwin*|MINGW*|MSYS*|CYGWIN*|Darwin) _fs_case_insensitive="yes" ;;
esac
# COLLISION_KEY ← ключ пути с учётом регистра файловой системы.
collision_key() {
	COLLISION_KEY="$1"
	[ "$_fs_case_insensitive" = "yes" ] || return 0
	if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
		COLLISION_KEY="${1,,}"
	else
		COLLISION_KEY=$(perl -CSDA -e 'print lc shift' "$1") || return 1
	fi
}

# --- Канонизация пути для сравнения input/output ---
# Файл назначения может ещё не существовать, поэтому канонизируем только каталог
# (вне dry_run он создан выше через mkdir -p) и приклеиваем basename.
# Результат — в CANON_PATH. Канонический вид СУЩЕСТВУЮЩЕГО каталога за прогон не
# меняется, поэтому два последних запоминаются: encode_file канонизирует по очереди
# каталог выхода и каталог входа, и каждая канонизация — это подоболочка с `cd`.
# Несуществующий каталог не запоминается: его создадут, и тогда ответ станет другим.
_cp_k1=""; _cp_v1=""; _cp_k2=""; _cp_v2=""
canon_path() {
	local d b k
	if [ "$1" = / ]; then CANON_PATH=/; return; fi
	path_dir "$1"; d="$PATH_DIR"
	path_base "$1"; b="$PATH_BASE"
	if [ -d "$d" ]; then
		if [ "$d" = "$_cp_k1" ]; then
			d="$_cp_v1"
		elif [ "$d" = "$_cp_k2" ]; then
			d="$_cp_v2"
		else
			k="$d"
			d="$(cd "$d" 2>/dev/null && pwd -P)" || d="$k"
			_cp_k2="$_cp_k1"; _cp_v2="$_cp_v1"
			_cp_k1="$k"; _cp_v1="$d"
		fi
	fi
	CANON_PATH="${d%/}/$b"
}

# F-collision. Каталоги источника и назначения в каноническом виде. Если dest лежит
# СТРОГО ВНУТРИ source, рекурсивный find подхватывает уже сконвертированные выходы и
# гонит их по кругу (или перекодирует поверх) — такие файлы исключаем из обработки.
# Важно: dest == source (in-place) НЕ считается вложенностью — там файлы это легитимные
# источники, а коллизию «выход совпал со входом» снимает пофайловая проверка F12.
# Канонизация снимает ../ и различия форм пути на всех платформах.
canon_path "$folder_destination"; collision_key "$CANON_PATH"; canon_destination="$COLLISION_KEY"
canon_path "$folder_sources"; collision_key "$CANON_PATH"; canon_sources="$COLLISION_KEY"
dest_inside_source="no"
case "$canon_destination" in
	"$canon_sources") ;;
	"${canon_sources%/}"/*) dest_inside_source="yes" ;;
esac

# --- J1. Прогресс-бар в CLI ---
# Третий аргумент — ПОДПИСЬ ФАЗЫ, и она отделена от имени файла намеренно.
# Локальный путь состоит из одной фазы, поэтому подписи там нет; удалённый — из
# четырёх (отправка → очередь/ожидание карты → кодирование → скачивание), и
# раньше каждая называла себя по-своему: слово «отправка» подставлялось ВМЕСТО
# имени файла, ожидание карты печатало свою строку поверх бара, а скачивание не
# показывало ничего. На файле в 3 ГБ «ничего не происходит» длится минуты и
# неотличимо от зависания — ровно того, ради недопущения которого писалась вся
# политика отказов удалённого пути.
show_progress_bar() {
	local pct="$1" label="$2" phase="${3:-}"
	# Процент приходит и из ответа службы: там он бывает пустым (поля нет),
	# «null» или дробным («42.5»). `printf %d` на таком значении печатает
	# «invalid number», а `$(( ))` — «arithmetic syntax error», и это на КАЖДОМ
	# опросе задачи. Приводим к целому здесь, а не в каждом вызывающем.
	pct="${pct%%.*}"
	case "$pct" in
		''|*[!0-9]*) pct=0 ;;
	esac
	[ "$pct" -gt 100 ] 2>/dev/null && pct=100
	# Параллельный режим: N подоболочек пишут в один терминал, и `\r`-бары рисуются
	# поверх друг друга — на экране мелькает мешанина, по которой не видно ни одного
	# файла целиком. Тогда переходим на построчный вывод и печатаем не чаще, чем раз
	# в REPORT-секунд на файл: это читаемо и не заливает лог.
	if [ "${parallel_count:-1}" -gt 1 ] 2>/dev/null; then
		now_s; local now=$NOW_S
		local every="${FFCONV_PARALLEL_REPORT_SECONDS:-5}"
		if [ "$pct" -ge 100 ] || [ -z "${_pp_last:-}" ] || [ $((now - _pp_last)) -ge "$every" ]; then
			_pp_last="$now"
			printf '  %s: %d%%%s\n' "${label##*/}" "$pct" "${phase:+  · $phase}"
		fi
		return
	fi
	local filled=$((pct / 2)) empty=$((50 - pct / 2)) bar=""
	for ((j=0; j<filled; j++)); do bar="${bar}#"; done
	for ((j=0; j<empty; j++)); do bar="${bar}."; done
	printf "\r  [%s] %3d%%  %s%s" "$bar" "$pct" "${label##*/}" "${phase:+  · $phase}"
}

# --- Разбор вывода `ffmpeg -i` ---
# Без процессов: прежде здесь стояли конвейеры из echo/grep/head/sed — около
# дюжины процессов на каждый файл пакета. Семантика прежних конвейеров сохранена:
#   MI_VBR    — первое «N kb/s» в ПЕРВОЙ строке «Stream #…Video:» (строка ищется без
#               учёта регистра, как grep -i; «kb/s» — с учётом, как grep -o);
#   MI_CBR    — все «bitrate: N» первой строки с «bitrate:» (строка — без учёта
#               регистра), по одному на строку, как `grep -o | sed`;
#   MI_DUR    — первое чч:мм:сс среди строк «Duration:», где оно есть;
#   MI_ACODEC — кодек из первой строки «Stream #…: Audio: <имя>»; если
#               такого вхождения с учётом регистра нет — вся строка (как у sed);
#   MI_SUBS   — число строк «Stream #…Subtitle:» (дорожки субтитров источника).
parse_media_info() {
	local line rest ncm="no" vline="" cline="" aline="" n=0
	local re_v='([0-9]+) kb/s' re_c='bitrate: ([0-9]*)' re_d='[0-9]+:[0-9]+:[0-9]+([.][0-9]+)?' re_a='^[a-z0-9_]*'
	local stream='^ {0,4}Stream #[0-9]+:[0-9]+[^[:space:]]*: (Audio|Video|Subtitle): '
	local duration='^ {0,2}Duration: '
	MI_AUDIO=0
	MI_VBR=""; MI_CBR=""; MI_DUR=""; MI_ACODEC=""; MI_SUBS=0
	shopt -q nocasematch && ncm="yes"
	shopt -s nocasematch
	while IFS= read -r line; do
		if [[ $line =~ $stream ]]; then
			case "${BASH_REMATCH[1]}" in
				Audio) MI_AUDIO=$((MI_AUDIO+1)); [ -n "$aline" ] || aline="$line" ;;
				Video) [ -n "$vline" ] || [[ $line == *"(attached pic)"* ]] || vline="$line" ;;
				Subtitle) MI_SUBS=$((MI_SUBS+1)) ;;
			esac
		elif [[ $line =~ $duration ]]; then
			[ -n "$cline" ] || cline="$line"
			if [ -z "$MI_DUR" ] && [[ $line =~ $re_d ]]; then MI_DUR="${BASH_REMATCH[0]}"; fi
		fi
	done <<< "$1"
	shopt -u nocasematch
	[[ $vline =~ $re_v ]] && MI_VBR="${BASH_REMATCH[1]}"
	rest="$cline"
	while [[ $rest =~ $re_c ]]; do
		if [ "$n" -eq 0 ]; then MI_CBR="${BASH_REMATCH[1]}"; else MI_CBR="$MI_CBR"$'\n'"${BASH_REMATCH[1]}"; fi
		n=$((n + 1))
		rest="${rest#*"${BASH_REMATCH[0]}"}"
	done
	# $( ) срезал хвостовые переводы строк — так же и здесь.
	while [[ $MI_CBR == *$'\n' ]]; do MI_CBR="${MI_CBR%$'\n'}"; done
	if [[ $aline == *"Audio: "* ]]; then
		rest="${aline##*Audio: }"
		[[ $rest =~ $re_a ]] && MI_ACODEC="${BASH_REMATCH[0]}"
	else
		MI_ACODEC="$aline"
	fi
	[ "$ncm" = "yes" ] && shopt -s nocasematch
	return 0
}

# --- Функция кодирования одного файла ---
audio_copy_extension() {
	local codec
	probe_media "$1"
	codec="$MI_ACODEC"
	case "$codec" in
		aac)    AUDIO_COPY_EXT="m4a"  ;;
		mp3)    AUDIO_COPY_EXT="mp3"  ;;
		opus)   AUDIO_COPY_EXT="opus" ;;
		vorbis) AUDIO_COPY_EXT="ogg"  ;;
		flac)   AUDIO_COPY_EXT="flac" ;;
		pcm_*)  AUDIO_COPY_EXT="wav"  ;;
		*)      AUDIO_COPY_EXT="mka"  ;;
	esac
}

window_subtitles() {
	local input="$1" out="$2" start="$3" length="$4" speed="$5"
	LC_ALL=C awk -v start="$start" -v clip_len="$length" -v speed="$speed" -v vtt="${input##*.}" '
	function ms(t, a,n) {
		gsub(/,/, ".", t)
		n = split(t, a, ":")
		return (a[n] + 60*a[n-1] + (n == 3 ? 3600*a[1] : 0)) * 1000
	}
	function stamp(t) {
		t = int(t/speed + 0.5)
		return sprintf("%02d:%02d:%02d%s%03d", int(t/3600000), int(t/60000)%60, int(t/1000)%60, tolower(vtt)=="vtt" ? "." : ",", t%1000)
	}
	function flush( i,j,a,b,extra) {
		for (i=1; i<=n; i++) if (line[i] ~ /^[0-9][0-9:. ,]* --> [0-9]/) break
		if (i <= n) {
			split(line[i], t, " --> ")
			a = ms(t[1]); b = ms(t[2])
			extra = t[2]; sub(/^[^ ]+/, "", extra)
			if (a < hi && b > lo) {
				if (i > 1) print line[i-1]
				print stamp((a > lo ? a : lo) - lo) " --> " stamp((b < hi ? b : hi) - lo) extra
				for (j=i+1; j<=n; j++) print line[j]
				print ""
			}
		} else if (tolower(vtt)=="vtt") {
			for (j=1; j<=n; j++) print line[j]
			if (n > 0) print ""
		}
		n=0
	}
	BEGIN { lo = start*1000; hi = clip_len>0 ? lo+clip_len*1000 : 1e15 }
	{ sub(/\r$/, ""); if ($0 ~ /^[ \t]*$/) flush(); else line[++n]=$0 }
	END { flush() }
	' "$input" > "$out"
}

encode_file() {
	local full_path="$1" _ffconv_stage="" _ffconv_extract_dir=""
	# F-collision. Файл внутри каталога назначения — это наш собственный выход
	# (dest строго внутри source). Пропускаем, иначе перекодируем результаты по кругу.
	if [ "$dest_inside_source" = "yes" ]; then
		canon_path "$full_path"
		collision_key "$CANON_PATH"; case "$COLLISION_KEY" in
			"${canon_destination%/}"/*)
				log_msg "SKIP" "внутри каталога назначения (собственный выход): ${full_path##*/}"
				put_result "skip"
				return ;;
		esac
	fi
	path_dir "$full_path"
	local file_path="$PATH_DIR/"
	# F32. Два РАЗНЫХ имени, их нельзя смешивать:
	#   input_stem — имя источника без расширения; по нему ищутся sidecar-субтитры;
	#   file_name  — базовое имя ВЫХОДА (при save_old_extension=yes несёт расширение
	#                источника, чтобы movie.avi -> movie.avi.mp4).
	# Раньше переменная была одна: при save_old_extension=yes она становилась
	# "movie.mp4", и sidecar искался как "movie.mp4.srt" вместо "movie.srt" —
	# burn/meta молча пропускались.
	# Стем — раскрытием параметров, а не `basename | sed 's/\.[^.]*$//'`: результат тот
	# же (срезается последняя «.расширение»), но без двух процессов на каждый файл.
	local input_stem="${full_path##*/}"
	input_stem="${input_stem%.*}"
	local file_name="$input_stem"
	if [ "$save_old_extension" = "yes" ]; then file_name="${full_path##*/}"; fi
	file_path="${file_path:$_src_prefix_len}"
	# D7. Dry-run только печатает команды — каталоги зеркала не создаём. Иначе
	# «безопасный» прогон оставлял дерево пустых подпапок в destination (и маскировал
	# ошибки в самом пути: пользователь видел созданный каталог и считал путь верным).
	if [ "$dry_run" != "yes" ] && [ ! -d "$folder_destination$file_path" ]; then mkdir -p "$folder_destination$file_path"; fi

	# --- I. Извлечение аудио без перекодирования ---
	if [ "$extract_audio_copy" = "yes" ]; then
		local ext out_audio
		audio_copy_extension "$full_path"
		ext="$AUDIO_COPY_EXT"
		out_audio="${folder_destination}${file_path}${file_name}.${ext}"
		if [ -n "$collisions_file" ] && [ -s "$collisions_file" ]; then
			canon_path "$out_audio"
			collision_key "$CANON_PATH"
			if LC_ALL=C grep -qxF -- "$COLLISION_KEY" "$collisions_file"; then
				log_msg FAIL "Конфликт выходов для извлечения аудио: $out_audio"
				put_result fail
				return
			fi
		fi
		local source tmp_audio
		if [ -e "$out_audio" ]; then
			for source in "${extract_sources[@]}"; do
				if [ "$out_audio" -ef "$source" ]; then
					log_msg "FAIL" "${full_path##*/}: выход совпадает с входом: $source"
					put_result "fail"
					return
				fi
			done
			if [ ! -f "$out_audio" ]; then
				log_msg "FAIL" "Цель извлечения не является файлом: $out_audio"
				put_result "fail"
				return
			fi
			if [ "$overwrite_existing" != "yes" ]; then
				put_result "skip"
				return
			fi
		fi
		if [ "$dry_run" = "yes" ]; then
			echo "[DRY-RUN] $ffmpeg -nostdin -hide_banner -xerror -strict -2 -i \"$full_path\" -map 0:a:0 -vn -c:a copy \"$out_audio\" -y"
			return
		fi
		if ! _ffconv_extract_dir=$(mktemp -d "${out_audio%/*}/.ffconv-partial-XXXXXX"); then
			put_result "fail"
			return
		fi
		tmp_audio="$_ffconv_extract_dir/result.$ext"
		log_msg "INFO" "Извлечение аудио: ${full_path##*/}"
		local audio_rc=0
		run_ffmpeg_cancellable -nostdin -hide_banner -xerror -strict -2 -i "$full_path" -map 0:a:0 -vn -c:a copy "$tmp_audio" -y 2>"$_ffconv_extract_dir/err" || audio_rc=$?
		cat "$_ffconv_extract_dir/err" >&2
		if grep -Eiq 'partial file|Impossible to open|Error during demuxing|corrupt input packet|Packet corrupt|Error demuxing' "$_ffconv_extract_dir/err"; then audio_rc=1; fi
		rm -f -- "$_ffconv_extract_dir/err"
		if [ "$audio_rc" != 0 ] ||
		   [ ! -s "$tmp_audio" ] || [ -d "$out_audio" ] || ! mv -f -- "$tmp_audio" "$out_audio"; then
			log_msg "FAIL" "${full_path##*/}"
			put_result "fail"
		else
			local out_sz in_sz
			out_sz=$(stat -c%s "$out_audio" 2>/dev/null || stat -f%z "$out_audio" 2>/dev/null || echo 0)
			in_sz=$(stat -c%s "$full_path" 2>/dev/null || stat -f%z "$full_path" 2>/dev/null || echo 0)
			log_msg "OK" "${full_path##*/} -> ${out_audio##*/}"
			put_result "ok:${out_sz}:${in_sz}"
		fi
		rm -f -- "$tmp_audio"
		rmdir -- "$_ffconv_extract_dir"
		return
	fi

	if [ "$create_frame" = yes ] && [ -s "${collisions_file:-}" ]; then
		local ft="${folder_destination}${file_path}${file_name}"
		[ "$contact_sheet" = 0 ] || ft="${ft}_sheet.png"
		canon_path "$ft"; collision_key "$CANON_PATH"
		if LC_ALL=C grep -qxF -- "$COLLISION_KEY" "$collisions_file"; then
			put_result fail
			return
		fi
	fi
	if [ "$create_frame" = "yes" ] && [ "$contact_sheet" != 0 ]; then
		local sheet="${folder_destination}${file_path}${file_name}_sheet.png" tmp_sheet filter cols=1 rows
		if [ -f "$sheet" ] && [ "$overwrite_existing" != yes ]; then put_result "skip"; return; fi
		probe_media "$full_path"
		if [ -z "$MI_DUR" ]; then
			log_msg FAIL "Для обзорного листа нужна длительность: ${full_path##*/}"
			put_result fail
			return
		fi
		while [ $((cols*cols)) -lt "$contact_sheet" ]; do cols=$((cols+1)); done
		rows=$(((contact_sheet + cols - 1) / cols))
		local sheet_fps
		sheet_fps=$(awk -v d="$MI_DUR" -v n="$contact_sheet" 'BEGIN {split(d,t,":"); sec=t[1]*3600+t[2]*60+t[3]; if(sec>0) printf "%.9f", n/sec}')
		if [ -z "$sheet_fps" ]; then log_msg FAIL "$full_path: нулевая длительность"; put_result fail; return; fi
		local sheet_font="" native_font
		case "$OSTYPE" in
			msys*|cygwin*)
				native_font=$(cygpath -am "${WINDIR:-C:/Windows}/Fonts/arial.ttf")
				sheet_font="fontfile='${native_font%%:*}\\:${native_font#*:}':" ;;
			darwin*)
				if [ -f "/System/Library/Fonts/Supplemental/Arial.ttf" ]; then
					sheet_font="fontfile='/System/Library/Fonts/Supplemental/Arial.ttf':"
				fi ;;
		esac
		filter="select='gte(t*$sheet_fps,selected_n)',scale=256:144:force_original_aspect_ratio=decrease,pad=256:144:(ow-iw)/2:(oh-ih)/2,drawtext=${sheet_font}text='%{pts\:hms}':x=8:y=h-th-8:fontsize=16:fontcolor=white:box=1:boxcolor=black@0.7,tile=${cols}x${rows}:nb_frames=$contact_sheet"
		if [ "$dry_run" = yes ]; then
			printf '[DRY-RUN] Обзорный лист: %s (%s кадров)\n' "$sheet" "$contact_sheet"
			return
		fi
		tmp_sheet=$(partial_path "$sheet")
		_register_tmp "$tmp_sheet"
		if run_ffmpeg_cancellable -nostdin -hide_banner -loglevel error -i "$full_path" -vf "$filter" -frames:v 1 -update 1 "$tmp_sheet" -n &&
		   [ -s "$tmp_sheet" ] && [ ! -d "$sheet" ] && mv -f -- "$tmp_sheet" "$sheet"; then
			log_msg OK "Обзорный лист: $sheet"
			put_result "ok:0:0"
		else
			log_msg FAIL "Не удалось создать обзорный лист: $sheet"
			put_result fail
		fi
		return
	fi

	if [ "$create_frame" = "yes" ]; then
		local frame_dir="${folder_destination}${file_path}${file_name}"
		local frame_done="${frame_dir}/.frames_complete"
		# Готовность каталога кадров определяем по маркеру завершения, а не по факту его
		# существования: прерванный прогон оставлял частичный каталог, который молча
		# пропускался при повторном запуске (кадры так и не догружались).
		local expected="" interval="" count=0 next
		if [ -f "$frame_done" ]; then read -r expected interval < "$frame_done" || :; fi
		if [ -f "$frame_done" ] && [ "$overwrite_existing" != yes ]; then
			while printf -v next '%05d' "$((count+1))" && [ -f "$frame_dir/${file_name}_$next.png" ]; do count=$((count+1)); done
			if (( count > 0 )) && [ "${interval:-1}" = "$frame_interval" ] && [ "${expected:-$count}" = "$count" ]; then
				put_result skip
				return
			fi
			log_msg WARN "Неполный набор кадров или изменён интервал: $frame_dir"
		fi
		# F-percent. `%` в имени файла ИЛИ в пути ломает image2-мультиплексор: после `%`
		# он принимает только d/цифру/%, всё прочее — «Invalid argument». Удваиваем `%`
		# везде, кроме нашего собственного счётчика `%05d`, — image2 читает `%%` как один
		# литеральный `%`. Файл «50% off.mp4» до этого падал на каждом прогоне.
		local frame_out="${frame_dir//%/%%}/${file_name//%/%%}_%05d.png"
		if [ "$dry_run" = "yes" ]; then
			echo "[DRY-RUN] $ffmpeg -nostdin -hide_banner -xerror -strict -2 -i \"$full_path\" -vf fps=1/${frame_interval}:start_time=0:round=up \"$frame_out\""
			return
		fi
		if [ -d "$frame_dir" ] && [ ! -f "$frame_done" ] &&
		   [ ! -f "$frame_dir/.frames_partial" ] && [ -n "$(ls -A "$frame_dir" 2>/dev/null)" ]; then
			log_msg "FAIL" "${full_path##*/}: каталог кадров занят посторонними файлами: $frame_dir"
			put_result "fail"
			return
		fi
		local old frame
		if ! _ffconv_stage=$(mktemp -d "${frame_dir%/*}/.ffconv-partial-XXXXXX"); then
			put_result "fail"
			return
		fi
		frame_out="${_ffconv_stage//%/%%}/${file_name//%/%%}_%05d.png"
		log_msg "INFO" "Извлечение кадров: $full_path"
		if run_ffmpeg_cancellable -nostdin -hide_banner -xerror -strict -2 -i "$full_path" -vf "fps=1/${frame_interval}:start_time=0:round=up" "$frame_out" &&
			mkdir -p -- "$frame_dir" && publish_frames "$_ffconv_stage"/"$file_name"_*.png && (
				read -r frame_count _ < "$frame_done" || exit 1
			for old in "$frame_dir"/"$file_name"_[0-9][0-9][0-9][0-9][0-9]*.png; do
				[ -f "$old" ] || continue
				frame=${old##*/}; frame=${frame#"$file_name"_}; frame=${frame%.png}
				# Только хвост предыдущего комплекта image2 с точным шаблоном %05d.
				case "$frame" in *[!0-9]*|0?????*) continue ;; esac
				[ "$frame" -gt "$frame_count" ] 2>/dev/null && [ "$frame" -le "$expected" ] 2>/dev/null || continue
				rm -f -- "$old" || exit 1
			done
			rm -f -- "$frame_dir/.frames_partial"
		   ); then
			log_msg "OK" "Кадры: ${full_path##*/}"
			put_result "ok:0:0"
		else
			log_msg "FAIL" "${full_path##*/}"
			put_result "fail"
		fi
		clean_frame_stage
		return
	fi

	local current_format_out="$format_files_out"
	# copy_codecs сохраняет исходный контейнер — расширение выхода берём из источника
	# ДО проверки существования, иначе ищем .mp4 вместо, например, .avi и не находим готовый файл.
	if [ "$copy_codecs" = "yes" ]; then current_format_out="${full_path##*.}"; fi

	# Запрещаем заменять любой вход, включая соседний файл с именем части.
	# Суффикс " (part.N)" коллизию снимает, поэтому заранее известный суффикс
	# (part_suffix_known — режим [split] start) в сравнение включён. При [split] length
	# число частей зависит от длительности и здесь ещё неизвестно, поэтому сверяем
	# базовое имя — сознательный консерватизм: лучше отклонить файл, чем закодировать
	# его поверх самого себя.
	canon_path "${folder_destination}${file_path}${file_name}${part_suffix_known}.${current_format_out}"
	local canon_out="$CANON_PATH"
	canon_path "$full_path"
	if [ "$canon_out" = "$CANON_PATH" ] || is_batch_input "$canon_out"; then
		log_msg "FAIL" "${full_path##*/}: выход совпадает с входом $canon_out — файл пропущен (задайте другой destination, префикс или формат; при [split] length имя частей заранее неизвестно, поэтому in-place отклоняется)"
		put_result "fail"
		return
	fi

	# ВАЖЕН ПОРЯДОК: manifest проверяется РАНЬШЕ карты коллизий. При in-place
	# (destination == source) повторный прогон видит и movie.avi, и уже созданный
	# movie.mp4 — оба претендуют на один выход, и карта давала FAIL «конфликт
	# выходов» файлу, который на самом деле давно готов. Готовность старше спора.
	# Готовность подтверждает manifest: state=complete + неизменившийся источник + все
	# перечисленные выходы на месте. Раньше признаком готовности считалось наличие одной
	# лишь `(part.1)` — если остальные части не создались (обрыв, падение, нехватка
	# места), весь input молча пропускался как «уже готовый» и хвост терялся навсегда.
	local output_dir="${folder_destination}${file_path}"
	local legacy_manifest="${output_dir}.${file_name}.ffconv"
	local manifest="${manifest_root}/${file_path#/}.${file_name}.ffconv"
	if [ ! -f "$manifest" ] && [ -n "${manifest_legacy_root:-}" ] &&
	   [ -f "$manifest_legacy_root/${file_path#/}.$file_name.ffconv" ]; then
		legacy_manifest="$manifest_legacy_root/${file_path#/}.$file_name.ffconv"
	fi
	local previous_manifest="$manifest" legacy_header
	if [ -f "$legacy_manifest" ]; then
		IFS= read -r legacy_header < "$legacy_manifest" || :
		if [ "${legacy_header%$'\r'}" != '# ffconv-manifest v1' ]; then legacy_manifest=""; fi
	fi
	if [ ! -f "$manifest" ] && [ -f "$legacy_manifest" ]; then previous_manifest="$legacy_manifest"; fi
	local file_sig="${settings_sig}|fmt=${current_format_out}|copy=${copy_codecs}"
	local sub_path="" sub_lang=rus track_choice=auto
	if [ "$copy_codecs" != yes ] && [ "$audio_only" != yes ] && [ "${audio_tracks:-auto}" != auto ]; then
		track_choice="$audio_tracks"
		if ! [[ $track_choice =~ ^(all|[1-9][0-9]{0,3})$ ]] || [ "$remote_active" = yes ]; then
			log_msg FAIL "audio_tracks: выберите auto, all или номер от 1. На сервере поддерживается только auto."
			put_result fail
			return
		fi
		file_sig="$file_sig|tracks=$track_choice"
	fi
	if [ "$video_subtitles_status" = "+" ] && [ "$copy_codecs" != "yes" ] && [ "$audio_only" != "yes" ]; then
		local sub_ext sub_hash candidate lang prefix="${folder_sources}${file_path}${input_stem}." matches=0
		for sub_ext in srt vtt; do
			if [ -f "$prefix$sub_ext" ]; then sub_path="$prefix$sub_ext"; break; fi
		done
		if [ -z "$sub_path" ]; then
			for candidate in "$prefix"*.srt "$prefix"*.vtt; do
				[ -f "$candidate" ] || continue
				lang=${candidate#"$prefix"}
				[[ "$lang" =~ ^([a-zA-Z]{2,3})(-[a-zA-Z0-9]+)*\.(srt|vtt)$ ]] || continue
				sub_lang=${BASH_REMATCH[1]}; sub_path="$candidate"; matches=$((matches+1))
			done
			if [ "$matches" != 1 ]; then
				sub_path=""
				log_msg WARN "${full_path##*/}: субтитры не добавлены, найдено подходящих файлов: $matches"
			else
				sub_lang=$(printf '%s' "$sub_lang" | tr '[:upper:]' '[:lower:]')
				case $sub_lang in
					ru) sub_lang=rus ;; en) sub_lang=eng ;; kk) sub_lang=kaz ;; de) sub_lang=deu ;;
					fr) sub_lang=fra ;; uk) sub_lang=ukr ;; es) sub_lang=spa ;; it) sub_lang=ita ;;
					zh) sub_lang=zho ;; ja) sub_lang=jpn ;; pt) sub_lang=por ;; ko) sub_lang=kor ;; ??) sub_lang=und ;;
				esac
			fi
		fi
		if [ -n "$sub_path" ]; then
			if command -v sha256sum >/dev/null 2>&1; then sub_hash=$(sha256sum < "$sub_path")
			else sub_hash=$(shasum -a 256 < "$sub_path"); fi
			file_sig="$file_sig|sub=${sub_path##*/}:${sub_hash%% *}"
		fi
	fi
	if [ "$overwrite_existing" != "yes" ] && manifest_is_complete "$previous_manifest" "$full_path" "$file_sig"; then
		if [ "$dry_run" != "yes" ] && [ "$previous_manifest" != "$manifest" ]; then
			if ! mkdir -p -- "${manifest%/*}" || ! migrate_manifest_file "$previous_manifest" "$manifest"; then
				log_msg "WARN" "Не удалось перенести manifest: $previous_manifest"
			fi
		fi
		put_result "skip"
		return
	fi

	# F-collision-map. Выход этого файла оспаривается другим входом (карта построена
	# до кодирования). Обрабатывать нельзя: кто-то из группы затрёт чужой результат.
	if [ -n "${collisions_file:-}" ] && [ -s "${collisions_file:-/dev/null}" ] \
		&& collision_key "$canon_out" && LC_ALL=C grep -qxF -- "$COLLISION_KEY" "$collisions_file"; then
		log_msg "FAIL" "${full_path##*/}: конфликт выходов — файл пропущен"
		put_result "fail"
		return
	fi

	# D2. Выходы прошлого прогона запоминаются здесь, а удаляются после успеха всех
	# частей (purge_manifest_outputs после цикла) — общего для локального и удалённого
	# путей: оба публикуют результат под теми же именами частей.
	local old_outputs=""
	if [ "$overwrite_existing" = "yes" ]; then
		manifest_read_outputs "$previous_manifest"; old_outputs="$MANIFEST_OUTPUTS"
	fi

	# F7. overwrite_existing=yes → готовый файл не считаем финальным и перекодируем с
	# новыми настройками (ffmpeg -y перезапишет). Иначе валидный файл пропускается.
	if [ "$overwrite_existing" != "yes" ]; then
		if [ -f "${folder_destination}${file_path}${file_name}${part_suffix_known}.${current_format_out}" ]; then
			# E3. Проверка валидности существующего файла. Без локального ffmpeg
			# проверить нечем, и «не прошёл проверку» означало бы УДАЛЕНИЕ готового
			# файла из-за отсутствия инструмента — считаем такой файл готовым.
			if [ "$ffmpeg_available" != "yes" ]; then
				put_result "skip"
				return
			elif run_ffmpeg_cancellable -nostdin -v error -i "${folder_destination}${file_path}${file_name}${part_suffix_known}.${current_format_out}" -f null - 2>/dev/null; then
				put_result "skip"
				return
			else
				log_msg WARN "Битый файл будет заменён только после успешной обработки: $canon_out"
			fi
		fi
		# S11. overwrite_existing = no, но manifest этого входа обесценен (источник или
		# настройки сменились) и файл всё-таки перекодируется: хвост прошлого прогона
		# убирается так же, как при overwrite = yes (после успеха), — иначе новый
		# [split] length с меньшим числом частей оставлял старые (part.k) рядом с
		# новыми. Стоит ПОСЛЕ проверки готового выхода: валидный выход при
		# overwrite = no пропускается, и его соседей это правило не трогает.
		if [ "${MANIFEST_STALE:-no}" = "yes" ]; then
			manifest_read_outputs "$previous_manifest"; old_outputs="$MANIFEST_OUTPUTS"
		fi
	fi

	if [ "$dry_run" != "yes" ]; then
		if [ ! -d "${manifest%/*}" ] && ! mkdir -p -- "${manifest%/*}"; then
			log_msg "FAIL" "Не удалось создать служебный каталог: ${manifest%/*}"
			put_result "fail"
			return
		fi
		local legacy_upload="${output_dir}.${file_name}.ffconv.upload"
		if [ "${remote_active:-no}" = "yes" ] && [ -f "$legacy_upload" ] && [ ! -e "$manifest.upload" ]; then
			if ! migrate_manifest_file "$legacy_upload" "$manifest.upload"; then
				log_msg "FAIL" "Не удалось перенести состояние загрузки: $legacy_upload"
				put_result "fail"
				return
			fi
		fi
	fi

	# E4 + J1. Один вызов ffmpeg -i для получения битрейта и длительности (раньше
	# запускались два отдельных pipeline'а на тот же файл — лишняя задержка для больших библиотек).
	local ffmpeg_info=""
	if [ "$ffmpeg_available" = "yes" ]; then
		probe_media "$full_path"; ffmpeg_info="$MEDIA_INFO"
	fi

	# Битрейт ИМЕННО видеопотока: строка `Stream #0:0: Video: ..., 1808 kb/s`.
	# Раньше брали `Duration: ..., bitrate: 2000 kb/s` — это битрейт КОНТЕЙНЕРА
	# (видео + аудио + overhead). Настройка обещает не повышать исходный видеобитрейт,
	# а сравнивала с завышенным числом и потому всё равно его повышала.
	parse_media_info "$ffmpeg_info"
	local src_video_bitrate="$MI_VBR" src_sub_streams="$MI_SUBS"

	# Часть контейнеров (MKV/WebM) per-stream битрейт не сообщает. Тогда откатываемся
	# на битрейт контейнера — это верхняя оценка, а не битрейт видео, поэтому говорим
	# об этом в лог, а не выдаём молча за исходный видеобитрейт.
	local src_cap="$src_video_bitrate"
	if [ -z "$src_cap" ]; then
		src_cap="$MI_CBR"
		if [ -n "$src_cap" ] && [ "$video_bitrate_status" = "+" ] && [ "$audio_only" != "yes" ]; then
			log_msg "WARN" "${full_path##*/}: битрейт видеопотока не сообщён, используется битрейт контейнера (${src_cap}k) — верхняя оценка"
		fi
	fi

	local set_video_bitrate_final=""
	if [ "$audio_only" != "yes" ] && [ "$video_bitrate_status" = "+" ] && [ "$video_quality_status" != "+" ]; then
		if [ -n "$src_cap" ] && [ "$src_cap" -lt "$set_video_bitrate_orig" ] 2>/dev/null; then
			set_video_bitrate_final="-b:v ${src_cap}k"
		else
			set_video_bitrate_final="-b:v ${set_video_bitrate_orig}k"
		fi
	fi

	local convert_settings
	if [ "$copy_codecs" = "yes" ]; then
		convert_settings="-c copy -map 0"
	else
		# -map_metadata 0 сохраняет глобальные теги источника (title/artist/date) при
		# перекодировании; несовместимые с контейнером — ffmpeg тихо отбрасывает.
		convert_settings="$video_settings $set_video_bitrate_final $audio_settings -map_metadata 0"
		case $track_choice in
			auto) ;;
			all) convert_settings="$convert_settings -map 0:v:0? -map 0:a?" ;;
			*) convert_settings="$convert_settings -map 0:v:0? -map 0:a:$((track_choice-1))" ;;
		esac
	fi

	# Идентификатор загрузки объявляем ЗДЕСЬ, до расчёта границ частей: тонкому
	# клиенту без локального ffmpeg длительность известна только из ответа службы,
	# а нужна она раньше — иначе «запасной источник длительности», обещанный
	# docs/constraints.md, мёртв, и [split] length у тонкого клиента не работает вовсе.
	# Загрузка одна на исходный файл; блок в цикле по частям её не повторит.
	local remote_upload_id="" remote_sub_id=""
	local file_duration=0
	local dur_str="$MI_DUR"
	if [ -n "$dur_str" ]; then
		IFS=':' read -r x y z <<< "$dur_str"
		# 10#, а не ${x#0}: на однозначном поле срез ведущего нуля даёт пустую
		# строку и «arithmetic syntax error» (см. check_hms выше).
		file_duration=$((10#$x*3600 + 10#$y*60 + 10#${z%%.*}))
		[[ $z == *.* && ${z#*.} == *[1-9]* ]] && file_duration=$((file_duration + 1))
	fi

	# Запасной источник длительности — ответ службы на POST /uploads/{id}/complete.
	# Он нужен ДО расчёта границ частей, поэтому загрузку делаем здесь, а не в цикле:
	# иначе `remote_active = yes` + `[split] length` у тонкого клиента давали
	# «Длительность неизвестна, разбиение пропущено», и обещанный фолбэк был мёртв.
	# Условия узкие намеренно: обычный клиент с ffmpeg сюда не заходит вовсе, а
	# dry_run не грузит байты по определению.
	# file_remote — решение для ФАЙЛА: откат после сбоя ранней загрузки действует на
	# все его части (цикл по частям берёт отсюда исходное значение part_remote).
	local file_remote="$remote_active"
	if [ "$remote_active" = "yes" ] && [ "$dry_run" != "yes" ] && \
	   [ "${file_duration:-0}" -le 0 ] 2>/dev/null && [ "$length_coding_status" = "+" ]; then
		log_msg "INFO" "Длительность неизвестна локально — берём её у службы: ${full_path##*/}"
		REMOTE_UPLOAD_SIDECAR="${manifest}.upload"
		if remote_upload "$full_path"; then
			remote_upload_id="$REMOTE_UPLOAD_ID"
			printf "\n"
			if [ -n "${REMOTE_UPLOAD_DURATION:-}" ]; then
				file_duration="${REMOTE_UPLOAD_DURATION%%.*}"
				[[ $REMOTE_UPLOAD_DURATION == *.* && ${REMOTE_UPLOAD_DURATION#*.} == *[1-9]* ]] && file_duration=$((file_duration + 1))
			fi
		else
			printf "\n"
			REMOTE_UPLOAD_SIDECAR=""
			# Сбой загрузки — отказ службы, а не «длительность неизвестна». Раньше
			# прогон шёл дальше: цикл по частям грузил файл второй раз и при удаче
			# отправлял его одной задачей ЦЕЛИКОМ, без разбиения, о котором просил
			# config.ini. Решает on_failure — как при сбое загрузки внутри цикла.
			if remote_fallback_allowed "$full_path" "загрузка не удалась"; then
				file_remote="no"
			else
				log_msg "FAIL" "${full_path##*/}: загрузка не удалась"
				put_result "fail"
				return
			fi
		fi
		REMOTE_UPLOAD_SIDECAR=""
		[ "${file_duration:-0}" -gt 0 ] 2>/dev/null || file_duration=0
	fi

	# Видео-фильтры. vf_args/af_args — argv-массивы: значение фильтра (путь
	# субтитров, force_style с пробелами) проходит как ЕДИНЫЙ токен без word-splitting.
	local -a vf_args=()
	local current_vf_chain="$vf_chain"
	local -a af_args=()
	local current_af_chain="$af_chain"
	# Снимки до per-part модификаций (subtitles burn / meta -map). Восстанавливаются
	# в начале каждой итерации цикла по частям, иначе между частями накапливаются
	# "subtitles=...,subtitles=..." в vf_chain и "-map 0 -map 1 -map 0 -map 1" в convert_settings.
	local convert_settings_base="$convert_settings"
	local vf_chain_base="$current_vf_chain"
	local af_chain_base="$current_af_chain"

	if [ "$start_coding_status" = "+" ] && (( file_duration > 0 && start_coding_value >= file_duration )); then
		log_msg "FAIL" "Начало фрагмента за концом файла: ${full_path##*/}"
		put_result "fail"
		return
	fi
	if [ "$length_coding_status" = "+" ]; then
		local duration="$file_duration"

		local -a split_points=()
		if [ "$split_by_silence" = "yes" ]; then
			echo -e "\n\nЖдите! Идёт поиск пауз в файле:\n$full_path\n"
			new_run_file silence ""
			local number='(-?[0-9]+([.][0-9]+)?([eE][+-]?[0-9]+)?)' silence_start_val="" point
			run_ffmpeg_cancellable -nostdin -i "$full_path" -nostats -af "silencedetect=n=${silence_threshold}:d=${silence_duration}" -f null - 2>"$NEW_FILE" || :
			while IFS= read -r line; do
				if [[ $line =~ silence_start:[[:space:]]+$number ]]; then silence_start_val=${BASH_REMATCH[1]}; fi
				if [ -n "$silence_start_val" ] && [[ $line =~ silence_end:[[:space:]]+$number ]]; then
					point=$(LC_ALL=C awk -v a="$silence_start_val" -v b="${BASH_REMATCH[1]}" 'BEGIN {printf "%d", (a+b)/2}')
					if ((point > 0 && point < file_duration)); then split_points+=("$point"); fi
					silence_start_val=""
				fi
			done < "$NEW_FILE"
		fi

		# F16. Сначала строим МОНОТОННЫЙ массив границ, и только потом считаем длительности
		# как разность соседних границ. Раньше длина i-й части бралась как
		# length_coding_value-(part_start-new_part_start) — то есть в предположении, что
		# СЛЕДУЮЩАЯ граница осталась на номинальном месте. Но она тоже сдвигалась к своей
		# тишине → между частями появлялись зазоры и перекрытия.
		# length_silent[i] хранит длительность i-го куска; "END" = «до конца файла».
		# Локальный массив вместо eval-генерированных глобалов length_coding_value_silent${i} —
		# в параллельном режиме каждая подоболочка получает свою копию, и границы частей
		# одного файла не протекают в соседний.
		local -a num=()
		local -a length_silent=()
		local max_parts=1000
		local i
		for ((i=0; i<max_parts; i++)); do
			local nominal=$((length_coding_value * i))
			if ((duration <= nominal)); then break; fi
			local bnd=$nominal
			# i==0 — начало файла: притягивать его к тишине нельзя, иначе начало срезается.
			if (( i > 0 )) && [ "$split_by_silence" = "yes" ] && [ ${#split_points[@]} -gt 0 ]; then
				local best_point=$nominal
				local best_diff=999999
				for p in "${split_points[@]}"; do
					local d=$((p - nominal))
					if (( d < 0 )); then d=$(( -d )); fi
					if (( d < best_diff )); then
						best_diff=$d
						best_point=$p
					fi
				done
				if (( best_diff <= length_coding_value/2 )); then bnd=$best_point; fi
			fi
			# Монотонность: граница обязана строго расти, иначе получим part нулевой или
			# отрицательной длины (две номинальные точки могли притянуться к одной тишине).
			if (( i > 0 )) && (( bnd <= num[i-1] )); then bnd=$nominal; fi
			if (( i > 0 )) && (( bnd <= num[i-1] )); then break; fi
			num+=("$bnd")
		done
		if [ "$start_coding_status" != "+" ] && (( duration > length_coding_value * max_parts )); then
			log_msg FAIL "$full_path: более $max_parts частей. Задайте длину не менее $(((duration+max_parts-1)/max_parts)) с."
			put_result fail
			return
		fi
		# Длительности = разности соседних границ. Последняя часть идёт ДО КОНЦА файла:
		# фиксированный -t обрезал бы хвост, если граница сдвинулась к тишине назад.
		if [ "$split_by_silence" = "yes" ] && [ ${#num[@]} -gt 0 ]; then
			for ((i=0; i<${#num[@]}; i++)); do
				if (( i+1 < ${#num[@]} )); then
					length_silent[$i]=$(( num[i+1] - num[i] ))
				else
					length_silent[$i]="END"
				fi
			done
		fi
	else
		local -a num=(0)
	fi

	# Duration N/A или 0 → num пуст → файл молча пропускался. Обрабатываем целиком.
	#
	# «Целиком» обязано означать целиком. Раньше сбрасывался только массив границ, а
	# current_set_length оставался равным `-t L` — выход без суффикса «(part.N)»
	# содержал ПЕРВЫЕ L секунд, статус OK, manifest записан, и следующий прогон
	# пропускал файл навсегда. Входы с Duration: N/A реальны: недописанные mkv/webm,
	# часть .vob/.mts. Обрезать втихую то, что обещали обработать целиком, нельзя.
	local length_disabled="no"
	if [ ${#num[@]} -eq 0 ]; then
		num=(0)
		if [ -n "$set_length_coding" ] && [ "$start_coding_status" != "+" ]; then
			log_msg "WARN" "Длительность неизвестна: разбиение пропущено И ограничение длительности снято, файл обрабатывается целиком: ${full_path##*/}"
			length_disabled="yes"
		else
			log_msg "WARN" "Длительность неизвестна, разбиение пропущено: ${full_path##*/}"
		fi
	fi

	if [ "$start_coding_status" = "+" ]; then
		num=("$start_coding_value")
		# Фрагмент [start, start+length]. length_silent выше посчитан для разбиения ОТ
		# НУЛЯ, и фрагмент получал длину его первой части: конец притягивался к паузе
		# у length, а не у start+length. Притяжка та же (порог — половина длины), но
		# к концу самого фрагмента; паузы рядом нет — номинальная длина (-t length).
		if [ "$split_by_silence" = "yes" ] && [ "$length_coding_status" = "+" ]; then
			length_silent=()
			local f_end=$((start_coding_value + length_coding_value)) f_best=999999 f_len="" p d
			if [ ${#split_points[@]} -gt 0 ]; then
				for p in "${split_points[@]}"; do
					(( p > start_coding_value )) || continue
					d=$((p - f_end)); if (( d < 0 )); then d=$(( -d )); fi
					if (( d < f_best )); then f_best=$d; f_len=$((p - start_coding_value)); fi
				done
			fi
			if [ -n "$f_len" ] && (( f_best <= length_coding_value/2 )); then length_silent[0]=$f_len; fi
		fi
	fi

	# Готовые выходы («<байты>|<путь>») копим, чтобы записать manifest одной
	# транзакцией после цикла.
	local -a produced=()
	local produced_src_sz=""
	# Имена выходов всех частей (построчно) — и при dry_run: по ним очистка D2 после
	# цикла отличает выход прошлого прогона от только что пересозданного.
	local planned_outputs="" candidate suffix owned="" j published=0
	local -a staged=() targets=() replaceable=() times=()
	if [ "$overwrite_existing" != yes ] && [ -f "$previous_manifest" ] && [ "${#num[@]}" -gt 1 ]; then
		local record matched=no complete=no
		while IFS= read -r record; do
			record=${record%$'\r'}
			case "$record" in
				source=*) if [ "${record#source=}" -ef "$full_path" ]; then matched=yes; fi ;;
				state=complete) complete=yes ;;
				output=*) local op="${record#*|}"
					[ -z "${manifest_windows_destination:-}" ] || op="${op//\\//}"
					collision_key "$op"; owned="$owned$COLLISION_KEY"$'\n' ;;
			esac
		done < "$previous_manifest"
		[ "$matched$complete" = yesyes ] || owned=""
	fi
	for ((j=0; j<${#num[@]}; j++)); do
		suffix=""
		if (( ${#num[@]} > 1 || num[0] != 0 )); then suffix=" (part.$((j+1)))"; fi
		candidate="${folder_destination}${file_path}${file_name}${suffix}.$current_format_out"
		targets+=("$candidate")
		replaceable[j]="$overwrite_existing"
		if [ -f "$candidate" ]; then
			local recorded="$candidate"
			if [ -n "${manifest_windows_destination:-}" ]; then
				recorded="$manifest_windows_destination/${candidate#"${folder_destination%/}/"}"
			fi
			collision_key "$recorded"
			if (( ${#num[@]} == 1 )) || [[ $'\n'$owned == *$'\n'"$COLLISION_KEY"$'\n'* ]]; then replaceable[j]=yes; fi
		fi
		if [ -d "$candidate" ] || is_batch_input "$candidate" || { [ -e "$candidate" ] && [ "${replaceable[j]}" != yes ]; }; then
			log_msg FAIL "$full_path: не удалось опубликовать результат, конфликт выхода $candidate. Задайте отдельную папку назначения."
			put_result fail
			return
		fi
	done
	local any_fail="no"

	local c=1
	for b in "${num[@]}"; do
		local pref=""
		if [ ${#num[@]} -gt 1 ] || [ "${num[0]}" != "0" ]; then
			pref=" (part.$c)"
		fi

		# Сброс из базы — см. _base снимки выше.
		convert_settings="$convert_settings_base"
		current_vf_chain="$vf_chain_base"
		current_af_chain="$af_chain_base"

		local current_set_length="$set_length_coding"
		# Длительность неизвестна → -t снят вместе с разбиением (см. выше).
		[ "$length_disabled" = "yes" ] && current_set_length=""
		if [ "$split_by_silence" = "yes" ] && [ "$length_coding_status" = "+" ] && [ "$length_disabled" != "yes" ]; then
			local silent_idx=$((c-1))
			# F16. "END" — последняя часть: -t не ставим вообще, иначе хвост обрезается.
			if [ "${length_silent[$silent_idx]:-}" = "END" ]; then
				current_set_length=""
			elif [ -n "${length_silent[$silent_idx]:-}" ]; then
				current_set_length="-t ${length_silent[$silent_idx]}"
			fi
		fi

		# B2. Субтитры с subtitles_style
		local subtitles_params=()
		local sub_burned="no"
		# audio_only != yes: при -vn прожиг субтитров (-vf) даёт "Video filtergraph but no
		# video output" — каждый файл падает. Субтитры имеют смысл только с видео-выходом.
		if [ "$video_subtitles_status" = "+" ] && [ "$copy_codecs" = "no" ] && [ "$audio_only" != "yes" ]; then
			local sub_found=""
			local sub_file="$sub_path"
			if [ -f "$sub_file" ]; then
				if [ "$video_subtitles_value" = "burn" ]; then
					sub_burned="yes"
					# Экранирование пути для subtitles=: backslash → forward slash (Windows-пути),
					# затем ' : — спецсимволы значения, [ ] ; — разделители graph-синтаксиса
					# фильтров, % — timecode-плейсхолдер. Порядок: слэши первыми.
					#
					# Апостроф — единственный символ, которого не спасают кавычки вокруг
					# значения: по правилам ffmpeg («Quoting and Escaping», av_get_token)
					# внутри '…' backslash копируется буквально, а первая же ' закрывает
					# строку. Разбор двухуровневый (граф фильтров → опции фильтра),
					# поэтому и экранирований нужно два:
					#   уровень опций: ' → \'
					#   уровень графа: ' → '\''
					# вместе: ' → \'\''. Проверено на ffmpeg 8.1.2 прямым прогоном:
					# и \' , и '\'' по отдельности дают «Unable to open …/its video»
					# (апостроф просто съедается), а force_style после этого
					# разбирается как продолжение имени файла — падал каждый файл
					# в папке вроде «John's videos».
					local _sq="'" _sq_esc="\\'\\''"
					local sub_escaped="${sub_file//\\//}"
					case "$OSTYPE" in msys*|cygwin*) sub_escaped=$(cygpath -am "$sub_file") ;; esac
					sub_escaped="${sub_escaped//$_sq/$_sq_esc}"
					sub_escaped="${sub_escaped//:/\\:}"
					sub_escaped="${sub_escaped//\[/\\[}"
					sub_escaped="${sub_escaped//\]/\\]}"
					sub_escaped="${sub_escaped//;/\\;}"
					sub_escaped="${sub_escaped//%/\\%}"
					# subtitles — CPU-фильтр: на GPU-кадрах (hwaccel_output_format cuda/qsv)
					# ffmpeg падает: "Impossible to convert between the formats". Скачиваем
					# кадры в системную память перед прожигом. Проверено на RTX 5060 Ti.
					if [ "$use_hw_accel" = "yes" ] && [[ "$current_vf_chain" != *hwdownload* ]]; then
						current_vf_chain="${current_vf_chain:+$current_vf_chain,}hwdownload,format=nv12"
					fi
					if [ -n "$subtitles_style" ]; then
						local style
						# Точка сохраняет хвостовые переводы строк при подстановке команды.
						style=$(printf '%s.' "$subtitles_style" | sed 's/\\/\\\\/g')
						style="${style%.}"
						style="${style//$_sq/$_sq_esc}"
						style="${style//:/\\:}"
						current_vf_chain="${current_vf_chain:+$current_vf_chain,}subtitles='${sub_escaped}':force_style='${style}'"
					else
						current_vf_chain="${current_vf_chain:+$current_vf_chain,}subtitles='${sub_escaped}'"
					fi
				fi
				if [ "$video_subtitles_value" = "meta" ]; then
					# -map 0 кладёт субтитры источника ПЕРВЫМИ, sidecar идёт за ними:
					# его номер среди выходных субтитров — их число. С s:s:0 метка
					# rus ложилась на первую встроенную дорожку, а не на добавленную.
					if [ "$track_choice" = auto ]; then convert_settings="$convert_settings -map 0"; else src_sub_streams=0; fi
					subtitles_params=(-i "$sub_file" -c:s "$sub_meta_codec" "-metadata:s:s:${src_sub_streams:-0}" "language=$sub_lang")
					convert_settings="$convert_settings -map 1"
				fi
				sub_found=1
			fi
		fi
		if [ "$sub_burned" = yes ] && [[ "$current_vf_chain" == *setpts=PTS/* ]]; then
			local pts="setpts=PTS/$pts_divisor"
			current_vf_chain="${current_vf_chain/"$pts,"/},$pts"
		fi

		# Финализация фильтров
		if [ -n "$current_vf_chain" ]; then vf_args=(-vf "$current_vf_chain"); else vf_args=(); fi
		if [ -n "$current_af_chain" ]; then af_args=(-af "$current_af_chain"); else af_args=(); fi
		# copy_codecs несовместим с фильтрами
		if [ "$copy_codecs" = "yes" ]; then vf_args=(); af_args=(); fi

		local out_file="${targets[c-1]}"
		planned_outputs="$planned_outputs$out_file"$'\n'

		# -ss обычно ДО -i: fast seek по контейнеру (мгновенно), не декодируя от 0.
		# F5-исключение: при прожиге субтитров (sub_burned) с ненулевым стартом input-side
		# -ss обнуляет PTS кадров, а фильтр subtitles выбирает события по PTS → титры
		# съезжают/пропадают. Тогда -ss ставим на ВЫХОД (после -i): subtitles видит
		# исходные PTS, лишние кадры отбрасываются после прожига (медленнее, но верно).
		local in_seek="" out_seek=""
		if [ "$b" -gt 0 ] 2>/dev/null; then
			if [ "$sub_burned" = "yes" ]; then out_seek="-ss $b"; else in_seek="-ss $b"; fi
		fi
		# F11. Прогресс — против эффективной длины сегмента, а не полной длительности:
		# с -t L (или split-частями) out_time доходит лишь до L; иначе бар ползёт до крох %.
		local output_length="$current_set_length" progress_speed=1
		if [ -n "${speed_float:-}" ] && [ "$copy_codecs" != "yes" ]; then
			progress_speed="$speed_float"
			if [ -n "$output_length" ]; then
				output_length="-t $(awk -v t="${output_length#-t }" -v speed="$speed_float" 'BEGIN {printf "%.9f", t/speed}')"
			fi
			if [ -n "$out_seek" ]; then
				out_seek="-ss $(awk -v t="$b" -v speed="$speed_float" 'BEGIN {printf "%.9f", t/speed}')"
			fi
		fi
		local progress_dur="$file_duration"
		if [[ "$current_set_length" == "-t "* ]]; then
			progress_dur="${current_set_length#-t }"
		elif [ "$b" -gt 0 ] 2>/dev/null; then
			progress_dur=$((file_duration - b))
		fi
		[ "${progress_dur:-0}" -gt 0 ] 2>/dev/null || progress_dur="$file_duration"
		progress_duration_us "$progress_dur" "$progress_speed"
		local progress_dur_us="$PROGRESS_DURATION_US"

		# Удалённый бэкенд подменяет РОВНО этот участок: сборку argv и запуск
		# ffmpeg. Всё до (manifest, коллизии, имена частей) и всё после
		# (валидация, mv, сводка, manifest_write) остаётся общим — именно
		# поэтому один config.ini даёт один результат на обоих путях.
		#
		# part_remote — решение ДЛЯ ЭТОЙ ЧАСТИ, а не для прогона: при
		# [remote] on_failure = local неудача службы переводит часть на
		# локальный ffmpeg, и она обязана провалиться в тот же самый код, что
		# и обычный локальный путь. Дубль локальной ветки означал бы два
		# разных «кодирования» из одного config.ini — ровно то, что
		# publish_result держит в одном экземпляре.
		local part_remote="$file_remote"
		local part_done="no"
		if [ "$part_remote" = "yes" ]; then
			local r_len=0
			[[ "$current_set_length" == "-t "* ]] && r_len="${current_set_length#-t }"
			local r_op r_params r_out
			# Третий аргумент — «sidecar найден»: без него поле subtitles уезжало
			# службе и при отсутствующем файле титров.
			r_out="$(remote_op_for_config "${b:-0}" "$r_len" "${sub_found:-0}")" || {
				log_msg "FAIL" "${full_path##*/}: кодек $set_video_codec служба не поддерживает"
				any_fail="yes"
				put_result "fail"
				((c+=1)); continue
			}
			# Первая и последняя строки — раскрытием параметров (как head -1 / tail -1).
			r_op="${r_out%%$'\n'*}"
			r_params="${r_out##*$'\n'}"

			# Задача прошлой попытки: после падения клиента на ожидании или
			# скачивании продолжаем её, а не отправляем гигабайты заново. Ключ в
			# sidecar'е несёт номер части и подпись настроек, поэтому чужой отрезок
			# и результат от прежнего config.ini сюда попасть не могут. Годность
			# задачи проверяется одним запросом: мёртвая (404, failed, cancelled)
			# отбрасывается, и путь идёт обычной дорогой через загрузку.
			local r_job_saved=""
			if [ "$part_remote" = "yes" ] && [ "$dry_run" != "yes" ]; then
				REMOTE_UPLOAD_SIDECAR="${manifest}.upload"
				r_job_saved="$(remote_upload_sidecar_read_job "$full_path" "$c" "$file_sig")"
				REMOTE_UPLOAD_SIDECAR=""
				if [ -n "$r_job_saved" ] && ! remote_job_usable "$r_job_saved"; then
					r_job_saved=""
				fi
				[ -n "$r_job_saved" ] && \
					log_msg "INFO" "Продолжаем прежнюю задачу службы: ${full_path##*/}${pref} — исходник заново не отправляется"
			fi

			# Загрузка одна на файл, задач — по одной на часть. Второй раз те же
			# гигабайты не отправляются.
			#
			# remote_upload и remote_submit возвращают результат ПЕРЕМЕННОЙ
			# (REMOTE_UPLOAD_ID / REMOTE_JOB_ID), а не через stdout. Вызов через
			# `$( )` складывал в переменную прогресс-бар и строки лога вместе с
			# идентификатором — служба обязана была отвечать 400 на каждом файле.
			# dry_run НЕ загружает: «только показать команды» не имеет права стоить
			# часов трафика и гигабайт в хранилище службы (задача при этом не
			# создаётся и место не освобождает). Тело запроса печатается ниже.
			if [ "$part_remote" = "yes" ] && [ "$dry_run" = "yes" ]; then
				remote_upload_id="<pending>"
			elif [ "$part_remote" = "yes" ] && [ -n "$r_job_saved" ]; then
				: # исходник уже у службы, и задача по нему жива — загрузка не нужна
			elif [ "$part_remote" = "yes" ] && [ -z "${remote_upload_id:-}" ]; then
				log_msg "INFO" "Отправка на сервер: ${full_path##*/}"
				# Sidecar рядом с manifest'ом: повторный запуск после обрыва
				# доходит до GET /uploads/<id> с настоящим смещением вместо того,
				# чтобы просить новую загрузку и лить гигабайты заново.
				REMOTE_UPLOAD_SIDECAR="${manifest}.upload"
				if remote_upload "$full_path"; then
					remote_upload_id="$REMOTE_UPLOAD_ID"
					printf "\n"
					# Длительность из ответа службы — запасной источник для тонкого
					# клиента без локального ffmpeg (см. remote_active ниже).
					if [ "${file_duration:-0}" -le 0 ] 2>/dev/null && \
					   [ -n "${REMOTE_UPLOAD_DURATION:-}" ]; then
						file_duration="${REMOTE_UPLOAD_DURATION%%.*}"
					fi
				else
					printf "\n"
					if remote_fallback_allowed "$full_path" "загрузка не удалась"; then
						part_remote="no"
					else
						log_msg "FAIL" "${full_path##*/}: загрузка не удалась"
						any_fail="yes"
						put_result "fail"
						REMOTE_UPLOAD_SIDECAR=""
						((c+=1)); continue
					fi
				fi
				REMOTE_UPLOAD_SIDECAR=""
			fi

			# Файл субтитров приходит той же дорогой, что видео: путей в параметрах
			# служба не принимает по построению. Это ОТДЕЛЬНЫЙ шаг, а не хвост ветки
			# загрузки видео выше: у тонкого клиента с [split] length видео грузится
			# ещё до цикла (ради длительности), ветка выше не исполняется ни для одной
			# части, и задача уходила без subtitle_upload_id — burn/meta приезжали без
			# субтитров со статусом OK. Тот же исход давала и часть, идущая следом за
			# откатом на локальный ffmpeg из-за сбоя загрузки титров.
			# Провал загрузки титров — ПРОВАЛ части, а не тихое «без титров».
			if [ "$part_remote" = "yes" ] && [ "$dry_run" != "yes" ] && [ -z "$r_job_saved" ] && \
			   [ "${sub_found:-}" = "1" ] && [ -n "${sub_file:-}" ] && [ -z "${remote_sub_id:-}" ]; then
				if remote_upload "$sub_file"; then
					remote_sub_id="$REMOTE_UPLOAD_ID"
				else
					printf "\n"
					if remote_fallback_allowed "$full_path" "загрузка файла субтитров не удалась"; then
						part_remote="no"
					else
						log_msg "FAIL" "${full_path##*/}: загрузка файла субтитров не удалась"
						any_fail="yes"
						put_result "fail"
						((c+=1)); continue
					fi
				fi
			fi
		fi

		if [ "$part_remote" = "yes" ] && [ "$dry_run" = "yes" ]; then
			remote_dry_run "$remote_upload_id" "$r_op" "$r_params" "${remote_sub_id:-}"
			part_done="yes"
		elif [ "$part_remote" = "yes" ]; then
			local r_job=""
			# job_id живёт в sidecar рядом с upload_id: после падения клиента на фазе
			# ожидания или скачивания следующий запуск идёт сразу в GET /jobs/{id},
			# вместо повторной отправки гигабайт. Дедупликация службы спасает саму
			# задачу, но не трафик и не время.
			REMOTE_UPLOAD_SIDECAR="${manifest}.upload"
			if [ -n "$r_job_saved" ]; then
				r_job="$r_job_saved"
			elif remote_submit "$remote_upload_id" "$r_op" "$r_params" "${remote_sub_id:-}"; then
				r_job="$REMOTE_JOB_ID"
				remote_upload_sidecar_write_job "$full_path" "$c" "$file_sig" "$r_job" "${remote_upload_id:-}"
			fi
			REMOTE_UPLOAD_SIDECAR=""
			if [ -n "$r_job" ]; then
				local out_tmp; out_tmp="$(partial_path "$out_file")"
				rm -f "$out_tmp"
				_current_out_tmp="$out_tmp"
				now_s; local encode_start=$NOW_S
				if remote_wait "$r_job" "$full_path" && remote_fetch "$r_job" "$out_tmp" "$full_path"; then
					publish_result "$full_path" "$out_tmp" "$out_file" "$encode_start" "yes"
					part_done="yes"
				else
					rm -f "$out_tmp"
				fi
				_current_out_tmp=""
			fi
			# Не получилось — либо откат на локальный ffmpeg (шумный, по ключу),
			# либо fail. Молчаливого отката здесь нет ни в одной ветке.
			if [ "$part_done" = "no" ]; then
				if remote_fallback_allowed "$full_path" "удалённое кодирование не удалось"; then
					part_remote="no"
				else
					log_msg "FAIL" "${full_path##*/}"
					any_fail="yes"
					put_result "fail"
					((c+=1)); continue
				fi
			fi
		fi

		if [ "$part_done" = "yes" ]; then
			:
		# D7. Dry-run
		elif [ "$dry_run" = "yes" ]; then
			echo "[DRY-RUN] $ffmpeg -nostdin -hide_banner -xerror -strict -2 $hw_decode_args $in_seek -i \"$full_path\" ${subtitles_params[*]} $convert_settings $thread_args ${vf_args[*]} ${af_args[*]} $output_length $out_seek \"$out_file\""
		else
			if [ "${#subtitles_params[@]}" -gt 0 ] && { [ "$b" -gt 0 ] || [ -n "$current_set_length" ] || [ -n "${speed_float:-}" ]; }; then
				local clipped_sub
				new_run_file subtitle "" ".${sub_file##*.}"; clipped_sub="$NEW_FILE"
				if [ -z "$clipped_sub" ] || ! window_subtitles "$sub_file" "$clipped_sub" "$b" "${current_set_length#-t }" "${speed_float:-1}"; then
					log_msg "FAIL" "Не удалось обрезать субтитры: $sub_file"
					put_result "fail"; any_fail=yes
					break
				fi
				_register_tmp "$clipped_sub"
				if [ ! -s "$clipped_sub" ]; then
					subtitles_params=()
					convert_settings="${convert_settings% -map 1}"
				else
					local demux=srt
							case "$sub_file" in *.[vV][tT][tT]) demux=webvtt ;; esac
							subtitles_params=(-f "$demux" -i "$clipped_sub" "${subtitles_params[@]:2}")
				fi
			fi
			log_msg "INFO" "Кодирование: ${full_path##*/} -> ${out_file##*/}"
			now_s; local encode_start=$NOW_S

			# J1. Запуск ffmpeg в фоне с прогресс-файлом
			local progress_file err_file
			new_run_file progress ""; progress_file="$NEW_FILE"
			[ -n "$progress_file" ] || progress_file=$(mktemp "${TMPDIR:-/tmp}/ffconv.XXXXXXXX")
			new_run_file err ""; err_file="$NEW_FILE"
			[ -n "$err_file" ] || err_file=$(mktemp "${TMPDIR:-/tmp}/ffconv.XXXXXXXX")
			_register_tmp "$progress_file"; _register_tmp "$err_file"

			# Пишем в соседний temp и переименовываем только после rc=0. Прямая запись в
			# out_file означала, что прерванный прогон (Ctrl-C, падение, нехватка места)
			# оставлял обрезанный файл под финальным именем — следующий запуск принимал
			# его за готовый результат и пропускал. Переименование в пределах каталога
			# атомарно, поэтому имя цели появляется только у полностью записанного файла.
			local out_tmp
			out_tmp="$(partial_path "$out_file")"
			# Регистрируем temp для trap'а: при INT/TERM он удаляет недобитый файл,
			# иначе .ffconv-partial-* остаётся в destination после прерванного прогона.
			_current_out_tmp="$out_tmp"

			"$ffmpeg" -nostdin -hide_banner -xerror -strict -2 $hw_decode_args \
				$in_seek -i "$full_path" "${subtitles_params[@]}" \
				$convert_settings $thread_args "${vf_args[@]}" "${af_args[@]}" \
				$output_length $out_seek -abort_on empty_output \
				-progress "$progress_file" -nostats \
				"$out_tmp" -y 2>"$err_file" &
			local ffmpeg_pid=$!
			_current_ffmpeg_pid=$ffmpeg_pid

			# Показываем прогресс-бар пока ffmpeg работает. Интервал опроса растёт от
			# 0.05 до 0.4 с: короткий файл не ждёт полных 0.4 с ради первой проверки.
			local poll_s=0.05
			while kill -0 $ffmpeg_pid 2>/dev/null; do
				sleep "$poll_s"
				case "$poll_s" in 0.05) poll_s=0.1 ;; 0.1) poll_s=0.2 ;; *) poll_s=0.4 ;; esac
				if [ "$progress_dur_us" -gt 0 ] 2>/dev/null; then
					# Последняя строка out_time= в файле прогресса. Блок ffmpeg — около
					# дюжины строк, поэтому хватает хвоста; целиком файл не читаем: на
					# часовом кодировании в нём десятки тысяч строк.
					local out_time_str="" _pl _ptail
					_ptail=$(tail -n 40 "$progress_file" 2>/dev/null)
					while IFS= read -r _pl; do
						case "$_pl" in out_time=*) out_time_str="${_pl#out_time=}"; out_time_str="${out_time_str%%=*}" ;; esac
					done <<< "$_ptail"
					if progress_time_us "$out_time_str" && [ "$PROGRESS_US" -gt 0 ]; then
						local pct=$((PROGRESS_US * 100 / progress_dur_us))
						[ $pct -gt 100 ] && pct=100
						show_progress_bar $pct "$full_path"
					fi
				fi
			done
			wait $ffmpeg_pid
			local exit_code=$?
			if grep -Ei 'partial file|Impossible to open|Error during demuxing|corrupt input packet|Packet corrupt|Error demuxing' "$err_file" >&2; then exit_code=1; fi
			_current_ffmpeg_pid=""
			_current_out_tmp=""
			printf "\n"

			now_s; local encode_end=$NOW_S
			local elapsed=$((encode_end - encode_start))
			local elapsed_min=$((elapsed / 60))
			local elapsed_sec=$((elapsed % 60))

			# E2. Обработка ошибок
			if [ $exit_code -ne 0 ]; then
				log_msg "FAIL" "${full_path##*/} (exit code $exit_code, ${elapsed_min}m ${elapsed_sec}s)"
				# Показать последние строки ошибки
				if [ -s "$err_file" ]; then
					tail -3 "$err_file" | while IFS= read -r errline; do
						echo "  $errline"
					done
				fi
				rm -f "$out_tmp"
				any_fail="yes"
				put_result "fail"
			# Публикация — общая с удалённым путём (см. publish_result выше).
			else
				publish_result "$full_path" "$out_tmp" "$out_file" "$encode_start"
			fi
			# Оба временных файла — одним rm: каждый процесс здесь на счету.
			rm -f "$progress_file" "$err_file"
		fi
		((c+=1))
	done

	# Manifest пишем только когда удались ВСЕ части. Именно его отсутствие заставит
	# следующий запуск доделать файл, вместо того чтобы принять уцелевшую (part.1) за
	# готовый результат. Частичный успех manifest'а не получает намеренно.
	if [ "$dry_run" = "yes" ]; then
		if [ "$any_fail" = "no" ]; then
			purge_manifest_outputs "$old_outputs" "$output_dir" "$full_path" "$current_format_out" "$planned_outputs"
		fi
	elif [ "$any_fail" != no ] || [ "${#staged[@]}" -ne "${#targets[@]}" ]; then
		rollback_parts
		return
	else
		produced_src_sz=$(file_size "$full_path")
		local committing=yes
		if ! commit_parts; then
			committing=no
			rollback_parts
			log_msg FAIL "Не удалось записать manifest или опубликовать результат (rename): $manifest"
			put_result fail
			return
		fi
		committing=no
		for ((j=0; j<${#staged[@]}; j++)); do
			rm -f -- "${staged[j]}.bak"
			log_msg OK "${full_path##*/} -> ${targets[j]##*/} (${times[j]})"
			put_result "ok:${produced[j]%%|*}:$produced_src_sz"
			produced_src_sz=0
		done
		# D2/S11. Хвост прошлого прогона — только теперь, когда все части нового на
		# месте: при провале любой части старые выходы не трогаются вовсе.
		purge_manifest_outputs "$old_outputs" "$output_dir" "$full_path" "$current_format_out" "$planned_outputs"
		if [ -f "$legacy_manifest" ]; then rm -f -- "$legacy_manifest"; fi
		# Файл доделан — возобновлять нечего, и sidecar (upload_id, подпись, задачи
		# частей) не имеет права переживать успешный прогон: иначе следующий заход
		# по тому же файлу нашёл бы в нём идентификаторы задач, которые уже
		# опубликованы. Удаляет его вызывающий, потому что remote_upload теперь
		# оставляет файл жить до этой точки.
		if [ "${remote_active:-no}" = "yes" ]; then
			REMOTE_UPLOAD_SIDECAR="${manifest}.upload"
			remote_upload_sidecar_clear
			REMOTE_UPLOAD_SIDECAR=""
		fi
	fi
}

# `sort -z` — GNU-расширение, в штатном macOS/BSD sort его нет, а macOS заявлена
# в поддержке. Проверяем поддержку один раз. Fallback сортирует по \n: имена с
# переводом строки в нём не поддерживаются, и об этом честнее предупредить, чем
# молча выдать другой порядок склейки.
# Проба — при первом вызове, а не на загрузке: sort_null нужен только merge, а
# проба стоила процессов каждому прогону.
# F10. Порядок склейки — по коду символа (LC_ALL=C) в ОБЕИХ ветках: в локали
# пользователя `sort -z` ставил a1 раньше B2, и порядок зависел от машины. Тот же
# порядок дают Get-InputPathOrder в .ps1 и оба однострочника .cmd (там '\' → '/').
sort_null() {
	if [ -z "${_sort_z_ok:-}" ]; then
		if printf 'a\0' | sort -z >/dev/null 2>&1; then _sort_z_ok="yes"; else _sort_z_ok="no"; fi
	fi
	if [ "$_sort_z_ok" = "yes" ]; then
		LC_ALL=C sort -z
	else
		[ -n "${_sort_z_warned:-}" ] || log_msg "WARN" "sort без -z (не GNU): порядок объединения не гарантирован для имён с переводом строки"
		_sort_z_warned=1
		tr '\0' '\n' | LC_ALL=C sort | tr '\n' '\0'
	fi
}

# --- Распознавание речи: отдельный режим вместо конвертации ---
# Ни один режим конвертера, ни [remote] здесь не участвуют: файлы не
# перекодируются. Всё, что делает невозможным весь прогон, выясняет
# asr_preflight — ДО первого файла.
asr_active="no"
if [ "${asr_enabled:-no}" = "yes" ]; then
	if ! type asr_preflight >/dev/null 2>&1; then
		echo "[ОШИБКА] [asr] enabled = yes, но рядом со скриптом нет asr_client.sh." >&2
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	if [ "$parallel_count" -gt 1 ] 2>/dev/null; then
		echo "[ПРЕДУПРЕЖДЕНИЕ] parallel_files в режиме распознавания игнорируется: у сервера один рабочий поток, файлы идут по одному."
		parallel_count=1
	fi
	if [ "$remote_enabled" = "yes" ]; then
		log_msg "INFO" "[remote] в режиме распознавания не используется: конвертации нет"
		remote_enabled="no"
	fi
	if ! asr_preflight; then
		rm -rf "$results_dir"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	asr_active="yes"
fi

# F-modes. Спецрежимы (merge/extract/frame/copy/audio) взаимоисключающи по построению:
# при нескольких включённых часть опций молча игнорируется. Определяем ЭФФЕКТИВНЫЙ режим
# по документированному приоритету и ЯВНО предупреждаем о проигнорированных, а не молчим.
# Приоритет исполнения: merge > extract > frame > copy > audio > (обычный transcode).
_active_modes=""
[ "$merge_files" = "yes" ]        && _active_modes="${_active_modes} merge"
[ "$extract_audio_copy" = "yes" ] && _active_modes="${_active_modes} extract"
[ "$create_frame" = "yes" ]       && _active_modes="${_active_modes} frame"
[ "$copy_codecs" = "yes" ]        && _active_modes="${_active_modes} copy"
[ "$audio_only" = "yes" ]         && _active_modes="${_active_modes} audio"
_active_modes="${_active_modes# }"
_n_modes=0
for _m in $_active_modes; do _n_modes=$((_n_modes + 1)); done
if [ "$_n_modes" -gt 1 ] && [ "$asr_active" != "yes" ]; then
	_mode_winner="${_active_modes%% *}"
	# Здесь и в F-collision-map подстановка обязана быть в скобках: следом идёт «»», и в
	# локали, где старший байт считается буквой (macOS + bash 3.2), он утягивается в имя
	# переменной — та становится неопределённой, и значение из сообщения пропадает.
	log_msg "WARN" "Включено несколько взаимоисключающих режимов ($_active_modes). Активен «${_mode_winner}» (приоритет merge>extract>frame>copy>audio), остальные проигнорированы."
fi

# F-collision-map. Два РАЗНЫХ входа могут претендовать на ОДИН выход: при
# save_old_extension=no имена movie.avi и movie.mp4 оба дают movie.mp4. Раньше это
# обнаруживалось только по факту — второй файл молча затирал результат первого, и
# пользователь терял данные, не увидев ни одного сообщения. Считаем карту выходов ДО
# кодирования и помечаем всю конфликтующую группу как FAIL (тот же контракт, что и у
# F12 «выход == вход»: файл не обрабатывается, ошибка видна в сводке).
#
# Назначение определяем отдельно для обычных выходов, аудио и кадров.
collisions_file=""
extract_sources=()
if [ "$extract_audio_copy" = "yes" ] && [ "$merge_files" != "yes" ]; then
	while IFS= read -r -d '' _extract_source; do
		if [ "$dest_inside_source" = "yes" ]; then
			canon_path "$_extract_source"
			collision_key "$CANON_PATH"; case "$COLLISION_KEY" in "${canon_destination%/}"/*) continue ;; esac
		fi
		extract_sources+=("$_extract_source")
	done < <(find_inputs)
fi
# У распознавания своя проверка коллизий (ASR_CLAIMED в asr_client.sh): выход — .txt.
batch_inputs=()
if [ "$merge_files" != yes ] && [ "$asr_active" != yes ]; then
	# Оба файла — в своём каталоге прогона (results_dir), а не через mktemp: тот
	# стоил процессов каждому запуску, а каталог и так удаляется в конце.
	new_run_file map ""; _cmap="$NEW_FILE"
	new_run_file col ""; collisions_file="$NEW_FILE"
	_register_tmp "$_cmap"
	_cmap_n=0
	while IFS= read -r -d '' _pf_path; do
		# dest строго внутри source — собственные выходы в карту не берём (их и так пропустят).
		if [ "$dest_inside_source" = "yes" ]; then
			canon_path "$_pf_path"
			collision_key "$CANON_PATH"; case "$COLLISION_KEY" in "${canon_destination%/}"/*) continue ;; esac
		fi
		# Формула обязана совпадать с encode_file, иначе карта врёт.
		batch_inputs+=("$_pf_path")
		path_dir "$_pf_path"
		_pf_dir="$PATH_DIR/"
		_pf_dir="${_pf_dir:$_src_prefix_len}"
		_pf_name="${_pf_path##*/}"
		_pf_name="${_pf_name%.*}"
		[ "$save_old_extension" = "yes" ] && _pf_name="${_pf_path##*/}"
		_pf_fmt="$format_files_out"
		[ "$copy_codecs" = "yes" ] && _pf_fmt="${_pf_path##*.}"
		_map_pref="$part_suffix_known"
		if [ "$extract_audio_copy" = "yes" ]; then
			audio_copy_extension "$_pf_path"
			_pf_fmt="$AUDIO_COPY_EXT"
			_map_pref=""
		fi
		if [ "$create_frame" = yes ] && [ "$extract_audio_copy" != yes ]; then
			[ "$contact_sheet" = 0 ] || _pf_name="${_pf_name}_sheet.png"
			canon_path "${folder_destination}${_pf_dir}${_pf_name}"
		else
			canon_path "${folder_destination}${_pf_dir}${_pf_name}${_map_pref}.${_pf_fmt}"
		fi
		_pf_out="$CANON_PATH"
		# TAB-разделитель: в путях он практически не встречается, а перевод строки
		# ломал бы группировку — такие имена отсеиваем явно.
		case "$_pf_out$_pf_path" in
			*$'\t'*) log_msg "WARN" "Табуляция в имени — файл исключён из карты коллизий: $_pf_path"; continue ;;
		esac
		# Три колонки: нормализованный ключ (по нему группируем), выход В ИСХОДНОМ
		# регистре (его показываем человеку) и сам вход.
		collision_key "$_pf_out"
		printf '%s\t%s\t%s\n' "$COLLISION_KEY" "$_pf_out" "$_pf_path" >> "$_cmap"
		_cmap_n=$((_cmap_n + 1))
	done < <(find_inputs)

	# Ключи, встретившиеся больше одного раза, — и есть коллизии. С одним входом
	# коллизий не бывает, и sort | awk на нём — два лишних процесса.
	if [ "$_cmap_n" -gt 1 ]; then
		_pf_split=0
		[ "$length_coding_status" = "+" ] && [ "$start_coding_status" != "+" ] && _pf_split=1
		# Длительность ещё неизвестна: movie может дать movie (part.N),
		# а короткий вход с таким именем — выход без дополнительного суффикса.
		# Снимаем ровно один суффикс и ищем существующую базу; сами по себе
		# movie (part.1) и movie (part.2) друг другу не мешают.
		LC_ALL=C sort "$_cmap" | LC_ALL=C awk -F'\t' -v split_parts="$_pf_split" '
			{c[$1]++}
			END {
				for (k in c) {
					if (c[k] > 1) conflict[k] = 1
					if (!split_parts) continue
					stem = k; sub(/\.[^.\/]*$/, "", stem)
					ext = substr(k, length(stem) + 1)
					if (stem !~ / \(part\.([1-9][0-9]{0,2}|1000)\)$/) continue
					sub(/ \(part\.([1-9][0-9]{0,2}|1000)\)$/, "", stem)
					parent = stem ext
					if (parent in c) {conflict[parent] = 1; conflict[k] = 1}
				}
				for (k in conflict) print k
			}' > "$collisions_file"
	fi
	if [ -s "$collisions_file" ]; then
		while IFS= read -r _col_key; do
			_col_ins=$(LC_ALL=C awk -F'\t' -v k="$_col_key" '$1 == k {print "    " $3}' "$_cmap")
			_col_out=$(LC_ALL=C awk -F'\t' -v k="$_col_key" '$1 == k {print $2; exit}' "$_cmap")
			log_msg "FAIL" "Конфликт выходов: «${_col_out}» пересекается с выходами другого входа (включая имена частей) — все пропущены (включите save_old_extension=yes либо разнесите файлы):"
			printf '%s\n' "$_col_ins"
		done < "$collisions_file"
	fi
fi

# --- Удалённый бэкенд: включён ли он для ЭТОГО прогона ---
# Уезжает только то, где выигрывает карта. remux, concat, frames, audio и
# extract_audio служба умеет, но карта в них не участвует: там ffmpeg либо
# переливает байты, либо считает на процессоре — гнать по сети гигабайты ради
# `-c copy` заведомо хуже локального прогона. Молчать об этом нельзя: режим,
# который тихо не уехал, неотличим от сломанного удалённого пути.
remote_active="no"
if [ "$remote_enabled" = "yes" ]; then
	if ! type remote_preflight >/dev/null 2>&1; then
		echo "[ОШИБКА] [remote] enabled = yes, но рядом со скриптом нет remote_client.sh." >&2
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	if [ "$merge_files" = "yes" ] || [ "$extract_audio_copy" = "yes" ] || \
	   [ "$create_frame" = "yes" ] || [ "$copy_codecs" = "yes" ] || \
	   [ "$audio_only" = "yes" ]; then
		log_msg "INFO" "Удалённый бэкенд не используется в этом режиме (карта в нём не участвует) — считаем локально"
	elif [ "$parallel_count" -gt 1 ] 2>/dev/null; then
		echo "[ПРЕДУПРЕЖДЕНИЕ] parallel_files на удалённом пути игнорируется: параллельность задаёт очередь службы."
		parallel_count=1
		remote_active="yes"
	else
		remote_active="yes"
	fi
	if [ "$remote_active" = "yes" ]; then
		# Всё, что делает невозможным весь прогон, выясняем ДО первого файла.
			if ! remote_preflight; then
				echo "[ОШИБКА] Проверка службы не прошла. Локальная обработка не началась."
			pause_prompt "Нажмите [Enter], чтобы выйти..."
			exit 1
		fi
		if [ "$hw_accel_status" = "+" ] && [ "$hw_accel_value" = "intel" ]; then
			echo "[ПРЕДУПРЕЖДЕНИЕ] hw_accel = intel: Intel-карты на сервере нет, служба посчитает на процессоре."
		fi
		if [ "${remote_on_failure:-abort}" = "local" ] && [ "$ffmpeg_available" != "yes" ]; then
			echo "[ПРЕДУПРЕЖДЕНИЕ] on_failure = local, но локального ffmpeg нет: откатываться будет некуда."
		fi
		# Границы «тонкого клиента». Разбиение по тишине читает границы у
		# ЛОКАЛЬНОГО ffmpeg (silencedetect); брать их у службы отклонено спекой
		# (раздел 3.1) как второй источник правды. Без ffmpeg честнее отказать
		# явно, чем молча разбить файл не там.
		if [ "$ffmpeg_available" != "yes" ] && [ "$split_by_silence" = "yes" ]; then
			echo "[ОШИБКА] split_by_silence = yes требует локального ffmpeg (silencedetect), а он не найден." >&2
			pause_prompt "Нажмите [Enter], чтобы выйти..."
			exit 1
		fi
		log_msg "INFO" "Удалённый бэкенд включён: кодирование уходит на службу конвертации"
	fi
	# Режим оказался локальным (merge/copy/frames/audio), а ffmpeg нет — дальше
	# идти некуда, и сказать об этом надо здесь, а не падать на первом файле.
	if [ "$remote_active" != "yes" ] && [ "$ffmpeg_available" != "yes" ]; then
		echo -e "\n[ОШИБКА] ffmpeg не найден ($ffmpeg), а этот режим считается локально.\n" >&2
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
fi

# --- Боевая самопроверка удалённого пути ---
# Отдельный режим, а не часть прогона: он ничего не конвертирует и обязан
# завершиться до того, как будет тронут хоть один файл пользователя.
if [ "${FFCONV_REMOTE_SELFTEST:-}" = "1" ]; then
	if [ "$remote_enabled" != "yes" ]; then
		echo "[ОШИБКА] --remote-selftest требует [remote] enabled = yes в config.ini." >&2
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	if ! type remote_selftest >/dev/null 2>&1; then
		echo "[ОШИБКА] Рядом со скриптом нет remote_client.sh — самопроверка невозможна." >&2
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	remote_selftest; _st_rc=$?
	rm -rf "$results_dir"
	pause_prompt "Нажмите [Enter], чтобы выйти..."
	exit "$_st_rc"
fi

# --- Основная логика ---
if [ "$asr_active" = "yes" ]; then
	asr_run
elif [ "$merge_files" = "yes" ]; then
	# fname сбрасывается явно: переменная не локальна (merge — top-level, не функция),
	# при повторном source старое значение иначе осталось бы.
	fname=""
	while IFS= read -r -d '' full_path; do
		# F-collision: не берём собственные выходы (dest строго внутри source) как имя цели.
		if [ "$dest_inside_source" = "yes" ]; then
			canon_path "$full_path"
			collision_key "$CANON_PATH"; case "$COLLISION_KEY" in "${canon_destination%/}"/*) continue ;; esac
		fi
		_any_input="yes"
		if [ -z "$fname" ]; then fname=${full_path##*/}; break; fi
	done < <(find_inputs | sort_null)
	if [ -z "$fname" ]; then
		log_msg "WARN" "Нет файлов для объединения в $folder_sources"
		echo "skip" > "$results_dir/r_merge"
	elif [ "$overwrite_existing" != "yes" ] && [ -f "${folder_destination}/${fname}" ]; then
		# Цель существует, а перезапись выключена — это ПРОПУСК, и он обязан быть
		# назван. Раньше ветка отсутствовала вовсе: сводка показывала 0/0/0, rc=0,
		# GUI писал «Готово», и пользователь не имел ни одного способа понять,
		# почему объединения не произошло.
		log_msg "SKIP" "Объединение пропущено: «${folder_destination}/${fname}» уже существует (overwrite_existing = no)"
		echo "skip" > "$results_dir/r_merge"
	else
		# F-merge-inplace. Цель объединения = ${folder_destination}/${fname}. Если она
		# канонически совпадает с одним из входов (dest == source, in-place), мерж затёр бы
		# этот источник СОБОЙ ЖЕ: оригинал теряется, а следующий прогон снова возьмёт
		# объединённый файл во вход и задублирует содержимое. Такой мерж невозможен без
		# потери данных — отклоняем его так же явно, как F12 «выход == вход».
	canon_path "${folder_destination}/${fname}"; collision_key "$CANON_PATH"; canon_merge_target="$COLLISION_KEY"
		merge_target_collision="no"
		concat_list=$(mktemp "${TMPDIR:-/tmp}/ffconv.XXXXXXXX")
		_register_tmp "$concat_list"
		# -printf — GNU-расширение (нет на macOS/BSD). Портативно: -print0 + read.
		# Имена с ' экранируем для concat-формата ffmpeg: ' -> '\''
		while IFS= read -r -d '' mf; do
			# F-collision: собственные выходы (dest строго внутри source) в concat не включаем.
			canon_path "$mf"
			if [ "$dest_inside_source" = "yes" ]; then
				collision_key "$CANON_PATH"; case "$COLLISION_KEY" in "${canon_destination%/}"/*) continue ;; esac
			fi
			collision_key "$CANON_PATH"
			if [ "$COLLISION_KEY" = "$canon_merge_target" ] || [ "$mf" -ef "$folder_destination/$fname" ]; then merge_target_collision=yes; fi
				case "$OSTYPE" in msys*|cygwin*) mf=$(cygpath -am "$mf") ;; esac
				printf "file '%s'\n" "${mf//\'/\'\\\'\'}" >> "$concat_list"
		done < <(find_inputs | sort_null)
		if [ "$merge_target_collision" = "yes" ]; then
			log_msg "FAIL" "Объединение отклонено: результат «${folder_destination}/${fname}» совпадает с одним из входов (in-place merge затёр бы источник). Задайте другой destination."
			echo "fail" > "$results_dir/r_merge"
			rm -f "$concat_list"
			concat_list=""
		fi
		if [ -n "$concat_list" ]; then
		# Мержим в соседний temp, а не сразу поверх цели. Прежний вызов шёл без -y на
		# существующий файл: ffmpeg спрашивал «File exists. Overwrite? [y/N]» и висел,
		# ожидая stdin, которого в batch/GUI нет. А упавший мерж оставлял partial под
		# именем цели, и следующий запуск принимал его за готовый результат.
		merge_tmp="$(partial_path "${folder_destination}/${fname}")"
			_register_tmp "$merge_tmp"; _register_tmp "$concat_list.err"
		_register_tmp "$merge_tmp"
		if [ "$dry_run" = "yes" ]; then
			echo "[DRY-RUN] $ffmpeg -hide_banner -nostdin -loglevel error -strict -2 -f concat -safe 0 -i \"$concat_list\" -c copy -map 0 -y \"$merge_tmp\""
			rm -f "$concat_list"
		else
			log_msg "INFO" "Объединение файлов -> ${folder_destination}/${fname}"
			rm -f "$merge_tmp"
			run_ffmpeg_cancellable -hide_banner -nostdin -loglevel error -strict -2 -f concat -safe 0 -i "$concat_list" -c copy -map 0 -y "$merge_tmp" 2>"$concat_list.err"
				merge_rc=$?
				cat "$concat_list.err" >&2
				if grep -Eiq 'partial file|Impossible to open|Error during demuxing|corrupt input packet|Packet corrupt|Error demuxing' "$concat_list.err"; then merge_rc=1; fi
				rm -f -- "$concat_list.err"
			# rc=0 сам по себе не гарантирует читаемый контейнер — валидируем тем же
			# `-f null -`, что и обычные выходные файлы, и только потом подменяем цель.
			# F-rename. Результат mv проверяем: цель может быть заблокирована/недоступна.
			# Молчаливый провал rename выдал бы отсутствующий результат за успех.
			if [ "$merge_rc" -eq 0 ] && [ -s "$merge_tmp" ] && \
			   run_ffmpeg_cancellable -nostdin -v error -i "$merge_tmp" -f null - 2>/dev/null \
			   && mv -f "$merge_tmp" "${folder_destination}/${fname}" 2>/dev/null \
			   && [ -f "${folder_destination}/${fname}" ]; then
				log_msg "OK" "Объединение файлов -> ${folder_destination}/${fname}"
				echo "ok:0:0" > "$results_dir/r_merge"
			else
				log_msg "FAIL" "Объединение файлов"
				rm -f "$merge_tmp"
				echo "fail" > "$results_dir/r_merge"
			fi
			rm -f "$concat_list"
			fi
		fi
	fi
else
	if ! init_manifest_state; then
		log_msg "FAIL" "Не удалось определить служебный каталог конвертера"
		pause_prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	fi
	# B1b. Параллельная обработка файлов — пул фоновых подоболочек.
	#
	# Раньше здесь был `xargs -0 -P N bash -c ...`, и он требовал протащить в дочерний
	# процесс ВСЁ состояние через окружение: `export -f` на девять функций плюс четыре
	# десятка переменных. На Windows-раннере CI это его и убивало — msys2-xargs считает
	# доступную длину аргументов как ARG_MAX минус размер окружения и падает ассертом
	# «bc_ctl.arg_max >= LINE_MAX failed (xargs.c:512)», как только окружение вырастает.
	# Раннер приносит свои переменные, экспортированные функции добавляют десятки
	# килобайт — и параллельная ветка не обрабатывала НИ ОДНОГО файла (красный F27).
	#
	# Подоболочка `( ... ) &` наследует и функции, и переменные напрямую, без
	# сериализации в окружение: экспорт не нужен вовсе, а значит нет и потолка,
	# в который упирался xargs. Заодно исчезает зависимость от того, какой `bash`
	# найдётся в PATH (на Windows это мог быть System32\bash.exe от WSL).
	# Результаты, как и раньше, каждый процесс пишет файлом в $results_dir.
	# Оба цикла идут в ОСНОВНОЙ оболочке: `find_inputs | while …` выполнял бы правую
	# часть конвейера в подоболочке, а там (а) сброшены traps, (б) присваивания
	# _current_ffmpeg_pid/_current_out_tmp невидимы родителю, где живёт _cleanup_on_int.
	# Следствия были ровно три и все наблюдаемые: `kill -TERM <pid>` (timeout, systemd,
	# cron) откладывался до конца foreground-конвейера — пакет дорабатывал до последнего
	# файла, а потом trap срабатывал с пустыми переменными и ffmpeg не убивался вовсе;
	# Ctrl+C оставлял `.ffconv-partial-*` в destination; в параллельном режиме сигнал не
	# доходил до детей. `done < <(…)` держит цикл в основной оболочке — process
	# substitution есть и в bash 3.2 (macOS-CI).
	if [ "$parallel_count" -gt 1 ] 2>/dev/null; then
		while IFS= read -r -d '' full_path; do
			_any_input="yes"
			# Держим не больше $parallel_count живых задач. `wait -n` есть с bash 4.3;
			# на bash 3.2 (macOS) он ругается и возвращает ненулевой код — тогда
			# просто ждём фиксированный интервал и проверяем счётчик заново.
			while [ "$(jobs -rp | wc -l)" -ge "$parallel_count" ]; do
				wait -n 2>/dev/null || sleep 0.2
			done
			( trap _cleanup_child_on_int INT TERM; encode_file "$full_path" ) &
		done < <(find_inputs)
		wait
	else
		while IFS= read -r -d '' full_path; do
			_any_input="yes"
			encode_file "$full_path"
		done < <(find_inputs)
	fi
fi

# --- J2. Итоговая сводка ---
total_ok=0; total_fail=0; total_skip=0
total_out_bytes=0; total_in_bytes=0
for f in "$results_dir"/r_*; do
	[ -f "$f" ] || continue
	# Итог — одна строка; read вместо $(cat) — без процесса на каждый файл пакета.
	content=""
	IFS= read -r content < "$f"
	case "${content%%:*}" in
		ok)
			((total_ok++))
			IFS=: read -r _ out_sz in_sz <<< "$content"
			total_out_bytes=$((total_out_bytes + ${out_sz:-0}))
			total_in_bytes=$((total_in_bytes + ${in_sz:-0}))
			;;
		fail) ((total_fail++)) ;;
		skip) ((total_skip++)) ;;
	esac
done
# Откаты на локальный ffmpeg считаются отдельно и отдельной же строкой видны в
# сводке: «посчитано локально» не должно раствориться внутри «обработано».
total_local=0
for f in "$results_dir"/lf_*; do
	[ -f "$f" ] || continue
	((total_local++))
done
# Карта коллизий лежит в results_dir и уходит вместе с ним.
rm -rf "$results_dir"
[ -n "${ASR_RUN_DIR:-}" ] && rm -rf "$ASR_RUN_DIR"

now_s; end_time_global=$NOW_S
elapsed_global=$((end_time_global - start_time_global))
elapsed_global_min=$((elapsed_global / 60))
elapsed_global_sec=$((elapsed_global % 60))

echo -e "\n"
echo "══════════════════════════════════════════════"
# Пустой прогон обязан объяснять себя. Сводка 0/0/0 без единой строки неотличима от
# «отработало и ничего не нашло по ошибке в пути»: пользователь видел «Готово» в GUI
# и rc=0 в консоли на каталоге, где просто не совпало ни одно расширение.
if [ "${_any_input:-no}" != "yes" ]; then
	echo "  Входных файлов не найдено: в «${folder_sources}» нет файлов с расширениями из [other] format_files_in (${format_files_in})."
fi
echo "  Опубликовано результатов: ${total_ok}"
echo "  Пропущено:   ${total_skip} (уже существуют)"
echo "  Ошибки:      ${total_fail}"
if [ -n "${ASR_STOP_REASON:-}" ]; then
	echo "  Остановлено: ${ASR_STOP_REASON}"
	echo "  Не обработано: ${ASR_NOT_PROCESSED:-0}"
fi
[ "$total_local" -gt 0 ] && echo "  Посчитано локально: ${total_local} (служба была недоступна)"
printf "  Время:       %d мин %d сек\n" "$elapsed_global_min" "$elapsed_global_sec"
if [ "$total_in_bytes" -gt 0 ]; then
	in_hr=$(human_size $total_in_bytes)
	out_hr=$(human_size $total_out_bytes)
	compress_label="сжатие"
	[ "$total_out_bytes" -gt "$total_in_bytes" ] && compress_label="увеличение"
	compress_pct=$(awk "BEGIN {p = (1 - $total_out_bytes/$total_in_bytes) * 100; if (p < 0) p = -p; printf \"%d\", int(p + 0.5)}")
	echo "  Вход:        ${in_hr}"
	echo "  Выход:       ${out_hr} (${compress_label} ${compress_pct}%)"
fi
echo "══════════════════════════════════════════════"
echo -e "\n"
pause_prompt "Нажмите [Enter], чтобы продолжить..."
# Exit code отражает наличие ошибок — cron/CI/GUI могут детектировать провал батча.
# Откат на локальный ffmpeg тоже даёт ненулевой код: пользователь просил считать
# на сервере, и то, что он получил результат другим способом, обязано быть видно
# и в автоматике, а не только в сводке на экране.
[ "$total_fail" -gt 0 ] && exit 1
[ "$total_local" -gt 0 ] && exit 1
exit 0
