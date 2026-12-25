@echo off
setlocal enabledelayedexpansion

rem ============================================================
rem FFmpeg Converter Script (CMD)
rem Известное ограничение: имена файлов с ! повреждаются (delayed expansion);
rem символы % и ^ после call также могут искажаться. Для таких имён — SH/PS1.
rem ============================================================

rem --- S17. Пути [folders] с '!' - явный отказ ---
rem Пути подставляются как %folder_*% под EnableDelayedExpansion (десятки мест, и
rem :norm_folder тоже), и '!' пропадали молча: источник «не найден» по чужому пути,
rem выходы уезжали мимо destination. Ограничение CMD санкционировано, но называется
rem явно. Проверка - до :norm_folder и под DisableDelayedExpansion, где '!' литерален;
rem значения склеены в одну заведомо определённую переменную: подстановка %var:!=%
rem по неопределённой переменной - синтаксическая ошибка, обрывающая скрипт.
setlocal disabledelayedexpansion
set "_bang_folders=#%folder_sources%#%folder_destination%"
if not "%_bang_folders:!=%"=="%_bang_folders%" (
	echo.
	echo [ОШИБКА] Путь [folders] с '!' не поддерживается CMD-версией - используйте .sh/.ps1/GUI.
	echo   source      = "%folder_sources%"
	echo   destination = "%folder_destination%"
	echo.
	pause
	exit /b 1
)
endlocal

rem --- F-path. Нормализация корневых путей ---
rem Хвостовой разделитель в [folders] source/destination — обычный пользовательский
rem ввод, но относительный путь подпапки считается ВЫЧИТАНИЕМ строки folder_sources
rem из каталога файла (set "file_path=!file_path:%folder_sources%=!"). Лишний '\'
rem съедал ведущий разделитель, и склейка давала "...\outsub\movie.mp4" вместо
rem "...\out\sub\movie.mp4" — каталог молча создавался, файлы уезжали мимо destination.
rem Заодно приводим '/' к '\': config.ini один на три платформы, а форма с прямыми
rem слэшами валидна для .sh. Корень диска ("C:\") не трогаем.
call :norm_folder folder_sources
call :norm_folder folder_destination

rem --- E1. Проверка окружения ---
if not exist "%folder_sources%\" (
	echo.
	echo [ОШИБКА] Папка источника не найдена: !folder_sources!
	echo.
	pause
	exit /b 1
)

rem D7. Dry-run только печатает команды - корень destination тоже не создаём: холостой
rem прогон оставлял каталог на диске и этим маскировал ошибку в самом пути.
if not "%dry_run%"=="yes" if not exist "%folder_destination%\" (
	mkdir "%folder_destination%"
	if errorlevel 1 (
		echo.
		echo [ОШИБКА] Не удалось создать папку назначения: !folder_destination!
		echo.
		pause
		exit /b 1
	)
)

rem F-collision. Если каталог назначения лежит СТРОГО ВНУТРИ источника, for /r
rem подхватывает уже сконвертированные выходы и гонит их по кругу (или перекодирует
rem поверх). Канонизируем оба пути (%%~fI снимает ../ и относительность), затем
rem проверяем, что dest начинается с "source\". dest == source (in-place) вложенностью
rem НЕ считается — там файлы это источники, а коллизию «выход==вход» снимает F12.
rem S16. Сравнивается короткая форма %%~sf: %%~f не сводит длинное и 8.3-написание
rem одного каталога, и destination в 8.3-форме внутри источника (или наоборот) не
rem распознавался. Оба каталога к этому месту существуют (destination создан выше),
rem поэтому %%~sf укорачивает весь путь. Так же сверяется файл в :process_file.
rem При dry_run destination может не существовать - тогда и исключать в нём нечего.
for %%I in ("%folder_sources%")     do set "canon_src=%%~sfI"
for %%I in ("%folder_destination%") do set "canon_dst=%%~sfI"
if "%canon_src:~-1%"=="\" set "canon_src=%canon_src:~0,-1%"
if "%canon_dst:~-1%"=="\" set "canon_dst=%canon_dst:~0,-1%"
set "dest_inside_source="
call set "_di_probe=%%canon_dst:%canon_src%\=%%"
if not "%_di_probe%"=="%canon_dst%" set "dest_inside_source=1"

rem S14. Путь ffmpeg - только !ffmpeg!: run_v22 находит ffmpeg.exe рядом со скриптом,
rem и в каталоге с "!" процентная подстановка под EnableDelayedExpansion теряла
rem восклицательные знаки - ffmpeg "не найден" при лежащем рядом exe.
"!ffmpeg!" -version >nul 2>&1
if errorlevel 1 (
	echo.
	echo [ОШИБКА] ffmpeg не найден: !ffmpeg!
	echo.
	pause
	exit /b 1
)

rem --- Парсинг настроек ---
for /f "tokens=1,2 delims=:" %%a in ("!video_codec!") do (set "video_codec_status=%%a" & set "video_codec_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!video_number_frames!") do (set "video_number_frames_status=%%a" & set "video_number_frames_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!video_bitrate!") do (set "video_bitrate_status=%%a" & set "video_bitrate_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!video_resolution!") do (set "video_resolution_status=%%a" & set "video_resolution_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!video_rotation!") do (set "video_rotation_status=%%a" & set "video_rotation_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!video_quality!") do (set "video_quality_status=%%a" & set "video_quality_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!video_subtitles!") do (set "video_subtitles_status=%%a" & set "video_subtitles_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!keep_aspect_ratio!") do (set "keep_aspect_ratio_status=%%a" & set "keep_aspect_ratio_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!output_container!") do (set "output_container_status=%%a" & set "output_container_value=%%b")

for /f "tokens=1,2 delims=:" %%a in ("!audio_codec!") do (set "audio_codec_status=%%a" & set "audio_codec_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!audio_number_channels!") do (set "audio_number_channels_status=%%a" & set "audio_number_channels_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!audio_bitrate!") do (set "audio_bitrate_status=%%a" & set "audio_bitrate_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!audio_sampling_rate!") do (set "audio_sampling_rate_status=%%a" & set "audio_sampling_rate_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!audio_normalize!") do (set "audio_normalize_status=%%a" & set "audio_normalize_value=%%b")

for /f "tokens=1,2 delims=:" %%a in ("!multithreads!") do (set "multithreads_status=%%a" & set "multithreads_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!parallel_files!") do (set "parallel_files_status=%%a" & set "parallel_files_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!hw_accel!") do (set "hw_accel_status=%%a" & set "hw_accel_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!gpu_preset!") do (set "gpu_preset_status=%%a" & set "gpu_preset_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!gpu_tune!") do (set "gpu_tune_status=%%a" & set "gpu_tune_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!gpu_rc!") do (set "gpu_rc_status=%%a" & set "gpu_rc_value=%%b")
for /f "tokens=1,2 delims=:" %%a in ("!playback_speed!") do (set "playback_speed_status=%%a" & set "playback_speed_value=%%b")

rem parallel_files реализован ТОЛЬКО в .sh (там пул фоновых подоболочек); в CMD и PS1 параллельной
rem ветки нет. Раньше ключ молча игнорировался: один config.ini на Linux давал
rem параллель, на Windows — последовательную обработку, и об этом нигде не говорилось.
if "!parallel_files_status!"=="+" if not "!parallel_files_value!"=="1" (
	echo [ПРЕДУПРЕЖДЕНИЕ] parallel_files=!parallel_files_value! игнорируется: параллельная обработка файлов реализована только в SH-версии. Файлы обрабатываются последовательно.
)

rem --- Формирование аудио-параметров ---
if "!audio_codec_status!"=="+" (set "set_audio_codec=-c:a !audio_codec_value!") else (set "set_audio_codec=")
if "!audio_number_channels_status!"=="+" (set "set_audio_number_channels=-ac !audio_number_channels_value!") else (set "set_audio_number_channels=")
if "!audio_bitrate_status!"=="+" (set "set_audio_bitrate=-b:a !audio_bitrate_value!k") else (set "set_audio_bitrate=")
if "!audio_sampling_rate_status!"=="+" (set "set_audio_sampling_rate=-ar !audio_sampling_rate_value!") else (set "set_audio_sampling_rate=")

rem --- Формирование видео-параметров ---
if "!video_codec_status!"=="+" (set "set_video_codec=!video_codec_value!") else (set "set_video_codec=")
if "!video_number_frames_status!"=="+" (set "set_video_number_frames=-r !video_number_frames_value!") else (set "set_video_number_frames=")
if "!video_bitrate_status!"=="+" (set "set_video_bitrate_orig=!video_bitrate_value!") else (set "set_video_bitrate_orig=")

rem --- Многопоточность ---
if "!multithreads_status!"=="+" (set "threads=!multithreads_value!") else (set "threads=1")

rem --- C1. Аппаратное ускорение (NVIDIA / Intel) ---
rem F33. Логика вынесена в подпрограмму: внутри скобочного блока %hw_suffix%
rem раскрывается на этапе ПАРСИНГА (переменная ещё пуста) и подстановка ломается,
rem а вложенные if/else с for /f CMD парсит ненадёжно ("else was unexpected").
set "use_hw_accel=no"
set "hw_accel_type="
set "hw_decode_args="
if "!hw_accel_status!"=="+" call :resolve_hw

rem --- Время начала и длительности ---
for /f "tokens=1,2 delims=:" %%a in ("!start_coding!") do (set "start_coding_status=%%a" & set "start_coding_value=%%b")
if "!start_coding_status!"=="+" (
	call :check_hms "[split] start" "!start_coding_value!"
	if errorlevel 1 (
		pause
		exit /b 1
	)
	rem Поля дополняем до ДВУХ цифр перед префиксом "1": трюк "1%%i - 100" снимает
	rem октальную трактовку ведущего нуля, но верен только для ровно двух цифр —
	rem однозначное поле ("0-5-0", валидное по check_hms) давало 1+"0"=10 и −90 часов.
	for /f "tokens=1,2,3 delims=-" %%i in ("!start_coding_value!") do set "x=0%%i" & set "y=0%%j" & set "z=0%%k"
	set "x=1!x:~-2!" & set "y=1!y:~-2!" & set "z=1!z:~-2!"
	set /a "start_coding_value=(x-100)*3600+(y-100)*60+(z-100)"
	set "set_start_coding=-ss !start_coding_value!"
) else (
	set "set_start_coding="
)

rem Суффикс " (part.N)", известный ЗАРАНЕЕ. При [split] start с ненулевым значением
rem часть всегда одна, и суффикс " (part.1)" добавляется гарантированно — значит имя
rem выхода отличается от входа, и проверка «выход == вход» ниже обязана сверять имя
rem С суффиксом. Иначе при in-place конвертации (destination == source) каждый файл
rem получал ложный FAIL. Для [split] length число частей заранее неизвестно (нужна
rem длительность), там проверка остаётся консервативной — см. её комментарий.
set "part_suffix_known="
if "!start_coding_status!"=="+" if not "!start_coding_value!"=="0" set "part_suffix_known= (part.1)"

for /f "tokens=1,2 delims=:" %%a in ("!length_coding!") do (set "length_coding_status=%%a" & set "length_coding_value=%%b")
set "length_coding_value_raw=!length_coding_value!"
if "!length_coding_status!"=="+" (
	call :check_hms "[split] length" "!length_coding_value!"
	if errorlevel 1 (
		pause
		exit /b 1
	)
	rem Поля дополняем до ДВУХ цифр перед префиксом "1": трюк "1%%i - 100" снимает
	rem октальную трактовку ведущего нуля, но верен только для ровно двух цифр —
	rem однозначное поле ("0-5-0", валидное по check_hms) давало 1+"0"=10 и −90 часов.
	for /f "tokens=1,2,3 delims=-" %%i in ("!length_coding_value!") do set "x=0%%i" & set "y=0%%j" & set "z=0%%k"
	set "x=1!x:~-2!" & set "y=1!y:~-2!" & set "z=1!z:~-2!"
	set /a "length_coding_value=(x-100)*3600+(y-100)*60+(z-100)"
	rem Нулевая длительность (`length = +00-00-00`) проходила валидацию и давала
	rem -t 0: ffmpeg честно создавал пустые файлы и отчитывался успехом.
	if !length_coding_value! leq 0 (
		echo.
		echo [ОШИБКА] [split] length: длительность должна быть больше нуля, получено: "!length_coding_value_raw!"
		echo.
		pause
		exit /b 1
	)
	set "set_length_coding=-t !length_coding_value!"
) else (
	set "set_length_coding="
	set "split_by_silence=no"
)

rem split_by_silence требует float-арифметики для привязки к паузам — в CMD
rem недоступно (как atempo cascade). Откатываемся на разбиение по времени.
if "!split_by_silence!"=="yes" (
	echo [WARN] split_by_silence недоступен в CMD-версии, используйте SH/PS1 — разбиение по времени.
	set "split_by_silence=no"
)

if defined contact_sheet if not "!contact_sheet!"=="0" echo [ПРЕДУПРЕЖДЕНИЕ] contact_sheet доступен в SH и PowerShell.
if defined audio_tracks if not "!audio_tracks!"=="auto" echo [ПРЕДУПРЕЖДЕНИЕ] [audio] tracks доступен в SH и PowerShell.
if defined frame_interval if not "!frame_interval!"=="1" echo [ПРЕДУПРЕЖДЕНИЕ] frame_interval доступен в SH и PowerShell.

