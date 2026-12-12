#!/bin/bash
# Bootstrap local protection for this PUBLIC repo after a fresh clone:
#   1) activate the pre-commit secret guard (core.hooksPath)
#   2) seed the local .sanitize-patterns denylist from the tracked example
# Safe to re-run (idempotent). Windows: use bootstrap-public-repo.cmd.
set -eu
cd "$(dirname "$0")/.."

case "$OSTYPE" in
  msys*|cygwin*) exec cmd.exe //d //c 'scripts\bootstrap-public-repo.cmd' ;;
esac

echo "==> git config core.hooksPath .githooks"
git config core.hooksPath .githooks

if [ -L .sanitize-patterns ]; then
  echo 'ERROR: expected a regular .sanitize-patterns file.' >&2
  exit 1
fi

if [ ! -f .sanitize-patterns ]; then
  echo "==> creating .sanitize-patterns from .sanitize-patterns.example"
  (umask 077; set -C; cat .sanitize-patterns.example > .sanitize-patterns)
else
  echo "==> .sanitize-patterns already present"
fi
chmod 600 .sanitize-patterns
echo "    Edit it and add your REAL private values (file is gitignored)."

echo "==> done. Commits now run through .githooks/pre-commit."
echo "    Optional history scan (if installed): gitleaks detect --source ."
