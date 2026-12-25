@echo off
chcp 65001 >nul 2>&1
rem %~dp0 снимаем ДО EnableDelayedExpansion: под ним путь каталога скрипта с "!"
rem терял восклицательные знаки при каждой подстановке %~dp0 - config.ini и
rem ffmpeg.exe рядом со скриптом не находились молча, относительные пути
rem резолвились в чужой каталог, script.cmd "не найден". Дальше путь читается
rem только как !SCRIPT_DIR!: результат delayed expansion повторно не сканируется.
rem Первый setlocal - чтобы SCRIPT_DIR не утекал в вызвавшую консоль.
setlocal
set "SCRIPT_DIR=%~dp0"
setlocal enabledelayedexpansion
rem Символ двойной кавычки — для сравнений в :strip_quotes и :strip_inline_comment.
rem Экранировать её в литерале нечем: обратная косая в cmd не экранирует, и "\""
rem было четырьмя символами, с которыми первый символ значения не совпадал никогда.
set "_dq=""

:: ============================================================
:: FFmpeg Converter — Конфигурация (CMD / Windows)
:: ============================================================

:: --- Авто-определение ffmpeg рядом со скриптом ---
if exist "!SCRIPT_DIR!ffmpeg.exe" (set "ffmpeg=!SCRIPT_DIR!ffmpeg.exe") else (set "ffmpeg=ffmpeg")

:: --- Значения по умолчанию ---
set "folder_sources=_video_\0"
set "folder_destination=_video_\1"
set "audio_only=no"
set "merge_files=no"
set "create_frame=no"
set "contact_sheet=0"
set "frame_interval=1"
set "copy_codecs=no"
set "extract_audio_copy=no"
set "overwrite_existing=no"
set "audio_codec=:+:aac"
set "audio_tracks=auto"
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
set "dry_run=no"
set "enable_log=no"
set "log_file=ffmpeg_convert.log"
set "remote_enabled=no"
set "remote_endpoint="
set "remote_api_key="
set "remote_api_key_command="
set "remote_prefer=auto"
set "remote_wait_timeout=1800"
set "remote_stall_timeout=900"
set "remote_on_failure=abort"
set "asr_enabled=no"
set "asr_endpoint="
set "asr_api_key="
set "asr_api_key_command="
set "asr_pinned_pubkey="
set "asr_language=ru"
set "asr_diarize=yes"
set "asr_num_speakers="
set "asr_audio_track=1"

:: --- Чтение config.ini ---
set "CONFIG_FILE=!SCRIPT_DIR!config.ini"
if not exist "!CONFIG_FILE!" goto :start_coding

