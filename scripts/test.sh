#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Runs the cases side by side. --jobs 1 runs them one at a time, and FILTER runs
# only the cases with that text in their name.
usage() {
	echo "usage: scripts/test.sh [--jobs N] [--] [FILTER]" >&2
	exit 2
}

filter=""
have_filter=false
while [ "$#" -gt 0 ]; do
	case "$1" in
	--jobs)
		[ "$#" -ge 2 ] || usage
		# Both runners read this.
		export UPDATES_TEST_JOBS="$2"
		shift 2
		continue
		;;
	--)
		shift
		[ "$#" -gt 0 ] || break
		[ "$#" -eq 1 ] || usage
		;;
	# --json starts several case names. Use -- for any other leading dash.
	--json) ;;
	-*) usage ;;
	esac
	[ "$have_filter" = false ] || usage
	filter="$1"
	have_filter=true
	shift
done

# Ctrl+C ends the whole run, whatever the program it interrupted returns.
trap 'exit 130' INT

# The Windows cases run even if Unix ones fail. The result covers both.
unix_status=0
python3 ./tests/run_cases.py -- "$filter" || unix_status=$?
no_match=5
# Ended by a signal, which may not have reached this script.
[ "$unix_status" -lt 128 ] || exit "$unix_status"

if command -v pwsh >/dev/null 2>&1; then
	# shellcheck disable=SC2016
	if [ "$(pwsh -NoLogo -NoProfile -Command '$IsWindows')" = "True" ]; then
		# The filter of this suite is a regular expression.
		# shellcheck disable=SC2016
		pattern="$(printf '%s' "$filter" | sed 's/[][\.*^$+?(){}|]/\\&/g')"
		native_suite=(pwsh -NoLogo -NoProfile -File ./tests/test_windows_native.ps1 -Filter "(?:${pattern:-.*})")
		# The filter may match cases of only one of the two.
		native_cases="$("${native_suite[@]}" -List)"
		if [ -n "$native_cases" ]; then
			[ "$unix_status" -ne "$no_match" ] || unix_status=0
			native_status=0
			done_file="$(mktemp)"
			trap 'rm -f "$done_file"' EXIT
			"${native_suite[@]}" -DoneFile "$done_file" || native_status=$?
			# PowerShell can return 0 when it is interrupted.
			if [ "$native_status" -eq 0 ] && [ ! -s "$done_file" ]; then
				echo "scripts/test.sh: the Windows cases did not run to their end" >&2
				native_status=1
			fi
			if [ "$unix_status" -ne 0 ]; then
				echo "scripts/test.sh: the Unix cases above failed (exit ${unix_status})" >&2
			fi
			[ "$native_status" -eq 0 ] || exit "$native_status"
		fi
	fi
fi
exit "$unix_status"
