$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$path = Join-Path $root '.sanitize-patterns'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$sid = $identity.User

$acl = [Security.AccessControl.FileSecurity]::new()
$acl.SetAccessRuleProtection($true, $false)
$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow'))

if (Test-Path -LiteralPath $path) {
    $item = Get-Item -Force -LiteralPath $path
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a regular .sanitize-patterns file.'
    }
    $owner = $item.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier])
    if ($owner -ne $sid -and $owner -ne $identity.Owner) {
        throw 'Run this bootstrap as the owner of .sanitize-patterns.'
    }
    if ($owner -ne $sid) { $acl.SetOwner($sid) }
    $item.SetAccessControl($acl)
    Write-Host '==> .sanitize-patterns already present; owner-only permissions applied.'
    return
}

$acl.SetOwner($sid)
$content = [IO.File]::ReadAllBytes((Join-Path $root '.sanitize-patterns.example'))
$file = [IO.FileStream]::new($path, 'CreateNew', [Security.AccessControl.FileSystemRights]::Write, 'None', 4096, 'None', $acl)
try {
    $file.Write($content, 0, $content.Length)
} finally {
    $file.Dispose()
}
Write-Host '==> .sanitize-patterns created with owner-only permissions.'
Write-Host '    Edit it and add your REAL private values (file is gitignored).'
