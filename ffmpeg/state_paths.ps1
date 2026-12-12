function Get-FFconvStatePath {
    param([string]$Destination, [switch]$Legacy, [switch]$ActualCase, [switch]$Unexpanded)
    $key = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination).TrimEnd('\', '/')
    $state = $env:FFCONV_STATE_DIR
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        if ($ActualCase -or (!$Legacy -and !$Unexpanded -and $key.Contains('~'))) {
            $key = (Expand-FFconvWindowsPath $key -ActualCase:$ActualCase).TrimEnd('\', '/')
        }
        $key = $key.Replace('\', '/')
        if ($Legacy) { $key = [regex]::Replace($key, '[A-Z]', { param($m) $m.Value.ToLowerInvariant() }) }
        else { $key = $key.ToLowerInvariant() }
        if (!$state) { $state = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'FFmpegConverter/state' }
        $state = Expand-FFconvWindowsPath $state
    } elseif (!$state) {
        $base = if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $HOME '.local/state' }
        $state = Join-Path $base 'ffmpeg-converter'
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($key))) }
    finally { $sha.Dispose() }
    Join-Path $state $digest.Replace('-', '').ToLowerInvariant()
}

function Expand-FFconvWindowsPath {
    param([string]$Path, [switch]$ActualCase)
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or $Path -match '^[A-Za-z]:$' -or
        (!$ActualCase -and !$Path.Contains('~'))) { return $Path }

    # GetFullPath expands an existing DOS name in both PowerShell editions.
    # Resolve each ancestor before processing a suffix that may not exist yet.
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $parent = [IO.Path]::GetPathRoot($resolved)
    foreach ($leaf in $resolved.Substring($parent.Length).Split('\', [StringSplitOptions]::RemoveEmptyEntries)) {
        if ($leaf.Contains('~')) {
            $long = [IO.Path]::GetFullPath([IO.Path]::Combine($parent, $leaf))
            $leaf = [IO.Path]::GetFileName($long)
        }
        if ($ActualCase) {
            try {
                $actual = Get-ChildItem -LiteralPath $parent -Force -Filter $leaf -ErrorAction Stop |
                    Select-Object -First 1
                if ($actual) { $leaf = $actual.Name }
            } catch {}
        }
        $parent = [IO.Path]::Combine($parent, $leaf)
    }
    return $parent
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
