#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Runs the cases side by side. Pass --jobs 1 to run them one at a time, or part
# of a name to run only the cases that contain it.
python3 ./tests/run_cases.py "$@"

if command -v pwsh >/dev/null 2>&1; then
	# shellcheck disable=SC2016
	if [ "$(pwsh -NoLogo -NoProfile -Command '$IsWindows')" = "True" ]; then
		pwsh -NoLogo -NoProfile -File ./tests/test_windows_native.ps1
	fi
fi
