# -*- coding: utf-8 -*-
# ============================================================================
# download-gui.ps1 — GUI загрузчик YouTube видео (Windows, PowerShell)
# Включает: cookies, прокси, AI-перевод, прогресс-бар, RichTextBox,
#           очередь URL, автоопределение платформы, версия yt-dlp
# ============================================================================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$scriptDir = if ($MyInvocation.MyCommand.Path) {
    Split-Path -Parent $MyInvocation.MyCommand.Path
} else {
    Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName)
}
# $env:YTDLP_CONFIG — override пути config.ini (используют тесты); иначе рядом со скриптом.
$configFile = if ($env:YTDLP_CONFIG) { $env:YTDLP_CONFIG } else { Join-Path $scriptDir "config.ini" }

# F12b. У New-Item НЕТ -LiteralPath ни в одной версии PowerShell (у Test-Path есть, и
# при правке F12 его дописали обеим командам разом) — вызов падает биндером параметров:
# «Не удается найти параметр, соответствующий имени параметра "LiteralPath"». Ветка
# создания срабатывает только когда каталога ещё нет, поэтому на машинах с уже созданной
# папкой загрузок баг спал. Каталоги по пользовательским путям создаём через .NET, как в
# ffmpeg-части (New-DirLiteral): GetUnresolvedProviderPathFromPSPath разворачивает
# относительный путь по ТЕКУЩЕМУ $PWD провайдера и не трактует [ ] ? * как маску.
function New-DirLiteral {
    param([string]$Path)
    [System.IO.Directory]::CreateDirectory(
        $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)) | Out-Null
}

# mp4 упаковывает ровно 3 символа языка (ISO 639-2); двухбуквенный код теряется,
# а per-stream title в mp4 не пишется — имя дорожки плееры берут из handler_name.
$script:Iso6392 = @{ ru='rus'; en='eng'; kk='kaz'; de='deu'; fr='fra'; es='spa';
    it='ita'; pt='por'; pl='pol'; uk='ukr'; tr='tur'; ja='jpn'; ko='kor';
    zh='zho'; ar='ara'; be='bel'; uz='uzb'; az='aze' }
function ConvertTo-Iso6392 {
    param([string]$Code)
    if ($Code -and $script:Iso6392.ContainsKey($Code)) { return $script:Iso6392[$Code] }
    return $Code
}

# Манифест yt-dlp — UTF-8 без BOM. Get-Content без -Encoding в PS 5.1 читает его как ANSI:
# кириллический путь превращается в mojibake и Test-Path даёт False. См. knowledge-base.
function Add-ArchiveEntries([string]$Path, [string[]]$Entries) {
    $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ([IO.File]::Exists($Path)) {
        foreach ($entry in [IO.File]::ReadLines($Path)) { $null = $known.Add($entry) }
    }
    $delta = @($Entries | Where-Object { $_ -and $known.Add($_) })
    if ($delta.Count) {
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
        [IO.File]::AppendAllLines($Path, [string[]]$delta, [Text.UTF8Encoding]::new($false))
    }
}

function Get-ManifestLines {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return @() }
    try { return @([System.IO.File]::ReadAllLines($Path, [System.Text.UTF8Encoding]::new($false))) }
    catch { return @() }
}

# Медиафайлы из манифеста: только существующие, без sidecar-субтитров.
function Get-ManifestMedia {
    param([string]$Path)
    return @(Get-ManifestLines $Path |
        Where-Object { $_ -and ([System.IO.Path]::GetExtension($_) -in @('.mp4','.mkv','.webm')) } |
        Select-Object -Unique |
        Where-Object { Test-Path -LiteralPath $_ })
}

# Кавычки вокруг значения — обычный результат «Копировать как путь» в проводнике
# Windows. Три остальных ридера проекта их снимают (ffmpeg GUI — Remove-ConfigQuotes,
# CMD — :strip_quotes, SH — read_config), а этот не снимал: `base_dir = "C:\video"`
# давал каталог с литеральными кавычками в имени, а cookie-файл по такому пути не
# находился вовсе (Test-Path = False).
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

# Предупреждения старта копим и показываем один раз при открытии окна: Write-Host
# в EXE (-noConsole) превращается в MessageBox на каждый вызов. Заводится ДО
# разбора config.ini: подстановка ${ENV_VAR} ниже тоже пишет сюда.
$script:startupWarnings = @()

# Подстановка ${ENV_VAR} — тот же алгоритм, что у read_config в .sh: первое
# вхождение за итерацию, имя обязано быть идентификатором [A-Za-z_][A-Za-z0-9_]*,
# иначе предупреждение и значение остаётся как есть; не более 32 подстановок
# (самоссылка SELF='${SELF}' не зациклит разбор). Прежний шаблон на \w+ молча
# оставлял ${MY-VAR} литералом, а о незаданной переменной сообщал через
# Write-Host — то есть отдельным MessageBox на каждое вхождение.
function Expand-ConfigEnv {
    param([string]$Value)
    for ($i = 0; $i -lt 32; $i++) {
        $m = [regex]::Match($Value, '\$\{([^}]*)\}')
        if (-not $m.Success) { break }
        $vn = $m.Groups[1].Value
        if (-not [regex]::IsMatch($vn, '^[A-Za-z_][A-Za-z0-9_]*$')) {
            $script:startupWarnings += "config.ini: '`${$vn}' — недопустимое имя переменной окружения, оставлено как есть."
            break
        }
        $ev = [Environment]::GetEnvironmentVariable($vn)
        if ([string]::IsNullOrEmpty($ev)) {
            $script:startupWarnings += "config.ini: переменная окружения $vn не задана — подставлена пустая строка."
            $ev = ''
        }
        $count = [regex]::Matches($Value,[regex]::Escape($m.Value)).Count
        if ($Value.Length + [long]$count * ($ev.Length - $m.Length) -gt 1000000) {
            $script:startupWarnings += 'WARN: подстановка переменных превысила допустимую длину'
            return ''
        }
        $Value = $Value.Replace($m.Value, $ev)
    }
    if ($i -eq 32 -and $Value -match '\$\{[^}]*\}') { $script:startupWarnings += 'Превышен лимит 32 подстановок переменных окружения.' }
    return $Value
}

# ── Чтение config.ini (один раз в хеш-таблицу) ──────────────────────────
$script:_configCache = @{}
if (Test-Path -LiteralPath $configFile) {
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
            if ($script:_configCache.ContainsKey($_k)) { continue }
            $val = $Matches[2]
            if ($val -match '^("[^"]*"|''[^'']*'')(?: #.*)?$') {
                $val = $Matches[1]
            } elseif ($val -notmatch '^["'']') {
                $val = ($val -replace ' #.*', '').TrimEnd()
            }
            $val = Expand-ConfigEnv $val
            $script:_configCache[$_k] = Remove-ConfigQuotes $val
        }
    }
}
function Read-Config {
    param([string]$Key, [string]$Section, [string]$Default = "")
    $k = "${Section}::${Key}"
    if ($script:_configCache.ContainsKey($k)) { return $script:_configCache[$k] }
    return $Default
}

# Неизвестное значение в config.ini не должно молча превращаться в умолчание.
function Read-ConfigEnum {
    param([string]$Key, [string]$Section, [string]$Default, [string[]]$Allowed)
    $v = Read-Config $Key $Section $Default
    if ($Allowed -contains $v) { return $v }
    $script:startupWarnings += "[$Section] $Key = «$v» — допустимо: $($Allowed -join ', '). Использую $Default."
    return $Default
}

function Read-ConfigBool {
    param([string]$Key, [string]$Section, [string]$Default)
    $v = (Read-Config $Key $Section $Default).Trim().ToLower()
    if ($v -in @("true", "yes", "on", "1", "+")) { return "true" }
    if ($v -in @("false", "no", "off", "0", "-")) { return "false" }
    $script:startupWarnings += "[$Section] $Key = «$v» — ожидается true/false. Использую $Default."
    return $Default
}

# Пункт списка формы по значению config.ini, без учёта регистра. Значение, которого
# в списке нет, добавляется пунктом: откат на зашитый индекс молча менял смысл
# (схема socks:// → https, браузер opera → chrome), а .sh отдаёт такие значения
# yt-dlp дословно. Пустое значение — первый пункт.
function Select-ComboValue {
    param($Combo, [string]$Value)
    if (-not $Value) { $Combo.SelectedIndex = 0; return }
    for ($i = 0; $i -lt $Combo.Items.Count; $i++) {
        if ([string]$Combo.Items[$i] -eq $Value) { $Combo.SelectedIndex = $i; return }
    }
    $Combo.SelectedIndex = $Combo.Items.Add($Value)
}

# ── Загрузка настроек ─────────────────────────────────────────────────────
# $script:startupWarnings заведён выше, до разбора config.ini.
$cfg_proxy_raw = Read-Config "url" "proxy" ""
$cfg_proxyType = "https"
$cfg_proxyHost = ""
$cfg_proxyPort = ""
$cfg_proxyUser = ""
$cfg_proxyPass = ""
# socks5h/socks4a — обычные схемы (Tor, ssh -D с удалённым DNS), yt-dlp их понимает,
# а .sh передаёт дословно. Без них GUI молча выставлял «нет прокси»: загрузка шла
# напрямую, то есть мимо задуманного маршрута и с утечкой реального IP.
# Кредиты отделяются от хоста по ПОСЛЕДНЕМУ '@' (жадный пароль): в host:port собаки
# не бывает, а в пароле, записанном в config.ini без процент-кодирования, — бывает.
# Прежний ([^@]+) резал пароль на первой собаке, и хвост пароля уезжал в поле хоста.
# Логин и пароль делятся по ПЕРВОМУ ':' — двоеточие в пароле допустимо, в логине нет.
function Split-ProxyUrl {
    param([string]$Raw)
    if ($Raw -notmatch '^(https?|socks5h|socks4a|socks[45]?)://(?:([^:]+):(.+)@)?(\[[^\]]+\]|[^@:/\s?#]+)(?::(\d+))?/?$') {
        return $null
    }
    # Логин/пароль в URL закодированы процентами (p%40ss), а поля GUI держат их как
    # есть: Join-ProxyUrl кодирует обратно, без раскодирования здесь вышло бы p%2540ss.
    return @{
        Type = $Matches[1]
        User = if ($Matches[2]) { [System.Uri]::UnescapeDataString($Matches[2]) } else { "" }
        Pass = if ($Matches[3]) { [System.Uri]::UnescapeDataString($Matches[3]) } else { "" }
        Host = $Matches[4]
        Port = if ($Matches[5]) { $Matches[5] } else { "" }
    }
}
$_proxyParts = Split-ProxyUrl $cfg_proxy_raw
if ($_proxyParts) {
    $cfg_proxyType = $_proxyParts.Type
    $cfg_proxyUser = $_proxyParts.User
    $cfg_proxyPass = $_proxyParts.Pass
    $cfg_proxyHost = $_proxyParts.Host
    $cfg_proxyPort = $_proxyParts.Port
} elseif (-not [string]::IsNullOrWhiteSpace($cfg_proxy_raw)) {
    # Прокси задан, но не разобран — молчать нельзя: «нет прокси» означает загрузку
    # напрямую, мимо задуманного маршрута. Собирается в очередь и показывается при
    # старте GUI (Write-Host здесь ушёл бы в MessageBox под -noConsole).
    $script:startupWarnings += "Прокси не распознан (ожидается [схема]://[user:pass@]host[:port], схема http/https/socks4/socks4a/socks5/socks5h). Прокси ВЫКЛЮЧЕН — загрузка пойдёт напрямую."
}
# URL прокси из полей GUI. Логин и пароль кодируются (EscapeDataString): '@', '/',
# ':' или '%' в пароле иначе ломали разбор адреса — yt-dlp брал хвост пароля за хост.
# Кредиты подставляются только парой, как и раньше.
function Join-ProxyUrl {
    param([string]$Type, [string]$ProxyHost, [string]$Port, [string]$User, [string]$Pass)
    $url = if (-not [string]::IsNullOrWhiteSpace($User) -and -not [string]::IsNullOrWhiteSpace($Pass)) {
        $u = [System.Uri]::EscapeDataString($User)
        $p = [System.Uri]::EscapeDataString($Pass)
        "${Type}://${u}:${p}@${ProxyHost}"
    } else {
        "${Type}://${ProxyHost}"
    }
    if (-not [string]::IsNullOrWhiteSpace($Port)) { $url += ":${Port}" }
    return $url
}
# ── Сеть: профиль устойчивости + необязательный потолок скорости ──────────
# Значения раньше были зашиты литералами в строке сборки $command: подстроить их
# под медленный/нестабильный канал было нельзя. Дефолт normal воспроизводит
# прежний набор флагов ДОСЛОВНО, поэтому поведение по умолчанию не меняется.
# Паритет с build_net_args в .sh — таблица профилей обязана совпадать.
$cfg_speedProfile = Read-Config "speed_profile" "network" "normal"
$cfg_limitRate    = Read-Config "limit_rate"    "network" ""
# Профиль проверяем ОДИН раз при старте, а не в Build-NetArgs: та зовётся на каждый
# URL, и в EXE (-noConsole) Write-Host = MessageBox — опечатка в config.ini давала
# модальное окно на каждую ссылку в очереди.
if ($cfg_speedProfile -notin @("careful", "fast", "normal")) {
    $script:startupWarnings += "Неизвестный speed_profile «$cfg_speedProfile» — используется normal."
    $cfg_speedProfile = "normal"
}

function Build-NetArgs {
    switch ($cfg_speedProfile) {
        "careful" { $frags = 1; $retries = 20; $sock = 60; $sleepS = 5 }
        "fast"    { $frags = 8; $retries = 5;  $sock = 15; $sleepS = 0 }
        "normal"  { $frags = 4; $retries = 10; $sock = 30; $sleepS = 0 }
        default   { $frags = 4; $retries = 10; $sock = 30; $sleepS = 0 }
    }
    $a = @("--retries", "$retries", "--fragment-retries", "$retries",
           "--file-access-retries", "5", "--socket-timeout", "$sock",
           "--concurrent-fragments", "$frags")
    if ($sleepS -gt 0) { $a += @("--retry-sleep", "$sleepS") }
    if (-not [string]::IsNullOrWhiteSpace($cfg_limitRate)) { $a += @("--limit-rate", $cfg_limitRate) }
    return $a
}

function Expand-HomePath([string]$Path) {
    if ($Path -notmatch '^~([\\/]|$)') { return $Path }
    $root = if ($env:HOME -match '^(?:[A-Za-z]:[\\/]|[\\/]{2})') { $env:HOME } else { $HOME }
    if ($Path.Length -eq 1) { return $root }
    return Join-Path $root $Path.Substring(2)
}

$cfg_quality      = Read-Config "default_quality" "download" "720"
$cfg_baseDir      = Read-Config "base_dir"        "output"   "_video_"
$cfg_template     = Read-Config "template"         "output"   '%(uploader)s/%(upload_date)s - %(title).100U [%(file_identity)s].%(ext)s'
$cfg_plTemplate   = Read-Config "playlist_template" "output"  '%(uploader)s/%(playlist)s/%(playlist_index)03d - %(title).100U [%(file_identity)s].%(ext)s'
$cfg_cookieMethod  = Read-ConfigEnum "method"      "cookies"  "none" @("none", "browser", "file")
$cfg_cookieBrowser = Read-Config "browser"         "cookies"  "chrome"
$cfg_cookieFile    = Read-Config "file"            "cookies"  "youtube_cookies.txt"
$cfg_transEnabled  = Read-ConfigBool "enabled"     "translation" "false"
$cfg_transLang     = Read-ConfigEnum "target_lang" "translation" "ru" @("ru", "en", "kk")
$cfg_transVoice    = Read-ConfigEnum "voice_style" "translation" "live" @("live", "tts")
$cfg_transMode     = Read-ConfigEnum "mode"        "translation" "mix" @("dual_track", "mix", "replace")
# Паритет с .sh: архив загрузок и громкости/язык для AI-перевода — из config.
$cfg_continueOnErr = Read-ConfigBool "continue_on_error" "download" "true"
$cfg_useArchive    = Read-ConfigBool "use_archive"       "download" "true"
$cfg_playlistMode  = Read-ConfigEnum "playlist" "download" "auto" @("auto", "single", "full")
$cfg_archiveFile   = Read-Config "archive_file"       "download"    "download_archive.txt"
$cfg_baseDir = Expand-HomePath $cfg_baseDir
$cfg_cookieFile = Expand-HomePath $cfg_cookieFile
$cfg_archiveFile = Expand-HomePath $cfg_archiveFile
$cfg_transOrigVol  = Read-Config "original_volume"    "translation" "0.3"
$cfg_transTransVol = Read-Config "translation_volume" "translation" "1.0"
foreach ($key in 'transOrigVol','transTransVol') {
    $value = Get-Variable -Name "cfg_$key" -ValueOnly
    $number = [decimal]0
    if ($value -notmatch '^[0-9]+(?:\.[0-9]+)?$' -or
        ![decimal]::TryParse($value,[Globalization.NumberStyles]::AllowDecimalPoint,[Globalization.CultureInfo]::InvariantCulture,[ref]$number)) {
        $default = if ($key -eq 'transOrigVol') { '0.3' } else { '1.0' }
        $script:startupWarnings += "[translation] Неверная громкость $key. Использую $default."
        Set-Variable -Name "cfg_$key" -Value $default
    }
}
$cfg_transOrigLang = Read-Config "original_lang"      "translation" "en"
# Потолок времени на один вызов vot-cli-live; 0 = без ограничения. Паритет с .sh.
$cfg_keepOriginal  = Read-ConfigBool "keep_original" "translation" "false"
$cfg_transTimeout  = Read-Config "timeout_sec"        "translation" "900"
if ($cfg_transTimeout -notmatch '^[0-9]+$') {
    $script:startupWarnings += "[translation] timeout_sec = «$cfg_transTimeout» — ожидается целое число секунд. Использую 900."
    $cfg_transTimeout = "900"
}
# Trim: парсим "+/-VALUE" в (enabled, value)
function Parse-TrimFlag {
    param([string]$Raw, [string]$DefaultVal)
    if ($Raw -match '^\+(.*)$') { return @{ enabled = $true;  value = $Matches[1] } }
    if ($Raw -match '^-(.*)$')  { return @{ enabled = $false; value = $Matches[1] } }
    $val = if ($Raw) { $Raw } else { $DefaultVal }
    return @{ enabled = $false; value = $val }
}
# Метка фрагмента: ЧЧ:ММ:СС, М:СС или секунды, у последней группы — необязательная
# дробная часть. Только ГРАММАТИКА формы, одна на три платформы (validate_time в .sh,
# findstr-шаблоны в .cmd): прежний набор символов [0-9:.]+ пропускал «1.2.3», «:::»,
# «00:00:00:00». Диапазоны (1:99:99) не проверяются — строгий разбор отложен.
function Test-TrimTime {
    param([string]$Value)
    return $Value -cmatch '^[0-9]+(:[0-9]+){0,2}(\.[0-9]+)?\z'
}
$cfg_trim_start = Parse-TrimFlag (Read-Config "start" "trim" "-00:00:00") "00:00:00"
$cfg_trim_end   = Parse-TrimFlag (Read-Config "end"   "trim" "-00:01:00") "00:01:00"
$cfg_forceKf    = Read-ConfigBool "force_keyframes" "trim" "false"
# Аудио-формат / SponsorBlock / субтитры-с-видео — по умолчанию текущее поведение.
$cfg_audioFormat   = Read-ConfigEnum "audio_format"        "download"  "best" @("best", "mp3", "m4a", "opus", "flac", "wav")
$cfg_sponsorblock  = Read-ConfigEnum "sponsorblock"        "download"  "off" @("off", "mark", "remove")
$cfg_subsWithVideo = Read-ConfigEnum "download_with_video" "subtitles" "off" @("off", "sidecar", "embed")
$cfg_subLang       = Read-Config "lang"                "subtitles" "ru"
# F31. Формат субтитров читаем из конфига (паритет с SH). Раньше был захардкожен vtt,
# то есть ключ [subtitles] format в GUI не работал вовсе.
$cfg_subFormat     = Read-ConfigEnum "format"          "subtitles" "vtt" @("vtt", "srt", "ass", "best")

