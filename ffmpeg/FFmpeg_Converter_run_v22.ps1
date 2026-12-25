# ============================================================
# FFmpeg Converter — Конфигурация (PowerShell)
# ============================================================

$configFile = Join-Path $PSScriptRoot "config.ini"

# --- Авто-определение ffmpeg рядом со скриптом ---
$ffmpeg = if (Test-Path -LiteralPath "$PSScriptRoot\ffmpeg.exe") { "$PSScriptRoot\ffmpeg.exe" } else { "ffmpeg" }
$tool = Get-Command $ffmpeg -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if ($tool) { $ffmpeg = $tool.Source }

# --- Чтение config.ini ---
# Файл разбирается ОДИН раз в хеш-таблицу «Секция::Ключ». Раньше каждый из ~30
# вызовов Read-Config заново открывал config.ini и шёл по нему построчно —
# 30-кратный I/O на старте (заметно, если конфиг лежит на сетевом диске).
# Кэш привязан к пути: смена $configFile (так делают тесты) читает файл заново.
# Хеш-таблица PowerShell регистронезависима — паритет с прежними `-eq`/`-match`,
# которые тоже игнорировали регистр секции и ключа. Первое вхождение ключа
# выигрывает: прежняя версия возвращалась на первом совпадении.
$script:_cfgCache     = @{}
$script:_cfgCacheFile = $null
# Кавычки вокруг значения — обычный результат «Копировать как путь» в проводнике
# Windows. Без снятия путь «"C:/video/in"» не находился ни на одной платформе,
# а PS1 вдобавок падал исключением IsPathRooted.
function Remove-ConfigQuotes {
	param([string]$Value)
	$v = $Value.Trim()
	if ($v.Length -ge 2) {
		if (($v[0] -eq '"' -and $v[-1] -eq '"') -or ($v[0] -eq "'" -and $v[-1] -eq "'")) {
			return $v.Substring(1, $v.Length - 2)
		}
	}
	return $v
}

# Инлайн-комментарий. " #" внутри ведущего значения в кавычках — часть значения:
# «Копировать как путь» для папки «C:\video #1» даёт "C:\video #1", и срез до
# Remove-ConfigQuotes оставлял "C:\video. Паритет с read_config в .sh и
# :strip_inline_comment в .cmd: комментарий ищется после закрывающей кавычки.
function Remove-ConfigComment {
	param([string]$Value)
	$m = [regex]::Match($Value, '^("[^"]*"|''[^'']*'')')
	if ($m.Success) { return $m.Value + ($Value.Substring($m.Length) -replace ' +#.*', '') }
	if ($Value -match '^["'']') { return $Value }
	return ($Value -replace ' +#.*', '')
}

# Подстановка ${ENV_VAR} — тот же алгоритм, что у read_config в .sh и :expand_env
# в .cmd: первое вхождение за итерацию, имя обязано быть идентификатором
# [A-Za-z_][A-Za-z0-9_]*, иначе WARN и значение остаётся как есть. Прежний
# шаблон на \w+ молча оставлял ${MY-VAR} литералом (а ${1X} подставлял), CMD же
# подставлял любое имя — один config.ini давал на платформах разное. Не более
# 32 подстановок: самоссылка (SELF='${SELF}') не зациклит разбор.
function Expand-ConfigEnv {
	param([string]$Value, [bool]$Quiet)
	for ($i = 0; $i -lt 32; $i++) {
		$m = [regex]::Match($Value, '\$\{([^}]*)\}')
		if (-not $m.Success) { break }
		$vn = $m.Groups[1].Value
		if (-not [regex]::IsMatch($vn, '^[A-Za-z_][A-Za-z0-9_]*$')) {
			Write-Host "WARN: '`${$vn}' — недопустимое имя переменной окружения, оставлено как есть"
			break
		}
		$ev = [Environment]::GetEnvironmentVariable($vn)
		if ([string]::IsNullOrEmpty($ev)) {
			if (-not $Quiet) { Write-Host "WARN: переменная $vn не задана" }
			$ev = ''
		}
		$count = [regex]::Matches($Value,[regex]::Escape($m.Value)).Count
		if ($Value.Length + [long]$count * ($ev.Length - $m.Length) -gt 1000000) {
		    Write-Host 'WARN: подстановка переменных превысила допустимую длину'
		    return ''
		}
		$Value = $Value.Replace($m.Value, $ev)
	}
	if ($i -eq 32 -and $Value -match '\$\{[^}]*\}') {
		Write-Host 'WARN: превышен лимит подстановок переменных окружения (32), остаток оставлен как есть'
	}
	return $Value
}