rem --- A1. Формат и настройки видео/аудио ---
if "%audio_only%"=="yes" (
	rem Контейнер и аудио-кодек выводятся из настроенного [audio] codec, а не жёстко mp3.
	set "format_files_out=mp3"
	set "set_audio_codec=-c:a libmp3lame"
	rem /i — регистронезависимо (паритет с PS1 switch): AAC/FLAC и т.п. не падают в дефолт mp3.
	if "!audio_codec_status!"=="+" if /i "!audio_codec_value!"=="aac" (set "format_files_out=m4a" & set "set_audio_codec=-c:a aac")
	if "!audio_codec_status!"=="+" if /i "!audio_codec_value!"=="libopus" (set "format_files_out=opus" & set "set_audio_codec=-c:a libopus")
	if "!audio_codec_status!"=="+" if /i "!audio_codec_value!"=="opus" (set "format_files_out=opus" & set "set_audio_codec=-c:a libopus")
	if "!audio_codec_status!"=="+" if /i "!audio_codec_value!"=="flac" (set "format_files_out=flac" & set "set_audio_codec=-c:a flac")
	if "!audio_codec_status!"=="+" if /i "!audio_codec_value!"=="libvorbis" (set "format_files_out=ogg" & set "set_audio_codec=-c:a libvorbis")
	if "!audio_codec_status!"=="+" if /i "!audio_codec_value!"=="vorbis" (set "format_files_out=ogg" & set "set_audio_codec=-c:a libvorbis")
	set "video_settings=-vn"
) else (
	rem D3. Выходной контейнер: расширение выхода и имя muxer'а — разные вещи,
	rem а ffmpeg выводит muxer из расширения. m4v даёт сырой elementary-stream,
	rem mpg/wmv/mts — не те имена. Отображаем известные случаи вслух (docs).
	if "!output_container_status!"=="+" (set "format_files_out=!output_container_value!") else (set "format_files_out=mp4")
	if /i "!format_files_out!"=="m4v"  (echo [ПРЕДУПРЕЖДЕНИЕ] [video] container = m4v: ffmpeg выберет по расширению raw-muxer вместо MP4. Использую mp4. & set "format_files_out=mp4")
	if /i "!format_files_out!"=="mpg"  (echo [ПРЕДУПРЕЖДЕНИЕ] [video] container = mpg: корректное имя контейнера — mpeg. Использую mpeg. & set "format_files_out=mpeg")
	if /i "!format_files_out!"=="wmv"  (echo [ПРЕДУПРЕЖДЕНИЕ] [video] container = wmv: контейнер называется asf. Использую asf. & set "format_files_out=asf")
	if /i "!format_files_out!"=="mts"  (echo [ПРЕДУПРЕЖДЕНИЕ] [video] container = mts: контейнер называется mpegts. Использую mpegts. & set "format_files_out=mpegts")
	if /i "!format_files_out!"=="m2ts" (echo [ПРЕДУПРЕЖДЕНИЕ] [video] container = m2ts: контейнер называется mpegts. Использую mpegts. & set "format_files_out=mpegts")
	rem E5. Сборка цепочки видео-фильтров
	rem rotation+GPU: CUDA-варианта фильтра поворота нет → при повороте на GPU вся
	rem цепочка на CPU (иначе несовместимая смесь transpose + scale_cuda/scale_qsv).
	rem force_cpu: поворот (нет CUDA-transpose) ИЛИ keep_aspect+разрешение (scale_cuda/qsv
	rem не умеют pad hw-кадры → иная геометрия). Тогда весь scale идёт через CPU (паритет с .sh).
	set "force_cpu_filters="
	if "!use_hw_accel!"=="yes" (
		if "!video_rotation_status!"=="+" set "force_cpu_filters=1"
		if "!keep_aspect_ratio_status!"=="+" if "!keep_aspect_ratio_value!"=="yes" if "!video_resolution_status!"=="+" set "force_cpu_filters=1"
	)
	set "vf_chain="
	if "!video_rotation_status!"=="+" (
		set "vf_chain=transpose=!video_rotation_value!"
	)
	rem D4. Масштабирование
	if "!video_resolution_status!"=="+" (
		for /f "tokens=1,2 delims=x" %%a in ("!video_resolution_value!") do set "res_w=%%a" & set "res_h=%%b"
		rem scale-фильтр по типу GPU; при force_cpu — обычный CPU scale
		set "scale_filter=scale"
		if not defined force_cpu_filters (
			if "!hw_accel_type!"=="nvidia" set "scale_filter=scale_cuda"
			if "!hw_accel_type!"=="intel" set "scale_filter=scale_qsv"
		)
		rem keep_ar предвычисляем — иначе else-binding отключал бы scale при статусе "-"
		set "keep_ar=no"
		if "!keep_aspect_ratio_status!"=="+" if "!keep_aspect_ratio_value!"=="yes" set "keep_ar=yes"
		rem keep_ar=yes: только CPU scale+pad. С GPU сюда приходит force_cpu_filters,
		rem см. выше, поэтому scale_cuda/scale_qsv с decrease здесь не бывает — не дыра.
		if "!keep_ar!"=="yes" (
			if defined vf_chain (set "vf_chain=!vf_chain!,scale=trunc(min(!res_w!\,!res_h!*dar)/2)*2:trunc(min(!res_h!\,!res_w!/dar)/2)*2,setsar=1,pad=!res_w!:!res_h!:(ow-iw)/2:(oh-ih)/2") else (set "vf_chain=scale=trunc(min(!res_w!\,!res_h!*dar)/2)*2:trunc(min(!res_h!\,!res_w!/dar)/2)*2,setsar=1,pad=!res_w!:!res_h!:(ow-iw)/2:(oh-ih)/2")
		) else (
			if defined vf_chain (set "vf_chain=!vf_chain!,!scale_filter!=!res_w!:!res_h!,setsar=1") else (set "vf_chain=!scale_filter!=!res_w!:!res_h!,setsar=1")
		)
	)
	set "vf_speed="
	if "!playback_speed_status!"=="+" if not "!playback_speed_value!"=="1.0" set "vf_speed=setpts=PTS/!playback_speed_value!"
	rem Hwdownload: если в цепочке есть CPU-фильтр на GPU-кадрах — скачиваем кадры
	rem в системную память — иначе ffmpeg: "filter not supported on hardware frames".
	rem Per-element (паритет с .sh/.ps1): hwdownload нужен при наличии CPU-фильтра —
	rem transpose= или plain scale=, а scale_cuda=/scale_qsv=/setpts= — GPU-safe.
	rem Поиск — в самой оболочке, без «echo … | findstr»: дочерний cmd конвейера
	rem разбирал цепочку заново, и «&» из [video] rotation/resolution исполнялся.
	rem Обычный for бьёт цепочку по «,» и «=»: имя фильтра — отдельный токен, и
	rem «scale» не совпадает со «scale_cuda».
	if "!use_hw_accel!"=="yes" if defined vf_chain (
		set "_cpu_vf="
		for %%e in (!vf_chain!) do (
			if /i "%%e"=="transpose" set "_cpu_vf=1"
			if /i "%%e"=="scale" set "_cpu_vf=1"
		)
		if defined _cpu_vf set "vf_chain=hwdownload,format=nv12,!vf_chain!"
	)
	rem Формирование codec-строки
	if defined set_video_codec (set "set_video_codec_arg=-c:v !set_video_codec!") else (set "set_video_codec_arg=")
	rem C2. Настройки GPU: NVIDIA / Intel
	set "gpu_args="
	if "!use_hw_accel!"=="yes" (
		if "!gpu_preset_status!"=="+" set "gpu_args=!gpu_args! -preset !gpu_preset_value!"
		if "!hw_accel_type!"=="nvidia" (
			if "!gpu_tune_status!"=="+" set "gpu_args=!gpu_args! -tune !gpu_tune_value!"
			if "!gpu_rc_status!"=="+" set "gpu_args=!gpu_args! -rc !gpu_rc_value!"
		)
	)
	rem Флаг качества по РЕШЁННОМУ энкодеру, а не по use_hw_accel: nvenc/qsv отвергают -crf.
	rem При codec=*_nvenc/*_qsv с выключенным hw_accel всё равно нужен -cq/-global_quality.
	set "crf_args="
	if "!video_quality_status!"=="+" (
		set "crf_args=-crf !video_quality_value!"
		if "!set_video_codec:~-6!"=="_nvenc" set "crf_args=-cq !video_quality_value!"
		if "!set_video_codec:~-4!"=="_qsv" set "crf_args=-global_quality !video_quality_value!"
		rem AMF не имеет одиночного -qp: constant-quality = режим cqp + -qp_i/-qp_p/-qp_b.
		rem Прежний общий `-qp N` ffmpeg отвергал ("Unrecognized option qp") — AMF-файл падал.
		if "!set_video_codec:~-4!"=="_amf" set "crf_args=-rc cqp -qp_i !video_quality_value! -qp_p !video_quality_value! -qp_b !video_quality_value!"
	)
	rem Имя muxer для -f: mkv/ts — расширения файла, а не имена форматов ffmpeg.
	rem Расширение выходного файла не меняется, только аргумент -f.
	set "muxer_out=!format_files_out!"
	if "!format_files_out!"=="mkv" set "muxer_out=matroska"
	if "!format_files_out!"=="ts" set "muxer_out=mpegts"
	set "video_settings=-f !muxer_out! !set_video_codec_arg! !set_video_number_frames! !gpu_args! !crf_args!"
)

rem D6. Скорость воспроизведения (аудио)
set "af_chain="
rem atempo поддерживает диапазон 0.5-2.0. Для значений вне диапазона строится каскад
rem (atempo=2.0,atempo=2.0,... или atempo=0.5,...) через целочисленную milli-арифметику
rem в подпрограмме :build_atempo (у CMD нет float-math). In-range — значение напрямую.
rem F15. :build_atempo возвращает errorlevel 1 на невалидной скорости (0/отрицательная/
rem нечисловая/>100) — иначе каскад зациклился бы навсегда. Это предпусковая ошибка.
if "!playback_speed_status!"=="+" if not "!playback_speed_value!"=="1.0" (
	call :build_atempo "!playback_speed_value!"
	if errorlevel 1 (
		echo.
		echo [ОШИБКА] playback_speed должен быть числом в диапазоне 0 ^< speed ^<= 100 ^(получено: '!playback_speed_value!'^)
		echo.
		pause
		exit /b 1
	)
)

rem D5. Нормализация звука
if "!audio_normalize_status!"=="+" (
	rem /i — без учёта регистра, как .sh/.ps1.
	if /i "!audio_normalize_value!"=="loudnorm" (
		if defined af_chain (set "af_chain=!af_chain!,loudnorm=I=-16:TP=-1.5:LRA=11") else (set "af_chain=loudnorm=I=-16:TP=-1.5:LRA=11")
	)
	if /i "!audio_normalize_value!"=="dynaudnorm" (
		if defined af_chain (set "af_chain=!af_chain!,dynaudnorm") else (set "af_chain=dynaudnorm")
	)
	rem Иное значение молча не делало ничего. Паритет с .sh и .ps1.
	if /i not "!audio_normalize_value!"=="loudnorm" if /i not "!audio_normalize_value!"=="dynaudnorm" echo [ПРЕДУПРЕЖДЕНИЕ] Неизвестное значение [audio] normalize = '!audio_normalize_value!' ^(ожидается loudnorm или dynaudnorm^). Нормализация звука не применяется.
)

set "audio_settings=!set_audio_codec! !set_audio_number_channels! !set_audio_bitrate! !set_audio_sampling_rate!"
set "thread_args=-threads !threads!"
rem Пробелы вокруг элементов снимаются ДО сборки маски: `format_files_in = mp4, avi` —
rem обычная запись через запятую с пробелом, и без этого маска становилась
rem "*.mp4 *. avi": шаблон "*. avi" в for /r захватывает файлы БЕЗ расширения, а avi
rem не подхватывается вовсе. PS1 триммил, SH и CMD — нет; один config.ini обрабатывал
rem разные наборы файлов на разных платформах. Схлопываем ", " и " ," в ",".
set "_ffi=%format_files_in%"
:_ffi_trim
if not "!_ffi: ,=,!"=="!_ffi!" (set "_ffi=!_ffi: ,=,!" & goto :_ffi_trim)
if not "!_ffi:, =,!"=="!_ffi!" (set "_ffi=!_ffi:, =,!" & goto :_ffi_trim)
if not "!_ffi:~0,1!"==" " goto :_ffi_trimmed
set "_ffi=!_ffi:~1!"
goto :_ffi_trim
:_ffi_trimmed
if "!_ffi:~-1!"==" " (set "_ffi=!_ffi:~0,-1!" & goto :_ffi_trimmed)
set "format_files_in_pattern=*.!_ffi:,= *.!"

rem --- F8. Кодек субтитров для режима meta зависит от контейнера ---
rem mov_text живёт только в mp4/mov; mkv -> srt, webm -> webvtt. Раньше всегда mov_text.
set "sub_meta_codec=mov_text"
if "!format_files_out!"=="mkv" set "sub_meta_codec=srt"
if "!format_files_out!"=="webm" set "sub_meta_codec=webvtt"

rem --- Подпись настроек для manifest ---
rem Manifest обязан устаревать при смене ЛЮБОЙ настройки, определяющей содержимое
rem выхода. Иначе прогон с другим контейнером/кодеком/фильтрами увидит «complete» от
rem прошлого прогона и пропустит файл, так и не создав запрошенный результат. Число
rem потоков и overwrite сюда не входят: они влияют на то, КАК считается выход, а не на
rem то, каким он получится. Состав полей — паритет с SH/PS1; побайтового совпадения
rem строки между платформами не требуется: чужая подпись просто вызовет перекодирование.
rem Разделитель '|' безопасен: подпись всегда раскрывается через !var! (отложенное
rem раскрытие идёт ПОСЛЕ разбора строки, поэтому '|' не станет оператором конвейера).
rem [video] bitrate входит в подпись ОТДЕЛЬНО: он собирается per-file (потолок по
rem исходному битрейту), поэтому в video_settings его нет. Без него смена
rem bitrate = +3000 на +1500 не устаревала manifest, и весь пакет отвечал
rem "Обработано: 0, Пропущено: N" без единого вызова ffmpeg.
for %%V in (video_settings audio_settings) do (
	set "_args=!%%V!"
	for /l %%N in (1,1,6) do if defined _args set "_args=!_args:  = !"
	if "!_args:~0,1!"==" " set "_args=!_args:~1!"
	if "!_args:~-1!"==" " set "_args=!_args:~0,-1!"
	set "_sig_%%V=!_args!"
)
set "settings_sig=!_sig_video_settings!|!_sig_audio_settings!|!vf_chain!|!af_chain!|!format_files_out!|!sub_meta_codec!|!video_subtitles!|!subtitles_style!|!start_coding!|!length_coding!|!split_by_silence!|!video_bitrate!"

rem --- F8. Предпусковая проверка совместимости контейнера и кодеков ---
rem Несовместимую пару (webm + libx264/aac) отклоняем ДО пакета с понятной причиной.
if not "%audio_only%"=="yes" if not "%copy_codecs%"=="yes" if not "%merge_files%"=="yes" if not "%create_frame%"=="yes" if not "%extract_audio_copy%"=="yes" if "!format_files_out!"=="webm" (
	set "_vc_ok="
	if not defined set_video_codec set "_vc_ok=1"
	for %%c in (libvpx libvpx-vp9 vp8 vp9 av1_nvenc av1_qsv libsvtav1 libaom-av1) do if /i "!set_video_codec!"=="%%c" set "_vc_ok=1"
	rem Смотрим на РЕАЛЬНО сформированный аргумент, а не на значение из конфига: при
	rem `codec = -aac` статус '-', set_audio_codec пуст и -c:a в ffmpeg не передаётся
	rem вовсе — контейнер выберет дефолт сам, отклонять такую конфигурацию не за что.
	rem Подстановку делаем ТОЛЬКО для непустой переменной: `!undefined:-c:a =!` в CMD
	rem раскрывается в литерал `-c:a =`, а не в пустую строку — и отключённый кодек
	rem снова отклонялся бы, теперь ещё и с мусорным именем в сообщении.
	set "_eff_ac="
	if defined set_audio_codec set "_eff_ac=!set_audio_codec:-c:a =!"
	set "_ac_ok="
	if not defined _eff_ac set "_ac_ok=1"
	for %%c in (libopus opus libvorbis vorbis) do if /i "!_eff_ac!"=="%%c" set "_ac_ok=1"
	if not defined _vc_ok (
		echo.
		echo [ОШИБКА] WebM не поддерживает видеокодек '!set_video_codec!' — нужен VP8/VP9/AV1.
		echo          Смените [video] codec или [video] container.
		echo.
		pause
		exit /b 1
	)
	if not defined _ac_ok (
		echo.
		echo [ОШИБКА] WebM не поддерживает аудиокодек '!_eff_ac!' — нужен Opus/Vorbis.
		echo          Смените [audio] codec или [video] container.
		echo.
		pause
		exit /b 1
	)
)

rem --- J2. Счётчики ---
set total_ok=0
set total_fail=0
set total_skip=0
rem Засекаем время через временный файл (чч:мм:сс)
set "start_hh=%time:~0,2%"
set "start_mm=%time:~3,2%"
set "start_ss=%time:~6,2%"
rem %time% при часе <10 даёт пробел (" 9") → set /a octal-ошибка; пробел→0, затем
rem приём "префикс 1, минус 100" против октальной трактовки ведущих нулей.
set "start_hh=%start_hh: =0%"
set "start_mm=%start_mm: =0%"
set "start_ss=%start_ss: =0%"
set /a "start_total_sec=(1%start_hh%-100)*3600+(1%start_mm%-100)*60+(1%start_ss%-100)"

rem --- Детект имён файлов с '!' (delayed expansion их повреждает; % и ! одновременно
rem     в CMD не удержать). Предупреждаем ДО запуска — иначе такой файл молча падает с
rem     искажённым путём. Для merge-режима не нужно (там enum через PowerShell). ---
if not "%merge_files%"=="yes" call :warn_bang_names

rem F-modes. Спецрежимы (merge/extract/frame/copy/audio) взаимоисключающи: при нескольких
rem включённых часть опций молча игнорируется. Называем эффективный режим по приоритету
rem merge>extract>frame>copy>audio и ЯВНО предупреждаем о проигнорированных.
set "_active_modes="
if "%merge_files%"=="yes"        set "_active_modes=!_active_modes! merge"
if "%extract_audio_copy%"=="yes" set "_active_modes=!_active_modes! extract"
if "%create_frame%"=="yes"       set "_active_modes=!_active_modes! frame"
if "%copy_codecs%"=="yes"        set "_active_modes=!_active_modes! copy"
if "%audio_only%"=="yes"         set "_active_modes=!_active_modes! audio"
if defined _active_modes (
	for /f "tokens=1,2*" %%a in ("!_active_modes!") do if not "%%b"=="" (
		echo [WARN] Включено несколько взаимоисключающих режимов ^(!_active_modes! ^). Активен "%%a" по приоритету merge^>extract^>frame^>copy^>audio; остальные проигнорированы.
		call :log_msg "WARN" "Несколько взаимоисключающих режимов (!_active_modes!): активен %%a, остальные проигнорированы"
	)
)

rem --- Зависимость от PowerShell (задокументирована в docs/constraints.md) ---
rem Три участка .cmd-платформы требуют PowerShell: карта коллизий ниже, выбор имени
rem цели в merge-ветке и сортировка concat-списка. Своих хеш-таблиц и надёжной
rem сортировки путей у CMD нет. Проверяем доступность ОДИН раз, чтобы отличать
rem «PowerShell недоступен» от «файлов нет» (раньше merge печатал «Нет файлов для
rem объединения» — сообщение, прямо противоречащее реальности).
set "_ps_ok="
powershell -NoProfile -Command "exit 0" >nul 2>&1
if not errorlevel 1 set "_ps_ok=1"

rem Пути и значения config.ini уходят в PowerShell-однострочники. Раньше они
rem подставлялись ТЕКСТОМ внутри одинарных кавычек ($src='%folder_sources%'), поэтому
rem путь с апострофом (D:\it's video) рвал PS-строку: в лучшем случае синтаксическая
rem ошибка и пустой результат, в общем случае — исполнение произвольного PowerShell из
rem значения config.ini. Передаём через переменные окружения: PowerShell читает их как
rem данные, разбора кавычек не происходит вовсе.
set "FFCONV_SRC=%folder_sources%"
for %%I in ("%folder_destination%") do set "FFCONV_DST=%%~fI"
set "FFCONV_EXTS=!_ffi!"
set "FFCONV_FMT_OUT=%format_files_out%"
set "FFCONV_SAVE_OLD=%save_old_extension%"
set "FFCONV_COPY_CODECS=%copy_codecs%"
set "FFCONV_PART_SUFFIX=%part_suffix_known%"
set "FFCONV_LENGTH_PARTS=no"
if "!length_coding_status!"=="+" if not "!start_coding_status!"=="+" set "FFCONV_LENGTH_PARTS=yes"

rem F-collision-map. Два РАЗНЫХ входа могут претендовать на ОДИН выход: при
rem save_old_extension=no имена movie.avi и movie.mp4 оба дают movie.mp4. Раньше это
rem обнаруживалось только по факту — второй файл молча затирал результат первого.
rem Считаем карту выходов ДО кодирования; вся конфликтующая группа помечается FAIL
rem (тот же контракт, что и у F12 «выход == вход»).
rem
rem Группировка сделана через PowerShell, как и выбор имени в merge-ветке ниже: своих
rem хеш-таблиц у CMD нет, а sort+findstr на путях с пробелами ненадёжен.
rem
rem Режимы merge (один выход), extract (расширение известно только после probe) и
rem frame (выход — каталог) сюда не попадают: там формула выхода другая.
set "_col_file="
if not "%merge_files%"=="yes" if not "%extract_audio_copy%"=="yes" (
	set "_col_file=%TEMP%\ffconv_col_%RANDOM%%RANDOM%.txt"
	rem ВАЖНО: между парой \" CMD считает текст ВНЕ кавычек (он видит только сами "),
	rem поэтому любые ( ) в этом участке закрыли бы скобочный блок и дали
	rem «was unexpected at this time». Суффикс кладём в простую переменную $sfx —
	rem подстановка $(...) внутри \"...\" здесь недопустима.
	rem Источник — корень диска (D:\): ведущий '\' подпапки возвращается, как в :process_file.
	rem При length длинный movie и короткий movie (part.N) могут делить выход.
	rem Проверяем непосредственного родителя; соседние part.N без movie безопасны.
	powershell -NoProfile -Command "$e=$env:FFCONV_EXTS.Split(','); $src=(Get-Item -LiteralPath $env:FFCONV_SRC).FullName; $dst=$env:FFCONV_DST.TrimEnd('\'); $sfx=$env:FFCONV_PART_SUFFIX; $keys=@(Get-ChildItem -LiteralPath $src -Recurse -File | Where-Object { (-not $env:dest_inside_source -or -not (Test-Path -LiteralPath $env:FFCONV_DST) -or -not $_.FullName.StartsWith((Get-Item -LiteralPath $env:FFCONV_DST).FullName.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) -and $e -contains $_.Extension.TrimStart('.') -and -not $_.Name.StartsWith('.ffconv-partial-') } | ForEach-Object { $dir = ($_.DirectoryName + '\') -replace [regex]::Escape($src), ''; if ($src.EndsWith('\') -and -not $dir.StartsWith('\')) { $dir = '\' + $dir }; $n = if ($env:FFCONV_SAVE_OLD -eq 'yes') { $_.Name } else { $_.BaseName }; $f = if ($env:FFCONV_COPY_CODECS -eq 'yes') { $_.Extension.TrimStart('.') } else { $env:FFCONV_FMT_OUT }; if ($env:create_frame -eq 'yes') { ($dst+$dir+$n).ToLowerInvariant() } else { (\"$dst$dir$n$sfx.$f\").ToLowerInvariant() } }); $map=@{}; $bad=@{}; foreach($k in $keys) { if($map.ContainsKey($k)) { $bad[$k]=1 }; $map[$k]=1 }; if($env:FFCONV_LENGTH_PARTS -eq 'yes') { foreach($k in $keys) { $ext=[IO.Path]::GetExtension($k); $stem=$k.Substring(0,$k.Length-$ext.Length); $parent=[regex]::Replace($stem,' \(part\.(?:[1-9][0-9]{0,2}|1000)\)$','')+$ext; if($parent -cne $k -and $map.ContainsKey($parent)) { $bad[$k]=1; $bad[$parent]=1 } } }; $bad.Keys" > "!_col_file!" 2>nul
	if not exist "!_col_file!" (
		rem PowerShell недоступен — карту построить нечем. Явно говорим об этом, а не
		rem делаем вид, что конфликтов нет.
		echo [WARN] Не удалось построить карту конфликтов выходов ^(нужен PowerShell^) — проверка пропущена.
		set "_col_file="
	) else (
		for %%Z in ("!_col_file!") do if %%~zZ GTR 0 (
			echo [WARN] Конфликт выходов: проверяю готовность файлов по манифестам.
			echo        Включите save_old_extension=yes либо разнесите файлы по папкам. Спорные выходы:
			type "!_col_file!"
			call :log_msg "WARN" "Обнаружены конфликты выходов, проверяю готовность"
		)
	)
)

rem --- Основная логика ---
if "%merge_files%"=="yes" (
	rem F10. Имя выхода — первый файл в порядке склейки: код символа полного пути с
	rem "/" вместо "\" (байты UTF-8, как LC_ALL=C sort -z в .sh и Get-InputPathOrder в .ps1).
	rem Конвейер PowerShell стоит ВНУТРИ двойных кавычек, и каретка перед "|" там —
	rem литерал: PowerShell получал "^|", падал, и merge всегда отвечал «Нет файлов».
	for /f "delims=" %%f in ('powershell -NoProfile -Command "$e=$env:FFCONV_EXTS.Split(','); $f=@(Get-ChildItem -LiteralPath $env:FFCONV_SRC -Recurse -File | Where-Object { (-not $env:dest_inside_source -or -not (Test-Path -LiteralPath $env:FFCONV_DST) -or -not $_.FullName.StartsWith((Get-Item -LiteralPath $env:FFCONV_DST).FullName.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) -and $e -contains $_.Extension.TrimStart('.') -and -not $_.Name.StartsWith('.ffconv-partial-') }); if ($f.Count) { $k=[string[]]@($f | ForEach-Object { [BitConverter]::ToString([Text.Encoding]::UTF8.GetBytes($_.FullName.Replace('\','/'))) }); [Array]::Sort([Array]$k, [Array]$f, [System.Collections.IComparer][StringComparer]::Ordinal); $f[0].Name }" 2^>nul') do set "fname=%%f"
	if not defined fname (
		rem Два разных случая, и раньше они путались: без PowerShell имя цели вычислить
		rem нечем, а печаталось «Нет файлов для объединения» — прямая ложь о состоянии FS.
		if not defined _ps_ok (
			echo [FAIL] Объединение невозможно: недоступен PowerShell ^(нужен для выбора имени цели и сортировки concat-списка^)& call :log_msg "FAIL" "Объединение невозможно: недоступен PowerShell"
			set /a "total_fail+=1"
		) else (
			echo [WARN] Нет файлов для объединения в "%folder_sources%"
		)
	) else (
		set "_any_input=1"
		rem F7. overwrite_existing=yes → сливаем даже при существующем выходе.
		set "_do_merge="
		if "%overwrite_existing%"=="yes" set "_do_merge=1"
		if not exist "%folder_destination%\!fname!" set "_do_merge=1"
		rem Цель существует, а перезапись выключена — это ПРОПУСК, и он обязан быть
		rem назван: раньше ветки не было вовсе и сводка показывала 0/0/0 без причины.
		if not defined _do_merge (
			echo [SKIP] Объединение пропущено: "%folder_destination%\!fname!" уже существует ^(overwrite_existing = no^)& call :log_msg "SKIP" "Объединение пропущено: цель уже существует"
			set /a "total_skip+=1"
		)
		if defined _do_merge (
			set "full_path=%temp%\ffconcat_!random!!random!.tmp"
			rem Шаг 1: сырые пути в UTF-16 (Unicode-имена). Шаг 2: PowerShell оборачивает в
			rem concat-формат и экранирует апостроф в имени (паритет с .sh/.ps1).
			cmd /u /c "(for /r "%folder_sources%" %%a in (%format_files_in_pattern%) do @echo %%a)" > "!full_path!.u16"
			rem Пути temp-файлов тоже уходят через окружение: %TEMP% содержит имя
			rem пользователя, а апостроф в нём (C:\Users\<user>'s name\...) рвал PS-строку.
			rem Здесь же отсекаются каталоги вида "season.mp4" (for /r перечисляет и их —
			rem паритет с -type f в SH) и недобитые .ffconv-partial-* прошлого прогона.
			set "FFCONV_CONCAT=!full_path!"
			set "FFCONV_CONCAT_U16=!full_path!.u16"
			powershell -NoProfile "$l=@((Get-Content -Encoding unicode -LiteralPath $env:FFCONV_CONCAT_U16) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) -and (-not $env:dest_inside_source -or -not (Test-Path -LiteralPath $env:FFCONV_DST) -or -not (Get-Item -LiteralPath $_).FullName.StartsWith((Get-Item -LiteralPath $env:FFCONV_DST).FullName.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) -and -not ([System.IO.Path]::GetFileName($_)).StartsWith('.ffconv-partial-') }); $k=[string[]]@($l | ForEach-Object { [BitConverter]::ToString([Text.Encoding]::UTF8.GetBytes($_.Replace('\','/'))) }); [Array]::Sort([Array]$k, [Array]$l, [System.Collections.IComparer][StringComparer]::Ordinal); [System.IO.File]::WriteAllLines($env:FFCONV_CONCAT, @($l | ForEach-Object { 'file ''' + ($_ -replace '''','''\''''') + '''' }))"
			rem Мержим в соседний temp, а не сразу поверх цели. Прежний вызов шёл без -y на
			rem существующий файл: ffmpeg спрашивал «File exists. Overwrite? [y/N]» и висел,
			rem ожидая stdin, которого в batch/GUI нет. А упавший мерж оставлял partial под
			rem именем цели, и следующий запуск принимал его за готовый результат. Имя temp —
			rem ПРЕФИКС: расширение обязано сохраниться, иначе ffmpeg без выходного -f
			rem (здесь -f задаёт формат ВХОДА concat) не выведет muxer и упадёт.
			set "_merge_target=%folder_destination%\!fname!"
			set "_merge_tmp=%folder_destination%\.ffconv-partial-!fname!"
			rem F-merge-inplace. Цель не может совпасть ни с одним входом (dest == source):
			rem мерж затёр бы источник собой, а следующий прогон задублировал бы результат.
			rem %%~fI/%%~fa канонизируют путь; на Windows сверяем без учёта регистра.
			set "_ct="
			for %%I in ("!_merge_target!") do set "_ct=%%~fI"
			set "_merge_collision="
			for /r "%folder_sources%" %%a in (%format_files_in_pattern%) do (
				if not defined dest_inside_source if /i "%%~fa"=="!_ct!" set "_merge_collision=1"
			)
			if defined _merge_collision (
				echo [FAIL] Объединение отклонено: результат "!_merge_target!" совпадает с одним из входов - задайте другой destination& call :log_msg "FAIL" "Объединение отклонено: результат совпадает с одним из входов"
				set /a "total_fail+=1"
				del "!full_path!" "!full_path!.u16" 2>nul
			) else if "%dry_run%"=="yes" (
				echo [DRY-RUN] "!ffmpeg!" -hide_banner -nostdin -loglevel error -strict -2 -f concat -safe 0 -i "!full_path!" -c copy -map 0 -y "!_merge_tmp!"
				del "!full_path!" "!full_path!.u16" 2>nul
			) else (
				echo [INFO] Объединение файлов& call :log_msg "INFO" "Объединение файлов"
				if exist "!_merge_tmp!" del "!_merge_tmp!" 2>nul
				"!ffmpeg!" -hide_banner -nostdin -loglevel error -strict -2 -f concat -safe 0 -i "!full_path!" -c copy -map 0 -y "!_merge_tmp!" 2>"!_merge_tmp!.errors"
				set "_merge_rc=!errorlevel!"
				type "!_merge_tmp!.errors" 1>&2
				findstr /i /l /c:"partial file" /c:"Impossible to open" /c:"Error during demuxing" /c:"Packet corrupt" /c:"Error demuxing" "!_merge_tmp!.errors" >nul && set "_merge_rc=1"
				del "!_merge_tmp!.errors" 2>nul
				rem rc=0 сам по себе не гарантирует читаемый контейнер — валидируем тем же
				rem `-f null -`, что и обычные выходные файлы, и только потом подменяем цель.
				set "_merge_ok="
				if "!_merge_rc!"=="0" (
					if exist "!_merge_tmp!" (
						"!ffmpeg!" -nostdin -v error -i "!_merge_tmp!" -f null - >nul 2>&1
						if "!errorlevel!"=="0" set "_merge_ok=1"
					)
				)
				if defined _merge_ok (
					rem F-rename. Результат move проверяем: молчаливый провал (цель заблокирована,
					rem нет места) иначе выдал бы отсутствующий результат за успех.
					move /y "!_merge_tmp!" "!_merge_target!" >nul 2>&1
					if errorlevel 1 (
						echo [FAIL] Объединение файлов: не удалось опубликовать результат& call :log_msg "FAIL" "Объединение файлов: rename не удался"
						if exist "!_merge_tmp!" del "!_merge_tmp!" 2>nul
						set /a "total_fail+=1"
					) else (
						echo [OK] Объединение файлов& call :log_msg "OK" "Объединение файлов"
						set /a "total_ok+=1"
					)
				) else (
					echo [FAIL] Объединение файлов& call :log_msg "FAIL" "Объединение файлов"
					if exist "!_merge_tmp!" del "!_merge_tmp!" 2>nul
					set /a "total_fail+=1"
				)
				del "!full_path!" "!full_path!.u16" 2>nul
			)
		)
	)
) else (
	for /r "%folder_sources%" %%a in (%format_files_in_pattern%) do (
		rem Флаг «вход был» — про НАЛИЧИЕ входов, а не про счётчики: при dry_run те
		rem остаются нулевыми, и сообщение о пустом прогоне срабатывало бы ложно.
		set "_any_input=1"
		set "pf_full=%%~fa" & set "pf_dp=%%~dpa" & set "pf_n=%%~na" & set "pf_nx=%%~nxa" & set "pf_x=%%~xa"
		call :process_file
	)
)
goto :after_files

rem --- Обработка одного файла; вызывается из for /r выше.
rem Вход: pf_full/pf_dp/pf_n/pf_nx/pf_x — полный путь и его компоненты (через
rem переменные, не аргумент: call %~1 повторно раскрывает %-expansion и съедает
rem литеральные % в имени файла, например "50% off.mp4" -> "50 off.mp4").
rem Тело вынесено из блока for: label внутри скобочного блока ломает парсер CMD,
rem а goto из тела for обрывал бы перечисление файлов. Счётчики total_* общие.
:process_file
		set "full_path=!pf_full!"
		rem Каталог, чьё имя оканчивается на расширение из format_files_in ("season.mp4"),
		rem попадает в перечисление for /r наравне с файлами: ffmpeg падал на нём лишним
		rem FAIL, а его «выход» — обычный файл — занимал имя, под которым должен быть
		rem создан каталог зеркала. Паритет с -type f (SH) и Get-ChildItem -File (PS1).
		if exist "!full_path!\" exit /b
		rem Недобитый temp прерванного прогона подпадает под маску *.mp4 и в in-place
		rem режиме (destination == source) становился входом следующего запуска.
		if /i "!pf_nx:~0,16!"==".ffconv-partial-" exit /b
		rem F-collision. Файл внутри каталога назначения — наш собственный выход
		rem (dest строго внутри source). Пропускаем, иначе перекодируем по кругу.
		if defined dest_inside_source (
			rem S16. canon_dst - короткая форма; файл существует, %%~sf сводит и его.
			for %%I in ("!full_path!") do set "_pf_short=%%~sfI"
			set "_pf_probe=!_pf_short:%canon_dst%\=!"
			if not "!_pf_probe!"=="!_pf_short!" (
				echo [SKIP] внутри каталога назначения - собственный выход: !pf_nx!
				call :log_msg "SKIP" "внутри каталога назначения: !full_path!"
				exit /b
			)
		)
		set "file_path=!pf_dp!"
		rem F32. Два РАЗНЫХ имени, их нельзя смешивать:
		rem   input_stem — имя источника без расширения (pf_n); по нему ищутся sidecar-субтитры;
		rem   file_name  — базовое имя ВЫХОДА (при save_old_extension=yes несёт расширение
		rem                источника, чтобы movie.avi -> movie.avi.mp4).
		rem Раньше переменная была одна: при save_old_extension=yes она становилась
		rem "movie.mp4", и sidecar искался как "movie.mp4.srt" вместо "movie.srt" —
		rem burn/meta молча пропускались.
		set "input_stem=!pf_n!"
		set "file_name=!pf_n!"
		if "%save_old_extension%"=="yes" (set "file_name=!pf_nx!")

		set "file_path=!file_path:%folder_sources%=!"
		rem Корень диска (source = D:\) norm_folder оставляет с '\', и вычитание съедало
		rem ведущий разделитель: выход уезжал в "D:\outsub\movie.mp4". Возвращаем его —
		rem как _src_prefix_len в .sh и DirectoryName + '\' карты коллизий.
		if "%folder_sources:~-1%"=="\" set "file_path=\!file_path!"
		call set "file_path=!file_path:%%=%%%%!"
		rem D7. Dry-run только печатает команды — каталоги зеркала не создаём. Иначе
		rem «безопасный» прогон оставлял дерево пустых подпапок в destination (и маскировал
		rem ошибки в самом пути: пользователь видел созданный каталог и считал путь верным).
		if not "%dry_run%"=="yes" if not exist "%folder_destination%!file_path!" md "%folder_destination%!file_path!"

		rem --- I. Извлечение аудио без перекодирования ---
		if "%extract_audio_copy%"=="yes" (
			set "_extract_probe=!full_path!"
			call :get_extract_extension
			set "_expected_ax=!audio_ext!"
			if not "%save_old_extension%"=="yes" call :check_extract_collision
			set "audio_ext=!_expected_ax!"
			if defined _extract_collision (
				echo [FAIL] !file_name!: конфликт выходов при извлечении аудио
				set /a "total_fail+=1"
				exit /b
			)
			set "out_audio=%folder_destination%!file_path!!file_name!.!audio_ext!"
			set "_ea_conflict="
			if exist "!out_audio!" call :protect_extract_source
			if defined _ea_conflict (
				echo [FAIL] !file_name!: выход совпадает с входом& call :log_msg "FAIL" "!file_name!: выход совпадает с входом"
				set /a "total_fail+=1"
				exit /b
			)
			if exist "!out_audio!\" (
				echo [FAIL] !file_name!: цель занята каталогом
				set /a "total_fail+=1"
				exit /b
			)
			if exist "!out_audio!" if not "%overwrite_existing%"=="yes" (
				set /a "total_skip+=1"
				exit /b
			)
			if "%dry_run%"=="yes" (
				echo [DRY-RUN] "!ffmpeg!" -hide_banner -nostdin -xerror -strict -2 -i "!full_path!" -map 0:a:0 -vn -c:a copy "!out_audio!" -y
				exit /b
			)
			set "_ea_tmp=%folder_destination%!file_path!.ffconv-partial-!random!!random!!random!.!audio_ext!"
			if exist "!_ea_tmp!" (
				echo [FAIL] !file_name!: временное имя занято
				set /a "total_fail+=1"
				exit /b
			)
			"!ffmpeg!" -hide_banner -nostdin -xerror -strict -2 -i "!full_path!" -map 0:a:0 -vn -c:a copy "!_ea_tmp!" -n 2>"!_ea_tmp!.errors"
			set "_ea_rc=!errorlevel!"
			type "!_ea_tmp!.errors" 1>&2
			findstr /i /l /c:"partial file" /c:"Impossible to open" /c:"Error during demuxing" /c:"Packet corrupt" /c:"Error demuxing" "!_ea_tmp!.errors" >nul && set "_ea_rc=1"
			del "!_ea_tmp!.errors" 2>nul
			if not exist "!_ea_tmp!" set "_ea_rc=1"
			for %%Z in ("!_ea_tmp!") do if "%%~zZ"=="0" set "_ea_rc=1"
			if "!_ea_rc!"=="0" (
				move /y "!_ea_tmp!" "!out_audio!" >nul 2>&1
				set "_ea_rc=!errorlevel!"
			)
			if not "!_ea_rc!"=="0" (
				echo [FAIL] !file_name!& call :log_msg "FAIL" "!file_name!"
				if exist "!_ea_tmp!" del "!_ea_tmp!"
				set /a "total_fail+=1"
			) else if not exist "!_ea_tmp!" if exist "!out_audio!" (
				echo [OK] !file_name! -^> !out_audio!& call :log_msg "OK" "!file_name!"
				set /a "total_ok+=1"
			)
			exit /b
		)

		if "%create_frame%"=="yes" (
			set "frame_dir=%folder_destination%!file_path!!file_name!"
			set "frame_done=!frame_dir!\.frames_complete"
			if defined _col_file (
				for %%I in ("!frame_dir!") do set "_ft=%%~fI"
				set "_ft=!_ft:\=\\!"
				findstr /l /i /x /c:"!_ft!" "!_col_file!" >nul 2>&1 && (
					set /a "total_fail+=1"
					exit /b
				)
			)
			rem Шаблон image2: '%' из пути удваивается (как в .sh/.ps1), иначе «50% off»
			rem даёт «% o» в шаблоне, и ffmpeg отвергает его на каждом таком файле.
			set "frame_pat=!frame_dir!\!file_name!"
			set "frame_pat=!frame_pat:%%=%%%%!"
			rem Готовность каталога кадров — по маркеру завершения, а не по факту существования:
			rem прерванный прогон оставлял частичный каталог, который молча пропускался.
			set "_frame_skip="
			if exist "!frame_done!" if not "%overwrite_existing%"=="yes" (
				set "_expected="
				set /p "_expected="<"!frame_done!"
				set "_count=0"
				rem Считаем непрерывный ряд с 00001. Посторонний PNG не меняет готовность набора.
				for %%I in ("!frame_dir!\!file_name!_*.png") do (
					set /a "_next=_count+1"
					if !_next! lss 100000 (
						set "_next=0000!_next!"
						set "_next=!_next:~-5!"
					)
					if exist "!frame_dir!\!file_name!_!_next!.png" set /a "_count+=1"
				)
				if exist "!frame_dir!\!file_name!_00001.png" (
					if not defined _expected set "_frame_skip=1"
					if "!_expected!"=="!_count! 1" set "_frame_skip=1"
				)
			)
			if defined _frame_skip (
				set /a "total_skip+=1"
			) else (
				if "%dry_run%"=="yes" (
					echo [DRY-RUN] "!ffmpeg!" -hide_banner -nostdin -xerror -strict -2 -i "!full_path!" -r 1/1 "!frame_pat!_%%05d.png"
				) else (
					set "_fd_busy="
					if exist "!frame_dir!\" if not exist "!frame_done!" if not exist "!frame_dir!\.frames_partial" (
						for /f "delims=" %%e in ('dir /b /a "!frame_dir!" 2^>nul ^<nul') do set "_fd_busy=1"
					)
					set "_frame_work=%folder_destination%!file_path!.ffconv-partial-frames-!random!!random!!random!"
					if not defined _fd_busy (
						md "!_frame_work!" 2>nul
						if errorlevel 1 set "_fd_busy=1"
					)
					if defined _fd_busy (
						echo [FAIL] !file_name!: каталог кадров занят или недоступен: !frame_dir!
						set /a "total_fail+=1"
					) else (
						set "_frame_stage=!_frame_work!\!file_name!"
						set "_frame_stage=!_frame_stage:%%=%%%%!"
						"!ffmpeg!" -hide_banner -nostdin -xerror -strict -2 -i "!full_path!" -r 1/1 "!_frame_stage!_%%05d.png"
						set "_frame_ok="
						if "!errorlevel!"=="0" if exist "!_frame_work!\*.png" (
							if not exist "!frame_dir!\" md "!frame_dir!" 2>nul
							if exist "!frame_dir!\" call :publish_frames
						)
						if defined _frame_ok (
							echo [OK] Кадры: !full_path!& call :log_msg "OK" "Кадры: !full_path!"
							set /a "total_ok+=1"
						) else (
							echo [FAIL] !full_path!& call :log_msg "FAIL" "!full_path!"
							set /a "total_fail+=1"
						)
						if not exist "!_frame_work!\*.bak" rd /s /q "!_frame_work!"
					)
				)
			)
			exit /b
		)

		rem copy_codecs сохраняет исходный контейнер — расширение выхода берём из источника
		rem ДО проверки существования, иначе ищем .mp4 вместо, например, .avi.
		if "%copy_codecs%"=="yes" (
			set "current_format_out=!pf_x!"
			if defined current_format_out set "current_format_out=!current_format_out:~1!"
		) else (
			set "current_format_out=!format_files_out!"
		)

		rem F12. Выход не имеет права совпасть со входом. Проверка стоит ДО всего остального:
		rem Новый файл не должен заменить исходник, в том числе через псевдоним пути.
		rem Суффикс " (part.N)" коллизию снимает, поэтому заранее известный суффикс
		rem (part_suffix_known — режим [split] start) в сравнение включён. При [split] length
		rem число частей зависит от длительности и здесь ещё неизвестно, поэтому сверяем
		rem базовое имя — сознательный консерватизм: лучше отклонить файл, чем закодировать
		rem его поверх самого себя.
		rem S13. Сверяем короткую форму КАТАЛОГА плюс имя: %%~f не сводит длинное и
		rem 8.3-написание одного каталога, и destination в 8.3-форме каталога источника
		rem (или наоборот) совпадения не давал. %%~sf целиком не годится: у существующего
		rem файла он укорачивает и имя, у ещё не созданного выхода - нет. _canon_out
		rem остаётся полным путём: по нему сверяется карта коллизий ниже.
		for %%I in ("%folder_destination%!file_path!!file_name!!part_suffix_known!.!current_format_out!") do (set "_canon_out=%%~fI" & set "_f12_out=%%~sdpI%%~nxI")
		for %%I in ("!full_path!") do set "_f12_in=%%~sdpI%%~nxI"
		if /i "!_f12_out!"=="!_f12_in!" (
			echo [FAIL] !file_name!.!current_format_out!: выход совпадает с входом — файл пропущен& call :log_msg "FAIL" "!full_path!: выход совпадает с входом - файл пропущен (задайте другой destination, префикс или формат; при [split] length имя частей заранее неизвестно, поэтому in-place отклоняется)"
			set /a "total_fail+=1"
			goto :eof
		)

		rem D2. Выходы прошлого прогона по manifest этого входа удаляются ПОСЛЕ успеха всех
		rem частей (:purge_manifest_outputs после цикла), здесь только решается, нужно ли.
		rem Удаление до кодирования при провале оставляло пользователя без единого выхода.
		rem Старый manifest до конца цикла не перезаписывается - части дописываются в
		rem !_mf!.tmp, - поэтому список выходов читается из него же.
		set "_pg_do="
		if "%overwrite_existing%"=="yes" set "_pg_do=1"

		rem Прежний выход остаётся на месте до готовности нового.
		rem Нечитаемый результат можно перекодировать, но менять его можно лишь после успеха.
		set "_do_encode="
		if "%overwrite_existing%"=="yes" set "_do_encode=1"
		set "_existing_out=%folder_destination%!file_path!!file_name!!part_suffix_known!.!current_format_out!"
		if not "%overwrite_existing%"=="yes" if exist "!_existing_out!" (
			"!ffmpeg!" -nostdin -v error -i "!_existing_out!" -f null - >nul 2>&1
			if not "!errorlevel!"=="0" (
					echo [WARN] Битый файл будет заменён только после успешной обработки: !_existing_out!
					set "_do_encode=1"
			)
		)

		rem Готовность подтверждает manifest: state=complete + неизменившийся источник + все
		rem перечисленные выходы на месте. Раньше признаком готовности считалось наличие
		rem одной лишь `(part.1)` — если остальные части не создались (обрыв, падение,
		rem нехватка места), весь input молча пропускался, а хвост исходника терялся.
		if not defined _mf_root call :init_manifest_state
		if not defined _mf_root (
			echo [FAIL] Не удалось определить служебный каталог конвертера
			set /a "total_fail+=1"
			exit /b
		)
		set "_mf_dir=!_mf_root!!file_path!"
		set "_mf=!_mf_dir!.!file_name!.ffconv"
		set "_mf_legacy=%folder_destination%!file_path!.!file_name!.ffconv"
		if not exist "!_mf!" if defined _mf_legacy_root if exist "!_mf_legacy_root!!file_path!.!file_name!.ffconv" set "_mf_legacy=!_mf_legacy_root!!file_path!.!file_name!.ffconv"
		if not exist "!_mf!" if defined _mf_legacy_actual if exist "!_mf_legacy_actual!!file_path!.!file_name!.ffconv" set "_mf_legacy=!_mf_legacy_actual!!file_path!.!file_name!.ffconv"
		if not exist "!_mf!" if defined _mf_unexpanded if exist "!_mf_unexpanded!!file_path!.!file_name!.ffconv" set "_mf_legacy=!_mf_unexpanded!!file_path!.!file_name!.ffconv"
		set "_mf_header="
		if exist "!_mf_legacy!" for /f "usebackq delims=" %%H in ("!_mf_legacy!") do if not defined _mf_header set "_mf_header=%%H"
		if not "!_mf_header!"=="# ffconv-manifest v1" set "_mf_legacy="
		set "_mf_read=!_mf!"
		if not exist "!_mf!" if defined _mf_legacy set "_mf_read=!_mf_legacy!"
		for %%O in ("!_canon_out!") do set "_pg_dir=%%~sdpO"
		set "_file_sig=!settings_sig!|fmt=!current_format_out!|copy=%copy_codecs%"
		set "_sidecar="
		set "_sub_lang=rus"
		if "!video_subtitles_status!"=="+" if not "%copy_codecs%"=="yes" if not "%audio_only%"=="yes" call :resolve_sidecar
		set "_mf_complete="
		set "_mf_stale="
		if not "!overwrite_existing!"=="yes" call :manifest_is_complete
		if defined _mf_complete (
			if not "%dry_run%"=="yes" if not "!_mf_read!"=="!_mf!" call :migrate_legacy_manifest
			set /a "total_skip+=1"
			goto :eof
		)

		rem F-collision-map. Выход этого файла оспаривается другим входом (карта построена
		rem до кодирования). Обрабатывать нельзя: кто-то из группы затрёт чужой результат.
		rem Ключи в карте — в нижнем регистре, findstr /i снимает разницу регистра.
		if defined _col_file (
			rem FINDSTR разбирает обратные слеши даже с /l — шаблон требует удвоения.
			set "_canon_find=!_canon_out:\=\\!"
			findstr /l /i /x /c:"!_canon_find!" "!_col_file!" >nul 2>&1 && (
				echo [FAIL] !pf_nx!: конфликт выходов — файл пропущен& call :log_msg "FAIL" "!full_path!: конфликт выходов - файл пропущен"
				set /a "total_fail+=1"
				goto :eof
			)
		)
		if not exist "%folder_destination%!file_path!!file_name!!part_suffix_known!.!current_format_out!" set "_do_encode=1"
		if defined _do_encode (
				if not "%dry_run%"=="yes" (
					call :ensure_manifest_dir
					if errorlevel 1 (
						echo [FAIL] Не удалось создать служебный каталог: !_mf_dir!
						set /a "total_fail+=1"
						exit /b
					)
				)
				rem S11. overwrite_existing=no, но manifest этого входа обесценен - источник или
				rem настройки сменились - и файл всё-таки перекодируется: хвост прошлого прогона
				rem убирается так же, как при overwrite=yes (после успеха), - иначе новый
				rem [split] length с меньшим числом частей оставлял старые (part.k) рядом с
				rem новыми. Стоит внутри ветки кодирования: валидный выход при overwrite=no
				rem пропускается, и его соседей это правило не трогает. Паритет с .sh/.ps1.
				if defined _mf_stale set "_pg_do=1"
				rem P3. Один вызов ffmpeg -i на файл — раньше было 2: bitrate + Duration.
				rem ffmpeg печатает metadata в stderr → перенаправляем в файл, stdout → nul.
				set "_ff_info_tmp=%temp%\ffinfo_!random!!random!.txt"
				"!ffmpeg!" -nostdin -i "!full_path!" 1>nul 2>"!_ff_info_tmp!"
				rem Дорожки субтитров источника: при meta sidecar идёт за ними (-map 0 -map 1),
				rem и метка языка ставится на его номер, а не на первую встроенную дорожку.
				set "_src_subs=0"
				if "!video_subtitles_value!"=="meta" for /f "tokens=3" %%s in ('findstr /b /l /c:"    Stream #" /c:"  Stream #" /c:"Stream #" "!_ff_info_tmp!" ^<nul') do if "%%s"=="Subtitle:" set /a "_src_subs+=1"
				rem E4. Получение битрейта.
				rem Берём подстроку после "bitrate: " и первый токен — число кб/с; надёжнее
				rem позиционного tokens=6, который ломался при смене формата строки. Если ffmpeg
				rem вернёт N/A, токен будет не-числом → digit-check ниже отсекает, а fallback
				rem гарантирует, что -b:v всегда задан — иначе ffmpeg уйдёт в неограниченный битрейт.
				rem F25. Потолок = битрейт ИМЕННО видеопотока (`Stream #...: Video: ..., N kb/s`),
				rem а не контейнера (`Duration: ..., bitrate: N kb/s` = видео+аудио+overhead). Иначе
				rem запрос 1900 при видео 1808 всё равно поднимал видео до 1900. Fallback на
				rem контейнер (верхняя оценка) сопровождается WARN, а не выдаётся за битрейт видео.
				set "set_video_bitrate_final="
				if not "%audio_only%"=="yes" if "!video_bitrate_status!"=="+" if not "!video_quality_status!"=="+" (
					set "_src_cap="
					for /f "tokens=3,*" %%i in ('findstr /b /l /c:"    Stream #" /c:"  Stream #" /c:"Stream #" "!_ff_info_tmp!" ^<nul') do if "%%i"=="Video:" (
						set "_kbps_in=%%j"
						if not defined _src_cap call :kbps_from_line
					)
					if not defined _src_cap (
						for /f "delims=" %%i in ('findstr /b /l /c:"  Duration:" /c:"Duration:" "!_ff_info_tmp!" ^<nul') do (
							set "_br_line=%%i"
							set "_br_line=!_br_line:*bitrate: =!"
							for /f "tokens=1" %%j in ("!_br_line!") do set "_br_raw=%%j"
							set "_br_digits="
							for /f "delims=0123456789" %%n in ("!_br_raw!a") do set "_br_digits=%%n"
							if "!_br_digits!"=="a" set "_src_cap=!_br_raw!"
						)
						rem WARN печатается и в консоль: SH/PS1 делают это через log_msg, который
						rem пишет и на экран, а тут он уходил ТОЛЬКО в лог-файл — при enable_log=no
						rem предупреждения не видел никто.
						if defined _src_cap echo [WARN] !file_name!: битрейт видеопотока не сообщён, используется битрейт контейнера ^(!_src_cap!k^) — верхняя оценка
						if defined _src_cap call :log_msg "WARN" "!file_name!: битрейт видеопотока не сообщён, используется битрейт контейнера (!_src_cap!k) — верхняя оценка"
					)
					if defined _src_cap (
						if !_src_cap! lss !set_video_bitrate_orig! (set "set_video_bitrate_final=-b:v !_src_cap!k") else (set "set_video_bitrate_final=-b:v !set_video_bitrate_orig!k")
					)
					if not defined set_video_bitrate_final set "set_video_bitrate_final=-b:v !set_video_bitrate_orig!k"
				)

				if "%copy_codecs%"=="yes" (
					set "convert_settings=-c copy -map 0"
				) else (
					set "convert_settings=!video_settings! !set_video_bitrate_final! !audio_settings! -map_metadata 0"
				)

				rem Видео/аудио фильтры
				set "vf_args="
				set "current_vf=!vf_chain!"
				set "af_args="
				set "current_af=!af_chain!"
				rem База до per-part модификаций: subtitles burn / meta -map. Восстанавливается
				rem в начале каждой итерации цикла по частям, иначе значения накапливаются:
				rem для части 2 получится "base,subtitles=...,subtitles=..." и "-map 0 -map 1 -map 0 -map 1".
				set "_cs_base=!convert_settings!"
				set "_vf_base=!current_vf!"
				set "_af_base=!current_af!"

				set "_length_disabled="
				if "!length_coding_status!"=="+" (
					rem Парсинг Duration. Если ffmpeg вернёт "Duration: N/A" — бывает на потоках и
					rem повреждённых контейнерах — %%i будет нечисловым "N" → set /a даст 0
					rem или ошибку. Проверяем что результат цифровой; иначе duration=0, и split
					rem пропускается, файл обрабатывается целиком.
					set "x=" & set "y=" & set "z=" & set "frac="
					for /f "tokens=2,3,4,5 delims=:., " %%i in ('findstr /b /l /c:"  Duration:" /c:"Duration:" "!_ff_info_tmp!" ^<nul') do (
						set "x=1%%i" & set "y=1%%j" & set "z=1%%k" & set "frac=%%l"
					)
					set "duration=0"
					if defined x if defined y if defined z (
						set "_dur_check="
						for /f "delims=0123456789" %%n in ("!x!!y!!z!a") do set "_dur_check=%%n"
						if "!_dur_check!"=="a" (
							set /a "duration=(x-100)*3600+(y-100)*60+(z-100)"
							for /f "delims=0" %%n in ("!frac!") do set /a "duration+=1"
						)
					)
					if !duration! lss 1 echo [WARN] Длительность не определена, разбиение пропущено: !full_path!

					rem split_by_silence здесь не обрабатывается: guard на :120 глушит фичу
					rem до входа в этот блок (нет float-арифметики для привязки к паузам).
					rem Разбиение всегда идёт по времени. Реализация — в SH/PS1.
					set "num="
					set "d="
					set "_length_disabled="
					rem Граница считается в ОДНУ переменную _lcv: прежний вариант заводил
					rem отдельную lcv0..lcv999 на итерацию, и они оставались в окружении до
					rem конца прогона (у длинного файла — сотни имён). Значение нужно только
					rem внутри своей итерации, delayed expansion пересчитывает его каждый раз.
					for /l %%i in (0,1,999) do (
						if not defined d (
							if %%i==0 (set "_lcv=0") else (set /a "_lcv=length_coding_value*%%i")
							if !duration! gtr !_lcv! (
								set "part_start=!_lcv!"
								if defined num (set "num=!num! !part_start!") else (set "num=!part_start!")
							) else (set "d=1")
						)
					)
					rem F16. `d` ставится, когда duration исчерпана. Если после 1000 итераций
					rem он не определён — цикл упёрся в предел, и хвост файла молча остался
					rem без частей. Паритет с SH/PS1: об этом обязано быть сказано вслух.
					if not defined d if not "!start_coding_status!"=="+" (
						set /a "_min_len=(duration+999)/1000"
						if !_min_len! gtr !length_coding_value! (
							echo [FAIL] Более 1000 частей. Укажите длину не менее !_min_len! с: !full_path!
							set /a "total_fail+=1"
							del "!_ff_info_tmp!" 2>nul
							exit /b
						)
					)
					rem Duration N/A или 0 → num пуст → файл молча пропускался. Обрабатываем целиком.
					rem «Целиком» обязано означать целиком: раньше сбрасывался только список
					rem границ, а current_set_length ниже оставался равным -t L — выход без
					rem суффикса (part.N) содержал ПЕРВЫЕ L секунд, статус OK, manifest записан,
					rem и следующий прогон пропускал файл навсегда.
					if not defined num (
						set "num=0"
						set "_length_disabled=1"
						echo [WARN] Длительность неизвестна: ограничение длительности снято, файл обрабатывается целиком: !full_path!
						call :log_msg "WARN" "Длительность неизвестна - ограничение длительности снято: !full_path!"
					)
				) else (set "num=0")
				if "!start_coding_status!"=="+" (set "num=!start_coding_value!" & set "_length_disabled=")

				rem P3. _ff_info_tmp больше не нужен — bitrate и Duration уже прочитаны.
				if defined _ff_info_tmp del "!_ff_info_tmp!" 2>nul

				rem Заголовок manifest пишем ДО цикла, строки output= дописываются по мере
				rem готовности частей, а state=complete — только после цикла. Так CMD обходится
				rem без массивов, а инвариант «state пишется последней» соблюдён.
				set "_mf_any_fail="
				set "_staged=0"
				set "_published=0"
				set "c=1"
				for %%b in (!num!) do (
					if "!num!"=="0" (set "pref=") else (set "pref= (part.!c!)")
					set "_target=%folder_destination%!file_path!!file_name!!pref!.!current_format_out!"
					if exist "!_target!" (
						set "_ea_conflict="
						set "out_audio=!_target!"
						call :protect_extract_source
						if exist "!_target!\" set "_ea_conflict=1"
						if not "%overwrite_existing%"=="yes" if defined pref if not "!start_coding_status!"=="+" call :check_part_owner
						if defined _ea_conflict (
							echo [FAIL] !full_path!: конфликт выхода !_target!. Задайте отдельную папку назначения.
							set /a "total_fail+=1"
							exit /b
						)
					)
					set /a "c+=1"
				)
				rem D2. Имена выходов всех частей - и при dry_run: по ним очистка после цикла
				rem отличает выход прошлого прогона от только что пересозданного.
				set "_pg_new="
				if defined _pg_do (
					set "_pg_new=%temp%\ffpurge_!random!!random!.txt"
					type nul >"!_pg_new!"
				)
				if not "%dry_run%"=="yes" (
					for %%A in ("!full_path!") do set "_mf_srcsz=%%~zA"
					>"!_mf!.tmp" echo # ffconv-manifest v1
					>>"!_mf!.tmp" echo source=!full_path!
					>>"!_mf!.tmp" echo source_size=!_mf_srcsz!
					>>"!_mf!.tmp" echo settings=!_file_sig!
				)

				set "c=1"
				for %%b in (!num!) do (
					if "!num!"=="0" (set "pref=") else (set "pref= (part.!c!)")

					rem Сброс из базы — см. _cs_base / _vf_base / _af_base выше.
					set "convert_settings=!_cs_base!"
					set "current_vf=!_vf_base!"
					set "current_af=!_af_base!" & set "sub_burned="

					set "current_set_length=!set_length_coding!"
					rem Длительность неизвестна → -t снят вместе с разбиением (см. выше).
					if defined _length_disabled set "current_set_length="
					if defined current_set_length if defined _bmilli if not "%copy_codecs%"=="yes" (
						call :scale_split_time !length_coding_value!
						set "current_set_length=-t !_scaled_time!"
					)

					rem B2. Субтитры с subtitles_style
					set "subtitles_params="
					set "_sub_window="
					rem audio_only != yes: при -vn прожиг субтитров даёт "Video filtergraph but no video output".
					if "!video_subtitles_status!"=="+" if not "%copy_codecs%"=="yes" if not "%audio_only%"=="yes" (
						set "sub_found="
						for %%e in (srt vtt) do (
							if not "!sub_found!"=="1" (
								set "sub_file=!_sidecar!"
								if /i "!_side_ext!"==".%%e" if defined sub_file (
									if "!video_subtitles_value!"=="burn" (
										rem Экранирование пути для subtitles= (схема едина с .sh/.ps1):
										rem backslash → forward slash (Windows-пути), затем ' : —
										rem спецсимволы значения; [ ] ; — graph-синтаксис; % — timecode.
										rem Апостроф требует ДВУХ уровней экранирования: внутри '…'
										rem backslash копируется буквально, а первая же ' закрывает
										rem строку. Уровень опций даёт \' , уровень графа — '\'' ;
										rem вместе \'\'' . Проверено на ffmpeg 8.1.2: одиночное \'
										rem даёт «Unable to open …/its video» на каждом файле в
										rem папке вроде «John's videos».
										set "sub_escaped=!sub_file:\=/!" & set "sub_burned=1"
										set "sub_escaped=!sub_escaped:'=\'\''!"
										set "sub_escaped=!sub_escaped::=\:!"
										set "sub_escaped=!sub_escaped:[=\[!"
										set "sub_escaped=!sub_escaped:]=\]!"
										set "sub_escaped=!sub_escaped:;=\;!"
										set "sub_escaped=!sub_escaped:%%=\%%!"
										rem subtitles — CPU-фильтр на GPU-кадрах падает; качаем кадры в RAM — RTX 5060 Ti.
										rem Базовый guard (см. блок hwdownload выше) уже мог добавить hwdownload,
										rem если в цепочке есть CPU-фильтр (поворот/setpts) — второй hwdownload роняет ffmpeg.
										set "_sub_hwdl="
										rem Подстрокой, а не «echo … | findstr»: конвейер исполнял «&» из цепочки.
										if defined current_vf if not "!current_vf:hwdownload=!"=="!current_vf!" set "_sub_hwdl=1"
										if "!use_hw_accel!"=="yes" if not "!_sub_hwdl!"=="1" (
											if defined current_vf (set "current_vf=!current_vf!,hwdownload,format=nv12") else (set "current_vf=hwdownload,format=nv12")
										)
										if defined subtitles_style (
											set "_style=!subtitles_style:\=\\!"
											set "_style=!_style:'=\'\''!"
											set "_style=!_style::=\:!"
											if defined current_vf (set "current_vf=!current_vf!,subtitles='!sub_escaped!':force_style='!_style!'") else (set "current_vf=subtitles='!sub_escaped!':force_style='!_style!'")
										) else (
											if defined current_vf (set "current_vf=!current_vf!,subtitles='!sub_escaped!'") else (set "current_vf=subtitles='!sub_escaped!'")
										)
									)
									if "!video_subtitles_value!"=="meta" (
										set "subtitles_params=-i "!sub_file!" -c:s !sub_meta_codec! -metadata:s:s:!_src_subs! language=!_sub_lang!"
										set "_window="
										if not "!num!"=="0" set "_window=1"
										if defined current_set_length set "_window=1"
										if "!playback_speed_status!"=="+" set "_window=1"
										if not "%dry_run%"=="yes" if defined _window (
											set "FFCONV_SUB_SRC=!sub_file!"
											set "FFCONV_SUB_DST=%TEMP%\ffsub-!random!!random!!random!.%%e"
											set "FFCONV_SUB_START=%%b"
											set "FFCONV_SUB_LEN=0"
											if defined current_set_length set "FFCONV_SUB_LEN=!length_coding_value!"
											set "FFCONV_SUB_SPEED=1"
											if "!playback_speed_status!"=="+" set "FFCONV_SUB_SPEED=!playback_speed_value!"
											set "FFCONV_SUB_MODULE=%~dp0subtitle_window.ps1"
											powershell -NoProfile -Command "$ErrorActionPreference='Stop'; . $env:FFCONV_SUB_MODULE; $txt=@(Get-WindowedSubtitle $env:FFCONV_SUB_SRC ([double]$env:FFCONV_SUB_START) ([double]$env:FFCONV_SUB_LEN) ([double]$env:FFCONV_SUB_SPEED)); [IO.File]::WriteAllText($env:FFCONV_SUB_DST,($txt -join ([char]10+[string][char]10))+[char]10,[Text.UTF8Encoding]::new($false))" <nul
											if errorlevel 1 (
												if exist "!FFCONV_SUB_DST!" del "!FFCONV_SUB_DST!" 2>nul
												echo [FAIL] Не удалось обрезать субтитры: !sub_file!
												set /a "total_fail+=1"
												call :rollback_parts
												if exist "!_mf!.tmp" del "!_mf!.tmp" 2>nul
												exit /b
											)
											set "_sub_window=!FFCONV_SUB_DST!"
											set "_sub_demux=srt"
											if /i "%%e"=="vtt" set "_sub_demux=webvtt"
											set "subtitles_params=-f !_sub_demux! -i "!_sub_window!" -c:s !sub_meta_codec! -metadata:s:s:!_src_subs! language=!_sub_lang!"
										)
										set "convert_settings=!convert_settings! -map 0 -map 1"
									)
									set "sub_found=1"
								)
							)
						)
					)

					rem Финализация фильтров. Значение -vf/-af берём в кавычки: путь субтитров
					rem или force_style с пробелами иначе разбивается на несколько argv для ffmpeg.
					if defined vf_speed if not "%copy_codecs%"=="yes" (
						if defined current_vf (set "current_vf=!current_vf!,!vf_speed!") else (set "current_vf=!vf_speed!")
					)
					if defined current_vf (set "vf_args=-vf "!current_vf!"")
					if defined current_af (set "af_args=-af "!current_af!"")
					rem copy_codecs несовместим с фильтрами
					if "%copy_codecs%"=="yes" (set "vf_args=" & set "af_args=")

					set "out_file=%folder_destination%!file_path!!file_name!!pref!.!current_format_out!"
					if defined _pg_new >>"!_pg_new!" echo !out_file!
					rem Пишем в соседний temp и переименовываем в цель только после успеха.
					rem Прямая запись в out_file означала, что прерванный прогон оставлял
					rem обрезанный файл под финальным именем — следующий запуск принимал его
					rem за готовый. Имя temp — ПРЕФИКС, а не суффикс: расширение обязано
					rem сохраниться, иначе ffmpeg без -f (режим copy) не выведет muxer.
					set "out_tmp=%folder_destination%!file_path!.ffconv-partial-!random!!random!!random!-!file_name!!pref!.!current_format_out!"

					rem D7. Dry-run
					rem -ss располагается ДО -i: fast seek по контейнеру вместо декодирования от 0.
					if %%b==0 (set "in_seek=" & set "out_seek=") else (if "!sub_burned!"=="1" (set "in_seek=" & set "out_seek=-ss %%b") else (set "in_seek=-ss %%b" & set "out_seek="))
					if defined out_seek if defined _bmilli if not "%copy_codecs%"=="yes" (
						call :scale_split_time %%b
						set "out_seek=-ss !_scaled_time!"
					)
					if "%dry_run%"=="yes" (
						echo [DRY-RUN] "!ffmpeg!" -hide_banner -nostdin -xerror -strict -2 !hw_decode_args! !in_seek! -i "!full_path!" !subtitles_params! !convert_settings! !thread_args! !vf_args! !af_args! !current_set_length! !out_seek! "!out_file!"
					) else (
						echo [INFO] Кодирование: !full_path!& call :log_msg "INFO" "Кодирование: !full_path!"
						"!ffmpeg!" -hide_banner -nostdin -xerror -strict -2 !hw_decode_args! !in_seek! -i "!full_path!" !subtitles_params! !convert_settings! !thread_args! !vf_args! !af_args! !current_set_length! !out_seek! -abort_on empty_output "!out_tmp!" -n 2>"!out_tmp!.errors"
						set "_encode_rc=!errorlevel!"
						type "!out_tmp!.errors" 1>&2
						findstr /i /l /c:"partial file" /c:"Impossible to open" /c:"Error during demuxing" /c:"Packet corrupt" /c:"Error demuxing" "!out_tmp!.errors" >nul && set "_encode_rc=1"
						del "!out_tmp!.errors" 2>nul
						if defined _sub_window del "!_sub_window!" 2>nul
						if not "!_encode_rc!"=="0" (
							echo [FAIL] !full_path!
							if exist "!out_tmp!" del "!out_tmp!"
							call :log_msg "FAIL" "!full_path!"
							set "_mf_any_fail=1"
							set /a "total_fail+=1"
						) else (
						set /a "_staged+=1"
						set "_tmp_!_staged!=!out_tmp!"
						set "_dst_!_staged!=!out_file!"
						for %%A in ("!out_tmp!") do >>"!_mf!.tmp" echo output=%%~zA^|!out_file!
						if errorlevel 1 (
							set "_mf_any_fail=1"
							set /a "total_fail+=1"
						)
						)
					)
					set /a "c+=1"
				)

				rem Manifest пишем только когда удались ВСЕ части. Именно его отсутствие
				rem заставит следующий запуск доделать файл, вместо того чтобы принять
				rem уцелевшую (part.1) за готовый результат. Строка state=complete
				rem дописывается последней и лишь теперь — оборванная запись не пройдёт
				rem проверку. Частичный успех manifest'а не получает намеренно.
				rem D2/S11. Хвост прошлого прогона - только когда все части нового на месте:
				rem при провале любой части старые выходы не трогаются вовсе. Зовётся ДО
				rem подмены manifest: список старых выходов читается из прежнего !_mf_read!.
				if not "%dry_run%"=="yes" (
					if not defined _mf_any_fail call :commit_parts
					if defined _mf_any_fail (
						call :rollback_parts
						if not exist "!_mf!.tmp\" del "!_mf!.tmp" 2>nul
					)
				) else (
					set "_pg_mf=!_mf_read!"
					if defined _pg_new call :purge_manifest_outputs
				)
				if defined _pg_new del "!_pg_new!" 2>nul
		) else (
			set /a "total_skip+=1"
		)
exit /b

:check_part_owner
	set "_owner="
	set "_complete="
	set "_known="
	if exist "!_mf_read!" for /f "usebackq tokens=1,* delims==" %%K in ("!_mf_read!") do (
		if "%%K"=="state" if "%%L"=="complete" set "_complete=1"
		if "%%K"=="source" for %%P in ("%%L") do if /i "%%~fP"=="!full_path!" set "_owner=1"
		if "%%K"=="output" for /f "tokens=1,* delims=|" %%X in ("%%L") do if /i "%%~fY"=="!_target!" set "_known=1"
	)
	if not "!_owner!!_complete!!_known!"=="111" set "_ea_conflict=1"
	exit /b

:commit_parts
	for /l %%I in (1,1,!_staged!) do (
		set "out_file=!_dst_%%I!"
		set "out_tmp=!_tmp_%%I!"
		if exist "!out_file!\" goto :part_error
		if exist "!out_file!" (
			move /y "!out_file!" "!out_tmp!.bak" >nul 2>&1
			if errorlevel 1 goto :part_error
		)
		move /y "!out_tmp!" "!out_file!" >nul 2>&1
		if errorlevel 1 goto :part_error
		set "_published=%%I"
	)
	call :commit_manifest
	if errorlevel 1 (
		set "_mf_any_fail=1"
		exit /b
	)
	for /l %%I in (1,1,!_staged!) do (
		if exist "!_tmp_%%I!.bak" del "!_tmp_%%I!.bak"
		echo [OK] !full_path! -^> !_dst_%%I!
		call :log_msg "OK" "!full_path!"
		set /a "total_ok+=1"
	)
	exit /b
:part_error
	echo [FAIL] !full_path!: не удалось опубликовать результат !out_file!
	set "_mf_any_fail=1"
	set /a "total_fail+=1"
	exit /b

:rollback_parts
	for /l %%I in (1,1,!_staged!) do (
		if exist "!_tmp_%%I!.bak" (
			move /y "!_tmp_%%I!.bak" "!_dst_%%I!" >nul || echo [FAIL] Резервная копия: !_tmp_%%I!.bak
		) else if %%I leq !_published! (
			del "!_dst_%%I!"
		)
		if exist "!_tmp_%%I!" del "!_tmp_%%I!"
	)
	exit /b

:publish_frames
		set "_previous="
		if exist "!frame_done!" for /f "usebackq tokens=1" %%N in ("!frame_done!") do if not defined _previous set "_previous=%%N"
		set "_check=!_previous!"
		for %%N in (0 1 2 3 4 5 6 7 8 9) do if defined _check set "_check=!_check:%%N=!"
		if defined _check set "_previous="
		set "_count=0"
		for %%G in ("!_frame_work!\*.png") do if exist "!frame_dir!\%%~nxG\" exit /b
		if exist "!frame_done!\" exit /b
		if not exist "!frame_done!" (
			>"!frame_dir!\.frames_partial" echo pending
			if errorlevel 1 exit /b
		)
		for %%G in ("!_frame_work!\*.png") do (
			set /a "_count+=1"
			set "_frame_!_count!=%%~nxG"
			if exist "!frame_dir!\%%~nxG" (
				move /y "!frame_dir!\%%~nxG" "%%~fG.bak" >nul 2>&1
				if errorlevel 1 goto :rollback_frames
			)
			move /y "%%~fG" "!frame_dir!\%%~nxG" >nul 2>&1
			if errorlevel 1 goto :rollback_frames
		)
		>"!_frame_work!\complete" echo !_count! 1
		if errorlevel 1 goto :rollback_frames
		move /y "!_frame_work!\complete" "!frame_done!" >nul 2>&1
		if errorlevel 1 goto :rollback_frames
		del "!_frame_work!\*.bak" >nul 2>&1
		if defined _previous for %%G in ("!frame_dir!\!file_name!_?????.png") do if not exist "!_frame_work!\%%~nxG" if not exist "%%~fG\" (
			set "_old_frame=%%~nG"
			set "_old_frame=!_old_frame:~-6!"
			if "!_old_frame:~0,1!"=="_" (
				set "_check=!_old_frame:~1!"
				for %%N in (0 1 2 3 4 5 6 7 8 9) do if defined _check set "_check=!_check:%%N=!"
				if not defined _check (
					set /a "_frame_no=1!_old_frame:~1!-100000"
					if !_frame_no! gtr !_count! if !_frame_no! leq !_previous! del /q "%%~fG"
				)
			)
		)
		if exist "!frame_dir!\.frames_partial" del "!frame_dir!\.frames_partial" 2>nul
		set "_frame_ok=1"
		exit /b

:rollback_frames
for /l %%I in (1,1,!_count!) do (
	set "_name=!_frame_%%I!"
	if exist "!_frame_work!\!_name!.bak" (
		move /y "!_frame_work!\!_name!.bak" "!frame_dir!\!_name!" >nul || echo [WARN] Резервная копия: !_frame_work!\!_name!.bak
	) else if not exist "!_frame_work!\!_name!" (
		del "!frame_dir!\!_name!" 2>nul
	)
)
if exist "!frame_dir!\.frames_partial" del "!frame_dir!\.frames_partial" 2>nul
exit /b

:resolve_sidecar
	set "_sub_prefix=!folder_sources!!file_path!!input_stem!"
	for %%E in (srt vtt) do if not defined _sidecar if exist "!_sub_prefix!.%%E" set "_sidecar=!_sub_prefix!.%%E"
	if not defined _sidecar (
		set "_matches=0"
		for %%G in ("!_sub_prefix!.*.srt" "!_sub_prefix!.*.vtt") do if exist "%%~fG" (
			for %%L in ("%%~nG") do set "_lang=%%~xL"
			set "_lang=!_lang:~1!"
			for /f "tokens=1 delims=-" %%L in ("!_lang!") do set "_lang=%%L"
			if not "!_lang:~1,1!"=="" if "!_lang:~3!"=="" (
				set /a "_matches+=1"
				set "_sidecar=%%~fG"
				set "_sub_lang=und"
				if not "!_lang:~2!"=="" set "_sub_lang=!_lang!"
				for %%L in (ru:rus en:eng kk:kaz de:deu fr:fra uk:ukr es:spa it:ita zh:zho ja:jpn pt:por ko:kor) do for /f "tokens=1,2 delims=:" %%M in ("%%L") do if /i "%%M"=="!_lang!" set "_sub_lang=%%N"
			)
		)
		if not "!_matches!"=="1" (
			echo [WARN] !full_path!: субтитры не добавлены, найдено подходящих файлов: !_matches!
			set "_sidecar="
		)
	)
	if defined _sidecar for %%G in ("!_sidecar!") do (
		set "_side_ext=%%~xG"
		for /f "tokens=*" %%H in ('powershell -NoProfile -Command "(Get-FileHash -LiteralPath $env:_sidecar).Hash" ^<nul') do set "_file_sig=!_file_sig!|sub=%%~nxG:%%H"
	)
	exit /b

:get_extract_extension
		set "audio_ext=mka"
		set "audio_line="
		rem Только строки Stream #...: Audio:, а не Audio: в метаданных.
		rem Поля разбираем напрямую, без дополнительного пайпа и regex cmd.exe.
		set "_probe_tmp=!TEMP!\ffinfo_!random!!random!.txt"
		"!ffmpeg!" -nostdin -i "!_extract_probe!" 1>nul 2>"!_probe_tmp!"
		for /f "tokens=3,4 delims=, " %%e in ('findstr /b /l /c:"    Stream #" /c:"  Stream #" /c:"Stream #" "!_probe_tmp!" ^<nul') do if "%%e"=="Audio:" if not defined audio_line set "audio_line=Audio: %%f"
		del "!_probe_tmp!" 2>nul
		rem Кодек - первое слово после "Audio: ", как в parse_media_info .sh и в .ps1.
		rem Подстрочный поиск "Audio: aac" принимал и aac_latm (DVB .ts): CMD писал .m4a
		rem там, где SH/PS1 пишут .mka.
		set "_acodec="
		if not "!audio_line!"=="" (
			set "_acodec=!audio_line:*Audio: =!"
			if "!_acodec!"=="!audio_line!" set "_acodec="
		)
		if defined _acodec for /f "tokens=1 delims=,( " %%t in ("!_acodec!") do set "_acodec=%%t"
		if "!_acodec!"=="aac" set "audio_ext=m4a"
		if "!_acodec!"=="mp3" set "audio_ext=mp3"
		if "!_acodec!"=="opus" set "audio_ext=opus"
		if "!_acodec!"=="vorbis" set "audio_ext=ogg"
		if "!_acodec!"=="flac" set "audio_ext=flac"
		if defined _acodec if "!_acodec:~0,4!"=="pcm_" set "audio_ext=wav"
		exit /b

:check_extract_collision
		set "_extract_collision="
		for %%I in ("!pf_dp!!file_name!.*") do if not defined _extract_collision if /i not "%%~fI"=="!full_path!" if exist "%%~fI" if not exist "%%~fI\" (
			for %%P in (%format_files_in_pattern%) do if /i "%%~xI"=="%%~xP" (
				set "_extract_probe=%%~fI"
				call :get_extract_extension
				if /i "!audio_ext!"=="!_expected_ax!" set "_extract_collision=1"
			)
		)
		exit /b

:protect_extract_source
		set "_ea_out="
		for %%I in ("!out_audio!") do set "_ea_out=%%~sfI"
		set "_ea_id="
		for /f "tokens=*" %%I in ('fsutil file queryfileid "!out_audio!" 2^>nul ^<nul') do set "_ea_id=%%I"
		for /r "%folder_sources%" %%I in (%format_files_in_pattern%) do if not defined _ea_conflict if exist "%%~fI" if not exist "%%~fI\" (
			set "_ea_candidate=%%~sfI"
			set "_ea_include=1"
			if defined dest_inside_source (
				set "_ea_probe=!_ea_candidate:%canon_dst%\=!"
				if not "!_ea_probe!"=="!_ea_candidate!" set "_ea_include="
			)
			if defined _ea_include (
				if /i "!_ea_candidate!"=="!_ea_out!" set "_ea_conflict=1"
				if defined _ea_id if not defined _ea_conflict (
					for /f "tokens=*" %%J in ('fsutil file queryfileid "%%~fI" 2^>nul ^<nul') do if "%%J"=="!_ea_id!" set "_ea_conflict=1"
				)
			)
		)
		exit /b

:after_files

rem Карта конфликтов больше не нужна.
if defined _col_file del "!_col_file!" 2>nul

rem --- J2. Итоговая сводка ---
set "end_hh=%time:~0,2%"
set "end_mm=%time:~3,2%"
set "end_ss=%time:~6,2%"
set "end_hh=%end_hh: =0%"
set "end_mm=%end_mm: =0%"
set "end_ss=%end_ss: =0%"
set /a "end_total_sec=(1%end_hh%-100)*3600+(1%end_mm%-100)*60+(1%end_ss%-100)"
set /a "elapsed_sec=end_total_sec - start_total_sec"
if !elapsed_sec! lss 0 set /a "elapsed_sec+=86400"
set /a "elapsed_min=elapsed_sec/60"
set /a "elapsed_sec_rem=elapsed_sec%%60"

echo.
echo ============================================
rem Пустой прогон обязан объяснять себя: сводка 0/0/0 без единой строки
rem неотличима от "отработало и ничего не нашло по ошибке в пути".
if not defined _any_input echo   Входных файлов не найдено: в "%folder_sources%" нет файлов с расширениями из [other] format_files_in ^(%format_files_in%^).
echo   Опубликовано результатов: !total_ok!
echo   Пропущено:   !total_skip! (уже существуют)
echo   Ошибки:      !total_fail!
echo   Время:       !elapsed_min! мин !elapsed_sec_rem! сек
echo ============================================
echo.
echo.
pause
if !total_fail! gtr 0 (exit /b 1)
exit /b 0

rem --- F-path. Нормализация пути-каталога: '/' -> '\', срез хвостовых '\' ---
rem %1 = ИМЯ переменной (не значение): результат записывается обратно в неё.
:norm_folder
setlocal enabledelayedexpansion
set "_nf=!%~1!"
if not defined _nf goto :norm_folder_done
set "_nf=!_nf:/=\!"
:norm_folder_loop
if "!_nf!"=="" goto :norm_folder_done
if not "!_nf:~-1!"=="\" goto :norm_folder_done
rem Корень диска "C:\" — разделитель значащий, срезать нельзя.
if "!_nf:~1!"==":\" goto :norm_folder_done
set "_nf=!_nf:~0,-1!"
goto :norm_folder_loop
:norm_folder_done
endlocal & set "%~1=%_nf%"
exit /b 0

rem --- F33. Разрешение GPU-энкодера: сначала кандидат, потом ТОЧНАЯ проверка ---
rem Раньше искали ЛЮБОЙ nvenc/qsv в списке, что давало два скрытых дефекта:
rem   * сборка с h264_nvenc, но без av1_nvenc, для libsvtav1 подставляла
rem     несуществующий av1_nvenc - падал каждый файл;
rem   * кодек вне маппинга (например libvpx-vp9) оставался программным, но
rem     -hwaccel_output_format cuda уже включался -> софт получал hardware-кадры.
:resolve_hw
set "hw_suffix=" & set "hw_label=" & set "hw_try_type=" & set "hw_try_args="
rem /i — без учёта регистра, как .sh/.ps1 и GUI: «+NVIDIA» не уводит молча на процессор.
if /i "%hw_accel_value%"=="nvidia" (set "hw_suffix=_nvenc" & set "hw_label=NVENC" & set "hw_try_type=nvidia" & set "hw_try_args=-hwaccel cuda -hwaccel_output_format cuda")
if /i "%hw_accel_value%"=="intel"  (set "hw_suffix=_qsv"   & set "hw_label=QSV"   & set "hw_try_type=intel"  & set "hw_try_args=-hwaccel qsv -hwaccel_output_format qsv")
rem off — документированное значение config.ini.example: процессор, без предупреждения.
if /i "%hw_accel_value%"=="off" exit /b 0
rem Опечатка в значении (+nvida, +amd) означала «считаем на процессоре» — молча.
if not defined hw_suffix echo [ПРЕДУПРЕЖДЕНИЕ] Неизвестное значение [gpu] hw_accel = "%hw_accel_value%" ^(ожидается nvidia, intel или off^). Кодирование идёт на процессоре.
if not defined hw_suffix exit /b 0
if not defined set_video_codec exit /b 0

rem Кандидат: маппинг software->GPU либо уже готовое GPU-имя от пользователя.
set "hw_candidate="
if "%set_video_codec%"=="libx264"   set "hw_candidate=h264%hw_suffix%"
if "%set_video_codec%"=="libx265"   set "hw_candidate=hevc%hw_suffix%"
if "%set_video_codec%"=="libsvtav1" set "hw_candidate=av1%hw_suffix%"
if not defined hw_candidate (
	rem Готовое GPU-имя — только по СУФФИКСУ (как *${hw_suffix} в .sh): хвост после
	rem первого вхождения суффикса пуст. Прежняя проверка «хвост отличается от имени»
	rem принимала и foo_nvencbar.
	call set "_tail=%%set_video_codec:*%hw_suffix%=%%"
	if defined set_video_codec if "!_tail!"=="" set "hw_candidate=%set_video_codec%"
)
if not defined hw_candidate (
	echo [ПРЕДУПРЕЖДЕНИЕ] У кодека %set_video_codec% нет %hw_label%-варианта. Используется программное кодирование.
	exit /b 0
)

rem Якорим имя по границе столбца — пробел с обеих сторон, иначе av1_nvenc
rem матчился бы внутри av1_nvenc_hypothetical. Справа пробел, а не конец строки:
rem ffmpeg печатает имя колонкой с описанием после него, и якорь `$` не совпадал
rem НИКОГДА — GPU не включался ни на одной сборке. /l — имя не регэксп.
set "encoder_check="
rem Кавычки: `""!ffmpeg!"` — обёртка пути с пробелами; закрывающих кавычек ДВЕ —
rem одна закрывает аргумент findstr, вторая внешнюю обёртку (иначе "The syntax of
rem the command is incorrect" ещё до запуска ffmpeg).
for /f "tokens=*" %%i in ('""!ffmpeg!" -encoders 2^>^&1 ^| findstr /l /c:" !hw_candidate! ""') do set "encoder_check=%%i"
if not defined encoder_check (
	echo [ПРЕДУПРЕЖДЕНИЕ] Энкодер !hw_candidate! отсутствует в данной сборке ffmpeg. Используется программное кодирование.
	exit /b 0
)
set "use_hw_accel=yes"
set "hw_accel_type=%hw_try_type%"
set "hw_decode_args=%hw_try_args%"
set "set_video_codec=%hw_candidate%"
exit /b 0

rem --- Проверка метки времени "чч-мм-сс" (паритет с check_hms в .sh / ConvertTo-Seconds в .ps1) ---
rem %1 = что проверяем, %2 = значение. Без проверки "1:00:00" и любой другой текст
rem уходил в set /a, который молча даёт 0: разбиение работало не по тем границам.
:check_hms
rem Ровно 1-2 цифры на поле — как регэксп [0-9]{1,2} в .sh и \d{1,2} в .ps1.
rem Прежний [0-9][0-9]* принимал любое число цифр: `start = +100-00-00` в SH и PS1
rem отвергался с явной ошибкой, а CMD кодировал файл с -ss 3600000 и именем
rem "(part.1)", отчитываясь «Обработано: 1». findstr не умеет {1,2}, поэтому
rem перечисляем обе формы явно.
rem Проверка — в самой оболочке, без «echo … | findstr»: левую сторону конвейера
rem дочерний cmd разбирает заново, и «01-00-00&команда» из config.ini исполняла
rem команду при ЛЮБОМ раскрытии, %~2 или !…! (измерено: вывод вставки уходил в
rem findstr, и значение ещё и проходило проверку). Без цифр должно остаться ровно
rem "--", поля непусты и не длиннее двух знаков. "if defined" на каждом шаге: замена
rem в неопределённой переменной даёт не пусто, а текст вида "2=".
set "_chv=%~2"
set "_chbad="
set "_chs=!_chv!"
for %%d in (0 1 2 3 4 5 6 7 8 9) do if defined _chs set "_chs=!_chs:%%d=!"
if not "!_chs!"=="--" set "_chbad=1"
if not defined _chbad if "!_chv:~0,1!"=="-" set "_chbad=1"
if not defined _chbad if "!_chv:~-1!"=="-" set "_chbad=1"
if not defined _chbad if not "!_chv:--=!"=="!_chv!" set "_chbad=1"
if not defined _chbad for /f "tokens=1-3 delims=-" %%a in ("!_chv!") do for %%f in (%%a %%b %%c) do (
	set "_chf=%%f"
	if not "!_chf:~2!"=="" set "_chbad=1"
)
if defined _chbad (
	echo.
	echo [ОШИБКА] %~1: ожидается чч-мм-сс ^(например 00-01-30^), получено: "!_chv!"
	echo.
	exit /b 1
)
exit /b 0

rem --- D6. Построение каскада atempo (milli-арифметика, без float) ---
rem %1 = playback_speed (например 3.0, 0.25, 1.5). Результат -> af_chain.
:scale_split_time
set /a "_scale_units=%~1 * 1000, _scale_sec=_scale_units / _bmilli, _scale_frac=(_scale_units %% _bmilli) * 1000 / _bmilli"
set "_scale_frac=000!_scale_frac!"
set "_scaled_time=!_scale_sec!.!_scale_frac:~-3!"
exit /b 0

:build_atempo
set "_spd=%~1"
rem Знак и нечисло отсекаем ДО арифметики. set /a молча трактует "-0" как 0, и
rem `playback_speed = +-0.5` давал _bmilli=500 — CMD принимал скорость, которую
rem SH и PS1 отвергают с явной ошибкой (и при этом молча не ставил ни setpts,
rem ни atempo, отчитываясь успехом).
rem Форма — в самой оболочке, не «echo … | findstr» (см. :check_hms): «1.0&команда»
rem исполнялась дочерним cmd конвейера и проходила проверку. Без цифр остаётся
rem пусто или одна точка, и точка не первая и не последняя.
if not defined _spd exit /b 1
set "_sps=!_spd!"
for %%d in (0 1 2 3 4 5 6 7 8 9) do if defined _sps set "_sps=!_sps:%%d=!"
if defined _sps if not "!_sps!"=="." exit /b 1
if "!_spd:~0,1!"=="." exit /b 1
if "!_spd:~-1!"=="." exit /b 1
for /f "tokens=1,2 delims=." %%a in ("%_spd%") do (set "_bi=%%a" & set "_bf=%%b")
if not defined _bf set "_bf=0"
rem Ведущие нули целой части снимаем: set /a читает их восьмеричными — «08» давало
rem 0 и отказ, «010» молча становилось 8. Сплошные нули for /f превращает в пусто.
for /f "tokens=* delims=0" %%z in ("!_bi!") do set "_bi=%%z"
if not defined _bi set "_bi=0"
rem Диапазон целой части проверяется до 32-битного умножения: 4294968*1000 = 704.
if not "!_bi:~3!"=="" exit /b 1
if !_bi! gtr 100 exit /b 1
rem Дробную часть нормализуем до 3 знаков (milli). Префикс "1" + вычет 1000 убирает
rem октальную трактовку ведущих нулей в set /a (например "050" -> 50, а не ошибка).
set "_bf3=!_bf!000"
set "_bf3=!_bf3:~0,3!"
set /a "_bmilli=_bi*1000 + (1!_bf3! - 1000)" 2>nul
rem F15. Валидация ДО циклов: ниже _brem делится на 2 (или умножается), поэтому 0
rem остаётся нулём, а отрицательное уходит в минус — :_bt_hi/:_bt_lo не сходятся и
rem скрипт зависает молча. Нечисловое значение set /a трактует как 0 → тоже отсечётся.
rem Допустим только 0 < speed <= 100 (верхняя граница — предел одного звена atempo).
set "_spd_bad="
if !_bmilli! leq 0 set "_spd_bad=1"
if !_bmilli! gtr 100000 set "_spd_bad=1"
if defined _spd_bad exit /b 1
set "af_chain="
set /a "_brem=_bmilli"
:_bt_hi
if !_brem! gtr 2000 (
	if defined af_chain (set "af_chain=!af_chain!,atempo=2.0") else (set "af_chain=atempo=2.0")
	set /a "_brem=_brem/2"
	goto :_bt_hi
)
:_bt_lo
if !_brem! lss 500 (
	if defined af_chain (set "af_chain=!af_chain!,atempo=0.5") else (set "af_chain=atempo=0.5")
	set /a "_brem=_brem*2"
	goto :_bt_lo
)
rem Остаток milli -> строка D.DDD
set /a "_bri=_brem/1000"
set /a "_brf=_brem %% 1000"
set "_brf3=000!_brf!"
set "_brf3=!_brf3:~-3!"
if defined af_chain (set "af_chain=!af_chain!,atempo=!_bri!.!_brf3!") else (set "af_chain=atempo=!_bri!.!_brf3!")
rem Явный 0: голый `exit /b` сохранил бы errorlevel предыдущей команды, а вызывающая
rem сторона трактует ненулевой код как невалидную скорость (F15).
exit /b 0

rem --- F12. Логирование в файл с таймстампом (паритет с SH log_msg / PS1 Log-Msg) ---
rem %1=level %2=message. Пишет в log_file только при enable_log=yes; консольные echo
rem остаются на местах вызова, сюда идёт таймстампованная копия для разбора батча.
rem Текст идёт через переменную и echo !…!, а перенаправление стоит ПЕРЕД echo:
rem при `echo … %~2>>"log"` сообщение, оканчивающееся на « 2», давало `2>>` —
rem перенаправление stderr (строка уходила в консоль без цифры, лог пустел), а
rem `&` из имени файла исполнялся как команда. Раскрытие !…! повторно не разбирается.
:log_msg
if /i not "%enable_log%"=="yes" exit /b
if not defined log_file exit /b
setlocal enabledelayedexpansion
set "_lm_line=[%date% %time:~0,8%] [%~1] %~2"
>>"%log_file%" echo !_lm_line!
endlocal
exit /b

rem Читаем только число непосредственно перед kb/s. Вывод ffmpeg не попадает в CALL.
:kbps_from_line
if not "!_kbps_in:(attached pic)=!"=="!_kbps_in!" exit /b
if "!_kbps_in: kb/s=!"=="!_kbps_in!" exit /b
set "_head=!_kbps_in: kb/s=|!"
for /f "tokens=1 delims=|" %%p in ("!_head!") do set "_head=%%p"
set "_num="
:_kbps_digit
if not defined _head exit /b
if "!_head:~-1!"==" " (
	if defined _num set "_src_cap=!_num!"
	exit /b
)
set "_digit="
for %%D in (0 1 2 3 4 5 6 7 8 9) do if "!_head:~-1!"=="%%D" set "_digit=%%D"
if not defined _digit exit /b
set "_num=!_digit!!_num!"
set "_head=!_head:~0,-1!"
goto :_kbps_digit

rem --- Manifest готовности: input -> outputs -> completion state ---
:init_manifest_state
set "_mf_root="
set "_mf_legacy_root="
set "_mf_legacy_actual="
set "_mf_unexpanded="
set "FFCONV_STATE_MODULE=%~dp0state_paths.ps1"
for /f "delims=" %%H in ('powershell -NoProfile -Command "[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); . $env:FFCONV_STATE_MODULE; Get-FFconvStatePath $env:folder_destination; Get-FFconvStatePath $env:folder_destination -Legacy; Get-FFconvStatePath $env:folder_destination -Legacy -ActualCase; Get-FFconvStatePath $env:folder_destination -Unexpanded" ^<nul') do (
	if not defined _mf_root (set "_mf_root=%%H") else if not defined _mf_legacy_root (set "_mf_legacy_root=%%H") else if not defined _mf_legacy_actual (set "_mf_legacy_actual=%%H") else set "_mf_unexpanded=%%H"
)
if not defined _mf_root exit /b 1
exit /b 0

:ensure_manifest_dir
if not exist "!_mf_dir!\." md "!_mf_dir!" 2>nul
if exist "!_mf_dir!\." exit /b 0
exit /b 1

:migrate_legacy_manifest
set "_mf_migrate="
call :ensure_manifest_dir
if errorlevel 1 goto :_mf_migrate_fail
set "_mf_migrate=!_mf!.migrate.!RANDOM!!RANDOM!"
copy /y "!_mf_legacy!" "!_mf_migrate!" >nul 2>&1
if errorlevel 1 goto :_mf_migrate_fail
if exist "!_mf!" goto :_mf_migrate_fail
move /-y "!_mf_migrate!" "!_mf!" <nul >nul 2>&1
if errorlevel 1 goto :_mf_migrate_fail
if exist "!_mf_migrate!" goto :_mf_migrate_fail
del "!_mf_legacy!" 2>nul
exit /b 0
:_mf_migrate_fail
if defined _mf_migrate if exist "!_mf_migrate!" del "!_mf_migrate!" 2>nul
echo [WARN] Не удалось перенести manifest: !_mf_legacy!
exit /b 1

rem Построчный формат (не JSON: CMD его не разберёт), одинаковый на трёх платформах:
rem   # ffconv-manifest v1
rem   source=<путь>
rem   source_size=<байты>
rem   settings=<подпись>
rem   output=<байты>|<путь>      <- размер первым: путь может содержать '|'
rem   state=complete
rem `state=complete` дописывается последней строкой и только после успеха ВСЕХ частей,
rem поэтому оборванная запись не может выдать себя за готовый результат.
rem Сверяем размеры, а не хеши: чтение гигабайтов ради контрольной суммы стоило бы
rem сопоставимо с самим перекодированием, а размер ловит обрыв и подмену источника.
rem
rem Аргументы: %1 = путь manifest, %2 = путь источника, %3 = подпись настроек.
rem Результат: переменная _mf_complete определена <=> manifest подтверждает готовность.
rem _mf_stale определена, когда manifest законченный, но обесценен: источник изменился
rem или подпись настроек не совпала. Только тогда набор имён выходов может отличаться
rem от прошлого, и хвост прошлого прогона убирает :purge_manifest_outputs. Пропавший
rem или усечённый выход при прежних источнике и настройках обесцененным не считается:
rem те же настройки дают те же имена частей. Паритет с manifest_is_complete (.sh).
:manifest_is_complete
set "_mf_complete="
set "_mf_stale="
set "_mfp=!_mf_read!"
set "_mfsrc=!full_path!"
set "_mfsig=!_file_sig!"
if not exist "!_mfp!" exit /b
rem S15. state=complete - через for /f, а не findstr /x: findstr /x строку с одним LF
rem (manifest от .sh) не находит, и такой manifest для CMD не был законченным никогда.
rem for /f режет строки и по CRLF, и по LF, поэтому остальные поля читаются одинаково.
set "_mf_state="
for /f "usebackq tokens=1,* delims==" %%a in ("!_mfp!") do if "%%a"=="state" if "%%b"=="complete" set "_mf_state=1"
if not defined _mf_state exit /b
rem Размер источника: изменился файл - manifest недействителен.
for %%A in ("!_mfsrc!") do set "_mfsz=%%~zA"
set "_mf_rec="
for /f "usebackq tokens=1,* delims==" %%a in ("!_mfp!") do if "%%a"=="source_size" if not defined _mf_rec set "_mf_rec=%%b"
if not "!_mf_rec!"=="!_mfsz!" (set "_mf_stale=1" & exit /b)
rem Подпись настроек: смена контейнера/кодека/фильтров обязана обесценить manifest.
set "_mf_rec="
for /f "usebackq tokens=1,* delims==" %%a in ("!_mfp!") do if "%%a"=="settings" if not defined _mf_rec set "_mf_rec=%%b"
if not "!_mf_rec!"=="!_mfsig!" (set "_mf_stale=1" & exit /b)
rem Каждый перечисленный выход обязан существовать и совпадать по размеру.
for /f "usebackq tokens=1,* delims==" %%a in ("!_mfp!") do (
	if "%%a"=="output" (
		set "_mf_out=%%b"
		for /f "tokens=1,* delims=|" %%x in ("!_mf_out!") do (
			set "_mf_osz=%%x"
			set "_mf_opath=%%y"
			if not exist "!_mf_opath!" exit /b
			for %%B in ("!_mf_opath!") do set "_mf_real=%%~zB"
			if not "!_mf_real!"=="!_mf_osz!" exit /b
		)
	)
)
set "_mf_complete=1"
exit /b

rem --- D2. Выходы прошлого прогона при overwrite_existing=yes ---
rem S11: и при overwrite_existing=no, когда manifest обесценен (_mf_stale) и файл
rem перекодируется.
rem Зовётся ПОСЛЕ успеха всех частей: удаление до кодирования при провале оставляло
rem пользователя без единого выхода. Иначе прогон с меньшим числом частей оставлял
rem старые "(part.k)" на диске - вне нового manifest, вперемешку с новыми. Список
rem берётся из manifest, а не из маски имени: удаляется только то, что этот вход
rem действительно создал. Фильтры: каталог выхода (manifest из перенесённого дерева
rem назначения указывает в старое место), текущее расширение (выход в прежнем формате
rem новым прогоном не пересоздаётся), сам входной файл (при destination == source
rem прошлый выход бывает текущим входом) и выходы нового прогона (список в %4).
rem Сравнение - по короткой форме %%~s: она одна у длинного и 8.3-написания пути; у
rem выходов нового прогона - короткий каталог плюс имя (при dry_run файла может не быть).
rem dry_run ничего не удаляет, а называет (D7). Паритет с .sh/.ps1.
rem Список выходов прошлого прогона читается из _mf_read, нового — из _pg_new.
:commit_manifest
set "_cm_mf=!_mf!"
set "_cm_old=!_mf!.previous.!RANDOM!!RANDOM!"
set "_cm_saved="
if exist "!_cm_old!" goto :_cm_fail
if not exist "!_cm_mf!.tmp" goto :_cm_fail
rem Перенаправление в каталог может не установить errorlevel. Нельзя передавать
rem такой путь в move: каталог заменил бы manifest, после чего ушли бы старые выходы.
if exist "!_cm_mf!.tmp\" goto :_cm_fail
if exist "!_cm_mf!\" goto :_cm_fail
rem Пробел перед || попал бы в саму строку echo и сломал точную проверку ниже.
>>"!_cm_mf!.tmp" echo state=complete|| goto :_cm_fail
findstr /l /x /c:"state=complete" "!_cm_mf!.tmp" >nul 2>&1
if errorlevel 1 goto :_cm_fail
if exist "!_mf_read!" (
	copy /y "!_mf_read!" "!_cm_old!" >nul 2>&1
	if errorlevel 1 goto :_cm_fail
	set "_cm_saved=1"
)
move /y "!_cm_mf!.tmp" "!_cm_mf!" >nul 2>&1
if errorlevel 1 goto :_cm_fail
if defined _cm_saved (
	set "_pg_mf=!_cm_old!"
	if defined _pg_new call :purge_manifest_outputs
	del "!_cm_old!" 2>nul
)
if defined _mf_legacy del "!_mf_legacy!" 2>nul
exit /b 0
:_cm_fail
if defined _cm_saved del "!_cm_old!" 2>nul
echo [FAIL] Не удалось записать manifest: !_cm_mf!; выходы прошлого прогона сохранены
call :log_msg "FAIL" "Не удалось записать manifest: !_cm_mf!; выходы прошлого прогона сохранены"
set /a "total_fail+=1"
exit /b 1

:purge_manifest_outputs
set "_pg_ext=.!current_format_out!"
if not exist "!_pg_mf!" exit /b
for %%S in ("!full_path!") do set "_pg_in=%%~sfS"
for /f "usebackq tokens=1,* delims==" %%a in ("!_pg_mf!") do (
	if "%%a"=="output" (
		set "_pg_line=%%b"
		for /f "tokens=1,* delims=|" %%x in ("!_pg_line!") do (
			if exist "%%y" for %%O in ("%%y") do (
				set "_pg_attr=%%~aO"
					set "_pg_keep="
					set "_ea_conflict="
					set "out_audio=%%~fO"
					call :protect_extract_source
					if defined _ea_conflict set "_pg_keep=1"
			for /f "usebackq delims=" %%N in ("!_pg_new!") do for %%P in ("%%N") do if /i "%%~sdpP%%~nxP"=="%%~sdpO%%~nxO" set "_pg_keep=1"
				if not defined _pg_keep if not "!_pg_attr:~0,1!"=="d" if /i "%%~sdpO"=="!_pg_dir!" if /i not "%%~sfO"=="!_pg_in!" if /i "%%~xO"=="!_pg_ext!" (
					if "%dry_run%"=="yes" (
						echo [DRY-RUN] после успешного кодирования был бы удалён выход прошлого прогона: %%~fO& call :log_msg "INFO" "[DRY-RUN] после успешного кодирования был бы удалён выход прошлого прогона: %%~fO"
					) else (
						echo [INFO] Удаление выхода прошлого прогона: %%~fO& call :log_msg "INFO" "Удаление выхода прошлого прогона: %%~fO"
						del "%%~fO"
					)
				)
			)
		)
	)
)
exit /b

rem --- Предупреждение об именах с '!' (см. вызов выше). Весь блок под ---
rem     disabledelayedexpansion: иначе literal '!' в findstr съедается delayed expansion,
rem     а '!' в именах терялся бы при echo. Enum через findstr — только имена, содержащие '!'.
:warn_bang_names
setlocal disabledelayedexpansion
rem Два %random% (delayed expansion здесь выключен, поэтому не !random!): одиночный
rem даёт 32768 имён, и параллельные запуски делили бы один temp-файл.
set "_bang_tmp=%temp%\ffbang_%random%%random%.txt"
(for /r "%folder_sources%" %%a in (%format_files_in_pattern%) do @echo %%~nxa) 2>nul | findstr /c:"!" > "%_bang_tmp%"
for /f "usebackq delims=" %%z in ("%_bang_tmp%") do echo [WARN] Имя с '!' не поддерживается CMD-версией (файл будет пропущен/упадёт) - используйте SH/PS1: %%z
del "%_bang_tmp%" 2>nul
endlocal
exit /b
