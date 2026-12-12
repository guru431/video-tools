@echo off
rem Bootstrap local protection for this PUBLIC repo after a fresh clone (Windows):
rem   1) activate the pre-commit secret guard (core.hooksPath)
rem   2) seed the local .sanitize-patterns denylist from the tracked example
rem Safe to re-run (idempotent).
cd /d "%~dp0.."

echo ==^> git config core.hooksPath .githooks
git config core.hooksPath .githooks || exit /b 1

if not exist ".sanitize-patterns" (
    echo ==^> creating .sanitize-patterns from .sanitize-patterns.example
    rem Set the owner-only DACL on creation, independent of the checkout's inherited ACL.
    powershell -NoProfile -NonInteractive -Command ^
        "$ErrorActionPreference = 'Stop';" ^
        "$content = [IO.File]::ReadAllBytes((Join-Path $PWD '.sanitize-patterns.example'));" ^
        "$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User;" ^
        "$acl = [Security.AccessControl.FileSecurity]::new(); $acl.SetAccessRuleProtection($true, $false);" ^
        "$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow'));" ^
        "$file = [IO.FileStream]::new((Join-Path $PWD '.sanitize-patterns'), 'CreateNew', [Security.AccessControl.FileSystemRights]::Write, 'None', 4096, 'None', $acl);" ^
        "try { $file.Write($content, 0, $content.Length) } finally { $file.Dispose() }" || goto :failed
    echo     Edit it and add your REAL private values ^(file is gitignored^).
) else (
    echo ==^> .sanitize-patterns already present
)

echo ==^> done. Commits now run through .githooks/pre-commit.
exit /b 0

:failed
echo ERROR: could not create the private denylist. >&2
exit /b 1