function Read-Config {
	param([string]$Key, [string]$Section, [string]$Default = "")
	if ($script:_cfgCacheFile -ne $configFile) {
		$script:_cfgCache     = @{}
		$script:_cfgCacheFile = $configFile
		if ($configFile -and (Test-Path -LiteralPath $configFile)) {
			$curSection = ""
			foreach ($line in (Get-Content -LiteralPath $configFile -Encoding UTF8)) {
				$line = $line.Trim()
				if ([string]::IsNullOrEmpty($line) -or $line.StartsWith("#")) { continue }
				if ($line -match '^\[([^\]]+)\]$') {
					$curSection = $Matches[1]
					continue
				}
				if ($curSection -and $line -match '^([^=]+?)\s*=\s*(.*)') {
					$_k = "${curSection}::$($Matches[1].Trim())"
					if ($script:_cfgCache.ContainsKey($_k)) { continue }
					$val = Remove-ConfigComment $Matches[2]
					# Подстановка ${ENV_VAR} из окружения (паритет с yt-dlp). Не задана → пусто + WARN.
					# Кроме секции [remote]: там TRANSCODE_URL/TRANSCODE_API_KEY не заданы у
					# всех, кто удалённым бэкендом не пользуется (а он выключен по умолчанию).
					# Здесь файл разбирается ЦЕЛИКОМ в кэш при первом же Read-Config, поэтому
					# WARN печатался бы дважды на каждом запуске, о чём бы ни спросили.
					# Про незаданную переменную громко говорит Invoke-RemotePreflight.
					# То же для [asr] (ASR_URL/ASR_API_KEY) — там говорит Invoke-AsrPreflight.
					$val = Expand-ConfigEnv $val ($curSection -eq 'remote' -or $curSection -eq 'asr')
					$script:_cfgCache[$_k] = (Remove-ConfigQuotes $val)
				}
			}
		}
	}
	$_key = "${Section}::${Key}"
	if ($script:_cfgCache.ContainsKey($_key)) { return $script:_cfgCache[$_key] }
	return $Default
}

# Конвертирует формат config.ini (+value / -value) в формат скрипта (:+:value / :-:value)
function To-Flag {
	param([string]$Val, [string]$Default)
	if (-not $Val) { return $Default }
	$first = $Val[0]
	$rest = $Val.Substring(1)
	switch ($first) {
		'+' { return ":+:$rest" }
		'-' { return ":-:$rest" }
		default { return ":+:$Val" }
	}
}