$qualityMap = @{ "audio" = 0; "720" = 3; "360" = 1; "480" = 2; "1080" = 4; "1440" = 5; "2160" = 6 }
$defaultQualityIdx = if ($qualityMap.ContainsKey($cfg_quality)) { $qualityMap[$cfg_quality] } else {
    $script:startupWarnings += "[download] default_quality = «$cfg_quality» — допустимо: audio, 360, 480, 720, 1080, 1440, 2160. Использую 720."
    3
}

# F12/-LiteralPath: каталог установки может содержать [ ] ? * (типично для
# распакованных архивов — video[1]). Без -LiteralPath Test-Path трактует их как
# wildcard, портативный .exe рядом со скриптом «не находится» и молча
# подменяется голым именем из PATH.
function Resolve-LocalTool([string]$Name) {
    $localPath = Join-Path $scriptDir "$Name.exe"
    if ([IO.File]::Exists($localPath)) { return $localPath }
    $tool = Get-Command "$Name.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($tool) { return $tool.Source }
    return $Name
}

function Get-StorageReport([string]$Folder) {
    if (!$Folder) { $Folder = $scriptDir }
    if (![IO.Path]::IsPathRooted($Folder)) { $Folder = Join-Path $scriptDir $Folder }
    foreach ($place in @(@('TEMP',[IO.Path]::GetTempPath()), @('Назначение',$Folder))) {
        try {
            $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($place[1]))
            $mb = [Math]::Floor($drive.AvailableFreeSpace / 1MB)
            $note = if ($mb -lt 256) { ' — мало места' } else { '' }
            "$($place[0]): $($place[1]) — свободно $mb МиБ$note"
        } catch { "$($place[0]): $($place[1]) — свободное место неизвестно" }
    }
}

$dlp = Resolve-LocalTool 'yt-dlp'
$denoExe = Resolve-LocalTool 'deno'

# ffmpeg для мержа AI-перевода: сначала рядом со скриптом (ffmpeg.exe), затем PATH —
# паритет с $dlp и с задекларированным binary auto-detection.
$ffmpegLocal = Join-Path $scriptDir "ffmpeg.exe"
$ffmpegBin = Resolve-LocalTool 'ffmpeg'
$ffprobeLocal = Join-Path $scriptDir "ffprobe.exe"
$ffprobeBin = Resolve-LocalTool 'ffprobe'

function Test-AudioResult([string]$Path, [string]$Wanted) {
    if (![IO.File]::Exists($Path) -or !(Get-Item -LiteralPath $Path).Length) { return $false }
    $ext = [IO.Path]::GetExtension($Path).TrimStart('.')
    if ($Wanted -ne 'best' -and $ext -ne $Wanted) { return $false }
    if ($ext -eq 'webm') {
        try {
            $streams = @(& $ffprobeBin -v error -show_entries stream=codec_type -of csv=p=0 $Path 2>$null)
            return $LASTEXITCODE -eq 0 -and $streams -contains 'audio' -and $streams -notcontains 'video'
        } catch { return $false }
    }
    return $ext -in 'mp3','m4a','opus','ogg','flac','wav','aac','vorbis','weba'
}

# ── Определение платформы по URL ──────────────────────────────────────────
function Get-Platform {
    param([string]$Url)
    # F13. Платформу определяем по ХОСТУ, а не по всему URL: иначе youtube.com в пути
    # (https://evil.tld/path/youtube.com/x) ложно распознавался как YouTube (подстрока).
    # Host извлекаем через System.Uri; фолбэк — грубый разбор между // и первым /?:#.
    $urlHost = ''
    try {
        $u = [System.Uri]$Url
        if ($u.IsAbsoluteUri) { $urlHost = $u.Host }
    } catch { $urlHost = '' }
    if (-not $urlHost) {
        if ($Url -match '^[a-zA-Z][a-zA-Z0-9+.-]*://([^/?#:@]+@)?([^/?#:]+)') { $urlHost = $Matches[2] }
        else { $urlHost = ($Url -split '[/?#:]')[0] }
    }
    # Якорь по границе домена ('$' в конце): youtube.com.evil.tld тоже не матчится.
    switch -Regex ($urlHost) {
        '(^|\.)(youtube\.com|youtube-nocookie\.com|youtu\.be)$' { return 'YouTube' }
        '(^|\.)rutube\.ru$'               { return 'RuTube' }
        '(^|\.)vk\.com$'                  { return 'VK Video' }
        '(^|\.)twitch\.tv$'               { return 'Twitch' }
        '(^|\.)vimeo\.com$'               { return 'Vimeo' }
        '(^|\.)dailymotion\.com$'         { return 'Dailymotion' }
        default                            { return 'Video' }
    }
}

# ── Текущая версия yt-dlp (заполняется после показа формы) ────────────────
$currentVersion = ""

# ── Глобальная очередь URL ────────────────────────────────────────────────
$global:urlQueue = [System.Collections.Generic.List[hashtable]]::new()

