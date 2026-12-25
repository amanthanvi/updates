#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Runs the cases side by side. --jobs 1 runs them one at a time, and FILTER runs
# only the cases with that text in their name.
usage() {
	echo "usage: scripts/test.sh [--jobs N] [FILTER]" >&2
	exit 2
}

filter=""
while [ "$#" -gt 0 ]; do
	case "$1" in
	--jobs)
		[ "$#" -ge 2 ] || usage
		# Both runners read this.
		export UPDATES_TEST_JOBS="$2"
		shift
		;;
	-*) usage ;;
	*)
		[ -z "$filter" ] || usage
		filter="$1"
		;;
	esac
	shift
done

python3 ./tests/run_cases.py "$filter"

if command -v pwsh >/dev/null 2>&1; then
	# shellcheck disable=SC2016
	if [ "$(pwsh -NoLogo -NoProfile -Command '$IsWindows')" = "True" ]; then
		# The filter of this suite is a regular expression.
		# shellcheck disable=SC2016
		pattern="$(printf '%s' "$filter" | sed 's/[][\.*^$+?(){}|]/\\&/g')"
		native_suite=(pwsh -NoLogo -NoProfile -File ./tests/test_windows_native.ps1 -Filter "${pattern:-.*}")
		# The filter may name only cases that ran above.
		if [ -z "$filter" ] || [ -n "$("${native_suite[@]}" -List)" ]; then
			"${native_suite[@]}"
		fi
	fi
fi