# --- Загрузка настроек из config.ini ---
$folder_sources      = Read-Config "source"      "folders" "_video_\0"
$folder_destination  = Read-Config "destination"  "folders" "_video_\1"
# Нормализуем '\' -> разделитель платформы (паритет с .sh): на не-Windows pwsh
# обратный слэш из дефолта/конфига остался бы литералом. На Windows это no-op
# ('\'->'\'), чтобы абсолютные backslash-пути совпадали с FileInfo.DirectoryName
# при strip-префиксе в script.ps1 (иначе ломается зеркалирование подпапок).
$_sep                = [string][System.IO.Path]::DirectorySeparatorChar
$folder_sources      = $folder_sources.Replace('\', $_sep)
$folder_destination  = $folder_destination.Replace('\', $_sep)
if (-not [System.IO.Path]::IsPathRooted($folder_sources))     { $folder_sources     = Join-Path $PSScriptRoot $folder_sources }
if (-not [System.IO.Path]::IsPathRooted($folder_destination)) { $folder_destination = Join-Path $PSScriptRoot $folder_destination }

$audio_only          = Read-Config "audio_only"          "options" "no"
$merge_files         = Read-Config "merge_files"         "options" "no"
$create_frame        = Read-Config "create_frame"        "options" "no"
$contact_sheet       = Read-Config "contact_sheet"       "options" "0"
$audio_tracks        = Read-Config "tracks" "audio" "auto"
$frame_interval      = Read-Config "frame_interval"      "options" "1"
$copy_codecs         = Read-Config "copy_codecs"         "options" "no"
$extract_audio_copy  = Read-Config "extract_audio_copy"  "options" "no"
$overwrite_existing  = Read-Config "overwrite_existing"  "options" "no"

$audio_codec             = To-Flag (Read-Config "codec"         "audio" "+aac")       ":+:aac"
$audio_number_channels   = To-Flag (Read-Config "channels"      "audio" "+2")         ":+:2"
$audio_bitrate           = To-Flag (Read-Config "bitrate"       "audio" "+128")       ":+:128"
$audio_sampling_rate     = To-Flag (Read-Config "sampling_rate" "audio" "+48000")     ":+:48000"
$audio_normalize         = To-Flag (Read-Config "normalize"     "audio" "-loudnorm")  ":-:loudnorm"

$video_codec         = To-Flag (Read-Config "codec"            "video" "+libx264")   ":+:libx264"
$video_resolution    = To-Flag (Read-Config "resolution"       "video" "+1280x720")  ":+:1280x720"
$video_bitrate       = To-Flag (Read-Config "bitrate"          "video" "-3000")      ":-:3000"
$video_number_frames = To-Flag (Read-Config "framerate"        "video" "+30")        ":+:30"
$video_rotation      = To-Flag (Read-Config "rotation"         "video" "-2")         ":-:2"
$video_subtitles     = To-Flag (Read-Config "subtitles"        "video" "-burn")      ":-:burn"
$video_quality       = To-Flag (Read-Config "quality"          "video" "-23")        ":-:23"
$keep_aspect_ratio   = To-Flag (Read-Config "keep_aspect_ratio" "video" "+yes")      ":+:yes"
$output_container    = To-Flag (Read-Config "container"        "video" "+mp4")       ":+:mp4"

$multithreads    = To-Flag (Read-Config "threads"        "performance" "+4") ":+:4"
$parallel_files  = To-Flag (Read-Config "parallel_files" "performance" "-2") ":-:2"

$hw_accel   = To-Flag (Read-Config "hw_accel" "gpu" "-intel") ":-:intel"
$gpu_preset = To-Flag (Read-Config "preset"   "gpu" "-p5")     ":-:p5"
$gpu_tune   = To-Flag (Read-Config "tune"     "gpu" "-hq")     ":-:hq"
$gpu_rc     = To-Flag (Read-Config "rc"       "gpu" "-vbr")    ":-:vbr"

$playback_speed = To-Flag (Read-Config "playback_speed" "speed" "-1.0") ":-:1.0"

$start_coding    = To-Flag (Read-Config "start"  "split" "-01-00-00") ":-:01-00-00"
$length_coding   = To-Flag (Read-Config "length" "split" "-00-05-00") ":-:00-05-00"
$split_by_silence  = Read-Config "split_by_silence"  "split" "no"
$silence_duration  = Read-Config "silence_duration"  "split" "2.0"
$silence_threshold = Read-Config "silence_threshold" "split" "-30dB"

# Нормализация адреса живёт в ОДНОМ месте на платформу — Format-RemoteEndpoint
# в remote_client.ps1, вызывается из Invoke-RemotePreflight. Здесь её нет
# намеренно: раньше `${x%/}` в .sh снимал один хвостовой слэш, TrimEnd здесь —
# все, а Trim пробелов был только в GUI, и один config.ini давал разные адреса.
$remote_enabled         = Read-Config "enabled" "remote" "no"
$remote_endpoint        = Read-Config "endpoint" "remote" ""
$remote_api_key         = Read-Config "api_key" "remote" ""
$remote_api_key_command = Read-Config "api_key_command" "remote" ""
$remote_prefer          = Read-Config "prefer" "remote" "auto"
$remote_wait_timeout    = Read-Config "wait_timeout" "remote" "1800"
$remote_stall_timeout   = Read-Config "stall_timeout" "remote" "900"
$remote_on_failure      = Read-Config "on_failure" "remote" "abort"

# Распознавание речи; нормализация адреса и проверка — в asr_client.ps1.
$asr_enabled         = Read-Config "enabled" "asr" "no"
$asr_endpoint        = Read-Config "endpoint" "asr" ""
$asr_api_key         = Read-Config "api_key" "asr" ""
$asr_api_key_command = Read-Config "api_key_command" "asr" ""
$asr_pinned_pubkey   = Read-Config "pinned_pubkey" "asr" ""
$asr_language        = Read-Config "language" "asr" "ru"
$asr_diarize         = Read-Config "diarize" "asr" "yes"
$asr_num_speakers    = Read-Config "num_speakers" "asr" ""
$asr_audio_track     = Read-Config "audio_track" "asr" "1"

$save_old_extension = Read-Config "save_old_extension" "other" "no"
$format_files_in    = Read-Config "format_files_in"    "other" "3gp,avi,flv,mp4,mpg,mpeg,wmv,mov,asf,mkv,m4v,webm,mts,vob,m4b,mp3,wma,ogg,m4a,aac"
$subtitles_style    = Read-Config "subtitles_style"    "other" "FontName=Arial,FontSize=24,PrimaryColour=&HFFFFFF&"
$dry_run            = Read-Config "dry_run"            "other" "no"
$enable_log         = Read-Config "enable_log"         "other" "no"
$log_file           = Read-Config "log_file"           "other" "ffmpeg_convert.log"
# F28. Относительный log_file резолвим от папки скрипта — как source/destination выше.
# Иначе лог уезжал в текущий cwd процесса: запуск из другого каталога (ярлык, планировщик)
# раскидывал ffmpeg_convert.log по случайным местам, хотя контракт обещает
# script-relative пути для всех относительных значений config.ini.
$log_file           = $log_file.Replace('\', $_sep)
if (-not [System.IO.Path]::IsPathRooted($log_file)) { $log_file = Join-Path $PSScriptRoot $log_file }

# --- Диагностика окружения (--doctor) ---
# Тот же отчёт, что у ffconv_doctor в .sh: что найдено, где и что без каждого
# инструмента не работает. Строк curl и sha256 нет: удалённый путь .ps1 ходит в
# службу и считает sha256 средствами .NET (remote_client.ps1), внешние программы
# ему не нужны. Возвращает код: 1 — не хватает обязательного инструмента.
function Invoke-FfconvDoctor {
	Write-Host ""
	Write-Host "═══ Проверка окружения (ffmpeg) ═══"
	Write-Host ""
	Write-Host "Каталог скрипта: $PSScriptRoot"
	$cfgNote = if (Test-Path -LiteralPath $configFile) { '' } else { ' (нет — используются умолчания)' }
	Write-Host "Конфиг:          $configFile$cfgNote"
	Write-Host ""
	Write-Host "  инструмент     статус   путь / версия · что без него не работает"
	Write-Host "  -------------- -------- -------------------------------------------"
	$rc = 0
	$p = $null
	try { $p = (Get-Command $ffmpeg -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source } catch {}
	# Get-Command читает путь как шаблон: из каталога с непарной «[» он бросает,
	# и ffmpeg.exe рядом со скриптом объявлялся отсутствующим. Как в доктор-кнопке GUI.
	if (-not $p -and (Test-Path -LiteralPath $ffmpeg -PathType Leaf)) { $p = $ffmpeg }
	if ($p) {
		$v = ''
		try { $v = "$(& $p -version 2>$null | Select-Object -First 1)" } catch {}
		Write-Host ('  {0,-14} {1,-8} {2}' -f 'ffmpeg', 'есть', $(if ($v) { $v } else { $p }))
	} elseif ($remote_enabled -eq 'yes' -and $asr_enabled -ne 'yes') {
		Write-Host ('  {0,-14} {1,-8} {2}' -f 'ffmpeg', 'НЕТ', 'тонкий клиент: считает служба; локально недоступны проверка результата и длительность')
	} else {
		Write-Host ('  {0,-14} {1,-8} {2}' -f 'ffmpeg', 'НЕТ', 'КОНВЕРТАЦИЯ НЕВОЗМОЖНА — это основной инструмент')
		$rc = 1
	}
	if ($asr_enabled -eq 'yes') {
		$curlPath = if ($env:CURL_BIN) { $env:CURL_BIN } else { 'curl.exe' }
		if ((Test-Path -LiteralPath $curlPath -PathType Leaf) -or (Get-Command $curlPath -CommandType Application -ErrorAction SilentlyContinue)) {
			Write-Host "  curl           есть     $curlPath"
		} else {
			Write-Host "  curl           НЕТ      распознавание речи требует curl"
			$rc = 1
		}
		if (-not $asr_endpoint) {
			Write-Host "  ASR: задайте [asr] endpoint"
			$rc = 1
		}
	}
	Write-Host ""
	Write-Host "Настройки, влияющие на раскладку файлов и на то, где идёт счёт:"
	$srcNote = if (Test-Path -LiteralPath $folder_sources -PathType Container) { '' } else { '   ← каталога НЕТ' }
	Write-Host "  Источник:    $folder_sources$srcNote"
	Write-Host "  Назначение:  $folder_destination"
	if ($folder_destination) {
		. (Join-Path $PSScriptRoot 'state_paths.ps1')
		Get-FFconvStateReport $folder_destination | ForEach-Object { Write-Host $_ }
	}
	Write-Host "  Расширения:  $format_files_in"
	Write-Host "  Лог:         $(if ($enable_log -eq 'yes') { $log_file } else { 'выключен' })"
	$remNote = ''
	if ($remote_enabled -eq 'yes') { $remNote = " → $(if ($remote_endpoint) { $remote_endpoint } else { '<адрес не задан>' })" }
	Write-Host "  Удалённый:   $remote_enabled$remNote"
	if ($remote_enabled -eq 'yes') {
		if (-not $remote_endpoint) { Write-Host "  ВНИМАНИЕ:    адрес службы пуст — задайте [remote] endpoint" }
		elseif ($remote_endpoint -notmatch '/v\d{1,2}$') { Write-Host "  ВНИМАНИЕ:    адрес без версии API (/v1) — вероятен HTTP 404 на /capabilities" }
		if ($remote_api_key_command) { Write-Host "  Ключ:        из команды api_key_command (значение не печатаем)" }
		elseif ($remote_api_key) { Write-Host "  Ключ:        задан (значение не печатаем)" }
		else { Write-Host "  ВНИМАНИЕ:    ключ службы пуст — задайте [remote] api_key или api_key_command" }
	}
	Write-Host ""
	if ($rc -eq 0) { Write-Host "Обязательные инструменты на месте." }
	else { Write-Host "Не хватает обязательных инструментов — см. таблицу выше." }
	return $rc
}

# start coding
# Тестовый хук: при дот-сорсинге с $env:FFCONV_TEST=1 конвейер не запускаем — отдаём
# тестам настоящую Read-Config вместо их собственной копии. Паритет с SH-гардом
# (BASH_SOURCE == $0) и с $env:YTDLP_TEST в yt-dlp GUI. Копия успела разойтись с
# оригиналом, а тест паритета SH↔PS1 и вовсе сравнивал копию с копией.
if ($env:FFCONV_TEST -ne '1') {
	if ($args.Count -gt 0 -and $args[0] -ceq '--asr-restore') {
		if ($args.Count -ne 2) { Write-Host "Использование: --asr-restore FILE.asr.json"; exit 1 }
		try {
			. (Join-Path $PSScriptRoot 'asr_client.ps1')
			Restore-AsrTranscript $args[1]
			exit 0
		} catch { Write-Host "Ошибка ASR: $_"; exit 1 }
	}
	# Флаги — те же, что у run_v22.sh. --remote-selftest — боевая проверка удалённого
	# пути на пробном ролике: иначе первый настоящий контакт со службой происходит на
	# пакете из двухсот файлов, и всё, что расходится на стыке, выясняется там же.
	# Неизвестный аргумент — отказ: опечатка (--remoteselftest) раньше молча
	# запускала полный прогон вместо самопроверки.
	foreach ($_arg in $args) {
		switch -CaseSensitive ($_arg) {
			'--remote-selftest' { $env:FFCONV_REMOTE_SELFTEST = '1' }
			'--doctor' { exit (Invoke-FfconvDoctor) }
			{ $_ -ceq '-h' -or $_ -ceq '--help' } {
				Write-Host "Использование: $(Split-Path -Leaf $PSCommandPath) [--remote-selftest] [--doctor]"
				Write-Host "  --remote-selftest  прогнать удалённый путь целиком на пробном ролике и выйти"
				Write-Host "  --asr-restore FILE.asr.json   восстановить TXT из сохранённых данных"
				Write-Host "  --doctor           отчёт об окружении: что найдено, где и что без него не работает"
				exit 0
			}
			default {
				Write-Host "Неизвестный аргумент: $_arg (см. --help)"
				exit 1
			}
		}
	}
	$scriptPath = Join-Path $PSScriptRoot "FFmpeg_Converter_script.ps1"
	# -LiteralPath: каталог установки с [ ] ? * (video[1] после распаковки архива)
	# иначе трактуется как wildcard — «не найден» при существующем файле.
	if (-not (Test-Path -LiteralPath $scriptPath)) {
		Write-Error "Ошибка: не найден FFmpeg_Converter_script.ps1 рядом с этим файлом."
		# Пауза — как у ранних отказов воркера (Pause-Prompt): запущенное двойным
		# щелчком окно иначе закрывалось, не показав причину. Только при интерактивном
		# stdin: cron/планировщик ждали бы Enter. Pause-Prompt живёт в ненайденном воркере.
		try { if (-not [Console]::IsInputRedirected) { Read-Host "Нажмите [Enter], чтобы выйти..." | Out-Null } } catch {}
		exit 1
	}
	# `exit N` дот-сорснутого воркера завершает только его: управление возвращается
	# сюда с $LASTEXITCODE = N, и без явной передачи процесс под -File отдавал 0 —
	# cron и планировщик не видели ни одного провала. Дот-сорсинг остаётся: воркер
	# читает переменные и функции этого файла в общей области видимости.
	$global:LASTEXITCODE = 0
	. $scriptPath
	exit $LASTEXITCODE
}