# ── Windows argv-квотирование (CommandLineToArgvW) ────────────────────────
# Единый квотер для всех ProcessStartInfo.Arguments: yt-dlp и vot-cli-live.
# UseShellExecute=$false → строку Arguments разбирает CreateProcess/CommandLineToArgvW
# (не cmd.exe), поэтому &, <, >, ^, |, % — литералы; кавычить нужно только при пробеле/табе/".
# Экранирование бэкслешей перед " по алгоритму MS ("Everyone quotes… the wrong way").
function Quote-WinArg {
    param([string]$Arg)
    if ($Arg -eq "") { return '""' }
    if ($Arg -notmatch '[\s"]') { return $Arg }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append('"')
    $bs = 0
    foreach ($ch in $Arg.ToCharArray()) {
        if ($ch -eq '\') {
            $bs++
        } elseif ($ch -eq '"') {
            [void]$sb.Append('\' * ($bs * 2 + 1)); [void]$sb.Append('"'); $bs = 0
        } else {
            if ($bs -gt 0) { [void]$sb.Append('\' * $bs); $bs = 0 }
            [void]$sb.Append($ch)
        }
    }
    if ($bs -gt 0) { [void]$sb.Append('\' * ($bs * 2)) }
    [void]$sb.Append('"')
    return $sb.ToString()
}
# Собирает строку Arguments из массива, квотируя каждый элемент.
function Join-WinArgs {
    param([string[]]$ArgList)
    return (($ArgList | ForEach-Object { Quote-WinArg $_ }) -join ' ')
}

# ── Остановка загрузки ────────────────────────────────────────────────────
# Снимает процесс ВМЕСТЕ С ДОЧЕРНИМИ.
# yt-dlp.exe собран PyInstaller в режиме onefile: запущенный нами процесс — это
# bootloader, который распаковывает себя во временную папку и порождает ВТОРОЙ
# yt-dlp.exe; качает именно дочерний. Process.Kill() убивает только родителя, и
# после «Остановить» закачка продолжалась в фоне (проверено: после Kill в системе
# остаётся живой yt-dlp.exe, после taskkill /T — ни одного). Kill(entireProcessTree)
# появился только в .NET Core 3.0, а GUI работает на .NET Framework 4.x, поэтому
# дерево снимаем через taskkill /T /F. Функция стоит здесь, выше тестового guard,
# чтобы тест мог дёрнуть её на настоящем дереве процессов.
function Stop-ProcessTree {
    param($Proc)
    if ($null -eq $Proc) { return }
    try { if ($Proc.HasExited) { return } } catch { return }
    try {
        # Через ProcessStartInfo, а не `& taskkill`: EXE собран с -noConsole,
        # и прямой вызов консольной утилиты мигал бы окном консоли.
        $tk = New-Object System.Diagnostics.ProcessStartInfo
        $tk.FileName        = Join-Path $env:SystemRoot 'System32\taskkill.exe'
        $tk.Arguments       = "/PID $($Proc.Id) /T /F"
        $tk.UseShellExecute = $false
        $tk.CreateNoWindow  = $true
        $p = [System.Diagnostics.Process]::Start($tk)
        $p.WaitForExit(5000) | Out-Null
        $p.Dispose()
    } catch { }
    # Подстраховка, если taskkill недоступен: хотя бы родитель будет снят.
    try { if (-not $Proc.HasExited) { $Proc.Kill() } } catch { }
}

# A broken stdout/stderr pipe fails one translation, while releasing its process.
function Complete-TranslationProcess {
    param($Proc, $OutTask, $ErrTask)
    try {
        if (-not $Proc.WaitForExit(5000)) { Stop-ProcessTree $Proc; return -1 }
        if (-not [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($OutTask, $ErrTask), 5000)) { return -1 }
        return $Proc.ExitCode
    } catch {
        return -1
    } finally {
        if ($Proc) { $Proc.Dispose() }
    }
}

# ── Лимит длины пути ───────────────────────────────────────────────────────
# Windows обрывается на MAX_PATH = 260 символов вместе с NUL, то есть 259 на путь.
# Папку yt-dlp создаёт успешно (она короче), а открыть файл уже не может: Win32
# отдаёт ERROR_PATH_NOT_FOUND, Python переводит это в ENOENT, и сообщение врёт —
# «unable to open for writing: [Errno 2] No such file or directory». Переполняют
# путь именно промежуточные файлы: к финальному имени добавляются .fNNN, .m4a,
# .part и -FragNNN, поэтому финальное имя может влезать, а закачка всё равно падать.
#
# Лимиты проставляются ЗДЕСЬ, а не в config.ini: защита обязана работать и без ini,
# и с ini, где шаблон записан без лимитов. Длина полей %(title)s/%(playlist)s заранее
# неизвестна, поэтому единственный способ удержать бюджет — задать им лимит принудительно.
# Контракт совпадает с limit_output_template в .sh (тест test_13_path_limit.sh сверяет).
$script:LimitMaxPath = 259
$script:LimitReserve = 32       # .fNNN + .m4a + .part + -FragNNN
$script:PathLimitWarned = $null # Последняя папка; сбрасывается при старте очереди.

# Третий параметр — предел длины пути; production его не передаёт (берётся 259),
# тест передаёт явно, чтобы сверять результат с .sh на любой ОС раннера.
function Limit-OutputTemplate {
    param([string]$BaseDir, [string]$Template, [int]$MaxPath = 0)

    $defTitle = 100; $defPlaylist = 45; $defUploader = 30
    $minTitle = 25;  $minPlaylist = 15; $minUploader = 10

    if ($MaxPath -le 0) { $MaxPath = $script:LimitMaxPath }
    $budget = $MaxPath - $BaseDir.Length - 1 - $script:LimitReserve

    # Литеральная часть шаблона: разделители, дефисы, точки — всё, кроме полей.
    $fieldRe = '%\([^)]*\)[^a-zA-Z%]*[a-zA-Z]'
    $used = ([regex]::Replace($Template, $fieldRe, '')).Length

    # Прочие поля — консервативные оценки; неизвестное поле считаем длинным.
    foreach ($m in [regex]::Matches($Template, $fieldRe)) {
        $field = $m.Value
        # Внутренняя часть ('|значение по умолчанию', ',альтернативы', '.ключи') в имя
        # не входит: иначе 'title|Без имени' не узнавалось как title и шло в бюджет
        # дважды — как прочее поле и как title. Паритет с .sh.
        $name  = ($field.Substring(2, $field.IndexOf(')') - 2) -split '[|,.]', 2)[0]
        if ($name -in @('title', 'playlist', 'uploader', 'channel')) { continue }
        $lim = [regex]::Match($field, '\)\.(\d+)')
        if ($lim.Success) { $used += [int]$lim.Groups[1].Value; continue }
        switch ($name) {
            'ext'                   { $used += 5  }
            'playlist_index'        { $used += 4  }
            'autonumber'            { $used += 4  }
            'upload_date'           { $used += 8  }
            'release_date'          { $used += 8  }
            'id'                    { $used += 12 }
            default                 { $used += 30 }
        }
    }

    # Присутствие длинных полей и уже заданные пользователем лимиты. Пользовательский
    # лимит уважаем, но только в сторону уменьшения — иначе ini снова вернёт нас в MAX_PATH.
    # Поле распознаётся и в форме альтернатив: yt-dlp допускает %(title|Без имени)s
    # и %(uploader,channel)s. Точный поиск '%(title)' их не видел вовсе — лимит не
    # ставился, и как раз на таких шаблонах путь и переполнялся. Граница после
    # имени: ')' , '|' , ',' или '.' (уже заданный лимит). Паритет с .sh.
    # Внутренняя часть поля ('|значение по умолчанию', ',альтернативы', '.ключи')
    # читается и при поиске пользовательского лимита, и при подстановке ниже: иначе
    # у формы '%(title|Без имени).50s' лимит не находился, и подстановка переписывала
    # его на 100 — УВЕЛИЧИВАЯ вопреки правилу «только в сторону уменьшения».
    # Граница после имени та же, что в детекте: ')' , '|' , ',' , '.'.
    $inner = '(?:[|,.][^)]*)?'
    $t = 0; $p = 0; $u = 0
    if ($Template -match '%\(title[|,).]') {
        $t = $defTitle
        $m = [regex]::Match($Template, '%\(title' + $inner + '\)\.(\d+)')
        if ($m.Success -and [int]$m.Groups[1].Value -lt $t) { $t = [int]$m.Groups[1].Value }
    }
    if ($Template -match '%\(playlist[|,).]') {
        $p = $defPlaylist
        $m = [regex]::Match($Template, '%\(playlist' + $inner + '\)\.(\d+)')
        if ($m.Success -and [int]$m.Groups[1].Value -lt $p) { $p = [int]$m.Groups[1].Value }
    }
    if ($Template -match '%\((uploader|channel)[|,).]') {
        $u = $defUploader
        # Пользовательский лимит читаем у ОБОИХ полей и берём меньший: раньше
        # смотрели только на uploader, поэтому '%(channel).10s' переписывался в
        # '.30s' — лимит УВЕЛИЧИВАЛСЯ вопреки правилу «только на уменьшение».
        foreach ($fn in @('uploader', 'channel')) {
            $m = [regex]::Match($Template, '%\(' + $fn + $inner + '\)\.(\d+)')
            if ($m.Success -and [int]$m.Groups[1].Value -lt $u) { $u = [int]$m.Groups[1].Value }
        }
    }

    # Ужимаем по приоритету: сперва название ролика, потом плейлист, потом автор —
    # обрезанное имя файла терпимо, потерянная структура папок хуже.
    $deficit = $used + $t + $p + $u - $budget
    foreach ($step in @(@{v='t'; min=$minTitle}, @{v='p'; min=$minPlaylist}, @{v='u'; min=$minUploader})) {
        if ($deficit -le 0) { break }
        $cur = (Get-Variable -Name $step.v -Scope 0 -ValueOnly)
        if ($cur -le 0) { continue }
        $cut = [Math]::Min($cur - $step.min, $deficit)
        if ($cut -gt 0) {
            Set-Variable -Name $step.v -Scope 0 -Value ($cur - $cut)
            $deficit -= $cut
        }
    }
    if ($deficit -gt 0 -and $script:PathLimitWarned -ne $BaseDir) {
        # Одна папка на очередь: предупреждаем один раз за прогон, повторный старт предупредит снова.
        $script:PathLimitWarned = $BaseDir
        if (Get-Command Append-Output -ErrorAction SilentlyContinue) {
            Append-Output "ВНИМАНИЕ: папка назначения слишком длинная ($($BaseDir.Length) симв.) — путь может превысить лимит Windows даже с минимальными именами. Выберите папку короче." ([System.Drawing.Color]::Yellow)
        }
    }

    # Подставляем лимиты, сохраняя тип конверсии (s/U/B) — он задан пользователем.
    # Внутренняя часть поля сохраняется как есть ($1): лимит идёт ПОСЛЕ ')' по
    # грамматике yt-dlp, поэтому '%(title|Без имени)s' → '%(title|Без имени).100s'.
    # Прежняя точная форма '%\(title\)' альтернативы не видела вовсе: бюджет под них
    # считался, а лимит не ставился — путь переполнял MAX_PATH ровно на тех
    # шаблонах, ради которых функция и написана.
    $out = $Template
    if ($t -gt 0) { $out = [regex]::Replace($out, '%\(title(' + $inner + ')\)(\.\d+)?([a-zA-Z])',    "%(title`$1).$t`$3") }
    if ($p -gt 0) { $out = [regex]::Replace($out, '%\(playlist(' + $inner + ')\)(\.\d+)?([a-zA-Z])', "%(playlist`$1).$p`$3") }
    if ($u -gt 0) {
        $out = [regex]::Replace($out, '%\(uploader(' + $inner + ')\)(\.\d+)?([a-zA-Z])', "%(uploader`$1).$u`$3")
        $out = [regex]::Replace($out, '%\(channel('  + $inner + ')\)(\.\d+)?([a-zA-Z])', "%(channel`$1).$u`$3")
    }
    return $out
}

# Один URL — один mp3: несколько результатов нельзя молча сводить к первому.
function Get-TranslationFile {
    param([string]$Directory)
    $files = @(Get-ChildItem -LiteralPath $Directory -Filter '*.mp3' -File)
    if ($files.Count -gt 1) {
        if (Get-Command Append-Output -ErrorAction SilentlyContinue) {
            Append-Output "AI-перевод: найдено несколько mp3 ($($files.Count)) — перевод пропущен." ([System.Drawing.Color]::Red)
        }
        return $null
    }
    if ($files.Count -eq 1 -and $files[0].Length -gt 0) { return $files[0] }
    return $null
}

# ── Таблицы форматов (script scope: читаются из Add_Click и из тестов) ─────
# Значения — сырые format-строки yt-dlp БЕЗ ручных кавычек: пробелов в них нет,
# поэтому Quote-WinArg их не квотирует, а argv-токен остаётся цельным.
$formatPresets = @{
    "avc1_best" = @(
        "bestaudio[ext!=webm]/bestaudio",
        "bestaudio[ext!=webm]+bestvideo[height<=360][vcodec^=avc1]/bestaudio+bestvideo[height<=360]",
        "bestaudio[ext!=webm]+bestvideo[height<=480][vcodec^=avc1]/bestaudio+bestvideo[height<=480]",
        "bestaudio[ext!=webm]+bestvideo[height<=720][vcodec^=avc1]/bestaudio+bestvideo[height<=720]",
        "bestaudio[ext!=webm]+bestvideo[height<=1080][vcodec^=avc1]/bestaudio+bestvideo[height<=1080]",
        "bestaudio[ext!=webm]+bestvideo[height<=1440][vcodec^=avc1]/bestaudio+bestvideo[height<=1440]",
        "bestaudio[ext!=webm]+bestvideo[height<=2160][vcodec^=avc1]/bestaudio+bestvideo[height<=2160]"
    )
    "avc1_https" = @(
        "140", "140+134", "140+135/140+134", "140+136/140+135/140+134",
        "140+137/140+136/140+135/140+134",
        "140+264/bestvideo[height<=1440][vcodec^=avc1]+bestaudio[ext=m4a]/best[height<=1440]",
        "140+266/bestvideo[height<=2160][vcodec^=avc1]+bestaudio[ext=m4a]/best[height<=2160]"
    )
    "avc1_m3u8" = @(
        "234", "234+230", "234+231/234+230", "234+232/234+231/234+230",
        "270+234/bestvideo[protocol*=m3u8][height<=1080]+bestaudio[protocol*=m3u8]/best[height<=1080]",
        "bestvideo[protocol*=m3u8][height<=1440]+bestaudio[protocol*=m3u8]/best[height<=1440]",
        "bestvideo[protocol*=m3u8][height<=2160]+bestaudio[protocol*=m3u8]/best[height<=2160]"
    )
    "avc1_https_60fps" = @(
        "140",
        "140+134/best[height<=360]",
        "140+135/best[height<=480]",
        "140+298/best[height<=720]",
        "140+299/140+298/best[height<=1080]",
        "bestvideo[height<=1440][fps>=50]+bestaudio[ext=m4a]/140+299/best[height<=1440]",
        "bestvideo[height<=2160][fps>=50]+bestaudio[ext=m4a]/140+299/best[height<=2160]"
    )
    "avc1_m3u8_60fps" = @(
        "234",
        "234+309/bestvideo[height<=360][fps>=50]+bestaudio/best[height<=360]",
        "234+310/234+309/bestvideo[height<=480][fps>=50]+bestaudio/best[height<=480]",
        "234+311/234+310/234+309/bestvideo[height<=720][fps>=50]+bestaudio/best[height<=720]",
        "234+312/234+311/234+310/234+309/bestvideo[height<=1080][fps>=50]+bestaudio/best[height<=1080]",
        "234+313/234+312/234+311/234+310/234+309/bestvideo[height<=1440][fps>=50]+bestaudio/best[height<=1440]",
        "234+314/234+313/234+312/234+311/234+310/234+309/bestvideo[height<=2160][fps>=50]+bestaudio/best[height<=2160]"
    )
    "avc1_https_60fps_hdr" = @(
        "234",
        "234+696/bestvideo[height<=360][fps>=50]+bestaudio/best[height<=360]",
        "234+697/234+696/bestvideo[height<=480][fps>=50]+bestaudio/best[height<=480]",
        "234+698/234+697/234+696/bestvideo[height<=720][fps>=50]+bestaudio/best[height<=720]",
        "234+699/234+698/234+697/234+696/bestvideo[height<=1080][fps>=50]+bestaudio/best[height<=1080]",
        "234+700/234+699/234+698/234+697/234+696/bestvideo[height<=1440][fps>=50]+bestaudio/best[height<=1440]",
        "234+701/234+700/234+699/234+698/234+697/234+696/bestvideo[height<=2160][fps>=50]+bestaudio/best[height<=2160]"
    )
    "old_combo" = @(
        "140", "18", "59/22/18", "22/18",
        "37/22/18", "38/37/22/18", "38/37/22/18"
    )
}
# auto для не-YouTube: простой best[height<=N] (один поток).
$simpleBest = @(
    "bestaudio/best",
    "best[height<=360]/best",
    "best[height<=480]/best",
    "best[height<=720]/best",
    "best[height<=1080]/best",
    "best[height<=1440]/best",
    "best[height<=2160]/best"
)

# Тестовый хук: при дот-сорсинге с $env:YTDLP_TEST=1 выходим до построения GUI —
# тесты проверяют реальные Read-Config/Get-Platform/$qualityMap/$formatPresets/Quote-WinArg,
# а не устаревшие inline-копии. В обычном запуске (EXE) переменная не задана → GUI строится.
if ($env:YTDLP_TEST -eq '1') { return }

# ── Создание формы ────────────────────────────────────────────────────────
$form = [System.Windows.Forms.Form]::new()
$form.Text = "Video Downloader (yt-dlp) v22"
$form.Size = [System.Drawing.Size]::new(830, 807)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
$form.MaximizeBox = $false
# Значок окна и панели задач. downloader.ico рядом с приложением даёт все размеры сразу;
# одиночному EXE без файла рядом достаётся значок из собственных ресурсов (сборка вшивает
# тот же .ico), только 32 px. Под try: значок — косметика, а отказать может —
# ExtractAssociatedIcon бросает исключение на UNC-пути (EXE запущен с сетевой папки).
# Тогда остаётся стандартный значок WinForms.
try {
    $_iconFile = Join-Path $scriptDir 'downloader.ico'
    $form.Icon = if (Test-Path -LiteralPath $_iconFile) { [System.Drawing.Icon]::new($_iconFile) }
                 else { [System.Drawing.Icon]::ExtractAssociatedIcon([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) }
} catch { }
$form.Font = [System.Drawing.Font]::new("Microsoft Sans Serif", 10)
$form.SuspendLayout()
$_fc = [System.Collections.Generic.List[System.Windows.Forms.Control]]::new()

$xPos0 = 20
$yPos  = 15

# ── 0. Версия yt-dlp + кнопка проверки обновлений ─────────────────────────
$xPos = $xPos0
$lblVersion = [System.Windows.Forms.Label]::new()
$lblVersion.Location = [System.Drawing.Point]::new($xPos, ($yPos + 3))
$lblVersion.Size     = [System.Drawing.Size]::new(200, 20)
$lblVersion.Text     = "yt-dlp: ..."
$lblVersion.ForeColor = [System.Drawing.Color]::DimGray
$_fc.Add($lblVersion)

$btnCheckUpdate = [System.Windows.Forms.Button]::new()
$btnCheckUpdate.Location = [System.Drawing.Point]::new(618, $yPos)
$btnCheckUpdate.Size     = [System.Drawing.Size]::new(182, 25)
$btnCheckUpdate.Text     = "Проверить обновления"
$btnCheckUpdate.Add_Click({
    $btnCheckUpdate.Enabled = $false
    $btnCheckUpdate.Text    = "Запрос..."
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $webArgs = @{
            Uri             = "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest"
            UseBasicParsing = $true
            TimeoutSec      = 15
            Headers         = @{ "User-Agent" = "yt-dlp-gui/1.0" }
        }
        # Прокси если задан
        if (([string]$comboProxyType.SelectedItem -ne "нет") -and -not [string]::IsNullOrWhiteSpace($textProxyHost.Text)) {
            $pType = $comboProxyType.SelectedItem
            $pHost = $textProxyHost.Text
            $pPort = $textProxyPort.Text
            # .NET Framework WebProxy не умеет SOCKS → проверка обновлений через SOCKS невозможна.
            if ($pType -ne 'http') {
                $lnkUpdateResult.Links.Clear()
                $lnkUpdateResult.Text = "проверка недоступна через $pType"
                $lnkUpdateResult.ForeColor = [System.Drawing.Color]::Gray
                return
            }
            $proxyUri = "http://${pHost}"
            if (-not [string]::IsNullOrWhiteSpace($pPort)) { $proxyUri += ":${pPort}" }
            $webArgs.Proxy = $proxyUri
            # Кредиты — только парой, как у Join-ProxyUrl для загрузки: логин без пароля
            # ронял ConvertTo-SecureString на пустой строке, и вместо проверки было
            # «ошибка запроса».
            if (-not [string]::IsNullOrWhiteSpace($textProxyUser.Text) -and -not [string]::IsNullOrWhiteSpace($textProxyPass.Text)) {
                $webArgs.ProxyCredential = New-Object System.Management.Automation.PSCredential(
                    $textProxyUser.Text,
                    (ConvertTo-SecureString $textProxyPass.Text -AsPlainText -Force)
                )
            }
        }
        $response      = Invoke-RestMethod @webArgs
        $latestVersion = $response.tag_name
        $asset         = $response.assets | Where-Object { $_.name -eq "yt-dlp.exe" } | Select-Object -First 1
        $downloadUrl   = if ($asset) { $asset.browser_download_url } else { "https://github.com/yt-dlp/yt-dlp/releases/latest" }
        if (!$downloadUrl.StartsWith('https://github.com/yt-dlp/yt-dlp/releases/', [StringComparison]::Ordinal)) { throw 'Некорректная ссылка выпуска' }

        if ($currentVersion -eq $latestVersion) {
            $lnkUpdateResult.Links.Clear()
            $lnkUpdateResult.Text      = "обновлений нет"
            $lnkUpdateResult.ForeColor = [System.Drawing.Color]::Gray
            $script:updateUrl          = ""
        } else {
            $script:updateUrl          = $downloadUrl
            $linkText                  = "Скачать $latestVersion"
            $lnkUpdateResult.Text      = $linkText
            $lnkUpdateResult.Links.Clear()
            $lnkUpdateResult.Links.Add(0, $linkText.Length) | Out-Null
            $lnkUpdateResult.ForeColor = [System.Drawing.Color]::RoyalBlue
        }
    }
    catch {
        $lnkUpdateResult.Links.Clear()
        $status = [int]$_.Exception.Response.StatusCode
        $lnkUpdateResult.Text = if ($status -in 403,429) { "Лимит GitHub API (HTTP $status)" } else { 'ошибка запроса' }
        $lnkUpdateResult.ForeColor = [System.Drawing.Color]::Firebrick
        $script:updateUrl          = ""
    }
    finally {
        $btnCheckUpdate.Enabled = $true
        $btnCheckUpdate.Text    = "Проверить обновления"
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
    }
})
$_fc.Add($btnCheckUpdate)

$script:updateUrl    = ""
$lnkUpdateResult     = [System.Windows.Forms.LinkLabel]::new()
$lnkUpdateResult.Location  = [System.Drawing.Point]::new(228, ($yPos + 5))
$lnkUpdateResult.Size      = [System.Drawing.Size]::new(190, 18)
$lnkUpdateResult.Text      = ""
$lnkUpdateResult.Font      = [System.Drawing.Font]::new("Microsoft Sans Serif", 9)
$lnkUpdateResult.Add_LinkClicked({
    # Process.Start открывает значение оболочкой: не-http схема (file:, ms-*) или
    # путь к исполняемому файлу запустились бы как есть. Значение приходит из
    # ответа GitHub API — доверять ему на слово незачем.
    if ($script:updateUrl.StartsWith('https://github.com/yt-dlp/yt-dlp/releases/', [StringComparison]::Ordinal)) {
        [System.Diagnostics.Process]::Start($script:updateUrl) | Out-Null
    }
})
$_fc.Add($lnkUpdateResult)

# ── 1. URL + кнопка добавления ────────────────────────────────────────────
$yPos += 35; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "URL видео:"
$lbl.Font     = [System.Drawing.Font]::new("Microsoft Sans Serif", 10, [System.Drawing.FontStyle]::Bold)
$_fc.Add($lbl)

$xPos += 110
$textBoxUrl = [System.Windows.Forms.TextBox]::new()
$textBoxUrl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textBoxUrl.Size     = [System.Drawing.Size]::new(406, 25)
$_fc.Add($textBoxUrl)

$xPos = $textBoxUrl.Right + 8
$btnPaste = [System.Windows.Forms.Button]::new()
$btnPaste.Location = [Drawing.Point]::new($xPos,$yPos)
$btnPaste.Size = [Drawing.Size]::new(144,25)
$btnPaste.Text = 'Вставить список'
$_fc.Add($btnPaste)
$xPos = $btnPaste.Right + 6
$btnAddUrl = [System.Windows.Forms.Button]::new()
$btnAddUrl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$btnAddUrl.Size     = [System.Drawing.Size]::new(106, 25)
$btnAddUrl.Text     = "Добавить  ↵"
$_fc.Add($btnAddUrl)

function Update-QueueRow($Item, [string]$Status) {
    $Item.Status = $Status
    $mode = if ($Item.IsPlaylist) { 'плейлист, без перевода' } else { 'ролик' }
    $Item.Display = "[$Status] [$mode] [$($Item.Platform)] $($Item.Url)"
    if (Test-WindowMinimized) { return }
    $idx = $global:urlQueue.IndexOf($Item)
    if ($idx -ge 0 -and $idx -lt $listBoxQueue.Items.Count) { $listBoxQueue.Items[$idx] = $Item.Display }
}

function Add-QueueLink([string]$Url) {
    if ($Url -notmatch '^https?://\S+$') { return 'invalid' }
    if ($global:urlQueue | Where-Object { $_.Url -ceq $Url }) { return 'duplicate' }
    $mixed = $Url -match '[?&]list=' -and ($Url -match '[?&]v=' -or $Url -match '/(shorts/|youtu\.be/)[^/?]+')
    $mode = $cfg_playlistMode
    if ($mixed) {
        $yes = [Windows.Forms.MessageBox]::Show("Загрузить весь плейлист?`nДа — весь список с заданным диапазоном, без перевода.`nНет — только этот ролик.`n$Url", 'Выбор загрузки', 'YesNo', 'Question', $(if ($mode -eq 'single') { 'Button2' } else { 'Button1' }))
        $mode = if ($yes -eq 'Yes') { 'full' } else { 'single' }
    }
    $item = @{ Url=$Url; Platform=(Get-Platform $Url); Files=@(); Mode=$mode
               IsPlaylist=($Url -match '[?&]list=' -and ($mode -ne 'single' -or $Url -match '/playlist\?')) }
    [void]$global:urlQueue.Add($item)
    [void]$listBoxQueue.Items.Add($Url)
    Update-QueueRow $item 'ожидает'
    $listBoxQueue.SelectedIndex = $listBoxQueue.Items.Count - 1
    return 'added'
}

$btnPaste.Add_Click({
    $n = 0; $dup = 0; $invalid = @(); $lineNo = 0
    foreach ($line in ([Windows.Forms.Clipboard]::GetText() -split '\r?\n')) {
        $lineNo++
        if (!$line.Trim()) { continue }
        switch (Add-QueueLink $line.Trim()) {
            'added' { $n++ }
            'duplicate' { $dup++ }
            'invalid' { $invalid += $lineNo }
        }
    }
    $msg = "Добавлено: $n. Дубликатов: $dup."
    if ($invalid.Count) { $msg += " Ошибочные строки: $($invalid -join ', ')." }
    Append-Output $msg
})
$addUrlToQueue = {
    $url = $textBoxUrl.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($url)) { return }
    # F30. Вход обязан быть http(s)-URL. Раньше произвольная строка уходила в argv
    # yt-dlp как есть: '--version' исполнялся как ОПЦИЯ (окно «скачало» версию),
    # а '-U' мог обновить/подменить сам бинарь. Поиска (ytsearch:) GUI не поддерживает,
    # поэтому всё, что не http(s)-URL, — ошибка ввода, а не задача загрузки.
    if ($url -notmatch '^https?://\S+$') {
        [System.Windows.Forms.MessageBox]::Show(
            "Ожидается ссылка вида https://... (получено: '$url').`n`nGUI принимает только адреса видео, не опции yt-dlp.",
            "Некорректная ссылка", "OK", "Warning") | Out-Null
        $textBoxUrl.SelectAll()
        return
    }
    if ((Add-QueueLink $url) -ne 'added') { $textBoxUrl.SelectAll(); return }
    $textBoxUrl.Clear()
    $textBoxUrl.Focus()
}
$btnAddUrl.Add_Click($addUrlToQueue)

$textBoxUrl.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Return) {
        & $addUrlToQueue
        $e.SuppressKeyPress = $true
    }
})

# ── 2. Очередь URL (ListBox) ──────────────────────────────────────────────
$yPos += 35; $xPos = $xPos0
$listBoxQueue = [System.Windows.Forms.ListBox]::new()
$listBoxQueue.Location        = [System.Drawing.Point]::new($xPos, $yPos)
$listBoxQueue.Size            = [System.Drawing.Size]::new(666, 80)
$listBoxQueue.Font            = [System.Drawing.Font]::new("Consolas", 9)
$listBoxQueue.HorizontalScrollbar = $true
$_fc.Add($listBoxQueue)
$queueMenu = [System.Windows.Forms.ContextMenuStrip]::new()
$listBoxQueue.ContextMenuStrip = $queueMenu
$listBoxQueue.Add_MouseDown({
    param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
        $listBoxQueue.SelectedIndex = $listBoxQueue.IndexFromPoint($e.Location)
    }
})
$queueMenu.Add_Opening({
    param($s, $e)
    $queueMenu.Items.Clear()
    $idx = $listBoxQueue.SelectedIndex
    if ($idx -lt 0) { $e.Cancel = $true; return }
    $files = @($global:urlQueue[$idx].Files | Where-Object { [IO.File]::Exists($_) })
    $entry = $global:urlQueue[$idx]
    if (!$global:processRunning -and $entry.Status -eq 'в архиве' -and !$entry.IsPlaylist) {
        $retry = $queueMenu.Items.Add('Загрузить этот ролик без проверки архива')
        $retry.Tag = $idx
        $retry.Add_Click({
            param($sender,$eventArgs)
            $script:retryIndex = [int]$sender.Tag
            try { $btnStart.PerformClick() } finally { $script:retryIndex = $null }
        })
    }
    if ($files.Count -eq 0 -and $queueMenu.Items.Count -eq 0) { $e.Cancel = $true; return }
    foreach ($file in $files) {
        $label = "Показать в папке: " + [IO.Path]::GetFileName($file)
        $item = $queueMenu.Items.Add($label)
        $item.Tag = $file
        $item.Add_Click({
            param($sender, $eventArgs)
            Start-Process (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList ('/select,"' + $sender.Tag + '"')
        })
    }
})

$xPos += 674
$btnRemoveUrl = [System.Windows.Forms.Button]::new()
$btnRemoveUrl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$btnRemoveUrl.Size     = [System.Drawing.Size]::new(106, 36)
$btnRemoveUrl.Text     = "Удалить"
$btnRemoveUrl.Add_Click({
    $idx = $listBoxQueue.SelectedIndex
    if ($idx -ge 0) {
        $listBoxQueue.Items.RemoveAt($idx)
        $global:urlQueue.RemoveAt($idx)
    }
})
$_fc.Add($btnRemoveUrl)

$btnClearQueue = [System.Windows.Forms.Button]::new()
$btnClearQueue.Location = [System.Drawing.Point]::new($xPos, ($yPos + 42))
$btnClearQueue.Size     = [System.Drawing.Size]::new(106, 36)
$btnClearQueue.Text     = "Очистить"
$btnClearQueue.Add_Click({
    $listBoxQueue.Items.Clear()
    $global:urlQueue.Clear()
})
$_fc.Add($btnClearQueue)

# ── 3. Папка сохранения ───────────────────────────────────────────────────
$yPos += 90; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "Папка:"
$_fc.Add($lbl)

$xPos += 110
$textBoxFolder = [System.Windows.Forms.TextBox]::new()
$textBoxFolder.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textBoxFolder.Size     = [System.Drawing.Size]::new(556, 25)
$textBoxFolder.Text     = [System.IO.Path]::Combine($scriptDir, $cfg_baseDir)
$_fc.Add($textBoxFolder)

$xPos += 564
$btnBrowse = [System.Windows.Forms.Button]::new()
$btnBrowse.Location = [System.Drawing.Point]::new($xPos, $yPos)
$btnBrowse.Size     = [System.Drawing.Size]::new(106, 25)
$btnBrowse.Text     = "Обзор..."
$btnBrowse.Add_Click({
    $fb = New-Object System.Windows.Forms.FolderBrowserDialog
    $fb.SelectedPath = $textBoxFolder.Text
    if ($fb.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $textBoxFolder.Text = $fb.SelectedPath
    }
})
$_fc.Add($btnBrowse)

# ── 4. Качество ───────────────────────────────────────────────────────────
$yPos += 30; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "Качество:"
$_fc.Add($lbl)

$xPos += 110
$comboQuality = [System.Windows.Forms.ComboBox]::new()
$comboQuality.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboQuality.Size          = [System.Drawing.Size]::new(220, 25)
$comboQuality.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboQuality.Items.AddRange(@(
    "Только аудио", "360p", "480p", "720p", "1080p", "1440p", "2160p",
    "Субтитры (RU)", "Субтитры (EN)"
))
$comboQuality.SelectedIndex = $defaultQualityIdx
$_fc.Add($comboQuality)

$xPos += 230
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(65, 20)
$lbl.Text     = "Формат:"
$_fc.Add($lbl)

$xPos += 65
$comboFormat = [System.Windows.Forms.ComboBox]::new()
$comboFormat.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboFormat.Size          = [System.Drawing.Size]::new(235, 25)
$comboFormat.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboFormat.Items.AddRange(@(
    "auto", "avc1_best", "avc1_https", "avc1_m3u8",
    "avc1_https_60fps", "avc1_m3u8_60fps",
    "avc1_https_60fps_hdr", "old_combo"
))
$cfg_format = Read-Config "format_preset" "download" "auto"
$fmtIdx = $comboFormat.Items.IndexOf($cfg_format)
$comboFormat.SelectedIndex = if ($fmtIdx -ge 0) { $fmtIdx } else {
    $script:startupWarnings += "[download] format_preset = «$cfg_format» — допустимо: $($comboFormat.Items -join ', '). Использую auto."
    0
}
$_fc.Add($comboFormat)

# ── 4b. Аудио-формат / SponsorBlock / субтитры с видео ────────────────────
$yPos += 30; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "Аудио:"
$_fc.Add($lbl)

$xPos += 110
$comboAudioFormat = [System.Windows.Forms.ComboBox]::new()
$comboAudioFormat.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboAudioFormat.Size          = [System.Drawing.Size]::new(90, 25)
$comboAudioFormat.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboAudioFormat.Items.AddRange(@("best", "mp3", "m4a", "opus", "flac", "wav"))
$afIdx = $comboAudioFormat.Items.IndexOf($cfg_audioFormat)
$comboAudioFormat.SelectedIndex = if ($afIdx -ge 0) { $afIdx } else { 0 }
$_fc.Add($comboAudioFormat)

$xPos += 100
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(95, 20)
$lbl.Text     = "SponsorBlock:"
$_fc.Add($lbl)

$xPos += 95
$comboSponsorblock = [System.Windows.Forms.ComboBox]::new()
$comboSponsorblock.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboSponsorblock.Size          = [System.Drawing.Size]::new(90, 25)
$comboSponsorblock.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboSponsorblock.Items.AddRange(@("off", "mark", "remove"))
$sbIdx = $comboSponsorblock.Items.IndexOf($cfg_sponsorblock)
$comboSponsorblock.SelectedIndex = if ($sbIdx -ge 0) { $sbIdx } else { 0 }
$_fc.Add($comboSponsorblock)

$xPos += 100
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(70, 20)
$lbl.Text     = "Субтитры:"
$_fc.Add($lbl)

$xPos += 70
$comboSubsVideo = [System.Windows.Forms.ComboBox]::new()
$comboSubsVideo.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboSubsVideo.Size          = [System.Drawing.Size]::new(90, 25)
$comboSubsVideo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboSubsVideo.Items.AddRange(@("off", "sidecar", "embed"))
$svIdx = $comboSubsVideo.Items.IndexOf($cfg_subsWithVideo)
$comboSubsVideo.SelectedIndex = if ($svIdx -ge 0) { $svIdx } else { 0 }
$_fc.Add($comboSubsVideo)

# ── 5. Плейлист ───────────────────────────────────────────────────────────
$yPos += 30; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "Плейлист с:"
$_fc.Add($lbl)

$xPos += 110
$textBoxStart = [System.Windows.Forms.TextBox]::new()
$textBoxStart.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textBoxStart.Size     = [System.Drawing.Size]::new(50, 25)
$_fc.Add($textBoxStart)

$xPos += 55
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(30, 20)
$lbl.Text     = "по:"
$_fc.Add($lbl)

$xPos += 30
$textBoxEnd = [System.Windows.Forms.TextBox]::new()
$textBoxEnd.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textBoxEnd.Size     = [System.Drawing.Size]::new(50, 25)
$_fc.Add($textBoxEnd)
$listBoxQueue.Add_SelectedIndexChanged({
    $idx = $listBoxQueue.SelectedIndex
    $canRange = $idx -ge 0 -and $global:urlQueue[$idx].IsPlaylist
    $textBoxStart.Enabled = $textBoxEnd.Enabled = $canRange
})

# ── 5b. Фрагмент видео (Trim) ─────────────────────────────────────────────
$yPos += 30; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "Фрагмент с:"
$_fc.Add($lbl)

$xPos += 110
$chkTrimStart = [System.Windows.Forms.CheckBox]::new()
$chkTrimStart.Location = [System.Drawing.Point]::new($xPos, ($yPos + 4))
$chkTrimStart.Size     = [System.Drawing.Size]::new(18, 18)
$chkTrimStart.Checked  = $cfg_trim_start.enabled
$_fc.Add($chkTrimStart)

$xPos += 22
$textTrimStart = [System.Windows.Forms.TextBox]::new()
$textTrimStart.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textTrimStart.Size     = [System.Drawing.Size]::new(75, 25)
$textTrimStart.Text     = $cfg_trim_start.value
$_fc.Add($textTrimStart)

$xPos += 82
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(30, 20)
$lbl.Text     = "по:"
$_fc.Add($lbl)

$xPos += 30
$chkTrimEnd = [System.Windows.Forms.CheckBox]::new()
$chkTrimEnd.Location = [System.Drawing.Point]::new($xPos, ($yPos + 4))
$chkTrimEnd.Size     = [System.Drawing.Size]::new(18, 18)
$chkTrimEnd.Checked  = $cfg_trim_end.enabled
$_fc.Add($chkTrimEnd)

$xPos += 22
$textTrimEnd = [System.Windows.Forms.TextBox]::new()
$textTrimEnd.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textTrimEnd.Size     = [System.Drawing.Size]::new(75, 25)
$textTrimEnd.Text     = $cfg_trim_end.value
$_fc.Add($textTrimEnd)

$xPos += 90
$chkForceKf = [System.Windows.Forms.CheckBox]::new()
$chkForceKf.Location = [System.Drawing.Point]::new($xPos, ($yPos + 2))
$chkForceKf.Size     = [System.Drawing.Size]::new(335, 22)
$chkForceKf.Text     = "Точная обрезка (потребуется перекодирование)"
$chkForceKf.Checked  = ($cfg_forceKf -eq "true")
$tipKf = New-Object System.Windows.Forms.ToolTip
$tipKf.SetToolTip($chkForceKf,
    "Без этого фрагмент режется по ближайшему ключевому кадру:`r`n" +
    "  быстро (без перекодирования), но границы могут уехать на ±1-10 сек.`r`n" +
    "С галочкой: перекодируются только концы фрагмента — точно до секунды,`r`n" +
    "но медленнее и небольшая потеря качества на стыках.")
$_fc.Add($chkForceKf)

$tipTrim = New-Object System.Windows.Forms.ToolTip
$tipTrim.SetToolTip($textTrimStart,
    "Формат: ЧЧ:ММ:СС, М:СС или секунды. Галочкой можно выключить.`r`n" +
    "Если выкл — качать с начала ролика.")
$tipTrim.SetToolTip($textTrimEnd,
    "Формат: ЧЧ:ММ:СС, М:СС или секунды. Галочкой можно выключить.`r`n" +
    "Если выкл — качать до конца ролика.")

# ── 6. Прокси (5 полей) ───────────────────────────────────────────────────
$yPos += 30; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "Прокси:"
$_fc.Add($lbl)

$xPos += 110
$comboProxyType = [System.Windows.Forms.ComboBox]::new()
$comboProxyType.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboProxyType.Size          = [System.Drawing.Size]::new(75, 25)
$comboProxyType.DropDownStyle = "DropDownList"
$comboProxyType.Items.AddRange(@("нет", "https", "http", "socks5", "socks5h", "socks4", "socks4a"))
if ([string]::IsNullOrWhiteSpace($cfg_proxy_raw) -or [string]::IsNullOrWhiteSpace($cfg_proxyHost)) {
    $comboProxyType.SelectedIndex = 0
} else {
    Select-ComboValue $comboProxyType $cfg_proxyType
}
$_fc.Add($comboProxyType)

$xPos += 80
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(18, 20)
$lbl.Text     = "://"
$_fc.Add($lbl)

$xPos += 18
$textProxyHost = [System.Windows.Forms.TextBox]::new()
$textProxyHost.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textProxyHost.Size     = [System.Drawing.Size]::new(210, 25)
$textProxyHost.Text     = $cfg_proxyHost
$_fc.Add($textProxyHost)

$xPos += 213
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(10, 20)
$lbl.Text     = ":"
$_fc.Add($lbl)

$xPos += 10
$textProxyPort = [System.Windows.Forms.TextBox]::new()
$textProxyPort.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textProxyPort.Size     = [System.Drawing.Size]::new(55, 25)
$textProxyPort.Text     = $cfg_proxyPort
$_fc.Add($textProxyPort)

$xPos += 65
$textProxyUser = [System.Windows.Forms.TextBox]::new()
$textProxyUser.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textProxyUser.Size     = [System.Drawing.Size]::new(130, 25)
$textProxyUser.Text     = $cfg_proxyUser
$_fc.Add($textProxyUser)

$xPos += 140
$textProxyPass = [System.Windows.Forms.TextBox]::new()
$textProxyPass.Location              = [System.Drawing.Point]::new($xPos, $yPos)
$textProxyPass.Size                  = [System.Drawing.Size]::new(144, 25)
$textProxyPass.Text                  = $cfg_proxyPass
$textProxyPass.UseSystemPasswordChar = $true
$_fc.Add($textProxyPass)

# Блокировка полей прокси при выборе "нет"
$updateProxyFieldsState = {
    $isNone = ([string]$comboProxyType.SelectedItem -eq "нет")
    $textProxyHost.Enabled = -not $isNone
    $textProxyPort.Enabled = -not $isNone
    $textProxyUser.Enabled = -not $isNone
    $textProxyPass.Enabled = -not $isNone
}
$comboProxyType.Add_SelectedIndexChanged($updateProxyFieldsState)
& $updateProxyFieldsState

# ── 7. Cookies ────────────────────────────────────────────────────────────
$yPos += 30; $xPos = $xPos0
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(110, 20)
$lbl.Text     = "Cookies:"
$_fc.Add($lbl)

$xPos += 110
$comboCookies = [System.Windows.Forms.ComboBox]::new()
$comboCookies.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboCookies.Size          = [System.Drawing.Size]::new(150, 25)
$comboCookies.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboCookies.Items.AddRange(@("Без cookies", "Из браузера", "Из файла"))
$cookieIdx = switch ($cfg_cookieMethod) { "browser" { 1 } "file" { 2 } default { 0 } }
$comboCookies.SelectedIndex = $cookieIdx
$_fc.Add($comboCookies)

$xPos += 160
$comboCookieBrowser = [System.Windows.Forms.ComboBox]::new()
$comboCookieBrowser.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboCookieBrowser.Size          = [System.Drawing.Size]::new(120, 25)
$comboCookieBrowser.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboCookieBrowser.Items.AddRange(@("chrome", "firefox", "edge"))
Select-ComboValue $comboCookieBrowser $cfg_cookieBrowser
$comboCookieBrowser.Visible       = ($comboCookies.SelectedIndex -eq 1)
$_fc.Add($comboCookieBrowser)

$textBoxCookieFile = [System.Windows.Forms.TextBox]::new()
$textBoxCookieFile.Location = [System.Drawing.Point]::new($xPos, $yPos)
$textBoxCookieFile.Size     = [System.Drawing.Size]::new(400, 25)
$textBoxCookieFile.Text     = $cfg_cookieFile
$textBoxCookieFile.Visible  = ($comboCookies.SelectedIndex -eq 2)
$_fc.Add($textBoxCookieFile)

$xPosFileBrowse = $xPos + 410
$btnCookieBrowse = [System.Windows.Forms.Button]::new()
$btnCookieBrowse.Location = [System.Drawing.Point]::new($xPosFileBrowse, $yPos)
$btnCookieBrowse.Size     = [System.Drawing.Size]::new(90, 25)
$btnCookieBrowse.Text     = "Обзор..."
$btnCookieBrowse.Visible  = ($comboCookies.SelectedIndex -eq 2)
$btnCookieBrowse.Add_Click({
    $fd = New-Object System.Windows.Forms.OpenFileDialog
    $fd.Filter = "Cookies (*.txt)|*.txt|All (*.*)|*.*"
    if ($fd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $textBoxCookieFile.Text = $fd.FileName
    }
})
$_fc.Add($btnCookieBrowse)

$comboCookies.Add_SelectedIndexChanged({
    $comboCookieBrowser.Visible = ($comboCookies.SelectedIndex -eq 1)
    $textBoxCookieFile.Visible  = ($comboCookies.SelectedIndex -eq 2)
    $btnCookieBrowse.Visible    = ($comboCookies.SelectedIndex -eq 2)
})

# Прослушивание не меняет исходник и использует уже полученный перевод.
function Show-MixPreview([string]$Video, [string]$Voice, [string]$Directory,[bool]$HasAudio=$true) {
    $dialog = [Windows.Forms.Form]::new()
    $dialog.Text = 'Сведение звука'
    $dialog.StartPosition = 'CenterParent'
    $dialog.ClientSize = [Drawing.Size]::new(390,136)
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox = $false
    $levels = @()
    $culture = [Globalization.CultureInfo]::InvariantCulture
    foreach ($value in @($cfg_transOrigVol, $cfg_transTransVol)) {
        $x = 12 + $levels.Count * 190
        $label = [Windows.Forms.Label]::new()
        $label.Text = if ($levels.Count) { 'Перевод' } else { 'Оригинал' }
        $label.SetBounds($x,12,168,20)
        $field = [Windows.Forms.NumericUpDown]::new()
        $field.SetBounds($x,35,168,24)
        $field.DecimalPlaces = 2
        $field.Increment = 0.05
        $field.Maximum = [decimal]::MaxValue
        $number = [decimal]0
        if ([decimal]::TryParse($value,[Globalization.NumberStyles]::AllowDecimalPoint,$culture,[ref]$number)) { $field.Value = $number }
        $levels += $field
        $dialog.Controls.AddRange(@($label,$field))
    }
    $play = [Windows.Forms.Button]::new()
    $play.Text = 'Прослушать 10 с'
    $play.SetBounds(12,82,140,32)
    $apply = [Windows.Forms.Button]::new()
    $apply.Text = 'Свести'
    $apply.SetBounds(160,82,100,32)
    $apply.DialogResult = 'OK'
    $cancel = [Windows.Forms.Button]::new()
    $cancel.Text = 'Отмена'
    $cancel.SetBounds(270,82,105,32)
    $cancel.DialogResult = 'Cancel'
    $dialog.Controls.AddRange(@($play,$apply,$cancel))
    $player = [Media.SoundPlayer]::new()
    $preview = Join-Path $Directory 'preview.wav'
    $play.Add_Click({
        $player.Stop()
        $play.Enabled = $false
        try {
            $a = $levels[0].Value.ToString($culture)
            $b = $levels[1].Value.ToString($culture)
            $info = (& $ffmpegBin -nostdin -hide_banner -i $Voice -af 'silencedetect=n=-40dB:d=0.25' -t 90 -f null - 2>&1 | Out-String)
            $offset = '0'
            if ($info -match '(?s)silence_start: 0(?:\.0+)?\s.*?silence_end: ([0-9.]+)') {
                $offset = [Math]::Max(0.0,[double]$Matches[1] - 0.25).ToString($culture)
            }
            $filter = "[0:a]volume=$a[a0];[1:a]volume=$b[a1];[a0][a1]amix=inputs=2:duration=longest:normalize=0"
            if (!$HasAudio) { $filter = "[1:a]volume=$b" }
            & $ffmpegBin -nostdin -v error -y -ss $offset -i $Video -ss $offset -i $Voice -filter_complex $filter -vn -t 10 -ac 2 -c:a pcm_s16le $preview 2>&1 | Out-Null
            if ($LASTEXITCODE) { throw 'Не удалось создать отрывок.' }
            # Воспроизведение из памяти не держит WAV открытым для следующего запуска FFmpeg.
            if ($player.Stream) { $player.Stream.Dispose() }
            $player.Stream = [IO.MemoryStream]::new([IO.File]::ReadAllBytes($preview))
            $player.Play()
        } catch { [void][Windows.Forms.MessageBox]::Show("$_",'Прослушивание') }
        finally { $play.Enabled = $true }
    })
    try {
        if ($dialog.ShowDialog($form) -eq 'OK') { foreach ($field in $levels) { $field.Value.ToString($culture) } }
    } finally {
        $player.Stop()
        if ($player.Stream) { $player.Stream.Dispose() }
        $player.Dispose()
        $dialog.Dispose()
    }
}

# Проверка наличия ffmpeg для сведения
# в блоке перевода ниже — сначала локальный ffmpeg.exe рядом со скриптом, потом PATH.
function Test-FfmpegAvailable {
    if (Test-Path -LiteralPath $ffmpegLocal) { return $true }
    return [bool](Get-Command "ffmpeg" -ErrorAction SilentlyContinue)
}

# ── 8. AI-перевод ─────────────────────────────────────────────────────────
$yPos += 30; $xPos = $xPos0
$chkTranslate = [System.Windows.Forms.CheckBox]::new()
$chkTranslate.Location = [System.Drawing.Point]::new($xPos, $yPos)
$chkTranslate.Size     = [System.Drawing.Size]::new(150, 20)
$chkTranslate.Text     = "AI-перевод аудио"
$chkTranslate.Checked  = ($cfg_transEnabled -eq "true")
$_fc.Add($chkTranslate)

$xPos += 170
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(50, 20)
$lbl.Text     = "Язык:"
$_fc.Add($lbl)

$xPos += 50
$comboTransLang = [System.Windows.Forms.ComboBox]::new()
$comboTransLang.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboTransLang.Size          = [System.Drawing.Size]::new(60, 25)
$comboTransLang.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboTransLang.Items.AddRange(@("ru", "en", "kk"))
$langIdx = switch ($cfg_transLang) { "en" { 1 } "kk" { 2 } default { 0 } }
$comboTransLang.SelectedIndex = $langIdx
$_fc.Add($comboTransLang)

$xPos += 80
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(55, 20)
$lbl.Text     = "Режим:"
$_fc.Add($lbl)

$xPos += 55
$comboTransMode = [System.Windows.Forms.ComboBox]::new()
$comboTransMode.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboTransMode.Size          = [System.Drawing.Size]::new(130, 25)
$comboTransMode.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboTransMode.Items.AddRange(@("2 дорожки", "Смешать", "Заменить"))
$modeIdx = switch ($cfg_transMode) { "mix" { 1 } "replace" { 2 } default { 0 } }
$comboTransMode.SelectedIndex = $modeIdx
$_fc.Add($comboTransMode)

$xPos += 150
$lbl = [System.Windows.Forms.Label]::new()
$lbl.Location = [System.Drawing.Point]::new($xPos, $yPos)
$lbl.Size     = [System.Drawing.Size]::new(55, 20)
$lbl.Text     = "Голос:"
$_fc.Add($lbl)

$xPos += 55
$comboTransVoice = [System.Windows.Forms.ComboBox]::new()
$comboTransVoice.Location      = [System.Drawing.Point]::new($xPos, $yPos)
$comboTransVoice.Size          = [System.Drawing.Size]::new(90, 25)
$comboTransVoice.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$comboTransVoice.Items.AddRange(@("live", "tts"))
$voiceIdx = if ($cfg_transVoice -eq "tts") { 1 } else { 0 }
$comboTransVoice.SelectedIndex = $voiceIdx
$_fc.Add($comboTransVoice)

# Предупреждение об отсутствии ffmpeg (аналог GPU-проверки в FFmpeg GUI)
$xPos += 95
$lblTransFfmpeg = [System.Windows.Forms.Label]::new()
$lblTransFfmpeg.Location  = [System.Drawing.Point]::new($xPos, $yPos)
$lblTransFfmpeg.AutoSize  = $true
$lblTransFfmpeg.ForeColor = [System.Drawing.Color]::Firebrick
$lblTransFfmpeg.Text      = ""
$_fc.Add($lblTransFfmpeg)

# При включении галочки проверяем ffmpeg и показываем уведомление, если его нет
$chkTranslate.Add_CheckedChanged({
    if ($chkTranslate.Checked -and -not (Test-FfmpegAvailable)) {
        $lblTransFfmpeg.Text = "ffmpeg не найден!"
    } else {
        $lblTransFfmpeg.Text = ""
    }
})
# Стартовая проверка, если перевод уже включён в config.ini
if ($chkTranslate.Checked -and -not (Test-FfmpegAvailable)) {
    $lblTransFfmpeg.Text = "ffmpeg не найден!"
}

# ── 9. Прогресс-бар ───────────────────────────────────────────────────────
$yPos += 30; $xPos = $xPos0
$progressBar = [System.Windows.Forms.ProgressBar]::new()
$progressBar.Location = [System.Drawing.Point]::new($xPos, $yPos)
$progressBar.Size     = [System.Drawing.Size]::new(780, 20)
$progressBar.Minimum  = 0
$progressBar.Maximum  = 100
$progressBar.Value    = 0
$_fc.Add($progressBar)

# ── 10. RichTextBox вывода ────────────────────────────────────────────────
$yPos += 25; $xPos = $xPos0
$richOutput = [System.Windows.Forms.RichTextBox]::new()
$richOutput.Location  = [System.Drawing.Point]::new($xPos, $yPos)
$richOutput.Size      = [System.Drawing.Size]::new(780, 220)
$richOutput.ReadOnly  = $true
$richOutput.Font      = [System.Drawing.Font]::new("Consolas", 9)
$richOutput.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)
$richOutput.ForeColor = [System.Drawing.Color]::White
$_fc.Add($richOutput)

