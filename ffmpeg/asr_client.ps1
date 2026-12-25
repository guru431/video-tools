# ============================================================
# Распознавание речи (ASR) — клиент сервера WhisperX (PowerShell)
#
# Подключается из FFmpeg_Converter_script.ps1; в EXE вклеен в ту же строку
# (build_exe.ps1). Только функции, никаких действий при загрузке: модуль
# дот-сорсится в тест без сети. Двойник asr_client.sh: равенство плана частей,
# аргументов curl, исходов и текста сверяет test_27_asr_parity.sh.
#
# curl.exe, а не HttpWebRequest, как в remote_client.ps1: у сервера
# самоподписанный сертификат, проверка TLS заменена закреплением открытого
# ключа. curl делает это флагом --pinnedpubkey (системный curl.exe 8.x на
# Schannel — тоже); в .NET Framework пришлось бы разбирать DER сертификата
# руками в callback'е проверки, который вдобавок вызывается вне runspace.
#
# Спека: docs/superpowers/specs/2026-10-02-ffmpeg-asr-design.md
# ============================================================

$script:AsrLowConfidence = 0.6
$script:AsrApiKeyResolved = $false
$script:AsrBase = ''
$script:AsrLimits = $null
$script:AsrRunDir = ''
$script:AsrStopReason = ''
$script:AsrPreflightError = ''
$script:AsrNotProcessed = 0
$script:AsrClaimed = @{}

function Format-AsrEndpoints {
	param([string]$Value)
	if (-not $Value) { return @() }
	return @($Value.Trim() -split '\s+' | ForEach-Object { $_.TrimEnd('/') } | Where-Object { $_ })
}

