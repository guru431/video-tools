function Get-FFconvStatePath {
    param([string]$Destination, [switch]$Legacy, [switch]$ActualCase)
    $key = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination).TrimEnd('\', '/')
    $state = $env:FFCONV_STATE_DIR
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        if ($ActualCase -and [IO.Directory]::Exists($key)) {
            $segments = [Collections.Generic.List[string]]::new()
            $cursor = $key
            while ($cursor -and [IO.Path]::GetFileName($cursor)) {
                $parent = [IO.Path]::GetDirectoryName($cursor)
                $leaf = [IO.Path]::GetFileName($cursor)
                try {
                    $actual = Get-ChildItem -LiteralPath $parent -Directory -Force -Filter $leaf -ErrorAction Stop |
                        Where-Object { $_.Name -ieq $leaf } | Select-Object -First 1
                    if ($actual) { $leaf = $actual.Name }
                } catch {}
                $segments.Insert(0, $leaf)
                $cursor = $parent
            }
            if ($cursor) { $key = [IO.Path]::Combine($cursor, ($segments -join '\')) }
        }
        $key = $key.Replace('\', '/')
        if ($Legacy) { $key = [regex]::Replace($key, '[A-Z]', { param($m) $m.Value.ToLowerInvariant() }) }
        else { $key = $key.ToLowerInvariant() }
        if (!$state) { $state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'FFmpegConverter/state' }
    } elseif (!$state) {
        $base = if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }
        $state = Join-Path $base 'ffmpeg-converter'
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key))) }
    finally { $sha.Dispose() }
    Join-Path $state $digest.Replace('-', '').ToLowerInvariant()
}

function Get-FFconvStateReport {
    param([string]$Destination)
    $state = Get-FFconvStatePath $Destination
    "Хранилище состояния: $state"
    $ready = 0; $pending = 0
    if (Test-Path -LiteralPath $state -PathType Container) {
        foreach ($entry in (Get-ChildItem -LiteralPath $state -File -Recurse -Force -ErrorAction Stop)) {
            if ($entry.Name.EndsWith('.ffconv.upload')) { $pending++ }
            elseif ($entry.Name.EndsWith('.ffconv')) { $ready++ }
        }
    }
    "Манифесты: $ready, незавершённые загрузки: $pending"
}
