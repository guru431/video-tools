@echo off
rem Bootstrap local protection for this PUBLIC repo after a fresh clone (Windows):
rem   1) activate the pre-commit secret guard (core.hooksPath)
rem   2) seed the local .sanitize-patterns denylist from the tracked example
rem Safe to re-run (idempotent).
cd /d "%~dp0.."

echo ==^> git config core.hooksPath .githooks
git config core.hooksPath .githooks || exit /b 1

powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0bootstrap-sanitize-patterns.ps1" || goto :failed

echo ==^> done. Commits now run through .githooks/pre-commit.
exit /b 0

:failed
echo ERROR: could not prepare the private denylist. >&2
exit /b 1