# ── Функции вывода с цветом ───────────────────────────────────────────────
# Пока окно свёрнуто, к контролам НЕ прикасаемся. Запись в них возвращает форму из
# свёрнутого состояния (замерено: с обновлением $progressBar.Value или $form.Text в
# цикле загрузки окно не остаётся свёрнутым, без них — остаётся). WinForms при этом
# считает окно нормальным, а панель задач — свёрнутым, и клик по кнопке в панели
# задач окно уже не возвращает. Строки копим и выливаем при разворачивании.
$global:pendingOutput = New-Object System.Collections.Generic.List[object]

function Test-WindowMinimized {
    if (-not $form) { return $false }
    try { return ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) } catch { return $false }
}

function Append-Output {
    param([string]$Text, [System.Drawing.Color]$Color = [System.Drawing.Color]::White)
    if (Test-WindowMinimized) {
        # Очередь из десятков URL за час копит десятки тысяч строк — держим потолок,
        # выбрасывая самое старое (в RichTextBox всё равно интересен хвост).
        [void]$global:pendingOutput.Add(@{ Text = $Text; Color = $Color })
        if ($global:pendingOutput.Count -gt 2000) { $global:pendingOutput.RemoveRange(0, 1000) }
        return
    }
    $richOutput.SelectionStart  = $richOutput.TextLength
    $richOutput.SelectionLength = 0
    $richOutput.SelectionColor  = $Color
    $richOutput.AppendText($Text + "`n")
    $richOutput.ScrollToCaret()
}