set "_section="
:: Ограничение CMD: значения с '!' (напр. C:\My!Folder!) не поддерживаются — enabledelayedexpansion
:: раскрывает '!...!' при чтении строки, а отключить его нельзя без потери поддержки '&' в значениях
:: (напр. дефолтный subtitles_style=...&HFFFFFF&). Для путей с '!' используйте SH/PS1.
for /f "usebackq tokens=* delims=" %%L in ("!CONFIG_FILE!") do (
	set "_line=%%L"
	rem UTF-8 BOM в начале файла: Notepad и часть редакторов Windows сохраняют его
	rem по умолчанию, а он приклеивается к ПЕРВОЙ строке — проверка на "[" на ней
	rem не срабатывала, [folders] не находилась вовсе, и скрипт молча брал умолчания
	rem («Папка источника не найдена»). Под chcp 65001 три байта BOM видны как один
	rem символ U+FEFF; режем и его, и mojibake-форму из ANSI-кодовой страницы.
	if defined _line if "!_line:~0,1!"=="﻿" set "_line=!_line:~1!"
	if defined _line if "!_line:~0,3!"=="ï»¿" set "_line=!_line:~3!"
	rem Убрать пробелы/табы в начале (delims = пробел+TAB)
	for /f "tokens=* delims=	 " %%T in ("!_line!") do set "_line=%%T"
	rem Пропустить пустые строки и комментарии
	if defined _line if not "!_line:~0,1!"=="#" (
		rem Секция? Без echo|findstr — пайп исполнял & из значений, а якорь $ не работал
		set "_is_section="
		if "!_line:~0,1!"=="[" if "!_line:~-1!"=="]" set "_is_section=1"
		if defined _is_section (
			set "_section=!_line:~1,-1!"
		) else (
			rem Парсинг key = value
			for /f "tokens=1,* delims==" %%K in ("!_line!") do (
				set "_key=%%K"
				rem %%L, а не %%~L: тильда снимала кавычки только у значения без пробела
				rem после "=" и раньше среза " #" — кавычки снимает :strip_quotes.
				set "_val=%%L"
				rem Строка без "=" целиком уходит в %%K. Она не присваивается (как в SH/PS1):
				rem раньше ключ получал пустое значение вместо умолчания и считался
				rem встреченным — строка «dry_run = yes» ниже уже игнорировалась.
				if "!_key!"=="!_line!" set "_key="
				rem Убрать пробелы/табы из ключа (ведущие + хвостовые)
				for /f "tokens=* delims=	 " %%T in ("!_key!") do set "_key=%%T"
				call :trim_key
				rem Убрать ведущие пробелы/табы — ДО среза комментария: значение должно
				rem начинаться с кавычки, если она есть, и «key = # x» даёт «# x», как в SH/PS1.
				for /f "tokens=* delims=	 " %%T in ("!_val!") do set "_val=%%T"
				rem Инлайн-комментарий режем только по " #" (см. :strip_inline_comment).
				call :strip_inline_comment
				call :trim_val
				rem Подстановка ${ENV_VAR} из окружения (паритет с yt-dlp/SH/PS1)
				call :expand_env
				rem Кавычки вокруг значения — обычный результат «Копировать как путь»
				rem в проводнике. Без снятия путь не находился ни на одной платформе,
				rem а PS1 вдобавок падал исключением IsPathRooted.
				call :strip_quotes
				rem Присвоить переменную по секции+ключу
				call :assign_var
			)
		)
	)
)
goto :start_coding

:strip_quotes
rem Одна пара кавычек и только у значения от двух символов — как в SH и PS1.
if not defined _val exit /b
if "!_val:~1!"=="" exit /b
if "!_val:~0,1!"=="!_dq!" if "!_val:~-1!"=="!_dq!" set "_val=!_val:~1,-1!" & exit /b
if "!_val:~0,1!"=="'" if "!_val:~-1!"=="'" set "_val=!_val:~1,-1!"
exit /b

:trim_val
:: Убрать все trailing spaces/tabs из значения
if not defined _val exit /b
if "!_val:~-1!"==" " (set "_val=!_val:~0,-1!" & goto :trim_val)
if "!_val:~-1!"=="	" (set "_val=!_val:~0,-1!" & goto :trim_val)
exit /b

:trim_key
:: Убрать все trailing spaces/tabs из ключа
if not defined _key exit /b
if "!_key:~-1!"==" " (set "_key=!_key:~0,-1!" & goto :trim_key)
if "!_key:~-1!"=="	" (set "_key=!_key:~0,-1!" & goto :trim_key)
exit /b