function ConvertTo-AsrConfigString {
	param([string]$Value)
	return $Value.Replace('\', '\\').Replace('"', '\"')
}

# -k только вместе с пином: см. asr_tls_args в .sh. -clike: регистр схемы — как в .sh.
function Get-AsrTlsArgs {
	param([string]$Base)
	if ($Base -clike 'https://*' -and $asr_pinned_pubkey) { return @('-k', '--pinnedpubkey', $asr_pinned_pubkey) }
	return @()
}

# Целая часть числа из ответа — по правилам asr_int в .sh: до точки только цифры,
# не больше 15, иначе $null. Прежний [double] бросал исключение на нечисловом
# значении, и выбор адреса обрывался trap-ом воркера.
function ConvertTo-AsrInt {
	param($Value)
	if ($null -eq $Value) { return $null }
	$s = ([string]$Value).Split('.')[0]
	if ($s -notmatch '^[0-9]{1,15}\z') { return $null }
	return [int64]$s
}

# $null — не пределы: нет чисел или предел «целиком» меньше двух секунд (план
# частей делил бы на ноль). Паритет с asr_parse_limits (test_27).
function Get-AsrLimits {
	param([string]$Body)
	try { $j = $Body | ConvertFrom-Json } catch { return $null }
	if ($null -eq $j) { return $null }
	$ms = ConvertTo-AsrInt $j.max_seconds
	$jt = ConvertTo-AsrInt $j.job_timeout_sec
	if ($null -eq $ms -or $null -eq $jt) { return $null }
	$mb = ConvertTo-AsrInt $j.max_bytes
	$l = [pscustomobject]@{
		MaxSeconds  = $ms
		MaxBytes    = if ($null -ne $mb) { $mb } else { [int64]0 }
		JobTimeout  = $jt
		Device      = [string]$j.device
		Languages   = (@($j.languages | Where-Object { $_ }) -join ' ')
		Diarization = if ($null -ne $j.diarization) { ([string]$j.diarization).ToLowerInvariant() } else { '' }
		Ver         = [string]$j.asr_ver
	}
	if ((Get-AsrPlan 0 $l.MaxSeconds $l.JobTimeout $l.Device).Whole -lt 2) { return $null }
	return $l
}

# План частей — спека §6, та же целочисленная формула, что asr_plan_parts.
function Get-AsrPlan {
	param([int64]$Duration, [int64]$MaxSeconds, [int64]$JobTimeout, [string]$Device)
	$lim = if ($Device -eq 'cpu') { [int64][math]::Floor($JobTimeout * 10 / 6) } else { $JobTimeout * 10 }
	$w = [int64][math]::Min($MaxSeconds, $lim)
	if ($Duration -le $w) { return [pscustomobject]@{ Parts = @("0:$Duration"); PartLen = $Duration; Whole = $w } }
	$p = [int64][math]::Floor($w / 2)
	$n = [int64][math]::Ceiling($Duration / $p)
	$l = [int64][math]::Ceiling($Duration / $n)
	$parts = @()
	for ($i = 0; $i -lt $n; $i++) {
		$off = $i * $l
		$len = [int64][math]::Min($l, $Duration - $off)
		if ($len -le 0) { break }
		$parts += "${off}:${len}"
	}
	return [pscustomobject]@{ Parts = $parts; PartLen = $l; Whole = $w }
}

# Порядок — контракт с asr_curl_args (test_27). Часть и ответ — относительными
# именами: curl запускается из каталога прогона (WorkingDirectory). $Bytes —
# размер части: --max-time покрывает и отправку на канале от 1 Мбит/с (см. .sh).
function Get-AsrCurlArgs {
	param([string]$Base, [string]$Part, [string]$Out, [int64]$Bytes = 0)
	$d = if ($asr_diarize) { $asr_diarize } else { 'yes' }
	$diar = if ($d -ceq 'yes') { 'true' } else { 'false' }
	$upload = [int64][math]::Floor(($Bytes + 124999) / 125000)
	$a = @('-sS', '--connect-timeout', '10', '--max-time', [string]($script:AsrLimits.JobTimeout + 300 + $upload))
	$a += @(Get-AsrTlsArgs $Base)
	$a += @('-F', "file=@$Part;type=audio/flac", '--form-string', 'model=whisperx', '--form-string', "language=$asr_language", '--form-string', "diarize=$diar")
	if ($asr_num_speakers) { $a += @('--form-string', "num_speakers=$asr_num_speakers") }
	$a += @('-o', $Out, '-w', '%{http_code}', '--url', "$Base/speech/transcriptions")
	return $a
}

# Пустая длина — до конца файла (последняя часть): см. asr_extract_args в .sh.
function Get-AsrFfArgs {
	param([string]$In, [int64]$Offset, [string]$Length, [int]$Count, [string]$Out)
	$a = @('-nostdin', '-v', 'error', '-y')
	if ($Count -gt 1) {
		$a += @('-ss', [string]$Offset)
		if ($Length) { $a += @('-t', $Length) }
	}
	$track = if ($asr_audio_track) { [int]$asr_audio_track } else { 1 }
	$a += @('-i', $In, '-map', "0:a:$($track - 1)", '-vn', '-ac', '1', '-ar', '16000', '-c:a', 'flac', $Out)
	return $a
}

function Format-AsrTs {
	param([double]$Seconds)
	$s = [int64][math]::Truncate($Seconds)
	return ('{0:D2}:{1:D2}:{2:D2}' -f [int64][math]::Truncate($s / 3600), [int64][math]::Truncate(($s % 3600) / 60), [int64]($s % 60))
}

# Только \r \n \t → пробел и обрезка пробелов: .Trim() без аргументов режет и
# NBSP, и текст разошёлся бы с awk-версией.
function Get-AsrClean {
	param([string]$Text)
	if (-not $Text) { return '' }
	return $Text.Replace("`r", ' ').Replace("`n", ' ').Replace("`t", ' ').Trim(' ')
}

function Test-AsrConfigValues {
	$errors = @()
	if ($asr_audio_track -and $asr_audio_track -cnotmatch '^[1-9][0-9]{0,3}\z') {
		$errors += '[asr] audio_track: укажите номер дорожки от 1 до 9999.'
	}
	$eps = @(Format-AsrEndpoints $asr_endpoint)
	if ($eps.Count -eq 0) { $errors += '[asr] endpoint пуст: задайте адрес сервера распознавания (или ${ASR_URL}).' }
	foreach ($e in $eps) { if ($e -cnotmatch '^https?://.') { $errors += "[asr] endpoint: '$e' — адрес должен начинаться с http:// или https://." } }
	if (-not $asr_language) { $errors += '[asr] language пуст: укажите язык записи (ru, en).' }
	elseif ($asr_language -cnotmatch '\A[A-Za-z0-9_-]{1,32}\z') { $errors += '[asr] language: укажите код языка (ru, en).' }
	$d = if ($asr_diarize) { $asr_diarize } else { 'yes' }
	if ($d -cne 'yes' -and $d -cne 'no') { $errors += "[asr] diarize = '$asr_diarize': ожидается yes или no." }
	# Шаблоном, а не [int64]: на двадцати цифрах каст бросал исключение. Тот же
	# шаблон — в asr_validate_config (.sh) и в проверке полей GUI.
	if ($asr_num_speakers -and $asr_num_speakers -notmatch '^0*([1-9]|[1-4][0-9]|50)\z') {
		$errors += "[asr] num_speakers = '$asr_num_speakers': целое от 1 до 50 или пусто."
	}
	# Переменные тонкой настройки — тем же приёмом: [int]'abc' в Invoke-AsrTranscribePart
	# бросал исключение уже после извлечения звука, а .sh на том же значении молча
	# отключал повторы при 503.
	foreach ($n in 'ASR_RETRIES', 'ASR_RETRY_WAIT') {
		$v = [Environment]::GetEnvironmentVariable($n)
		if ($v -and $v -notmatch '^[0-9]{1,6}\z') {
			$errors += "[asr] переменная окружения $n = '$v': целое от 0 до 999999 или пусто."
		}
	}
	foreach ($m in $errors) { Write-Host "[ОШИБКА] $m" }
	if ($errors.Count -gt 0) { $script:AsrPreflightError = $errors[0]; return $false }
	return $true
}

function Resolve-AsrApiKey {
	if (-not $asr_api_key_command) { return $true }
	if ($script:AsrApiKeyResolved) { return $true }
	$global:LASTEXITCODE = 0
	try {
		$out = & ([scriptblock]::Create($asr_api_key_command)) 2>$null
	} catch {
		Write-Host '[ОШИБКА] [asr] api_key_command завершилась с ошибкой — ключ не получен.'
		$script:AsrPreflightError = '[asr] api_key_command завершилась с ошибкой'
		return $false
	}
	if ($LASTEXITCODE -ne 0) {
		Write-Host "[ОШИБКА] [asr] api_key_command завершилась с кодом $LASTEXITCODE — ключ не получен."
		$script:AsrPreflightError = "[asr] api_key_command завершилась с кодом $LASTEXITCODE"
		return $false
	}
	$val = (@($out) | Where-Object { $_ } | Select-Object -First 1)
	if ($val) { $val = ([string]$val).Trim() }
	if (-not $val) {
		Write-Host '[ОШИБКА] [asr] api_key_command ничего не напечатала — ключ не получен.'
		$script:AsrPreflightError = '[asr] api_key_command ничего не напечатала'
		return $false
	}
	$script:asr_api_key = $val
	$script:AsrApiKeyResolved = $true
	return $true
}

# Именно curl.exe: в Windows PowerShell 5.1 `curl` — алиас Invoke-WebRequest.
function Get-AsrCurlExe {
	if ($env:CURL_BIN) { return $env:CURL_BIN }
	foreach ($n in 'curl.exe', 'curl') {
		$c = Get-Command $n -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
		if ($c) { return $c.Source }
	}
	return ''
}

# Та же склейка, что у запуска ffmpeg в FFmpeg_Converter_script.ps1: обратные
# слэши перед кавычкой и в конце аргумента удваиваются.
function ConvertTo-AsrArgLine {
	param([string[]]$Items)
	return (($Items | ForEach-Object {
		if ($_ -eq '' -or $_ -match '[ \t"\\]') {
			$a = [regex]::Replace($_, '(\\*)"', '$1$1\"')
			$a = [regex]::Replace($a, '(\\+)$', '$1$1')
			'"' + $a + '"'
		} else { $_ }
	}) -join ' ')
}

# Единственная точка выхода в сеть — её подменяют тесты. Ключ уходит конфигом
# на stdin, а не аргументом. Запрос молчит до получаса: каждые 0.5 с проверяется
# отмена ($script:AsrCancelCheck — кнопка «Остановить» GUI), раз в 5 с —
# $script:AsrTick (строка прогресса). finally добивает curl при Ctrl+C в CLI:
# CTRL_C в его скрытую консоль не доставляется. После Kill() — ожидание выхода:
# Kill асинхронен, и живой curl держал бы файлы каталога прогона, который удаляют
# следом. Pid в ответе на отмену — для теста, что процесс действительно мёртв.
function Invoke-AsrCurl {
	param([string]$Dir, [string[]]$CurlArgs)
	$psi = New-Object System.Diagnostics.ProcessStartInfo
	$psi.FileName = Get-AsrCurlExe
	$psi.Arguments = ConvertTo-AsrArgLine (@('-q','--globoff','--proto','=http,https','--config', '-') + $CurlArgs)
	$psi.WorkingDirectory = $Dir
	$psi.UseShellExecute = $false
	$psi.RedirectStandardInput = $true
	$psi.RedirectStandardOutput = $true
	$psi.RedirectStandardError = $true
	$psi.CreateNoWindow = $true
	$p = $null; $done = $false
	# Process.Start открывает stdin кодировкой [Console]::InputEncoding и сразу пишет
	# её преамбулу. При консоли в UTF-8 (chcp 65001, «UTF-8 для всех языков» Windows)
	# это BOM, и curl отвергает конфиг целиком: «option --config: is unknown» (живой
	# прогон 2026-10-02). На время запуска — та же кодовая страница без BOM.
	$savedIn = $null
	try {
		$ie = [Console]::InputEncoding
		if ($ie.CodePage -eq 65001 -and $ie.GetPreamble().Length -gt 0) {
			$savedIn = $ie
			[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
		}
	} catch { $savedIn = $null }
	try {
		try { $p = [System.Diagnostics.Process]::Start($psi) }
		finally { if ($savedIn) { try { [Console]::InputEncoding = $savedIn } catch {} } }
		$p.StandardInput.Write('header = "Authorization: Bearer ' + (ConvertTo-AsrConfigString ([string]$asr_api_key)) + '"' + "`n")
		$p.StandardInput.Close()
		$outTask = $p.StandardOutput.ReadToEndAsync()
		$errTask = $p.StandardError.ReadToEndAsync()
		$t0 = [DateTime]::UtcNow; $tick = 0
		while (-not $p.WaitForExit(500)) {
			if ($script:AsrCancelCheck -and (& $script:AsrCancelCheck)) {
				try { $p.Kill(); [void]$p.WaitForExit(5000) } catch {}
				$done = $true
				return [pscustomobject]@{ Rc = -1; Code = '000'; Err = 'отменено'; Cancelled = $true; Pid = $p.Id }
			}
			$el = [int]([DateTime]::UtcNow - $t0).TotalSeconds
			if ($script:AsrTick -and $el -ge $tick + 5) { $tick = $el; & $script:AsrTick $el }
		}
		$p.WaitForExit()
		$done = $true
		$code = ([string]$outTask.Result).Trim()
		if ($code -notmatch '^[0-9]+$') { $code = '000' }
		$err = [string](([string]$errTask.Result -split "`r?`n" | Where-Object { $_ } | Select-Object -First 1))
		return [pscustomobject]@{ Rc = $p.ExitCode; Code = $code; Err = $err; Cancelled = $false }
	} catch {
		$done = $true
		return [pscustomobject]@{ Rc = -2; Code = '000'; Err = $_.Exception.Message; Cancelled = $false }
	} finally {
		if (-not $done -and $p -and -not $p.HasExited) { try { $p.Kill(); [void]$p.WaitForExit(5000) } catch {} }
	}
}

# Извлечение звука части — процессом, а не `& $ffmpeg`: час записи кодируется во
# FLAC десятки секунд, и «Остановить» GUI всё это время не действовал. Каждые
# 0.5 с — проверка отмены; finally добивает ffmpeg при Ctrl+C в CLI (скрытая
# консоль, как у curl). Err — первая непустая строка stderr: с -v error ffmpeg
# печатает только ошибки, и первая из них — исходная (двойник asr_first_line).
function Invoke-AsrExtract {
	param([string[]]$FfArgs)
	$psi = New-Object System.Diagnostics.ProcessStartInfo
	$psi.FileName = $ffmpeg
	$psi.Arguments = ConvertTo-AsrArgLine $FfArgs
	$psi.UseShellExecute = $false
	$psi.RedirectStandardError = $true
	$psi.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
	$psi.CreateNoWindow = $true
	$p = $null; $done = $false
	try {
		$p = [System.Diagnostics.Process]::Start($psi)
		$errTask = $p.StandardError.ReadToEndAsync()
		while (-not $p.WaitForExit(500)) {
			if ($script:AsrCancelCheck -and (& $script:AsrCancelCheck)) {
				try { $p.Kill(); [void]$p.WaitForExit(5000) } catch {}
				$done = $true
				return [pscustomobject]@{ Rc = -1; Err = ''; Cancelled = $true }
			}
		}
		$p.WaitForExit()
		$done = $true
		$err = [string](([string]$errTask.Result -split "`r?`n" | Where-Object { $_ } | Select-Object -First 1))
		return [pscustomobject]@{ Rc = $p.ExitCode; Err = $err; Cancelled = $false }
	} catch {
		$done = $true
		return [pscustomobject]@{ Rc = -2; Err = $_.Exception.Message; Cancelled = $false }
	} finally {
		if (-not $done -and $p -and -not $p.HasExited) { try { $p.Kill(); [void]$p.WaitForExit(5000) } catch {} }
	}
}

function Select-AsrEndpoint {
	$tried = @()
	$script:AsrBase = ''; $script:AsrStopReason = ''
	foreach ($u in @(Format-AsrEndpoints $asr_endpoint)) {
		$lim = Join-Path $script:AsrRunDir 'limits.json'
		Remove-Item -LiteralPath $lim -Force -ErrorAction SilentlyContinue
		if ($u -clike 'http://*') { Write-Host "[ПРЕДУПРЕЖДЕНИЕ] $u — открытый http: ключ и звук идут по сети незашифрованными." }
		$r = Invoke-AsrCurl $script:AsrRunDir (@('-sS', '--connect-timeout', '5', '--max-time', '15') + @(Get-AsrTlsArgs $u) + @('-o', 'limits.json', '-w', '%{http_code}', '--url', "$u/speech/limits"))
		# «Остановить» GUI — конец выбора, а не «адрес не ответил, пробуем следующий».
		if ($r.Cancelled) {
			$script:AsrStopReason = 'отменено пользователем'
			return $false
		}
		if ($r.Rc -eq 90) {
			$script:AsrStopReason = "сертификат $u не совпал с закреплённым ключом [asr] pinned_pubkey (curl 90) — соединение оборвано"
			return $false
		}
		if ($r.Code -eq '200') {
			$l = $null
			if (Test-Path -LiteralPath $lim) { $l = Get-AsrLimits ([System.IO.File]::ReadAllText($lim, [System.Text.Encoding]::UTF8)) }
			if ($l) { $script:AsrBase = $u; $script:AsrLimits = $l; return $true }
			$tried += "$u → 200, но ответ не похож на /speech/limits"
		} elseif ($r.Code -eq '401' -or $r.Code -eq '403') {
			$script:AsrStopReason = "${u}: ключ не принят (HTTP $($r.Code)) — проверьте [asr] api_key"
			return $false
		} elseif ($r.Rc -ne 0) {
			$hint = if (($r.Rc -eq 35 -or $r.Rc -eq 60) -and -not $asr_pinned_pubkey) { ' — для самоподписанного сертификата задайте [asr] pinned_pubkey' } else { '' }
			$e = if ($r.Err) { " ($($r.Err))" } else { '' }
			$tried += "$u → curl $($r.Rc)$e$hint"
		} else {
			$tried += "$u → HTTP $($r.Code)"
		}
	}
	$script:AsrStopReason = 'сервер распознавания недоступен: ' + ($tried -join '; ')
	return $false
}

# Ответ сервера текстом для ConvertFrom-Json. Экранированный \u0000 снимается до
# разбора: awk-сборка в .sh его пропускает (строки awk — Си-строки), а здесь NUL
# доходил бы до текста, и расшифровки двух платформ разошлись бы. Чётность слэшей
# перед ним — чтобы не тронуть литерал \\u0000 (слэш и «u0000»).
function Read-AsrJsonText {
	param([string]$File)
	$t = [System.IO.File]::ReadAllText($File, [System.Text.Encoding]::UTF8)
	return [regex]::Replace($t, '(?<!\\)((?:\\\\)*)\\u0000', '$1')
}

function Get-AsrDetail {
	param([string]$File)
	if (-not $File -or -not (Test-Path -LiteralPath $File)) { return '' }
	try { $j = Read-AsrJsonText $File | ConvertFrom-Json } catch { return '' }
	if ($j -and $j.detail -is [string]) { return $j.detail }
	return ''
}

# Тексты причин — контракт с asr_classify (test_27).
function Get-AsrOutcome {
	param([int]$Rc, [string]$Code, [string]$Detail, [string]$CurlErr)
	$d = if ($Detail) { ": $Detail" } else { '' }
	if ($Rc -ne 0) {
		if ($Rc -eq 90) { return [pscustomobject]@{ Outcome = 'stop'; Reason = 'сертификат сервера не совпал с закреплённым ключом (curl 90)' } }
		if ($Rc -eq 28) { return [pscustomobject]@{ Outcome = 'stop'; Reason = 'истёк таймаут ожидания ответа (curl 28); задача на сервере может ещё выполняться' } }
		if ($Rc -eq 26) { return [pscustomobject]@{ Outcome = 'file'; Reason = 'curl не смог прочитать извлечённый звук (curl 26)' } }
		$e = if ($CurlErr) { ": $CurlErr" } else { '' }
		return [pscustomobject]@{ Outcome = 'stop'; Reason = "сетевая ошибка (curl $Rc$e)" }
	}
	switch ($Code) {
		'200' { return [pscustomobject]@{ Outcome = 'ok'; Reason = '' } }
		{ $_ -in '400', '413', '422' } { return [pscustomobject]@{ Outcome = 'file'; Reason = "HTTP $Code$d" } }
		{ $_ -in '401', '403' } { return [pscustomobject]@{ Outcome = 'stop'; Reason = "ключ не принят (HTTP $Code)$d" } }
		'503' { return [pscustomobject]@{ Outcome = 'stop'; Reason = "очередь сервера заполнена (HTTP 503) и после повторов$d" } }
		'504' { return [pscustomobject]@{ Outcome = 'stop'; Reason = "сервер не уложился в свой предел (HTTP 504); задача на сервере продолжает выполняться — повторите позже$d" } }
	}
	return [pscustomobject]@{ Outcome = 'stop'; Reason = "HTTP $Code$d" }
}

function Invoke-AsrTranscribePart {
	param([string]$Part, [string]$Resp, [int64]$Bytes = 0)
	$tries = if ($env:ASR_RETRIES) { [int]$env:ASR_RETRIES } else { 5 }
	$wait = if ($env:ASR_RETRY_WAIT) { [int]$env:ASR_RETRY_WAIT } else { 60 }
	$respPath = Join-Path $script:AsrRunDir $Resp
	$try = 1
	while ($true) {
		Remove-Item -LiteralPath $respPath -Force -ErrorAction SilentlyContinue
		$r = Invoke-AsrCurl $script:AsrRunDir @(Get-AsrCurlArgs $script:AsrBase $Part $Resp $Bytes)
		if ($r.Cancelled) { return [pscustomobject]@{ Outcome = 'stop'; Reason = 'отменено пользователем' } }
		if ($r.Rc -eq 0 -and $r.Code -eq '503' -and $try -le $tries) {
			Write-Host "[ПРЕДУПРЕЖДЕНИЕ] Очередь сервера заполнена (HTTP 503) — повтор через $wait с (попытка $try из $tries)."
			for ($s = 0; $s -lt $wait; $s++) {
				if ($script:AsrCancelCheck -and (& $script:AsrCancelCheck)) { return [pscustomobject]@{ Outcome = 'stop'; Reason = 'отменено пользователем' } }
				Start-Sleep -Seconds 1
			}
			$try++
			continue
		}
		break
	}
	$detail = if ($r.Code -ne '200') { Get-AsrDetail $respPath } else { '' }
	$o = Get-AsrOutcome $r.Rc $r.Code $detail $r.Err
	if ($o.Outcome -eq 'ok') {
		$txt = if (Test-Path -LiteralPath $respPath) { [System.IO.File]::ReadAllText($respPath, [System.Text.Encoding]::UTF8) } else { '' }
		$json = $null
		if ($txt -match '^\s*\{') {
			try { $json = ConvertFrom-Json -InputObject $txt -ErrorAction Stop } catch {}
		}
		if ($json -isnot [pscustomobject] -or $json.segments -isnot [Array]) {
			$o = [pscustomobject]@{ Outcome = 'file'; Reason = 'в ответе сервера нет массива segments' }
		}
	}
	return $o
}

function Write-AsrJson {
	param([string]$Out, [object[]]$Parts)
	$utf8 = New-Object System.Text.UTF8Encoding($false)
	if ($Parts.Count -eq 1) { Copy-Item -LiteralPath $Parts[0].File -Destination $Out -Force; return }
	$sb = New-Object System.Text.StringBuilder
	[void]$sb.Append('{"chunks":[')
	for ($i = 0; $i -lt $Parts.Count; $i++) {
		if ($i -gt 0) { [void]$sb.Append(',') }
		[void]$sb.Append('{"offset_seconds":' + $Parts[$i].Offset + ',"response":')
		[void]$sb.Append([System.IO.File]::ReadAllText($Parts[$i].File, $utf8))
		[void]$sb.Append('}')
	}
	[void]$sb.Append("]}`n")
	[System.IO.File]::WriteAllText($Out, $sb.ToString(), $utf8)
}

# Правила шапки и реплик — спека §9.2; обязаны совпадать с awk в asr_client.sh
# байт в байт (общие фикстуры tests/fixtures/asr, test_25/26/27).
function Restore-AsrTranscript {
	param([string]$Path)
	$inputFile = Get-Item -LiteralPath $Path -ErrorAction Stop
	if ($inputFile.PSIsContainer -or $inputFile.Name -notlike '*.asr.json') { throw 'Ожидается файл .asr.json' }
	$name = $inputFile.Name.Substring(0, $inputFile.Name.Length - '.asr.json'.Length)
	$output = Join-Path $inputFile.DirectoryName "$name.txt"
	if (Test-Path -LiteralPath $output) { throw "Файл уже существует: $output" }
	$workPath = Join-Path $inputFile.DirectoryName ('.asr-restore-' + [Guid]::NewGuid().ToString('N'))
	$null = [IO.Directory]::CreateDirectory($workPath)
	try {
		$source = ConvertFrom-Json -InputObject (Read-AsrJsonText $inputFile.FullName) -ErrorAction Stop
		$partLen = 0
		$parts = @()
		if ($source.chunks -is [array] -and $source.chunks.Count -gt 0) {
			foreach ($chunk in $source.chunks) {
				if ($chunk.response.segments -isnot [array] -or [string]$chunk.offset_seconds -cnotmatch '^[0-9]+\z') {
					throw 'Некорректная часть ASR'
				}
				$temp = Join-Path $workPath "$($parts.Count).json"
				[IO.File]::WriteAllText($temp, (ConvertTo-Json -InputObject $chunk.response -Depth 100))
				$parts += [pscustomobject]@{ File = $temp; Offset = [int64]$chunk.offset_seconds }
			}
			if ($parts.Count -gt 1) { $partLen = $parts[1].Offset }
		} elseif ($source.segments -is [array]) {
			$parts = @([pscustomobject]@{ File = $inputFile.FullName; Offset = 0 })
		} else { throw 'Нет массива segments или chunks' }
		$temp = Join-Path $workPath 'result.txt'
		$date = if ($env:FFCONV_ASR_NOW) { $env:FFCONV_ASR_NOW } else { Get-Date -Format 'yyyy-MM-dd HH:mm' }
		$null = Write-AsrTranscript $name $date $partLen $temp $parts
		[IO.File]::Move($temp, $output)
		Write-Host "Восстановлено: $output"
	} finally {
		Remove-Item -LiteralPath $workPath -Recurse -Force -ErrorAction SilentlyContinue
	}
}

function Write-AsrTranscript {
	param([string]$Src, [string]$Date, [int64]$PartLen, [string]$Out, [object[]]$Parts)
	$np = $Parts.Count
	$aud = 0.0; $audOk = $true; $prc = 0.0; $prcOk = $true; $ver = ''
	$bad = New-Object System.Collections.Generic.List[string]
	$diarizationOff = $false
	$warn = New-Object System.Collections.Generic.List[string]
	$reps = New-Object System.Collections.Generic.List[string]
	$spk = New-Object System.Collections.Generic.List[string]
	$low = 0
	$lowList = New-Object System.Collections.Generic.List[string]
	for ($pi = 0; $pi -lt $np; $pi++) {
		$r = Read-AsrJsonText $Parts[$pi].File | ConvertFrom-Json
		$off = [double]$Parts[$pi].Offset
		$tag = if ($np -gt 1) { "ч.$($pi + 1): " } else { '' }
		if ($null -ne $r.audio_seconds) { $aud += [double]$r.audio_seconds } else { $audOk = $false }
		if ($null -ne $r.processing_seconds) { $prc += [double]$r.processing_seconds } else { $prcOk = $false }
		if (-not $ver -and $r.asr_ver) { $ver = [string]$r.asr_ver }
		if ($null -ne $r.stages) {
			foreach ($pp in $r.stages.PSObject.Properties) {
				$st = if ($null -ne $pp.Value -and $null -ne $pp.Value.status) { [string]$pp.Value.status } else { '?' }
				if ($pp.Name -ceq 'diarize' -and $st -ceq 'not_requested') { $diarizationOff = $true }
				elseif ($st -cne 'ok') { $bad.Add("$tag$($pp.Name)=$st") }
			}
		}
		foreach ($w in @($r.warnings)) { if ($null -ne $w) { $warn.Add($tag + (Get-AsrClean ([string]$w))) } }
		$seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
		$cur = ''; $buf = ''; $t0 = 0.0
		foreach ($seg in @($r.segments)) {
			if ($null -eq $seg) { continue }
			$t = Get-AsrClean ([string]$seg.text)
			if (-not $t) { continue }
			$sp = if ($null -ne $seg.speaker -and [string]$seg.speaker -ne '') { [string]$seg.speaker } else { 'SPEAKER_?' }
			if ($sp -cne 'SPEAKER_?') { [void]$seen.Add($sp) }
			$start = if ($null -ne $seg.start) { [double]$seg.start } else { 0.0 }
			$st = $start + $off
			if ($null -ne $seg.confidence -and [double]$seg.confidence -lt $script:AsrLowConfidence) {
				$low++
				if ($lowList.Count -lt 3) { $lowList.Add((Format-AsrTs $st)) }
			}
			# Реплика — не дольше минуты от начала, сегменты без метки не склеиваются
			# (запись без разметки иначе становилась одной строкой на весь час).
			if ($buf -ne '' -and ($sp -cne $cur -or $sp -ceq 'SPEAKER_?' -or ($st - $t0) -ge 60)) { $reps.Add("[$(Format-AsrTs $t0)] ${cur}: $buf"); $buf = '' }
			if ($buf -eq '') { $cur = $sp; $t0 = $st; $buf = $t } else { $buf = "$buf $t" }
		}
		if ($buf -ne '') { $reps.Add("[$(Format-AsrTs $t0)] ${cur}: $buf") }
		$spk.Add([string]$seen.Count)
	}
	$lines = New-Object System.Collections.Generic.List[string]
	$lines.Add("# Расшифровка: $Src")
	$lines.Add("# Дата: $Date")
	$lines.Add('# Модель: ' + $(if ($ver) { $ver } else { '?' }))
	$audS = if ($audOk) { Format-AsrTs $aud } else { '?' }
	$prcS = if ($prcOk) { Format-AsrTs $prc } else { '?' }
	$lines.Add("# Длительность записи: $audS, обработка: $prcS")
	if ($np -eq 1) {
		$lines.Add("# Говорящих: $($spk[0])")
	} else {
		$lines.Add('# Говорящих по частям: ' + ($spk -join ', '))
		$lines.Add("# Частей: $np по ≈$(Format-AsrTs $PartLen) — метки говорящих в разных частях независимы")
	}
	$lowTail = if ($low -gt 0) { '; первые: ' + ($lowList -join ', ') } else { '' }
	# Порог — из той же константы, что и отбор: литерал в шапке разошёлся бы с ним молча.
	# Интерполяция числа в PowerShell культуронезависима — «0.6», как у awk в .sh.
	$lines.Add("# Сомнительных сегментов (confidence < $($script:AsrLowConfidence)): $low$lowTail")
	if ($diarizationOff) { $lines.Add('# Разметка говорящих отключена') }
	if ($bad.Count -gt 0) { $lines.Add('# Этапы с ошибкой: ' + ($bad -join ', ')) }
	foreach ($w in $warn) { $lines.Add("# Предупреждение: $w") }
	$lines.Add('')
	foreach ($x in $reps) { $lines.Add($x) }
	[System.IO.File]::WriteAllText($Out, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
	return [pscustomobject]@{ Speakers = ($spk -join ','); Low = $low; Bad = ($bad -join ', ') }
}

function Remove-AsrRunDir {
	if ($script:AsrRunDir -and (Test-Path -LiteralPath $script:AsrRunDir)) {
		Remove-Item -LiteralPath $script:AsrRunDir -Recurse -Force -ErrorAction SilentlyContinue
	}
	$script:AsrRunDir = ''
}

function Set-AsrPreflightError {
	param([string]$Message)
	Write-Host "[ОШИБКА] $Message"
	$script:AsrPreflightError = $Message
	return $false
}

function Invoke-AsrPreflight {
	$script:AsrPreflightError = ''
	if (-not (Test-AsrConfigValues)) { return $false }
	if (-not $ffmpeg_available) { return (Set-AsrPreflightError "Распознавание речи требует локального ffmpeg: им извлекается звук ($ffmpeg не найден).") }
	if (-not (Get-AsrCurlExe)) { return (Set-AsrPreflightError 'curl не найден — распознавание речи невозможно.') }
	if (-not (Resolve-AsrApiKey)) { return $false }
	if (-not $asr_api_key) { return (Set-AsrPreflightError '[asr] ключ не задан: api_key, api_key_command или ${ASR_API_KEY}.') }
	# Ключ уходит строкой curl-конфига (экранируются только \ и "): перевод строки начал бы новую директиву.
	if ($asr_api_key -match '[\x00-\x1f\x7f]') { return (Set-AsrPreflightError '[asr] ключ содержит управляющие символы (перевод строки, табуляцию) — проверьте api_key или ${ASR_API_KEY}.') }
	$script:AsrRunDir = Join-Path ([System.IO.Path]::GetTempPath()) ('ffconv_asr_' + [guid]::NewGuid().ToString('N'))
	[void][System.IO.Directory]::CreateDirectory($script:AsrRunDir)
	if (-not (Select-AsrEndpoint)) { Remove-AsrRunDir; return (Set-AsrPreflightError $script:AsrStopReason) }
	$langs = $script:AsrLimits.Languages
	if ($langs -and (" $langs " -cnotlike "* $asr_language *")) {
		Remove-AsrRunDir
		return (Set-AsrPreflightError "[asr] language = '$asr_language': сервер его не принимает (доступны: $langs).")
	}
	if ($asr_diarize -ne 'no' -and $script:AsrLimits.Diarization -eq 'false') { Write-Host '[ПРЕДУПРЕЖДЕНИЕ] Сервер сообщает diarization = false: говорящих в расшифровке может не быть.' }
	$script:AsrStopReason = ''
	$l = $script:AsrLimits
	$whole = (Get-AsrPlan 0 $l.MaxSeconds $l.JobTimeout $l.Device).Whole
	$ver = if ($l.Ver) { $l.Ver } else { '?' }
	$dev = if ($l.Device) { $l.Device } else { '?' }
	Log-Msg 'INFO' "Распознавание речи: $($script:AsrBase) ($ver, $dev); целиком — до $whole с, длиннее — равными частями"
	return $true
}

function Clear-AsrFileTemp {
	if (-not $script:AsrRunDir) { return }
	Get-ChildItem -LiteralPath $script:AsrRunDir -File -ErrorAction SilentlyContinue |
		Where-Object { $_.Name -like 'part_*.flac' -or $_.Name -like 'resp_*.json' } |
		ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
}

function Write-AsrFileFail {
	param([string]$Name, [string]$Reason)
	Log-Msg 'FAIL' "${Name}: $Reason"
	$script:anyFail = $true
	$script:countFail++
	Write-GUIProgress -CurrentFile $Name
}

function Invoke-AsrFile {
	param([System.IO.FileInfo]$File)
	$name = $File.Name
	$script:fileNum++
	$stem = if ($save_old_extension -eq 'yes') { $File.Name } else { $File.BaseName }
	$outDir = "$folder_destination$(Get-RelDir $File.DirectoryName)"
	$outTxt = "$outDir$stem.txt"; $outJson = "$outDir$stem.asr.json"
	# Get-CollisionKey конвертера: регистр опускается только там, где его не различает ФС.
	# Ключ занимается и тогда, когда файл ниже пропускается как готовый: иначе второй
	# вход на тот же <stem>.txt «пропустился» бы по чужой расшифровке, а конфликт
	# зависел бы от того, лежит ли .txt с прошлого прогона. Паритет с asr_file (.sh).
	$claim = Get-CollisionKey (Get-CanonPath $outTxt)
	if ($script:AsrClaimed.ContainsKey($claim)) {
		Write-AsrFileFail $name "конфликт выходов — «$stem.txt» уже занят другим входом (включите save_old_extension = yes либо разнесите файлы)"
		return
	}
	$script:AsrClaimed[$claim] = $true
	if ((Test-Path -LiteralPath $outTxt -PathType Container) -or (Test-Path -LiteralPath $outJson -PathType Container)) {
		Write-AsrFileFail $name 'путь результата ASR занят каталогом'
		return
	}
	if ($overwrite_existing -ne 'yes' -and (Test-Path -LiteralPath $outTxt -PathType Leaf) -and (Test-Path -LiteralPath $outJson -PathType Leaf)) {
		Log-Msg 'SKIP' "${name}: расшифровка уже есть ($stem.txt)"
		$script:countSkip++
		Write-GUIProgress -CurrentFile $name
		return
	}
	if ($overwrite_existing -ne 'yes' -and ((Test-Path -LiteralPath $outTxt) -or (Test-Path -LiteralPath $outJson))) {
		Write-AsrFileFail $name "Неполная пара ASR. Существующий файл сохранён. Для восстановления TXT из JSON используйте --asr-restore."
		return
	}
	$info = ((Invoke-FFmpegProcess @('-nostdin','-i',$File.FullName) | ForEach-Object { "$_" }) -join "`n")
	$track = if ($asr_audio_track) { [int]$asr_audio_track } else { 1 }
	if ([regex]::Matches($info, '(?m)^ {0,4}Stream #\d+:\d+\S*: Audio:').Count -lt $track) {
		Write-AsrFileFail $name "нет звуковой дорожки №$track"
		return
	}
	$m = [regex]::Match($info, '(?m)^ {0,2}Duration:\s+(\d+):(\d+):(\d+)')
	if (-not $m.Success) { Write-AsrFileFail $name 'длительность не читается'; return }
	$dur = [int64]$m.Groups[1].Value * 3600 + [int64]$m.Groups[2].Value * 60 + [int64]$m.Groups[3].Value + 1
	$lim = $script:AsrLimits
	$plan = Get-AsrPlan $dur $lim.MaxSeconds $lim.JobTimeout $lim.Device
	$n = $plan.Parts.Count
	if ($dry_run -eq 'yes') {
		Write-Host "[DRY-RUN] ${name}: частей $n (по ≈$(Format-AsrTs $plan.PartLen)) → $outTxt"
		Write-GUIProgress -Command "ASR: $($File.FullName), дорожка $track, частей $n -> $outTxt, $outJson"
		for ($i = 0; $i -lt $n; $i++) {
			$off, $len = $plan.Parts[$i].Split(':')
			$part = 'part_{0:D3}.flac' -f $i; $resp = 'resp_{0:D3}.json' -f $i
			$tlen = if ($i -eq $n - 1) { '' } else { $len }
			Write-Host "[DRY-RUN] $ffmpeg $((Get-AsrFfArgs $File.FullName $off $tlen $n $part) -join ' ')"
			# Части ещё нет — размер оценён сверху, как в .sh: 32000 байт/с.
			Write-Host "[DRY-RUN] curl $((Get-AsrCurlArgs $script:AsrBase $part $resp ([int64]$len * 32000)) -join ' ')"
		}
		return
	}
	New-DirLiteral $outDir
	$started = Get-Date
	$pairs = @()
	for ($i = 0; $i -lt $n; $i++) {
		$off, $len = $plan.Parts[$i].Split(':')
		$part = 'part_{0:D3}.flac' -f $i; $resp = 'resp_{0:D3}.json' -f $i
		$partPath = Join-Path $script:AsrRunDir $part
		$tlen = if ($i -eq $n - 1) { '' } else { $len }
		# Отмена проверяется и перед каждой частью, и во время извлечения: иначе
		# «Остановить» ждало конца извлечения и запроса следующей части.
		$x = $null
		if (-not ($script:AsrCancelCheck -and (& $script:AsrCancelCheck))) { $x = Invoke-AsrExtract @(Get-AsrFfArgs $File.FullName $off $tlen $n $partPath) }
		if ($null -eq $x -or $x.Cancelled) {
			Clear-AsrFileTemp; $script:AsrStopReason = 'отменено пользователем'; Write-AsrFileFail $name 'отменено пользователем'; return
		}
		if ($x.Rc -ne 0 -or -not (Test-Path -LiteralPath $partPath) -or (Get-FileSize $partPath) -le 0) {
			$why = if ($x.Err) { ": $($x.Err)" } else { '' }
			Clear-AsrFileTemp; Write-AsrFileFail $name "не удалось извлечь звук (часть $($i + 1)/$n)$why"; return
		}
		$psz = Get-FileSize $partPath
		if ($lim.MaxBytes -gt 0 -and $psz -gt $lim.MaxBytes) {
			Clear-AsrFileTemp; Write-AsrFileFail $name "часть $($i + 1)/$n больше предела сервера ($($lim.MaxBytes) байт)"; return
		}
		Log-Msg 'INFO' "${name}: распознавание, часть $($i + 1)/$n ($(Format-AsrTs $len) записи) — ждём ответ сервера"
		$script:AsrTickFile = $name
		$script:AsrTickPercent = [int]($i * 100 / $n)
		$script:AsrTickPhase = "распознавание, часть $($i + 1)/$n"
		Write-GUIProgress -FilePercent $script:AsrTickPercent -CurrentFile $name -Phase $script:AsrTickPhase
		$t0 = Get-Date
		$o = Invoke-AsrTranscribePart $part $resp $psz
		if ($o.Outcome -ne 'ok') {
			Clear-AsrFileTemp
			if ($o.Outcome -eq 'stop') { $script:AsrStopReason = $o.Reason }
			Write-AsrFileFail $name $o.Reason
			return
		}
		Log-Msg 'INFO' "${name}: часть $($i + 1)/$n распознана за $(Format-AsrTs ((Get-Date) - $t0).TotalSeconds)"
		Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
		$pairs += [pscustomobject]@{ File = (Join-Path $script:AsrRunDir $resp); Offset = [int64]$off }
	}
	$tmpJson = Get-PartialPath $outJson; $tmpTxt = Get-PartialPath $outTxt
	$date = if ($env:FFCONV_ASR_NOW) { $env:FFCONV_ASR_NOW } else { Get-Date -Format 'yyyy-MM-dd HH:mm' }
	# Временные имена убирает finally — в том числе при Ctrl+C посреди публикации:
	# остановка конвейера выполняет finally, а .ffconv-partial-* иначе оставались в
	# назначении. После удачных Move-Item удалять уже нечего.
	try {
		try {
			Write-AsrJson $tmpJson $pairs
			$sum = Write-AsrTranscript $name $date $plan.PartLen $tmpTxt $pairs
		} catch {
			Clear-AsrFileTemp
			Write-AsrFileFail $name "не удалось собрать расшифровку из ответа сервера: $($_.Exception.Message)"
			return
		}
		$jsonBackup = "$tmpJson.bak"
		$jsonPublished = $false
		try {
			if ($overwrite_existing -eq 'yes' -and [IO.File]::Exists($outJson)) { [IO.File]::Replace($tmpJson, $outJson, $jsonBackup) }
			else { [IO.File]::Move($tmpJson, $outJson) }
			$jsonPublished = $true
			if ($overwrite_existing -eq 'yes' -and [IO.File]::Exists($outTxt)) { [IO.File]::Replace($tmpTxt, $outTxt, "$tmpTxt.bak") }
			else { [IO.File]::Move($tmpTxt, $outTxt) }
			Remove-Item -LiteralPath $jsonBackup, "$tmpTxt.bak" -Force -ErrorAction SilentlyContinue
		} catch {
			if ($jsonPublished) {
				try {
					if ([IO.File]::Exists($jsonBackup)) { [IO.File]::Replace($jsonBackup, $outJson, "$tmpJson.failed") }
					else { [IO.File]::Delete($outJson) }
				} catch { Log-Msg 'FAIL' "Резервная копия JSON: $jsonBackup" }
			}
			Clear-AsrFileTemp
			Write-AsrFileFail $name 'не удалось опубликовать результат (rename)'
			return
		}
	} finally {
		Remove-Item -LiteralPath $tmpJson, $tmpTxt, "$tmpJson.failed" -Force -ErrorAction SilentlyContinue
	}
	Clear-AsrFileTemp
	$el = (Get-Date) - $started
	$extra = if ($sum.Bad) { ", этапы с ошибкой: $($sum.Bad)" } else { '' }
	Log-Msg 'OK' ("{0} -> {1}.txt (говорящих: {2}, сомнительных сегментов: {3}{4}) ({5}m {6}s)" -f $name, $stem, $sum.Speakers, $sum.Low, $extra, [int][math]::Floor($el.TotalMinutes), $el.Seconds)
	$script:countOk++
	if ($guiProgressFile) { Add-GUIResult $outTxt; Add-GUIResult $outJson }
	Write-GUIProgress -FilePercent 100 -CurrentFile $name
}

function Invoke-AsrRun {
	param([object[]]$Files)
	# New-CollisionMap конвертера: у обычной @{} ключи сравниваются без учёта регистра.
	$script:AsrClaimed = New-CollisionMap
	$script:AsrStopReason = ''
	$script:AsrNotProcessed = 0
	try {
		foreach ($f in (Get-InputPathOrder $Files)) {
			if (-not $script:AsrStopReason -and $script:AsrCancelCheck -and (& $script:AsrCancelCheck)) { $script:AsrStopReason = 'отменено пользователем' }
			if ($script:AsrStopReason) { $script:AsrNotProcessed++; continue }
			Invoke-AsrFile $f
		}
	} finally {
		Remove-AsrRunDir
	}
}