# Прогресс/статус/заголовок — та же защита. -1 означает «не трогать».
# Последнее состояние помним всегда: в свёрнутом окне значения раньше просто
# отбрасывались, и после разворачивания заголовок, статус и прогресс были
# устаревшими — а финальное «Готово», если очередь закончилась свёрнутой,
# терялось совсем. Flush-PendingOutput применяет сохранённое.
$script:lastUi = @{ Percent = -1; Status = $null; Title = $null }
function Set-UiProgress {
    param([int]$Percent = -1, [string]$Status = $null, [string]$Title = $null)
    if ($Percent -ge 0) { $script:lastUi.Percent = $Percent }
    if ($Status)        { $script:lastUi.Status  = $Status }
    if ($Title)         { $script:lastUi.Title   = $Title }
    if (Test-WindowMinimized) { return }
    if ($Percent -ge 0) { $progressBar.Value = [Math]::Min($Percent, 100) }
    if ($Status)        { $lblStatus.Text = $Status }
    if ($Title)         { $form.Text = $Title }
}

# Выливает накопленное после разворачивания окна.
function Flush-PendingOutput {
    # Сначала восстанавливаем прогресс/статус/заголовок — иначе окно после
    # разворачивания показывает состояние на момент сворачивания.
    try {
        if ($script:lastUi.Percent -ge 0) { $progressBar.Value = [Math]::Min($script:lastUi.Percent, 100) }
        if ($script:lastUi.Status)        { $lblStatus.Text = $script:lastUi.Status }
        if ($script:lastUi.Title)         { $form.Text = $script:lastUi.Title }
    } catch {}
    if ($global:pendingOutput.Count -eq 0) { return }
    $items = $global:pendingOutput.ToArray()
    $global:pendingOutput.Clear()
    foreach ($it in $items) {
        $richOutput.SelectionStart  = $richOutput.TextLength
        $richOutput.SelectionLength = 0
        $richOutput.SelectionColor  = $it.Color
        $richOutput.AppendText($it.Text + "`n")
    }
    $richOutput.ScrollToCaret()
}

# ── 11. Статусная строка ──────────────────────────────────────────────────
$yPos += 225; $xPos = $xPos0
$lblStatus = [System.Windows.Forms.Label]::new()
$lblStatus.Location  = [System.Drawing.Point]::new($xPos, $yPos)
$lblStatus.Size      = [System.Drawing.Size]::new(780, 20)
$lblStatus.Text      = "Готов к загрузке"
$lblStatus.ForeColor = [System.Drawing.Color]::Gray
$_fc.Add($lblStatus)

# ── 11b. Команда (поле + кнопка копирования) ─────────────────────────────
$yPos += 22; $xPos = $xPos0
$labelCmd = [System.Windows.Forms.Label]::new()
$labelCmd.Location = [System.Drawing.Point]::new($xPos, $yPos + 2)
$labelCmd.Size     = [System.Drawing.Size]::new(60, 16)
$labelCmd.Text     = "Команда:"
$labelCmd.Font     = [System.Drawing.Font]::new($labelCmd.Font.FontFamily, 8)
$_fc.Add($labelCmd)

$textCommand = [System.Windows.Forms.TextBox]::new()
$textCommand.Location  = [System.Drawing.Point]::new($xPos + 62, $yPos)
$textCommand.Size      = [System.Drawing.Size]::new(718, 20)
$textCommand.ReadOnly  = $true
$textCommand.BackColor = [System.Drawing.Color]::White
$textCommand.Font      = [System.Drawing.Font]::new("Consolas", 8)
$textCommand.Text      = ""
$_fc.Add($textCommand)

# ── Глобальные переменные ─────────────────────────────────────────────────
$global:processRunning  = $false
$global:downloadProcess = $null
# Дочерний процесс AI-перевода (vot-cli-live). Ходит в сеть и раньше выполнялся
# синхронным ReadToEnd/WaitForExit на UI-потоке без таймаута — зависший сервис держал
# окно бессрочно, а Stop его не трогал. Теперь Stop убивает и его.
$global:translateProcess = $null

function Stop-Download {
    param([bool]$silent = $false)
    $global:processRunning = $false
    # НЕ обнуляем $global:downloadProcess и НЕ убиваем чужие yt-dlp — основной цикл
    # должен дождаться нашего процесса (WaitForExit) без NullReferenceException, а
    # массовый Stop-Process убивал бы параллельные загрузки других программ.
    Stop-ProcessTree $global:downloadProcess
    # AI-перевод: убиваем vot-cli-live, иначе Stop не прерывал бы сетевой перевод.
    Stop-ProcessTree $global:translateProcess
    if (-not $silent) {
        Append-Output "Загрузка остановлена" ([System.Drawing.Color]::Yellow)
    }
}

# ── 12. Кнопки ────────────────────────────────────────────────────────────
$yPos += 25; $xPos = $xPos0

$btnStart = [System.Windows.Forms.Button]::new()
$btnStart.Location  = [System.Drawing.Point]::new($xPos, $yPos)
$btnStart.Size      = [System.Drawing.Size]::new(186, 35)
$btnStart.Text      = "Начать загрузку"
$btnStart.BackColor = [System.Drawing.Color]::LightGreen
$btnStart.Font      = [System.Drawing.Font]::new("Microsoft Sans Serif", 10, [System.Drawing.FontStyle]::Bold)
function Convert-TrimSeconds([string]$Time) {
    $seconds = 0.0
    foreach ($unit in $Time.Split(':')) { $seconds = 60 * $seconds + [double]::Parse($unit,[Globalization.CultureInfo]::InvariantCulture) }
    return $seconds
}