:strip_inline_comment
:: Режем инлайн-комментарий только по " #" (пробел+решётка), не по любому #,
:: иначе значения вида my#file.log теряют хвост.
:: Прежняя версия подменяла " #" маркером |CUT| и брала первый токен до '|' — при этом
:: обрезался ЛЮБОЙ литеральный '|' в значении (subtitles_style=a|b терял хвост).
:: Теперь маркера нет вовсе: `:* #=` даёт всё ПОСЛЕ первой " #", и значение
:: укорачивается на длину этого хвоста плюс два символа самого разделителя.
:: Вычитать хвост подстановкой (`!_val: #<хвост>=!`) нельзя: первый '=' внутри
:: хвоста завершает искомую подстроку, и `a # x=y` превращалось в `ay==y`.
:: Длина считается двоичным поиском последнего индекса — без goto и без
:: сравнения символов в кавычках (кавычка в хвосте сломала бы if).
:: " #" внутри ведущего значения в кавычках — часть значения: «Копировать как путь»
:: для папки «C:\video #1» даёт "C:\video #1", и срез оставлял "C:\video. Поиск
:: идёт в хвосте после закрывающей кавычки; хвост — суффикс значения, поэтому
:: длина ниже отрезается от конца всего значения, как и прежде.
if not defined _val exit /b
set "_sic_base=!_val!"
set "_sic_rest=!_val:~1!"
if not defined _sic_rest goto :_sic_find
if "!_val:~0,1!"=="!_dq!" set "_sic_after=!_sic_rest:*"=!"
if "!_val:~0,1!"=="!_dq!" if "!_sic_after!"=="!_sic_rest!" exit /b
if "!_val:~0,1!"=="!_dq!" if not "!_sic_after!"=="!_sic_rest!" set "_sic_base=!_sic_after!"
if "!_val:~0,1!"=="'" set "_sic_after=!_sic_rest:*'=!"
if "!_val:~0,1!"=="'" if "!_sic_after!"=="!_sic_rest!" exit /b
if "!_val:~0,1!"=="'" if not "!_sic_after!"=="!_sic_rest!" set "_sic_base=!_sic_after!"
:_sic_find
if not defined _sic_base exit /b
set "_sic_tail=!_sic_base:* #=!"
if "!_sic_tail!"=="!_sic_base!" exit /b
set "_sic_s=#!_sic_tail!"
set "_sic_n=2"
for %%P in (4096 2048 1024 512 256 128 64 32 16 8 4 2 1) do (
	set "_sic_c=!_sic_s:~%%P,1!"
	if defined _sic_c (
		set /a "_sic_n+=%%P"
		set "_sic_s=!_sic_s:~%%P!"
	)
)
set "_val=!_val:~0,-%_sic_n%!"
exit /b

