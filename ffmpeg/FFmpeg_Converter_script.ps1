# ============================================================
# FFmpeg Converter Script (PowerShell)
# ============================================================

# Перехват ошибок верхнего уровня: пишем строку с номером в Error-stream и
# пере-выбрасываем (break) как терминирующую — её ловит вызывающий: CLI падает с
# ненулевым кодом, GUI читает через EndInvoke()/$ps.Streams.Error.
trap {
	Write-Error "LINE $($_.InvocationInfo.ScriptLineNumber): $_"
	break
}

# F1. У New-Item нет -LiteralPath ни в одной версии PowerShell, поэтому каталоги/файлы
# по путям из пользовательского дерева создаём через .NET. GetUnresolvedProviderPathFromPSPath
# разворачивает относительный путь по ТЕКУЩЕМУ $PWD провайдера (у голого [IO.Path]::GetFullPath
# берётся process CWD, который в PowerShell расходится с $PWD) и не трогает [ ] ? * как маску.
function New-DirLiteral {
	param([string]$Path)
	[System.IO.Directory]::CreateDirectory(
		$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)) | Out-Null
}
function New-EmptyFileLiteral {
	param([string]$Path)
	[System.IO.File]::WriteAllText(
		$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path), '')
}

# --- F-path. Нормализация корневых путей ---
# config.ini один на три платформы, но нормализация разделителей была односторонней
# ('\' -> разделитель платформы). Два следствия, оба ловятся здесь:
#   1) `source = C:/video/in` работал в SH и ронял PS1: $file.DirectoryName отдаёт
#      'C:\video\in\sub', strip-префикс 'C:/video/in' не срабатывал и путь выхода
#      становился мусором ('C:/video/out' + 'C:\video\in\sub\');
#   2) хвостовой разделитель (`source = D:\video\in\`) съедал ведущий разделитель
#      относительного пути, и выход уезжал в `D:\video\outsub\`.
# Корень диска ('C:\') и корень UNC-шары трогать нельзя — там разделитель значащий.
function Normalize-FolderPath {
	param([string]$Path)
	if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
	$s = [string][System.IO.Path]::DirectorySeparatorChar
	$p = $Path.Replace('/', $s).Replace('\', $s)
	$trimmed = $p.TrimEnd($s[0])
	if ($trimmed.Length -eq 0) { return $p }              # корень POSIX '/'
	if ($trimmed -match '^[A-Za-z]:$') { return $trimmed + $s }   # корень диска 'C:\'
	return $trimmed
}
$folder_sources     = Normalize-FolderPath $folder_sources
$folder_destination = Normalize-FolderPath $folder_destination
if ($env:FFCONV_REMOTE_SELFTEST -eq '1') {
	$folder_sources = $folder_destination = [IO.Path]::GetTempPath()
	$enable_log = 'no'
}

# --- E1. Проверка окружения ---
$_isGui = [bool]$env:FFMPEG_GUI_PROGRESS_FILE -or [bool]$guiProgressFile

# Пауза «нажмите Enter» — только в интерактивной консоли. Под GUI её нет по определению,
# а в cron/CI stdin перенаправлен: Read-Host ждал бы EOF, и джоба стояла бы на паузе
# вместо того, чтобы сразу отдать exit code. Паритет с pause_prompt в .sh.
function Pause-Prompt {
	param([string]$Text)
	if ($_isGui) { return }
	try { if ([Console]::IsInputRedirected) { return } } catch {}
	Read-Host $Text | Out-Null
}

# --- GUI-прогресс (переменная из Runspace или env) ---
# Файл прогресса и Write-GUIProgress стоят ДО первой проверки конфига: каждый
# отказ до начала обработки (`exit 1`) обязан записать state=failed с причиной.
# Функция в PowerShell определяется только когда до неё дошло исполнение, и
# стоявшая ниже, она была недоступна ранним отказам — GUI получал «без отчёта».
if (-not $guiProgressFile) { $guiProgressFile = $env:FFMPEG_GUI_PROGRESS_FILE }
if (-not $guiCancelFile)   { $guiCancelFile   = $env:FFMPEG_GUI_CANCEL_FILE }

# --- Запись GUI-прогресса ---
$script:guiResults = [Collections.Generic.List[string]]::new()
$script:guiPlans = [Collections.Generic.List[string]]::new()
function Add-GUIResult([string]$Path) {
	if ($guiProgressFile -and $dry_run -ne 'yes') { $script:guiResults.Add($Path) }
}

function Write-GUIProgress {
	# F17. state/exitCode/message — контракт с GUI. Раньше воркер писал финальное
	# «Готово» независимо от countFail, а `exit 1` не создаёт ErrorRecord, поэтому GUI
	# не мог отличить успешный батч от провального и показывал «Готово» после ошибок.
	# $Phase — подпись фазы удалённого пути (отправка → очередь/ожидание карты →
	# кодирование → скачивание). Локальный путь состоит из одной фазы и подписи
	# не ставит; удалённый без неё показывал «ничего не происходит» минутами,
	# что неотличимо от зависания.
	param([int]$FilePercent = 0, [string]$CurrentFile = "", [string]$Command = "",
	      [ValidateSet("running","success","failed","cancelled","empty")][string]$State = "running",
	      [int]$ExitCode = -1, [string]$Message = "", [string]$Phase = "")
	if (-not $guiProgressFile) { return }
	if ($Command) {
		$script:_lastCommand = $Command
		if ($dry_run -eq 'yes') { $script:guiPlans.Add($Command) }
	}
	if ($State -eq 'success' -and $script:guiPlans.Count) { $script:_lastCommand = $script:guiPlans -join ' | ' }
	if ($State -eq 'success') { $script:fileNum = $script:totalFiles }
	if ($script:partCount -gt 1 -and $State -eq 'running') {
		$FilePercent = [Math]::Floor((100 * $script:partIndex + $FilePercent) / $script:partCount)
	}
	$totalPct = if ($script:totalFiles -gt 0) { [Math]::Floor(($script:fileNum - 1 + $FilePercent / 100) * 100 / $script:totalFiles) } else { 0 }
	$totalPct = [Math]::Max(0, [Math]::Min(100, $totalPct))
	if ($State -eq "running") {
		$script:lastGuiFilePercent = $FilePercent
		$script:lastGuiTotalPercent = $totalPct
	} elseif ($State -in @("failed","cancelled")) {
		$FilePercent = [int]$script:lastGuiFilePercent
		$totalPct = [int]$script:lastGuiTotalPercent
	}
	$data = [ordered]@{
		state        = $State
		exitCode     = $ExitCode
		message      = $Message
		filePercent  = $FilePercent
		totalPercent = $totalPct
		fileNum      = $script:fileNum
		totalFiles   = $script:totalFiles
		currentFile  = if ($CurrentFile) { $CurrentFile } else { "" }
		phase        = $Phase
		ok           = $script:countOk
		fail         = $script:countFail
		skip         = $script:countSkip
		left         = [int]$script:AsrNotProcessed
		localFallback = [int]$script:countLocalFallback
		command      = if ($script:_lastCommand) { $script:_lastCommand } else { "" }
		results      = @(if ($State -ne 'running') { $script:guiResults.ToArray() })
		pid          = 0
	}
	# Пишем в соседний temp и подменяем целиком: GUI читает этот файл таймером каждые
	# 400 мс, и при прямой записи он регулярно попадал на полузаписанный JSON —
	# ConvertFrom-Json падал в пустой catch, а прогресс замирал до следующего тика.
	# Замена файла целиком означает, что читатель видит либо старую версию, либо новую.
	# Путь резервной копии обязателен: PowerShell превращает $null в пустую строку, и
	# трёхаргументный Replace падает с «The path is not of a legal form» — прогресс
	# замирал бы на первой же записи. Копию сразу удаляем, она нужна только API.
	# Replace/Move конкурируют с ReadAllText из таймера GUI (400 мс): если тик
	# открыл файл ровно в этот момент, вызов бросает IOException. Одиночная
	# попытка в пустом catch означала потерянную запись — и если терялась
	# ПОСЛЕДНЯЯ, успешный батч показывался как «Ошибка (state='running')».
	# Для итогового состояния оставляем время пережить полный тик таймера.
	$attempts = if ($State -eq 'running') { 3 } else { 6 }
	for ($_try = 1; $_try -le $attempts; $_try++) {
		try {
			$_tmp = "$guiProgressFile.tmp"
			[System.IO.File]::WriteAllText($_tmp, ($data | ConvertTo-Json))
			if ([System.IO.File]::Exists($guiProgressFile)) {
				$_bak = "$guiProgressFile.bak"
				[System.IO.File]::Replace($_tmp, $guiProgressFile, $_bak)
				[System.IO.File]::Delete($_bak)
			} else {
				[System.IO.File]::Move($_tmp, $guiProgressFile)
			}
			break
		} catch {
			if ($_try -lt $attempts) {
				Start-Sleep -Milliseconds (40 * $_try)
				continue
			}
			$warning = "Не удалось записать состояние GUI ($State): $($_.Exception.Message)"
			if (Test-Path -LiteralPath Function:\Log-Msg) { Log-Msg 'WARN' $warning }
			else { Write-Warning $warning }
			Remove-Item -LiteralPath $_tmp -Force -ErrorAction SilentlyContinue
		}
	}
}

if ([string]::IsNullOrWhiteSpace($folder_sources) -or !(Test-Path -LiteralPath $folder_sources)) {
	Write-Host "`n[ОШИБКА] Папка источника не найдена: $folder_sources`n"
	Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "Папка источника не найдена: $folder_sources"
	Pause-Prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
}

if ([string]::IsNullOrWhiteSpace($folder_destination)) {
	Write-Host "`n[ОШИБКА] Папка назначения не задана`n"
	Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "Папка назначения не задана"
	Pause-Prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
}
# CreateDirectory идемпотентен — предварительный Test-Path не нужен.
# D7. Dry-run только печатает команды — корень destination тоже не создаём: холостой
# прогон оставлял каталог на диске и этим маскировал ошибку в самом пути.
if ($dry_run -ne "yes") { New-DirLiteral $folder_destination }

# Оба корня приводим к канонической форме СРАЗУ, пока не построен ни один путь: карта
# коллизий выходов склеивает ключ из $folder_destination, а пофайловая проверка
# канонизирует уже созданный каталог. При `destination = ..\out` две формы одного пути
# не совпадали строкой, и конфликт выходов печатался, но не предотвращался.
# Паритет с _canon_root в .sh.
function Resolve-RootPath {
	param([string]$Path)
	try {
		$rp = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath
		if ($rp) { return (Normalize-FolderPath $rp) }
	} catch {}
	return $Path
}
$stateModuleRoot = if ($guiAppDir) { $guiAppDir } else { $PSScriptRoot }
if (-not (Get-Command Get-FFconvStatePath -ErrorAction SilentlyContinue)) {
	. (Join-Path $stateModuleRoot 'state_paths.ps1')
}
$manifestDestination = Resolve-RootPath $folder_destination
$folder_sources     = Expand-FFconvWindowsPath (Resolve-RootPath $folder_sources)
$folder_destination = Expand-FFconvWindowsPath $manifestDestination

# ffmpeg обязателен ровно тогда, когда именно он и считает. При
# [remote] enabled = yes считает служба, и требовать локальный ffmpeg значило бы
# закрывать заявленный сценарий «тонкий клиент». Отсутствие НЕ бесплатно: без
# него недоступны проверка скачанного результата и определение длительности —
# поэтому говорим вслух, а ниже отдельно отказываем там, где без него нельзя.
$ffmpeg_available = $true
try { & $ffmpeg -version 2>&1 | Out-Null } catch { $ffmpeg_available = $false }
if (-not $ffmpeg_available) {
	if ($remote_enabled -eq 'yes') {
		Write-Host "`n[ПРЕДУПРЕЖДЕНИЕ] ffmpeg не найден ($ffmpeg), но [remote] enabled = yes — кодирование считает служба."
		Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Без локального ffmpeg отключены: проверка скачанного результата и определение длительности.`n"
	} else {
		Write-Host "`n[ОШИБКА] ffmpeg не найден: $ffmpeg`n"
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "ffmpeg не найден: $ffmpeg"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
}

# --remote-selftest проверяет службу конвертации, и распознавание при нём не
# включается: иначе самопроверка отказывала с неверной причиной («[remote]
# выключен» — его выключил режим распознавания) и оставляла каталог прогона.
if ($asr_enabled -eq 'yes' -and $env:FFCONV_REMOTE_SELFTEST -eq '1') {
	Write-Host "[ПРЕДУПРЕЖДЕНИЕ] --remote-selftest: [asr] enabled = yes не действует — проверяется служба конвертации."
	$asr_enabled = 'no'
}
# Распознавание не конвертирует: [split], скорость и контейнер к нему не относятся,
# и их проверки ниже (чч-мм-сс, диапазон скорости, контейнер с кодеками) не должны
# останавливать режим из-за настроек, которые он не применяет. Паритет с .sh.
if ($asr_enabled -eq 'yes') {
	$start_coding = ':-:'; $length_coding = ':-:'; $playback_speed = ':-:1.0'; $output_container = ':-:mp4'
	$contact_sheet = '0'; $create_frame = 'no'
}

# --- Парсинг настроек (формат :+:value или :-:value) ---
$_, $video_codec_status, $video_codec_value = $video_codec -split ":"
$_, $video_number_frames_status, $video_number_frames_value = $video_number_frames -split ":"
$_, $video_bitrate_status, $video_bitrate_value = $video_bitrate -split ":"
$_, $video_resolution_status, $video_resolution_value = $video_resolution -split ":"
$_, $video_rotation_status, $video_rotation_value = $video_rotation -split ":"
$_, $video_quality_status, $video_quality_value = $video_quality -split ":"
$_, $video_subtitles_status, $video_subtitles_value = $video_subtitles -split ":"

$_, $audio_codec_status, $audio_codec_value = $audio_codec -split ":"
$_, $audio_number_channels_status, $audio_number_channels_value = $audio_number_channels -split ":"
$_, $audio_bitrate_status, $audio_bitrate_value = $audio_bitrate -split ":"
$_, $audio_sampling_rate_status, $audio_sampling_rate_value = $audio_sampling_rate -split ":"
$_, $audio_normalize_status, $audio_normalize_value = $audio_normalize -split ":"

$_, $multithreads_status, $multithreads_value = $multithreads -split ":"
$_, $parallel_files_status, $parallel_files_value = $parallel_files -split ":"
$_, $hw_accel_status, $hw_accel_value = $hw_accel -split ":"
$_, $gpu_preset_status, $gpu_preset_value = $gpu_preset -split ":"
$_, $gpu_tune_status, $gpu_tune_value = $gpu_tune -split ":"
$_, $gpu_rc_status, $gpu_rc_value = $gpu_rc -split ":"
$_, $playback_speed_status, $playback_speed_value = $playback_speed -split ":"
$_, $keep_aspect_ratio_status, $keep_aspect_ratio_value = $keep_aspect_ratio -split ":"
$_, $output_container_status, $output_container_value = $output_container -split ":"
# Значения-перечисления — к каноническому виду (паритет с .sh/.cmd): локально switch/-eq
# и так без учёта регистра, но в JSON удалённой службы уезжало бы «LOUDNORM» как есть.
if ($hw_accel_value -in @('nvidia', 'intel', 'off')) { $hw_accel_value = "$hw_accel_value".ToLowerInvariant() }
if ($audio_normalize_value -in @('loudnorm', 'dynaudnorm')) { $audio_normalize_value = "$audio_normalize_value".ToLowerInvariant() }

# --- Формирование аудио-параметров ---
$set_audio_codec = if ($audio_codec_status -eq "+") { "-c:a $audio_codec_value" } else { "" }
$set_audio_number_channels = if ($audio_number_channels_status -eq "+") { "-ac $audio_number_channels_value" } else { "" }
$set_audio_bitrate = if ($audio_bitrate_status -eq "+") { "-b:a ${audio_bitrate_value}k" } else { "" }
$set_audio_sampling_rate = if ($audio_sampling_rate_status -eq "+") { "-ar $audio_sampling_rate_value" } else { "" }

# --- Формирование видео-параметров ---
$set_video_codec = if ($video_codec_status -eq "+") { $video_codec_value } else { "" }
$set_video_number_frames = if ($video_number_frames_status -eq "+") { "-r $video_number_frames_value" } else { "" }
$set_video_bitrate_orig = if ($video_bitrate_status -eq "+") { $video_bitrate_value } else { "" }
$set_video_resolution = if ($video_resolution_status -eq "+") { $video_resolution_value } else { "" }

# --- Многопоточность ---
$threads = if ($multithreads_status -eq "+") { $multithreads_value } else { "1" }
# parallel_files реализован ТОЛЬКО в .sh (там пул фоновых подоболочек); в PS1 и CMD параллельной
# ветки нет. Раньше значение просто молча игнорировалось: один и тот же config.ini на
# Linux давал параллель, на Windows — последовательную обработку, и нигде об этом не
# говорилось. Считать $parallel_count незачем — говорим вслух и работаем последовательно.
if ($parallel_files_status -eq "+" -and "$parallel_files_value" -match '^\d+$' -and [int]$parallel_files_value -gt 1) {
	Write-Host "[ПРЕДУПРЕЖДЕНИЕ] parallel_files=$parallel_files_value игнорируется: параллельная обработка файлов реализована только в SH-версии. Файлы обрабатываются последовательно."
}

# --- Аппаратное ускорение (nvidia / intel / off) ---
$use_hw_accel = $false
$hw_accel_type = ""
$hw_decode_args = @()
# F33. Сначала РАЗРЕШАЕМ нужный энкодер, затем проверяем, что он есть в сборке,
# и только тогда включаем hardware. Раньше искали ЛЮБОЕ вхождение имени семейства
# (nvenc/qsv) в списке энкодеров — это давало два скрытых дефекта:
#   • сборка с h264_nvenc, но без av1_nvenc, для libsvtav1 подставляла несуществующий
#     av1_nvenc — падал каждый файл;
#   • кодек вне маппинга (например libvpx-vp9) оставался программным, но
#     -hwaccel_output_format cuda уже включался → софт получал hardware-кадры
#     («Impossible to convert between the formats»).
# Без локального ffmpeg (тонкий клиент, [remote] enabled = yes) спрашивать список
# энкодеров не у кого: CommandNotFoundException — терминирующая, проходит сквозь
# `2>&1 | Out-String` и уходит в top-level trap, обрывая весь пакет ДО первого файла.
# Дефолт шаблона hw_accel = +intel делал это поведением по умолчанию. Паритет с .sh.
if ($hw_accel_status -eq "+" -and $hw_accel_value -ne "off" -and -not $ffmpeg_available) {
	Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Локального ffmpeg нет — аппаратное ускорение не проверяется, выбор энкодера остаётся за службой."
}
# Решение «какой энкодер и включать ли hardware» — чистая функция над значением
# hw_accel, кодеком и выводом `ffmpeg -encoders`: тест (test_09) берёт её из этого
# файла разбором AST, как цепочки фильтров. Прежняя инлайн-копия в тесте разошлась
# с кодом (подстрочный поиск вместо якоря, без готовых GPU-имён). Предупреждение
# функция возвращает, печатает вызывающий.
function Resolve-HwEncoder {
	param([string]$HwAccelValue, [string]$VideoCodec, [string]$EncodersList)
	$r = @{ UseHwAccel = $false; Type = ""; DecodeArgs = @(); Codec = $VideoCodec; Warning = "" }
	$hw_suffix = ""; $hw_label = ""; $hw_try_args = @(); $hw_try_type = ""
	switch ($HwAccelValue) {
		"nvidia" { $hw_suffix = "_nvenc"; $hw_label = "NVENC"; $hw_try_type = "nvidia"; $hw_try_args = @("-hwaccel", "cuda", "-hwaccel_output_format", "cuda") }
		"intel"  { $hw_suffix = "_qsv";   $hw_label = "QSV";   $hw_try_type = "intel";  $hw_try_args = @("-hwaccel", "qsv", "-hwaccel_output_format", "qsv") }
		# off — документированное значение config.ini.example: процессор, без предупреждения.
		"off"    { }
		# Опечатка в значении (+nvida, +amd) означала «считаем на процессоре» — молча.
		default  { $r.Warning = "[ПРЕДУПРЕЖДЕНИЕ] Неизвестное значение [gpu] hw_accel = '$HwAccelValue' (ожидается nvidia, intel или off). Кодирование идёт на процессоре." }
	}
	if (-not $hw_suffix -or -not $VideoCodec) { return $r }
	# Кандидат: маппинг software→GPU либо уже готовое GPU-имя от пользователя.
	$hw_candidate = switch -Regex ($VideoCodec) {
		'^libx264$'    { "h264$hw_suffix"; break }
		'^libx265$'    { "hevc$hw_suffix"; break }
		'^libsvtav1$'  { "av1$hw_suffix";  break }
		([regex]::Escape($hw_suffix) + '$') { $VideoCodec; break }
		default        { "" }
	}
	if (-not $hw_candidate) {
		$r.Warning = "[ПРЕДУПРЕЖДЕНИЕ] У кодека $VideoCodec нет $hw_label-варианта. Используется программное кодирование."
	# Якорим имя по границам столбца: подстрочный match поймал бы av1_nvenc
	# в строке про av1_nvenc_hypothetical и наоборот.
	} elseif ($EncodersList -match "(?m)^\s*[A-Z.]+\s+$([regex]::Escape($hw_candidate))(\s|$)") {
		$r.UseHwAccel = $true
		$r.Type = $hw_try_type
		$r.DecodeArgs = $hw_try_args
		$r.Codec = $hw_candidate
	} else {
		$r.Warning = "[ПРЕДУПРЕЖДЕНИЕ] Энкодер $hw_candidate отсутствует в данной сборке ffmpeg. Используется программное кодирование."
	}
	return $r
}
if ($hw_accel_status -eq "+" -and $ffmpeg_available -and $remote_enabled -ne 'yes' -and
    $asr_enabled -ne 'yes' -and $merge_files -ne 'yes' -and $extract_audio_copy -ne 'yes' -and
    $create_frame -ne 'yes' -and $copy_codecs -ne 'yes' -and $audio_only -ne 'yes' -and (-not $contact_sheet -or $contact_sheet -eq '0')) {
	$encoders_list = ''
	$probe = $null
	try {
		$psi = [Diagnostics.ProcessStartInfo]::new($ffmpeg, '-encoders')
		$psi.UseShellExecute = $false
		$psi.CreateNoWindow = $true
		$psi.RedirectStandardOutput = $true
		$psi.RedirectStandardError = $true
		$probe = [Diagnostics.Process]::Start($psi)
		$encodersTask = $probe.StandardOutput.ReadToEndAsync()
		$errorTask = $probe.StandardError.ReadToEndAsync()
		if ($probe.WaitForExit(5000)) { $encoders_list = $encodersTask.Result + $errorTask.Result }
		else { $probe.Kill() }
	} catch { Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Не удалось опросить локальные энкодеры FFmpeg: $_" }
	finally { if ($probe) { $probe.Dispose() } }
	$hw = Resolve-HwEncoder -HwAccelValue $hw_accel_value -VideoCodec $set_video_codec -EncodersList $encoders_list
	if ($hw.Warning) { Write-Host $hw.Warning }
	$use_hw_accel = $hw.UseHwAccel
	$hw_accel_type = $hw.Type
	$hw_decode_args = $hw.DecodeArgs
	$set_video_codec = $hw.Codec
}

# --- Время начала и длительности ---
# «чч-мм-сс» → секунды. Формат проверяем ДО каста: [int]"1:00:00" бросает исключение,
# которое подхватывает trap, и весь батч обрывался невнятной ошибкой вместо указания на
# конкретное поле. Паритет с check_hms в .sh и :check_hms в .cmd.
function ConvertTo-Seconds {
	param([string]$Value, [string]$What)
	if ($Value -notmatch '^\s*(\d{1,2})-(\d{1,2})-(\d{1,2})\s*$') {
		Write-Host "`n[ОШИБКА] ${What}: ожидается чч-мм-сс (например 00-01-30), получено: '$Value'`n"
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "${What}: ожидается чч-мм-сс (например 00-01-30), получено: '$Value'"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	return [int]$Matches[1] * 3600 + [int]$Matches[2] * 60 + [int]$Matches[3]
}

$_, $start_coding_status, $start_coding_value = $start_coding -split ":"
if ($start_coding_status -eq "+") {
	$start_coding_value = ConvertTo-Seconds "$start_coding_value" "[split] start"
} else {
	$start_coding_value = 0
}

$_, $length_coding_status, $length_coding_value = $length_coding -split ":"
if ($length_coding_status -eq "+") {
	$length_coding_value = ConvertTo-Seconds "$length_coding_value" "[split] length"
	# Нулевая длительность (`length = +00-00-00`) проходила валидацию формата и
	# давала `-t 0`: ffmpeg честно создавал пустые файлы и отчитывался успехом.
	if ($length_coding_value -le 0) {
		Write-Host "`n[ОШИБКА] [split] length: длительность должна быть больше нуля, получено: '00-00-00'`n"
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "[split] length: длительность должна быть больше нуля"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	$set_length_coding = "-t $length_coding_value"
} else {
	$set_length_coding = ""
	$split_by_silence = "no"
}

# Суффикс " (part.N)", известный ЗАРАНЕЕ. При [split] start с ненулевым значением
# $num = @(start), часть всегда одна, и суффикс " (part.1)" добавляется гарантированно —
# значит имя выхода отличается от входа, и проверка «выход == вход» ниже обязана
# сверять имя С суффиксом. Иначе при in-place конвертации (destination == source)
# каждый файл получал ложный FAIL. Для [split] length число частей заранее неизвестно
# (нужна длительность), там проверка остаётся консервативной — см. её комментарий.
$part_suffix_known = ""
if ($start_coding_status -eq "+" -and $start_coding_value -ne 0) { $part_suffix_known = " (part.1)" }

# --- Цепочки фильтров -vf/-af ---
# Вынесены в функции, чтобы тест (test_09) проверял НАСТОЯЩУЮ сборку цепочек, взяв
# функцию из этого файла разбором AST: прежняя инлайн-копия в тесте уже разошлась с
# кодом. Функции выводят части цепочки поэлементно, поэтому вызывающий оборачивает
# вызов в @(): пустой вывод без него — $null, а `@() + $null` в PS 5.1 даёт массив
# из одного $null (осиротевший -vf с пустым значением).

# E5. Сборка цепочки видео-фильтров
function Get-VideoFilterChain {
	param([string]$RotationStatus, [string]$RotationValue, [string]$Resolution,
	      [string]$KeepAspectStatus, [string]$KeepAspectValue,
	      [string]$SpeedStatus, [string]$SpeedValue,
	      [bool]$UseHwAccel, [string]$HwAccelType)
	$parts = @()
	# rotation+GPU: CUDA-варианта фильтра поворота не существует. Если включён поворот
	# и используется GPU — вся цепочка фильтров переводится на CPU (transpose+scale),
	# иначе получилась бы несовместимая смесь CPU transpose + scale_cuda/scale_qsv.
	# force_cpu: поворот (нет CUDA-transpose) ИЛИ keep_aspect+разрешение (scale_cuda/qsv не умеют
	# pad hw-кадры → иная геометрия без letterbox). Тогда scale идёт через CPU (паритет с .sh).
	$force_cpu_filters = ($UseHwAccel -and (($RotationStatus -eq "+") -or ($KeepAspectStatus -eq "+" -and $KeepAspectValue -eq "yes" -and $Resolution)))
	$scale_backend = if ($force_cpu_filters) { "cpu" } else { $HwAccelType }

	# Поворот
	if ($RotationStatus -eq "+") {
		$parts += "transpose=$RotationValue"
	}

	# D4. Масштабирование с сохранением пропорций
	if ($Resolution) {
		$res_w, $res_h = $Resolution -split 'x'
		if ($KeepAspectStatus -eq "+" -and $KeepAspectValue -eq "yes") {
			# Только CPU scale+pad: keep_aspect с GPU всегда уходит сюда ($force_cpu_filters
			# выше), поэтому вариантов scale_cuda/scale_qsv с decrease здесь нет — не дыра.
			# force_divisible_by=2 обязателен: на нестандартных пропорциях
			# force_original_aspect_ratio=decrease даёт нечётную сторону
			# (1366×768 в рамку 1280×720 → 1280×719), а yuv420p-энкодеры такие
			# кадры не принимают — «height not divisible by 2», файл падает.
			$parts += "scale=trunc(min(${res_w}\,${res_h}*dar)/2)*2:trunc(min(${res_h}\,${res_w}/dar)/2)*2,setsar=1,pad=${res_w}:${res_h}:(ow-iw)/2:(oh-ih)/2"
		} else {
			switch ($scale_backend) {
				"nvidia" { $parts += "scale_cuda=${res_w}:${res_h},setsar=1" }
				"intel"  { $parts += "scale_qsv=${res_w}:${res_h},setsar=1" }
				default  { $parts += "scale=${res_w}:${res_h},setsar=1" }
			}
		}
	}

	# D6. Скорость воспроизведения (видео)
	if ($SpeedStatus -eq "+" -and $SpeedValue -ne "1.0") {
		$parts += "setpts=PTS/$SpeedValue"
	}

	# Hwdownload если нужен
	if ($UseHwAccel -and $parts.Count -gt 0) {
		$needs_download = $parts | Where-Object { $_ -notmatch '^(scale_cuda|scale_qsv|setsar|setpts)' }
		if ($needs_download) {
			$parts = @("hwdownload", "format=nv12") + $parts
		}
	}
	return $parts
}

# D6 (аудио) + D5. Каскад atempo и нормализация звука. Значение скорости вызывающий
# уже проверил (F15, 0 < speed <= 100): невалидное до этой функции не доходит.
function Get-AudioFilterChain {
	param([string]$SpeedStatus, [string]$SpeedValue, [string]$NormalizeStatus, [string]$NormalizeValue)
	$parts = @()
	if ($SpeedStatus -eq "+" -and $SpeedValue -ne "1.0") {
		$speed = [double]::Parse($SpeedValue, [System.Globalization.NumberStyles]::Float,
			[System.Globalization.CultureInfo]::InvariantCulture)
		if ($speed -gt 2.0) {
			$remaining = $speed
			while ($remaining -gt 2.0) {
				$parts += "atempo=2.0"
				$remaining = $remaining / 2.0
			}
			$parts += "atempo=" + $remaining.ToString([System.Globalization.CultureInfo]::InvariantCulture)
		} elseif ($speed -lt 0.5) {
			$remaining = $speed
			while ($remaining -lt 0.5) {
				$parts += "atempo=0.5"
				$remaining = $remaining / 0.5
			}
			$parts += "atempo=" + $remaining.ToString([System.Globalization.CultureInfo]::InvariantCulture)
		} else {
			$parts += "atempo=" + $speed.ToString([System.Globalization.CultureInfo]::InvariantCulture)
		}
	}

	# D5. Нормализация звука
	if ($NormalizeStatus -eq "+") {
		switch ($NormalizeValue) {
			"loudnorm"   { $parts += "loudnorm=I=-16:TP=-1.5:LRA=11" }
			"dynaudnorm" { $parts += "dynaudnorm" }
		}
	}
	return $parts
}

# --- A1. Формат и настройки видео/аудио ---
# Инициализируем ДО ветки audio_only: иначе при audio_only=yes $vf_parts остаётся
# неопределён, а PS1 5.1 даёт `@() + $null` = массив из одного $null (Count=1) →
# осиротевший `-vf` с пустым значением ломает каждый файл.
if ($contact_sheet -and $contact_sheet -cnotmatch '^(0|[2-9]|[12][0-9]|3[0-6])\z') {
	Write-GUIProgress -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "contact_sheet: укажите 0 или число кадров от 2 до 36."
	Write-Host "[ОШИБКА] contact_sheet: укажите 0 или число кадров от 2 до 36."
	Pause-Prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
}
if ([int]$contact_sheet -gt 0) { $create_frame = "yes" }
if (!$frame_interval) { $frame_interval = '1' }
if ($create_frame -eq 'yes' -and !$([int]$contact_sheet) -and $frame_interval -notmatch '^[1-9][0-9]{0,4}$') {
	Write-GUIProgress -State failed -ExitCode 1 -Message 'frame_interval: укажите 1–99999 секунд'
	Write-Host '[ОШИБКА] frame_interval: укажите 1–99999 секунд'
	Pause-Prompt "Нажмите [Enter], чтобы выйти..."
	exit 1
}

$vf_parts = @()
if ($audio_only -eq "yes") {
	# Контейнер и аудио-кодек выводятся из настроенного [audio] codec, а не жёстко mp3.
	switch ($(if ($audio_codec_status -eq "+") { $audio_codec_value })) {
		{ $_ -eq "libmp3lame" -or $_ -eq "mp3" } { $format_files_out = "mp3";  $set_audio_codec = "-c:a libmp3lame"; break }
		"aac"                                    { $format_files_out = "m4a";  $set_audio_codec = "-c:a aac"; break }
		{ $_ -eq "libopus" -or $_ -eq "opus" }   { $format_files_out = "opus"; $set_audio_codec = "-c:a libopus"; break }
		"flac"                                   { $format_files_out = "flac"; $set_audio_codec = "-c:a flac"; break }
		{ $_ -eq "libvorbis" -or $_ -eq "vorbis" } { $format_files_out = "ogg"; $set_audio_codec = "-c:a libvorbis"; break }
		default                                  { $format_files_out = "mp3";  $set_audio_codec = "-c:a libmp3lame" }
	}
	$video_settings_args = @("-vn")
} else {
	# D3. Выходной контейнер.
	#
	# Расширение выхода и имя muxer'а — РАЗНЫЕ вещи, и ffmpeg выводит muxer из
	# расширения. Для части привычных расширений такого muxer'а нет вовсе:
	# `container = +m4v` даёт сырой elementary-stream (файл, который не откроет ни
	# один плеер), `.mpg` и `.wmv` — не те муксеры, `.mts/.m2ts` — не находятся.
	# Отображаем известные случаи и говорим об этом вслух: молча отдать
	# неоткрываемый файл хуже, чем сменить расширение с объяснением.
	if ($output_container_status -eq "+") {
		$format_files_out = $output_container_value
		switch -Regex ($format_files_out) {
			'^m4v$'      { Write-Host "[ПРЕДУПРЕЖДЕНИЕ] [video] container = m4v: ffmpeg выберет по расширению raw-muxer вместо MP4. Использую mp4."; $format_files_out = "mp4" }
			'^mpg$'      { Write-Host "[ПРЕДУПРЕЖДЕНИЕ] [video] container = mpg: корректное имя контейнера — mpeg. Использую mpeg."; $format_files_out = "mpeg" }
			'^wmv$'      { Write-Host "[ПРЕДУПРЕЖДЕНИЕ] [video] container = wmv: контейнер называется asf. Использую asf."; $format_files_out = "asf" }
			'^(mts|m2ts)$' { Write-Host "[ПРЕДУПРЕЖДЕНИЕ] [video] container = $($format_files_out): контейнер называется mpegts. Использую mpegts."; $format_files_out = "mpegts" }
		}
	} else {
		$format_files_out = "mp4"
	}

	# E5/D4/D6. Цепочка видео-фильтров — Get-VideoFilterChain (выше).
	$vf_parts = @(Get-VideoFilterChain -RotationStatus $video_rotation_status -RotationValue $video_rotation_value `
		-Resolution $set_video_resolution -KeepAspectStatus $keep_aspect_ratio_status -KeepAspectValue $keep_aspect_ratio_value `
		-SpeedStatus $playback_speed_status -SpeedValue $playback_speed_value -UseHwAccel $use_hw_accel -HwAccelType $hw_accel_type)

	# Формирование codec-строки
	$set_video_codec_arg = if ($set_video_codec) { "-c:v $set_video_codec" } else { "" }

	# Настройки GPU-кодека (NVENC / QSV)
	$gpu_args = @()
	if ($use_hw_accel) {
		if ($gpu_preset_status -eq "+") { $gpu_args += @("-preset", $gpu_preset_value) }
		if ($hw_accel_type -eq "nvidia") {
			if ($gpu_tune_status -eq "+") { $gpu_args += @("-tune", $gpu_tune_value) }
			if ($gpu_rc_status -eq "+") { $gpu_args += @("-rc", $gpu_rc_value) }
		}
	}

	# Флаг качества по РЕШЁННОМУ энкодеру, а не по use_hw_accel: nvenc/qsv отвергают -crf.
	# При codec=*_nvenc/*_qsv с выключенным hw_accel всё равно нужен -cq/-global_quality.
	$crf_args = @()
	if ($video_quality_status -eq "+") {
		$crf_args = switch -Regex ($set_video_codec) {
			'_nvenc$' { @("-cq", $video_quality_value); break }
			'_qsv$'   { @("-global_quality", $video_quality_value); break }
			# AMF не имеет одиночного -qp: constant-quality = режим cqp + -qp_i/-qp_p/-qp_b.
			# Прежний общий `-qp N` ffmpeg отвергал — каждый AMF-файл падал.
			'_amf$'   { @("-rc", "cqp", "-qp_i", $video_quality_value, "-qp_p", $video_quality_value, "-qp_b", $video_quality_value); break }
			default   { @("-crf", $video_quality_value) }
		}
	}

	# Имя muxer для -f: mkv/ts — это расширения файла, а не имена форматов ffmpeg.
	# Расширение выходного файла не меняется, только аргумент -f.
	$muxer_out = switch ($format_files_out) { "mkv" { "matroska" } "ts" { "mpegts" } default { $format_files_out } }
	$video_settings_args = @("-f", $muxer_out)
	if ($set_video_codec_arg) { $video_settings_args += $set_video_codec_arg -split ' ' }
	if ($set_video_number_frames) { $video_settings_args += $set_video_number_frames -split ' ' }
	$video_settings_args += $gpu_args
	$video_settings_args += $crf_args
}

# D6. Скорость воспроизведения (аудио)
if ($playback_speed_status -eq "+" -and $playback_speed_value -ne "1.0") {
	# F15. Предпусковая валидация: каскад ниже делит remaining на 2.0 (или 0.5), поэтому
	# 0 остаётся нулём, а отрицательное уходит в минус — цикл не сходится и скрипт
	# зависает молча, ещё до первого файла. Допустим только конечный 0 < speed <= 100
	# (верхняя граница — предел одного звена atempo).
	$speed = 0.0
	$_speedOk = [double]::TryParse(
		$playback_speed_value,
		[System.Globalization.NumberStyles]::Float,
		[System.Globalization.CultureInfo]::InvariantCulture,
		[ref]$speed)
	if (-not $_speedOk -or [double]::IsNaN($speed) -or [double]::IsInfinity($speed) -or $speed -le 0 -or $speed -gt 100) {
		Write-Host ""
		Write-Host "[ОШИБКА] playback_speed должен быть числом в диапазоне 0 < speed <= 100 (получено: '$playback_speed_value')"
		Write-Host ""
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "playback_speed должен быть числом в диапазоне 0 < speed <= 100 (получено: '$playback_speed_value')"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
}
# D6 (каскад atempo) + D5 (нормализация) — Get-AudioFilterChain (выше).
# Значение вне loudnorm/dynaudnorm функция не применяет — говорим вслух, а не молча
# (сравнение без учёта регистра, как switch в функции). Паритет с .sh и .cmd.
if ($audio_normalize_status -eq "+" -and $audio_normalize_value -notin @("loudnorm", "dynaudnorm")) {
	Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Неизвестное значение [audio] normalize = '$audio_normalize_value' (ожидается loudnorm или dynaudnorm). Нормализация звука не применяется."
}
$af_parts = @(Get-AudioFilterChain -SpeedStatus $playback_speed_status -SpeedValue $playback_speed_value `
	-NormalizeStatus $audio_normalize_status -NormalizeValue $audio_normalize_value)

# --- Аудио-настройки в массив ---
$audio_settings_args = @()
if ($set_audio_codec) { $audio_settings_args += $set_audio_codec -split ' ' }
if ($set_audio_number_channels) { $audio_settings_args += $set_audio_number_channels -split ' ' }
if ($set_audio_bitrate) { $audio_settings_args += $set_audio_bitrate -split ' ' }
if ($set_audio_sampling_rate) { $audio_settings_args += $set_audio_sampling_rate -split ' ' }

$thread_args = @("-threads", $threads)

# --- F8. Кодек субтитров для режима meta зависит от контейнера ---
# mov_text живёт только в mp4/mov; mkv → srt, webm → webvtt. Раньше всегда ставился
# mov_text и ронял mkv/webm-выход. Для прочих контейнеров — mov_text (best-effort).
$sub_meta_codec = switch ($format_files_out) { "mkv" { "srt" } "webm" { "webvtt" } default { "mov_text" } }

# --- Подпись настроек для manifest ---
# Manifest обязан устаревать при смене ЛЮБОЙ настройки, определяющей содержимое выхода.
# Иначе прогон с другим контейнером/кодеком/фильтрами увидит «complete» от прошлого
# прогона и пропустит файл, так и не создав запрошенный результат. Число потоков и
# overwrite сюда не входят: они влияют на то, КАК считается выход, а не на то, каким он
# получится. Порядок и состав полей — паритет с SH; побайтового совпадения строки между
# платформами не требуется: чужая подпись просто не совпадёт и вызовет перекодирование —
# безопасное направление ошибки (лишняя работа, а не пропуск незаконченного файла).
# [video] bitrate входит в подпись ОТДЕЛЬНО: он собирается per-file (потолок по
# исходному битрейту), поэтому в $video_settings_args его нет. Без него смена
# `bitrate = +3000` на `+1500` не устаревала manifest, и весь пакет отвечал
# «Обработано: 0, Пропущено: N» без единого вызова ffmpeg.
$settings_sig = @(
	($video_settings_args -join ' '), ($audio_settings_args -join ' '),
	($vf_parts -join ','), ($af_parts -join ','),
	$format_files_out, $sub_meta_codec, $video_subtitles, $subtitles_style,
	$start_coding, $length_coding, $split_by_silence, $video_bitrate
) -join '|'
# При split_by_silence=yes границы частей задаются порогом/длительностью тишины: их смена
# меняет содержимое выходов, поэтому они обязаны обесценивать manifest. Вне режима split
# на выход не влияют — в подпись не добавляем (паритет с SH/CMD).
if ($split_by_silence -eq "yes") {
	$settings_sig = "$settings_sig|sil=$silence_threshold,$silence_duration"
}

# --- F8. Предпусковая проверка совместимости контейнера и кодеков ---
# Несовместимую пару (напр. webm + libx264/aac) отклоняем ДО пакета с понятной причиной.
if ($audio_only -ne "yes" -and $copy_codecs -ne "yes" -and $merge_files -ne "yes" -and $create_frame -ne "yes" -and $extract_audio_copy -ne "yes") {
	$_incompat = @()
	if ($format_files_out -eq "webm") {
		# Набор закреплён с обоих концов: без хвостового якоря `libvpxJUNK` и `vp9foo`
		# проходили бы как валидные. `av1*` — осознанный префикс (av1_nvenc/av1_qsv),
		# паритет с glob'ом `av1*` в SH.
		if ($set_video_codec -and $set_video_codec -notmatch '^(libvpx|libvpx-vp9|vp8|vp9|libsvtav1|libaom-av1)$' -and $set_video_codec -notmatch '^av1') {
			$_incompat += "  • WebM не поддерживает видеокодек '$set_video_codec' — нужен VP8/VP9/AV1 (смените [video] codec или [video] container)."
		}
		# Смотрим на РЕАЛЬНО сформированный аргумент, а не на значение из конфига: при
		# `codec = -aac` статус '-' и `-c:a` в ffmpeg не передаётся вовсе — контейнер
		# выберет дефолт сам, отклонять такую конфигурацию не за что.
		$_effAudioCodec = $set_audio_codec -replace '^-c:a\s+', ''
		if ($_effAudioCodec -and $_effAudioCodec.ToLower() -notmatch '^(libopus|opus|libvorbis|vorbis)$') {
			$_incompat += "  • WebM не поддерживает аудиокодек '$_effAudioCodec' — нужен Opus/Vorbis (смените [audio] codec или [video] container)."
		}
	}
	if ($_incompat.Count -gt 0) {
		Write-Host "`n[ОШИБКА] Несовместимая комбинация контейнера и кодеков:`n$($_incompat -join "`n")`n"
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "Несовместимая комбинация контейнера и кодеков"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
}

# --- Формат входных файлов ---
# F1. Позиционный -Path глоббит: корень с [ ] ? * превращается в маску и обход даёт 0 файлов
# (батч «успешно» завершается вхолостую). -LiteralPath отключает глоббинг, но при этом МОЛЧА
# игнорирует -Include — поэтому фильтр по расширению перенесён в Where-Object. -File заодно
# отсекает каталоги вида "season.mp4", которые старый -Include пропускал в Encode-File.
$_in_exts = @($format_files_in -split "," | ForEach-Object { "." + $_.Trim().TrimStart('.') } | Where-Object { $_ -ne "." })
# `.ffconv-partial-*` — недобитые temp-файлы прерванного прогона: они подпадают под
# фильтр расширений и в in-place режиме (destination == source) становились входами
# следующего запуска. Паритет с `! -name '.ffconv-partial-*'` в SH.
# -Force обязателен: без него Get-ChildItem пропускает скрытые и системные файлы и
# каталоги, а `find` в .sh и `for /r` в .cmd их обходят. Один и тот же каталог давал
# разный набор входов на разных платформах — молча, без единой строки в сводке.
$format_files_in_list = if ($env:FFCONV_REMOTE_SELFTEST -ne '1') { Get-ChildItem -LiteralPath $folder_sources -Recurse -File -Force |
	Where-Object { $_in_exts -contains $_.Extension -and -not $_.Name.StartsWith('.ffconv-partial-') }
}

# F-collision. Если каталог назначения лежит СТРОГО ВНУТРИ источника, рекурсивный обход
# подхватывает уже сконвертированные выходы и гонит их по кругу (или перекодирует поверх).
# Исключаем файлы под dest. GetFullPath канонизирует ../ и различия форм пути; сравнение
# регистронезависимое (Windows). dest == source (in-place) вложенностью НЕ считается —
# там файлы это источники, а коллизию «выход==вход» снимает пофайловая проверка ниже.
$_sep = [System.IO.Path]::DirectorySeparatorChar
# --- Канонизация пути для сравнения input/output ---
# GetFullPath разворачивает '..' и приводит разделители; файл существовать не обязан.
# Относительный путь сначала разворачивается по $PWD (см. New-DirLiteral): в dry_run
# destination не создан, Resolve-RootPath его не резолвит, и голый GetFullPath брал
# process CWD — сверка «выход == вход» и карта коллизий считали не тот каталог,
# в который настоящий прогон пишет.
function Get-CanonPath {
	param([string]$Path)
	try { return (Expand-FFconvWindowsPath ([System.IO.Path]::GetFullPath(
		$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)))) } catch {}
	try { return (Expand-FFconvWindowsPath ([System.IO.Path]::GetFullPath($Path))) } catch { return $Path }
}
# Ключ карты коллизий выходов: регистр опускается только там, где ФС его не различает
# (Windows, macOS). Паритет с collision_key в .sh: на Linux X.mp4 и x.mp4 — разные
# файлы, и безусловный нижний регистр давал ложный «конфликт выходов». $IsLinux в
# Windows PowerShell 5.1 не определена — там это $null, то есть регистр опускается.
# Карты с такими ключами — только New-CollisionMap: обычная @{} сама сравнивает
# ключи без учёта регистра, и на Linux конфликт оставался ложным.
function New-CollisionMap { return [System.Collections.Hashtable]::new([System.StringComparer]::Ordinal) }
$script:extractionInputKeys = $null
$script:extractionInputIds = $null
function Test-ExtractionInput {
	param([string]$Path)
	if ($null -eq $script:extractionInputKeys) {
		$script:extractionInputKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
		foreach ($source in $allBatchInputs) {
			[void]$script:extractionInputKeys.Add((Get-CollisionKey (Get-CanonPath $source.FullName)))
		}
	}
	if ($script:extractionInputKeys.Contains((Get-CollisionKey (Get-CanonPath $Path)))) { return $true }
	if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { return $false }

	# Снимок идентификаторов входов строится один раз; цель могла измениться между проверками.
	$id = (& fsutil.exe file queryfileid $Path 2>$null | Out-String).Trim()
	if ($LASTEXITCODE -ne 0 -or $id -notmatch '0x[0-9a-f]+$') { return $false }
	if ($null -eq $script:extractionInputIds) {
		$script:extractionInputIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
		foreach ($source in $allBatchInputs) {
			$sourceId = (& fsutil.exe file queryfileid $source.FullName 2>$null | Out-String).Trim()
			if ($LASTEXITCODE -eq 0 -and $sourceId -match '0x[0-9a-f]+$') {
				[void]$script:extractionInputIds.Add($sourceId)
			}
		}
	}
	return $script:extractionInputIds.Contains($id)
}

function Get-CollisionKey {
	param([string]$Path)
	if ($IsLinux) { return $Path }
	return $Path.ToLowerInvariant()
}
$canon_sources     = (Get-CanonPath $folder_sources).TrimEnd('\','/')
$canon_destination = (Get-CanonPath $folder_destination).TrimEnd('\','/')
$pathComparison = if ($IsLinux) { [StringComparison]::Ordinal } else { [StringComparison]::OrdinalIgnoreCase }
$dest_inside_source = $canon_destination.StartsWith($canon_sources + $_sep, $pathComparison)
if ($dest_inside_source) {
	$format_files_in_list = $format_files_in_list | Where-Object {
		-not ([System.IO.Path]::GetFullPath($_.FullName)).StartsWith($canon_destination + $_sep, $pathComparison)
	}
}

# --- J2. Счётчики ---
$allBatchInputs = @($format_files_in_list)
if ($selectedInputs) {
	# The worker enumerates the normalized source root, so normalize the selection too.
	$selectedPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
	foreach ($path in $selectedInputs) { [void]$selectedPaths.Add((Get-CanonPath $path)) }
	$format_files_in_list = @($format_files_in_list | Where-Object { $selectedPaths.Contains($_.FullName) })
}
$script:totalFiles  = ($format_files_in_list | Measure-Object).Count
$script:fileNum     = 0
$script:countOk     = 0
$script:countFail   = 0
$script:countSkip   = 0
$script:totalInBytes  = 0
$script:totalOutBytes = 0
$script:startTimeAll  = Get-Date

function Get-FileSize {
	param([string]$Path)
	try { return (Get-Item -LiteralPath $Path -ErrorAction Stop).Length } catch { return 0 }
}

# --- Относительный путь подпапки источника (с ведущим и хвостовым разделителем) ---
# Обе стороны канонизируем: прежнее regex-вычитание сырой строки $folder_sources
# совпадало только при побайтово совпадающей форме пути. `source = C:/video/in` в SH
# работал, а в PS1 $file.DirectoryName отдаёт 'C:\video\in\sub', вычитание не
# срабатывало и путь выхода становился мусором ('C:/video/out' + 'C:\video\in\sub\').
# Формула одна на Encode-File и на карту коллизий — иначе карта врёт.
function Get-RelDir {
	param([string]$Dir)
	$canonDir = Get-CanonPath $Dir
	if ($canonDir.Length -gt $canon_sources.Length -and
	    $canonDir.StartsWith([string]$canon_sources + [string]$_sep, $pathComparison)) {
		return $canonDir.Substring($canon_sources.Length) + [string]$_sep
	}
	return [string]$_sep
}

# --- Транзакционная запись: имя временного файла ---
# Временное имя строится ПРЕФИКСОМ, а не суффиксом, потому что расширение обязано
# сохраниться: без -f ffmpeg выводит muxer из расширения, а режимы copy_codecs и
# merge как раз идут с `-c copy` без -f. Суффиксное `.movie.mp4.partial` давало
# "Error initializing the muxer ... Invalid argument" на настоящем ffmpeg.
function Get-PartialPath {
	param([string]$Path)
	$dir = Split-Path $Path -Parent
	$leaf = Split-Path $Path -Leaf
	return (Join-Path $dir (".ffconv-partial-" + [Guid]::NewGuid().ToString("N").Substring(0, 16) + "-" + $leaf))
}

# Прогресс отправки в GUI. Объявлено ДО дот-сорса модуля намеренно: модуль
# определяет свою версию (Write-Progress) под guard'ом «функции ещё нет», и
# Write-Progress из фонового runspace до формы не доходит — фаза отправки в GUI
# оставалась без индикатора вовсе, хотя на файле в 3 ГБ это и есть долгая часть.
# Комментарий в модуле обещал это переопределение, а его не существовало.
function Write-RemoteUploadProgress {
	param([int64]$Done, [int64]$Total)
	if ($Total -le 0) { return }
	$pct = [int]($Done * 100 / $Total)
	if ($guiProgressFile) {
		Write-GUIProgress -FilePercent $pct -CurrentFile $script:_remoteUploadName -Phase 'отправка'
	} else {
		Write-Progress -Activity "Отправка на сервер" -PercentComplete $pct
	}
}

# Удалённый бэкенд — отдельный модуль: только объявляет функции, ничего не делает сам.
#
# $PSScriptRoot здесь НЕ работает и не может: GUI подаёт этот файл строкой через
# PowerShell.AddScript(), а у строкового скрипта автоматическая $PSScriptRoot равна
# пустой строке И ПЕРЕКРЫВАЕТ значение, выставленное через SessionStateProxy. Join-Path
# на пустой строке бросает «Cannot bind argument to parameter 'Path'», top-level trap
# делает break — воркер умирал до первого файла, и так вело себя ВСЁ, что запускалось из
# GUI и из EXE. Каталог приходит отдельной переменной $guiAppDir, которую AddScript не
# трогает. В EXE функции модуля вклеены в ту же строку (build_exe.ps1) — тогда искать
# файл не нужно вовсе, и проверка по объявленной функции надёжнее проверки пути.
if (-not (Get-Command Set-RemoteActive -ErrorAction SilentlyContinue)) {
	$_appRoot = if ($guiAppDir) { $guiAppDir } elseif ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
	$_remoteModule = Join-Path $_appRoot 'remote_client.ps1'
	if (Test-Path -LiteralPath $_remoteModule) { . $_remoteModule }
}
# Распознавание речи — второй модуль того же устройства и по тем же правилам:
# каталог из $guiAppDir, в EXE функции уже вклеены (проверка по объявленной функции).
if (-not (Get-Command Invoke-AsrRun -ErrorAction SilentlyContinue)) {
	$_appRoot = if ($guiAppDir) { $guiAppDir } elseif ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
	$_asrModule = Join-Path $_appRoot 'asr_client.ps1'
	if (Test-Path -LiteralPath $_asrModule) { . $_asrModule }
}

# --- Откат на локальный ffmpeg: только по ключу и только шумно ---
# Отказ от МОЛЧАЛИВОГО отката остаётся в силе и обоснован: тихий переход на
# процессор на двухстах файлах неотличим от зависания. Но между «тихо считать
# локально» и «бросить остаток пакета, если служба легла на сотом файле» есть
# третье поведение, и выбирает его пользователь, а не мы за него.
#
# Умолчание [remote] on_failure = abort — прежнее поведение до буквы. При
# on_failure = local каждый откат печатает причину, попадает в отдельный счётчик
# сводки и делает код возврата ненулевым.
$script:countLocalFallback = 0
# Проверку отмены отдаём модулю: длинные фазы (отправка гигабайтов, скачивание
# результата) шли до конца, сколько бы раз пользователь ни нажал «Остановить».
$script:RemoteCancelCheck = { [bool]($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) }
# Распознавание: запрос молчит до получаса — модулю отдаём проверку отмены и
# «тик» для строки прогресса GUI (раз в 5 с: «ждём сервер мм:сс»).
$script:AsrCancelCheck = { [bool]($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) }
$script:AsrTick = {
	param([int]$Elapsed)
	if ($guiProgressFile) {
		Write-GUIProgress -FilePercent $script:AsrTickPercent -CurrentFile $script:AsrTickFile -Phase ("{0}, ждём сервер {1}" -f $script:AsrTickPhase, (Format-AsrTs $Elapsed))
	}
}

function Test-RemoteFallbackAllowed {
	param([string]$Name, [string]$Reason)
	if ($remote_on_failure -ne 'local') { return $false }
	# Отмена пользователем (Stop) — не «служба недоступна»: считать файл локально
	# после явной остановки значит проигнорировать саму остановку.
	if ($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) {
		Log-Msg "WARN" "${Name}: $Reason, но прогон остановлен — локально не считаем"
		return $false
	}
	# Тонкий клиент без ffmpeg откатываться некуда — честнее сказать это вслух.
	if (-not $ffmpeg_available) {
		Log-Msg "WARN" "${Name}: $Reason, а локального ffmpeg нет — откат невозможен"
		return $false
	}
	Write-Host "[ПРЕДУПРЕЖДЕНИЕ] ${Name}: $Reason — считаем локально (on_failure = local)."
	Log-Msg "WARN" "${Name}: $Reason — откат на локальный ffmpeg"
	$script:countLocalFallback++
	return $true
}

# --- Публикация результата: общая для локального и удалённого путей ---
# Логика обязана существовать в одном экземпляре: разойдись она между путями,
# «успех» значил бы разное, и сводка ok/fail перестала бы что-либо значить.
#
# $Verify есть только у удалённого пути и именно поэтому необязателен: размер и
# читаемость проверяются у СКАЧАННОГО файла. Локальный ffmpeg с rc=0 нулевого
# файла не оставляет, а оборванная загрузка — запросто; включать же проверку и
# локально значило бы декодировать каждый выход вторым проходом целиком.
function Test-ConversionCancelled {
	return ($guiCancelFile -and [IO.File]::Exists($guiCancelFile))
}

function Invoke-FFmpegProcess {
	param([string[]]$Arguments)
	$script:ffmpegExit = 1
	if (Test-ConversionCancelled) { return }
	$child = [Diagnostics.Process]::new()
	try {
		$start = $child.StartInfo
		$start.FileName = $ffmpeg
		$start.UseShellExecute = $false
		$start.CreateNoWindow = $true
		$start.RedirectStandardError = $true
		$start.RedirectStandardOutput = $true
		$start.Arguments = ($Arguments | ForEach-Object {
			'"' + (($_ -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
		}) -join ' '
		$null = $child.Start()
		$stderr = $child.StandardError.ReadToEndAsync()
		$stdout = $child.StandardOutput.ReadToEndAsync()
		while (!$child.WaitForExit(150)) {
			if (Test-ConversionCancelled) { return }
		}
		if (!(Test-ConversionCancelled)) { $script:ffmpegExit = $child.ExitCode }
		($stderr.Result + $stdout.Result) -split "\r?\n"
	} catch {
		$script:ffmpegExit = 1
		Write-Host $_
	} finally {
		try { if (!$child.HasExited) { $child.Kill(); $child.WaitForExit() } } catch {}
		$child.Dispose()
	}
}

# До записи manifest любую замену можно отменить, включая сбой следующей части.
function Complete-Parts([switch]$Frames) {
	$committed = $false
	try {
		foreach ($part in $script:pendingParts) {
			if (Test-ConversionCancelled) { return $false }
			if ([IO.File]::Exists($part.Path)) {
				if (!$Frames -and !$replaceable.ContainsKey((Get-CollisionKey (Get-CanonPath $part.Path)))) { throw "Цель занята: $($part.Path)" }
				[IO.File]::Replace($part.Tmp, $part.Path, $part.Backup)
			} else {
				[IO.File]::Move($part.Tmp, $part.Path)
			}
			$part.Published = $true
		}
		if (Test-ConversionCancelled) { return $false }
		if ($Frames) { $committed = $true }
		else { $committed = Write-Manifest $manifest $full_path $file_sig $plannedOutputs }
	} catch {
		Log-Msg FAIL "Не удалось опубликовать результат (rename): $_"
	} finally {
		foreach ($part in $script:pendingParts) {
			try {
				if ($committed) { [IO.File]::Delete($part.Backup) }
				elseif ([IO.File]::Exists($part.Backup)) {
					if ([IO.File]::Exists($part.Path)) { [IO.File]::Replace($part.Backup, $part.Path, $part.Tmp) }
					else { [IO.File]::Move($part.Backup, $part.Path) }
				} elseif ($part.Published) { [IO.File]::Delete($part.Path) }
			} catch { Log-Msg WARN "Проверьте резервную копию $($part.Backup): $_" }
		}
	}
	return $committed
}

function Publish-EncodedResult {
	param($File, [string]$Tmp, [string]$Destination, $StartTime, [bool]$Verify = $false)
	$elapsed = (Get-Date) - $StartTime
	$elapsedStr = "{0}m {1}s" -f [Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds

	if ($Verify) {
		$valid = $false
		if ((Test-Path -LiteralPath $Tmp) -and (Get-Item -LiteralPath $Tmp).Length -gt 0) {
			# Без локального ffmpeg декодировать нечем: остаётся проверка на
			# непустой файл (она уже прошла выше). Пропускать её молча нельзя —
			# оборванная загрузка выглядела бы успехом.
			if ((Get-Command Receive-RemoteResult -ErrorAction SilentlyContinue) -and
			    $script:RemoteResultVerified -eq 'yes') {
				# Служба назвала размер результата, и скачанное с ним сошлось — это
				# ответ на тот же вопрос, что `-f null -`, но почти бесплатно.
				# Второй полный декод трёхгигабайтного выхода стоил бы минут НА ФАЙЛ,
				# и именно поэтому проверка содержимого включена только на удалённом
				# пути. Паритет с publish_result в .sh.
				$valid = $true
			} elseif (-not $ffmpeg_available) {
				Log-Msg "WARN" "$($File.Name): без локального ffmpeg результат проверен только по размеру"
				$valid = $true
			} else {
				Invoke-FFmpegProcess @('-nostdin','-v','error','-i',$Tmp,'-f','null','-') | Out-Null
				$valid = ($script:ffmpegExit -eq 0)
			}
		}
		if (-not $valid) {
			Log-Msg "FAIL" "$($File.Name): результат не прошёл проверку"
			if (Test-Path -LiteralPath $Tmp) { Remove-Item -LiteralPath $Tmp -Force -ErrorAction SilentlyContinue }
			$script:anyFail = $true; $script:countFail++
			return $false
		}
	}
	if (![IO.File]::Exists($Tmp)) {
		Log-Msg FAIL "Нет временного результата: $Tmp"
		$script:anyFail = $true; $script:countFail++
		return $false
	}
	$script:pendingParts.Add([pscustomobject]@{ Tmp=$Tmp; Path=$Destination; Time=$elapsedStr; Backup="$Tmp.bak"; Published=$false })
	return $true
}

# --- Manifest готовности: input → outputs → completion state ---
$script:ManifestRoot = ''
$script:LegacyManifestRoots = $null

function Move-LegacyManifestFile {
	param([string]$Source, [string]$Destination)
	$tmp = "$Destination.migrate.$([guid]::NewGuid().ToString('N'))"
	try {
		[IO.File]::Copy($Source, $tmp)
		[IO.File]::Move($tmp, $Destination)
		[IO.File]::Delete($Source)
	} finally {
		[IO.File]::Delete($tmp)
	}
}

# Построчный формат (не JSON: CMD его не разберёт), одинаковый на трёх платформах:
#   # ffconv-manifest v1
#   source=<путь>
#   source_size=<байты>
#   settings=<подпись>
#   output=<байты>|<путь>      ← размер первым: путь может содержать '|'
#   state=complete
# `state=complete` пишется последней строкой и только после успеха ВСЕХ частей,
# поэтому оборванная запись не может выдать себя за готовый результат.
# Сверяем размеры, а не хеши: чтение гигабайтов ради контрольной суммы стоило бы
# сопоставимо с самим перекодированием, а размер ловит обрыв и подмену источника.
function Write-Manifest {
	param([string]$ManifestPath, [string]$Source, [string]$Signature, [string[]]$Outputs)
	$lines = @("# ffconv-manifest v1", "source=$Source", "source_size=$(Get-FileSize $Source)", "settings=$Signature")
	foreach ($o in $Outputs) { $lines += "output=$(Get-FileSize $o)|$o" }
	$lines += "state=complete"
	$tmp = "$ManifestPath.tmp"
	try {
		if ([IO.Directory]::Exists($ManifestPath)) { throw "По пути manifest находится каталог: $ManifestPath" }
		[System.IO.File]::WriteAllLines($tmp, $lines)
		if ([IO.File]::Exists($ManifestPath)) {
			[IO.File]::Replace($tmp, $ManifestPath, "$tmp.bak")
			Remove-Item -LiteralPath "$tmp.bak" -Force -ErrorAction SilentlyContinue
		} else { [IO.File]::Move($tmp, $ManifestPath) }
		return $true
	} catch {
		Log-Msg "FAIL" "Не удалось записать manifest: $ManifestPath; выходы прошлого прогона сохранены: $_"
		return $false
	} finally {
		if ([IO.File]::Exists($tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
	}
}

# Помимо результата ставит $script:ManifestStale = $true, когда manifest законченный,
# но обесценен: источник изменился или подпись настроек не совпала. Только тогда набор
# имён выходов может отличаться от прошлого, и хвост прошлого прогона убирает
# Remove-ManifestOutputs (см. вызов в Encode-File). Пропавший или усечённый выход при
# прежних источнике и настройках обесцененным не считается: те же настройки дают те же
# имена частей, и новый прогон перепишет их сам. Паритет с manifest_is_complete (.sh).
function Test-ManifestComplete {
	param([string]$ManifestPath, [string]$Source, [string]$Signature)
	$script:ManifestStale = $false
	if (!(Test-Path -LiteralPath $ManifestPath)) { return $false }
	try { $lines = [System.IO.File]::ReadAllLines($ManifestPath) } catch { return $false }
	if ($lines -notcontains "state=complete") { return $false }
	$recSize = ($lines | Where-Object { $_ -like "source_size=*" } | Select-Object -First 1)
	if ($null -eq $recSize -or $recSize.Substring(12) -ne [string](Get-FileSize $Source)) { $script:ManifestStale = $true; return $false }
	# Подпись настроек: смена контейнера/кодека/фильтров обязана обесценить manifest.
	$recSig = ($lines | Where-Object { $_ -like "settings=*" } | Select-Object -First 1)
	if ($null -eq $recSig -or $recSig.Substring(9) -ne $Signature) { $script:ManifestStale = $true; return $false }
	foreach ($l in ($lines | Where-Object { $_ -like "output=*" })) {
		$rest = $l.Substring(7)
		$sep = $rest.IndexOf('|')
		if ($sep -lt 0) { return $false }
		$sz = $rest.Substring(0, $sep); $p = $rest.Substring($sep + 1)
		if (!(Test-Path -LiteralPath $p)) { return $false }
		if ([string](Get-FileSize $p) -ne $sz) { return $false }
	}
	return $true
}

# Пути выходов manifest (пустой массив — нет manifest). Список запоминается ДО
# кодирования: к моменту очистки (Remove-ManifestOutputs) на месте старого manifest
# уже лежит новый. Паритет с manifest_read_outputs (.sh).
function Get-ManifestOutputs {
	param([string]$ManifestPath)
	$outs = @()
	if (!(Test-Path -LiteralPath $ManifestPath)) { return ,$outs }
	try { $lines = [System.IO.File]::ReadAllLines($ManifestPath) } catch { return ,$outs }
	foreach ($l in ($lines | Where-Object { $_ -like "output=*" })) {
		$rest = $l.Substring(7)
		$sep = $rest.IndexOf('|')
		if ($sep -ge 0) { $outs += $rest.Substring($sep + 1) }
	}
	return ,$outs
}

# D2. overwrite_existing = yes: выходы ПРОШЛОГО прогона этого входа, которых нет среди
# выходов нового, удаляются ПОСЛЕ успеха всех частей. Иначе прогон с меньшим числом
# частей оставлял старые «(part.k)» на диске — вне нового manifest, вперемешку с новыми.
# Не раньше: удаление до кодирования при провале (ffmpeg, диск, служба, Ctrl+C)
# оставляло пользователя без единого выхода — ни старого, ни нового. Список берётся из
# manifest (Get-ManifestOutputs), а не из маски имени: удаляется только то, что этот
# вход действительно создал. Фильтры: каталог выхода (manifest из перенесённого
# дерева назначения указывает в старое место), текущее расширение (выход в прежнем
# формате новым прогоном не пересоздаётся), сам входной файл (при destination == source
# прошлый выход бывает текущим входом) и выходы нового прогона (их только что
# опубликовали). dry_run ничего не удаляет, а называет (D7): ожидаемые имена частей
# известны и холостому прогону. Паритет с purge_manifest_outputs (.sh).
# S11: и при overwrite_existing = no, когда manifest обесценен ($script:ManifestStale)
# и файл перекодируется.
function Remove-ManifestOutputs {
	param([string[]]$OldOutputs, [string]$OutputDirectory, [string]$Source, [string]$Ext, [string[]]$NewOutputs)
	if (-not $OldOutputs -or $OldOutputs.Count -eq 0) { return }
	# Сравнения — по Get-CollisionKey, как в purge_manifest_outputs (.sh): регистр не
	# значим только там, где его не различает ФС. Безусловный -ieq на Linux считал
	# старый X.mp4 тем же файлом, что новый x.mp4, и устаревший выход оставался.
	$outDirKey = Get-CollisionKey ([IO.Path]::GetDirectoryName((Get-CanonPath (Join-Path $OutputDirectory '.ffconv'))))
	$inKey = Get-CollisionKey (Get-CanonPath $Source)
	$extKey = Get-CollisionKey ".$Ext"
	$newKeys = New-CollisionMap
	foreach ($n in $NewOutputs) { if ($n) { $newKeys[(Get-CollisionKey (Get-CanonPath $n))] = $true } }
	foreach ($p in $OldOutputs) {
		if (-not $p) { continue }
		$oldPath = Get-CanonPath $p
		if (!(Test-Path -LiteralPath $oldPath -PathType Leaf)) { continue }
		$key = Get-CollisionKey $oldPath
		if ([System.IO.Path]::GetDirectoryName($key) -cne $outDirKey) { continue }
		if ($key -ceq $inKey -or $inputPaths.ContainsKey($key)) { continue }
		if ([System.IO.Path]::GetExtension($key) -cne $extKey) { continue }
		if ($newKeys.ContainsKey($key)) { continue }
		if ($dry_run -eq "yes") {
			Log-Msg "INFO" "[DRY-RUN] после успешного кодирования был бы удалён выход прошлого прогона: $p"
		} else {
			Log-Msg "INFO" "Удаление выхода прошлого прогона: $p"
			Remove-Item -LiteralPath $oldPath -Force -ErrorAction SilentlyContinue
		}
	}
}

# --- D8. Логирование ---
function Log-Msg {
	param([string]$Level, [string]$Msg)
	$timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
	$logLine = "[$timestamp] [$Level] $Msg"
	Write-Host $logLine
	if ($enable_log -eq "yes" -and $log_file) {
		# -Encoding UTF8 обязателен: без него Add-Content пишет в ANSI-кодировке системы,
		# и один и тот же лог, дописанный из .sh и из .ps1, читается наполовину.
		Add-Content -LiteralPath $log_file -Value $logLine -Encoding UTF8
	}
}

# --- A5. Функция кодирования одного файла (аргументы через массив, не Split) ---
# F-collision-map. Два РАЗНЫХ входа могут претендовать на ОДИН выход: при
# save_old_extension=no имена movie.avi и movie.mp4 оба дают movie.mp4. Раньше это
# обнаруживалось только по факту — второй файл молча затирал результат первого, и
# пользователь терял данные, не увидев ни одного сообщения. Считаем карту выходов ДО
# кодирования и помечаем всю конфликтующую группу как FAIL (тот же контракт, что и у
# F12 «выход == вход»: файл не обрабатывается, ошибка видна в сводке).
#
# Блок стоит ПОСЛЕ определений Get-CanonPath/Log-Msg: скрипт исполняется сверху вниз,
# выше эти функции ещё не существуют.
#
# Режимы merge (один выход), extract (расширение известно только после probe каждого
# файла) и frame (выход — каталог) сюда не попадают: там формула выхода другая.
function Get-AudioCopyExtension([string]$AudioPath) {
	$audioLine = (Invoke-FFmpegProcess @('-nostdin','-i',$AudioPath) | Out-String) -split "`n" | Where-Object { $_ -match '^ {0,4}Stream #\d+:\d+\S*: Audio: ' } | Select-Object -First 1
	$codec = if ($audioLine -match 'Audio:\s+(\w+)') { $Matches[1] } else { '' }
	switch -Regex ($codec) {
		'^aac$'    { 'm4a'  }
		'^mp3$'    { 'mp3'  }
		'^opus$'   { 'opus' }
		'^vorbis$' { 'ogg'  }
		'^flac$'   { 'flac' }
		'^pcm_'    { 'wav'  }
		default    { 'mka'  }
	}
}

$collision_outputs = New-CollisionMap
$inputPaths = New-CollisionMap
foreach ($src in $allBatchInputs) { $inputPaths[(Get-CollisionKey (Get-CanonPath $src.FullName))] = $src.FullName }
# У распознавания своя проверка коллизий (Invoke-AsrFile): выход — .txt.
if ($merge_files -ne "yes" -and $asr_enabled -ne 'yes') {
	$_cmap = New-CollisionMap
	foreach ($_f in $format_files_in_list) {
		# Формула обязана совпадать с Encode-File, иначе карта врёт.
		$_dir = Get-RelDir $_f.DirectoryName
		$_name = if ($save_old_extension -eq "yes") { $_f.Name } else { $_f.BaseName }
		$_fmt = if ($copy_codecs -eq "yes") { $_f.Extension.TrimStart('.') } else { $format_files_out }
		$_prefix = $part_suffix_known
		if ($extract_audio_copy -eq "yes") {
			$_fmt = Get-AudioCopyExtension $_f.FullName
			$_prefix = ""
		}
		$_out = Get-CollisionKey (Get-CanonPath "$folder_destination$_dir$_name$_prefix.$_fmt")
		if ($create_frame -eq "yes" -and $extract_audio_copy -ne 'yes') {
			if ([int]$contact_sheet -gt 0) { $_name += '_sheet.png' }
			$_out = Get-CollisionKey (Get-CanonPath "$folder_destination$_dir$_name")
		}
		if (-not $_cmap.ContainsKey($_out)) { $_cmap[$_out] = @() }
		$_cmap[$_out] += $_f.FullName
	}
	foreach ($_k in $_cmap.Keys) {
		if ($_cmap[$_k].Count -gt 1) {
			$collision_outputs[$_k] = $true
			Log-Msg "FAIL" "Конфликт выходов: на «$_k» претендуют несколько входов — все пропущены (включите save_old_extension=yes либо разнесите файлы):"
			foreach ($_in in $_cmap[$_k]) { Write-Host "    $_in" }
		}
	}
	# При разбиении длинный movie и короткий movie (part.N) могут писать один
	# выход, хотя базовые ключи различны. Длительность ещё неизвестна: отвергаем
	# такую пару заранее. Соседние movie (part.1)/(part.2) без movie безопасны.
	if ($length_coding_status -eq '+' -and $start_coding_status -ne '+') {
		foreach ($_k in $_cmap.Keys) {
			$_ext = [System.IO.Path]::GetExtension($_k)
			$_stem = $_k.Substring(0, $_k.Length - $_ext.Length)
			$_parent = [regex]::Replace($_stem, ' \(part\.(?:[1-9][0-9]{0,2}|1000)\)$', '') + $_ext
			if ($_parent -cne $_k -and $_cmap.ContainsKey($_parent)) {
				$collision_outputs[$_k] = $true
				$collision_outputs[$_parent] = $true
				Log-Msg "FAIL" "Конфликт выходов: часть «$_k» может принадлежать другому входу — оба пропущены:"
				foreach ($_in in ($_cmap[$_k] + $_cmap[$_parent])) { Write-Host "    $_in" }
			}
		}
	}
}

if (-not (Get-Command Get-WindowedSubtitle -ErrorAction SilentlyContinue)) {
	. (Join-Path $stateModuleRoot 'subtitle_window.ps1')
}

function Encode-File {
	param([System.IO.FileInfo]$file)

	$full_path = $file.FullName
	# F32. Два РАЗНЫХ имени, их нельзя смешивать:
	#   $input_stem — имя источника без расширения; по нему ищутся sidecar-субтитры;
	#   $file_name  — базовое имя ВЫХОДА (при save_old_extension=yes несёт расширение
	#                 источника, чтобы movie.avi -> movie.avi.mp4).
	# Раньше переменная была одна: при save_old_extension=yes она становилась
	# "movie.mp4", и sidecar искался как "movie.mp4.srt" вместо "movie.srt" —
	# burn/meta молча пропускались.
	$input_stem = $file.BaseName
	$file_name = $input_stem
	if ($save_old_extension -eq "yes") { $file_name = $file.Name }
	$file_path = Get-RelDir $file.DirectoryName
	# D7. Dry-run только печатает команды — каталоги зеркала не создаём. Иначе
	# «безопасный» прогон оставлял дерево пустых подпапок в destination (и маскировал
	# ошибки в самом пути: пользователь видел созданный каталог и считал путь верным).
	if ($dry_run -ne "yes") { New-DirLiteral "$folder_destination$file_path" }

	$script:fileNum++

	# Проверка отмены из GUI
	$failBefore = $script:countFail
	if ($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) {
		return
	}

	# --- I. Извлечение аудио без перекодирования ---
	if ($extract_audio_copy -eq "yes") {
		$ext = Get-AudioCopyExtension $full_path
		$outAudio = "$folder_destination$file_path$file_name.$ext"
		if ($collision_outputs.ContainsKey((Get-CollisionKey (Get-CanonPath $outAudio)))) {
			Log-Msg 'FAIL' "Конфликт выходов для извлечения аудио: $outAudio"
			$script:countFail++
			return
		}
		if ((Test-Path -LiteralPath $outAudio) -and (Test-ExtractionInput $outAudio)) {
			Log-Msg "FAIL" "$($file.Name): выход совпадает с входом: $outAudio"
			$script:countFail++
			Write-GUIProgress -CurrentFile $file.Name
			return
		}
		if ((Test-Path -LiteralPath $outAudio -PathType Leaf) -and $overwrite_existing -ne "yes") {
			$script:countSkip++
			Write-GUIProgress -CurrentFile $file.Name
			return
		}
		# D7. Dry-run: спецрежим тоже только печатает команду, не создаёт файл.
		if ($dry_run -eq "yes") {
			$_cmdStr = "$ffmpeg -hide_banner -xerror -strict -2 -i `"$full_path`" -map 0:a:0 -vn -c:a copy `"$outAudio`" -y"
			Write-Host "[DRY-RUN] $_cmdStr"
			Write-GUIProgress -FilePercent 100 -CurrentFile $file.Name -Command $_cmdStr
			return
		}
		Log-Msg "INFO" "Извлечение аудио: $($file.Name)"
		$_cmdStr = "$ffmpeg -hide_banner -xerror -strict -2 -i `"$full_path`" -map 0:a:0 -vn -c:a copy `"$outAudio`" -y"
		Write-GUIProgress -FilePercent 0 -CurrentFile $file.Name -Command $_cmdStr
		# 2>&1 в конвейер: в hostless-runspace GUI stderr нативной команды иначе оседает
		# в $ps.Streams.Error, и успешный прогон показывался как «Ошибка» с MessageBox.
		$tmpAudio = Join-Path (Split-Path -Parent $outAudio) ('.ffconv-partial-' + [Guid]::NewGuid().ToString('N') + '.' + $ext)
		try {
			$inputError = $false
			Invoke-FFmpegProcess @('-nostdin','-hide_banner','-xerror','-strict','-2','-i',$full_path,'-map','0:a:0','-vn','-c:a','copy',$tmpAudio,'-y') | ForEach-Object { Write-Host "$_"; if ("$_" -match 'partial file|Impossible to open|Error during demuxing|corrupt input packet|Packet corrupt|Error demuxing') { $inputError = $true } }
			if ($inputError -or $script:ffmpegExit -ne 0 -or (Get-FileSize $tmpAudio) -le 0) { throw 'FFmpeg не создал аудиофайл' }
			if (Test-Path -LiteralPath $outAudio -PathType Leaf) {
				if ($overwrite_existing -ne 'yes' -or (Test-ExtractionInput $outAudio)) { throw "Цель занята: $outAudio" }
				[IO.File]::Replace($tmpAudio, $outAudio, "$tmpAudio.bak")
				[IO.File]::Delete("$tmpAudio.bak")
			} else {
				[IO.File]::Move($tmpAudio, $outAudio)
			}
			Log-Msg "OK" "$($file.Name) -> $(Split-Path $outAudio -Leaf)"
			$script:countOk++
			Add-GUIResult $outAudio
			$script:totalInBytes += $file.Length
			$script:totalOutBytes += Get-FileSize $outAudio
		} catch {
			Log-Msg "FAIL" "$($file.Name): $_"
			$script:countFail++
		} finally {
			Remove-Item -LiteralPath $tmpAudio -Force -ErrorAction SilentlyContinue
		}
		if (!(Test-ConversionCancelled) -and $script:countFail -eq $failBefore) { Write-GUIProgress -FilePercent 100 -CurrentFile $file.Name }
		return
	}

	if ($create_frame -eq 'yes') {
		$frameTarget = "$folder_destination$file_path$file_name"
		if ([int]$contact_sheet -gt 0) { $frameTarget += '_sheet.png' }
		if ($collision_outputs.ContainsKey((Get-CollisionKey (Get-CanonPath $frameTarget)))) {
			$script:countFail++
			return
		}
	}
	if ($create_frame -eq "yes" -and [int]$contact_sheet -gt 0) {
		$sheet = "$folder_destination$file_path${file_name}_sheet.png"
		if ([IO.File]::Exists($sheet) -and $overwrite_existing -ne 'yes') {
			$script:countSkip++
			return
		}
		if ($dry_run -eq 'yes') {
			Write-Host "[DRY-RUN] Обзорный лист: $sheet ($contact_sheet кадров)"
			Write-GUIProgress -Command "Обзорный лист: $full_path -> $sheet ($contact_sheet кадров)"
			return
		}
		$tmpSheet = Get-PartialPath $sheet
		try {
			$info = (Invoke-FFmpegProcess @('-nostdin','-i',$full_path) | Out-String)
			$duration = [regex]::Match($info, '(?m)^ {0,2}Duration:\s+(\d+:\d+:\d+(?:\.\d+)?)')
			$culture = [Globalization.CultureInfo]::InvariantCulture
			if (!$duration.Success) { throw 'неизвестна длительность видео' }
			$h,$m,$s = $duration.Groups[1].Value.Split(':')
			$seconds = 3600 * [double]$h + 60 * [double]$m + [double]::Parse($s,$culture)
			if ($seconds -le 0) { throw 'нулевая длительность видео' }
			$rate = ([int]$contact_sheet / $seconds).ToString('0.#########', $culture)
			$cols = [Math]::Ceiling([Math]::Sqrt([int]$contact_sheet))
			$rows = [Math]::Ceiling([int]$contact_sheet / $cols)
			$font = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
				$fontFile = (Join-Path $env:WINDIR 'Fonts/arial.ttf').Replace('\','/').Replace(':','\:')
				"fontfile='$fontFile':"
			} elseif ($IsMacOS -and [IO.File]::Exists('/System/Library/Fonts/Supplemental/Arial.ttf')) {
				"fontfile='/System/Library/Fonts/Supplemental/Arial.ttf':"
			} else { '' }
			$filter = "select='gte(t*$rate,selected_n)',scale=256:144:force_original_aspect_ratio=decrease,pad=256:144:(ow-iw)/2:(oh-ih)/2,drawtext=${font}text='%{pts\:hms}':x=8:y=h-th-8:fontsize=16:fontcolor=white:box=1:boxcolor=black@0.7,tile=${cols}x${rows}:nb_frames=$contact_sheet"
			Invoke-FFmpegProcess @('-nostdin','-hide_banner','-loglevel','error','-i',$full_path,'-vf',$filter,'-frames:v','1','-update','1',$tmpSheet,'-n') | ForEach-Object { Write-Host "$_" }
			if ($script:ffmpegExit -ne 0 -or (Get-FileSize $tmpSheet) -le 0 -or [IO.Directory]::Exists($sheet)) { throw 'FFmpeg не создал обзорный лист' }
			Move-Item -LiteralPath $tmpSheet -Destination $sheet -Force -ErrorAction Stop
			Log-Msg 'OK' "Обзорный лист: $sheet"
			$script:countOk++
			Add-GUIResult $sheet
		} catch {
			Log-Msg 'FAIL' "$($file.Name): $_"
			$script:countFail++
		} finally {
			Remove-Item -LiteralPath $tmpSheet -Force -ErrorAction SilentlyContinue
		}
		return
	}

	if ($create_frame -eq "yes") {
		$frame_dir = "$folder_destination$file_path$file_name"
		$frame_done = Join-Path $frame_dir '.frames_complete'
		$partial = Join-Path $frame_dir '.frames_partial'
		# Готовность каталога кадров — по маркеру завершения, а не по факту существования:
		# прерванный прогон оставлял частичный каталог, который молча пропускался.
		$expected = if ([IO.File]::Exists($frame_done)) { [IO.File]::ReadAllText($frame_done).Trim() }
		if ($null -ne $expected -and $overwrite_existing -ne "yes") {
			$count = 0
			while ([IO.File]::Exists((Join-Path $frame_dir ('{0}_{1:00000}.png' -f $file_name, ($count+1))))) { $count++ }
			if ($count -gt 0 -and (!$expected -or $expected -eq "$count $frame_interval" -or ($expected -eq "$count" -and $frame_interval -eq 1))) {
				$script:countSkip++
				Write-GUIProgress -CurrentFile $file.Name
				return
			}
			Log-Msg WARN "Неполный набор кадров или изменён интервал: $frame_dir"
		}
		# F-percent. `%` в имени файла ИЛИ в пути ломает image2-мультиплексор: после `%`
		# он принимает только d/цифру/%. Удваиваем везде, кроме собственного счётчика.
		$frame_out = Join-Path ($frame_dir -replace '%', '%%') (($file_name -replace '%', '%%') + "_%05d.png")
		if ($dry_run -eq "yes") {
			$_cmdStr = "$ffmpeg -hide_banner -xerror -strict -2 -i `"$full_path`" -vf fps=1/${frame_interval}:start_time=0:round=up `"$frame_out`""
			Write-Host "[DRY-RUN] $_cmdStr"
			Write-GUIProgress -FilePercent 100 -CurrentFile $file.Name -Command $_cmdStr
			return
		}
		if ((Test-Path -LiteralPath $frame_dir -PathType Container) -and
		    -not (Test-Path -LiteralPath $partial -PathType Leaf) -and
		    -not (Test-Path -LiteralPath $frame_done -PathType Leaf) -and
		    @(Get-ChildItem -LiteralPath $frame_dir -Force).Count -gt 0) {
			Log-Msg "FAIL" "$($file.Name): каталог кадров занят посторонними файлами: $frame_dir"
			$script:countFail++
			Write-GUIProgress -CurrentFile $file.Name
			return
		}
		$stage = Join-Path (Split-Path -Parent $frame_dir) ('.ffconv-partial-' + [Guid]::NewGuid().ToString('N'))
		try {
			$null = [IO.Directory]::CreateDirectory($stage)
			$frame_out = Join-Path ($stage -replace '%', '%%') (($file_name -replace '%', '%%') + "_%05d.png")
			Log-Msg "INFO" "Извлечение кадров: $full_path"
			Invoke-FFmpegProcess @('-nostdin','-hide_banner','-xerror','-strict','-2','-i',$full_path,'-vf',"fps=1/${frame_interval}:start_time=0:round=up",$frame_out) | ForEach-Object { Write-Host "$_" }
			$frames = @(Get-ChildItem -LiteralPath $stage -File)
			if ($script:ffmpegExit -ne 0 -or $frames.Count -eq 0) { throw 'FFmpeg не создал кадры' }
			$null = [IO.Directory]::CreateDirectory($frame_dir)
			$marker = Join-Path $stage 'complete'
			[IO.File]::WriteAllText($marker, "$($frames.Count) $frame_interval")
			$script:pendingParts = [Collections.Generic.List[object]]::new()
			foreach ($frame in $frames) {
				if (!$frame.Length) { throw "Пустой кадр: $frame" }
				$target = Join-Path $frame_dir $frame.Name
				$script:pendingParts.Add([pscustomobject]@{Tmp=$frame.FullName; Path=$target; Backup="$($frame.FullName).bak"; Published=$false})
			}
			$script:pendingParts.Add([pscustomobject]@{Tmp=$marker; Path=$frame_done; Backup="$marker.bak"; Published=$false})
			if (![IO.File]::Exists($frame_done)) { [IO.File]::WriteAllText($partial,'pending') }
			if (!(Complete-Parts -Frames)) { throw 'Не удалось сохранить кадры' }
			$previous = 0
			if ([int]::TryParse(($expected -split ' ')[0], [ref]$previous) -and $previous -gt $frames.Count) {
				$framePattern = '^' + [regex]::Escape($file_name) + '_([0-9]{5}|[1-9][0-9]{5,})\.png$'
				foreach ($old in (Get-ChildItem -LiteralPath $frame_dir -File)) {
					$number = 0
					if ($old.Name -cmatch $framePattern -and [int]::TryParse($Matches[1], [ref]$number) -and
						$number -gt $frames.Count -and $number -le $previous) {
						Remove-Item -LiteralPath $old.FullName -Force -ErrorAction Stop
					}
				}
			}
			Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
			Add-GUIResult $frame_dir
			Log-Msg "OK" "Кадры: $($file.Name)"
			$script:countOk++
		} catch {
			Log-Msg "FAIL" "$($file.Name): $_"
			$script:countFail++
		} finally {
			Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
			if (!(Get-ChildItem -LiteralPath $stage -Filter '*.bak' -ErrorAction SilentlyContinue)) {
				Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
			}
		}
		if (!(Test-ConversionCancelled) -and $script:countFail -eq $failBefore) { Write-GUIProgress -FilePercent 100 -CurrentFile $file.Name }
		return
	}

	$current_format_out = $format_files_out
	# copy_codecs сохраняет исходный контейнер — расширение выхода берём из источника
	# ДО проверки существования, иначе ищем .mp4 вместо, например, .avi и не находим готовый файл.
	if ($copy_codecs -eq "yes") { $current_format_out = $file.Extension.TrimStart('.') }
	$out_base = "$folder_destination$file_path$file_name"

	# Не разрешаем публикацию поверх любого входа, в том числе не выбранного в GUI.
	# Суффикс " (part.N)" коллизию снимает, поэтому заранее известный суффикс
	# ($part_suffix_known — режим [split] start) в сравнение включён. При [split] length
	# число частей зависит от длительности и здесь ещё неизвестно, поэтому сверяем
	# базовое имя — сознательный консерватизм: лучше отклонить файл, чем закодировать
	# его поверх самого себя.
	$canon_out = Get-CanonPath "$out_base$part_suffix_known.$current_format_out"
	if ($inputPaths.ContainsKey((Get-CollisionKey $canon_out))) {
		Log-Msg "FAIL" "$($file.Name): выход совпадает с входом $canon_out. Задайте другой destination."
		$script:countFail++
		Write-GUIProgress -CurrentFile $file.Name
		return
	}

	# ВАЖЕН ПОРЯДОК: manifest проверяется РАНЬШЕ карты коллизий. При in-place
	# (destination == source) повторный прогон видит и movie.avi, и уже созданный
	# movie.mp4 — оба претендуют на один выход, и карта давала FAIL «конфликт
	# выходов» файлу, который на самом деле давно готов. Готовность старше спора.
	# Готовность подтверждает manifest: state=complete + неизменившийся источник + все
	# перечисленные выходы на месте. Раньше признаком готовности считалось наличие одной
	# лишь `(part.1)` — если остальные части не создались (обрыв, падение, нехватка
	# места), весь input молча пропускался как «уже готовый» и хвост терялся навсегда.
	if (!$script:ManifestRoot) { $script:ManifestRoot = Get-FFconvStatePath $folder_destination }
	$outputDirectory = "$folder_destination$file_path"
	$stateDirectory = Join-Path $script:ManifestRoot $file_path.TrimStart($_sep)
	$manifest = Join-Path $stateDirectory ".$file_name.ffconv"
	$legacyPath = Join-Path $outputDirectory ".$file_name.ffconv"
	if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and !(Test-Path -LiteralPath $manifest)) {
		if (!$script:LegacyManifestRoots) {
			$script:LegacyManifestRoots = @(
				Get-FFconvStatePath $manifestDestination -Unexpanded
				Get-FFconvStatePath $manifestDestination -Legacy
				Get-FFconvStatePath $manifestDestination -Legacy -ActualCase
			) | Select-Object -Unique
		}
		foreach ($legacyRoot in $script:LegacyManifestRoots) {
			$legacyStateFile = Join-Path $legacyRoot ($file_path.TrimStart($_sep) + ".$file_name.ffconv")
			if (Test-Path -LiteralPath $legacyStateFile -PathType Leaf) { $legacyPath = $legacyStateFile; break }
		}
	}
	$legacyManifest = ''
	if ((Test-Path -LiteralPath $legacyPath -PathType Leaf) -and
		(Get-Content -LiteralPath $legacyPath -TotalCount 1 -ErrorAction SilentlyContinue) -ceq '# ffconv-manifest v1') {
		$legacyManifest = $legacyPath
	}
	$previousManifest = $manifest
	if ($legacyManifest -and !(Test-Path -LiteralPath $manifest -PathType Leaf)) { $previousManifest = $legacyManifest }
	$file_sig = "$settings_sig|fmt=$current_format_out|copy=$copy_codecs"
	$subtitlePath = ''
	$subtitleLang = 'rus'
	$trackChoice = 'auto'
	if ($copy_codecs -ne 'yes' -and $audio_only -ne 'yes' -and $audio_tracks -and $audio_tracks -ne 'auto') {
		$trackChoice = $audio_tracks
		if ($trackChoice -notmatch '^(all|[1-9][0-9]{0,3})$' -or $remote_active -eq 'yes') {
			Log-Msg FAIL 'audio_tracks: выберите auto, all или номер от 1. На сервере поддерживается только auto.'
			$script:countFail++
			return
		}
		$file_sig += "|tracks=$trackChoice"
	}
	if ($video_subtitles_status -eq '+' -and $copy_codecs -ne 'yes' -and $audio_only -ne 'yes') {
		foreach ($subtitleExt in @('srt','vtt')) {
			$candidate = Join-Path $file.DirectoryName "$input_stem.$subtitleExt"
			if ([IO.File]::Exists($candidate)) { $subtitlePath = $candidate; break }
		}
		if (!$subtitlePath) {
			$pattern = '^' + [regex]::Escape($input_stem) + '\.([a-z]{2,3})(?:-[a-z0-9]+)*\.(srt|vtt)$'
			$choices = @(Get-ChildItem -LiteralPath $file.DirectoryName -File | Where-Object { $_.Name -match $pattern })
			if ($choices.Count -eq 1 -and $choices[0].Name -match $pattern) {
				$subtitlePath = $choices[0].FullName
				$lang = $Matches[1].ToLowerInvariant()
				$languages = @{ru='rus'; en='eng'; kk='kaz'; de='deu'; fr='fra'; uk='ukr'; es='spa'; it='ita'; zh='zho'; ja='jpn'; pt='por'; ko='kor'}
				$subtitleLang = if ($languages[$lang]) { $languages[$lang] } elseif ($lang.Length -eq 3) { $lang } else { 'und' }
			} else { Log-Msg WARN "$($file.Name): субтитры не добавлены, найдено подходящих файлов: $($choices.Count)" }
		}
		if ($subtitlePath) {
			$file_sig += "|sub=$([IO.Path]::GetFileName($subtitlePath)):$((Get-FileHash -LiteralPath $subtitlePath).Hash.ToLowerInvariant())"
		}
	}
	if ($overwrite_existing -ne "yes" -and (Test-ManifestComplete $previousManifest $full_path $file_sig)) {
		if ($dry_run -ne "yes" -and $previousManifest -eq $legacyManifest) {
			try {
				[void][IO.Directory]::CreateDirectory($stateDirectory)
				Move-LegacyManifestFile $legacyManifest $manifest
			} catch { Log-Msg "WARN" "Не удалось перенести manifest: $legacyManifest. $_" }
		}
		$script:countSkip++
		Write-GUIProgress -CurrentFile $file.Name
		return
	}

	# F-collision-map. Выход этого файла оспаривается другим входом (карта построена
	# до кодирования). Обрабатывать нельзя: кто-то из группы затрёт чужой результат.
	if ($collision_outputs.ContainsKey((Get-CollisionKey $canon_out))) {
		Log-Msg "FAIL" "$($file.Name): конфликт выходов — файл пропущен"
		$script:countFail++
		Write-GUIProgress -CurrentFile $file.Name
		return
	}

	# D2. Выходы прошлого прогона запоминаются здесь, а удаляются после успеха всех
	# частей (Remove-ManifestOutputs после цикла) — общего для локального и удалённого
	# путей: оба публикуют результат под теми же именами частей.
	$oldOutputs = @()
	if ($overwrite_existing -eq "yes") { $oldOutputs = Get-ManifestOutputs $previousManifest }

	# E3. Проверка валидности существующего файла
	# Судим по exit code (как SH/CMD), а не по тексту stderr: ffmpeg с -v error может
	# вывести не-фатальную диагностику для полностью декодируемого файла — тогда
	# непустой stderr ошибочно удалял бы валидный готовый результат.
	# F7. overwrite_existing=yes → готовый файл не считаем финальным и перекодируем с
	# новыми настройками (ffmpeg -y перезапишет). Иначе валидный файл пропускается.
	if ($overwrite_existing -ne "yes") {
		if (Test-Path -LiteralPath "$out_base$part_suffix_known.$current_format_out") {
			# Без локального ffmpeg (тонкий клиент, [remote] enabled = yes) проверить
			# нечем, и «не прошёл проверку» означало бы УДАЛЕНИЕ готового файла из-за
			# отсутствия инструмента — считаем такой файл готовым. Паритет с .sh.
			if (-not $ffmpeg_available) {
				$script:countSkip++
				Write-GUIProgress -CurrentFile $file.Name
				return
			}
			Invoke-FFmpegProcess @('-nostdin','-v','error','-i',"$out_base$part_suffix_known.$current_format_out",'-f','null','-') | Out-Null
			if ($script:ffmpegExit -eq 0) {
				$script:countSkip++
				Write-GUIProgress -CurrentFile $file.Name
				return
			} else {
				Log-Msg "WARN" "Битый файл будет заменён только после успешной обработки: $canon_out"
			}
		}
		# S11. overwrite_existing = no, но manifest этого входа обесценен (источник или
		# настройки сменились) и файл всё-таки перекодируется: хвост прошлого прогона
		# убирается так же, как при overwrite = yes (после успеха), — иначе новый
		# [split] length с меньшим числом частей оставлял старые (part.k) рядом с
		# новыми. Стоит ПОСЛЕ проверки готового выхода: валидный выход при
		# overwrite = no пропускается, и его соседей это правило не трогает. Паритет с .sh.
		if ($script:ManifestStale) { $oldOutputs = Get-ManifestOutputs $previousManifest }
	}

	if ($dry_run -ne "yes") {
		try {
			[void][IO.Directory]::CreateDirectory($stateDirectory)
			if ($remote_active -eq 'yes' -and [IO.File]::Exists("$legacyPath.upload") -and ![IO.File]::Exists("$manifest.upload")) {
				Move-LegacyManifestFile "$legacyPath.upload" "$manifest.upload"
			}
		} catch {
			Log-Msg "FAIL" "Служебный каталог недоступен: $stateDirectory. $_"
			$script:countFail++
			return
		}
	}

	# E4 + J1. Один вызов ffmpeg -i для битрейта и длительности (раньше запускались
	# два отдельных pipeline'а на тот же файл — лишняя задержка для больших библиотек).
	#
	# Склейка строк вручную, а НЕ Out-String: тот переносит вывод по ширине хоста
	# ($Host.UI.RawUI.BufferSize, в hostless-runspace — 80 символов), и строка
	# `Stream #0:0: Video: h264 ..., 4523 kb/s` длиной 150-200 символов рвалась до
	# `kb/s` — регексп F25 не совпадал никогда, битрейт видеопотока не читался,
	# и на каждом файле печаталось ложное предупреждение об откате на битрейт контейнера.
	#
	# Без локального ffmpeg (тонкий клиент) вызывать нечего: CommandNotFoundException —
	# терминирующая и уходит в top-level trap, обрывая весь пакет.
	$ffmpeg_info = ""
	if ($ffmpeg_available) {
		$ffmpeg_info = ((Invoke-FFmpegProcess @('-nostdin','-i',$full_path) | ForEach-Object { "$_" }) -join "`n")
	}
	# Дорожки субтитров источника: при meta sidecar идёт за ними (-map 0 -map 1), и
	# метка языка ставится на его номер. Паритет с MI_SUBS в .sh (без учёта регистра).
	$src_sub_streams = [regex]::Matches($ffmpeg_info, '(?m)^ {0,4}Stream #\d+:\d+\S*: Subtitle:', 'IgnoreCase').Count

	# F25. Битрейт ИМЕННО видеопотока: строка `Stream #...: Video: ..., N kb/s`.
	# Раньше брали `Duration: ..., bitrate: N kb/s` — это битрейт КОНТЕЙНЕРА
	# (видео + аудио + overhead): настройка обещает не повышать исходный видеобитрейт,
	# а сравнивала с завышенным числом и потому всё равно его повышала.
	$src_bitrate = $null
	$vstream_match = [regex]::Match($ffmpeg_info, "(?m)^ {0,4}Stream #\d+:\d+\S*: Video:(?!.*\(attached pic\)).*?(\d+)\s*kb/s")
	if ($vstream_match.Success) { $src_bitrate = [int]$vstream_match.Groups[1].Value }
	# Часть контейнеров (MKV/WebM) per-stream битрейт не сообщает. Тогда откатываемся
	# на битрейт контейнера — это верхняя оценка, а не битрейт видео, поэтому говорим
	# об этом в лог, а не выдаём молча за исходный видеобитрейт.
	if (-not $src_bitrate) {
		$bitrate_match = [regex]::Match($ffmpeg_info, "(?m)^ {0,2}Duration:.*bitrate:\s+(\d+)\s*kb/s")
		if ($bitrate_match.Success) {
			$src_bitrate = [int]$bitrate_match.Groups[1].Value
			if ($video_bitrate_status -eq "+" -and $audio_only -ne "yes") {
				Log-Msg "WARN" "$($file.Name): битрейт видеопотока не сообщён, используется битрейт контейнера (${src_bitrate}k) — верхняя оценка"
			}
		}
	}

	$set_video_bitrate_final = @()
	if ($audio_only -ne "yes" -and $video_bitrate_status -eq "+" -and $video_quality_status -ne "+") {
		if ($src_bitrate -and $src_bitrate -lt [int]$set_video_bitrate_orig) {
			$set_video_bitrate_final = @("-b:v", "${src_bitrate}k")
		} else {
			$set_video_bitrate_final = @("-b:v", "${set_video_bitrate_orig}k")
		}
	}

	$convert_args = @()
	if ($copy_codecs -eq "yes") {
		$convert_args = @("-c", "copy", "-map", "0")
	} else {
		$convert_args += $video_settings_args
		$convert_args += $set_video_bitrate_final
		$convert_args += $audio_settings_args
		$convert_args += @("-map_metadata", "0")
		if ($trackChoice -ne 'auto') {
			$audioMap = if ($trackChoice -eq 'all') { '0:a?' } else { "0:a:$([int]$trackChoice-1)" }
			$convert_args += @('-map','0:v:0?', '-map', $audioMap)
		}
	}

	# Одна загрузка на исходный файл, задач — по одной на часть. Обнуление стоит
	# ДО блока определения длительности: тонкий клиент грузит файл именно там,
	# и сброс после него стёр бы уже полученный идентификатор.
	$script:remoteUploadId = ''
	$script:remoteSubId = ''
	$fileDuration = 0
	$dur_match = [regex]::Match($ffmpeg_info, "(?m)^ {0,2}Duration:\s+(\d+):(\d+):(\d+(?:\.\d+)?)")
	if ($dur_match.Success) {
		$fileDuration = [int]$dur_match.Groups[1].Value * 3600 + [int]$dur_match.Groups[2].Value * 60 + [double]::Parse($dur_match.Groups[3].Value, [Globalization.CultureInfo]::InvariantCulture)
	}

	# Запасной источник длительности — ответ службы на POST /uploads/{id}/complete.
	# Он нужен ДО расчёта границ частей, поэтому загрузку делаем здесь, а не в цикле:
	# иначе `remote_active = yes` + `[split] length` у тонкого клиента давали
	# «Длительность неизвестна, разбиение пропущено», и фолбэк был мёртв. Загрузка
	# одна на файл — блок в цикле по частям её не повторит. Паритет с .sh.
	# $fileRemote — решение для ФАЙЛА: откат после сбоя ранней загрузки действует на
	# все его части (цикл по частям берёт отсюда исходное значение $partRemote).
	$fileRemote = ($remote_active -eq 'yes')
	if ($remote_active -eq 'yes' -and $dry_run -ne 'yes' -and $fileDuration -le 0 -and $length_coding_status -eq '+') {
		Log-Msg "INFO" "Длительность неизвестна локально — берём её у службы: $($file.Name)"
		$script:_remoteUploadName = $file.Name
		$script:RemoteUploadSidecar = "$manifest.upload"
		$script:remoteUploadId = Send-RemoteUpload $full_path
		$script:RemoteUploadSidecar = ''
		if ($script:remoteUploadId) {
			if ($script:RemoteUploadDuration) { $fileDuration = [double]$script:RemoteUploadDuration }
		} elseif (Test-RemoteFallbackAllowed $file.Name "загрузка не удалась") {
			# Сбой загрузки — отказ службы, а не «длительность неизвестна». Раньше
			# прогон шёл дальше: цикл по частям грузил файл второй раз и при удаче
			# отправлял его одной задачей ЦЕЛИКОМ, без разбиения, о котором просил
			# config.ini. Решает on_failure — как при сбое загрузки внутри цикла.
			$fileRemote = $false
		} else {
			Log-Msg "FAIL" "$($file.Name): загрузка не удалась"
			$script:countFail++
			Write-GUIProgress -CurrentFile $file.Name
			return
		}
	}

	# Видео/аудио фильтры для текущего файла. _base — снимок до per-part модификаций
	# (subtitles burn / meta -map). Восстанавливается в начале каждой итерации цикла
	# по частям, иначе значения накапливаются между частями.
	$convert_args_base = @() + $convert_args
	$vf_parts_base = @() + $vf_parts
	$af_parts_base = @() + $af_parts
	$current_vf_parts = [System.Collections.ArrayList]@($vf_parts)
	$current_af_parts = [System.Collections.ArrayList]@($af_parts)

	# Определение длительности и точек разреза
	if ($start_coding_status -eq "+" -and $fileDuration -gt 0 -and $start_coding_value -ge $fileDuration) {
		Log-Msg "FAIL" "Начало фрагмента за концом файла: $($file.Name)"
		$script:countFail++
		Write-GUIProgress -CurrentFile $file.Name
		return
	}
	if ($length_coding_status -eq "+") {
		$duration = $fileDuration

		if ($split_by_silence -eq "yes") {
			Write-Host "`nЖдите! Идёт поиск пауз в файле:`n$full_path`n"
			$search_silence = Invoke-FFmpegProcess @('-nostdin','-i',$full_path,'-nostats','-af',"silencedetect=n=${silence_threshold}:d=${silence_duration}",'-f','null','-')
			$split_points = @()
			$silence_start_val = $null
			foreach ($line in $search_silence) {
				$lineStr = "$line"
				# Знак обязателен в шаблоне: ffmpeg печатает и отрицательный silence_start
				# (например "silence_start: -0.0261224"). Без минуса строка не матчилась
				# вовсе, и вся пауза молча пропадала из списка точек разбиения.
				if ($lineStr -match "silence_start:\s+(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)") { $silence_start_val = [double]$matches[1] }
				if ($lineStr -match "silence_end:\s+(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)" -and $null -ne $silence_start_val) {
					$silence_end_val = [double]$matches[1]
					# Truncate, а не [int] и не Floor: приведение к int в .NET округляет «к
					# ближайшему чётному» (банковское), а printf "%d" в .sh усекает К НУЛЮ —
					# точка разреза по одной и той же паузе отличалась между платформами на
					# секунду. Floor совпадал с усечением только для положительных значений,
					# а silence_start бывает отрицательным (см. шаблон выше).
					$point = [Math]::Truncate(($silence_start_val + $silence_end_val) / 2)
					if ($point -gt 0 -and $point -lt $duration) { $split_points += [int]$point }
					$silence_start_val = $null
				}
			}
		}

		# F16. Сначала строим МОНОТОННЫЙ массив границ, и только потом считаем длительности
		# как разность соседних границ. Раньше длина i-й части бралась как
		# length_coding_value-(part_start-new_part_start) — то есть в предположении, что
		# СЛЕДУЮЩАЯ граница осталась на номинальном месте. Но она тоже сдвигалась к своей
		# тишине → между частями появлялись зазоры и перекрытия.
		$num = @()
		$length_silent_values = @{}
		$maxParts = 1000
		for ($i = 0; $i -lt $maxParts; $i++) {
			$nominal = $length_coding_value * $i
			if ($duration -le $nominal) { break }
			$bnd = $nominal
			# i=0 — начало файла: притягивать его к тишине нельзя, иначе начало срезается.
			if ($i -gt 0 -and $split_by_silence -eq "yes" -and $split_points.Count -gt 0) {
				$best_point = $nominal
				$best_diff = 999999
				foreach ($p in $split_points) {
					$d = [Math]::Abs($p - $nominal)
					if ($d -lt $best_diff) { $best_diff = $d; $best_point = $p }
				}
				# Floor — паритет с целочисленным length_coding_value/2 в .sh: [int] здесь
				# округлял бы банковски, и при length = 7 порог был бы 4 против 3 в SH —
				# одна пауза притягивалась бы на одной платформе и нет на другой.
				if ($best_diff -le [int][Math]::Floor($length_coding_value / 2)) { $bnd = $best_point }
			}
			# Монотонность: граница обязана строго расти, иначе получим часть нулевой или
			# отрицательной длины (две номинальные точки могли притянуться к одной тишине).
			if ($i -gt 0 -and $bnd -le $num[$i-1]) { $bnd = $nominal }
			if ($i -gt 0 -and $bnd -le $num[$i-1]) { break }
			$num += $bnd
		}
		if ($start_coding_status -ne '+' -and $duration -gt $length_coding_value * $maxParts) {
			Log-Msg FAIL "$($file.Name): более $maxParts частей. Задайте длину не менее $([Math]::Ceiling($duration / $maxParts)) с."
			$script:countFail++
			return
		}
		# Длительности = разности соседних границ. Последняя часть идёт ДО КОНЦА файла:
		# фиксированный -t обрезал бы хвост, если граница сдвинулась к тишине назад.
		if ($split_by_silence -eq "yes" -and $num.Count -gt 0) {
			for ($i = 0; $i -lt $num.Count; $i++) {
				if ($i + 1 -lt $num.Count) {
					$length_silent_values[$i] = $num[$i+1] - $num[$i]
				} else {
					$length_silent_values[$i] = "END"
				}
			}
		}
	} else {
		$num = @(0)
	}

	# Duration N/A или 0 → num пуст → файл молча пропускался. Обрабатываем целиком.
	#
	# «Целиком» обязано означать целиком. Раньше сбрасывался только массив границ, а
	# $current_set_length оставался равным `-t L` — выход без суффикса «(part.N)»
	# содержал ПЕРВЫЕ L секунд, статус OK, manifest записан, и следующий прогон
	# пропускал файл навсегда. Входы с Duration: N/A реальны: недописанные mkv/webm.
	$lengthDisabled = $false
	if ($num.Count -eq 0) {
		$num = @(0)
		if ($set_length_coding -and $start_coding_status -ne "+") {
			Log-Msg "WARN" "Длительность неизвестна: разбиение пропущено И ограничение длительности снято, файл обрабатывается целиком: $($file.Name)"
			$lengthDisabled = $true
		} else {
			Log-Msg "WARN" "Длительность неизвестна, разбиение пропущено: $($file.Name)"
		}
	}

	if ($start_coding_status -eq "+") {
		$num = @($start_coding_value)
		# Фрагмент [start, start+length]. $length_silent_values выше посчитан для
		# разбиения ОТ НУЛЯ, и фрагмент получал длину его первой части: конец
		# притягивался к паузе у length, а не у start+length. Притяжка та же, что в
		# .sh (порог — половина длины), но к концу самого фрагмента; паузы рядом нет —
		# номинальная длина (-t length).
		if ($split_by_silence -eq "yes" -and $length_coding_status -eq "+") {
			$length_silent_values = @{}
			$f_end = $start_coding_value + $length_coding_value
			$f_best = 999999; $f_len = $null
			foreach ($p in @($split_points)) {
				if ($p -le $start_coding_value) { continue }
				$d = [Math]::Abs($p - $f_end)
				if ($d -lt $f_best) { $f_best = $d; $f_len = $p - $start_coding_value }
			}
			if ($null -ne $f_len -and $f_best -le [int][Math]::Floor($length_coding_value / 2)) { $length_silent_values[0] = $f_len }
		}
	}

	# Один набор временных результатов на исходник.
	$script:anyFail = $false
	# Имена выходов всех частей — и при dry_run: по ним очистка D2 после цикла
	# отличает выход прошлого прогона от только что пересозданного.
	$plannedOutputs = @()
	$replaceable = New-CollisionMap
	$owned = New-CollisionMap
	if ([IO.File]::Exists($previousManifest)) {
		$record = [IO.File]::ReadAllLines($previousManifest)
		$owner = [string]($record | Where-Object { $_ -like 'source=*' } | Select-Object -First 1)
		if ($owner -and $_sep -eq '\') { $owner = ($owner -replace '^source=/([A-Za-z])/', 'source=$1:/').Replace('/','\') }
		if ($record -contains 'state=complete' -and [string]::Equals($owner,"source=$full_path",$pathComparison)) {
			foreach ($path in (Get-ManifestOutputs $previousManifest)) { $owned[(Get-CollisionKey (Get-CanonPath $path))] = $true }
		}
	}
	for ($index = 1; $index -le $num.Count; $index++) {
		$suffix = if ($num.Count -gt 1 -or $num[0] -ne 0) { " (part.$index)" } else { "" }
		$target = "$out_base$suffix.$current_format_out"
		$targetKey = Get-CollisionKey (Get-CanonPath $target)
		$plannedOutputs += $target
		if ($inputPaths.ContainsKey($targetKey) -or [IO.Directory]::Exists($target) -or
			($num.Count -gt 1 -and $overwrite_existing -ne 'yes' -and [IO.File]::Exists($target) -and !$owned.ContainsKey($targetKey))) {
			Log-Msg FAIL "${full_path}: конфликт выхода $target. Задайте отдельную папку назначения."
			$script:countFail++
			return
		}
		if ($overwrite_existing -eq 'yes' -or [IO.File]::Exists($target)) { $replaceable[$targetKey] = $true }
	}
	$script:pendingParts = [Collections.Generic.List[object]]::new()
	$script:partCount = $num.Count
	try {
	$c = 1
	foreach ($b in $num) {
		if (Test-ConversionCancelled) { break }
		$script:partIndex = $c - 1
		$pref = ""
		if ($num.Count -gt 1 -or $num[0] -ne 0) { $pref = " (part.$c)" }

		# Сброс из базы — см. _base снимки выше.
		$convert_args = @() + $convert_args_base; $sub_burned = $false
		$current_vf_parts = [System.Collections.ArrayList]@($vf_parts_base)
		$current_af_parts = [System.Collections.ArrayList]@($af_parts_base)

		$current_set_length = $set_length_coding
		# Длительность неизвестна → -t снят вместе с разбиением (см. выше).
		if ($lengthDisabled) { $current_set_length = "" }
		if ($split_by_silence -eq "yes" -and $length_coding_status -eq "+" -and -not $lengthDisabled) {
			$silent_idx = $c - 1
			if ($length_silent_values.ContainsKey($silent_idx)) {
				# F16. "END" — последняя часть: -t не ставим вообще, иначе хвост обрезается.
				if ($length_silent_values[$silent_idx] -eq "END") {
					$current_set_length = ""
				} else {
					$current_set_length = "-t $($length_silent_values[$silent_idx])"
				}
			}
		}

		# B2. Субтитры с subtitles_style
		$subtitles_args = @()
		if ($video_subtitles_status -eq "+" -and $copy_codecs -ne "yes" -and $audio_only -ne "yes") {
			$sub_found = $false
			$sub_file = $subtitlePath
			if ($sub_file) {
				if ($video_subtitles_value -eq "burn") {
					# Апостроф — единственный символ, которого не спасают кавычки
					# вокруг значения: внутри '…' backslash копируется буквально,
					# а первая же ' закрывает строку. Разбор двухуровневый (граф
					# фильтров → опции фильтра), поэтому экранирований два:
					# уровень опций ' → \' и уровень графа ' → '\'' — вместе \'\''.
					# Проверено на ffmpeg 8.1.2: и \' , и '\'' по отдельности дают
					# «Unable to open …/its video». Паритет с .sh и .cmd.
					$sub_escaped = $sub_file -replace '\\','/'
					$sub_escaped = $sub_escaped.Replace("'", "\'\''")
					$sub_escaped = $sub_escaped -replace ':','\:' -replace '\[','\[' -replace '\]','\]' -replace ';','\;' -replace '%','\%'
					$sub_burned = $true
					# subtitles — CPU-фильтр: на GPU-кадрах (hwaccel_output_format cuda/qsv)
					# ffmpeg падает с "Impossible to convert between the formats". Скачиваем
					# кадры в системную память перед прожигом. Проверено на RTX 5060 Ti.
					if ($use_hw_accel -and ($current_vf_parts -notcontains "hwdownload")) {
						$current_vf_parts.Add("hwdownload") | Out-Null
						$current_vf_parts.Add("format=nv12") | Out-Null
					}
					if ($subtitles_style) {
						$style = $subtitles_style.Replace('\','\\').Replace("'", "\'\''").Replace(':','\:')
						$current_vf_parts.Add("subtitles='${sub_escaped}':force_style='$style'") | Out-Null
					} else {
						$current_vf_parts.Add("subtitles='${sub_escaped}'") | Out-Null
					}
				}
				if ($video_subtitles_value -eq "meta") {
					if ($trackChoice -eq 'auto') { $convert_args += @("-map","0") }
					else { $src_sub_streams = 0 }
					$subtitles_args = @("-i", $sub_file, "-c:s", $sub_meta_codec, "-metadata:s:s:$src_sub_streams", "language=$subtitleLang")
					$convert_args += @("-map", "1")
				}
				$sub_found = $true
			}
		}
		if ($sub_burned) {
			$ptsFilter = @($current_vf_parts | Where-Object { $_ -like 'setpts=*' })
			foreach ($pts in $ptsFilter) { $current_vf_parts.Remove($pts); [void]$current_vf_parts.Add($pts) }
		}

		# Финализация фильтров
		$vf_args = @()
		if ($current_vf_parts.Count -gt 0) { $vf_args = @("-vf", ($current_vf_parts -join ",")) }
		$af_args = @()
		if ($current_af_parts.Count -gt 0) { $af_args = @("-af", ($current_af_parts -join ",")) }
		# copy_codecs несовместим с фильтрами
		if ($copy_codecs -eq "yes") { $vf_args = @(); $af_args = @() }

		$out_file = $plannedOutputs[$c-1]
		# Сборка аргументов (A5 — без Split, через массив).
		# -ss располагается ДО -i: fast seek по контейнеру вместо декодирования от 0.
		$ffmpegArgs = @("-hide_banner", "-nostats", "-xerror", "-strict", "-2")
		$ffmpegArgs += $hw_decode_args
		# F5: при прожиге субтитров input-side -ss сбивает PTS кадров → -ss на выход (ниже).
		if ($b -gt 0 -and -not $sub_burned) { $ffmpegArgs += @("-ss", "$b") }
		$ffmpegArgs += @("-i", $full_path)
		$ffmpegArgs += $subtitles_args
		$ffmpegArgs += $convert_args
		$ffmpegArgs += $thread_args
		$ffmpegArgs += $vf_args
		$ffmpegArgs += $af_args
		$outputSpeed = if ($playback_speed_status -eq "+" -and $copy_codecs -ne "yes") { [double]$playback_speed_value } else { 1.0 }
		$invariant = [Globalization.CultureInfo]::InvariantCulture
		$progressDur = ($fileDuration - $b) / $outputSpeed
		if ($progressDur -le 0) { $progressDur = $fileDuration / $outputSpeed }
		if ($b -gt 0 -and $sub_burned) { $ffmpegArgs += @("-ss", ($b / $outputSpeed).ToString('0.#########', $invariant)) }
		if ($current_set_length) {
			$outputLength = [double]($current_set_length -replace '^-t ', '') / $outputSpeed
			$ffmpegArgs += @("-t", $outputLength.ToString('0.#########', $invariant))
			$progressDur = $outputLength
		}
		$ffmpegArgs += @("-abort_on", "empty_output")
		# Пишем в соседний temp и переименовываем в цель только после rc=0. Прямая запись
		# в out_file означала, что прерванный прогон (Kill, падение, нехватка места)
		# оставлял обрезанный файл под финальным именем — следующий запуск принимал его
		# за готовый результат. Переименование в пределах каталога атомарно.
		$out_tmp = Get-PartialPath $out_file
		$ffmpegArgs += @($out_tmp, "-y")
		$ffmpegArgs = $ffmpegArgs | Where-Object { $_ -ne "" -and $_ -ne $null }

		# Удалённый бэкенд подменяет РОВНО этот участок: сборку argv и запуск
		# ffmpeg. Всё до и после остаётся общим — поэтому один config.ini даёт
		# один результат на обоих путях.
		#
		# $partRemote — решение ДЛЯ ЭТОЙ ЧАСТИ, а не для прогона: при
		# [remote] on_failure = local неудача службы переводит часть на локальный
		# ffmpeg, и она обязана провалиться в тот же самый код, что и обычный
		# локальный путь. Дубль локальной ветки означал бы два разных
		# «кодирования» из одного config.ini.
		$partRemote = $fileRemote
		$partDone = $false
		# Задача прошлой попытки: после падения клиента на ожидании или скачивании
		# продолжаем её, а не отправляем гигабайты заново. Ключ в sidecar'е несёт
		# номер части и подпись настроек, поэтому чужой отрезок и результат от
		# прежнего config.ini сюда попасть не могут. Годность задачи проверяется
		# одним запросом: мёртвая (404, failed, cancelled) отбрасывается, и путь
		# идёт обычной дорогой через загрузку. Паритет с .sh.
		$rJobSaved = ''
		if ($partRemote -and $dry_run -ne 'yes') {
			$script:RemoteUploadSidecar = "$manifest.upload"
			$rJobSaved = Read-RemoteUploadSidecarJob -Source $full_path -Part $c -Signature $file_sig
			$script:RemoteUploadSidecar = ''
			if ($rJobSaved -and -not (Test-RemoteJobUsable $rJobSaved)) { $rJobSaved = '' }
			if ($rJobSaved) {
				Log-Msg "INFO" "Продолжаем прежнюю задачу службы: $($file.Name)$pref — исходник заново не отправляется"
			}
		}
		if ($partRemote) {
			$rLen = 0
			if ($current_set_length -match '^-t\s+(\d+)') { $rLen = [int]$Matches[1] }
			# Третий аргумент — «sidecar найден»: без него поле subtitles уезжало
			# службе и при отсутствующем файле титров.
			$rMap = Get-RemoteOpForConfig ([int]$b) $rLen ([bool]$sub_found)
			if ($null -eq $rMap) {
				Log-Msg "FAIL" "$($file.Name): кодек $set_video_codec служба не поддерживает"
				$script:anyFail = $true; $script:countFail++
				$partRemote = $false; $partDone = $true
			} elseif ($dry_run -eq 'yes') {
				# dry_run НЕ загружает: «только показать команды» не имеет права
				# стоить часов трафика и гигабайт в хранилище службы.
				$script:remoteUploadId = '<pending>'
			} elseif ($rJobSaved) {
				# Исходник уже у службы, и задача по нему жива — загрузка не нужна.
			} elseif (-not $script:remoteUploadId) {
				Log-Msg "INFO" "Отправка на сервер: $($file.Name)"
				$script:_remoteUploadName = $file.Name
				# Sidecar рядом с manifest'ом: повторный запуск после обрыва
				# доходит до GET /uploads/<id> с настоящим смещением вместо того,
				# чтобы просить новую загрузку и лить гигабайты заново.
				$script:RemoteUploadSidecar = "$manifest.upload"
				$script:remoteUploadId = Send-RemoteUpload $full_path
				$script:RemoteUploadSidecar = ''
				if ($script:remoteUploadId) {
					# Длительность из ответа службы — запасной источник для тонкого
					# клиента без локального ffmpeg.
					# Имя переменной здесь — $fileDuration: писалось $file_duration, а
					# читалось везде $fileDuration, и «запасной источник длительности»
					# был мёртв на этой платформе.
					if ((-not $fileDuration -or $fileDuration -le 0) -and $script:RemoteUploadDuration) {
						$fileDuration = [double]$script:RemoteUploadDuration
					}
				} else {
					if (Test-RemoteFallbackAllowed $file.Name "загрузка не удалась") {
						$partRemote = $false
					} else {
						Log-Msg "FAIL" "$($file.Name): загрузка не удалась"
						$script:anyFail = $true; $script:countFail++
						$partRemote = $false; $partDone = $true
					}
				}
			}
			# Файл субтитров приходит той же дорогой, что видео: путей в параметрах
			# служба не принимает по построению. Это ОТДЕЛЬНЫЙ шаг, а не хвост ветки
			# загрузки видео выше: у тонкого клиента с [split] length видео грузится
			# ещё до цикла (ради длительности), ветка выше не исполняется ни для одной
			# части, и задача уходила без subtitle_upload_id — burn/meta приезжали без
			# субтитров со статусом OK. Тот же исход давала и часть, идущая следом за
			# откатом на локальный ffmpeg из-за сбоя загрузки титров. Паритет с .sh.
			# Провал загрузки титров — ПРОВАЛ части, а не тихое «без титров».
			if ($partRemote -and $dry_run -ne 'yes' -and -not $rJobSaved -and
			    $sub_found -and $sub_file -and -not $script:remoteSubId) {
				$script:remoteSubId = Send-RemoteUpload $sub_file
				if (-not $script:remoteSubId) {
					if (Test-RemoteFallbackAllowed $file.Name "загрузка файла субтитров не удалась") {
						$partRemote = $false
					} else {
						Log-Msg "FAIL" "$($file.Name): загрузка файла субтитров не удалась"
						$script:anyFail = $true; $script:countFail++
						$partRemote = $false; $partDone = $true
					}
				}
			}
		}

		if ($partRemote -and $dry_run -eq 'yes') {
			Invoke-RemoteDryRun $script:remoteUploadId $rMap.Op $rMap.Params $script:remoteSubId | Out-Null
			Write-GUIProgress -Command "Сервер: $($rMap.Op) $full_path -> $out_file"
			$partDone = $true
		} elseif ($partRemote) {
			# job_id живёт в sidecar рядом с upload_id: после падения клиента на фазе
			# ожидания или скачивания следующий запуск идёт сразу в GET /jobs/{id},
			# вместо повторной отправки гигабайт. Дедупликация службы спасает саму
			# задачу, но не трафик и не время.
			$jobId = ''
			if ($rJobSaved) {
				$jobId = $rJobSaved
			} else {
				$jobId = Submit-RemoteJob $script:remoteUploadId $rMap.Op $rMap.Params $script:remoteSubId
				if ($jobId) {
					$script:RemoteUploadSidecar = "$manifest.upload"
					Write-RemoteUploadSidecarJob -Source $full_path -Part $c -Signature $file_sig -JobId $jobId -UploadId $script:remoteUploadId
					$script:RemoteUploadSidecar = ''
				}
			}
			if ($jobId) {
				$startTime = Get-Date
				$onProgress = {
					param($pct, $label, $phase)
					Write-GUIProgress -FilePercent $pct -CurrentFile $label -Phase $phase
				}
				$onCancel = { $guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile) }
				if ((Wait-RemoteJob $jobId $file.Name $onProgress $onCancel)) {
					Write-GUIProgress -FilePercent 100 -CurrentFile $file.Name -Phase 'скачивание'
					if ((Receive-RemoteResult $jobId $out_tmp) -and -not (& $onCancel)) {
						Publish-EncodedResult $file $out_tmp $out_file $startTime $true | Out-Null
						$partDone = $true
					}
				}
				if (-not $partDone -and (Test-Path -LiteralPath $out_tmp)) {
					Remove-Item -LiteralPath $out_tmp -Force -ErrorAction SilentlyContinue
				}
			}
			if ($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) {
				$script:anyFail = $true
				break
			}
			# Не получилось — либо откат на локальный ffmpeg (шумный, по ключу),
			# либо fail. Молчаливого отката здесь нет ни в одной ветке.
			if (-not $partDone) {
				if (Test-RemoteFallbackAllowed $file.Name "удалённое кодирование не удалось") {
					$partRemote = $false
				} else {
					Log-Msg "FAIL" "$($file.Name)"
					$script:anyFail = $true; $script:countFail++
					$partDone = $true
				}
			}
		}

		if ($partDone) {
			# Часть уже обработана удалённым путём (или явно провалена).
		# D7. Dry-run
		} elseif ($dry_run -eq "yes") {
			Write-Host "[DRY-RUN] $ffmpeg $($ffmpegArgs -join ' ')"
			$_cmdStr = "$ffmpeg $($ffmpegArgs -join ' ')".Replace($out_tmp, $out_file)
			Write-GUIProgress -FilePercent 100 -CurrentFile $file.Name -Command $_cmdStr
		} else {
			$subtitleTemp = $null
			if ($subtitles_args.Count -gt 0 -and ($b -gt 0 -or $current_set_length -or $outputSpeed -ne 1)) {
				$subtitleLength = if ($current_set_length) { [double]($current_set_length -replace '^-t ', '') } else { 0 }
				try {
					$cues = @(Get-WindowedSubtitle $sub_file $b $subtitleLength $outputSpeed)
					$subIdx = [Array]::IndexOf($ffmpegArgs, $sub_file)
					$subtitleTemp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString('N') + [IO.Path]::GetExtension($sub_file))
					[IO.File]::WriteAllText($subtitleTemp, ($cues -join "`n`n") + "`n")
					if ($subIdx -ge 0) {
						$ffmpegArgs[$subIdx] = $subtitleTemp
						$demuxer = if ([IO.Path]::GetExtension($sub_file) -ieq '.vtt') { 'webvtt' } else { 'srt' }
						$ffmpegArgs = @($ffmpegArgs[0..($subIdx - 2)]) + @('-f', $demuxer) + @($ffmpegArgs[($subIdx - 1)..($ffmpegArgs.Count - 1)])
					}
				} catch {
					Log-Msg "FAIL" "Не удалось обрезать субтитры: $_"
					$script:countFail++; $script:anyFail = $true
					break
				}
			}
			Log-Msg "INFO" "Кодирование: $($file.Name) -> $(Split-Path $out_file -Leaf)"
			$_cmdStr = "$ffmpeg $($ffmpegArgs -join ' ')".Replace($out_tmp, $out_file)
			Write-GUIProgress -FilePercent 0 -CurrentFile $file.Name -Command $_cmdStr

			# J1. Запуск ffmpeg с прогресс-файлом
			$progressTempFile = [System.IO.Path]::GetTempFileName()
			$ffmpegArgsWithProgress = $ffmpegArgs[0..($ffmpegArgs.Count-2)] + @("-progress", $progressTempFile) + @($ffmpegArgs[-1])

			$startTime = Get-Date
			$proc = New-Object System.Diagnostics.Process
			$proc.StartInfo.FileName = $ffmpeg
			$proc.StartInfo.UseShellExecute = $false
			$proc.StartInfo.CreateNoWindow = $true
			$proc.StartInfo.RedirectStandardError = $true
			# Аргументы передаём как строку с экранированием по правилам CommandLineToArgvW:
			# backslash перед кавычкой и в конце токена удваиваем, иначе trailing `\`
			# (напр. путь "C:\dir\") экранирует закрывающую кавычку и смещает границу аргумента.
			$proc.StartInfo.Arguments = ($ffmpegArgsWithProgress | ForEach-Object {
				if ($_ -match '[ \t"\\]') {
					$a = [regex]::Replace($_, '(\\*)"', '$1$1\"')
					$a = [regex]::Replace($a, '(\\+)$', '$1$1')
					'"' + $a + '"'
				} else { $_ }
			}) -join " "
			# F08. stderr дренируем АСИНХРОННО в буфер, чтобы не было дедлока с
			# чтением -progress temp-файла; на ошибке покажем последние строки.
			# try/finally вокруг всей жизни процесса. Ctrl+C в CLI останавливает конвейер
			# PowerShell, но НЕ доходит до ffmpeg: он запущен с CreateNoWindow, то есть в
			# собственной скрытой консоли, куда CTRL_C_EVENT родительской консоли не
			# доставляется. Без finally он дописывал файл до конца (часы на большом входе),
			# а .ffconv-partial-* оставался в destination. GUI-путь защищён cancel-файлом,
			# .sh — trap-ом; CLI-PS1 был единственным незакрытым. finally выполняется и при
			# остановке конвейера.
			$procDone = $false
			try {
			$proc.Start() | Out-Null
				$stderrTask = $proc.StandardError.ReadToEndAsync()

			# Обновляем прогресс в GUI-файл (если GUI) или Write-Progress (если CLI)
			while (!$proc.HasExited) {
				Start-Sleep -Milliseconds 400
				# Проверка отмены
				if ($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) {
					try { $proc.Kill() } catch {}
					break
				}
				# Читаем прогресс-файл ffmpeg
				$fpct = 0
				if (Test-Path -LiteralPath $progressTempFile) {
					$fs = $null; $sr = $null
					try {
						$fs = [System.IO.FileStream]::new($progressTempFile, 'Open', 'Read', 'ReadWrite')
						$sr = [System.IO.StreamReader]::new($fs)
						$fc = $sr.ReadToEnd()
						$m = [regex]::Matches($fc, '(?m)^out_time=(\d+):(\d+):(\d+(?:\.\d+)?)\r?$')
						if ($m.Count -gt 0 -and $progressDur -gt 0) {
							$last = $m[$m.Count - 1]
							$outSec = [int]$last.Groups[1].Value * 3600 + [int]$last.Groups[2].Value * 60 + [double]::Parse($last.Groups[3].Value, $invariant)
							$fpct = [int]($outSec / $progressDur * 100)
							$fpct = [Math]::Min($fpct, 99)
						}
					} catch {} finally {
						# Закрываем в finally — иначе при исключении в ReadToEnd хендл файла течёт
						# каждые 400мс. StreamReader.Dispose() закрывает и нижележащий FileStream.
						if ($sr) { $sr.Dispose() } elseif ($fs) { $fs.Dispose() }
					}
				}

				if ($guiProgressFile) {
					Write-GUIProgress -FilePercent $fpct -CurrentFile $file.Name
				} else {
					# CLI: Write-Progress
					Write-Progress -Activity "Кодирование" -Status $file.Name -PercentComplete $fpct
				}
			}

			$proc.WaitForExit()
			$errBuf = @($stderrTask.Result -split "\r?\n" | Where-Object { $_ })
			$exitCode = $proc.ExitCode
			$inputErrors = @($errBuf | Where-Object { $_ -match 'partial file|Impossible to open|Error during demuxing|corrupt input packet|Packet corrupt|Error demuxing' })
			if ($inputErrors.Count) { $exitCode = 1; $errBuf = $inputErrors }
			Remove-Item -LiteralPath $progressTempFile -Force -ErrorAction SilentlyContinue
			if ($subtitleTemp) { Remove-Item -LiteralPath $subtitleTemp -Force -ErrorAction SilentlyContinue }
			if (-not $guiProgressFile) { Write-Progress -Activity "Кодирование" -Completed }

			$elapsed = (Get-Date) - $startTime
			$elapsedStr = "{0}m {1}s" -f [Math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds

			# E2. Обработка ошибок
			if ($exitCode -ne 0) {
				Log-Msg "FAIL" "$($file.Name) (exit code $exitCode, $elapsedStr)"
				if ($errBuf.Count -gt 0) {
					$errBuf | Select-Object -Last 3 | ForEach-Object { Log-Msg "FAIL" "  $_" }
				}
				# Ждём освобождения файла после Kill
				Start-Sleep -Milliseconds 500
				if (Test-Path -LiteralPath $out_tmp) { Remove-Item -LiteralPath $out_tmp -Force -ErrorAction SilentlyContinue }
				$script:anyFail = $true
				$script:countFail++
			} else {
				# Публикация — общая с удалённым путём (см. Publish-EncodedResult выше).
				Publish-EncodedResult $file $out_tmp $out_file $startTime | Out-Null
			}
			$procDone = $true
			} finally {
				if (-not $procDone) {
					try { if ($proc -and -not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() } } catch {}
					if ($subtitleTemp) { Remove-Item -LiteralPath $subtitleTemp -Force -ErrorAction SilentlyContinue }
					Remove-Item -LiteralPath $progressTempFile -Force -ErrorAction SilentlyContinue
					if (Test-Path -LiteralPath $out_tmp) { Remove-Item -LiteralPath $out_tmp -Force -ErrorAction SilentlyContinue }
				}
				$proc.Dispose()
			}
		}
		$c++
	}

	# Manifest пишем только когда удались ВСЕ части. Именно его отсутствие заставит
	# следующий запуск доделать файл, вместо того чтобы принять уцелевшую (part.1) за
	# готовый результат. Частичный успех manifest'а не получает намеренно.
	if ($dry_run -eq "yes") {
		if (-not $script:anyFail) { Remove-ManifestOutputs $oldOutputs $outputDirectory $full_path $current_format_out $plannedOutputs }
	} elseif (-not $script:anyFail -and !(Test-ConversionCancelled)) {
		if ($script:pendingParts.Count -ne $plannedOutputs.Count -or !(Complete-Parts)) {
			if (!(Test-ConversionCancelled)) { $script:countFail++ }
			return
		}
		$script:totalInBytes += $file.Length
		foreach ($part in $script:pendingParts) {
			Log-Msg OK "$($file.Name) -> $($part.Path) ($($part.Time))"
			$script:countOk++
			$script:totalOutBytes += Get-FileSize $part.Path
			Add-GUIResult $part.Path
		}
		if (!(Test-ConversionCancelled) -and $script:countFail -eq $failBefore) { Write-GUIProgress -FilePercent 100 -CurrentFile $file.Name }
		if (Test-ConversionCancelled) { return }
		Remove-ManifestOutputs $oldOutputs $outputDirectory $full_path $current_format_out $plannedOutputs
		if ($legacyManifest) {
			try { [IO.File]::Delete($legacyManifest) }
			catch { Log-Msg "WARN" "Не удалось убрать прежний manifest: $legacyManifest. $_" }
		}
		# Файл доделан — возобновлять нечего, и sidecar (upload_id, подпись, задачи
		# частей) не имеет права переживать успешный прогон: иначе следующий заход по
		# тому же файлу нашёл бы в нём идентификаторы уже опубликованных задач.
		# Удаляет его вызывающий, потому что Send-RemoteUpload теперь оставляет файл
		# жить до этой точки.
		if ($remote_active -eq 'yes') {
			$script:RemoteUploadSidecar = "$manifest.upload"
			Clear-RemoteUploadSidecar
			$script:RemoteUploadSidecar = ''
		}
	}
	} finally {
		$script:partCount = 0
		foreach ($part in $script:pendingParts) { Remove-Item -LiteralPath $part.Tmp -Force -ErrorAction SilentlyContinue }
	}
}

# F-modes. Спецрежимы (merge/extract/frame/copy/audio) взаимоисключающи: при нескольких
# включённых часть опций молча игнорируется. Называем эффективный режим по приоритету
# merge>extract>frame>copy>audio и ЯВНО предупреждаем о проигнорированных.
$_activeModes = @()
if ($merge_files -eq "yes")        { $_activeModes += "merge" }
if ($extract_audio_copy -eq "yes") { $_activeModes += "extract" }
if ($create_frame -eq "yes")       { $_activeModes += "frame" }
if ($copy_codecs -eq "yes")        { $_activeModes += "copy" }
if ($audio_only -eq "yes")         { $_activeModes += "audio" }
if ($_activeModes.Count -gt 1 -and $asr_enabled -ne 'yes') {
	Log-Msg "WARN" "Включено несколько взаимоисключающих режимов ($($_activeModes -join ' ')). Активен «$($_activeModes[0])» (приоритет merge>extract>frame>copy>audio), остальные проигнорированы."
}

# --- Распознавание речи: отдельный режим вместо конвертации ---
$asr_active = 'no'
if ($asr_enabled -eq 'yes') {
	if (-not (Get-Command Invoke-AsrPreflight -ErrorAction SilentlyContinue)) {
		Write-Host "[ОШИБКА] [asr] enabled = yes, но рядом со скриптом нет asr_client.ps1."
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "Нет модуля asr_client.ps1"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	if ($remote_enabled -eq 'yes') {
		Log-Msg "INFO" "[remote] в режиме распознавания не используется: конвертации нет"
		$remote_enabled = 'no'
	}
	if (-not (Invoke-AsrPreflight)) {
		# «Остановить» во время выбора адреса — отмена, а не сбой сервера.
		if ($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) {
			Write-GUIProgress -FilePercent 100 -CurrentFile "Отменено" -State "cancelled" -ExitCode 1 -Message "Отменено пользователем"
		} else {
			Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message $script:AsrPreflightError
		}
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	$asr_active = 'yes'
}

# --- Удалённый бэкенд: включён ли он для ЭТОГО прогона ---
$remote_active = 'no'
if ($remote_enabled -eq 'yes') {
	if (-not (Get-Command Set-RemoteActive -ErrorAction SilentlyContinue)) {
		Write-Host "[ОШИБКА] [remote] enabled = yes, но рядом со скриптом нет remote_client.ps1."
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "Нет модуля remote_client.ps1"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	Set-RemoteActive | Out-Null
	if ($script:remote_fatal) {
		# Preflight не прошёл — не трогаем ни одного файла. Отказать на сотом
		# файле из двухсот дороже, чем на нулевом. Подробная причина уже
		# напечатана preflight'ом ([ОШИБКА]-строки GUI собирает сам).
		Write-Host "[ОШИБКА] Проверка службы не прошла. Локальная обработка не началась."
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message $(if ($script:RemotePreflightError) { "Локальная обработка не началась. Удалённый бэкенд: $($script:RemotePreflightError)" } else { "Локальная обработка не началась. Удалённый бэкенд: проверка службы конвертации не прошла" })
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	$remote_active = $script:remote_active
	if ($remote_active -eq 'yes') {
		if ($remote_on_failure -eq 'local' -and -not $ffmpeg_available) {
			Write-Host "[ПРЕДУПРЕЖДЕНИЕ] on_failure = local, но локального ffmpeg нет: откатываться будет некуда."
		}
		# Границы «тонкого клиента». Разбиение по тишине читает границы у
		# ЛОКАЛЬНОГО ffmpeg (silencedetect); брать их у службы отклонено спекой
		# (раздел 3.1) как второй источник правды. Без ffmpeg честнее отказать
		# явно, чем молча разбить файл не там.
		if (-not $ffmpeg_available -and $split_by_silence -eq 'yes') {
			Write-Host "[ОШИБКА] split_by_silence = yes требует локального ffmpeg (silencedetect), а он не найден."
			Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "split_by_silence = yes требует локального ffmpeg (silencedetect), а он не найден"
			Pause-Prompt "Нажмите [Enter], чтобы выйти..."
			exit 1
		}
		Log-Msg "INFO" "Удалённый бэкенд включён: кодирование уходит на службу конвертации"
	}
	# Режим оказался локальным (merge/copy/frames/audio), а ffmpeg нет — дальше
	# идти некуда, и сказать об этом надо здесь, а не падать на первом файле.
	if ($remote_active -ne 'yes' -and -not $ffmpeg_available) {
		Write-Host "`n[ОШИБКА] ffmpeg не найден ($ffmpeg), а этот режим считается локально.`n"
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибка" -State "failed" -ExitCode 1 -Message "ffmpeg не найден ($ffmpeg), а этот режим считается локально"
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
}

# --- Боевая самопроверка удалённого пути ---
# Отдельный режим, а не часть прогона: он ничего не конвертирует и обязан
# завершиться до того, как будет тронут хоть один файл пользователя.
if ($env:FFCONV_REMOTE_SELFTEST -eq '1') {
	if ($remote_enabled -ne 'yes') {
		Write-Host "[ОШИБКА] --remote-selftest требует [remote] enabled = yes в config.ini."
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	if (-not (Get-Command Invoke-RemoteSelftest -ErrorAction SilentlyContinue)) {
		Write-Host "[ОШИБКА] Рядом со скриптом нет remote_client.ps1 — самопроверка невозможна."
		Pause-Prompt "Нажмите [Enter], чтобы выйти..."
		exit 1
	}
	$_stRc = Invoke-RemoteSelftest
	Pause-Prompt "Нажмите [Enter], чтобы выйти..."
	exit $_stRc
}

# F10. Порядок объединения — по коду символа (ordinal) полного пути, где '\' заменён
# на '/': ровно `LC_ALL=C sort -z` в .sh и оба однострочника .cmd. Sort-Object
# сравнивает с учётом культуры и без регистра — a1 раньше B2, — а разделитель '\'
# (0x5C) стоит после цифр и заглавных, '/' (0x2F) — до: clips\ и clips2\
# склеивались в другом порядке, чем в .sh, даже при байтовой сортировке.
function Get-InputPathOrder {
	param($Files)
	$items = @($Files | Where-Object { $null -ne $_ })
	$keys = [string[]]@($items | ForEach-Object {
		$path = $_.FullName.Replace([IO.Path]::DirectorySeparatorChar, [char]'/')
		# UTF-8 hex сохраняет байтовый порядок, включая символы вне BMP.
		[BitConverter]::ToString([Text.Encoding]::UTF8.GetBytes($path))
	})
	# Приведения обязательны: без них PowerShell берёт обобщённый Sort<TKey,TValue>,
	# молча копирует $items в типизированный массив и сортирует КОПИЮ.
	[Array]::Sort([Array]$keys, [Array]$items, [System.Collections.IComparer][StringComparer]::Ordinal)
	return ,$items
}

# --- Основная логика ---
if ($asr_active -eq 'yes') {
	Invoke-AsrRun $format_files_in_list
} elseif ($merge_files -eq "yes") {
	if (($format_files_in_list | Measure-Object).Count -eq 0) {
		Log-Msg "WARN" "Нет файлов для объединения в $folder_sources"
		$script:countSkip++
	} else {
	$_mergeSorted = Get-InputPathOrder $format_files_in_list
		$fname = $_mergeSorted[0].Name
	$mergeTarget = Join-Path $folder_destination $fname
	if ($overwrite_existing -ne "yes" -and (Test-Path -LiteralPath $mergeTarget)) {
		# Цель существует, а перезапись выключена — это ПРОПУСК, и он обязан быть
		# назван. Раньше ветки не было вовсе: сводка показывала 0/0/0, rc=0, GUI писал
		# «Готово», и понять, почему объединения не произошло, было нечем.
		Log-Msg "SKIP" "Объединение пропущено: «$mergeTarget» уже существует (overwrite_existing = no)"
		$script:countSkip++
	} else {
		$tmpFile = [System.IO.Path]::GetTempFileName()
		$mergeTmp = $null
		try {
		[System.IO.File]::WriteAllLines($tmpFile, ($_mergeSorted.FullName | ForEach-Object { "file '" + ($_ -replace "'", "'\''") + "'" }))
		# Мержим в соседний temp, а не сразу поверх цели. Прежний вызов шёл без -y на
		# существующий файл: ffmpeg спрашивал «File exists. Overwrite? [y/N]» и висел,
		# ожидая stdin, которого в batch/GUI нет. А упавший мерж оставлял partial под
		# именем цели, и следующий запуск принимал его за готовый результат.
		# F-merge-inplace. Цель не может совпасть ни с одним входом (dest == source): мерж
		# затёр бы источник собой, а следующий прогон задублировал бы объединённый файл.
		$_canonMergeTarget = (Get-CanonPath $mergeTarget)
		$_mergeTargetIsInput = $false
		foreach ($_mi in $_mergeSorted) {
			if ((Get-CanonPath $_mi.FullName) -ieq $_canonMergeTarget) { $_mergeTargetIsInput = $true; break }
		}
		$mergeTmp = Get-PartialPath $mergeTarget
		if ($_mergeTargetIsInput) {
			Log-Msg "FAIL" "Объединение отклонено: результат «$mergeTarget» совпадает с одним из входов (in-place merge затёр бы источник). Задайте другой destination."
			$script:countFail++
			# Временный concat-список удаляем и здесь: без этого отклонённый in-place
			# мерж оставлял файл в %TEMP% на каждом прогоне.
			Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
		} elseif ($dry_run -eq "yes") {
				$plan = "$ffmpeg -loglevel error -f concat -safe 0 -i [$($_mergeSorted.FullName -join ' | ')] -c copy -map 0 -> $mergeTarget"
				Write-Host "[DRY-RUN] $plan"
				Write-GUIProgress -Command $plan
			Remove-Item -LiteralPath $tmpFile -Force
		} else {
			Log-Msg "INFO" "Объединение файлов -> $mergeTarget"
			if (Test-Path -LiteralPath $mergeTmp) { Remove-Item -LiteralPath $mergeTmp -Force -ErrorAction SilentlyContinue }
			# 2>&1 в конвейер: в hostless-runspace GUI stderr нативной команды иначе
			# оседает в $ps.Streams.Error, и успешное объединение показывалось как
			# «Ошибка» с MessageBox.
			$inputError = $false
			Invoke-FFmpegProcess @('-hide_banner','-nostdin','-loglevel','error','-strict','-2','-f','concat','-safe','0','-i',$tmpFile,'-c','copy','-map','0','-y',$mergeTmp) | ForEach-Object { Write-Host "$_"; if ("$_" -match 'partial file|Impossible to open|Error during demuxing|corrupt input packet|Packet corrupt|Error demuxing') { $inputError = $true } }
			$mergeRc = if ($inputError) { 1 } else { $script:ffmpegExit }
			# rc=0 сам по себе не гарантирует читаемый контейнер — валидируем тем же
			# `-f null -`, что и обычные выходные файлы, и только потом подменяем цель.
			$mergeOk = $false
			if ($mergeRc -eq 0 -and (Test-Path -LiteralPath $mergeTmp) -and (Get-FileSize $mergeTmp) -gt 0) {
				Invoke-FFmpegProcess @('-nostdin','-v','error','-i',$mergeTmp,'-f','null','-') | Out-Null
				if ($script:ffmpegExit -eq 0) { $mergeOk = $true }
			}
			if ($mergeOk) {
				# F-rename. Публикацию подтверждаем: -ErrorAction Stop + наличие цели.
				try {
					Move-Item -LiteralPath $mergeTmp -Destination $mergeTarget -Force -ErrorAction Stop
				} catch { $mergeOk = $false }
				if ($mergeOk -and (Test-Path -LiteralPath $mergeTarget -PathType Leaf)) {
					Log-Msg "OK" "Объединение файлов -> $mergeTarget"
					$script:countOk++
						Add-GUIResult $mergeTarget
				} else {
					Log-Msg "FAIL" "Объединение файлов: не удалось опубликовать результат (rename)"
					if (Test-Path -LiteralPath $mergeTmp) { Remove-Item -LiteralPath $mergeTmp -Force -ErrorAction SilentlyContinue }
					$script:countFail++
				}
			} else {
				Log-Msg "FAIL" "Объединение файлов"
				if (Test-Path -LiteralPath $mergeTmp) { Remove-Item -LiteralPath $mergeTmp -Force -ErrorAction SilentlyContinue }
				$script:countFail++
			}
			Remove-Item -LiteralPath $tmpFile -Force
		}
			} finally {
				Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue
				if ($mergeTmp) { Remove-Item -LiteralPath $mergeTmp -Force -ErrorAction SilentlyContinue }
			}
	}
	}
} else {
	# B1b. Последовательная обработка файлов
	# Параллельная обработка через ForEach-Object -Parallel требует полной передачи
	# всех переменных и функций через $using:, что несовместимо с текущей архитектурой
	# (Encode-File использует $script:-переменные). Используется последовательная обработка.
	foreach ($file in $format_files_in_list) {
		if ($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) { break }
		Encode-File -file $file
	}
}

# --- J2. Итоговая сводка ---
$elapsedAll = (Get-Date) - $script:startTimeAll
$elapsedAllStr = "{0} мин {1} сек" -f [Math]::Floor($elapsedAll.TotalMinutes), $elapsedAll.Seconds

if (-not $guiProgressFile) {
	# CLI: показываем сводку в консоли
	Write-Host ""
	Write-Host "══════════════════════════════════════════════"
	# Пустой прогон обязан объяснять себя: сводка 0/0/0 без единой строки
	# неотличима от «отработало и ничего не нашло по ошибке в пути», а GUI при
	# этом показывает «Готово».
	if (($format_files_in_list | Measure-Object).Count -eq 0) {
		Write-Host ("  Входных файлов не найдено: в «{0}» нет файлов с расширениями из [other] format_files_in ({1})." -f $folder_sources, $format_files_in)
	}
	Write-Host ("  Опубликовано результатов: {0}" -f $script:countOk)
	Write-Host ("  Пропущено:   {0} (уже существуют)" -f $script:countSkip)
	Write-Host ("  Ошибки:      {0}" -f $script:countFail)
	if ($script:AsrStopReason) {
		Write-Host ("  Остановлено: {0}" -f $script:AsrStopReason)
		Write-Host ("  Не обработано: {0}" -f $script:AsrNotProcessed)
	}
	if ($script:countLocalFallback -gt 0) {
		Write-Host ("  Посчитано локально: {0} (служба была недоступна)" -f $script:countLocalFallback)
	}
	Write-Host ("  Время:       {0}" -f $elapsedAllStr)
	if ($script:totalInBytes -gt 0) {
		function Format-Bytes($b) {
			if ($b -ge 1GB) { "{0:F1} GB" -f ($b / 1GB) }
			elseif ($b -ge 1MB) { "{0:F1} MB" -f ($b / 1MB) }
			else { "{0:F0} KB" -f ($b / 1KB) }
		}
		$compressLabel = if ($script:totalOutBytes -gt $script:totalInBytes) { 'увеличение' } else { 'сжатие' }
		$compressPct = [Math]::Round([Math]::Abs((1 - $script:totalOutBytes / $script:totalInBytes) * 100), 0, [MidpointRounding]::AwayFromZero)
		Write-Host ("  Вход:        {0}" -f (Format-Bytes $script:totalInBytes))
		Write-Host ("  Выход:       {0} ({1} {2}%)" -f (Format-Bytes $script:totalOutBytes), $compressLabel, $compressPct)
	}
	Write-Host "══════════════════════════════════════════════"
	Write-Host ""
	Pause-Prompt "Нажмите [Enter], чтобы продолжить..."
} else {
	# GUI: записываем финальное состояние. F17. Финал обязан назвать исход явно —
	# GUI не видит наш exit code и по одному «Готово» не отличит провал от успеха.
	if ($guiCancelFile -and (Test-Path -LiteralPath $guiCancelFile)) {
		Write-GUIProgress -FilePercent 100 -CurrentFile "Отменено" -State "cancelled" -ExitCode 1 -Message "Отменено пользователем"
	} elseif ($script:countFail -gt 0) {
		$_failMsg = if ($script:AsrStopReason) { "Остановлено: $($script:AsrStopReason)" } else { "Файлов с ошибками: $($script:countFail)" }
		Write-GUIProgress -FilePercent 100 -CurrentFile "Ошибки" -State "failed" -ExitCode 1 -Message $_failMsg
	} else {
		if ($script:totalFiles -eq 0) {
			Write-GUIProgress -CurrentFile "Входных файлов нет" -State "empty" -ExitCode 0
		} else {
			Write-GUIProgress -FilePercent 100 -CurrentFile "Готово" -State "success" -ExitCode 0
		}
	}
}

# Exit code отражает наличие ошибок — cron/CI могут детектировать провал батча.
# Откат на локальный ffmpeg тоже даёт ненулевой код: пользователь просил считать
# на сервере, и то, что он получил результат другим способом, обязано быть видно
# и в автоматике, а не только в сводке на экране.
if ($script:countFail -gt 0) { exit 1 }
if ($script:countLocalFallback -gt 0 -or (Test-ConversionCancelled)) { exit 1 }
exit 0