$btnStart.Add_Click({
    if ($global:processRunning) { return }

    # Валидация очереди
    if ($global:urlQueue.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show(
            "Добавьте хотя бы один URL в очередь",
            "Ошибка", [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning)
        return
    }

    # Валидация папки: пустое поле → Test-Path '' / New-Item '' падают с сырым .NET-исключением.
    if ([string]::IsNullOrWhiteSpace($textBoxFolder.Text)) {
        [System.Windows.Forms.MessageBox]::Show(
            "Укажите папку для сохранения",
            "Ошибка", [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning)
        return
    }

    $runItems = $global:urlQueue
    if ($null -ne $script:retryIndex) { $runItems = @($global:urlQueue[$script:retryIndex]) }
    $hasList = @($runItems | Where-Object { $_.IsPlaylist }).Count -gt 0
    $badField = $null
    foreach ($box in @($textBoxStart,$textBoxEnd,$textTrimStart,$textTrimEnd)) { $box.BackColor = [Drawing.Color]::White }
    if ($hasList) {
        foreach ($box in @($textBoxStart,$textBoxEnd)) {
            if ($box.Text.Trim() -and $box.Text.Trim() -notmatch '^[1-9][0-9]{0,8}$') { $badField = $box }
        }
        if (!$badField -and $textBoxStart.Text.Trim() -and $textBoxEnd.Text.Trim() -and [int]$textBoxStart.Text -gt [int]$textBoxEnd.Text) { $badField = $textBoxEnd }
    }
    if ($chkTrimStart.Checked -and !(Test-TrimTime $textTrimStart.Text.Trim())) { $badField = $textTrimStart }
    if ($chkTrimEnd.Checked -and !(Test-TrimTime $textTrimEnd.Text.Trim())) { $badField = $textTrimEnd }
    if (!$badField -and $chkTrimEnd.Checked) {
        $fromSec = if ($chkTrimStart.Checked) { Convert-TrimSeconds $textTrimStart.Text.Trim() } else { 0 }
        if ((Convert-TrimSeconds $textTrimEnd.Text.Trim()) -le $fromSec) { $badField = $textTrimEnd }
    }
    if ($badField) {
        if (!$badField.Enabled -and $hasList) { $listBoxQueue.SelectedIndex = $global:urlQueue.IndexOf(@($runItems | Where-Object { $_.IsPlaylist })[0]) }
        $badField.BackColor = [Drawing.Color]::MistyRose
        [void]$badField.Focus()
        Append-Output "Проверьте выделенную границу. Используйте положительные номера и время в формате чч:мм:сс. Конец должен быть позже начала." ([Drawing.Color]::Red)
        return
    }
    # Используем проверенные границы для всей очереди.
    $playlistFrom = if ($hasList) { $textBoxStart.Text.Trim() }
    $playlistTo = if ($hasList) { $textBoxEnd.Text.Trim() }
    $trimActive = $chkTrimStart.Checked -or $chkTrimEnd.Checked
    $tFrom = if ($chkTrimStart.Checked) { $textTrimStart.Text.Trim() } else { '0' }
    $tTo = if ($chkTrimEnd.Checked) { $textTrimEnd.Text.Trim() } else { 'inf' }

    # Проверим совместимость перевода до старта очереди.
    $translateRequested = $chkTranslate.Checked -and @($runItems | Where-Object { !$_.IsPlaylist }).Count -gt 0
    if ($translateRequested) {
        $_qiPre = $comboQuality.SelectedIndex
        $_transWhy = $null
        if ($_qiPre -ge 7)     { $_transWhy = "неприменим к режиму «только субтитры»" }
        elseif ($_qiPre -eq 0) { $_transWhy = "не поддерживается для загрузки только аудио" }
        if ($_transWhy) {
            $_ans = [System.Windows.Forms.MessageBox]::Show(
                "AI-перевод $_transWhy — он будет пропущен для всех URL в очереди.`n`nПродолжить без перевода?",
                "AI-перевод несовместим с режимом",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($_ans -ne [System.Windows.Forms.DialogResult]::Yes) { return }
            $translateRequested = $false
        }
    }

    # Preflight ДО очереди. Раньше отсутствие yt-dlp.exe всплывало сырым
    # Win32Exception из Process.Start уже внутри цикла: MessageBox с текстом
    # «The system cannot find the file specified» и остановленная очередь.
    $_pfErrors = @()
    if (-not (Test-Path -LiteralPath $dlp) -and -not (Get-Command $dlp -ErrorAction SilentlyContinue)) {
        $_pfErrors += "yt-dlp не найден: положите yt-dlp.exe рядом со скриптом или добавьте его в PATH."
    }
    if ($translateRequested) {
        $_votExe = Join-Path $scriptDir "vot-cli-live.exe"
        if (-not (Test-Path -LiteralPath $_votExe) -and -not (Get-Command "vot-cli-live.exe" -ErrorAction SilentlyContinue)) {
            $_pfErrors += "AI-перевод включён, но vot-cli-live.exe не найден рядом со скриптом и в PATH."
        }
        if (-not (Test-FfmpegAvailable)) {
            $_pfErrors += "AI-перевод включён, но ffmpeg не найден (нужен для мержа дорожек)."
        }
        if ($comboTransMode.SelectedIndex -eq 0) {
            $_ffprobeOk = (Test-Path -LiteralPath $ffprobeLocal) -or [bool](Get-Command "ffprobe" -ErrorAction SilentlyContinue)
            if (-not $_ffprobeOk) { $_pfErrors += "Режим «2 дорожки» требует ffprobe (подсчёт аудиодорожек)." }
        }
    }
    if ($_pfErrors.Count -gt 0) {
        [System.Windows.Forms.MessageBox]::Show(($_pfErrors -join "`n"), "Проверка окружения",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return
    }

    $btnPaste.Enabled = $btnAddUrl.Enabled = $textBoxUrl.Enabled = ($null -eq $script:retryIndex)
    $btnStart.Enabled = $false
    $btnStop.Enabled  = $true
    # Очередь нельзя менять во время загрузки — иначе индексы съезжают.
    $btnRemoveUrl.Enabled = $false
    $btnClearQueue.Enabled = $false
    $script:PathLimitWarned = $null
    $global:processRunning = $true
    $richOutput.Clear()
    foreach ($row in $runItems) { $row.Files = @(); Update-QueueRow $row 'ожидает' }
    foreach ($line in Get-StorageReport $textBoxFolder.Text) { Append-Output $line }
    $progressBar.Value = 0
    $lblStatus.Text    = "Загрузка..."

    # Таблицы форматов ($formatPresets/$simpleBest) определены в script scope выше —
    # один источник истины для GUI и для тестов (Quote-WinArg квотирует при отправке).

    # Читаем очередь динамически — новые URL добавленные во время загрузки тоже будут обработаны
    $successCount  = 0
    $failCount     = 0
    # Паритет с COUNT_SKIP в .sh: архивные пропуски не должны выдаваться за загрузки.
    $skipCount     = 0

    try {
        $itemIdx = 0
        while ($itemIdx -lt $runItems.Count -and $global:processRunning) {
            $totalItems  = $runItems.Count
            $queueItem   = $runItems[$itemIdx]
            Update-QueueRow $queueItem 'загрузка'
            $beforeFailures = $failCount
            $retryOnce = $null -ne $script:retryIndex
            $archiveSkipped = $false
            $failure = 'ошибка загрузки'
            $unpackError = $false
            $currentUrl  = $queueItem.Url
            $platform    = $queueItem.Platform
            $itemNum     = $itemIdx + 1

            Set-UiProgress -Percent 0 `
                -Status "Загрузка $itemNum/$totalItems  [$platform]" `
                -Title  "Video Downloader (yt-dlp) v22  [$itemNum/$totalItems]"
            Append-Output ""
            Append-Output "═══ [$itemNum/$totalItems] [$platform]  $currentUrl" ([System.Drawing.Color]::Cyan)

            # Относительный путь резолвим от каталога скрипта. GUI считал его от
            # $PWD процесса, а дочерний yt-dlp запускается с WorkingDirectory =
            # $scriptDir: при запуске из корня репозитория (как в README) GUI
            # создавал одну папку, а файлы уезжали в другую.
            $folder = $textBoxFolder.Text
            if ($folder -and -not [System.IO.Path]::IsPathRooted($folder)) {
                $folder = [System.IO.Path]::Combine($scriptDir, $folder)
            }
            # F12. -LiteralPath: путь с [ ] ? * иначе трактуется как wildcard —
            # Test-Path «не находит» существующий каталог, а создание целит не туда.
            if (-not (Test-Path -LiteralPath $folder)) {
                New-DirLiteral $folder
            }

            # continue_on_error: true → -i (пропускать ошибки), false → --abort-on-error.
            $errFlag = if ($cfg_continueOnErr -eq "false") { "--abort-on-error" } else { "--no-abort-on-error" }
            # У yt-dlp.exe перенаправленный вывод может остаться в ANSI даже с PYTHONIOENCODING.
            $command = @("-c", $errFlag, "-w", "--windows-filenames", "--compat-options", "filename-sanitization",
                         "--encoding", "utf-8") + (Build-NetArgs)
            # F13. Точный handshake вместо поиска по mtime: yt-dlp сам сообщает финальный
            # путь каждого готового файла (after_move — уже после post-processor'ов и move).
            # --print-to-file пишет в наш per-process файл, не смешиваясь с прогрессом.
            # Без этого перевод искал «самый свежий файл в дереве» и мог утащить чужую загрузку.
            # Потребителей манифеста ДВА, как и в .sh:
            #   1) перевод — нужны пути готовых файлов;
            #   2) учёт archive-skip — пустой манифест при включённом архиве означает,
            #      что видео уже скачано и yt-dlp ничего не переместил.
            # Раньше манифест создавался ТОЛЬКО под перевод, поэтому (2) в GUI не
            # работал вовсе: URL, целиком лежащий в архиве, попадал в successCount и
            # печатался как «Готово» — сводка «N/M» завышала число реальных загрузок.
            # $qi нужен ДО манифеста: условие ниже отсекает режим «только субтитры».
            # Раньше присваивание стояло в блоке «Формат» ниже — на первой итерации
            # очереди $qi был $null, «$qi -lt 7» давало $true, и манифест создавался
            # даже для qi 7/8, где archive-skip неприменим.
            $qi          = $comboQuality.SelectedIndex
            $dlManifest = [IO.Path]::GetTempFileName()
            $subManifest = $null
            $audioReport = $null
            if ($qi -lt 7) { $command += "--print-to-file", "after_move:filepath", $dlManifest }
            if ($qi -ge 7 -or $comboSubsVideo.SelectedItem -ne 'off') {
                $subManifest = [IO.Path]::GetTempFileName()
                $command += "--print-to-file", 'before_dl:%(requested_subtitles.:.filepath)#l', $subManifest
            }
            # Архив добавляется ниже — только для реальных загрузок (qi 0..6), НЕ для
            # режима «только субтитры» (qi 7/8): архив хранит ID видео, а не наличие
            # субтитров, иначе субтитры молча пропускаются (F3, паритет с CMD).
            if ([IO.File]::Exists($denoExe)) { $command += "--js-runtimes", "deno:$denoExe" }
            $isPlaylist = $queueItem.IsPlaylist
            switch ($queueItem.Mode) {
                'single' { $command += "--no-playlist" }
                'full' { $command += "--yes-playlist" }
            }
            $translateThis = $translateRequested -and $qi -ge 1 -and $qi -le 6 -and -not $isPlaylist
            $translateThis = $translateThis -and !$trimActive -and $comboSponsorblock.SelectedItem -ne "remove"
            $stagedArchive = $null
            $tpl = if ($isPlaylist) { $cfg_plTemplate } else { $cfg_template }
            $tpl = $tpl -replace '/', '\'
            # Лимит MAX_PATH: проставляем принудительно, потому что длина полей
            # %(title)s/%(playlist)s заранее неизвестна, а ini может задать шаблон без лимитов.
            $variant = if ($qi -eq 0) { "-audio-$($comboAudioFormat.SelectedItem)" } else { '' }
            if ($trimActive) {
                $lo = $tFrom.Replace(':','_')
                $hi = $tTo.Replace(':','_')
                $variant += "-$lo-$hi"
            }
            if ($variant) { $tpl = $tpl -replace '(\.[^.]+)$', ($variant + '$1') }
            $tpl = Limit-OutputTemplate $folder $tpl
            if ($tpl.Contains('%(file_identity)')) {
                $command += @('--parse-metadata', 'id:%(file_identity)s', '--replace-in-metadata', 'file_identity', '_', '__',
                             '--replace-in-metadata', 'file_identity', '([A-Z])', '_\1', '--replace-in-metadata', 'file_identity', '^', 'v')
            }
            $command += "-o", "$folder\$tpl"

            # Прокси: используем переменные окружения вместо --proxy,
            # чтобы пароль не попадал в Get-Process | CommandLine.
            $proxyEnvVal = $null
            if (([string]$comboProxyType.SelectedItem -ne "нет") -and -not [string]::IsNullOrWhiteSpace($textProxyHost.Text)) {
                $proxyEnvVal = Join-ProxyUrl ([string]$comboProxyType.SelectedItem) $textProxyHost.Text `
                    $textProxyPort.Text $textProxyUser.Text $textProxyPass.Text
            }

            # Cookies
            switch ($comboCookies.SelectedIndex) {
                1 { $command += "--cookies-from-browser", $comboCookieBrowser.SelectedItem }
                2 {
                    if (-not [string]::IsNullOrWhiteSpace($textBoxCookieFile.Text)) {
                        $cookiePath = $textBoxCookieFile.Text
                        if (-not [System.IO.Path]::IsPathRooted($cookiePath)) { $cookiePath = Join-Path $scriptDir $cookiePath }
                        # F12. -LiteralPath: имя cookie-файла с [ ] ? * иначе — wildcard.
                        if (Test-Path -LiteralPath $cookiePath) {
                            $command += "--cookies", $cookiePath
                        } else {
                            Append-Output "WARN: cookie-файл не найден: $cookiePath" ([System.Drawing.Color]::Yellow)
                        }
                    }
                }
            }

            # Формат ($qi присвоен выше — до создания манифеста)
            $selectedFmt = $comboFormat.SelectedItem
            # auto: для YouTube -> avc1_best, для остальных платформ -> простой best[height<=N]
            $effectiveFmt = $selectedFmt
            if ($selectedFmt -eq "auto") {
                if ($platform -eq "YouTube") {
                    $effectiveFmt = "avc1_best"
                } else {
                    # $simpleBest — в script scope выше (один источник истины).
                    if ($qi -ge 0 -and $qi -le 6) {
                        $command += "-f", $simpleBest[$qi]
                    }
                    $effectiveFmt = ""  # отметка: уже добавили
                }
            }
            switch ($qi) {
                { $_ -ge 0 -and $_ -le 6 } {
                    if ($effectiveFmt) {
                        $command += "-f", $formatPresets[$effectiveFmt][$qi]
                    }
                }
                # F31. --write-subs запрашивает авторские субтитры, --write-auto-subs
                # оставляет автоматические как fallback. Раньше слался только auto-флаг —
                # авторские (обычно точнее) молча пропадали, хотя пункт меню называется
                # «Только субтитры», а не «только автоматические». Язык — из пункта меню
                # (RU/EN — осознанный выбор пользователя), формат — из конфига.
                7 { $command += "--write-subs", "--write-auto-subs", "--sub-langs", "ru", "--sub-format", $cfg_subFormat, "--skip-download" }
                8 { $command += "--write-subs", "--write-auto-subs", "--sub-langs", "en", "--sub-format", $cfg_subFormat, "--skip-download" }
            }

            # Аудио-формат: только для «Только аудио» (qi=0) и явного mp3/m4a/opus.
            if ($qi -eq 0) {
                $command += "--extract-audio", "--audio-quality", "0"
                if ($comboAudioFormat.SelectedItem -ne "best") {
                    $command += "--audio-format", $comboAudioFormat.SelectedItem
                }
            }
            # SponsorBlock и субтитры-с-видео: только для реальных загрузок (qi 0..6),
            # НЕ для режима «только субтитры» (qi 7/8).
            if ($qi -ge 0 -and $qi -le 6) {
                # Архив загруженного (паритет с .sh/CMD): только для реальных загрузок.
                if ($cfg_useArchive -eq "true" -and !$retryOnce) {
                    $archivePath = if ([IO.Path]::IsPathRooted($cfg_archiveFile)) { $cfg_archiveFile } else { Join-Path $folder $cfg_archiveFile }
                    $archivePath += $variant
                    if ($translateThis -or $qi -eq 0) {
                        $stagedArchive = [IO.Path]::GetTempFileName()
                        if (Test-Path -LiteralPath $archivePath -PathType Leaf) { [IO.File]::Copy($archivePath, $stagedArchive, $true) }
                    }
                    $command += "--download-archive", $(if ($stagedArchive) { $stagedArchive } else { $archivePath })
                }
                # Метаданные и главы источника (архивная ценность; без глав — no-op).
                $command += "--embed-metadata", "--embed-chapters"
                switch ($comboSponsorblock.SelectedItem) {
                    "mark"   { $command += "--sponsorblock-mark", "all" }
                    "remove" { $command += "--sponsorblock-remove", "all" }
                }
                $subMode = $comboSubsVideo.SelectedItem
                if ($subMode -ne 'off' -and $trimActive) {
                    Append-Output 'Субтитры относятся к полной записи. Сохраняю их отдельно без встраивания в фрагмент.' ([Drawing.Color]::Yellow)
                    $subMode = 'sidecar'
                }
                switch ($subMode) {
                    "sidecar" { $command += "--write-subs", "--write-auto-subs", "--sub-langs", $cfg_subLang }
                    "embed"   { $command += "--write-subs", "--write-auto-subs", "--sub-langs", $cfg_subLang, "--embed-subs" }
                }
            }

            if ($isPlaylist) {
                if ($playlistFrom) { $command += "--playlist-start", $playlistFrom }
                if ($playlistTo) { $command += "--playlist-end", $playlistTo }
            }

            if ($trimActive) {
                if ($qi -ge 7) { Append-Output 'Субтитры относятся к полной записи, без обрезки.' ([Drawing.Color]::Yellow) }
                $command += "--download-sections", "*${tFrom}-${tTo}"
                if ($chkForceKf.Checked) { $command += "--force-keyframes-at-cuts" }
            }

            # F30. '--' закрывает список опций: всё дальше yt-dlp обязан трактовать как
            # позиционный URL, даже если строка начинается с дефиса. Вместе с валидацией
            # ввода это второй барьер против исполнения опции вместо загрузки.
            if ($qi -eq 0) {
                $audioReport = [IO.Path]::GetTempFileName()
                $command += '--print-to-file', "after_move:%(extractor_key)s`t%(id)s`t%(filepath)s", $audioReport
            }
            $command += "--"
            # URL — сырой; Quote-WinArg сам решит, нужны ли кавычки (& ? = и пр. — литералы).
            $command += $currentUrl

            # Строку для показа и для Arguments собираем ЕДИНЫМ квотером (Join-WinArgs).
            $cmdLine = Join-WinArgs $command
            # Запись в контрол свёрнутого окна вытаскивает форму из свёрнутого
            # состояния, после чего WinForms и панель задач расходятся во мнении
            # о ней и кнопка на панели перестаёт разворачивать окно.
            if (-not (Test-WindowMinimized)) { $textCommand.Text = "$dlp $cmdLine" }
            Append-Output "Команда: $dlp $cmdLine" ([System.Drawing.Color]::DimGray)

            # Запуск процесса
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName               = $dlp
            $psi.Arguments              = $cmdLine
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError  = $true
            $psi.UseShellExecute        = $false
            $psi.CreateNoWindow         = $true
            $psi.WorkingDirectory       = $scriptDir
            $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
            $psi.StandardErrorEncoding  = [System.Text.Encoding]::UTF8
            $psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8"
            if ($proxyEnvVal) {
                $psi.EnvironmentVariables["HTTP_PROXY"]  = $proxyEnvVal
                $psi.EnvironmentVariables["HTTPS_PROXY"] = $proxyEnvVal
                $psi.EnvironmentVariables["ALL_PROXY"]   = $proxyEnvVal
            }

            $global:downloadProcess = New-Object System.Diagnostics.Process
            $global:downloadProcess.StartInfo        = $psi
            $global:downloadProcess.EnableRaisingEvents = $true

            $stdoutQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()
            $stderrQueue = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()

            $evtOut = Register-ObjectEvent -InputObject $global:downloadProcess -EventName OutputDataReceived -Action {
                if (-not [string]::IsNullOrEmpty($EventArgs.Data)) {
                    $Event.MessageData.Enqueue($EventArgs.Data)
                }
            } -MessageData $stdoutQueue

            $evtErr = Register-ObjectEvent -InputObject $global:downloadProcess -EventName ErrorDataReceived -Action {
                if (-not [string]::IsNullOrEmpty($EventArgs.Data)) {
                    $Event.MessageData.Enqueue($EventArgs.Data)
                }
            } -MessageData $stderrQueue

            $global:downloadProcess.Start() | Out-Null
            $global:downloadProcess.BeginOutputReadLine()
            $global:downloadProcess.BeginErrorReadLine()

            while (-not $global:downloadProcess.HasExited -and $global:processRunning) {
                [System.Windows.Forms.Application]::DoEvents()
                $line = $null
                while ($stdoutQueue.TryDequeue([ref]$line)) {
                    if ($line -match '\[download\]\s+(\d+\.?\d*)%') {
                        $pct = [int][math]::Floor([double]$Matches[1])
                        Set-UiProgress -Percent $pct `
                            -Status "Загрузка $itemNum/$totalItems  [$platform]  $pct%" `
                            -Title  "Video Downloader (yt-dlp) v22  [$itemNum/$totalItems]  $pct%"
                    } elseif ($line -match '\[download\] Destination:') {
                        Append-Output $line ([System.Drawing.Color]::LightGreen)
                    } elseif ($line -match '\[Merger\]|\[info\].*Merging') {
                        Append-Output $line ([System.Drawing.Color]::Cyan)
                    } elseif (-not [string]::IsNullOrWhiteSpace($line)) {
                        Append-Output $line
                    }
                }
                while ($stderrQueue.TryDequeue([ref]$line)) {
                    if ($line -match 'extract|unpack|\.dll|PyInstaller') { $unpackError = $true }
                    if ($line -match 'WARNING|ERROR') {
                        Append-Output $line ([System.Drawing.Color]::Yellow)
                    }
                }
                # Пауза с прокачкой очереди сообщений вместо сплошного Start-Sleep:
                # раньше UI-поток замолкал на 100 мс подряд, и команды окна (свернуть,
                # восстановить, перерисовать) обрабатывались рывками. Суммарная задержка
                # та же, но окно остаётся отзывчивым.
                for ($_pump = 0; $_pump -lt 10; $_pump++) {
                    [System.Windows.Forms.Application]::DoEvents()
                    [System.Threading.Thread]::Sleep(10)
                }
            }

            # WaitForExit() гарантирует, что все OutputDataReceived события успели
            # отработать (иначе последние строки yt-dlp могут остаться в очереди).
            # Stop-Download мог убить процесс, но НЕ обнуляет ссылку — guard на всякий случай.
            $proc = $global:downloadProcess
            $exitCode = -1
            if ($proc) { $proc.WaitForExit(); $exitCode = $proc.ExitCode }
            $line = $null
            while ($stdoutQueue.TryDequeue([ref]$line)) {
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    Append-Output $line
                }
            }
            while ($stderrQueue.TryDequeue([ref]$line)) {
                if ($line -match 'extract|unpack|\.dll|PyInstaller') { $unpackError = $true }
                    if ($line -match 'WARNING|ERROR') {
                    Append-Output $line ([System.Drawing.Color]::Yellow)
                }
            }

            # Снимаем подписки OutputDataReceived/ErrorDataReceived (2 на URL) и Dispose,
            # иначе они накапливаются между загрузками (утечка). Зануляем ссылки: чтобы
            # finally не трогал уже снятые подписки, а уцелевшие (при исключении на след.
            # итерации до Register-ObjectEvent) не осиротели (F: event/handle-leak).
            if ($evtOut) { Unregister-Event -SourceIdentifier $evtOut.Name -ErrorAction SilentlyContinue; $evtOut | Remove-Job -Force -ErrorAction SilentlyContinue; $evtOut = $null }
            if ($evtErr) { Unregister-Event -SourceIdentifier $evtErr.Name -ErrorAction SilentlyContinue; $evtErr | Remove-Job -Force -ErrorAction SilentlyContinue; $evtErr = $null }
            # Process освобождаем — иначе Win32-хендлы текут по всей очереди. Ссылку НЕ
            # обнуляем (Stop-Download полагается на неё для WaitForExit без NullRef — F5).
            if ($global:downloadProcess) { $global:downloadProcess.Dispose() }

            # Код 101 — штатная остановка yt-dlp (DownloadCancelled: --max-downloads,
            # --break-on-existing, --break-on-reject из внешнего конфига yt-dlp), а не
            # провал: дальше та же логика «Готово/пропуск по манифесту», что и при 0.
            # Паритет с download_url/download_batch в .sh. Stop-ProcessTree даёт 1, не 101.
            $queueItem.Files = @(Get-ManifestLines $dlManifest | Where-Object { [IO.File]::Exists($_) -and (Get-Item -LiteralPath $_).Length })
            if ($subManifest) {
                $subs = @(Get-ManifestLines $subManifest | Where-Object { [IO.File]::Exists($_) -and (Get-Item -LiteralPath $_).Length })
                $queueItem.Files += $subs
                if ($qi -ge 7 -and !$subs.Count -and $exitCode -in 0,101) {
                    $failure = 'нет титров'
                    Append-Output 'Нет субтитров для выбранного языка.' ([Drawing.Color]::Yellow)
                    $exitCode = 1
                }
            }
            if ($audioReport -and $global:processRunning) {
                $audioEntries = @()
                foreach ($row in Get-ManifestLines $audioReport) {
                    $provider, $id, $path = $row -split "`t",3
                    if (!(Test-AudioResult $path $comboAudioFormat.SelectedItem)) {
                        $exitCode = 1
                        $failure = 'нет аудио'
                        continue
                    }
                    $audioEntries += "$($provider.ToLowerInvariant()) $id"
                }
                if ($stagedArchive -and $audioEntries.Count) {
                    try { Add-ArchiveEntries $archivePath $audioEntries }
                    catch { $failure = 'ошибка архива'; $exitCode = 1; Append-Output "$_" ([Drawing.Color]::Red) }
                }
            }
            if ($exitCode -eq 0 -or $exitCode -eq 101) {
                Set-UiProgress -Percent 100
                if ($exitCode -eq 101) {
                    Append-Output "yt-dlp остановил загрузку штатно (код 101: --max-downloads/--break-on-*)." ([System.Drawing.Color]::Yellow)
                }

                # Архив включён, yt-dlp отработал успешно, но не переместил ни одного
                # файла (пустой манифест) → видео уже было в архиве. Это ПРОПУСК, а не
                # загрузка. Контракт дословно как у .sh (там это `return 2`): на пропуске
                # перевод не запускается, потому что переводить нечего.
                $archiveSkipped = $false
            if ($dlManifest -and !$retryOnce -and $cfg_useArchive -eq "true" -and $qi -lt 7 -and (Test-Path -LiteralPath $dlManifest)) {
                    $archiveSkipped = (@(Get-ManifestLines $dlManifest |
                                         Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count -eq 0) -and ($qi -ne 0 -or ([IO.File]::Exists($archivePath) -and (Get-Item -LiteralPath $archivePath).Length -gt 0))
                }

                if ($archiveSkipped) {
                Update-QueueRow $queueItem 'в архиве'
                $skipCount++
                    Append-Output "Пропущено (уже в архиве): [$platform]  $currentUrl" ([System.Drawing.Color]::Yellow)
                } elseif (!$queueItem.Files.Count -or ($qi -eq 0 -and !$audioEntries.Count)) {
                    $failure = if ($qi -eq 0) { 'нет аудио' } else { 'файл не получен' }
                    $failCount++
                    Append-Output $failure ([Drawing.Color]::Red)
                } else {
                if ($retryOnce) { foreach ($file in $queueItem.Files) { Append-Output "Файл: $file" } }

                # F1/F2: явное сообщение, если перевод включён, но неприменим к режиму.
                # vot переводит по URL: audio нет видео для мержа; плейлист нет URL на
                # каждое видео; trim/SponsorBlock remove рассинхронизируют дорожку.
                if ($translateRequested) {
                    $translateSkip = $null
                    if ($qi -eq 0) { $translateSkip = "не поддерживается для загрузки только аудио" }
                    elseif ($qi -ge 7) { $translateSkip = "неприменим к режиму «только субтитры»" }
                    elseif ($isPlaylist) { $translateSkip = "недоступен для плейлистов (vot переводит по одному URL)" }
                    elseif ($trimActive) { $translateSkip = "рассинхронизируется с обрезкой ролика (--download-sections)" }
                    elseif ($comboSponsorblock.SelectedItem -eq "remove") { $translateSkip = "рассинхронизируется со SponsorBlock remove" }
                    if ($translateSkip) { Append-Output "AI-перевод отключён: $translateSkip." ([System.Drawing.Color]::Yellow) }
                }

                # AI-перевод: только видео-качество (qi 1..6) и совместимый режим (см. выше).
                if ($translateThis) {
                    Update-QueueRow $queueItem 'перевод'
                    Set-UiProgress -Status "AI-перевод $itemNum/$totalItems..."
                    Append-Output "Получение AI-перевода..." ([System.Drawing.Color]::Cyan)

                    # F14 (паритет с .sh). Запрошенный перевод, применимый к режиму, обязан
                    # ЛИБО дать переведённый файл, ЛИБО быть засчитан как ошибка. Иначе провал
                    # перевода (нет зависимостей, vot без результата, ошибка мержа) тонет:
                    # загрузка ++successCount, а сводка рапортует чистый успех, ничего не переведя.
                    $translateOk = $false

                    $transLang      = $comboTransLang.SelectedItem
                    $transVoice     = $comboTransVoice.SelectedItem
                    $transModeNames = @("dual_track", "mix", "replace")
                    $transMode      = $transModeNames[$comboTransMode.SelectedIndex]

                    $hasDeps = $true
                    $votBin  = $null
                    $votExe  = Join-Path $scriptDir "vot-cli-live.exe"
                    # Ищем именно .exe. Get-Command "vot-cli-live" находит и .cmd-шим,
                    # который кладёт npm, но CreateProcess при UseShellExecute=$false
                    # дописывает к имени только .exe — запуск падал Win32Exception,
                    # исключение вылетало из цикла по URL, остаток очереди не
                    # обрабатывался, а провал перевода не попадал в failCount.
                    if (Test-Path -LiteralPath $votExe) {
                        $votBin = $votExe
                    } else {
                        $votCmd = Get-Command "vot-cli-live.exe" -ErrorAction SilentlyContinue
                        if ($votCmd) { $votBin = $votCmd.Source }
                    }
                    if (-not $votBin) {
                        $votAny = Get-Command "vot-cli-live" -ErrorAction SilentlyContinue
                        if ($votAny) {
                            Append-Output "vot-cli-live найден как $($votAny.Source), но это не .exe — запустить его напрямую нельзя. Положите vot-cli-live.exe рядом со скриптом." ([System.Drawing.Color]::Red)
                        } else {
                            Append-Output "vot-cli-live не найден. Положите vot-cli-live.exe рядом со скриптом." ([System.Drawing.Color]::Red)
                        }
                        $hasDeps = $false
                    }
                    if (-not (Test-FfmpegAvailable)) {
                        Append-Output "ffmpeg не найден. Положите ffmpeg.exe рядом со скриптом или установите: https://ffmpeg.org" ([System.Drawing.Color]::Red)
                        $hasDeps = $false
                    }
                    # F9. dual_track определяет индекс дорожки перевода через ffprobe
                    # (число оригинальных дорожек). Без него индекс молча стал бы 1 — на
                    # файле с 2+ дорожками перевод сел бы на неверный индекс/кодек.
                    if ($transMode -eq 'dual_track') {
                        $ffprobeOk = (Test-Path -LiteralPath $ffprobeLocal) -or [bool](Get-Command "ffprobe" -ErrorAction SilentlyContinue)
                        if (-not $ffprobeOk) {
                            Append-Output "Режим «2 дорожки» требует ffprobe (подсчёт аудиодорожек). Положите ffprobe.exe рядом со скриптом или установите ffmpeg с ffprobe." ([System.Drawing.Color]::Red)
                            $hasDeps = $false
                        }
                    }

                    if ($hasDeps) {
                        $tempDir = Join-Path $env:TEMP "yt-dlp-translate-$(Get-Random)"
                        New-DirLiteral $tempDir

                        # NODE_TLS_REJECT_UNAUTHORIZED=0 нужен только vot-cli-live (внутренний
                        # node.js процесс ходит к translate-сервису с самоподписанным сертификатом).
                        # Передаём env только в дочерний процесс через ProcessStartInfo, чтобы
                        # переменная не висела на PowerShell-процессе и не влияла на параллельный
                        # код (Invoke-RestMethod при проверке обновлений, и т.п.).
                        $votPsi = New-Object System.Diagnostics.ProcessStartInfo
                        $votPsi.FileName               = $votBin
                        $votPsi.RedirectStandardOutput = $true
                        $votPsi.RedirectStandardError  = $true
                        $votPsi.UseShellExecute        = $false
                        $votPsi.CreateNoWindow         = $true
                        $votPsi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
                        $votPsi.StandardErrorEncoding  = [System.Text.Encoding]::UTF8
                        Append-Output "WARN: TLS-проверка отключена для AI-перевода (vot-cli-live) — риск MITM." ([System.Drawing.Color]::Yellow)
                        $votPsi.EnvironmentVariables["NODE_TLS_REJECT_UNAUTHORIZED"] = "0"
                        # Перевод тоже должен ходить через proxy (как и загрузка), иначе
                        # vot-cli-live стучится напрямую и падает там, где доступ только через прокси.
                        if ($proxyEnvVal) {
                            $votPsi.EnvironmentVariables["HTTP_PROXY"]  = $proxyEnvVal
                            $votPsi.EnvironmentVariables["HTTPS_PROXY"] = $proxyEnvVal
                            $votPsi.EnvironmentVariables["ALL_PROXY"]   = $proxyEnvVal
                        }
                        # Quoting: тот же единый квотер, что и для yt-dlp (--output/--reslang
                        # с пробелами в пути, URL со спецсимволами) — CommandLineToArgvW-корректно.
                        $votArgs = @("--output=$tempDir", "--voice-style=$transVoice", "--reslang=$transLang", $currentUrl)
                        $votPsi.Arguments = Join-WinArgs $votArgs
                        # try/catch: сбой ЗАПУСКА vot — это провал перевода одного
                        # URL, а не авария всей очереди. Раньше Win32Exception вылетал
                        # из цикла, остаток URL не обрабатывался, а $tempDir и манифест
                        # оставались в %TEMP%.
                        $votProc = $null
                        try {
                            $votProc = [System.Diagnostics.Process]::Start($votPsi)
                        } catch {
                            Append-Output "AI-перевод: не удалось запустить $votBin — $($_.Exception.Message)" ([System.Drawing.Color]::Red)
                        }
                        if ($null -eq $votProc) {
                            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
                            $hasDeps = $false
                        }
                        if ($votProc) {
                        $global:translateProcess = $votProc
                        # Оба потока читаем асинхронно: последовательный ReadToEnd по одному
                        # пайпу блокирует до его закрытия (т.е. до выхода vot), а при сетевом
                        # висе — бессрочно; плюс deadlock, если переполнится второй буфер.
                        $outTask = $votProc.StandardOutput.ReadToEndAsync()
                        $errTask = $votProc.StandardError.ReadToEndAsync()
                        # Ждём с прокачкой message-loop (DoEvents), чтобы окно не висело и Stop
                        # оставался кликабельным. Отмена (processRunning=false) и потолок времени
                        # убивают vot — иначе зависший перевод держал бы GUI бессрочно.
                        $_votTimeoutMs = [long]$cfg_transTimeout * 1000
                        $_votSw = [System.Diagnostics.Stopwatch]::StartNew()
                        $_votAborted = $false   # F8: отмена (Stop) или таймаут — vot не завершился сам
                        while (-not $votProc.HasExited) {
                            [System.Windows.Forms.Application]::DoEvents()
                            if (-not $global:processRunning) { Stop-ProcessTree $votProc; $_votAborted = $true; break }
                            if ($_votTimeoutMs -gt 0 -and $_votSw.ElapsedMilliseconds -gt $_votTimeoutMs) {
                                Stop-ProcessTree $votProc
                                $_votAborted = $true
                                Append-Output "AI-перевод: превышен таймаут vot-cli-live — прервано." ([System.Drawing.Color]::Red)
                                break
                            }
                            # DoEvents, а не голый Start-Sleep: иначе окно на время
                            # перевода (минуты) не отвечает и Stop некликабелен.
                            for ($_pump = 0; $_pump -lt 15; $_pump++) {
                                [System.Windows.Forms.Application]::DoEvents()
                                Start-Sleep -Milliseconds 10
                            }
                        }
                        # F8. Сохраняем exit code ДО Dispose (после Dispose обращение к
                        # ExitCode бросает исключение).
                        $votExit = Complete-TranslationProcess $votProc $outTask $errTask
                        $global:translateProcess = $null

                        # F8. Наличие .mp3 больше не «достаточно»: частичный/пустой файл от
                        # неуспешного, отменённого или убитого по таймауту vot не должен
                        # уходить в ffmpeg и выдаваться за успех. Требуем чистый выход
                        # (не прерван, код 0) и непустой файл.
                        $transFile = $null
                        if (-not $_votAborted -and $votExit -eq 0) {
                            $transFile = Get-TranslationFile $tempDir
                        } else {
                            Append-Output "AI-перевод: vot-cli-live не завершился успешно (код $votExit) — перевод пропущен." ([System.Drawing.Color]::Red)
                        }

                        if ($transFile) {
                            # F13. Источник пути — манифест самого yt-dlp, а не «самый свежий
                            # файл в дереве»: тот мог принадлежать параллельному процессу.
                            # Манифест может содержать и не-медиа результаты (sidecar-субтитры).
                            $latestVideo = $null
                            $reported = @(Get-ManifestMedia $dlManifest)
                            if ($reported.Count -gt 0) { $latestVideo = Get-Item -LiteralPath $reported[0] }
                            if ($latestVideo) {
                                # Сохраняем исходное расширение: -c:v copy VP9/AV1 в mp4 может упасть.
                                $mergeDir = Join-Path $latestVideo.DirectoryName ('.yt-' + [Guid]::NewGuid().ToString('N').Substring(0, 16))
                                try {
                                    $null = [IO.Directory]::CreateDirectory($mergeDir)
                                    $outputFile = Join-Path $mergeDir ("result" + $latestVideo.Extension)
                                    Append-Output "Мерж аудиодорожек ($transMode)..." ([System.Drawing.Color]::Cyan)
                                    # WebM-контейнер не принимает AAC → для .webm кодируем перевод в libopus.
                                    $mergeACodec = if ($latestVideo.Extension -eq ".webm") { "libopus" } else { "aac" }
                                    # `-map 0:a` переносит ВСЕ оригинальные дорожки, поэтому индекс
                                    # перевода равен их числу, а не единице: при двух оригиналах
                                    # metadata для a:1 села бы на второй оригинал, а сам перевод
                                    # (a:2) остался бы без языка и названия.
                                    $origACount = 1
                                    try {
                                        $probe = @(& $ffprobeBin -v error -select_streams a `
                                            -show_entries stream=index -of csv=p=0 $latestVideo.FullName 2>$null |
                                            Where-Object { $_ -match '\S' })
                                        if ($LASTEXITCODE -eq 0) { $origACount = $probe.Count }
                                } catch {
                                    if ($transMode -eq 'mix') {
                                        $streams = & $ffmpegBin -nostdin -hide_banner -i $latestVideo.FullName 2>&1 | Out-String
                                        if ($streams -match 'Stream #' -and $streams -notmatch ': Audio: ') { $origACount = 0 }
                                    }
                                }
                                    # F4: -map 0:s? -map 0:t? + -c:s copy сохраняют субтитры/вложения
                                    # исходника — иначе встроенные субтитры исчезают после мержа перевода.
                                    $origLang3  = ConvertTo-Iso6392 $cfg_transOrigLang
                                    $transLang3 = ConvertTo-Iso6392 $transLang
                                    if ($transMode -eq 'mix') {
                                        $balance = @(Show-MixPreview $latestVideo.FullName $transFile.FullName $mergeDir ($origACount -gt 0))
                                        if (!$balance.Count) { throw 'Сведение отменено, оригинал сохранён.' }
                                        $cfg_transOrigVol, $cfg_transTransVol = $balance
                                    $mixFilter = "[0:a]volume=$cfg_transOrigVol[a0];[1:a]volume=$cfg_transTransVol[a1];[a0][a1]amix=inputs=2:duration=longest:normalize=0[aout]"
                                    if (!$origACount) {
                                        Append-Output 'В видео нет звука. Использую только перевод.' ([Drawing.Color]::Yellow)
                                        $mixFilter = "[1:a]volume=$cfg_transTransVol[aout]"
                                    }
                                    }
                                    $ffArgs = switch ($transMode) {
                                        "dual_track" { @("-y", "-i", $latestVideo.FullName, "-i", $transFile.FullName,
                                                         "-map", "0:v", "-map", "0:a?", "-map", "1:a", "-map", "0:s?", "-map", "0:t?",
                                                         "-c:v", "copy", "-c:a", "copy",
                                                         "-c:a:$origACount", $mergeACodec, "-b:a:$origACount", "192k", "-c:s", "copy",
                                                         "-metadata:s:a:0", "language=$origLang3",
                                                         "-metadata:s:a:0", "title=Original",
                                                         "-metadata:s:a:0", "handler_name=Original",
                                                         "-metadata:s:a:$origACount", "language=$transLang3",
                                                         "-metadata:s:a:$origACount", "title=AI Translation",
                                                         "-metadata:s:a:$origACount", "handler_name=AI Translation",
                                                         "-disposition:a:0", "default", $outputFile) }
                                        "replace"    { @("-y", "-i", $latestVideo.FullName, "-i", $transFile.FullName,
                                                         "-map", "0:v", "-map", "1:a", "-map", "0:s?", "-map", "0:t?",
                                                         "-c:v", "copy", "-c:a", $mergeACodec, "-b:a", "192k", "-c:s", "copy",
                                                         "-metadata:s:a:0", "language=$transLang3",
                                                         "-metadata:s:a:0", "title=AI Translation",
                                                         "-metadata:s:a:0", "handler_name=AI Translation", $outputFile) }
                                        "mix"        { @("-y", "-i", $latestVideo.FullName, "-i", $transFile.FullName,
                                        "-filter_complex", $mixFilter,
                                                         "-map", "0:v", "-map", "[aout]", "-map", "0:s?", "-map", "0:t?",
                                                         "-c:v", "copy", "-c:a", $mergeACodec, "-b:a", "192k", "-c:s", "copy",
                                                         "-metadata:s:a:0", "language=$transLang3",
                                                         "-metadata:s:a:0", "title=AI Translation",
                                                         "-metadata:s:a:0", "handler_name=AI Translation", $outputFile) }
                                    }
                                $mergeErrors = & $ffmpegBin -nostdin -xerror -v error @ffArgs 2>&1
                                if ($LASTEXITCODE -eq 0 -and [IO.File]::Exists($outputFile) -and (Get-Item -LiteralPath $outputFile).Length -gt 0) {
                                        # F4/F12. Rename проверяем и целим по -LiteralPath: имя
                                        # видео с [ ] ? * (частые в заголовках YouTube) иначе
                                        # трактуется как wildcard, и «успех» рапортуется без
                                        # реальной замены оригинала.
                                        $moved = $false
                                        try {
                                            if ($cfg_keepOriginal -eq 'true') {
                                                $kept = Join-Path $latestVideo.DirectoryName ($latestVideo.BaseName + '_translated' + $latestVideo.Extension)
                                                [IO.File]::Move($outputFile, $kept)
                                                $queueItem.Files += $kept
                                                Append-Output "Оригинал: $($latestVideo.FullName)`nПеревод: $kept" ([System.Drawing.Color]::LightGreen)
                                            } else {
                                        [IO.File]::Replace($outputFile,$latestVideo.FullName,"$outputFile.bak")
                                            }
                                            $moved = $true
                                        } catch {
                                            Append-Output "Не удалось заменить оригинал переведённым файлом: $_" ([System.Drawing.Color]::Red)
                                        }
                                        if ($moved) {
                                            Append-Output "Перевод добавлен!" ([System.Drawing.Color]::LightGreen)
                                            $translateOk = $true
                                        } else {
                                            Remove-Item -LiteralPath $outputFile -Force -ErrorAction SilentlyContinue
                                        }
                                    } else {
                                        Remove-Item -LiteralPath $outputFile -Force -ErrorAction SilentlyContinue
                                    if ($mergeErrors) { Append-Output ($mergeErrors -join "`n") ([Drawing.Color]::Red) }
                                        Append-Output "Ошибка мержа аудиодорожек — оригинал сохранён" ([System.Drawing.Color]::Red)
                                    }
                                } catch {
                                    Append-Output "AI-перевод: $_" ([System.Drawing.Color]::Red)
                                } finally {
                                    Remove-Item -LiteralPath $mergeDir -Recurse -Force -ErrorAction SilentlyContinue
                                }
                            } else {
                                # F14. Запрошенный перевод без результата — ошибка, а не заметка:
                                # иначе GUI отрапортует общий успех, ничего не переведя.
                                Append-Output "Ошибка: yt-dlp не сообщил ни одного медиафайла — переводить нечего" ([System.Drawing.Color]::Red)
                            }
                        } else {
                            Append-Output "Не удалось получить перевод" ([System.Drawing.Color]::Yellow)
                        }
                        # -LiteralPath, как и у соседних удалений: в %TEMP% с '[' или ']'
                        # в пути (имя учётной записи, подстановка переменной) -Path
                        # трактует путь как маску, ничего не находит, и каталог с
                        # переводом остаётся лежать в %TEMP% после каждого ролика.
                        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
                    }
                    } # конец ветки «vot запустился»
                    if (-not $translateOk -and $global:processRunning) {
                        $failure = 'оригинал без перевода'
                        $failCount++
                        Append-Output "AI-перевод не выполнен, оригинал сохранён." ([Drawing.Color]::Red)
                    }
                    if ($translateOk -and $stagedArchive) {
                        try {
                            Add-ArchiveEntries $archivePath @(Get-ManifestLines $stagedArchive)
                        } catch {
                            $failure = 'ошибка архива'
                            $failCount++
                            Append-Output "Не удалось обновить архив загрузок: $_" ([System.Drawing.Color]::Red)
                        }
                    }
                }
                } # конец ветки «реальная загрузка» (не archive-skip)
            } elseif ($global:processRunning) {
                $failCount++
                Append-Output "Ошибка: [$platform]  $currentUrl" ([System.Drawing.Color]::Red)
                if ($unpackError) {
                    Append-Output "При ошибке распаковки проверьте TEMP=$([IO.Path]::GetTempPath()) и папку $folder."
                }
            }
            # Очистка манифеста — на ЛЮБОМ исходе итерации, а не только при
            # exitCode = 0: на каждом ненулевом коде (плейлист с одним битым
            # элементом под -i, Stop) в %TEMP% оставался файл
            # ytdlp_manifest_<guid>.txt. Исключение уводит мимо этой строки —
            # его манифест удаляет finally обработчика.
            if (!$global:processRunning) { Update-QueueRow $queueItem 'остановлено' }
            elseif ($failCount -gt $beforeFailures) {
                $failCount = $beforeFailures + 1
                Update-QueueRow $queueItem $failure
            } elseif (!$archiveSkipped) {
                $successCount++
                Update-QueueRow $queueItem 'готово'
                Append-Output "Готово: [$platform]  $currentUrl" ([Drawing.Color]::LightGreen)
            }
            foreach ($temp in @($subManifest,$audioReport)) { if ($temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue } }
            if ($dlManifest) { Remove-Item -LiteralPath $dlManifest -Force -ErrorAction SilentlyContinue }
            if ($stagedArchive) { Remove-Item -LiteralPath $stagedArchive -Force -ErrorAction SilentlyContinue }
            $itemIdx++
        } # конец while

        # Итоговая сводка
        Append-Output ""
        if ($global:processRunning) {
            $resultLabel = if ($failCount) { 'Завершено с ошибками' } elseif (!$successCount) { 'Нет новых файлов' } else { 'Готово' }
            $summary = "═══ $resultLabel. Успешно: $successCount/$totalItems"
            # Паритет с print_summary в .sh: пропуски показываются отдельной строкой,
            # иначе «Готово: 0/5» при полностью архивной очереди выглядит как провал.
            if ($skipCount -gt 0) { $summary += "  |  Пропущено (в архиве): $skipCount" }
            if ($failCount -gt 0) { $summary += "  |  Ошибки: $failCount" }
            $color = if ($failCount) { [Drawing.Color]::Red } elseif ($skipCount) { [Drawing.Color]::Yellow } else { [Drawing.Color]::LightGreen }
            Append-Output $summary $color
            Set-UiProgress -Status $summary -Title "Video Downloader (yt-dlp) v22 — $resultLabel"
        } else {
            Append-Output "═══ Остановлено  |  Загружено: $successCount" ([System.Drawing.Color]::Yellow)
            Set-UiProgress -Status "Остановлено"
        }
    }
    catch {
        Append-Output "Ошибка: $_" ([System.Drawing.Color]::Red)
        [System.Windows.Forms.MessageBox]::Show($_.ToString(), "Ошибка",
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    }
    finally {
        # Если исключение прервало итерацию между Register-ObjectEvent и штатной очисткой
        # (напр. Start() не нашёл yt-dlp.exe) — снимаем ещё живые подписки/PSEventJob
        # текущего URL, иначе они текут до закрытия GUI. Штатный путь уже занулил эти
        # ссылки, поэтому здесь очистка сработает только на пути исключения.
        if ($evtOut) { Unregister-Event -SourceIdentifier $evtOut.Name -ErrorAction SilentlyContinue; $evtOut | Remove-Job -Force -ErrorAction SilentlyContinue }
        if ($evtErr) { Unregister-Event -SourceIdentifier $evtErr.Name -ErrorAction SilentlyContinue; $evtErr | Remove-Job -Force -ErrorAction SilentlyContinue }
        # Манифест итерации, прерванной исключением (штатный путь его уже удалил).
        if ($dlManifest) { Remove-Item -LiteralPath $dlManifest -Force -ErrorAction SilentlyContinue }
        if ($stagedArchive) { Remove-Item -LiteralPath $stagedArchive -Force -ErrorAction SilentlyContinue }
        foreach ($temp in @($subManifest,$audioReport)) { if ($temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue } }
        $btnPaste.Enabled = $btnAddUrl.Enabled = $textBoxUrl.Enabled = $true
        $btnStart.Enabled      = $true
        $btnStop.Enabled       = $false
        $btnRemoveUrl.Enabled  = $true
        $btnClearQueue.Enabled = $true
        $global:processRunning = $false
    }
})
$_fc.Add($btnStart)

$xPos += 198
$btnStop = [System.Windows.Forms.Button]::new()
$btnStop.Location = [System.Drawing.Point]::new($xPos, $yPos)
$btnStop.Size     = [System.Drawing.Size]::new(186, 35)
$btnStop.Text     = "Остановить"
$btnStop.Enabled  = $false
$btnStop.Add_Click({ Stop-Download })
$_fc.Add($btnStop)

$xPos += 198
$btnClear = [System.Windows.Forms.Button]::new()
$btnClear.Location = [System.Drawing.Point]::new($xPos, $yPos)
$btnClear.Size     = [System.Drawing.Size]::new(186, 35)
$btnClear.Text     = "Очистить лог"
$btnClear.Add_Click({
    $richOutput.Clear()
    $progressBar.Value = 0
    $lblStatus.Text    = "Готов к загрузке"
    $form.Text         = "Video Downloader (yt-dlp) v22"
})
$_fc.Add($btnClear)

# Тот же отчёт, что у --doctor в CLI. Стоит в верхней строке слева от «Проверить обновления»:
# пятой кнопкой в нижнем ряду он выталкивал «Выход» за край окна.
$btnDoctor = [System.Windows.Forms.Button]::new()
$btnDoctor.Location = [System.Drawing.Point]::new(($btnCheckUpdate.Left - 192), $btnCheckUpdate.Top)
$btnDoctor.Size     = [System.Drawing.Size]::new(182, 25)
$btnDoctor.Text     = "Проверить окружение"
$btnDoctor.Add_Click({
    $rows = @()
    $rows += "Каталог: $scriptDir"
    $rows += ""
    $found = $null
    try { $found = (Get-Command $dlp -ErrorAction SilentlyContinue).Source } catch {}
    if (-not $found -and (Test-Path -LiteralPath $dlp)) { $found = $dlp }
    if ($found) { $rows += "yt-dlp:       есть — $found" }
    else { $rows += "yt-dlp:       НЕТ — загрузка невозможна" }
    if (Test-FfmpegAvailable) { $rows += "ffmpeg:       есть" }
    else { $rows += "ffmpeg:       НЕТ — не будет склейки video+audio и мержа перевода" }
    $probeOk = (Test-Path -LiteralPath $ffprobeLocal) -or [bool](Get-Command "ffprobe" -ErrorAction SilentlyContinue)
    if ($probeOk) { $rows += "ffprobe:      есть" }
    else { $rows += "ffprobe:      НЕТ — не работает режим перевода «2 дорожки»" }
    if ([IO.File]::Exists($denoExe)) { $rows += "deno:         есть — $denoExe" }
    else { $rows += "deno:         НЕТ — YouTube требует JS-рантайм: загрузки деградируют" }
    $votExe = Join-Path $scriptDir "vot-cli-live.exe"
    if ((Test-Path -LiteralPath $votExe) -or (Get-Command "vot-cli-live.exe" -ErrorAction SilentlyContinue)) {
        $rows += "vot-cli-live: есть"
    } else { $rows += "vot-cli-live: НЕТ (.exe) — нет AI-перевода" }
    $rows += ""
    $pr = if ($comboProxyType.SelectedIndex -eq 0) { "нет" } else { "$($comboProxyType.SelectedItem)://$($textProxyHost.Text)" }
    $rows += "Прокси: $pr"
    $rows += "Папка:  $($textBoxFolder.Text)"
    $rows += Get-StorageReport $textBoxFolder.Text
    [System.Windows.Forms.MessageBox]::Show(($rows -join "`n"), "Проверка окружения",
        [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
})
$_fc.Add($btnDoctor)

$xPos += 198
$btnExit = [System.Windows.Forms.Button]::new()
$btnExit.Location = [System.Drawing.Point]::new($xPos, $yPos)
$btnExit.Size     = [System.Drawing.Size]::new(186, 35)
$btnExit.Text     = "Выход"
$btnExit.Add_Click({
    if ($global:processRunning) {
        $r = [System.Windows.Forms.MessageBox]::Show(
            "Загрузка в процессе. Остановить и выйти?",
            "Подтверждение",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
            Stop-Download -silent $true
            $form.Close()
        }
    } else { $form.Close() }
})
$_fc.Add($btnExit)

# ── Разворачивание окна ───────────────────────────────────────────────────
# Пока окно свёрнуто, вывод копится в $global:pendingOutput (писать в контролы
# свёрнутой формы нельзя — она выходит из свёрнутого состояния и рассинхронизируется
# с панелью задач). При возврате доливаем накопленное и восстанавливаем заголовок.
$form.Add_Resize({
    if ($form.WindowState -ne [System.Windows.Forms.FormWindowState]::Minimized) {
        Flush-PendingOutput
        foreach ($row in $global:urlQueue) { Update-QueueRow $row $row.Status }
    }
})

# ── Обработчик закрытия окна ──────────────────────────────────────────────
$form.Add_FormClosing({
    param($formSender, $e)
    if ($global:processRunning) {
        $r = [System.Windows.Forms.MessageBox]::Show(
            "Загрузка в процессе. Остановить и выйти?",
            "Подтверждение",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
            Stop-Download -silent $true
        } else {
            $e.Cancel = $true
        }
    }
})

# Все контролы — в прокручиваемую панель: на маленьком разрешении нижние
# кнопки остаются доступны через вертикальную прокрутку.
$scrollPanel = [System.Windows.Forms.Panel]::new()
$scrollPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$scrollPanel.AutoScroll = $true
$scrollPanel.Controls.AddRange($_fc.ToArray())
$form.Controls.Add($scrollPanel)
$form.ResumeLayout($true)

# Если форма выше/шире рабочей области экрана (маленькое разрешение) — ужимаем
# до рабочей области; внутренняя панель (AutoScroll) добавляет прокрутку,
# нижние кнопки остаются доступны.
$wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
if ($form.Height -gt $wa.Height) {
    $form.Height = $wa.Height
    $form.Width  = [Math]::Min($form.Width + [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth, $wa.Width)
}
if ($form.Width -gt $wa.Width) { $form.Width = $wa.Width }

# ── Версия yt-dlp — после отрисовки формы (через отложенный вызов) ────
$script:dlpPath = "$dlp"
$form.Add_Shown({
    # Накопленные при чтении config.ini предупреждения — одним окном при старте.
    if ($script:startupWarnings.Count -gt 0) {
        foreach ($w in $script:startupWarnings) { Append-Output $w ([System.Drawing.Color]::Yellow) }
    }
    $t = [System.Windows.Forms.Timer]::new()
    $t.Interval = 50
    $t.Add_Tick({
        try {
            $this.Stop(); $this.Dispose()
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $script:dlpPath
            $psi.Arguments = '--version'
            $psi.UseShellExecute = $false
            $psi.RedirectStandardOutput = $true
            $psi.CreateNoWindow = $true
            $p = [System.Diagnostics.Process]::Start($psi)
            $ver = $p.StandardOutput.ReadToEnd().Trim()
            $p.WaitForExit()
            if ($ver) {
                $script:currentVersion = $ver
                $lblVersion.Text = "yt-dlp: $ver"
            } else {
                $lblVersion.Text = "yt-dlp: н/д"
            }
        } catch {
            $lblVersion.Text = "yt-dlp: н/д"
        }
    })
    $t.Start()
})

[void]$form.ShowDialog()