:expand_env
:: Подстановка ${ENV_VAR} из окружения (паритет с yt-dlp/SH/PS1). Не задана → пусто.
:: Substring-проверка на ${ вместо echo|findstr (пайп исполнял бы & из значения).
:: Ограничение: значения env-переменной с '!' не поддерживаются (см. шапку про delayed expansion).
if not defined _val exit /b
rem Потолок — 32 подстановки, как в read_config (.sh) и Expand-ConfigEnv (.ps1):
rem растущая самоссылка (A=${A}x) меняет значение на каждом шаге, и одна проверка
rem «значение изменилось» крутила цикл до предела длины переменной.
set "_ee_iter=0"
:_ee_loop
if not defined _val exit /b
if "!_val!"=="!_val:${=!" exit /b
set /a "_ee_iter+=1"
if !_ee_iter! gtr 32 (
	echo WARN: превышен лимит подстановок переменных окружения ^(32^), остаток оставлен как есть 1>&2
	exit /b
)
rem Имя берём из ХВОСТА после первого "${", а не первым токеном по {}: при
rem значении вида a{x}b${FFT_A} токен №2 давал "x" — не имя переменной, а кусок
rem текста. Подстановка "${x}" затем ничего не меняла, и :_ee_loop крутился
rem вечно (6403 строки WARN за 20 с, rc=124 под timeout).
set "_ee_tail=!_val:*${=!"
rem Нет закрывающей "}" — не ссылка, значение остаётся как есть (паритет с SH).
if "!_ee_tail!"=="!_ee_tail:}=!" exit /b
set "_ee_name="
if not "!_ee_tail:~0,1!"=="}" for /f "tokens=1 delims=}" %%V in ("!_ee_tail!") do set "_ee_name=%%V"
rem Имя обязано быть идентификатором [A-Za-z_][A-Za-z0-9_]* — контракт read_config
rem в .sh и Expand-ConfigEnv в .ps1. Раньше CMD подставлял ЛЮБОЙ текст до "}":
rem ${MY-VAR} давал значение переменной там, где SH/PS1 оставляли литерал, —
rem один config.ini значил разное. Проверка: вычеркнуть допустимые символы
rem (замена в CMD регистронезависима, поэтому хватает строчных) — остаток означает
rem чужой символ; затем отдельно — цифра в первой позиции.
set "_ee_bad="
if not defined _ee_name set "_ee_bad=1"
if not defined _ee_bad (
	set "_ee_chk=!_ee_name!"
	for %%C in (a b c d e f g h i j k l m n o p q r s t u v w x y z 0 1 2 3 4 5 6 7 8 9 _) do if defined _ee_chk set "_ee_chk=!_ee_chk:%%C=!"
	if defined _ee_chk set "_ee_bad=1"
)
if not defined _ee_bad for %%D in (0 1 2 3 4 5 6 7 8 9) do if "!_ee_name:~0,1!"=="%%D" set "_ee_bad=1"
if defined _ee_bad (
	echo WARN: '${!_ee_name!}' — недопустимое имя переменной окружения, оставлено как есть 1>&2
	exit /b
)
set "_ee_prev=!_val!"
:: Кроме секции [remote]: TRANSCODE_URL/TRANSCODE_API_KEY не заданы у всех, кто
:: удалённым бэкендом не пользуется, а он выключен по умолчанию — WARN печатался
:: бы на каждом запуске. В CMD удалённый счёт и так не поддерживается. То же для [asr].
if /i not "!_section!"=="remote" if /i not "!_section!"=="asr" if not defined !_ee_name! echo WARN: переменная !_ee_name! не задана 1>&2
rem Ни имя, ни значение не передаются в CALL. Заменяем первое вхождение.
for %%N in ("!_ee_name!") do set "_ee_val=!%%~N!"
set "_ee_prefix="
:_ee_prefix
if "!_val:~0,2!"=="${" goto :_ee_replace
set "_ee_prefix=!_ee_prefix!!_val:~0,1!"
set "_val=!_val:~1!"
goto :_ee_prefix
:_ee_replace
set "_val=!_ee_prefix!!_ee_val!!_ee_tail:*}=!"
if not defined _val exit /b
rem Страховка от зацикливания: подстановка обязана менять значение.
if "!_val!"=="!_ee_prev!" exit /b
goto :_ee_loop

:assign_var
rem ПЕРВОЕ вхождение ключа — контракт всех платформ (.sh делает break, PS1 и GUI —
rem ContainsKey-guard). Здесь каждое присваивание перезаписывало переменную, то
rem есть побеждало ПОСЛЕДНЕЕ: один config.ini с дублем `codec` давал libx264 в
rem SH/PS1 и libx265 в CMD — молча, что прямо запрещено правилом паритета.
if not defined _key exit /b
set "_seen_name=_seen_!_section!_!_key!"
if defined !_seen_name! exit /b
set "!_seen_name!=1"
:: Вспомогательная: конвертировать +val/-val в :+:val/:-:val
:: Простые значения (yes/no/числа/пути) — напрямую
if /i "!_section!"=="folders" (
	if /i "!_key!"=="source" set "folder_sources=!_val!"
	if /i "!_key!"=="destination" set "folder_destination=!_val!"
)
if /i "!_section!"=="options" (
	if /i "!_key!"=="audio_only" set "audio_only=!_val!"
	if /i "!_key!"=="merge_files" set "merge_files=!_val!"
	if /i "!_key!"=="create_frame" set "create_frame=!_val!"
	if /i "!_key!"=="contact_sheet" set "contact_sheet=!_val!"
			if /i "!_key!"=="frame_interval" set "frame_interval=!_val!"
	if /i "!_key!"=="copy_codecs" set "copy_codecs=!_val!"
	if /i "!_key!"=="extract_audio_copy" set "extract_audio_copy=!_val!"
	if /i "!_key!"=="overwrite_existing" set "overwrite_existing=!_val!"
)
if /i "!_section!"=="audio" (
			if /i "!_key!"=="tracks" set "audio_tracks=!_val!"
	if /i "!_key!"=="codec" call :to_flag audio_codec
	if /i "!_key!"=="channels" call :to_flag audio_number_channels
	if /i "!_key!"=="bitrate" call :to_flag audio_bitrate
	if /i "!_key!"=="sampling_rate" call :to_flag audio_sampling_rate
	if /i "!_key!"=="normalize" call :to_flag audio_normalize
)
if /i "!_section!"=="video" (
	if /i "!_key!"=="codec" call :to_flag video_codec
	if /i "!_key!"=="resolution" call :to_flag video_resolution
	if /i "!_key!"=="bitrate" call :to_flag video_bitrate
	if /i "!_key!"=="framerate" call :to_flag video_number_frames
	if /i "!_key!"=="rotation" call :to_flag video_rotation
	if /i "!_key!"=="subtitles" call :to_flag video_subtitles
	if /i "!_key!"=="quality" call :to_flag video_quality
	if /i "!_key!"=="keep_aspect_ratio" call :to_flag keep_aspect_ratio
	if /i "!_key!"=="container" call :to_flag output_container
)
if /i "!_section!"=="performance" (
	if /i "!_key!"=="threads" call :to_flag multithreads
	if /i "!_key!"=="parallel_files" call :to_flag parallel_files
)
if /i "!_section!"=="gpu" (
	if /i "!_key!"=="hw_accel" call :to_flag hw_accel
	if /i "!_key!"=="preset" call :to_flag gpu_preset
	if /i "!_key!"=="tune" call :to_flag gpu_tune
	if /i "!_key!"=="rc" call :to_flag gpu_rc
)
if /i "!_section!"=="speed" (
	if /i "!_key!"=="playback_speed" call :to_flag playback_speed
)
if /i "!_section!"=="split" (
	if /i "!_key!"=="start" call :to_flag start_coding
	if /i "!_key!"=="length" call :to_flag length_coding
	if /i "!_key!"=="split_by_silence" set "split_by_silence=!_val!"
	if /i "!_key!"=="silence_duration" set "silence_duration=!_val!"
	if /i "!_key!"=="silence_threshold" set "silence_threshold=!_val!"
)
if /i "!_section!"=="other" (
	if /i "!_key!"=="save_old_extension" set "save_old_extension=!_val!"
	if /i "!_key!"=="format_files_in" set "format_files_in=!_val!"
	if /i "!_key!"=="subtitles_style" set "subtitles_style=!_val!"
	if /i "!_key!"=="dry_run" set "dry_run=!_val!"
	if /i "!_key!"=="enable_log" set "enable_log=!_val!"
	if /i "!_key!"=="log_file" set "log_file=!_val!"
)
if /i "!_section!"=="remote" (
	if /i "!_key!"=="enabled" set "remote_enabled=!_val!"
	if /i "!_key!"=="endpoint" set "remote_endpoint=!_val!"
	if /i "!_key!"=="api_key" set "remote_api_key=!_val!"
	if /i "!_key!"=="api_key_command" set "remote_api_key_command=!_val!"
	if /i "!_key!"=="prefer" set "remote_prefer=!_val!"
	if /i "!_key!"=="wait_timeout" set "remote_wait_timeout=!_val!"
	if /i "!_key!"=="stall_timeout" set "remote_stall_timeout=!_val!"
	if /i "!_key!"=="on_failure" set "remote_on_failure=!_val!"
)
if /i "!_section!"=="asr" (
	if /i "!_key!"=="enabled" set "asr_enabled=!_val!"
	if /i "!_key!"=="endpoint" set "asr_endpoint=!_val!"
	if /i "!_key!"=="api_key" set "asr_api_key=!_val!"
	if /i "!_key!"=="api_key_command" set "asr_api_key_command=!_val!"
	if /i "!_key!"=="pinned_pubkey" set "asr_pinned_pubkey=!_val!"
	if /i "!_key!"=="language" set "asr_language=!_val!"
	if /i "!_key!"=="diarize" set "asr_diarize=!_val!"
	if /i "!_key!"=="num_speakers" set "asr_num_speakers=!_val!"
	if /i "!_key!"=="audio_track" set "asr_audio_track=!_val!"
)
exit /b

:to_flag
set "_fv=!_val!"
set "_fn=%~1"
if not defined _fv exit /b
if "!_fv:~0,1!"=="+" (
	set "!_fn!=:+:!_fv:~1!"
) else if "!_fv:~0,1!"=="-" (
	set "!_fn!=:-:!_fv:~1!"
) else (
	set "!_fn!=:+:!_fv!"
)
exit /b

:_usage
echo Использование: %~nx0 [--help]
echo   Флаги --doctor и --remote-selftest есть в .sh и .ps1-версиях.
exit /b 0

:start_coding
:: Удалённый бэкенд есть только в .sh/.ps1/GUI. Ключи выше читаются ради
:: паритета config.ini, но один и тот же файл не должен молча означать
:: на двух платформах разное — поэтому расхождение объявляется вслух.
if /i "!remote_enabled!"=="yes" (
	echo [ПРЕДУПРЕЖДЕНИЕ] Удалённый бэкенд ^([remote] enabled^) в CMD-версии не поддерживается:
	echo [ПРЕДУПРЕЖДЕНИЕ] нет нарезки файла по смещениям, sha256 и разбора JSON. Файлы считаются локально.
	echo [ПРЕДУПРЕЖДЕНИЕ] Для удалённого счёта используйте .sh, .ps1 или GUI.
)
:: --- Резолвинг относительных путей от директории скрипта ---
:: Детект абсолютного пути без echo|findstr — пайп исполнял & из значений
set "_abs="
rem Абсолютным считаем: 2-й символ ':' (C:\, C:/, C:foo) ИЛИ ведущий '\'/'/' (\foo, /foo, UNC).
rem Паритет с SH-правилом /*|[A-Za-z]:* (раньше drive-relative C:foo и /foo считались относительными).
if "!folder_sources:~1,1!"==":" set "_abs=1"
if "!folder_sources:~0,1!"=="\" set "_abs=1"
if "!folder_sources:~0,1!"=="/" set "_abs=1"
if not defined _abs set "folder_sources=!SCRIPT_DIR!!folder_sources!"
set "_abs="
if "!folder_destination:~1,1!"==":" set "_abs=1"
if "!folder_destination:~0,1!"=="\" set "_abs=1"
if "!folder_destination:~0,1!"=="/" set "_abs=1"
if not defined _abs set "folder_destination=!SCRIPT_DIR!!folder_destination!"

rem F28. Относительный log_file резолвим от папки скрипта — как source/destination выше.
rem Иначе лог уезжал в cwd процесса: запуск из другого каталога (ярлык, планировщик)
rem раскидывал ffmpeg_convert.log по случайным местам, хотя контракт обещает
rem script-relative пути для всех относительных значений config.ini.
set "_abs="
if "!log_file:~1,1!"==":" set "_abs=1"
if "!log_file:~0,1!"=="\" set "_abs=1"
if "!log_file:~0,1!"=="/" set "_abs=1"
if not defined _abs set "log_file=!SCRIPT_DIR!!log_file!"

rem Тестовый хук: --print-config печатает распарсенные переменные и выходит, не запуская script
if "%~1"=="--print-config" (
	for %%V in (folder_sources folder_destination audio_only merge_files create_frame contact_sheet frame_interval audio_tracks copy_codecs extract_audio_copy overwrite_existing audio_codec audio_number_channels audio_bitrate audio_sampling_rate audio_normalize video_codec video_resolution video_bitrate video_number_frames video_rotation video_subtitles video_quality keep_aspect_ratio output_container multithreads parallel_files hw_accel gpu_preset gpu_tune gpu_rc playback_speed start_coding length_coding split_by_silence silence_duration silence_threshold save_old_extension format_files_in subtitles_style dry_run enable_log log_file remote_enabled remote_endpoint remote_api_key_command remote_prefer remote_wait_timeout remote_stall_timeout remote_on_failure asr_enabled asr_endpoint asr_api_key_command asr_pinned_pubkey asr_language asr_diarize asr_num_speakers asr_audio_track) do echo %%V=!%%V!
	rem Ключ печатаем маской: --print-config — тестовый хук, но его вывод уходит
	rem в логи CI, а Bearer-ключ службы не имеет права там оказаться.
	if defined remote_api_key (echo remote_api_key=***) else (echo remote_api_key=)
	if defined asr_api_key (echo asr_api_key=***) else (echo asr_api_key=)
	exit /b 0
)

rem Аргументы - паритет с .sh/.ps1: опечатка во флаге не запускает молча полный
rem прогон. --doctor и --remote-selftest в CMD нет (удалённого бэкенда здесь нет
rem вовсе) - отказ с названием, как у остальных недоступных возможностей. Значение
rem читается только как !_arg!: & или | в аргументе не исполняются.
rem Блоки - одноуровневые: exit /b 1 во ВЛОЖЕННОМ блоке, за которым во внешнем
rem идут ещё команды, отдаёт процессу cmd /c код 0 (проверено на Windows 11).
set "_arg=%~1"
if not defined _arg goto :_args_done
if "!_arg!"=="-h" goto :_usage
if "!_arg!"=="--help" goto :_usage
if "!_arg!"=="--doctor" (
	echo [ПРЕДУПРЕЖДЕНИЕ] --doctor в CMD-версии недоступен: используйте .sh или .ps1.
	exit /b 1
)
if "!_arg!"=="--remote-selftest" (
	echo [ПРЕДУПРЕЖДЕНИЕ] --remote-selftest в CMD-версии недоступен: удалённого бэкенда здесь нет. Используйте .sh или .ps1.
	exit /b 1
)
echo Неизвестный аргумент: !_arg! ^(см. --help^)
exit /b 1
:_args_done

rem Распознавание речи есть только в .sh/.ps1/GUI. Молча конвертировать вместо
rem расшифровки нельзя: пользователь получил бы перекодированные файлы там, где
rem ждал текст. Поэтому отказ — явный и с ненулевым кодом, а не предупреждение.
if /i "!asr_enabled!"=="yes" (
	echo [ПРЕДУПРЕЖДЕНИЕ] Распознавание речи ^([asr] enabled^) в CMD-версии недоступно:
	echo [ПРЕДУПРЕЖДЕНИЕ] нет HTTP-клиента с закреплённым ключом сервера и разбора JSON.
	echo [ПРЕДУПРЕЖДЕНИЕ] Конвертация не запускается. Используйте .sh, .ps1 или GUI.
	exit /b 1
)

:: start coding
if not exist "!SCRIPT_DIR!FFmpeg_Converter_script.cmd" (
	echo Ошибка: не найден FFmpeg_Converter_script.cmd рядом с этим файлом.
	rem Пауза - как у ранних отказов script.cmd (голый pause, конвенция CMD: при
	rem stdin из nul или закрытом он возвращается сразу).
	pause
	exit /b 1
)
rem Вложенная кавычка разрушает границы аргументов командной строки.
for %%V in (folder_sources folder_destination audio_only merge_files create_frame copy_codecs extract_audio_copy overwrite_existing audio_codec audio_number_channels audio_bitrate audio_sampling_rate audio_normalize video_codec video_resolution video_bitrate video_number_frames video_rotation video_subtitles video_quality keep_aspect_ratio output_container multithreads parallel_files hw_accel gpu_preset gpu_tune gpu_rc playback_speed start_coding length_coding split_by_silence save_old_extension format_files_in subtitles_style dry_run enable_log log_file) do if defined %%V (
	set "_raw=!%%V!"
	set "_plain=!_raw:"=!"
	if not "!_raw!"=="!_plain!" (
		echo [ОШИБКА] Недопустимая кавычка в %%V
		exit /b 1
	)
)
call "!SCRIPT_DIR!FFmpeg_Converter_script.cmd"
