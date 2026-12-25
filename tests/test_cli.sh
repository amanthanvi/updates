#!/usr/bin/env bash

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT}/updates"
TEST_FILTER="${1:-}"
TEST_MATCHED=0

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

HOME_DIR="${tmp_dir}/home"
mkdir -p "$HOME_DIR"
export HOME="$HOME_DIR"
export ZSH=""
export ZSH_CUSTOM=""
unset NVM_DIR
unset FNM_DIR
unset FNM_MULTISHELL_PATH

stub_bin="${tmp_dir}/bin"
mkdir -p "$stub_bin"

# Referenced by heredoc-backed test bodies evaluated through run_test.
# shellcheck disable=SC2034
SYSTEM_NODE="$(command -v node 2>/dev/null || true)"
SYSTEM_GIT="$(command -v git 2>/dev/null || true)"
if [ -z "$SYSTEM_GIT" ]; then
	echo "tests: git is required for Git fixture coverage" >&2
	exit 1
fi
# Referenced by heredoc-backed test bodies evaluated through run_test.
# shellcheck disable=SC2034
SYSTEM_BASH="$(command -v bash)"
SYSTEM_PYTHON3="$(command -v python3 2>/dev/null || true)"
if [ -z "$SYSTEM_PYTHON3" ]; then
	echo "python3 is required for tests/test_cli.sh" >&2
	exit 1
fi
if ! "$SYSTEM_PYTHON3" -c '
try:
    import packaging.requirements
except Exception:
    import pip._vendor.packaging.requirements
' >/dev/null 2>&1; then
	echo "python3 with packaging or pip vendored packaging is required for guard helper tests" >&2
	exit 1
fi
BASE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
export PATH="${stub_bin}:${BASE_PATH}"
export SYSTEM_PYTHON3

# Self-update hits the network by default; disable for deterministic tests.
export UPDATES_SELF_UPDATE=0
# Referenced by heredoc-backed test bodies evaluated through run_test.
# shellcheck disable=SC2034
SELF_UPDATE_CURRENT_TEST_VERSION="$(sed -n 's/^UPDATES_VERSION="\(.*\)"$/\1/p' "$SCRIPT")"
# shellcheck disable=SC2034
SELF_UPDATE_NEXT_TEST_VERSION="${SELF_UPDATE_CURRENT_TEST_VERSION%.*}.$((${SELF_UPDATE_CURRENT_TEST_VERSION##*.} + 1))"

write_stub_to_dir() {
	local dir="$1"
	local name="$2"
	shift 2
	local body="$*"

	cat >"${dir}/${name}" <<EOF
#!/usr/bin/env bash
set -euo pipefail
${body}
EOF
	chmod +x "${dir}/${name}"
}

write_stub() {
	write_stub_to_dir "$stub_bin" "$@"
}

write_ncu_stub() {
	local json="$1"
	cat >"${stub_bin}/ncu" <<EOF
#!/usr/bin/env bash
set -euo pipefail
echo "ncu \$*" >>"\$CALL_LOG"
if [ "\${1:-}" = "--help" ]; then
	echo "--enginesNode"
	exit 0
fi
printf '%s\n' '${json}'
EOF
	chmod +x "${stub_bin}/ncu"
}

git_test_commit() {
	local repo="$1"
	local message="$2"
	"$SYSTEM_GIT" -C "$repo" -c user.name=Updates-Test -c user.email=updates-test@example.invalid add -A
	"$SYSTEM_GIT" -C "$repo" -c user.name=Updates-Test -c user.email=updates-test@example.invalid commit -q -m "$message"
}

create_tracked_git_repo() {
	local target="$1"
	local fixture_root="$2"
	local name="$3"
	local seed="${fixture_root}/${name}-seed"
	local remote="${fixture_root}/${name}.git"

	mkdir -p "$seed"
	"$SYSTEM_GIT" init -q "$seed"
	"$SYSTEM_GIT" -C "$seed" checkout -q -b main
	printf 'initial\n' >"${seed}/tracked.txt"
	git_test_commit "$seed" "initial"
	"$SYSTEM_GIT" init -q --bare "$remote"
	"$SYSTEM_GIT" --git-dir="$remote" symbolic-ref HEAD refs/heads/main
	"$SYSTEM_GIT" -C "$seed" remote add origin "$remote"
	"$SYSTEM_GIT" -C "$seed" push -q -u origin main
	"$SYSTEM_GIT" clone -q "$remote" "$target"
}

write_git_ready_stub() {
	# shellcheck disable=SC2016
	write_stub git '
echo "GIT_TERMINAL_PROMPT=${GIT_TERMINAL_PROMPT:-} git $*" >>"$CALL_LOG"
case " $* " in
*" status --porcelain=v2 --branch --untracked-files=no "*) printf "# branch.head main\n# branch.upstream origin/main\n# branch.ab +0 -0\n" ;;
esac
'
}

# Build a clean system PATH that excludes all Linux package managers so that
# PM variant tests can control which manager is detected first.  This prevents
# real system binaries (e.g. /usr/bin/apt-get on Ubuntu CI) from interfering.
ensure_linux_pm_path() {
	[ -z "${LINUX_PM_PATH:-}" ] || return 0
	local linux_sys_bin dir f name
	linux_sys_bin="${tmp_dir}/linux-sys-bin"
	mkdir -p "$linux_sys_bin"
	for dir in /usr/bin /bin /usr/sbin /sbin; do
		[ -d "$dir" ] || continue
		for f in "$dir"/*; do
			[ -x "$f" ] || continue
			name="$(basename "$f")"
			case "$name" in
			apt-get | dnf | yum | pacman | zypper | apk) continue ;;
			esac
			[ ! -e "${linux_sys_bin}/${name}" ] || continue
			ln -s "$f" "${linux_sys_bin}/${name}" 2>/dev/null || true
		done
	done
	LINUX_PM_PATH="${stub_bin}:${linux_sys_bin}"
}

sha256_file_test() {
	local path="$1"
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$path" | awk '{print $1}'
		return 0
	fi
	if command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$path" | awk '{print $1}'
		return 0
	fi
	echo "Missing sha256 tool for test fixture generation" >&2
	exit 1
}

make_installed_copy() {
	local install_root="$1"
	mkdir -p "$install_root"
	cp "$SCRIPT" "${install_root}/updates"
	chmod +x "${install_root}/updates"
	printf '%s\n' "${install_root}/updates"
}

write_self_update_curl_stub() {
	local dir="$1"
	cat >"${dir}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

out=""
url=""

while [ $# -gt 0 ]; do
	case "$1" in
	-o)
		out="$2"
		shift 2
		;;
	--connect-timeout | --max-time)
		shift 2
		;;
	-f | -s | -S | -L | -fsSL | -fsS | -sSL)
		shift
		;;
	-*)
		shift
		;;
	*)
		url="$1"
		shift
		;;
	esac
done

if [ -n "${SELF_UPDATE_CALL_LOG:-}" ]; then
	printf 'curl %s\n' "$url" >>"$SELF_UPDATE_CALL_LOG"
fi

case "$url" in
https://api.github.com/repos/amanthanvi/updates/releases/latest)
	cat "${SELF_UPDATE_FIXTURE_DIR}/release.json"
	;;
https://example.invalid/updates)
	if [ -n "$out" ]; then
		cp "${SELF_UPDATE_FIXTURE_DIR}/updates" "$out"
	else
		cat "${SELF_UPDATE_FIXTURE_DIR}/updates"
	fi
	;;
https://example.invalid/updates-release.json)
	if [ -n "$out" ]; then
		cp "${SELF_UPDATE_FIXTURE_DIR}/updates-release.json" "$out"
	else
		cat "${SELF_UPDATE_FIXTURE_DIR}/updates-release.json"
	fi
	;;
https://example.invalid/SHA256SUMS)
	if [ -n "$out" ]; then
		cp "${SELF_UPDATE_FIXTURE_DIR}/SHA256SUMS" "$out"
	else
		cat "${SELF_UPDATE_FIXTURE_DIR}/SHA256SUMS"
	fi
	;;
*)
	echo "Unexpected curl URL: $url" >&2
	exit 1
	;;
esac
EOF
	chmod +x "${dir}/curl"
}

create_self_update_fixture() {
	local dir="$1"
	local version="$2"
	local mode="${3:-valid}"
	local manifest_source_repo="amanthanvi/updates"
	local updates_path="${dir}/updates"
	local manifest_path="${dir}/updates-release.json"
	local sums_path="${dir}/SHA256SUMS"
	local updates_digest=""
	local manifest_digest=""
	local manifest_release_digest=""
	local sums_digest=""

	mkdir -p "$dir"
	sed "s/^UPDATES_VERSION=\"[^\"]*\"/UPDATES_VERSION=\"${version}\"/" "$SCRIPT" >"$updates_path"
	if [ "$mode" = "broken-script" ]; then
		printf 'exit 9\n' | cat - "$updates_path" >"${updates_path}.broken"
		mv "${updates_path}.broken" "$updates_path"
	fi
	chmod +x "$updates_path"

	if [ "$mode" = "invalid-manifest" ]; then
		manifest_source_repo="example/invalid"
	fi

	cat >"$manifest_path" <<EOF
{
  "version": "${version}",
  "source_repo": "${manifest_source_repo}",
  "channel": "github-release",
  "bootstrap_min": 0,
  "windows_asset": "updates-windows.zip",
  "unix_asset": "updates",
  "checksum_asset": "SHA256SUMS"
}
EOF

	updates_digest="$(sha256_file_test "$updates_path")"
	printf '%s  updates\n' "$updates_digest" >"$sums_path"
	manifest_digest="$(sha256_file_test "$manifest_path")"
	manifest_release_digest="sha256:${manifest_digest}"
	sums_digest="$(sha256_file_test "$sums_path")"

	if [ "$mode" = "unsupported-digest" ]; then
		manifest_release_digest="md5:deadbeef"
	fi

	cat >"${dir}/release.json" <<EOF
{
  "tag_name": "v${version}",
  "draft": false,
  "prerelease": false,
  "immutable": true,
  "assets": [
    {
      "name": "updates",
      "digest": "sha256:${updates_digest}",
      "browser_download_url": "https://example.invalid/updates"
    },
    {
      "name": "updates-release.json",
      "digest": "${manifest_release_digest}",
      "browser_download_url": "https://example.invalid/updates-release.json"
    },
    {
      "name": "SHA256SUMS",
      "digest": "sha256:${sums_digest}",
      "browser_download_url": "https://example.invalid/SHA256SUMS"
    }
  ]
}
EOF
}

write_self_update_cache_with_metadata() {
	local path="$1"
	local checked_at="$2"
	local latest_tag="$3"
	local fixture_dir="$4"
	local manifest_digest_override="${5:-}"
	local manifest_digest=""

	manifest_digest="sha256:$(sha256_file_test "${fixture_dir}/updates-release.json")"

	if [ -n "$manifest_digest_override" ]; then
		manifest_digest="$manifest_digest_override"
	fi

	mkdir -p "$(dirname "$path")"
	cat >"$path" <<EOF
checked_at=${checked_at}
latest_tag=${latest_tag}
draft=0
prerelease=0
immutable=1
updates_url=https://example.invalid/updates
updates_digest=sha256:$(sha256_file_test "${fixture_dir}/updates")
manifest_url=https://example.invalid/updates-release.json
manifest_digest=${manifest_digest}
sums_url=https://example.invalid/SHA256SUMS
sums_digest=sha256:$(sha256_file_test "${fixture_dir}/SHA256SUMS")
EOF
}

assert_self_update_override_rejected() {
	local override_value="$1"
	local label="$2"
	local out=""
	local rc=0

	set +e
	out="$(UPDATES_SELF_UPDATE_REPO="$override_value" "$SCRIPT" --dry-run --only brew --no-emoji --no-color 2>&1)"
	rc=$?
	set -e

	if [ "$rc" -ne 2 ]; then
		echo "Expected exit code 2 when UPDATES_SELF_UPDATE_REPO is ${label} (got $rc)" >&2
		echo "$out" >&2
		exit 1
	fi
	grep -q 'UPDATES_SELF_UPDATE_REPO' <<<"$out"
	grep -Eq 'no longer supported|fixed to' <<<"$out"
	if grep -q '^DRY RUN:' <<<"$out"; then
		echo "Expected UPDATES_SELF_UPDATE_REPO validation to stop before any dry-run action (${label})" >&2
		echo "$out" >&2
		exit 1
	fi
}

CALL_LOG="${tmp_dir}/calls.log"
export CALL_LOG

write_stub uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub brew 'echo "brew $*" >>"$CALL_LOG"'
write_ncu_stub '{"npm":"11.7.0"}'
# shellcheck disable=SC2016
write_stub npm 'echo "npm $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub bun '
echo "bun $*" >>"$CALL_LOG"
if [ -n "${BUN_STUB_UPDATE_ERROR:-}" ] && [ "$*" = "update -g" ]; then
	echo "$BUN_STUB_UPDATE_ERROR" >&2
	exit 1
fi
'
# shellcheck disable=SC2016
write_stub pipx 'echo "pipx $*" >>"$CALL_LOG"'
write_git_ready_stub
# shellcheck disable=SC2016
write_stub uv 'echo "uv $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub mise 'echo "mise $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub go 'echo "go $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub rustup 'echo "rustup $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub claude 'echo "claude $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub pi 'echo "pi $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub skills 'echo "skills $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub softwareupdate 'echo "softwareupdate $*" >>"$CALL_LOG"'

test_selected() {
	local name="$1"
	[ -z "$TEST_FILTER" ] || case "$name" in *"$TEST_FILTER"*) return 0 ;; *) return 1 ;; esac
}

run_doctor_tests() {
	local doctor_home="${tmp_dir}/doctor-home"
	local doctor_before="${tmp_dir}/doctor-before"
	local doctor_after="${tmp_dir}/doctor-after"
	local doctor_log="${doctor_home}/nested/doctor.log"
	local json_file="${tmp_dir}/doctor.jsonl"
	local json_stderr="${tmp_dir}/doctor.stderr"
	local bad_cache_home="${tmp_dir}/doctor-bad-cache"
	local out=""
	local rc=0
	mkdir -p "$doctor_home"

	if test_selected "doctor human output is local and read-only"; then
		TEST_MATCHED=1
		echo "Test: doctor human output is local and read-only"
		find "$doctor_home" -print | sort >"$doctor_before"
		out="$(HOME="$doctor_home" UPDATES_SELF_UPDATE=1 "$SCRIPT" --doctor --no-color --no-emoji)"
		find "$doctor_home" -print | sort >"$doctor_after"
		cmp "$doctor_before" "$doctor_after"
		grep -q '^OK    executable' <<<"$out"
		grep -q '^OK    version' <<<"$out"
		grep -q '^SUMMARY ok=' <<<"$out"
	fi

	if test_selected "doctor ignores log-file without mutation"; then
		TEST_MATCHED=1
		echo "Test: doctor ignores log-file without mutation"
		HOME="$doctor_home" "$SCRIPT" --doctor --log-file "$doctor_log" --no-color --no-emoji >/dev/null
		[ ! -e "$doctor_log" ]
		[ ! -e "$(dirname "$doctor_log")" ]
	fi

	if test_selected "doctor JSONL is pure and order independent"; then
		TEST_MATCHED=1
		echo "Test: doctor JSONL is pure and order independent"
		HOME="$doctor_home" "$SCRIPT" --doctor --json >"$json_file" 2>"$json_stderr"
		[ ! -s "$json_stderr" ]
		"$SYSTEM_PYTHON3" - "$json_file" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
assert rows[-1]["event"] == "doctor_summary"
assert rows[-1]["fail"] == 0
assert all(row["event"] in {"doctor_check", "doctor_summary"} for row in rows)
assert {"executable", "version", "platform", "self_update_path", "checksum", "self_update_cache"} <= {
    row.get("check") for row in rows
}
PY
	fi

	if test_selected "invalid doctor cache exits 1"; then
		TEST_MATCHED=1
		echo "Test: invalid doctor cache exits 1"
		mkdir -p "${bad_cache_home}/updates"
		printf 'checked_at=invalid\nlatest_tag=not-semver\n' >"${bad_cache_home}/updates/self-update-amanthanvi_updates.cache"
		set +e
		HOME="$doctor_home" XDG_CACHE_HOME="$bad_cache_home" "$SCRIPT" --json --doctor >"$json_file" 2>"$json_stderr"
		rc=$?
		set -e
		[ "$rc" -eq 1 ]
		"$SYSTEM_PYTHON3" - "$json_file" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
assert rows[-1]["event"] == "doctor_summary"
assert rows[-1]["fail"] == 1
assert any(row.get("check") == "self_update_cache" and row["status"] == "fail" for row in rows)
PY
		# In Turkish, the capital of i is not I. Without this locale, skip.
		if localedef -i tr_TR -f UTF-8 "${tmp_dir}/tr_TR.UTF-8" 2>/dev/null; then
			out="$(LOCPATH="$tmp_dir" LC_ALL=tr_TR.UTF-8 HOME="$doctor_home" XDG_CACHE_HOME="$bad_cache_home" "$SCRIPT" --doctor)" || true
			grep -q '^FAIL  self_update_cache' <<<"$out"
		fi
	fi
}

run_signal_tests() {
	local signal expected signal_bin pid_file ready_file output rc child_pid
	for signal in INT TERM; do
		case "$signal" in INT) expected=130 ;; TERM) expected=143 ;; esac
		if ! test_selected "${signal} exits ${expected} and terminates active child"; then
			continue
		fi
		TEST_MATCHED=1
		echo "Test: ${signal} exits ${expected} and terminates active child"
		pid_file="${tmp_dir}/signal-${signal}.pid"
		ready_file="${tmp_dir}/signal-${signal}.ready"
		output="${tmp_dir}/signal-${signal}.out"
		signal_bin="${tmp_dir}/signal-${signal}-bin"
		mkdir -p "$signal_bin"
		cat >"${signal_bin}/python" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [ "\${1:-}" = "-c" ]; then
	if printf '%s' "\${2:-}" | grep -q 'EXTERNALLY-MANAGED'; then
		echo 0
		exit 0
	fi
	exec "$SYSTEM_PYTHON3" "\$@"
fi
if [ "\${1:-}" = "-m" ] && [ "\${2:-}" = "pip" ]; then
	shift 2
	if [ "\${1:-}" = "--disable-pip-version-check" ]; then
		shift
	fi
	case "\${1:-}" in
	--version)
		echo 'pip 25.0 from /dev/null (python 3.12)'
		;;
	list)
		case "\$*" in
		*--editable*) echo '[]' ;;
		*) echo '[{"name":"interrupt-probe","version":"1.0","latest_version":"2.0"}]' ;;
		esac
		;;
	install)
		printf '%s\n' "\$\$" >"$pid_file"
		: >"$ready_file"
		exec sleep 30
		;;
	*) exit 1 ;;
	esac
	exit 0
fi
exit 1
EOF
		chmod +x "${signal_bin}/python"
		cp "${signal_bin}/python" "${signal_bin}/python3"
		set +e
		"$SYSTEM_PYTHON3" - "$SCRIPT" "$signal_bin" "$ready_file" "$output" "$signal" <<'PY'
import os, signal, subprocess, sys, time
script, signal_bin, ready, output, signal_name = sys.argv[1:]
env = os.environ.copy()
env["PATH"] = signal_bin + os.pathsep + env["PATH"]
with open(output, "wb") as stream:
    process = subprocess.Popen(
        ["bash", script, "--only", "python,pi", "--parallel", "1", "--no-emoji"],
        env=env,
        start_new_session=True,
        stdout=stream,
        stderr=subprocess.STDOUT,
    )
    for _ in range(200):
        if os.path.exists(ready):
            break
        if process.poll() is not None:
            raise SystemExit(f"helper exited before ready: {process.returncode}")
        time.sleep(0.01)
    else:
        process.kill()
        raise SystemExit("updates did not start the module child")
    # Signal only the updates parent. The active pip child must be terminated
    # by the real updates trap, not by terminal process-group delivery.
    os.kill(process.pid, getattr(signal, "SIG" + signal_name))
    raise SystemExit(process.wait(timeout=5))
PY
		rc=$?
		set -e
		child_pid="$(cat "$pid_file")"
		[ "$rc" -eq "$expected" ]
		if kill -0 "$child_pid" 2>/dev/null; then
			echo "Expected ${signal} handler to terminate child ${child_pid}" >&2
			kill "$child_pid" 2>/dev/null || true
			exit 1
		fi
		grep -Eq '^  FAIL python +[0-9]+s  interrupted; it may be incomplete$' "$output"
		grep -q '^  skip not run: pi$' "$output"
		[ "$(tail -n 1 "$output")" = "ERROR: Interrupted (SIG${signal})." ]
	done
}

run_doctor_tests
run_signal_tests

run_test() {
	local name="$1"
	local body=""
	body="$(cat)"
	if ! test_selected "$name"; then
		return 0
	fi
	TEST_MATCHED=1
	echo "Test: $name"
	eval "$body"
}

run_test "help works" <<'UPDATES_TEST_CASE'
"$SCRIPT" --help >/dev/null

UPDATES_TEST_CASE

run_test "list-modules works" <<'UPDATES_TEST_CASE'
out="$("$SCRIPT" --list-modules)"
echo "$out" | grep -q '^brew'
echo "$out" | grep -q '^shell'
echo "$out" | grep -q '^linux'
actual_modules="$(printf '%s\n' "$out" | awk '{print $1}' | paste -sd' ' -)"
expected_modules='brew shell repos linux winget node bun python uv mas pipx rustup gh claude codex opencode cursor pi skills mise go macos'
if [ "$actual_modules" != "$expected_modules" ]; then
	echo "Expected module order: $expected_modules" >&2
	echo "Actual module order:   $actual_modules" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "--log-level filters output" <<'UPDATES_TEST_CASE'
warn_stderr="${tmp_dir}/warn-stderr.log"
: >"$warn_stderr"
out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only brew --log-level warn --no-emoji --no-color 2>"$warn_stderr")"
echo "$out" | grep -q '^==> brew START$'
echo "$out" | grep -q '^==> brew END (OK)'
echo "$out" | grep -q '^==> SUMMARY ok=1 skip=0 fail=0 total='
if echo "$out" | grep -q 'Starting updates...'; then
	echo "Expected info logs to be suppressed at --log-level warn" >&2
	exit 1
fi
if echo "$out" | grep -q 'Homebrew'; then
	echo "Expected module info logs to be suppressed at --log-level warn" >&2
	exit 1
fi
if grep -q 'Defaulting to brew formula upgrades only' "$warn_stderr"; then
	echo "Expected brew default reminder to be info-level, not warn-level" >&2
	exit 1
fi

error_stderr="${tmp_dir}/error-stderr.log"
: >"$error_stderr"
out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only brew --log-level error --no-emoji --no-color 2>"$error_stderr")"
if [ -n "$out" ]; then
	echo "Expected no stdout output at --log-level error" >&2
	exit 1
fi
if [ -s "$error_stderr" ]; then
	echo "Expected no stderr output at --log-level error for default brew dry-run" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "config defaults + --no-config" <<'UPDATES_TEST_CASE'
config_home="${tmp_dir}/home-config"
mkdir -p "$config_home"
cat >"${config_home}/.updatesrc" <<EOF
BREW_CLEANUP=1
BREW_MODE=greedy
EOF

out="$(HOME="$config_home" "$SCRIPT" --dry-run --only brew --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: brew upgrade --greedy$'
echo "$out" | grep -q '^DRY RUN: brew cleanup$'

out="$(HOME="$config_home" "$SCRIPT" --dry-run --only brew --no-brew-cleanup --no-emoji --no-color)"
if echo "$out" | grep -q '^DRY RUN: brew cleanup$'; then
	echo "Expected --no-brew-cleanup to override BREW_CLEANUP=1" >&2
	exit 1
fi

# Homebrew cleans up what it upgrades, so a full cleanup is opt-in.
for mode in formula greedy; do
	out="$(HOME="$config_home" "$SCRIPT" --dry-run --only brew --no-config --brew-mode "$mode" --no-emoji --no-color)"
	echo "$out" | grep -q '^DRY RUN: brew upgrade'
	if echo "$out" | grep -q '^DRY RUN: brew cleanup$'; then
		echo "Expected no brew cleanup by default (--brew-mode ${mode})" >&2
		exit 1
	fi
done

out="$(HOME="$config_home" "$SCRIPT" --dry-run --only brew --no-config --brew-cleanup --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: brew cleanup$'

out="$(HOME="$config_home" "$SCRIPT" --dry-run --only brew --brew-mode formula --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: brew upgrade --formula$'

UPDATES_TEST_CASE

run_test "config SKIP_MODULES does not override --only" <<'UPDATES_TEST_CASE'
config_home_skip="${tmp_dir}/home-config-skip"
mkdir -p "$config_home_skip"
cat >"${config_home_skip}/.updatesrc" <<EOF
SKIP_MODULES=node
EOF
out="$(HOME="$config_home_skip" "$SCRIPT" --dry-run --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node START$'

UPDATES_TEST_CASE

run_test "--brew-mode validates input" <<'UPDATES_TEST_CASE'
set +e
UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only brew --brew-mode nope >/dev/null 2>&1
rc=$?
set -e
if [ "$rc" -ne 2 ]; then
	echo "Expected exit code 2 for invalid --brew-mode" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "deprecated flags error (exit 2)" <<'UPDATES_TEST_CASE'
for flag in \
	-q \
	--quiet \
	-v \
	--verbose \
	--python-break-system-packages \
	--brew-casks \
	--no-brew-casks \
	--brew-greedy \
	--no-brew-greedy; do
	set +e
	out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only brew "$flag" --no-emoji --no-color 2>&1)"
	rc=$?
	set -e
	if [ "$rc" -ne 2 ]; then
		echo "Expected exit code 2 for deprecated flag $flag (got $rc)" >&2
		exit 1
	fi
	echo "$out" | grep -q 'Unknown option'
done

UPDATES_TEST_CASE

run_test "--json emits JSONL to stdout only" <<'UPDATES_TEST_CASE'
json_stderr="${tmp_dir}/json-stderr.log"
: >"$json_stderr"
json_out="$("$SCRIPT" --json --dry-run --only brew --no-emoji --no-color 2>"$json_stderr")"
if echo "$json_out" | grep -q '^==>'; then
	echo "Expected JSON stdout to contain no human boundary lines" >&2
	exit 1
fi
grep -q '^==> brew START$' "$json_stderr"
grep -q '^Defaulting to brew formula upgrades only\. Enable casks with --brew-mode casks (or --full)\.$' "$json_stderr"
if grep -q '^WARN: Defaulting to brew formula upgrades only' "$json_stderr"; then
	echo "Expected brew default reminder to be logged without WARN prefix" >&2
	exit 1
fi
json_out_file="${tmp_dir}/json-out.jsonl"
printf '%s\n' "$json_out" >"$json_out_file"
python3 - "$json_out_file" <<'PY'
import json, sys

events = []
modules = []
with open(sys.argv[1], "r", encoding="utf-8") as f:
    lines = f.readlines()

for raw in lines:
    raw = raw.strip()
    if not raw:
        continue
    obj = json.loads(raw)
    events.append(obj.get("event"))
    modules.append(obj.get("module"))

assert "module_start" in events
assert "module_end" in events
assert "summary" in events
assert "brew" in modules
PY

UPDATES_TEST_CASE

run_test "--skip overrides --only" <<'UPDATES_TEST_CASE'
out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only brew,node --skip node --log-level debug)"
echo "$out" | grep -q 'Homebrew'
if echo "$out" | grep -q 'npm globals'; then
	echo "Expected node module to be skipped" >&2
	exit 1
fi
echo "$out" | grep -q '^==> brew START$'
if echo "$out" | grep -q '^==> node START$'; then
	echo "Expected node module to not start" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "the last --only wins" <<'UPDATES_TEST_CASE'
out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --no-emoji --only brew,node --only node)"
echo "$out" | grep -q '^==> node START$'
if echo "$out" | grep -q '^==> brew START$'; then
	echo "Expected a later --only to replace the earlier list" >&2
	exit 1
fi
for empty_args in '--only|brew|--only|' '--only| , ' '--skip|' '--skip| , ' '--log-file|'; do
	IFS='|' read -r -a empty_argv <<<"$empty_args|"
	rc=0
	"$SCRIPT" --dry-run "${empty_argv[@]}" >/dev/null 2>&1 || rc=$?
	if [ "$rc" -ne 2 ]; then
		echo "Expected an empty value in ${empty_args} to be a usage error (got $rc)" >&2
		exit 1
	fi
done

UPDATES_TEST_CASE

run_test "arguments after -- are usage errors" <<'UPDATES_TEST_CASE'
for extra_args in '--|--dry-run' '--dry-run|--|brew' '--dry-run|--|--json'; do
	IFS='|' read -r -a extra_argv <<<"$extra_args"
	rc=0
	out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --only brew --no-emoji --no-color "${extra_argv[@]}" 2>"${tmp_dir}/dd-stderr")" || rc=$?
	if [ "$rc" -ne 2 ]; then
		echo "Expected an argument after -- in ${extra_args} to be a usage error (got $rc)" >&2
		exit 1
	fi
	grep -q "^ERROR: Unexpected argument: ${extra_argv[${#extra_argv[@]} - 1]}$" "${tmp_dir}/dd-stderr"
	if echo "$out" | grep -q '^==> \|"module_start"' || grep -q '^==> ' "${tmp_dir}/dd-stderr"; then
		echo "Expected no modules to run for ${extra_args}" >&2
		exit 1
	fi
done
out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only brew --no-emoji --)"
echo "$out" | grep -q '^==> brew START$'

UPDATES_TEST_CASE

run_test "selected modules run in non-dry-run mode" <<'UPDATES_TEST_CASE'
out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --only brew,node --no-emoji)"
echo "$out" | grep -q '^==> brew START$'
echo "$out" | grep -q '^==> brew END (OK)'
echo "$out" | grep -q '^==> node START$'
echo "$out" | grep -q '^==> node END (OK)'
echo "$out" | grep -q '^==> SUMMARY ok=2 skip=0 fail=0 total='
grep -q '^brew update$' "$CALL_LOG"
grep -q '^brew upgrade --formula$' "$CALL_LOG"
grep -q '^npm install -g -- npm@11.7.0$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "default macOS run is safe (no mas/macos; brew formula only)" <<'UPDATES_TEST_CASE'
out="$("$SCRIPT" --dry-run --skip node,python,pipx,rustup,gh,claude,codex,opencode,cursor,pi,linux --no-emoji)"
echo "$out" | grep -q '^==> brew START$'
echo "$out" | grep -q '^==> shell START$'
echo "$out" | grep -q '^==> shell END (SKIP)'
echo "$out" | grep -q '^DRY RUN: brew upgrade --formula$'
if echo "$out" | grep -q '^==> mas START$'; then
	echo "Expected mas module to be disabled by default" >&2
	exit 1
fi
if echo "$out" | grep -q '^==> macos START$'; then
	echo "Expected macos module to be disabled by default" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "Linux upgrades Homebrew formulae only by default" <<'UPDATES_TEST_CASE'
brew_linux_bin="${tmp_dir}/brew-linux-bin"
mkdir -p "$brew_linux_bin"
write_stub_to_dir "$brew_linux_bin" uname 'echo Linux'
# shellcheck disable=SC2016
write_stub_to_dir "$brew_linux_bin" brew 'echo "brew $*" >>"$CALL_LOG"'
for args in '' '--brew-mode casks' '--check'; do
	: >"$CALL_LOG"
	# shellcheck disable=SC2086
	PATH="${brew_linux_bin}:${BASE_PATH}" "$SCRIPT" --only brew $args --no-emoji --no-color >/dev/null 2>&1
	case "$args" in
	'') grep -q '^brew upgrade --formula$' "$CALL_LOG" ;;
	--check) grep -q '^brew outdated --verbose --formula$' "$CALL_LOG" ;;
	*) grep -q '^brew upgrade$' "$CALL_LOG" ;;
	esac
done

UPDATES_TEST_CASE

run_test "missing dependency errors in --only mode" <<'UPDATES_TEST_CASE'
set +e
UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only mas >/dev/null 2>&1
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
	echo "Expected failure when --only mas but mas is missing" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "--brew-mode greedy enables brew upgrade (greedy) on macOS" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
greedy_stderr="${tmp_dir}/greedy-stderr.log"
: >"$greedy_stderr"
"$SCRIPT" --only brew --brew-mode greedy --no-emoji >/dev/null 2>"$greedy_stderr"
grep -q '^brew upgrade --greedy$' "$CALL_LOG"
if grep -q '^brew upgrade --formula$' "$CALL_LOG"; then
	echo "Expected brew formula-only upgrades to be disabled when --brew-mode greedy is set" >&2
	exit 1
fi
grep -q '^WARN: Homebrew cask upgrades may modify /Applications\.$' "$greedy_stderr"

UPDATES_TEST_CASE

run_test "--only mas runs even when opt-in by default" <<'UPDATES_TEST_CASE'
# shellcheck disable=SC2016
write_stub mas 'echo "mas $*" >>"$CALL_LOG"'
: >"$CALL_LOG"
"$SCRIPT" --only mas --no-emoji >/dev/null
grep -q '^mas upgrade$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "--only macos runs even when opt-in by default" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
"$SCRIPT" --only macos --no-emoji >/dev/null
grep -q '^softwareupdate -l$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "--full enables brew casks + mas + macos" <<'UPDATES_TEST_CASE'
# shellcheck disable=SC2016
write_stub mas 'echo "mas $*" >>"$CALL_LOG"'
: >"$CALL_LOG"
full_stderr="${tmp_dir}/full-stderr.log"
: >"$full_stderr"
out="$("$SCRIPT" --full --skip node,python,pipx,rustup,gh,claude,codex,opencode,cursor,pi,linux --no-emoji 2>"$full_stderr")"
echo "$out" | grep -q '^==> brew START$'
echo "$out" | grep -q '^==> shell START$'
echo "$out" | grep -q '^==> mas START$'
echo "$out" | grep -q '^==> macos START$'
grep -q '^brew upgrade --greedy$' "$CALL_LOG"
grep -q '^mas upgrade$' "$CALL_LOG"
grep -q '^softwareupdate -l$' "$CALL_LOG"
grep -q '^WARN: Homebrew cask upgrades may modify /Applications\.$' "$full_stderr"

UPDATES_TEST_CASE

run_test "flags that turn a module on win over SKIP_MODULES" <<'UPDATES_TEST_CASE'
unskip_home="${tmp_dir}/home-unskip"
unskip_bin="${tmp_dir}/unskip-bin"
mkdir -p "$unskip_home" "$unskip_bin"
write_stub_to_dir "$unskip_bin" uname 'echo Darwin'
write_stub_to_dir "$unskip_bin" mas ':'
write_stub_to_dir "$unskip_bin" softwareupdate ':'
echo 'SKIP_MODULES=mas,rustup,macos' >"${unskip_home}/.updatesrc"
# Print which of the three modules a dry run selects.
selected_with() {
	HOME="$unskip_home" PATH="${unskip_bin}:${BASE_PATH}" "$SCRIPT" --dry-run --no-color "$@" 2>/dev/null |
		sed -nE 's/^==> (mas|rustup|macos) START$/\1/p' | tr '\n' ' '
}
[ "$(selected_with)" = "" ]
[ "$(selected_with --mas-upgrade)" = "mas " ]
[ "$(selected_with --macos-updates)" = "macos " ]
[ "$(selected_with --full)" = "mas macos " ]
[ "$(selected_with --full --no-mas-upgrade)" = "macos " ]
[ "$(selected_with --full --skip mas)" = "macos " ]
# MAS_UPGRADE=1 in the same file does not: SKIP_MODULES wins there.
echo 'MAS_UPGRADE=1' >>"${unskip_home}/.updatesrc"
[ "$(selected_with)" = "" ]

UPDATES_TEST_CASE

setup_python_guard_fixture() {
	rm -f "${stub_bin}/py" "${stub_bin}/python3"

	python_user_base="${tmp_dir}/python-userbase"
	python_site="$(
		PYTHONUSERBASE="$python_user_base" "$SYSTEM_PYTHON3" - <<'PY'
import site

print(site.getusersitepackages())
PY
	)"
	python_system_site="${tmp_dir}/python-system-site"
	# Referenced by heredoc-backed test bodies evaluated through run_test.
	# shellcheck disable=SC2034
	python_path="${python_site}:${python_system_site}"
	mkdir -p "${python_site}/idna-3.1.dist-info" "${python_site}/pyelftools-0.31.dist-info" "${python_site}/unicorn-2.1.2.dist-info" "${python_site}/pwntools-4.15.0.dist-info" "${python_site}/legacyowner-1.0.dist-info" "${python_site}/legacydep-1.0.dist-info" "${python_system_site}/chardet-5.2.0.dist-info"
	cat >"${python_site}/idna-3.1.dist-info/METADATA" <<'EOF'
Metadata-Version: 2.1
Name: idna
Version: 3.1
EOF
	cat >"${python_site}/pyelftools-0.31.dist-info/METADATA" <<'EOF'
Metadata-Version: 2.1
Name: pyelftools
Version: 0.31
EOF
	cat >"${python_site}/unicorn-2.1.2.dist-info/METADATA" <<'EOF'
Metadata-Version: 2.1
Name: unicorn
Version: 2.1.2
EOF
	cat >"${python_site}/pwntools-4.15.0.dist-info/METADATA" <<'EOF'
Metadata-Version: 2.1
Name: pwntools
Version: 4.15.0
Requires-Dist: unicorn!=2.1.3,!=2.1.4,>=2.0.1
EOF
	cat >"${python_site}/legacyowner-1.0.dist-info/METADATA" <<'EOF'
Metadata-Version: 2.1
Name: legacyowner
Version: 1.0
Requires-Dist: legacydep<2
EOF
	cat >"${python_site}/legacydep-1.0.dist-info/METADATA" <<'EOF'
Metadata-Version: 2.1
Name: legacydep
Version: 1.0
EOF
	cat >"${python_system_site}/chardet-5.2.0.dist-info/METADATA" <<'EOF'
Metadata-Version: 2.1
Name: chardet
Version: 5.2.0
EOF

	# shellcheck disable=SC2016
	write_stub python '
if [ "${1:-}" = "-c" ]; then
	code="${2:-}"
	if echo "$code" | grep -q "EXTERNALLY-MANAGED"; then
		echo "1"
		exit 0
	fi
	exec "$SYSTEM_PYTHON3" "$@"
fi

if [ "${1:-}" = "-" ]; then
	exec "$SYSTEM_PYTHON3" "$@"
fi

if [ "${1:-}" = "-m" ] && [ "${2:-}" = "pip" ]; then
	shift 2
	if [ "${1:-}" = "--version" ]; then
		echo "pip 25.0 from /dev/null (python 3.12)"
		exit 0
	fi
	if [ "${1:-}" = "--disable-pip-version-check" ]; then
		shift
	fi
	cmd="${1:-}"
	shift || true
		if [ "$cmd" = "install" ] && [ "${1:-}" = "--help" ]; then
			echo "pip help" >>"$CALL_LOG"
			echo "  --dry-run"
			if [ "${PYTHON_GUARD_NO_REPORT_HELP:-0}" != "1" ]; then
				echo "  --report <file>"
			fi
			if [ "${PYTHON_GUARD_NO_BREAK_HELP:-0}" != "1" ]; then
				echo "  --break-system-packages"
			fi
			exit 0
	fi
		case "$cmd" in
		list)
			echo "python -m pip list $*" >>"$CALL_LOG"
			case "$*" in *--editable*)
				echo "${PYTHON_STUB_EDITABLE:-[]}"
				exit 0
				;;
			"--exclude-editable --format=json"*)
				echo "$PYTHON_STUB_INSTALLED"
				exit 0
				;;
			esac
			if [ "${PYTHON_GUARD_PLANNED_OWNER_CONFLICT:-0}" = "1" ]; then
				echo "[{\"name\":\"legacyowner\",\"version\":\"1.0\",\"latest_version\":\"2.0\"},{\"name\":\"legacydep\",\"version\":\"1.0\",\"latest_version\":\"2.0\"}]"
				exit 0
			fi
			echo "[{\"name\":\"idna\",\"version\":\"3.1\",\"latest_version\":\"3.11\"},{\"name\":\"pyelftools\",\"version\":\"0.31\",\"latest_version\":\"0.32\"},{\"name\":\"unicorn\",\"version\":\"2.1.2\",\"latest_version\":\"2.1.4\"}]"
			exit 0
			;;
	install)
		echo "python -m pip install $*" >>"$CALL_LOG"
		dry_run=0
		report=""
		pkg=""
		pkgs=""
		while [ $# -gt 0 ]; do
			case "$1" in
			--dry-run)
				dry_run=1
				shift
				;;
			--report)
				report="$2"
				shift 2
				;;
			-c)
				echo "constraints: $(tr "\n" " " <"$2")" >>"$CALL_LOG"
				shift 2
				;;
			-*)
				shift
				;;
			*)
				pkg="$1"
				pkgs="${pkgs}${pkgs:+ }$1"
				shift
				;;
			esac
		done
			if [ "$dry_run" -eq 1 ]; then
				case "$pkgs" in
				idna)
					if [ "${PYTHON_GUARD_SYSTEM_ONLY_DEP:-0}" = "1" ]; then
						cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/idna-3.11-py3-none-any.whl"},"metadata":{"name":"idna","version":"3.11","requires_dist":["chardet>=5"]}},{"download_info":{"url":"https://example.invalid/chardet-5.2.0-py3-none-any.whl"},"metadata":{"name":"chardet","version":"5.2.0"}}]}
JSON
						exit 0
					fi
					cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/idna-3.11-py3-none-any.whl"},"metadata":{"name":"idna","version":"3.11"}}]}
JSON
				exit 0
				;;
			pyelftools)
				cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/pyelftools-0.32-py3-none-any.whl"},"metadata":{"name":"pyelftools","version":"0.32","requires_dist":["unicorn>=2"]}}]}
JSON
				exit 0
				;;
				unicorn)
					cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/unicorn-2.1.4-py3-none-any.whl"},"metadata":{"name":"unicorn","version":"2.1.4"}}]}
JSON
					exit 0
					;;
				legacyowner)
					cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/legacyowner-2.0-py3-none-any.whl"},"metadata":{"name":"legacyowner","version":"2.0","requires_dist":["legacydep>=2"]}},{"download_info":{"url":"https://example.invalid/legacydep-2.0-py3-none-any.whl"},"metadata":{"name":"legacydep","version":"2.0"}}]}
JSON
					exit 0
					;;
				legacydep)
					cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/legacydep-2.0-py3-none-any.whl"},"metadata":{"name":"legacydep","version":"2.0"}}]}
JSON
					exit 0
					;;
				"idna pyelftools")
					if [ "${PYTHON_GUARD_COMBINED_CONFLICT:-0}" = "1" ]; then
						cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/idna-3.11-py3-none-any.whl"},"metadata":{"name":"idna","version":"3.11"}},{"download_info":{"url":"https://example.invalid/pyelftools-0.32-py3-none-any.whl"},"metadata":{"name":"pyelftools","version":"0.32"}},{"download_info":{"url":"https://example.invalid/unicorn-2.1.4-py3-none-any.whl"},"metadata":{"name":"unicorn","version":"2.1.4"}}]}
JSON
					exit 0
				fi
				cat >"$report" <<JSON
{"install":[{"download_info":{"url":"https://example.invalid/idna-3.11-py3-none-any.whl"},"metadata":{"name":"idna","version":"3.11"}},{"download_info":{"url":"https://example.invalid/pyelftools-0.32-py3-none-any.whl"},"metadata":{"name":"pyelftools","version":"0.32","requires_dist":["unicorn>=2"]}}]}
JSON
					exit 0
					;;
				esac
				echo "unexpected dry-run package set: $pkgs" >&2
				exit 1
			fi
			echo "pip install human stdout"
			if [ -n "${PYTHON_GUARD_INSTALL_ERROR:-}" ]; then
				echo "$PYTHON_GUARD_INSTALL_ERROR" >&2
				exit 1
			fi
			exit 0
			;;
		check)
			if [ "$#" -eq 0 ]; then
				echo "python -m pip check" >>"$CALL_LOG"
			else
				echo "python -m pip check $*" >>"$CALL_LOG"
			fi
			if [ "${PYTHON_GUARD_CHECK_FAIL:-0}" = "1" ]; then
				echo "pre-existing system package conflict"
				exit 1
			fi
			if [ "${PYTHON_GUARD_CHECK_PARTIAL_FIX:-0}" = "1" ]; then
				check_count=0
				if [ -n "${PYTHON_GUARD_CHECK_STATE:-}" ] && [ -f "$PYTHON_GUARD_CHECK_STATE" ]; then
					check_count="$(cat "$PYTHON_GUARD_CHECK_STATE")"
				fi
				check_count=$((check_count + 1))
				if [ -n "${PYTHON_GUARD_CHECK_STATE:-}" ]; then
					echo "$check_count" >"$PYTHON_GUARD_CHECK_STATE"
				fi
				if [ "${PYTHON_GUARD_CHECK_VOLATILE_STDERR:-0}" = "1" ]; then
					echo "pip check warning $check_count" >&2
				fi
				echo "pre-existing system package conflict"
				if [ "$check_count" -eq 1 ]; then
					echo "pre-existing package conflict resolved by upgrade"
				fi
				exit 1
			fi
			echo "pip check human stdout"
			exit 0
			;;
	esac
fi

echo "python stub: unexpected args: $*" >&2
exit 1
'
}

run_test "--json starts date at most once a second" <<'UPDATES_TEST_CASE'
date_dir="${tmp_dir}/date-bin"
mkdir -p "$date_dir"
# shellcheck disable=SC2016
write_stub_to_dir "$date_dir" date 'echo "date $*" >>"$CALL_LOG"; exec /bin/date "$@"'
: >"$CALL_LOG"
started="$SECONDS"
PATH="${date_dir}:${PATH}" "$SCRIPT" --json --dry-run --no-config >"${tmp_dir}/date-events" 2>/dev/null
if grep -v '"timestamp":"20[0-9-]*T[0-9:]*Z"' "${tmp_dir}/date-events" >&2; then
	echo "Expected a timestamp in every event" >&2
	exit 1
fi
events="$(grep -c . "${tmp_dir}/date-events")"
# One for each second the run touched, and one after the timer restarts.
allowed=$((SECONDS - started + 3))
launches="$(grep -c '^date -u ' "$CALL_LOG")"
if [ "$launches" -gt "$allowed" ] || [ "$events" -le "$allowed" ]; then
	echo "Expected at most ${allowed} date launches for ${events} events, got ${launches}" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python guards externally-managed user-site upgrades" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture

: >"$CALL_LOG"
python_guard_stderr="${tmp_dir}/python-guard-stderr.log"
PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>"$python_guard_stderr"
grep -q '^python -m pip list --outdated --format=json --exclude-editable --user$' "$CALL_LOG"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: --dry-run --report .+ idna$' "$CALL_LOG"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: --dry-run --report .+ pyelftools$' "$CALL_LOG"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: --dry-run --report .+ unicorn$' "$CALL_LOG"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: --dry-run --report .+ idna pyelftools$' "$CALL_LOG"
grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: idna pyelftools$' "$CALL_LOG"
grep -q '^python -m pip check$' "$CALL_LOG"
if grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: unicorn$' "$CALL_LOG"; then
	echo "Expected guarded Python path to skip unsafe unicorn upgrade" >&2
	exit 1
fi
grep -q '^WARN: python: skipping unicorn: pwntools requires unicorn!=2\.1\.3,!=2\.1\.4,>=2\.0\.1, planned unicorn==2\.1\.4$' "$python_guard_stderr"
if [ "$(grep -c '^pip help$' "$CALL_LOG")" -ne 1 ]; then
	echo "Expected one pip help call for all capability checks" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "a checkout in the current directory does not affect Python" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
checkout="${tmp_dir}/python-checkout"
mkdir -p "${checkout}/project.egg-info" "${checkout}/tmp"
printf 'Metadata-Version: 2.1\nName: project\nVersion: 1.0\nRequires-Dist: idna<3.11\n' >"${checkout}/project.egg-info/PKG-INFO"
# The helpers still find their files when TMPDIR is relative.
run_in_checkout() { (cd "$checkout" && TMPDIR=tmp PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only "$1" --no-emoji >/dev/null 2>&1); }
: >"$CALL_LOG"
run_in_checkout python
grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: idna pyelftools$' "$CALL_LOG"
echo 'raise SystemExit("imported from the current directory")' >"${checkout}/json.py"
run_in_checkout python
run_in_checkout node
# PATH can name the project's own Python with a relative folder.
mkdir -p "${checkout}/bin"
printf '#!/usr/bin/env bash\necho project-python >>"$CALL_LOG"\nexec "%s" "$@"\n' "${stub_bin}/python" >"${checkout}/bin/python"
chmod +x "${checkout}/bin/python"
: >"$CALL_LOG"
PATH="bin:$PATH" run_in_checkout python
grep -q '^project-python$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "python guarded user-site ignores superseded planned-owner requirements" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_planned_owner_stderr="${tmp_dir}/python-planned-owner-stderr.log"
PYTHON_GUARD_PLANNED_OWNER_CONFLICT=1 PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>"$python_planned_owner_stderr"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: --dry-run --report .+ legacyowner$' "$CALL_LOG"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: --dry-run --report .+ legacydep$' "$CALL_LOG"
grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: legacyowner$' "$CALL_LOG"
grep -q '^WARN: python: skipping legacydep: legacyowner requires legacydep<2, planned legacydep==2\.0$' "$python_planned_owner_stderr"
if grep -q '^WARN: python: skipping legacyowner:' "$python_planned_owner_stderr"; then
	echo "Expected guarded Python path to ignore old requirements for packages being upgraded" >&2
	exit 1
fi
if grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: legacydep$' "$CALL_LOG"; then
	echo "Expected guarded Python path to install legacydep only through legacyowner plan" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python guarded user-site keeps JSON stdout JSONL-only" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_guard_json_stdout="${tmp_dir}/python-guard-json-stdout.log"
python_guard_json_stderr="${tmp_dir}/python-guard-json-stderr.log"
PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --json --no-emoji >"$python_guard_json_stdout" 2>"$python_guard_json_stderr"
"$SYSTEM_PYTHON3" - "$python_guard_json_stdout" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    lines = [line for line in fh.read().splitlines() if line]
assert lines, "expected JSONL stdout"
for line in lines:
    json.loads(line)
PY
if grep -Eq 'pip (install|check) human stdout' "$python_guard_json_stdout"; then
	echo "Expected guarded Python JSON stdout to contain only JSONL" >&2
	exit 1
fi
grep -q '^pip install human stdout$' "$python_guard_json_stderr"
grep -q '^pip check human stdout$' "$python_guard_json_stderr"

UPDATES_TEST_CASE

run_test "python guarded user-site says why pip failed" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
rc=0
out="$(PYTHON_GUARD_INSTALL_ERROR="ERROR: disk full" PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji --no-color 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^ERROR: python: pip upgrade failed: guarded user-site package set: ERROR: disk full$' <<<"$out"

UPDATES_TEST_CASE

run_test "python guard counts only the copy of a package that Python uses" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
python_copies_stderr="${tmp_dir}/python-copies-stderr.log"
python_checkout="${tmp_dir}/python-checkout"
# The user site has pyelftools 0.31, which accepts any idna, and a pwntools that
# refuses the new unicorn. The checkout in the current directory does not count.
mkdir -p "${python_system_site}/pyelftools-0.20.dist-info" "${python_checkout}/pwntools.egg-info"
printf 'Metadata-Version: 2.1\nName: pwntools\nVersion: 5.0\n' >"${python_checkout}/pwntools.egg-info/PKG-INFO"
printf 'Metadata-Version: 2.1\nName: pyelftools\nVersion: 0.20\nRequires-Dist: idna<3.11\n' >"${python_system_site}/pyelftools-0.20.dist-info/METADATA"
: >"$CALL_LOG"
(
	cd "$python_checkout"
	PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>&1
)
grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: idna pyelftools$' "$CALL_LOG"

# With PYTHONPATH, another copy can come before the user site.
: >"$CALL_LOG"
PYTHONUSERBASE="$python_user_base" PYTHONPATH="${python_system_site}:${python_path}" "$SCRIPT" --only python --no-emoji >/dev/null 2>"$python_copies_stderr"
rm -r "${python_system_site}/pyelftools-0.20.dist-info"
grep -q '^WARN: python: skipping idna: pyelftools requires idna<3\.11, planned idna==3\.11$' "$python_copies_stderr"
grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: pyelftools$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "python guard accepts an installed prerelease that meets a requirement" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
# The new pyelftools requires unicorn>=2. packaging before 26 refuses prereleases
# here unless it is asked for them.
printf 'Metadata-Version: 2.1\nName: unicorn\nVersion: 2.1.0rc1\n' >"${python_site}/unicorn-2.1.2.dist-info/METADATA"
: >"$CALL_LOG"
PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>&1
grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: idna pyelftools$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "python guarded user-site skips system-only dependency installs" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_system_dep_stderr="${tmp_dir}/python-system-dep-stderr.log"
PYTHON_GUARD_SYSTEM_ONLY_DEP=1 PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>"$python_system_dep_stderr"
grep -q '^WARN: python: skipping idna: would install new package(s): chardet$' "$python_system_dep_stderr"
grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: pyelftools$' "$CALL_LOG"
if grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: idna$' "$CALL_LOG"; then
	echo "Expected guarded Python path to skip idna when its dependency is system-only" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python guarded user-site tolerates pre-existing pip check failures" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_check_stdout="${tmp_dir}/python-check-stdout.log"
python_check_stderr="${tmp_dir}/python-check-stderr.log"
PYTHON_GUARD_CHECK_FAIL=1 PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >"$python_check_stdout" 2>"$python_check_stderr"
grep -q '^WARN: python: pip check still reports pre-existing issues after guarded upgrade$' "$python_check_stderr"
grep -q '^pre-existing system package conflict$' "$python_check_stdout"
check_count="$(grep -c '^python -m pip check$' "$CALL_LOG")"
if [ "$check_count" -ne 2 ]; then
	echo "Expected guarded Python path to run pip check before and after install" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python guarded user-site tolerates partially fixed pip check failures" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_partial_check_stdout="${tmp_dir}/python-partial-check-stdout.log"
python_partial_check_stderr="${tmp_dir}/python-partial-check-stderr.log"
python_partial_check_state="${tmp_dir}/python-partial-check-state"
rm -f "$python_partial_check_state"
PYTHON_GUARD_CHECK_PARTIAL_FIX=1 PYTHON_GUARD_CHECK_VOLATILE_STDERR=1 PYTHON_GUARD_CHECK_STATE="$python_partial_check_state" PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >"$python_partial_check_stdout" 2>"$python_partial_check_stderr"
grep -q '^WARN: python: pip check still reports pre-existing issues after guarded upgrade$' "$python_partial_check_stderr"
grep -q '^pre-existing system package conflict$' "$python_partial_check_stdout"
grep -q '^pip check warning 2$' "$python_partial_check_stdout"
if grep -q '^pre-existing package conflict resolved by upgrade$' "$python_partial_check_stdout"; then
	echo "Expected guarded Python path to report only remaining pip check failures" >&2
	exit 1
fi
check_count="$(grep -c '^python -m pip check$' "$CALL_LOG")"
if [ "$check_count" -ne 2 ]; then
	echo "Expected guarded Python path to run pip check before and after partial fix" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python guarded user-site errors when pip lacks dry-run reports" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_no_report_stderr="${tmp_dir}/python-no-report-stderr.log"
set +e
PYTHON_GUARD_NO_REPORT_HELP=1 PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>"$python_no_report_stderr"
no_report_status=$?
set -e
if [ "$no_report_status" -eq 0 ]; then
	echo "Expected guarded Python path to fail in --only mode when pip lacks --report" >&2
	exit 1
fi
grep -q '^ERROR: python: pip is too old for guarded user-site upgrades (--dry-run --report required)$' "$python_no_report_stderr"
if grep -q -- '--dry-run --report' "$CALL_LOG"; then
	echo "Expected guarded Python path to stop before dry-run reports when pip lacks --report" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python guarded user-site skips when pip lacks dry-run reports outside --only" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_no_report_skip_stderr="${tmp_dir}/python-no-report-skip-stderr.log"
python_no_report_skip_out="$(
	PYTHON_GUARD_NO_REPORT_HELP=1 PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --skip brew,shell,linux,node,uv,mas,pipx,rustup,claude,mise,go,macos,repos,bun,pi,skills --no-emoji --no-color 2>"$python_no_report_skip_stderr"
)"
echo "$python_no_report_skip_out" | grep -q '^==> python END (SKIP)'
grep -q '^WARN: python: skipping guarded user-site upgrades: pip does not support --dry-run --report$' "$python_no_report_skip_stderr"
if grep -q -- '--dry-run --report' "$CALL_LOG"; then
	echo "Expected non-only guarded Python path to skip before dry-run reports when pip lacks --report" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python guarded user-site omits break-system flag when pip lacks it" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_no_break_stderr="${tmp_dir}/python-no-break-stderr.log"
PYTHON_GUARD_NO_BREAK_HELP=1 PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>"$python_no_break_stderr"
grep -Eq '^python -m pip install -U --user --only-binary=:all: --dry-run --report .+ idna$' "$CALL_LOG"
grep -Eq '^python -m pip install -U --user --only-binary=:all: --dry-run --report .+ idna pyelftools$' "$CALL_LOG"
grep -q '^python -m pip install -U --user --only-binary=:all: idna pyelftools$' "$CALL_LOG"
if grep -q -- '--break-system-packages' "$CALL_LOG"; then
	echo "Expected guarded Python path to omit unsupported --break-system-packages" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "python skips install when combined guard plan is unsafe" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
python_combined_stderr="${tmp_dir}/python-combined-stderr.log"
PYTHON_GUARD_COMBINED_CONFLICT=1 PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null 2>"$python_combined_stderr"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: --dry-run --report .+ idna pyelftools$' "$CALL_LOG"
if grep -q '^python -m pip install -U --user --break-system-packages --only-binary=:all: idna pyelftools$' "$CALL_LOG"; then
	echo "Expected guarded Python path to skip unsafe combined package set" >&2
	exit 1
fi
if grep -q '^python -m pip check$' "$CALL_LOG"; then
	echo "Expected guarded Python path to skip pip check when combined dry-run is unsafe" >&2
	exit 1
fi
grep -q '^WARN: python: skipping guarded user-site install: pwntools requires unicorn!=2\.1\.3,!=2\.1\.4,>=2\.0\.1, planned unicorn==2\.1\.4$' "$python_combined_stderr"

UPDATES_TEST_CASE

run_test "python break-system-packages opt-in (pip-force)" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
"$SCRIPT" --only python --pip-force --no-emoji >/dev/null
grep -q '^python -m pip list --outdated --format=json --exclude-editable$' "$CALL_LOG"
grep -q '^python -m pip install -U --break-system-packages --no-input idna$' "$CALL_LOG"
grep -q '^python -m pip install -U --break-system-packages --no-input pyelftools$' "$CALL_LOG"
grep -q '^python -m pip install -U --break-system-packages --no-input unicorn$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "python --pip-force omits the break-system flag when pip lacks it" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
PYTHON_GUARD_NO_BREAK_HELP=1 "$SCRIPT" --only python --pip-force --no-emoji >/dev/null
grep -q '^python -m pip install -U --no-input idna$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "python fails when pip cannot read its package index" <<'UPDATES_TEST_CASE'
index_bin="${tmp_dir}/python-index-bin"
mkdir -p "$index_bin"
write_stub_to_dir "$index_bin" uname 'echo Darwin'
# pip prints an empty list and exits 0 all the same; only its log tells.
# shellcheck disable=SC2016
write_stub_to_dir "$index_bin" python '
case "$*" in
*sys.base_prefix* | *EXTERNALLY-MANAGED*) echo 0 ;;
*"list --outdated"*)
	[ -z "${PIP_LOG:-}" ] || printf "%b" "$PIP_STUB_LOG" >"$PIP_LOG"
	echo "[]"
	;;
*"list --editable"*) echo "[]" ;;
*json.load*) cat >/dev/null; printf "%b" "${PIP_STUB_ROWS:-}" ;;
esac'
run_index() { PIP_STUB_LOG="$1" PATH="${index_bin}:${BASE_PATH}" "$SCRIPT" --only python --no-emoji --no-color "${@:2}" 2>&1; }
no_page='2026-01-01T00:00:00,000 Could not fetch URL https://pypi.org/simple'
unreachable="${no_page}/idna/: connection error: no route - skipping\n"
for args in '' --check; do
	rc=0
	# shellcheck disable=SC2086
	out="$(run_index "$unreachable" $args)" || rc=$?
	if [ "$rc" -ne 1 ]; then
		echo "Expected an unreachable package index to fail python ${args}" >&2
		exit 1
	fi
	grep -q 'python.*pip could not read its package index: connection error: no route' <<<"$out"
	# An index without this package, or no request.
	for answered in "${no_page}/own/: 404 Client Error: Not Found for url: x - skipping\n" ''; do
		# shellcheck disable=SC2086
		run_index "$answered" $args >/dev/null
	done
	# Another index answered, but the list may lack packages from this one.
	# shellcheck disable=SC2086
	out="$(run_index "${unreachable}2026-01-01T00:00:00,000   Found link https://x.invalid/a.whl, version: 1\n" $args)"
	grep -q 'pip could not read one of its package indexes: connection error: no route' <<<"$out"
	[ -z "$args" ] || grep -q "python  *can't tell" <<<"$out"
	# shellcheck disable=SC2086
	out="$(PIP_STUB_ROWS='idna\t3.1\t3.2\n' run_index "${unreachable}2026-01-01T00:00:00,000   Found link https://x.invalid/a.whl, version: 1\n" $args)" || [ "$args" = --check ]
	grep -q 'pip could not read one of its package indexes: connection error: no route' <<<"$out"
	grep -q idna <<<"$out"
done

UPDATES_TEST_CASE

run_test "python upgrades pip while no other pip runs" <<'UPDATES_TEST_CASE'
alone_bin="${tmp_dir}/python-alone-bin"
mkdir -p "$alone_bin"
write_stub_to_dir "$alone_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$alone_bin" python '
case "$*" in
*sys.base_prefix* | *EXTERNALLY-MANAGED*) echo 0 ;;
*"list --editable"*) echo "[]" ;;
*json.load*) cat >/dev/null; printf "idna\npip\nsix\n" ;;
*"install -U"*) echo "start ${*: -1}" >>"$CALL_LOG"; sleep 0.3; echo "end ${*: -1}" >>"$CALL_LOG" ;;
esac'
: >"$CALL_LOG"
PATH="${alone_bin}:${BASE_PATH}" "$SCRIPT" --only python --no-emoji >/dev/null 2>&1
diff - "$CALL_LOG" <<'EXPECTED'
start idna
end idna
start pip
end pip
start six
end six
EXPECTED

UPDATES_TEST_CASE

run_test "python holds editable installs at their version" <<'UPDATES_TEST_CASE'
setup_python_guard_fixture
: >"$CALL_LOG"
export PYTHON_STUB_EDITABLE='[{"name":"mylib","version":"1.0.dev1+g1a2b"}]'
export PYTHON_STUB_INSTALLED='[{"name":"idna","version":"3.1"},{"name":"torch","version":"2.9.1.post1+cu130"},{"name":"beta","version":"2.0rc1"},{"name":"distro-info","version":"1.1build1"}]'
"$SCRIPT" --only python --pip-force --no-emoji >/dev/null
grep -Eq '^python -m pip install -U --break-system-packages -c [^ ]+/constraints.txt --no-input idna$' "$CALL_LOG"
# Without the minimums, pip could go back to older releases that fit mylib.
[ "$(grep -c '^constraints: mylib==1.0.dev1+g1a2b idna>=3.1 torch>=2.9.1.post1 $' "$CALL_LOG")" -eq 3 ]
# The guarded path plans with them too.
: >"$CALL_LOG"
PYTHONUSERBASE="$python_user_base" PYTHONPATH="$python_path" "$SCRIPT" --only python --no-emoji >/dev/null
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: -c [^ ]+/constraints.txt --dry-run --report .+ idna pyelftools$' "$CALL_LOG"
grep -Eq '^python -m pip install -U --user --break-system-packages --only-binary=:all: -c [^ ]+/constraints.txt idna pyelftools$' "$CALL_LOG"
unset PYTHON_STUB_EDITABLE PYTHON_STUB_INSTALLED

UPDATES_TEST_CASE

run_test "linux module (apt-get) runs in non-interactive mode" <<'UPDATES_TEST_CASE'
write_stub uname 'echo Linux'
# shellcheck disable=SC2016
write_stub sudo 'echo "sudo $*" >>"$CALL_LOG"; if [ "${1:-}" = "-n" ]; then shift; fi; "$@"'
# shellcheck disable=SC2016
write_stub apt-get 'echo "apt-get $*" >>"$CALL_LOG"'

: >"$CALL_LOG"
"$SCRIPT" --only linux --non-interactive --no-emoji >/dev/null
grep -q '^sudo -n env DEBIAN_FRONTEND=noninteractive apt-get update$' "$CALL_LOG"
grep -q '^sudo -n env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y$' "$CALL_LOG"
grep -q '^apt-get update$' "$CALL_LOG"
grep -q '^apt-get upgrade -y$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "shell module updates Oh My Zsh repos" <<'UPDATES_TEST_CASE'
shell_home="${tmp_dir}/home-shell"
omz_dir="${shell_home}/.oh-my-zsh"
mkdir -p "${omz_dir}/custom/plugins/zsh-autosuggestions"
mkdir -p "${omz_dir}/custom/themes/powerlevel10k"
touch "${omz_dir}/.git"
touch "${omz_dir}/custom/plugins/zsh-autosuggestions/.git"
touch "${omz_dir}/custom/themes/powerlevel10k/.git"

: >"$CALL_LOG"
HOME="$shell_home" "$SCRIPT" --only shell --non-interactive --no-emoji >/dev/null
grep -q "^GIT_TERMINAL_PROMPT=0 git -C ${omz_dir} pull --ff-only$" "$CALL_LOG"
grep -q "^GIT_TERMINAL_PROMPT=0 git -C ${omz_dir}/custom/plugins/zsh-autosuggestions pull --ff-only$" "$CALL_LOG"
grep -q "^GIT_TERMINAL_PROMPT=0 git -C ${omz_dir}/custom/themes/powerlevel10k pull --ff-only$" "$CALL_LOG"
# A trailing slash would leave the package without a name in the change list.
: >"$CALL_LOG"
HOME="$shell_home" ZSH="${omz_dir}/" "$SCRIPT" --only shell --non-interactive --no-emoji >/dev/null
grep -q "^GIT_TERMINAL_PROMPT=0 git -C ${omz_dir} pull --ff-only$" "$CALL_LOG"

UPDATES_TEST_CASE

run_test "uv module runs" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
"$SCRIPT" --only uv --no-emoji >/dev/null
grep -q '^uv self update$' "$CALL_LOG"
grep -q '^uv tool upgrade --all$' "$CALL_LOG"

# A package manager's uv refuses to update itself; that is not a failure.
uv_bin="${tmp_dir}/uv-refusal-bin"
mkdir -p "$uv_bin"
# shellcheck disable=SC2016
write_stub_to_dir "$uv_bin" uv 'echo "uv $*" >>"$CALL_LOG"; if [ "$1" = self ]; then echo "$UV_STUB_ERROR" >&2; exit 2; fi'
for refusal in 'error: Self-update is only available for uv binaries installed via the standalone installation scripts.' \
	'error: uv was installed through an external package manager and cannot update itself.'; do
	: >"$CALL_LOG"
	out="$(UV_STUB_ERROR="$refusal" PATH="${uv_bin}:${PATH}" "$SCRIPT" --only uv --no-emoji --no-color 2>&1)"
	grep -q '^uv: installed by a package manager; skipping uv self update$' <<<"$out"
	grep -q '^==> uv END (OK)' <<<"$out"
	grep -q '^uv tool upgrade --all$' "$CALL_LOG"
done
# Any other failure is reported, but the tools are still upgraded.
: >"$CALL_LOG"
rc=0
out="$(UV_STUB_ERROR='error: network down' PATH="${uv_bin}:${PATH}" "$SCRIPT" --only uv --no-emoji --no-color 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^ERROR: uv: self update failed (error: network down); still upgrading uv tools$' <<<"$out"
grep -q '^uv tool upgrade --all$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "bun module runs global upgrades" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
"$SCRIPT" --only bun --no-emoji >/dev/null
grep -q '^bun update -g$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "bun module treats an empty global install as up to date" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
bun_empty_out="${tmp_dir}/bun-empty.log"
BUN_STUB_UPDATE_ERROR="No package.json, so nothing to update" "$SCRIPT" --only bun --no-emoji --no-color >"$bun_empty_out" 2>&1
grep -q '^bun update -g$' "$CALL_LOG"
grep -q 'bun: no Bun global packages installed; nothing to update' "$bun_empty_out"
grep -q 'bun END (OK)' "$bun_empty_out"

UPDATES_TEST_CASE

run_test "bun module still fails on other update errors" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
bun_fail_out="${tmp_dir}/bun-fail.log"
rc=0
BUN_STUB_UPDATE_ERROR="error: registry unreachable" "$SCRIPT" --only bun --no-emoji --no-color >"$bun_fail_out" 2>&1 || rc=$?
if [ "$rc" -eq 0 ]; then
	echo "Expected bun update failure to fail the module" >&2
	exit 1
fi
grep -q 'error: registry unreachable' "$bun_fail_out"
grep -q 'bun END (FAIL)' "$bun_fail_out"

UPDATES_TEST_CASE

run_test "bun updates itself only where its own installer put it" <<'UPDATES_TEST_CASE'
own_bun_home="${tmp_dir}/home-own-bun"
mkdir -p "${own_bun_home}/.bun/bin"
# shellcheck disable=SC2016
write_stub_to_dir "${own_bun_home}/.bun/bin" bun 'echo "bun $*" >>"$CALL_LOG"
[ "$*" != "outdated -g" ] || { echo "error: missing package.json, nothing outdated" >&2; exit 1; }'
own_bun_dir="${own_bun_home}/.bun"
run_own_bun() { PATH="${own_bun_dir}/bin:${PATH}" "$SCRIPT" --only bun --no-emoji --no-color "$@" 2>&1; }
: >"$CALL_LOG"
HOME="$own_bun_home" run_own_bun >/dev/null
grep -q '^bun upgrade$' "$CALL_LOG"
# The installer puts it into BUN_INSTALL when that is set.
for case in "${own_bun_dir}|1" "${tmp_dir}/elsewhere|0" '|0'; do
	: >"$CALL_LOG"
	BUN_INSTALL="${case%|*}" run_own_bun >/dev/null
	[ "$(grep -c '^bun upgrade$' "$CALL_LOG")" -eq "${case#*|}" ]
done
# Some set BUN_INSTALL to the folder of a Bun that a package manager installed.
for dir in data Cellar mise npm/lib/node_modules; do
	mkdir -p "${own_bun_home}/${dir}"
	cp -R "${own_bun_home}/.bun" "${own_bun_home}/${dir}/bun"
done
mkdir "${own_bun_home}/opt" "${own_bun_home}/npm/bin" "${own_bun_home}/old-macos"
ln -s ../Cellar/bun "${own_bun_home}/opt/bun"
ln -s ../lib/node_modules/bun/bin/bun "${own_bun_home}/npm/bin/bun"
# readlink has no -f before macOS 12.3.
# shellcheck disable=SC2016
write_stub_to_dir "${own_bun_home}/old-macos" readlink '[ "$1" != -f ] || { echo "readlink: illegal option -- f" >&2; exit 1; }
exec /usr/bin/readlink "$@"'
for old in '' "${own_bun_home}/old-macos:"; do
	for case in 'data/bun|1' 'opt/bun|0' 'mise/bun|0' 'npm|0'; do
		own_bun_dir="${own_bun_home}/${case%|*}"
		: >"$CALL_LOG"
		PATH="${old}${PATH}" BUN_INSTALL="$own_bun_dir" run_own_bun >/dev/null
		[ "$(grep -c '^bun upgrade$' "$CALL_LOG")" -eq "${case#*|}" ]
	done
done
own_bun_dir="${own_bun_home}/.bun"
# Bun cannot say whether it would update itself, so a check does not either.
out="$(HOME="$own_bun_home" run_own_bun --check)"
grep -q "^  bun       can't tell (bun cannot check for its own update)$" <<<"$out"
out="$(run_own_bun --check)"
grep -q '^  bun       up to date$' <<<"$out"

UPDATES_TEST_CASE

run_test "closing recap explains failures and skips and suggests a retry" <<'UPDATES_TEST_CASE'
recap_skip=(--skip "brew,shell,repos,linux,winget,node,python,uv,mas,pipx,rustup,gh,claude,codex,opencode,cursor,pi,skills,mise,macos")
recap_out="${tmp_dir}/recap.log"
rc=0
BUN_STUB_UPDATE_ERROR="error: boom" "$SCRIPT" "${recap_skip[@]}" --no-color >"$recap_out" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
grep -q '^Results$' "$recap_out"
# The tool's own words, right away and again in the recap.
grep -q '^ERROR: bun: bun update -g exited 1: error: boom$' "$recap_out"
grep -Eq '^  ✗ bun +[0-9]+s  bun update -g exited 1: error: boom$' "$recap_out"
grep -Eq '^  – go +no binaries installed with go install found$' "$recap_out"
# The stable summary stays after the recap, and the retry hint comes last.
results_line="$(grep -n '^Results$' "$recap_out" | cut -d: -f1)"
summary_line="$(grep -n '^==> SUMMARY ' "$recap_out" | cut -d: -f1)"
[ "$results_line" -lt "$summary_line" ]
# The hint names the failed modules.
[ "$(tail -n 1 "$recap_out")" = "Retry just the failures: re-run the same command with --only bun" ]
# With --only bun, the same --require would be a usage error.
rc=0
BUN_STUB_UPDATE_ERROR="error: boom" "$SCRIPT" "${recap_skip[@]}" --require go --no-color >"$recap_out" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
[ "$(tail -n 1 "$recap_out")" = "Retry just the failures: re-run the same command with --only bun and without --require" ]

"$SCRIPT" "${recap_skip[@]}" --no-color --no-emoji --dry-run >"$recap_out" 2>&1
grep -q '^Results (dry run)$' "$recap_out"
grep -Eq '^  ok   bun +[0-9]+s  would run$' "$recap_out"
# A preview must not read like a finished update.
[ "$(head -n 1 "$recap_out")" = "Dry run: showing what would run. Nothing will be changed." ]
[ "$(tail -n 1 "$recap_out")" = "Dry run finished. Nothing was changed. To apply it, run the same command without --dry-run." ]
grep -Eq '^  skip go +no binaries installed with go install found$' "$recap_out"

# --log-file accepts paths that start with "-" (dirname/mkdir/tee get "--").
dash_log_dir="${tmp_dir}/dash-log-cwd"
mkdir -p "$dash_log_dir"
(cd "$dash_log_dir" && "$SCRIPT" --log-file -run.log --only bun --dry-run --no-color >/dev/null 2>&1)
grep -q '^==> SUMMARY ' "${dash_log_dir}/-run.log"

# --strict says that later modules never ran.
rc=0
BUN_STUB_UPDATE_ERROR="error: boom" "$SCRIPT" --only bun,go --strict --no-color >"$recap_out" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
grep -q '^Stopped at the first failure (--strict)\.$' "$recap_out"
if grep -q '==> go START' "$recap_out"; then
	echo "Expected --strict to stop before go" >&2
	exit 1
fi
grep -q '^  – not run: go$' "$recap_out"

# The recap and retry hint are human-only; JSONL stdout never carries them.
rc=0
recap_json="${tmp_dir}/recap.jsonl"
BUN_STUB_UPDATE_ERROR="error: boom" "$SCRIPT" "${recap_skip[@]}" --json --no-color >"$recap_json" 2>"$recap_out" || rc=$?
[ "$rc" -eq 1 ]
if grep -Eq 'Retry just|Results' "$recap_json"; then
	echo "Expected the recap to stay out of JSONL" >&2
	exit 1
fi
grep -q '"event":"error","module":"bun","message":"bun: bun update -g exited 1: error: boom"' "$recap_json"
[ "$(tail -n 1 "$recap_out")" = "Retry just the failures: re-run the same command with --only bun" ]

# --log-level warn keeps what failed and what to do next, and nothing else.
rc=0
BUN_STUB_UPDATE_ERROR="error: boom" "$SCRIPT" --only bun,rustup --no-color --log-level warn >"$recap_out" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
grep -Eq '^  ✗ bun +[0-9]+s  bun update -g exited 1: error: boom$' "$recap_out"
if grep -Eq '^  ✓|^Changed|^Warnings' "$recap_out"; then
	echo "Expected --log-level warn to list only failures" >&2
	exit 1
fi
grep -q '^==> SUMMARY ' "$recap_out"
[ "$(tail -n 1 "$recap_out")" = "Retry just the failures: re-run the same command with --only bun" ]
"$SCRIPT" --only rustup --no-color --log-level warn >"$recap_out" 2>&1
if grep -Eq '^(Results|Retry just)' "$recap_out"; then
	echo "Expected no recap at --log-level warn when nothing failed" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "closing recap folds missing tools and says what changed" <<'UPDATES_TEST_CASE'
fold_bin="${tmp_dir}/fold-bin"
fold_home="${tmp_dir}/home-fold"
mkdir -p "$fold_bin" "$fold_home"
write_stub_to_dir "$fold_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$fold_bin" pipx '
case "$*" in
"list --short") if [ -e "$HOME/upgraded" ]; then echo "black 26.3.0"; else echo "black 26.1.0"; fi ;;
upgrade-all) [ -z "${PIPX_STUB_UPGRADES:-}" ] || touch "$HOME/upgraded" ;;
esac'
write_stub_to_dir "$fold_bin" softwareupdate 'echo "* Label: macOS 27.3"'
# GitHub's Ubuntu image has gh in /usr/bin.
run_fold() { env HOME="$fold_home" PATH="${fold_bin}:${BASE_PATH}" "$SCRIPT" --skip brew,shell,repos,node,python,go,gh --macos-updates --no-color "$@" 2>&1; }
out="$(run_fold)"
grep -q '^  – not installed: bun, uv, rustup, claude, codex, opencode, cursor, pi, skills, mise$' <<<"$out"
grep -Eq '^  ✓ pipx +[0-9]+s  no changes$' <<<"$out"
# Listing an update is not installing it.
grep -Eq '^  ✓ macos +[0-9]+s  listed only; install them in System Settings > General > Software Update$' <<<"$out"
if grep -Eq '^  – (bun|mise)|^Rust' <<<"$out"; then
	echo "Expected missing tools to share one line and have no title" >&2
	exit 1
fi
out="$(PIPX_STUB_UPGRADES=1 run_fold --no-emoji)"
grep -Eq '^  ok   pipx +[0-9]+s  1 changed$' <<<"$out"
grep -q '^  skip not installed: bun, uv, ' <<<"$out"

UPDATES_TEST_CASE

run_test "failure reasons quote the line that explains a failure" <<'UPDATES_TEST_CASE'
sed '/^ORIGINAL_ARGS=(/,$d' "$SCRIPT" >"${tmp_dir}/updates-functions"
reason() { printf "$1" >"${tmp_dir}/reason.log"; "$SYSTEM_BASH" -c '. "$1"; failure_reason "$2"' _ "${tmp_dir}/updates-functions" "${tmp_dir}/reason.log"; }
[ "$(reason 'npm error code E404\nnpm error 404 Not Found - GET x\nnpm error A complete log of this run can be found in: y\n')" = "npm error 404 Not Found - GET x" ]
[ "$(reason 'Updating\n\033[31merror\033[0m: no route\n\nTry again later.\n')" = "error: no route" ]
[ "$(reason 'From host\nfatal: Not possible to fast-forward, aborting.\n')" = "fatal: Not possible to fast-forward, aborting." ]
[ "$(reason '10%%\r20%%\rcurl: (6) Could not resolve host\n\n')" = "curl: (6) Could not resolve host" ]
[ "$(reason '\n \n')" = "" ]
# Bytes that are not UTF-8 would make a JSONL event invalid: Latin-1, an overlong
# form, a surrogate, and a character that the 200-byte limit cuts in half.
[ "$(reason 'error: r\351seau \300\257\355\240\200caf\303\251 \342\234\227 \360\237\220\215\n')" = "error: rseau café ✗ 🐍" ]
long="$(printf 'error: %0192d' 0)"
[ "$(reason "${long}é")" = "$long" ]

UPDATES_TEST_CASE

run_test "the recap shortens only paths under the home directory" <<'UPDATES_TEST_CASE'
recap_home="${tmp_dir}/recap-home"
mkdir -p "$recap_home"
echo "CLAUDE_CHANNEL=/mnt${recap_home}/a:${recap_home}/b" >"${recap_home}/.updatesrc"
out="$(HOME="$recap_home" "$SCRIPT" --only bun --dry-run --no-color 2>/dev/null)"
grep -Fq "(got: /mnt${recap_home}/a:~/b)" <<<"$out"

UPDATES_TEST_CASE

run_test "mise module runs" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
"$SCRIPT" --only mise --no-emoji >/dev/null
grep -q '^mise self-update$' "$CALL_LOG"
grep -q '^mise upgrade$' "$CALL_LOG"
: >"$CALL_LOG"
"$SCRIPT" --only mise -n --no-emoji >/dev/null
grep -q '^mise self-update --yes$' "$CALL_LOG"

mise_bin="${tmp_dir}/mise-refusal-bin"
mkdir -p "$mise_bin"
# shellcheck disable=SC2016
write_stub_to_dir "$mise_bin" mise 'echo "mise $*" >>"$CALL_LOG"
case "$1" in
self-update) exit 1 ;;
doctor) echo "self_update_available: $MISE_STUB_AVAILABLE"; exit 1 ;;
esac'
for case in 'no|0' 'yes|1'; do
	: >"$CALL_LOG"
	rc=0
	out="$(MISE_STUB_AVAILABLE="${case%|*}" PATH="${mise_bin}:${PATH}" "$SCRIPT" --only mise --no-emoji --no-color 2>&1)" || rc=$?
	[ "$rc" -eq "${case#*|}" ]
	grep -q '^mise upgrade$' "$CALL_LOG"
done
grep -q '^ERROR: mise: self-update failed; still upgrading mise tools$' <<<"$out"

UPDATES_TEST_CASE

run_test "go module needs something to update in --only mode" <<'UPDATES_TEST_CASE'
go_home_empty="${tmp_dir}/home-go-empty"
mkdir -p "$go_home_empty"
set +e
out="$(HOME="$go_home_empty" "$SCRIPT" --only go --no-emoji --no-color 2>&1)"
rc=$?
set -e
if [ "$rc" -ne 1 ]; then
	echo "Expected exit code 1 when --only go has nothing to update" >&2
	exit 1
fi
grep -Fq 'go: no binaries installed with go install found (GO_BINARIES in ~/.updatesrc can list them)' <<<"$out"

UPDATES_TEST_CASE

run_test "go module installs configured binaries (defaults to @latest)" <<'UPDATES_TEST_CASE'
go_home="${tmp_dir}/home-go"
mkdir -p "$go_home"
cat >"${go_home}/.updatesrc" <<EOF
GO_BINARIES="golang.org/x/tools/gopls,github.com/go-delve/delve/cmd/dlv@v1.2.3"
EOF
: >"$CALL_LOG"
HOME="$go_home" "$SCRIPT" --only go --no-emoji --no-color >/dev/null
grep -q '^go install golang.org/x/tools/gopls@latest$' "$CALL_LOG"
grep -q '^go install github.com/go-delve/delve/cmd/dlv@v1.2.3$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "go module detects and updates installed binaries" <<'UPDATES_TEST_CASE'
go_detect_bin="${tmp_dir}/go-detect-bin"
go_detect_path="${tmp_dir}/go-detect-path"
mkdir -p "$go_detect_bin" "${go_detect_path}/bin"
touch "${go_detect_path}/bin/one"
# shellcheck disable=SC2016
write_stub_to_dir "$go_detect_bin" go 'echo "go $*" >>"$CALL_LOG"
# A go.mod here asks for a newer Go, which go would download for these commands.
case "$1" in env | version) [ "${GOTOOLCHAIN:-}" = local ] || exit 1 ;; esac
[ -z "${GO_STUB_ERROR:-}" ] || { echo "$GO_STUB_ERROR" >&2; exit 2; }
case "$1 $2" in
"env GOBIN") ;;
"env GOPATH") echo "${GO_STUB_PATH:+$GO_STUB_PATH:/second}" ;;
"version -m")
	bin() { printf "%s: go1.25.7 X:nodwarf5\n\tpath\t%s\n\tmod\t%s\t%s\t%s\n\tbuild\t-compiler=gc\n%b" "$@"; }
	bin /b/old example.com/tools/old example.com/tools v1.9.0 h1:x= ""
	bin /b/current example.com/current example.com/current v2.0.0 h1:x= ""
	bin /b/tagged example.com/tagged example.com/tagged v0.1.0 h1:x= "\tbuild\t-tags=extended,fast\n"
	bin /b/local example.com/local example.com/local v1.0.0 "" ""
	bin /b/devel example.com/devel example.com/devel "(devel)" "" ""
	bin /b/commit example.com/commit example.com/commit v1.0.1-0.20250101000000-abcdefabcdef h1:x= ""
	bin /b/ahead example.com/ahead example.com/ahead v3.0.0 h1:x= ""
	bin /b/major example.com/major/v2 example.com/major/v2 v2.0.0 h1:x= ""
	;;
"list -m")
	[ "$PWD" = / ] || exit 9
	# After a failed lookup, go list -e puts the query into .Version.
	case "$*" in *"{{if not .Error}}{{.Version}}{{end}}"*) unknown="" ;; *) unknown=latest ;; esac
	printf "example.com/tools v1.10.0\nexample.com/current v2.0.0\nexample.com/tagged v0.2.0\nexample.com/ahead v2.9.0\nexample.com/major/v2 v2.1.0\n"
	;;
esac'
go_detect_home="${tmp_dir}/home-go-detect"
mkdir -p "$go_detect_home"
go_detect() { GO_STUB_PATH="$go_detect_path" HOME="$go_detect_home" PATH="${go_detect_bin}:${PATH}" "$SCRIPT" --only go --no-emoji --no-color "$@" 2>&1; }
: >"$CALL_LOG"
go_detect >/dev/null
printf 'go install %s\n' example.com/tools/old@latest "-tags=extended,fast example.com/tagged@latest" example.com/major/v2@latest | diff - <(grep '^go install' "$CALL_LOG")
: >"$CALL_LOG"
out="$(go_detect --dry-run)"
grep -q '^DRY RUN: go install example.com/tools/old@latest (if newer than v1.9.0)$' <<<"$out"
if grep -Eq '^go (install|list)' "$CALL_LOG"; then
	echo "Expected a dry run not to install or look up versions" >&2
	exit 1
fi
# --check names binaries by file, not by the last part of the package path.
rc=0
out="$(go_detect --check)" || rc=$?
[ "$rc" -eq 3 ]
[ "$(grep -c '^              ' <<<"$out")" -eq 3 ]
grep -q '^              major v2.0.0 -> v2.1.0$' <<<"$out"
# Without a GOPATH there is nothing to look at, least of all /bin.
: >"$CALL_LOG"
rc=0
GO_STUB_PATH="" HOME="$go_detect_home" PATH="${go_detect_bin}:${PATH}" "$SCRIPT" --only go --check >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 1 ]
if grep -q '^go version' "$CALL_LOG"; then
	echo "Expected no search without a GOPATH" >&2
	exit 1
fi
# A run would install these, which a check cannot foresee.
unchecked='(cannot compare example.com/new, example.com/current@v1.0.0)'
for case in "example.com/new,example.com/current@v1.0.0|can't tell ${unchecked}|0" \
	"example.com/new,example.com/current@v1.0.0,example.com/ahead|can't tell ${unchecked}|0" \
	"example.com/new,example.com/current@v1.0.0,example.com/major/v2@latest|1 outdated ${unchecked}|3" \
	"example.com/current@v2.0.0,example.com/ahead|up to date|0" "example.com/current@v2.0.0|up to date|0"; do
	IFS='|' read -r binaries expected expected_rc <<<"$case"
	echo "GO_BINARIES=${binaries}" >"${go_detect_home}/.updatesrc"
	rc=0
	out="$(go_detect --check)" || rc=$?
	[ "$rc" -eq "$expected_rc" ]
	grep -Fxq "  go        ${expected}" <<<"$out"
done
rm "${go_detect_home}/.updatesrc"
# An unknown newest version is an error, not a silent skip.
sed -i.bak 's/example.com\/ahead v2.9.0/example.com\/ahead $unknown/' "${go_detect_bin}/go"
rc=0
out="$(go_detect)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^ERROR: go: could not find the latest version of example.com/ahead$' <<<"$out"
rc=0
out="$(go_detect --check)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  go        failed (could not find the newest version of ahead)$' <<<"$out"
grep -q '^              major v2.0.0 -> v2.1.0$' <<<"$out"
# A go that cannot run is not the same as having no binaries.
for option in --dry-run --check; do
	rc=0
	out="$(GO_STUB_ERROR='go: cannot find GOROOT directory: /gone' go_detect "$option")" || rc=$?
	[ "$rc" -eq 1 ]
	grep -q '^go: cannot find GOROOT directory: /gone$' <<<"$out"
	grep -q '^ERROR: go: go env failed$' <<<"$out"
done

UPDATES_TEST_CASE

run_test "repos module takes custom patterns and asks before running scripts" <<'UPDATES_TEST_CASE'
write_git_ready_stub
patterns_home="${tmp_dir}/home-patterns"
for repo in dotfiles "work/my app" work/api aman-x-setup ignored; do
	mkdir -p "${patterns_home}/GitRepos/${repo}/.git" "${patterns_home}/GitRepos/${repo}/scripts"
	# shellcheck disable=SC2016
	printf '#!/bin/sh\necho "script $PWD" >>"$CALL_LOG"\n' >"${patterns_home}/GitRepos/${repo}/scripts/update.sh"
	chmod +x "${patterns_home}/GitRepos/${repo}/scripts/update.sh"
done
echo 'REPOS_PATTERNS=dotfiles, work/*/, work/api' >"${patterns_home}/.updatesrc"
: >"$CALL_LOG"
HOME="$patterns_home" "$SCRIPT" --only repos --no-color >/dev/null 2>&1
[ "$(grep -c ' pull --ff-only$' "$CALL_LOG")" -eq 3 ]
grep -Fq "${patterns_home}/GitRepos/work/my app pull --ff-only" "$CALL_LOG"
if grep -Eq '^script |ignored|aman-x' "$CALL_LOG"; then
	echo "Expected only the matching repos and none of their scripts" >&2
	exit 1
fi
echo 'REPOS_RUN_SCRIPTS=1' >>"${patterns_home}/.updatesrc"
: >"$CALL_LOG"
HOME="$patterns_home" "$SCRIPT" --only repos --no-color >/dev/null 2>&1
[ "$(grep -c '^script ' "$CALL_LOG")" -eq 3 ]
# Without patterns, the default repos still run their script unless turned off.
for case in '|1' 'REPOS_RUN_SCRIPTS=0|0'; do
	echo "${case%|*}" >"${patterns_home}/.updatesrc"
	: >"$CALL_LOG"
	HOME="$patterns_home" "$SCRIPT" --only repos --no-color >/dev/null 2>&1
	[ "$(grep -c '^script .*/aman-x-setup$' "$CALL_LOG")" -eq "${case#*|}" ]
	[ "$(grep -c ' pull --ff-only$' "$CALL_LOG")" -eq 1 ]
done

UPDATES_TEST_CASE

run_test "gh module upgrades extensions" <<'UPDATES_TEST_CASE'
gh_bin="${tmp_dir}/gh-bin"
mkdir -p "$gh_bin"
# shellcheck disable=SC2016
write_stub_to_dir "$gh_bin" gh 'echo "gh $*" >>"$CALL_LOG"
case "$*" in "extension list") printf "%s" "$GH_STUB_LIST"; exit "${GH_STUB_RC:-0}" ;; esac'
run_gh() { env "$@" PATH="${gh_bin}:${PATH}" "$SCRIPT" --only gh --no-emoji --no-color 2>&1; }
: >"$CALL_LOG"
run_gh "GH_STUB_LIST=gh stack	github/gh-stack	v0.1.1" >/dev/null
grep -q '^gh extension upgrade --all$' "$CALL_LOG"
: >"$CALL_LOG"
out="$(run_gh GH_STUB_LIST=)"
grep -q '^Skipping gh: no gh extensions installed\.$' <<<"$out"
if out="$(run_gh GH_STUB_LIST= GH_STUB_RC=4)"; then
	echo "Expected --only gh to fail when gh cannot list extensions" >&2
	exit 1
fi
if grep -q 'upgrade' "$CALL_LOG"; then
	echo "Expected no upgrade without a list of extensions" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "codex, opencode, and cursor update only standalone installs" <<'UPDATES_TEST_CASE'
ai_dir="${tmp_dir}/ai-cli"
mkdir -p "${ai_dir}/bin" "${ai_dir}/lib/node_modules/codex" "${ai_dir}/Cellar/opencode"
# shellcheck disable=SC2016
for tool in codex opencode cursor-agent; do
	write_stub_to_dir "${ai_dir}/bin" "$tool" 'echo "$(basename "$0") $*" >>"$CALL_LOG"; [ -z "${AI_STUB_ERROR:-}" ] || { echo "$AI_STUB_ERROR" >&2; exit 1; }'
done
run_ai() { env "$@" PATH="${ai_dir}/bin:${PATH}" "$SCRIPT" --only codex,opencode,cursor --no-emoji --no-color 2>&1; }
: >"$CALL_LOG"
run_ai A=1 >/dev/null
printf 'codex update\nopencode upgrade\ncursor-agent update\n' | diff - <(grep -v -- ' --version$' "$CALL_LOG")
# Codex refuses when it cannot tell how it was installed; other failures count.
rc=0
out="$(run_ai 'AI_STUB_ERROR=Error: Could not detect the Codex installation method. Please update manually')" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^==> codex END (SKIP)' <<<"$out"
grep -q '^==> SUMMARY ok=0 skip=1 fail=2 .*failures=opencode,cursor$' <<<"$out"
# A package manager's copy belongs to that manager.
mv "${ai_dir}/bin/codex" "${ai_dir}/lib/node_modules/codex/codex"
mv "${ai_dir}/bin/opencode" "${ai_dir}/Cellar/opencode/opencode"
ln -s "${ai_dir}/lib/node_modules/codex/codex" "${ai_dir}/bin/codex"
ln -s "${ai_dir}/Cellar/opencode/opencode" "${ai_dir}/bin/opencode"
# readlink has no -f before macOS 12.3.
mkdir "${ai_dir}/old-macos"
write_stub_to_dir "${ai_dir}/old-macos" readlink '[ "$1" != -f ] || { echo "readlink: illegal option -- f" >&2; exit 1; }
exec /usr/bin/readlink "$@"'
out="$(PATH="${ai_dir}/old-macos:${PATH}" run_ai A=1)"
[ "$(grep -c '^Skipping .*, which updates it\.$' <<<"$out")" -eq 2 ]
: >"$CALL_LOG"
out="$(run_ai A=1)"
grep -q '^Skipping codex: installed by npm, which updates it\.$' <<<"$out"
grep -q '^Skipping opencode: installed by Homebrew, which updates it\.$' <<<"$out"
[ "$(grep -v -- ' --version$' "$CALL_LOG")" = "cursor-agent update" ]
# Homebrew leaves casks alone unless the run upgrades them.
mkdir -p "${ai_dir}/Caskroom/codex"
mv "${ai_dir}/lib/node_modules/codex/codex" "${ai_dir}/Caskroom/codex/codex"
ln -sf "${ai_dir}/Caskroom/codex/codex" "${ai_dir}/bin/codex"
cask_note='installed as a Homebrew cask; upgrade casks with --brew-mode casks or --full'
grep -q "^Skipping codex: ${cask_note}\.$" <<<"$(run_ai A=1)"
out="$(PATH="${ai_dir}/bin:${PATH}" "$SCRIPT" --only codex --check --no-color 2>&1)"
grep -q "^  codex     skipped (${cask_note})$" <<<"$out"
out="$(PATH="${ai_dir}/bin:${PATH}" "$SCRIPT" --only codex --brew-mode casks --no-emoji --no-color 2>&1)"
grep -q '^Skipping codex: installed by Homebrew, which updates it\.$' <<<"$out"

UPDATES_TEST_CASE

run_test "repos module updates git repos" <<'UPDATES_TEST_CASE'
repos_home="${tmp_dir}/home-repos"
repos_dir="${repos_home}/GitRepos"
mkdir -p "${repos_dir}/aman-claude-code-setup"
mkdir -p "${repos_dir}/aman-codex-setup"
mkdir -p "${repos_dir}/aman-claude-code-setup/.git"
mkdir -p "${repos_dir}/aman-codex-setup/.git"
write_git_ready_stub
: >"$CALL_LOG"
HOME="$repos_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color >/dev/null 2>&1
grep -q "git -C ${repos_dir}/aman-claude-code-setup pull --ff-only" "$CALL_LOG"
grep -q "git -C ${repos_dir}/aman-codex-setup pull --ff-only" "$CALL_LOG"

UPDATES_TEST_CASE

run_test "repos module respects REPOS_DIR config" <<'UPDATES_TEST_CASE'
repos_config_home="${tmp_dir}/home-repos-config"
repos_config_dir="${repos_config_home}/custom-repos"
mkdir -p "${repos_config_dir}/aman-test-setup"
mkdir -p "${repos_config_dir}/aman-test-setup/.git"
cat >"${repos_config_home}/.updatesrc" <<UPDATESRC
REPOS_DIR=${repos_config_dir}
UPDATESRC
write_git_ready_stub
: >"$CALL_LOG"
HOME="$repos_config_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color >/dev/null 2>&1
grep -q "git -C ${repos_config_dir}/aman-test-setup pull --ff-only" "$CALL_LOG"

UPDATES_TEST_CASE

run_test "repos module skips when no repos exist" <<'UPDATES_TEST_CASE'
repos_empty_home="${tmp_dir}/home-repos-empty"
mkdir -p "${repos_empty_home}/GitRepos"
out="$(HOME="$repos_empty_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color 2>&1)" || true
echo "$out" | grep -q 'repos END (SKIP)'

UPDATES_TEST_CASE

run_test "repos module dry-run shows post-pull script" <<'UPDATES_TEST_CASE'
repos_dry_home="${tmp_dir}/home-repos-dry"
repos_dry_dir="${repos_dry_home}/GitRepos"
mkdir -p "${repos_dry_dir}/aman-dry-setup/.git"
mkdir -p "${repos_dry_dir}/aman-dry-setup/scripts"
printf '#!/bin/bash\necho ok\n' >"${repos_dry_dir}/aman-dry-setup/scripts/update.sh"
chmod +x "${repos_dry_dir}/aman-dry-setup/scripts/update.sh"
out="$(HOME="$repos_dry_home" "$SCRIPT" --dry-run --only repos --no-emoji --no-color 2>&1)"
echo "$out" | grep -q "DRY RUN: git -C ${repos_dry_dir}/aman-dry-setup pull --ff-only"
echo "$out" | grep -q "DRY RUN: (cd ${repos_dry_dir}/aman-dry-setup && ./scripts/update.sh)"

UPDATES_TEST_CASE

run_test "repos module preflights Git state and updates only eligible repos" <<'UPDATES_TEST_CASE'
git_sync_home="${tmp_dir}/home-repos-git-sync"
git_sync_dir="${git_sync_home}/GitRepos"
git_sync_fixtures="${tmp_dir}/repos-git-fixtures"
mkdir -p "$git_sync_dir" "$git_sync_fixtures"
create_tracked_git_repo "${git_sync_dir}/aman-clean-setup" "$git_sync_fixtures" clean
mkdir -p "${git_sync_dir}/aman-clean-setup/scripts"
cat >"${git_sync_dir}/aman-clean-setup/scripts/update.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'ran\n' >>"$POST_PULL_MARKER"
EOF
chmod +x "${git_sync_dir}/aman-clean-setup/scripts/update.sh"
git_test_commit "${git_sync_dir}/aman-clean-setup" "add post-pull"
"$SYSTEM_GIT" -C "${git_sync_dir}/aman-clean-setup" push -q
printf 'untracked files do not make a tracked worktree dirty\n' >"${git_sync_dir}/aman-clean-setup/untracked.txt"

mkdir -p "${git_sync_dir}/aman-local-only-setup"
"$SYSTEM_GIT" init -q "${git_sync_dir}/aman-local-only-setup"
"$SYSTEM_GIT" -C "${git_sync_dir}/aman-local-only-setup" checkout -q -b local-work
printf 'local\n' >"${git_sync_dir}/aman-local-only-setup/tracked.txt"
git_test_commit "${git_sync_dir}/aman-local-only-setup" "local only"

create_tracked_git_repo "${git_sync_dir}/aman-dirty-setup" "$git_sync_fixtures" dirty
printf 'dirty\n' >>"${git_sync_dir}/aman-dirty-setup/tracked.txt"

create_tracked_git_repo "${git_sync_dir}/aman-detached-setup" "$git_sync_fixtures" detached
"$SYSTEM_GIT" -C "${git_sync_dir}/aman-detached-setup" checkout -q --detach

create_tracked_git_repo "${git_sync_dir}/aman-gone-setup" "$git_sync_fixtures" gone
"$SYSTEM_GIT" -C "${git_sync_dir}/aman-gone-setup" push -q -u origin main:feature
"$SYSTEM_GIT" -C "${git_sync_dir}/aman-gone-setup" push -q origin --delete feature
"$SYSTEM_GIT" -C "${git_sync_dir}/aman-gone-setup" fetch -q --prune origin

cat >"${git_sync_home}/.updatesrc" <<EOF
REPOS_DIR=${git_sync_dir}
EOF
post_pull_marker="${tmp_dir}/post-pull-marker"
git_sync_stderr="${tmp_dir}/repos-git-sync-stderr.log"
out="$(PATH="$BASE_PATH" HOME="$git_sync_home" POST_PULL_MARKER="$post_pull_marker" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color 2>"$git_sync_stderr")"
echo "$out" | grep -q '^==> repos END (OK)'
grep -q '^ran$' "$post_pull_marker"
grep -q 'aman-local-only-setup.*no upstream' "$git_sync_stderr"
grep -q 'aman-dirty-setup.*uncommitted changes' "$git_sync_stderr"
grep -q 'aman-gone-setup.*no upstream' "$git_sync_stderr"
grep -q 'aman-detached-setup.*detached HEAD' "$git_sync_stderr"
# The closing recap resurfaces warnings that scrolled past, home-relative.
echo "$out" | grep -Eq '^  ok   repos +[0-9]+s  4 warnings$'
echo "$out" | grep -q '^Warnings (4)$'
echo "$out" | grep -q '^  repos: git: ~/GitRepos/aman-dirty-setup: worktree has uncommitted changes$'

UPDATES_TEST_CASE

run_test "repos module skips when every Git repo is ineligible" <<'UPDATES_TEST_CASE'
git_all_skip_home="${tmp_dir}/home-repos-all-skip"
git_all_skip_dir="${git_all_skip_home}/GitRepos"
mkdir -p "${git_all_skip_dir}/aman-local-only-setup"
"$SYSTEM_GIT" init -q "${git_all_skip_dir}/aman-local-only-setup"
"$SYSTEM_GIT" -C "${git_all_skip_dir}/aman-local-only-setup" checkout -q -b local-work
printf 'local\n' >"${git_all_skip_dir}/aman-local-only-setup/tracked.txt"
git_test_commit "${git_all_skip_dir}/aman-local-only-setup" "local only"
cat >"${git_all_skip_home}/.updatesrc" <<EOF
REPOS_DIR=${git_all_skip_dir}
EOF
out="$(PATH="$BASE_PATH" HOME="$git_all_skip_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color 2>/dev/null)"
echo "$out" | grep -Eq '^  skip repos +Git repo not eligible; 1 warning$'
echo "$out" | grep -q '^Warnings (1)$'
echo "$out" | grep -q '^  repos: git: ~/GitRepos/aman-local-only-setup: branch local-work has no upstream$'
cp -R "${git_all_skip_dir}/aman-local-only-setup" "${git_all_skip_dir}/aman-other-local-setup"
out="$(PATH="$BASE_PATH" HOME="$git_all_skip_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color 2>"${tmp_dir}/repos-all-skip-stderr.log")"
echo "$out" | grep -q '^==> repos END (SKIP)'
# Several per-repo warnings are not one skip reason: all stay under Warnings.
echo "$out" | grep -Eq '^  skip repos +no eligible Git repos; 2 warnings$'
echo "$out" | grep -q '^Warnings (2)$'
# Those warnings are not pipx's, even if the run stops while pipx lists versions.
mkdir -p "${tmp_dir}/repos-stop-bin"
# shellcheck disable=SC2016
write_stub_to_dir "${tmp_dir}/repos-stop-bin" pipx 'kill -TERM "$UPDATES_RUN_LOCK_PID"; sleep 5'
rc=0
out="$(PATH="${tmp_dir}/repos-stop-bin:${BASE_PATH}" HOME="$git_all_skip_home" "$SCRIPT" --only repos,pipx --no-emoji --no-color 2>/dev/null)" || rc=$?
[ "$rc" -eq 143 ]
grep -Eq '^  FAIL pipx +[0-9]+s  interrupted; it may be incomplete$' <<<"$out"
echo "$out" | grep -q '^  repos: git: ~/GitRepos/aman-other-local-setup: branch local-work has no upstream$'

UPDATES_TEST_CASE

run_test "repos module fails on diverged history" <<'UPDATES_TEST_CASE'
git_diverged_home="${tmp_dir}/home-repos-diverged"
git_diverged_dir="${git_diverged_home}/GitRepos"
git_diverged_fixtures="${tmp_dir}/repos-diverged-fixtures"
mkdir -p "$git_diverged_dir" "$git_diverged_fixtures"
create_tracked_git_repo "${git_diverged_dir}/aman-diverged-setup" "$git_diverged_fixtures" diverged
printf 'local\n' >>"${git_diverged_dir}/aman-diverged-setup/tracked.txt"
git_test_commit "${git_diverged_dir}/aman-diverged-setup" "local commit"
"$SYSTEM_GIT" clone -q "${git_diverged_fixtures}/diverged.git" "${git_diverged_fixtures}/diverged-other"
printf 'remote\n' >>"${git_diverged_fixtures}/diverged-other/tracked.txt"
git_test_commit "${git_diverged_fixtures}/diverged-other" "remote commit"
"$SYSTEM_GIT" -C "${git_diverged_fixtures}/diverged-other" push -q
"$SYSTEM_GIT" -C "${git_diverged_dir}/aman-diverged-setup" fetch -q origin
cat >"${git_diverged_home}/.updatesrc" <<EOF
REPOS_DIR=${git_diverged_dir}
EOF
set +e
out="$(PATH="$BASE_PATH" HOME="$git_diverged_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color 2>"${tmp_dir}/repos-diverged-stderr.log")"
rc=$?
set -e
if [ "$rc" -ne 1 ]; then
	echo "Expected diverged repos module to fail (got $rc)" >&2
	exit 1
fi
echo "$out" | grep -q '^==> repos END (FAIL)'
grep -q 'aman-diverged-setup.*diverged' "${tmp_dir}/repos-diverged-stderr.log"

UPDATES_TEST_CASE

run_test "repos module fails when an eligible Git pull fails" <<'UPDATES_TEST_CASE'
git_pull_fail_home="${tmp_dir}/home-repos-pull-fail"
git_pull_fail_dir="${git_pull_fail_home}/GitRepos"
git_pull_fail_fixtures="${tmp_dir}/repos-pull-fail-fixtures"
mkdir -p "$git_pull_fail_dir" "$git_pull_fail_fixtures"
create_tracked_git_repo "${git_pull_fail_dir}/aman-pull-fail-setup" "$git_pull_fail_fixtures" pull-fail
mv "${git_pull_fail_fixtures}/pull-fail.git" "${git_pull_fail_fixtures}/pull-fail.git.offline"
cat >"${git_pull_fail_home}/.updatesrc" <<EOF
REPOS_DIR=${git_pull_fail_dir}
EOF
set +e
out="$(PATH="$BASE_PATH" HOME="$git_pull_fail_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color 2>"${tmp_dir}/repos-pull-fail-stderr.log")"
rc=$?
set -e
if [ "$rc" -ne 1 ]; then
	echo "Expected failed Git pull to fail repos module (got $rc)" >&2
	exit 1
fi
echo "$out" | grep -q '^==> repos END (FAIL)'
grep -q '^ERROR: git: .*aman-pull-fail-setup: pull --ff-only failed: fatal: ' "${tmp_dir}/repos-pull-fail-stderr.log"

UPDATES_TEST_CASE

run_test "repos module fails when post-pull action fails" <<'UPDATES_TEST_CASE'
git_post_fail_home="${tmp_dir}/home-repos-post-fail"
git_post_fail_dir="${git_post_fail_home}/GitRepos"
git_post_fail_fixtures="${tmp_dir}/repos-post-fail-fixtures"
mkdir -p "$git_post_fail_dir" "$git_post_fail_fixtures"
create_tracked_git_repo "${git_post_fail_dir}/aman-post-fail-setup" "$git_post_fail_fixtures" post-fail
mkdir -p "${git_post_fail_dir}/aman-post-fail-setup/scripts"
printf '#!/usr/bin/env bash\necho "checking setup"\nprintf "bin\\000ary\\n"\necho "[FAIL] settings drifted" >&2\nprintf "\\n"\nexit 9\n' >"${git_post_fail_dir}/aman-post-fail-setup/scripts/update.sh"
chmod +x "${git_post_fail_dir}/aman-post-fail-setup/scripts/update.sh"
git_test_commit "${git_post_fail_dir}/aman-post-fail-setup" "add failing post-pull"
"$SYSTEM_GIT" -C "${git_post_fail_dir}/aman-post-fail-setup" push -q
cat >"${git_post_fail_home}/.updatesrc" <<EOF
REPOS_DIR=${git_post_fail_dir}
EOF
set +e
out="$(PATH="$BASE_PATH" HOME="$git_post_fail_home" "$SCRIPT" --only repos --non-interactive --no-emoji --no-color 2>"${tmp_dir}/repos-post-fail-stderr.log")"
rc=$?
set -e
if [ "$rc" -ne 1 ]; then
	echo "Expected failing post-pull action to fail repos module (got $rc)" >&2
	exit 1
fi
echo "$out" | grep -q '^==> repos END (FAIL)'
# The recap names the exit status and the script's last output line, so the
# cause survives after the live output has scrolled away. Earlier output with
# a NUL byte must not stop that (BSD sed aborts on NUL).
grep -q '^ERROR: repos: post-pull action failed: .*/update.sh exited 9: \[FAIL\] settings drifted$' "${tmp_dir}/repos-post-fail-stderr.log"
echo "$out" | grep -q '^  FAIL repos .*post-pull action failed: ~/GitRepos/aman-post-fail-setup/scripts/update.sh exited 9: \[FAIL\] settings drifted$'
# Terminal controls that are not color codes (ESC ( B, a private-mode CSI, a
# hyperlink, a bell) must
# not reach the JSONL error event, which would make it invalid JSON.
printf '#!/usr/bin/env bash\nprintf "\\033(B[FAIL] \\033[?25l\\033]8;;https://example.test\\aset\\033]8;;\\033\\\\ reset\\a\\n"\nexit 3\n' >"${git_post_fail_dir}/aman-post-fail-setup/scripts/update.sh"
git_test_commit "${git_post_fail_dir}/aman-post-fail-setup" "print terminal controls"
"$SYSTEM_GIT" -C "${git_post_fail_dir}/aman-post-fail-setup" push -q
set +e
PATH="$BASE_PATH" HOME="$git_post_fail_home" "$SCRIPT" --only repos --non-interactive --json >"${tmp_dir}/repos-post-fail.jsonl" 2>/dev/null
set -e
"$SYSTEM_PYTHON3" - "${tmp_dir}/repos-post-fail.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8")]
assert any(row.get("message", "").endswith("update.sh exited 3: [FAIL] set reset") for row in rows), rows
PY
# A long multibyte last line is capped without splitting a UTF-8 character,
# even when Bash counts bytes (LC_ALL=C).
printf '#!/usr/bin/env bash\nfor i in $(seq 1 120); do printf "\\347\\225\\214"; done\necho\nexit 4\n' >"${git_post_fail_dir}/aman-post-fail-setup/scripts/update.sh"
git_test_commit "${git_post_fail_dir}/aman-post-fail-setup" "print a long multibyte line"
"$SYSTEM_GIT" -C "${git_post_fail_dir}/aman-post-fail-setup" push -q
set +e
LC_ALL=C PATH="$BASE_PATH" HOME="$git_post_fail_home" "$SCRIPT" --only repos --non-interactive --json >"${tmp_dir}/repos-post-fail-utf8.jsonl" 2>/dev/null
set -e
"$SYSTEM_PYTHON3" - "${tmp_dir}/repos-post-fail-utf8.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8", errors="strict")]
detail = [row["message"].split("exited 4: ", 1)[1] for row in rows if "exited 4: " in row.get("message", "")]
assert detail and set(detail[0]) == {"\u754c"} and len(detail[0].encode("utf-8")) <= 200, detail
PY

UPDATES_TEST_CASE

run_test "removed self-update repo override errors" <<'UPDATES_TEST_CASE'
assert_self_update_override_rejected 'fake/repo' 'non-empty'
assert_self_update_override_rejected '' 'empty'

UPDATES_TEST_CASE

run_test "Unix self-update never trusts forged newer-version cache metadata" <<'UPDATES_TEST_CASE'
self_update_cache_install="${tmp_dir}/self-update-install-cache"
self_update_cache_script="$(make_installed_copy "$self_update_cache_install")"
self_update_cache_bin="${tmp_dir}/self-update-bin-cache"
self_update_cache_fixture="${tmp_dir}/self-update-fixture-cache"
self_update_cache_xdg="${tmp_dir}/self-update-xdg-cache"
self_update_cache_http_log="${tmp_dir}/self-update-http-cache.log"
mkdir -p "${self_update_cache_xdg}/updates" "$self_update_cache_fixture" "$self_update_cache_bin"
write_stub_to_dir "$self_update_cache_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$self_update_cache_bin" brew 'echo "brew $*" >>"$CALL_LOG"'
write_self_update_curl_stub "$self_update_cache_bin"
create_self_update_fixture "$self_update_cache_fixture" "$SELF_UPDATE_NEXT_TEST_VERSION"
write_self_update_cache_with_metadata "${self_update_cache_xdg}/updates/self-update-amanthanvi_updates.cache" "$(date +%s)" "v${SELF_UPDATE_NEXT_TEST_VERSION}" "$self_update_cache_fixture"
sed -i.bak 's#https://example.invalid/#https://forged.invalid/#g' "${self_update_cache_xdg}/updates/self-update-amanthanvi_updates.cache"
rm -f "${self_update_cache_xdg}/updates/self-update-amanthanvi_updates.cache.bak"
: >"$self_update_cache_http_log"
: >"$CALL_LOG"
out="$(CI='' UPDATES_SELF_UPDATE=1 XDG_CACHE_HOME="$self_update_cache_xdg" SELF_UPDATE_FIXTURE_DIR="$self_update_cache_fixture" SELF_UPDATE_CALL_LOG="$self_update_cache_http_log" PATH="${self_update_cache_bin}:${BASE_PATH}" "$self_update_cache_script" --only brew --no-emoji --no-color 2>&1)"
grep -q '^curl https://api.github.com/repos/amanthanvi/updates/releases/latest$' "$self_update_cache_http_log"
if grep -q 'https://forged.invalid/' "$self_update_cache_http_log"; then
	echo "Expected forged cached URLs to be ignored" >&2
	cat "$self_update_cache_http_log" >&2
	exit 1
fi
grep -q '^curl https://example.invalid/updates-release.json$' "$self_update_cache_http_log"
cache_file="${self_update_cache_xdg}/updates/self-update-amanthanvi_updates.cache"
[ "$(wc -l <"$cache_file" | tr -d ' ')" -eq 2 ]
grep -q '^checked_at=[0-9][0-9]*$' "$cache_file"
grep -q "^latest_tag=v${SELF_UPDATE_NEXT_TEST_VERSION}$" "$cache_file"
if [ "$("$self_update_cache_script" --version)" != "$SELF_UPDATE_NEXT_TEST_VERSION" ]; then
	echo "Expected live canonical metadata to authorize the newer version" >&2
	exit 1
fi
grep -q '^brew update$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "Unix self-update fresh newer-version tag-only cache fetches live metadata" <<'UPDATES_TEST_CASE'
self_update_digest_install="${tmp_dir}/self-update-install-digest"
self_update_digest_script="$(make_installed_copy "$self_update_digest_install")"
self_update_digest_bin="${tmp_dir}/self-update-bin-digest"
self_update_digest_fixture="${tmp_dir}/self-update-fixture-digest"
self_update_digest_xdg="${tmp_dir}/self-update-xdg-digest"
self_update_digest_http_log="${tmp_dir}/self-update-http-digest.log"
mkdir -p "$self_update_digest_bin" "$self_update_digest_xdg" "${self_update_digest_xdg}/updates"
write_stub_to_dir "$self_update_digest_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$self_update_digest_bin" brew 'echo "brew $*" >>"$CALL_LOG"'
write_self_update_curl_stub "$self_update_digest_bin"
create_self_update_fixture "$self_update_digest_fixture" "$SELF_UPDATE_NEXT_TEST_VERSION" 'unsupported-digest'
printf 'checked_at=%s\nlatest_tag=%s\n' "$(date +%s)" "v${SELF_UPDATE_NEXT_TEST_VERSION}" >"${self_update_digest_xdg}/updates/self-update-amanthanvi_updates.cache"
: >"$self_update_digest_http_log"
: >"$CALL_LOG"
out="$(CI='' UPDATES_SELF_UPDATE=1 XDG_CACHE_HOME="$self_update_digest_xdg" SELF_UPDATE_FIXTURE_DIR="$self_update_digest_fixture" SELF_UPDATE_CALL_LOG="$self_update_digest_http_log" PATH="${self_update_digest_bin}:${BASE_PATH}" "$self_update_digest_script" --only brew --no-emoji --no-color 2>&1)"
echo "$out" | grep -q 'self-update manifest digest missing or unsupported; continuing'
grep -q '^curl https://api.github.com/repos/amanthanvi/updates/releases/latest$' "$self_update_digest_http_log"
grep -q '^curl https://example.invalid/updates-release.json$' "$self_update_digest_http_log"
if [ "$("$self_update_digest_script" --version)" != "$SELF_UPDATE_CURRENT_TEST_VERSION" ]; then
	echo "Expected unsupported digest metadata to leave installed version unchanged" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "Unix self-update skips when release manifest is invalid" <<'UPDATES_TEST_CASE'
self_update_manifest_install="${tmp_dir}/self-update-install-manifest"
self_update_manifest_script="$(make_installed_copy "$self_update_manifest_install")"
self_update_manifest_bin="${tmp_dir}/self-update-bin-manifest"
self_update_manifest_fixture="${tmp_dir}/self-update-fixture-manifest"
self_update_manifest_xdg="${tmp_dir}/self-update-xdg-manifest"
self_update_manifest_http_log="${tmp_dir}/self-update-http-manifest.log"
mkdir -p "$self_update_manifest_bin" "$self_update_manifest_xdg"
write_stub_to_dir "$self_update_manifest_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$self_update_manifest_bin" brew 'echo "brew $*" >>"$CALL_LOG"'
write_self_update_curl_stub "$self_update_manifest_bin"
create_self_update_fixture "$self_update_manifest_fixture" "$SELF_UPDATE_NEXT_TEST_VERSION" 'invalid-manifest'
: >"$self_update_manifest_http_log"
: >"$CALL_LOG"
out="$(CI='' UPDATES_SELF_UPDATE=1 XDG_CACHE_HOME="$self_update_manifest_xdg" SELF_UPDATE_FIXTURE_DIR="$self_update_manifest_fixture" SELF_UPDATE_CALL_LOG="$self_update_manifest_http_log" PATH="${self_update_manifest_bin}:${BASE_PATH}" "$self_update_manifest_script" --only brew --no-emoji --no-color 2>&1)"
echo "$out" | grep -q 'self-update manifest is invalid; continuing'
grep -q '^curl https://example.invalid/updates$' "$self_update_manifest_http_log"
if [ "$("$self_update_manifest_script" --version)" != "$SELF_UPDATE_CURRENT_TEST_VERSION" ]; then
	echo "Expected invalid manifest to leave installed version unchanged" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "Unix self-update works without Python or Node parsers" <<'UPDATES_TEST_CASE'
self_update_fallback_install="${tmp_dir}/self-update-install-fallback"
self_update_fallback_script="$(make_installed_copy "$self_update_fallback_install")"
self_update_fallback_bin="${tmp_dir}/self-update-bin-fallback"
self_update_fallback_fixture="${tmp_dir}/self-update-fixture-fallback"
self_update_fallback_xdg="${tmp_dir}/self-update-xdg-fallback"
self_update_fallback_http_log="${tmp_dir}/self-update-http-fallback.log"
mkdir -p "$self_update_fallback_bin" "$self_update_fallback_fixture" "${self_update_fallback_xdg}/updates"
write_stub_to_dir "$self_update_fallback_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$self_update_fallback_bin" brew 'echo "brew $*" >>"$CALL_LOG"'
write_stub_to_dir "$self_update_fallback_bin" python 'exit 127'
write_stub_to_dir "$self_update_fallback_bin" python3 'exit 127'
write_stub_to_dir "$self_update_fallback_bin" node 'exit 127'
write_self_update_curl_stub "$self_update_fallback_bin"
create_self_update_fixture "$self_update_fallback_fixture" "$SELF_UPDATE_NEXT_TEST_VERSION"
: >"$self_update_fallback_http_log"
: >"$CALL_LOG"
out="$(CI='' UPDATES_SELF_UPDATE=1 XDG_CACHE_HOME="$self_update_fallback_xdg" SELF_UPDATE_FIXTURE_DIR="$self_update_fallback_fixture" SELF_UPDATE_CALL_LOG="$self_update_fallback_http_log" PATH="${self_update_fallback_bin}:${BASE_PATH}" "$self_update_fallback_script" --only brew --no-emoji --no-color 2>&1)"
grep -q '^curl https://api.github.com/repos/amanthanvi/updates/releases/latest$' "$self_update_fallback_http_log"
grep -q '^curl https://example.invalid/updates-release.json$' "$self_update_fallback_http_log"
grep -q '^curl https://example.invalid/updates$' "$self_update_fallback_http_log"
if [ "$("$self_update_fallback_script" --version)" != "$SELF_UPDATE_NEXT_TEST_VERSION" ]; then
	echo "Expected shell-only self-update fallback to install version ${SELF_UPDATE_NEXT_TEST_VERSION}" >&2
	echo "$out" >&2
	exit 1
fi
grep -q '^brew update$' "$CALL_LOG"

if [ -n "$SYSTEM_NODE" ]; then
	echo "Test: Unix self-update works with Node manifest parsing and no Python"
	self_update_node_install="${tmp_dir}/self-update-install-node"
	self_update_node_script="$(make_installed_copy "$self_update_node_install")"
	self_update_node_bin="${tmp_dir}/self-update-bin-node"
	self_update_node_fixture="${tmp_dir}/self-update-fixture-node"
	self_update_node_xdg="${tmp_dir}/self-update-xdg-node"
	self_update_node_http_log="${tmp_dir}/self-update-http-node.log"
	mkdir -p "$self_update_node_bin" "$self_update_node_fixture" "${self_update_node_xdg}/updates"
	write_stub_to_dir "$self_update_node_bin" uname 'echo Darwin'
	# shellcheck disable=SC2016
	write_stub_to_dir "$self_update_node_bin" brew 'echo "brew $*" >>"$CALL_LOG"'
	write_stub_to_dir "$self_update_node_bin" python 'exit 127'
	write_stub_to_dir "$self_update_node_bin" python3 'exit 127'
	write_stub_to_dir "$self_update_node_bin" node "exec \"$SYSTEM_NODE\" \"\$@\""
	write_self_update_curl_stub "$self_update_node_bin"
	create_self_update_fixture "$self_update_node_fixture" "$SELF_UPDATE_NEXT_TEST_VERSION"
	: >"$self_update_node_http_log"
	: >"$CALL_LOG"
	out="$(CI='' UPDATES_SELF_UPDATE=1 XDG_CACHE_HOME="$self_update_node_xdg" SELF_UPDATE_FIXTURE_DIR="$self_update_node_fixture" SELF_UPDATE_CALL_LOG="$self_update_node_http_log" PATH="${self_update_node_bin}:${BASE_PATH}" "$self_update_node_script" --only brew --no-emoji --no-color 2>&1)"
	if [ "$("$self_update_node_script" --version)" != "$SELF_UPDATE_NEXT_TEST_VERSION" ]; then
		echo "Expected node-only self-update parsing to preserve bootstrap_min=0 and install version ${SELF_UPDATE_NEXT_TEST_VERSION}" >&2
		echo "$out" >&2
		exit 1
	fi
	grep -q '^brew update$' "$CALL_LOG"
fi

if command -v perl >/dev/null 2>&1; then
	echo "Test: shell JSON unescape handles standard escapes"
	actual="$(
		TEST_SCRIPT="$SCRIPT" bash <<'EOF'
set -e
probe="$(mktemp)"
trap 'rm -f "$probe"' EXIT
sed '/^ORIGINAL_ARGS=(/,$d' "$TEST_SCRIPT" >"$probe"
. "$probe"
self_update_json_unescape 'line\npath\u002Ffile\tquote:\"'
EOF
	)"
	expected="$(printf 'line\npath/file\tquote:"')"
	if [ "$actual" != "$expected" ]; then
		echo "Expected shell JSON unescape helper to decode standard escapes" >&2
		printf 'expected: [%s]\n' "$expected" >&2
		printf 'actual:   [%s]\n' "$actual" >&2
		exit 1
	fi
fi

UPDATES_TEST_CASE

run_test "config BOM is tolerated" <<'UPDATES_TEST_CASE'
config_home_bom="${tmp_dir}/home-config-bom"
mkdir -p "$config_home_bom"
printf '\357\273\277BREW_MODE=greedy\n' >"${config_home_bom}/.updatesrc"
out="$(HOME="$config_home_bom" "$SCRIPT" --dry-run --only brew --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: brew upgrade --greedy$'

UPDATES_TEST_CASE

run_test "USERPROFILE fallback finds config when HOME is empty" <<'UPDATES_TEST_CASE'
config_home_userprofile="${tmp_dir}/home-config-userprofile"
mkdir -p "$config_home_userprofile"
cat >"${config_home_userprofile}/.updatesrc" <<EOF
BREW_MODE=greedy
EOF
out="$(HOME="" USERPROFILE="$config_home_userprofile" "$SCRIPT" --dry-run --only brew --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: brew upgrade --greedy$'

UPDATES_TEST_CASE

run_test "pipx module logs correct commands" <<'UPDATES_TEST_CASE'
write_stub uname 'echo Darwin'
write_git_ready_stub
: >"$CALL_LOG"
"$SCRIPT" --only pipx --no-emoji >/dev/null
grep -q '^pipx upgrade-all$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "rustup module logs correct commands" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
"$SCRIPT" --only rustup --no-emoji >/dev/null
grep -q '^rustup update$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "claude module logs correct commands" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
"$SCRIPT" --only claude --no-emoji >/dev/null
grep -q '^claude update$' "$CALL_LOG"
out="$("$SCRIPT" --only claude --dry-run --no-emoji)"
grep -q '^DRY RUN: claude update$' <<<"$out"

claude_home="${tmp_dir}/home-claude"
mkdir -p "$claude_home"
echo 'CLAUDE_CHANNEL=latest' >"${claude_home}/.updatesrc"
: >"$CALL_LOG"
HOME="$claude_home" "$SCRIPT" --only claude --no-emoji >/dev/null
grep -q '^claude install latest$' "$CALL_LOG"
echo 'CLAUDE_CHANNEL=nightly' >"${claude_home}/.updatesrc"
out="$(HOME="$claude_home" "$SCRIPT" --only claude --dry-run --no-emoji 2>&1)"
grep -q 'config: CLAUDE_CHANNEL must be latest or stable (got: nightly)' <<<"$out"
grep -q '^DRY RUN: claude update$' <<<"$out"

UPDATES_TEST_CASE

run_test "pi module logs correct commands" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
"$SCRIPT" --only pi --no-emoji >/dev/null
grep -q '^pi update --all$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "skills module updates only global skills by default" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
out="$("$SCRIPT" --only skills --no-emoji --no-color)"
echo "$out" | grep -q '^==> skills START$'
echo "$out" | grep -q '^==> skills END (OK)'
grep -q '^skills update --global$' "$CALL_LOG"

skills_home="${tmp_dir}/home-skills-project"
mkdir -p "$skills_home"
echo 'SKILLS_PROJECT=1' >"${skills_home}/.updatesrc"
: >"$CALL_LOG"
HOME="$skills_home" "$SCRIPT" --only skills --no-emoji >/dev/null
grep -q '^skills update --project --global$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "skills module dry-run shows the command without executing it" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
out="$("$SCRIPT" --dry-run --only skills --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: skills update --global$'
if [ -s "$CALL_LOG" ]; then
	echo "Expected skills dry-run not to execute any command" >&2
	exit 1
fi

UPDATES_TEST_CASE

# --yes would also install updates with critical security findings, which skills
# refuses when it cannot ask.
run_test "skills gets no input and no --yes in non-interactive mode" <<'UPDATES_TEST_CASE'
# shellcheck disable=SC2016
write_stub skills 'echo "skills $* [$(cat)]" >>"$CALL_LOG"'
: >"$CALL_LOG"
echo typed | "$SCRIPT" -n --only skills --no-emoji >/dev/null
echo typed | "$SCRIPT" --only skills --no-emoji >/dev/null
printf 'skills update --global []\nskills update --global [typed]\n' | diff - "$CALL_LOG"

UPDATES_TEST_CASE

run_test "skills module uses npx only with SKILLS_NPX=1" <<'UPDATES_TEST_CASE'
rm -f "${stub_bin}/skills"
# shellcheck disable=SC2016
write_stub npx 'echo "npx $*" >>"$CALL_LOG"'
: >"$CALL_LOG"
if out="$("$SCRIPT" --only skills --no-emoji --no-color 2>&1)"; then
	echo "Expected skills not to run through npx by default" >&2
	exit 1
fi
grep -q 'skills not found (set SKILLS_NPX=1 in ~/.updatesrc to run it through npx)' <<<"$out"
[ ! -s "$CALL_LOG" ]
skills_npx_home="${tmp_dir}/home-skills-npx"
mkdir -p "$skills_npx_home"
echo 'SKILLS_NPX=1' >"${skills_npx_home}/.updatesrc"
out="$(env HOME="$skills_npx_home" "$SCRIPT" --only skills --no-emoji --no-color)"
echo "$out" | grep -q '^==> skills END (OK)'
grep -q '^npx --yes skills update --global$' "$CALL_LOG"
skills_project="${tmp_dir}/skills project"
mkdir -p "$skills_project"
# shellcheck disable=SC2016
write_stub npx 'echo "npx $*" >>"$CALL_LOG"; pwd -P >>"$CALL_LOG"'
: >"$CALL_LOG"
out="$(cd "$skills_project" && env HOME="$skills_npx_home" "$SCRIPT" -n --only skills --no-emoji --no-color)"
echo "$out" | grep -q '^==> skills END (OK)'
grep -q '^npx --yes skills update --global$' "$CALL_LOG"
grep -qx / "$CALL_LOG"
: >"$CALL_LOG"
echo 'SKILLS_PROJECT=1' >>"${skills_npx_home}/.updatesrc"
(cd "$skills_project" && env HOME="$skills_npx_home" "$SCRIPT" -n --only skills --no-emoji --no-color >/dev/null)
grep -q '^npx --yes skills update --project --global$' "$CALL_LOG"
grep -Fxq "$(cd "$skills_project" && pwd -P)" "$CALL_LOG"
echo 'SKILLS_NPX=1' >"${skills_npx_home}/.updatesrc"
: >"$CALL_LOG"
out="$(env HOME="$skills_npx_home" "$SCRIPT" --dry-run --only skills --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: npx --yes skills update --global$'
if grep -q '^npx ' "$CALL_LOG"; then
	echo "Expected skills dry-run not to execute the npx fallback" >&2
	exit 1
fi
# shellcheck disable=SC2016
write_stub skills 'echo "skills $*" >>"$CALL_LOG"'
rm -f "${stub_bin}/npx"

UPDATES_TEST_CASE

run_test "skills module skips without skills or npx and errors under --only" <<'UPDATES_TEST_CASE'
rm -f "${stub_bin}/skills" "${stub_bin}/npx"
# Isolate PATH so a host npx cannot leak in; stubs use absolute shebangs.
skills_iso_bin="${tmp_dir}/skills-isolated-bin"
mkdir -p "$skills_iso_bin"
{
	printf '#!%s\n' "$SYSTEM_BASH"
	printf 'echo Darwin\n'
} >"${skills_iso_bin}/uname"
{
	printf '#!%s\n' "$SYSTEM_BASH"
	printf 'echo updates\n'
} >"${skills_iso_bin}/basename"
chmod +x "${skills_iso_bin}/uname" "${skills_iso_bin}/basename"
saved_path="$PATH"
export PATH="$skills_iso_bin"
skip_stderr="${tmp_dir}/skills-skip-stderr.log"
: >"$skip_stderr"
all_but_skills=(--skip "brew,shell,repos,linux,winget,node,bun,python,uv,mas,pipx,rustup,gh,claude,codex,opencode,cursor,pi,mise,go,macos" --no-emoji --no-color)
out="$("$SYSTEM_BASH" "$SCRIPT" "${all_but_skills[@]}" 2>"$skip_stderr")"
set +e
out_only="$("$SYSTEM_BASH" "$SCRIPT" --only skills --no-emoji --no-color 2>"$skip_stderr")"
rc=$?
set -e
export PATH="$saved_path"
echo "$out" | grep -q '^==> skills END (SKIP)'
grep -Fq 'Skipping skills: skills not found (set SKILLS_NPX=1 in ~/.updatesrc to run it through npx).' <<<"$out"
if [ "$rc" -ne 1 ]; then
	echo "Expected --only skills to fail without skills or npx (got $rc)" >&2
	exit 1
fi
echo "$out_only" | grep -q '^==> skills END (FAIL)'
grep -q 'skills: skills not found' "$skip_stderr"
# shellcheck disable=SC2016
write_stub skills 'echo "skills $*" >>"$CALL_LOG"'

UPDATES_TEST_CASE

run_test "empty ncu output means node module reports up-to-date" <<'UPDATES_TEST_CASE'
rm -f "${stub_bin}/python" "${stub_bin}/python3"
write_ncu_stub '{}'
out="$("$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q 'All global npm packages are up-to-date'
write_ncu_stub '{"npm":"11.7.0"}'

UPDATES_TEST_CASE

run_test "node requests only upgrades compatible with the active Node engine" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
out="$("$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^ncu -g --enginesNode --jsonUpgraded --packageManager npm$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "node leaves packages alone that npm link ties to a checkout" <<'UPDATES_TEST_CASE'
npm_link_root="${tmp_dir}/npm-link-root"
mkdir -p "${npm_link_root}/@scope" "${npm_link_root}/plain" "${tmp_dir}/checkout"
ln -s "${tmp_dir}/checkout" "${npm_link_root}/@scope/linked"
write_ncu_stub '{"@scope/linked":"2.0.0","plain":"1.1.0"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
[ "$*" != "root -g" ] || echo "$NPM_LINK_ROOT"
'
export NPM_LINK_ROOT="$npm_link_root"
: >"$CALL_LOG"
out="$("$SCRIPT" --only node --no-emoji --no-color 2>/dev/null)"
grep -q '^npm install -g -- plain@1.1.0$' "$CALL_LOG"
if grep -q '^npm install .*linked' "$CALL_LOG"; then
	echo "Expected the linked package not to be replaced" >&2
	exit 1
fi
grep -q '^node: leaving @scope/linked alone, because npm link ties it to a local folder\.$' <<<"$out"
rc=0
out="$("$SCRIPT" --check --only node --no-color 2>/dev/null)" || rc=$?
unset NPM_LINK_ROOT
[ "$rc" -eq 3 ]
grep -q '^  node      1 outdated$' <<<"$out"
grep -q '^              plain 1.1.0$' <<<"$out"

UPDATES_TEST_CASE

run_test "node leaves the npm of Windows alone in WSL" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"plain":"1.1.0"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
[ "$*" != "root -g" ] || printf "%s\n" "${NPM_STUB_ROOT:-C:\\Users\\me\\AppData\\Roaming\\npm\\node_modules}"
'
: >"$CALL_LOG"
rc=0
out="$(WSL_DISTRO_NAME=Debian "$SCRIPT" --only node --no-emoji --no-color 2>&1)" || rc=$?
if grep -q '^npm install' "$CALL_LOG"; then
	echo "Expected no install into the npm of Windows" >&2
	exit 1
fi
[ "$rc" -eq 1 ]
grep -q '^ERROR: node: this npm belongs to Windows' <<<"$out"
rc=0
out="$(WSL_DISTRO_NAME=Debian "$SCRIPT" --check --only node --no-color 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  node      failed (this npm belongs to Windows' <<<"$out"
# Linux's own npm in WSL works as anywhere else.
WSL_DISTRO_NAME=Debian NPM_STUB_ROOT=/usr/lib/node_modules "$SCRIPT" --only node --no-emoji --no-color >/dev/null 2>&1
grep -q '^npm install -g -- plain@1.1.0$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "node rejects an engine-incompatible candidate returned by ncu" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"npm":"12.0.1","example-cli":"2.0.0"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --dry-run --ignore-scripts --engine-strict --loglevel=error -- npm@12.0.1 "*)
	echo "npm error code EBADENGINE" >&2
	echo "npm error notsup Required: {\"node\":\"^24.15.0\"}" >&2
	echo "npm error notsup Actual: {\"node\":\"v24.13.0\"}" >&2
	exit 1
	;;
*" install -g -- npm@12.0.1 "*)
	echo "Engine-incompatible npm candidate must be rejected before install" >&2
	exit 1
	;;
esac
'
: >"$CALL_LOG"
node_filter_stderr="${tmp_dir}/node-filter-stderr.log"
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$node_filter_stderr")"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npm install -g --dry-run --ignore-scripts --engine-strict --loglevel=error -- npm@12.0.1$' "$CALL_LOG"
grep -q '^npm install -g -- example-cli@2.0.0$' "$CALL_LOG"
if grep -q '^npm install -g -- npm@12.0.1$' "$CALL_LOG"; then
	echo "Expected engine-incompatible npm candidate to be skipped" >&2
	exit 1
fi
grep -q 'node: skipping npm@12.0.1 because it is incompatible with the active Node runtime' "$node_filter_stderr"
node_filter_json="${tmp_dir}/node-filter.jsonl"
"$SCRIPT" --json --only node --no-emoji --no-color >"$node_filter_json" 2>"${tmp_dir}/node-filter-json.stderr"
"$SYSTEM_PYTHON3" - "$node_filter_json" <<'PY'
import json, sys

events = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
assert any(
    event.get("event") == "warn"
    and "skipping npm@12.0.1 because it is incompatible with the active Node runtime" in event.get("message", "")
    for event in events
)
assert any(
    event.get("event") == "module_end"
    and event.get("module") == "node"
    and event.get("status") == "ok"
    for event in events
)
PY

UPDATES_TEST_CASE

run_test "node engine preflight preserves resolution flags but ignores force" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"example-cli":"2.0.0"}'
config_home_node_engine_flags="${tmp_dir}/home-node-engine-flags"
mkdir -p "$config_home_node_engine_flags"
cat >"${config_home_node_engine_flags}/.updatesrc" <<EOF
NODE_NPM_INSTALL_FLAGS=--registry=https://registry.example.invalid --force false -f=true -fg --silent
EOF
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --dry-run "*)
	[ "${NPM_CONFIG_FORCE:-}" = "false" ]
	[ "${NPM_CONFIG_ENGINE_STRICT:-}" = "true" ]
	[ "${NPM_CONFIG_LOGLEVEL:-}" = "error" ]
	[ "${npm_config_force:-}" = "false" ]
	[ "${npm_config_engine_strict:-}" = "true" ]
	[ "${npm_config_loglevel:-}" = "error" ]
	;;
*)
	[ -z "${NPM_CONFIG_FORCE+x}" ]
	[ -z "${NPM_CONFIG_ENGINE_STRICT+x}" ]
	[ -z "${NPM_CONFIG_LOGLEVEL+x}" ]
	[ "${npm_config_force:-}" = "true" ]
	[ -z "${npm_config_engine_strict+x}" ]
	[ "${npm_config_loglevel:-}" = "silent" ]
	;;
esac
'
: >"$CALL_LOG"
out="$(npm_config_force=true npm_config_loglevel=silent HOME="$config_home_node_engine_flags" "$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npm install -g --registry=https://registry.example.invalid --dry-run --ignore-scripts --engine-strict --loglevel=error -- example-cli@2.0.0$' "$CALL_LOG"
grep -q '^npm install -g --registry=https://registry.example.invalid --force false -f=true -fg --silent -- example-cli@2.0.0$' "$CALL_LOG"
if grep -- '--dry-run' "$CALL_LOG" | grep -q -- '--force'; then
	echo "Expected engine preflight to ignore --force" >&2
	exit 1
fi
if grep -- '--dry-run' "$CALL_LOG" | grep -Eq -- '(^| )-f(=| |g)|--silent'; then
	echo "Expected engine preflight to remove short force and silent flags" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "node falls back from an incapable local ncu to engine-aware npx" <<'UPDATES_TEST_CASE'
# shellcheck disable=SC2016
write_stub ncu '
echo "ncu $*" >>"$CALL_LOG"
if [ "${1:-}" = "--help" ]; then
	echo "legacy ncu help"
	exit 0
fi
echo "incapable ncu query should not run" >&2
exit 1
'
# shellcheck disable=SC2016
write_stub npx '
echo "npx $*" >>"$CALL_LOG"
echo "npx runs in $PWD" >>"$CALL_LOG"
echo "{\"example-cli\":\"2.0.0\"}"
'
# shellcheck disable=SC2016
write_stub npm 'echo "npm $*" >>"$CALL_LOG"; echo "npm runs in $PWD" >>"$CALL_LOG"'
: >"$CALL_LOG"
out="$("$SCRIPT" --dry-run --only node --no-emoji --no-color)"
echo "$out" | grep -q 'DRY RUN: npx --yes npm-check-updates -g --enginesNode --jsonUpgraded --packageManager npm'
if grep -q '^npx ' "$CALL_LOG"; then
	echo "Expected node dry-run not to execute the npx fallback" >&2
	exit 1
fi
out="$("$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npx --yes npm-check-updates -g --enginesNode --jsonUpgraded --packageManager npm$' "$CALL_LOG"
# npx would run a copy that the current project brings along. npm goes with it,
# because asdf and mise choose the Node version by directory.
grep -qx 'npx runs in /' "$CALL_LOG"
[ "$(grep '^npm runs in ' "$CALL_LOG" | sort -u)" = 'npm runs in /' ]
: >"$CALL_LOG"
"$SCRIPT" --check --only node --no-emoji --no-color >/dev/null 2>&1 || true
grep -qx 'npx runs in /' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "node fails safe when no engine-aware updater is available" <<'UPDATES_TEST_CASE'
# shellcheck disable=SC2016
write_stub ncu '
if [ "${1:-}" = "--help" ]; then
	echo "legacy ncu help"
	exit 0
fi
exit 1
'
rm -f "${stub_bin}/npx"
node_skip_args=(--skip "brew,shell,repos,linux,winget,bun,python,uv,mas,pipx,rustup,gh,claude,codex,opencode,cursor,pi,skills,mise,go,macos" --no-emoji --no-color)
node_capability_stderr="${tmp_dir}/node-capability-stderr.log"
out="$("$SCRIPT" "${node_skip_args[@]}" 2>"$node_capability_stderr")"
echo "$out" | grep -q '^==> node END (SKIP)'
grep -q 'node: no npm-check-updates adapter supports --enginesNode' "$node_capability_stderr"
# The recap's skip line carries the warning, so it is not listed again.
echo "$out" | grep -Eq '^  skip node +no npm-check-updates adapter supports --enginesNode; upgrade ncu or install npx$'
if grep -q '^  node: ' <<<"$out"; then
	echo "Expected the skip warning to appear once in the recap" >&2
	exit 1
fi
set +e
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$node_capability_stderr")"
rc=$?
set -e
if [ "$rc" -ne 1 ]; then
	echo "Expected --only node to fail without an engine-aware updater (got $rc)" >&2
	exit 1
fi
echo "$out" | grep -q '^==> node END (FAIL)'
grep -q 'node: no npm-check-updates adapter supports --enginesNode' "$node_capability_stderr"

UPDATES_TEST_CASE

run_test "node isolates package installs and does not retry EBADENGINE" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"npm":"12.0.1","example-cli":"2.0.0"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --dry-run "*" npm@12.0.1 "*)
	exit 0
	;;
*" npm@12.0.1 "*)
	echo "npm error code EBADENGINE" >&2
	exit 0
	;;
*" example-cli@2.0.0 "*)
	exit 0
	;;
esac
exit 1
'
: >"$CALL_LOG"
npm_engine_stderr="${tmp_dir}/npm-engine-stderr.log"
set +e
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$npm_engine_stderr")"
rc=$?
set -e
if [ "$rc" -ne 1 ]; then
	echo "Expected node to fail after one incompatible package (got $rc)" >&2
	exit 1
fi
grep -q '^npm install -g -- npm@12.0.1$' "$CALL_LOG"
grep -q '^npm install -g -- example-cli@2.0.0$' "$CALL_LOG"
if [ "$(grep -c '^npm install -g -- npm@12.0.1$' "$CALL_LOG")" -ne 1 ]; then
	echo "Expected EBADENGINE package to be attempted exactly once" >&2
	exit 1
fi
grep -q 'node: npm@12.0.1 is incompatible with the active Node runtime' "$npm_engine_stderr"

UPDATES_TEST_CASE

run_test "node retries npm ERESOLVE with legacy peer deps" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"@tarquinen/opencode-dcp":"3.1.13"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --allow-scripts=opencode-ai,koffi "*)
	;;
*" --legacy-peer-deps "*)
	echo "npm warn allow-scripts Run \`npm install -g --allow-scripts=opencode-ai,koffi\` to allow these scripts once" >&2
	;;
*" @tarquinen/opencode-dcp@3.1.13 "*)
	echo "npm error code ERESOLVE" >&2
	exit 1
	;;
esac
'
: >"$CALL_LOG"
npm_eresolve_stderr="${tmp_dir}/npm-eresolve-stderr.log"
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$npm_eresolve_stderr")"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npm install -g -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG"
grep -q '^npm install -g --legacy-peer-deps -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG"
grep -q '^npm install -g --allow-scripts=opencode-ai,koffi --legacy-peer-deps -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG"
grep -q 'npm error code ERESOLVE' "$npm_eresolve_stderr"
grep -q 'npm warn allow-scripts' "$npm_eresolve_stderr"
grep -q 'retrying with --legacy-peer-deps' "$npm_eresolve_stderr"
grep -q 'retrying once with npm-provided allow-scripts list' "$npm_eresolve_stderr"

UPDATES_TEST_CASE

run_test "node fails when npm ERESOLVE retry fails" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"@tarquinen/opencode-dcp":"3.1.13"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
echo "npm error code ERESOLVE" >&2
exit 1
'
: >"$CALL_LOG"
npm_eresolve_retry_stderr="${tmp_dir}/npm-eresolve-retry-stderr.log"
set +e
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$npm_eresolve_retry_stderr")"
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
	echo "Expected node to fail when the legacy peer deps retry also fails" >&2
	exit 1
fi
echo "$out" | grep -q '^==> node END (FAIL)'
grep -q '^npm install -g -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG"
grep -q '^npm install -g --legacy-peer-deps -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG"
grep -q 'npm error code ERESOLVE' "$npm_eresolve_retry_stderr"
grep -q 'retrying with --legacy-peer-deps' "$npm_eresolve_retry_stderr"

UPDATES_TEST_CASE

run_test "node retry keeps configured npm flags literal and dedupes legacy peer deps" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"@tarquinen/opencode-dcp":"3.1.13"}'
npm_eresolve_stderr="${tmp_dir}/npm-eresolve-stderr.log"
touch "${tmp_dir}/--flag=literal-glob-target"
config_home_npm_retry_flags="${tmp_dir}/home-npm-retry-flags"
mkdir -p "$config_home_npm_retry_flags"
cat >"${config_home_npm_retry_flags}/.updatesrc" <<EOF
NODE_NPM_INSTALL_FLAGS=--flag=* --legacy-peer-deps --strict-peer-deps
EOF
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --dry-run "* | *" ls "* | *" root "*) exit 0 ;;
esac
count=0
if [ -s "$NPM_RETRY_COUNT_FILE" ]; then
	count="$(cat "$NPM_RETRY_COUNT_FILE")"
fi
count=$((count + 1))
echo "$count" >"$NPM_RETRY_COUNT_FILE"
if [ "$count" -eq 1 ]; then
	echo "npm error code ERESOLVE" >&2
	exit 1
fi
case " $* " in
*" --legacy-peer-deps "*)
	exit 0
	;;
esac
exit 1
'
: >"$CALL_LOG"
out="$(cd "$tmp_dir" && NPM_RETRY_COUNT_FILE="${tmp_dir}/npm-retry-count" HOME="$config_home_npm_retry_flags" "$SCRIPT" --only node --no-emoji --no-color 2>"$npm_eresolve_stderr")"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npm install -g --flag=\* --legacy-peer-deps --strict-peer-deps -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG"
grep -q '^npm install -g --flag=\* --strict-peer-deps --legacy-peer-deps -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG"
if grep -q -- '--flag=literal-glob-target' "$CALL_LOG"; then
	echo "Expected NODE_NPM_INSTALL_FLAGS globs to remain literal" >&2
	exit 1
fi
retry_legacy_count="$(grep '^npm install -g --flag=\* --strict-peer-deps --legacy-peer-deps -- @tarquinen/opencode-dcp@3.1.13$' "$CALL_LOG" | grep -o -- '--legacy-peer-deps' | wc -l | tr -d ' ')"
if [ "$retry_legacy_count" -ne 1 ]; then
	echo "Expected retry command to include --legacy-peer-deps exactly once (got $retry_legacy_count)" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "node reruns npm with allow-scripts when npm requests approval" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"opencode-ai":"1.17.8"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --allow-scripts=opencode-ai,koffi "*)
	;;
*)
	echo "npm warn allow-scripts Run npm install -g --allow-scripts=opencode-ai,koffi to allow these scripts once" >&2
	;;
esac
'
: >"$CALL_LOG"
npm_allow_scripts_stderr="${tmp_dir}/npm-allow-scripts-stderr.log"
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$npm_allow_scripts_stderr")"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npm install -g -- opencode-ai@1.17.8$' "$CALL_LOG"
grep -q '^npm install -g --allow-scripts=opencode-ai,koffi -- opencode-ai@1.17.8$' "$CALL_LOG"
grep -q 'npm warn allow-scripts' "$npm_allow_scripts_stderr"
grep -q 'retrying once with npm-provided allow-scripts list' "$npm_allow_scripts_stderr"

UPDATES_TEST_CASE

run_test "node keeps a successful install after allow-scripts retry exhaustion" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"opencode-ai":"1.17.8"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --dry-run "*) exit 0 ;;
esac
echo "npm warn allow-scripts approve with --allow-scripts=opencode-ai,koffi" >&2
'
: >"$CALL_LOG"
npm_allow_scripts_exhausted_stderr="${tmp_dir}/npm-allow-scripts-exhausted-stderr.log"
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$npm_allow_scripts_exhausted_stderr")"
echo "$out" | grep -q '^==> node END (OK)'
if [ "$(grep '^npm install -g ' "$CALL_LOG" | grep -vc -- '--dry-run')" -ne 2 ]; then
	echo "Expected one allow-scripts retry and no further attempts" >&2
	exit 1
fi
grep -q '^npm install -g --allow-scripts=opencode-ai,koffi -- opencode-ai@1.17.8$' "$CALL_LOG"
grep -q 'npm install completed for opencode-ai@1.17.8, but npm still reports install scripts needing approval after retry' "$npm_allow_scripts_exhausted_stderr"
grep -q 'npm warn allow-scripts approve with --allow-scripts=opencode-ai,koffi' "$npm_allow_scripts_exhausted_stderr"

UPDATES_TEST_CASE

run_test "node extracts allow-scripts flag without npm command wording" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"opencode-ai":"1.17.8"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
case " $* " in
*" --allow-scripts=opencode-ai,koffi "*)
	;;
*)
	echo "npm warn allow-scripts approve with --allow-scripts=opencode-ai,koffi" >&2
	;;
esac
'
: >"$CALL_LOG"
npm_allow_scripts_flag_only_stderr="${tmp_dir}/npm-allow-scripts-flag-only-stderr.log"
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$npm_allow_scripts_flag_only_stderr")"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npm install -g -- opencode-ai@1.17.8$' "$CALL_LOG"
grep -q '^npm install -g --allow-scripts=opencode-ai,koffi -- opencode-ai@1.17.8$' "$CALL_LOG"
grep -q 'npm warn allow-scripts' "$npm_allow_scripts_flag_only_stderr"
grep -q 'retrying once with npm-provided allow-scripts list' "$npm_allow_scripts_flag_only_stderr"

UPDATES_TEST_CASE

run_test "node surfaces unparseable allow-scripts warnings without retrying" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"opencode-ai":"1.17.8"}'
# shellcheck disable=SC2016
write_stub npm '
echo "npm $*" >>"$CALL_LOG"
echo "npm warn allow-scripts install scripts need approval" >&2
'
: >"$CALL_LOG"
npm_allow_scripts_unparseable_stderr="${tmp_dir}/npm-allow-scripts-unparseable-stderr.log"
out="$("$SCRIPT" --only node --no-emoji --no-color 2>"$npm_allow_scripts_unparseable_stderr")"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^npm install -g -- opencode-ai@1.17.8$' "$CALL_LOG"
if grep -q '^npm install -g --allow-scripts=' "$CALL_LOG"; then
	echo "Expected unparseable allow-scripts warning to avoid a guessed retry" >&2
	exit 1
fi
grep -q 'no allow-scripts list could be parsed' "$npm_allow_scripts_unparseable_stderr"
grep -q 'npm warn allow-scripts install scripts need approval' "$npm_allow_scripts_unparseable_stderr"

UPDATES_TEST_CASE

run_test "NODE_NPM_INSTALL_FLAGS appears in node dry-run output" <<'UPDATES_TEST_CASE'
write_ncu_stub '{"npm":"11.7.0"}'
# shellcheck disable=SC2016
write_stub npm 'echo "npm $*" >>"$CALL_LOG"'
config_home_npm_flags="${tmp_dir}/home-npm-flags"
mkdir -p "$config_home_npm_flags"
cat >"${config_home_npm_flags}/.updatesrc" <<EOF
NODE_NPM_INSTALL_FLAGS=--legacy-peer-deps
EOF
out="$(HOME="$config_home_npm_flags" UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only node --no-emoji --no-color)"
echo "$out" | grep -q 'DRY RUN: npm install -g --legacy-peer-deps -- <packages\.\.\.>'

UPDATES_TEST_CASE

run_test "node dry-run without NODE_NPM_INSTALL_FLAGS omits extra flags" <<'UPDATES_TEST_CASE'
config_home_no_npm_flags="${tmp_dir}/home-no-npm-flags"
mkdir -p "$config_home_no_npm_flags"
cat >"${config_home_no_npm_flags}/.updatesrc" <<EOF
EOF
out="$(HOME="$config_home_no_npm_flags" UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only node --no-emoji --no-color)"
echo "$out" | grep -q 'DRY RUN: npm install -g -- <packages\.\.\.>'

UPDATES_TEST_CASE

run_test "node dry-run without NODE_NPM_INSTALL_FLAGS works under nounset" <<'UPDATES_TEST_CASE'
config_home_no_npm_flags="${tmp_dir}/home-no-npm-flags-nounset"
mkdir -p "$config_home_no_npm_flags"
out="$(HOME="$config_home_no_npm_flags" UPDATES_ALLOW_NON_DARWIN=1 bash -u "$SCRIPT" --dry-run --only node --no-emoji --no-color)"
echo "$out" | grep -q 'DRY RUN: npm install -g -- <packages\.\.\.>'

write_ncu_stub '{"npm":"11.7.0"}'
# shellcheck disable=SC2016
write_stub npm 'echo "npm $*" >>"$CALL_LOG"'

UPDATES_TEST_CASE

run_test "node prefers fnm before resolving npm tools" <<'UPDATES_TEST_CASE'
fnm_home="${tmp_dir}/home-fnm"
fnm_root="${fnm_home}/.local/share/fnm"
fnm_node_bin="${fnm_root}/node-versions/v99.0.0/installation/bin"
mkdir -p "$fnm_root" "$fnm_node_bin" "${fnm_home}/.nvm"
write_stub_to_dir "$fnm_node_bin" ncu '
if [ "${1:-}" = "--help" ]; then
	echo "--enginesNode"
	exit 0
fi
echo "{\"npm\":\"11.7.0\"}"
'
# shellcheck disable=SC2016
write_stub_to_dir "$fnm_node_bin" npm 'echo "fnm npm $*" >>"$CALL_LOG"'
cat >"${fnm_root}/fnm" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "env" ]; then
	echo 'export PATH="${fnm_node_bin}:\$PATH"'
	exit 0
fi
echo "fnm \$*" >>"$CALL_LOG"
EOF
chmod +x "${fnm_root}/fnm"
cat >"${fnm_home}/.nvm/nvm.sh" <<'EOF'
echo "nvm sourced" >>"$CALL_LOG"
EOF
: >"$CALL_LOG"
out="$(HOME="$fnm_home" PATH="$BASE_PATH" "$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^fnm use --silent-if-unchanged default$' "$CALL_LOG"
grep -q '^fnm npm install -g -- npm@11.7.0$' "$CALL_LOG"
if grep -q '^nvm sourced$' "$CALL_LOG"; then
	echo "Expected fnm to take precedence over NVM" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "node falls back to nvm when fnm default selection fails" <<'UPDATES_TEST_CASE'
fnm_fallback_home="${tmp_dir}/home-fnm-fallback"
fnm_fallback_root="${fnm_fallback_home}/.local/share/fnm"
fnm_fallback_node_bin="${fnm_fallback_root}/node-versions/v99.0.0/installation/bin"
fnm_fallback_nvm_root="${fnm_fallback_home}/.nvm"
fnm_fallback_nvm_bin="${fnm_fallback_nvm_root}/versions/node/v98.0.0/bin"
mkdir -p "$fnm_fallback_root" "$fnm_fallback_node_bin" "$fnm_fallback_nvm_bin"
write_stub_to_dir "$fnm_fallback_node_bin" ncu '
if [ "${1:-}" = "--help" ]; then
	echo "--enginesNode"
	exit 0
fi
echo "{\"npm\":\"11.7.0\"}"
'
# shellcheck disable=SC2016
write_stub_to_dir "$fnm_fallback_node_bin" npm 'echo "fnm npm $*" >>"$CALL_LOG"'
cat >"${fnm_fallback_root}/fnm" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "env" ]; then
	echo 'export PATH="${fnm_fallback_node_bin}:\$PATH"'
	exit 0
fi
echo "fnm \$*" >>"\$CALL_LOG"
exit 1
EOF
chmod +x "${fnm_fallback_root}/fnm"
write_stub_to_dir "$fnm_fallback_nvm_bin" ncu '
if [ "${1:-}" = "--help" ]; then
	echo "--enginesNode"
	exit 0
fi
echo "{\"npm\":\"11.7.0\"}"
'
# shellcheck disable=SC2016
write_stub_to_dir "$fnm_fallback_nvm_bin" npm 'echo "nvm npm $*" >>"$CALL_LOG"'
cat >"${fnm_fallback_nvm_root}/nvm.sh" <<EOF
echo "nvm sourced" >>"\$CALL_LOG"
export NVM_BIN="${fnm_fallback_nvm_bin}"
export PATH="${fnm_fallback_nvm_bin}:\$PATH"
nvm() { return 0; }
EOF
: >"$CALL_LOG"
out="$(HOME="$fnm_fallback_home" NVM_DIR="$fnm_fallback_nvm_root" PATH="$BASE_PATH" "$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^fnm use --silent-if-unchanged default$' "$CALL_LOG"
grep -q '^nvm sourced$' "$CALL_LOG"
grep -q '^nvm npm install -g -- npm@11.7.0$' "$CALL_LOG"
if grep -q '^fnm npm ' "$CALL_LOG"; then
	echo "Expected NVM fallback after failed fnm default selection" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "node sources nvm before resolving npm tools" <<'UPDATES_TEST_CASE'
nvm_home="${tmp_dir}/home-nvm"
nvm_root="${nvm_home}/.nvm"
nvm_bin="${nvm_root}/versions/node/v99.0.0/bin"
mkdir -p "$nvm_bin"
write_stub_to_dir "$nvm_bin" ncu '
if [ "${1:-}" = "--help" ]; then
	echo "--enginesNode"
	exit 0
fi
echo "{\"npm\":\"11.7.0\"}"
'
# shellcheck disable=SC2016
write_stub_to_dir "$nvm_bin" npm 'echo "nvm npm $*" >>"$CALL_LOG"'
cat >"${nvm_root}/nvm.sh" <<EOF
export NVM_BIN="${nvm_bin}"
export PATH="${nvm_bin}:\$PATH"
nvm() { return 0; }
EOF
: >"$CALL_LOG"
out="$(HOME="$nvm_home" NVM_DIR="$nvm_root" PATH="$BASE_PATH" "$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^nvm npm install -g -- npm@11.7.0$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "node tolerates failing nvm.sh" <<'UPDATES_TEST_CASE'
failing_nvm_home="${tmp_dir}/home-nvm-failing"
failing_nvm_root="${failing_nvm_home}/.nvm"
mkdir -p "$failing_nvm_root"
cat >"${failing_nvm_root}/nvm.sh" <<'EOF'
false
return 1
EOF
write_ncu_stub '{"npm":"11.7.0"}'
# shellcheck disable=SC2016
write_stub npm 'echo "fallback npm $*" >>"$CALL_LOG"'
: >"$CALL_LOG"
out="$(HOME="$failing_nvm_home" NVM_DIR="$failing_nvm_root" "$SCRIPT" --only node --no-emoji --no-color)"
echo "$out" | grep -q '^==> node END (OK)'
grep -q '^fallback npm install -g -- npm@11.7.0$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "node falls back to npx npm-check-updates" <<'UPDATES_TEST_CASE'
rm -f "${stub_bin}/ncu"
# shellcheck disable=SC2016
write_stub npm 'echo "npm $*" >>"$CALL_LOG"'
# shellcheck disable=SC2016
write_stub npx '
echo "npx $*" >>"$CALL_LOG"
echo "{\"npm\":\"11.8.0\"}"
'
node_fallback_bin="${tmp_dir}/node-fallback-bin"
mkdir -p "$node_fallback_bin"
ln -sf "${stub_bin}/uname" "${node_fallback_bin}/uname"
ln -sf "${stub_bin}/npx" "${node_fallback_bin}/npx"
ln -sf "${stub_bin}/npm" "${node_fallback_bin}/npm"
: >"$CALL_LOG"
PATH="${node_fallback_bin}:${BASE_PATH}" "$SCRIPT" --only node --no-emoji --no-color >/dev/null
grep -q '^npx --yes npm-check-updates -g --enginesNode --jsonUpgraded --packageManager npm$' "$CALL_LOG"
grep -q '^npm install -g -- npm@11.8.0$' "$CALL_LOG"
rm -f "${stub_bin}/npx"
write_ncu_stub '{"npm":"11.7.0"}'

UPDATES_TEST_CASE

run_test "Linux dnf module (non-interactive dry-run)" <<'UPDATES_TEST_CASE'
ensure_linux_pm_path
write_stub uname 'echo Linux'
# shellcheck disable=SC2016
write_stub dnf 'echo "dnf $*" >>"$CALL_LOG"'
rm -f "${stub_bin}/apt-get"
# shellcheck disable=SC2016
write_stub sudo 'echo "sudo $*" >>"$CALL_LOG"; if [ "${1:-}" = "-n" ]; then shift; fi; "$@"'
: >"$CALL_LOG"
out="$(PATH="$LINUX_PM_PATH" "$SCRIPT" --only linux --non-interactive --dry-run --no-emoji --no-color)"
echo "$out" | grep -q 'DRY RUN:.*dnf upgrade'

# Without root or sudo, a default run skips the module and --only fails it.
no_sudo_bin="${tmp_dir}/no-sudo-bin"
mkdir -p "$no_sudo_bin"
write_stub_to_dir "$no_sudo_bin" id 'echo 1000'
rm -f "${stub_bin}/sudo" "${LINUX_PM_PATH#*:}/sudo"
out="$(PATH="${no_sudo_bin}:${LINUX_PM_PATH}" "$SCRIPT" --dry-run --skip "brew,shell,repos,winget,node,bun,python,uv,mas,pipx,rustup,gh,claude,codex,opencode,cursor,pi,skills,mise,go,macos" --no-emoji --no-color 2>&1)"
grep -q '^Skipping linux: requires root or sudo\.$' <<<"$out"
if PATH="${no_sudo_bin}:${LINUX_PM_PATH}" "$SCRIPT" --dry-run --only linux --no-emoji --no-color >/dev/null 2>&1; then
	echo "Expected --only linux to fail without root or sudo" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "Linux pacman module (non-interactive dry-run)" <<'UPDATES_TEST_CASE'
ensure_linux_pm_path
write_stub uname 'echo Linux'
# shellcheck disable=SC2016
write_stub pacman 'echo "pacman $*" >>"$CALL_LOG"'
rm -f "${stub_bin}/apt-get" "${stub_bin}/dnf"
# shellcheck disable=SC2016
write_stub sudo 'echo "sudo $*" >>"$CALL_LOG"; if [ "${1:-}" = "-n" ]; then shift; fi; "$@"'
: >"$CALL_LOG"
out="$(PATH="$LINUX_PM_PATH" "$SCRIPT" --only linux --non-interactive --dry-run --no-emoji --no-color)"
echo "$out" | grep -q 'DRY RUN:.*pacman -Syu'

UPDATES_TEST_CASE

run_test "Linux zypper module (non-interactive dry-run)" <<'UPDATES_TEST_CASE'
ensure_linux_pm_path
write_stub uname 'echo Linux'
# shellcheck disable=SC2016
write_stub zypper 'echo "zypper $*" >>"$CALL_LOG"'
rm -f "${stub_bin}/apt-get" "${stub_bin}/dnf" "${stub_bin}/pacman"
# shellcheck disable=SC2016
write_stub sudo 'echo "sudo $*" >>"$CALL_LOG"; if [ "${1:-}" = "-n" ]; then shift; fi; "$@"'
: >"$CALL_LOG"
out="$(PATH="$LINUX_PM_PATH" "$SCRIPT" --only linux --non-interactive --dry-run --no-emoji --no-color)"
# zypper takes --non-interactive only before the command.
grep -q 'DRY RUN: .*zypper --non-interactive refresh$' <<<"$out"
grep -q 'DRY RUN: .*zypper --non-interactive update$' <<<"$out"

# Codes 102, 103 and 106 report a finished run; anything else is a failure.
# shellcheck disable=SC2016
write_stub zypper 'echo "zypper $*" >>"$CALL_LOG"; case " $* " in *" update "*) exit "$ZYPPER_STUB_RC" ;; esac'
for case in '102|restart the computer' '103|run updates again' '106|skipped repositories'; do
	out="$(ZYPPER_STUB_RC="${case%%|*}" PATH="$LINUX_PM_PATH" "$SCRIPT" --only linux -n --no-emoji --no-color 2>&1)"
	grep -q '^==> linux END (OK)' <<<"$out"
	grep -q "^WARN: linux: .*${case#*|}" <<<"$out"
done
if ZYPPER_STUB_RC=4 PATH="$LINUX_PM_PATH" "$SCRIPT" --only linux -n --no-emoji --no-color >/dev/null 2>&1; then
	echo "Expected zypper exit 4 to fail the module" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "Linux apk module (non-interactive dry-run)" <<'UPDATES_TEST_CASE'
ensure_linux_pm_path
write_stub uname 'echo Linux'
# shellcheck disable=SC2016
write_stub apk 'echo "apk $*" >>"$CALL_LOG"'
rm -f "${stub_bin}/apt-get" "${stub_bin}/dnf" "${stub_bin}/pacman" "${stub_bin}/zypper"
# shellcheck disable=SC2016
write_stub sudo 'echo "sudo $*" >>"$CALL_LOG"; if [ "${1:-}" = "-n" ]; then shift; fi; "$@"'
: >"$CALL_LOG"
out="$(PATH="$LINUX_PM_PATH" "$SCRIPT" --only linux --non-interactive --dry-run --no-emoji --no-color)"
echo "$out" | grep -q 'DRY RUN:.*apk update'
echo "$out" | grep -q 'DRY RUN:.*apk upgrade'

# Restore Darwin uname and clean up Linux-only stubs
write_stub uname 'echo Darwin'
rm -f "${stub_bin}/dnf" "${stub_bin}/pacman" "${stub_bin}/zypper" "${stub_bin}/apk" "${stub_bin}/sudo"
# shellcheck disable=SC2016
write_stub apt-get 'echo "apt-get $*" >>"$CALL_LOG"'

UPDATES_TEST_CASE

run_test "config quoted values parse correctly" <<'UPDATES_TEST_CASE'
config_home_quoted="${tmp_dir}/home-config-quoted"
mkdir -p "$config_home_quoted"
cat >"${config_home_quoted}/.updatesrc" <<EOF
BREW_MODE="greedy"
EOF
out="$(HOME="$config_home_quoted" "$SCRIPT" --dry-run --only brew --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: brew upgrade --greedy$'

config_home_squoted="${tmp_dir}/home-config-squoted"
mkdir -p "$config_home_squoted"
cat >"${config_home_squoted}/.updatesrc" <<EOF
BREW_MODE='greedy'
EOF
out="$(HOME="$config_home_squoted" "$SCRIPT" --dry-run --only brew --no-emoji --no-color)"
echo "$out" | grep -q '^DRY RUN: brew upgrade --greedy$'

UPDATES_TEST_CASE

run_test "config boolean keys work from config file" <<'UPDATES_TEST_CASE'
config_home_bools="${tmp_dir}/home-config-bools"
mkdir -p "$config_home_bools"
cat >"${config_home_bools}/.updatesrc" <<EOF
MAS_UPGRADE=1
MACOS_UPDATES=1
EOF
# shellcheck disable=SC2016
write_stub mas 'echo "mas $*" >>"$CALL_LOG"'
out="$(HOME="$config_home_bools" "$SCRIPT" --dry-run --skip node,python,pipx,rustup,gh,claude,codex,opencode,cursor,pi,linux --no-emoji --no-color)"
echo "$out" | grep -q '^==> mas START$'
echo "$out" | grep -q '^==> macos START$'

UPDATES_TEST_CASE

run_test "--strict stops on first module failure" <<'UPDATES_TEST_CASE'
write_stub uname 'echo Darwin'
write_stub brew 'exit 1'
set +e
strict_out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --strict --only brew,node --no-emoji --no-color 2>&1)"
strict_rc=$?
set -e
if [ "$strict_rc" -ne 1 ]; then
	echo "Expected exit code 1 for --strict with failing module (got $strict_rc)" >&2
	exit 1
fi
echo "$strict_out" | grep -q '==> brew END (FAIL)'
if echo "$strict_out" | grep -q '==> node START'; then
	echo "Expected --strict to stop before node module" >&2
	exit 1
fi
# Restore brew stub
# shellcheck disable=SC2016
write_stub brew 'echo "brew $*" >>"$CALL_LOG"'

UPDATES_TEST_CASE

run_test "still-running messages pause while a command reads keys" <<'UPDATES_TEST_CASE'
progress_dir="${tmp_dir}/progress"
progress_bin="${progress_dir}/bin"
mkdir -p "$progress_bin"
# Stands in for the terminal. It answers only on the stdin updates was given,
# so the heartbeat helper must keep that stdin, and it logs each answer so the
# brew stub can wait for a number of checks instead of a fixed time. The cooked
# mode keeps lookalike flags (-echok, -echoprt, -echonl) that are not echo off.
# shellcheck disable=SC2016
write_stub_to_dir "$progress_bin" stty '
[ "$*" = "-a" ] || exit 64
"$SYSTEM_PYTHON3" -I -c "import os, sys; a = os.fstat(0); b = os.stat(sys.argv[1]); sys.exit((a.st_dev, a.st_ino) != (b.st_dev, b.st_ino))" "$STTY_STUB_STDIN" || exit 1
echo check >>"$STTY_STUB_LOG"
[ -z "${STTY_STUB_NO_TERMINAL:-}" ] || exit 1
icanon="${STTY_STUB_ICANON:-icanon}" echo="${STTY_STUB_ECHO:-echo}"
if [ "$(wc -l <"$STTY_STUB_LOG")" -eq "${STTY_STUB_RAW_AT:-0}" ]; then
	icanon=-icanon echo=-echo
fi
printf "speed 38400 baud; 24 rows; 80 columns;\nlflags: %s isig iexten %s echoe -echok echoke\n\t-echoprt -echonl\n" "$icanon" "$echo"
'
# Reports the terminal's foreground process group and updates' own group:
# equal for a foreground job, different for a background one.
# shellcheck disable=SC2016
write_stub_to_dir "$progress_bin" ps '
[ "$1 $2 $3 $4 $5" = "-o tpgid= -o pgid= -p" ] || exit 64
printf "%s\n" "${PS_STUB_GROUPS-  4242  4242}"
exit "${PS_STUB_STATUS:-0}"
'
# brew update runs until the heartbeat has checked the terminal BREW_STUB_CHECKS times.
# shellcheck disable=SC2016
write_stub_to_dir "$progress_bin" brew '
[ "${1:-}" = update ] || exit 0
deadline=$((SECONDS + 90))
while [ "$(wc -l <"$STTY_STUB_LOG")" -lt "$BREW_STUB_CHECKS" ]; do
	[ "$SECONDS" -lt "$deadline" ] || { echo "brew stub: the terminal was checked too few times" >&2; exit 1; }
	sleep 0.1
done
'
progress_run() {
	local name="$1" checks="$2"
	shift 2
	: >"${progress_dir}/${name}.stdin"
	: >"${progress_dir}/${name}.checks"
	# Each run has its own cache directory: they overlap, and one lock would
	# let only the first of them start.
	env PATH="${progress_bin}:${PATH}" XDG_CACHE_HOME="${progress_dir}/${name}.cache" UPDATES_PROGRESS_INTERVAL=1 UPDATES_ALLOW_NON_DARWIN=1 \
		STTY_STUB_STDIN="${progress_dir}/${name}.stdin" STTY_STUB_LOG="${progress_dir}/${name}.checks" \
		BREW_STUB_CHECKS="$checks" "$@" \
		"$SCRIPT" --only brew --no-emoji --no-color <"${progress_dir}/${name}.stdin" >"${progress_dir}/${name}.out" 2>&1
}
hint='if it seems stuck, it may be waiting for input; '

progress_pids=()
progress_run cooked 2 &
progress_pids+=($!)
progress_run raw 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo &
progress_pids+=($!)
progress_run password 3 STTY_STUB_ECHO=-echo &
progress_pids+=($!)
progress_run single-key 3 STTY_STUB_ICANON=-icanon &
progress_pids+=($!)
progress_run background 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo PS_STUB_GROUPS="  4242  5151" &
progress_pids+=($!)
# When ps cannot show a terminal owner, updates counts as the foreground job.
progress_run no-terminal-linux 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo PS_STUB_GROUPS="   -1  5151" &
progress_pids+=($!)
progress_run no-terminal-macos 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo PS_STUB_GROUPS="    0  5151" &
progress_pids+=($!)
progress_run ps-failed 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo PS_STUB_GROUPS="  4242  5151" PS_STUB_STATUS=1 &
progress_pids+=($!)
progress_run ps-empty 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo PS_STUB_GROUPS= &
progress_pids+=($!)
progress_run ps-malformed 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo PS_STUB_GROUPS="  4242  51-51" &
progress_pids+=($!)
progress_run ps-dash 3 STTY_STUB_ICANON=-icanon STTY_STUB_ECHO=-echo PS_STUB_GROUPS="     -  5151" &
progress_pids+=($!)
progress_run long 12 &
progress_pids+=($!)
progress_run long-prompt-at-five-minutes 13 STTY_STUB_RAW_AT=10 &
progress_pids+=($!)
progress_run long-no-terminal 12 STTY_STUB_NO_TERMINAL=1 &
progress_pids+=($!)
for pid in "${progress_pids[@]}"; do
	wait "$pid"
done

grep -q '^brew: brew update: still running ([0-9]*s elapsed; Ctrl+C to cancel)$' "${progress_dir}/cooked.out"
for mode in raw password single-key no-terminal-linux no-terminal-macos ps-failed ps-empty ps-malformed ps-dash; do
	# Nothing may print over the prompt, not even a shell error from the checks.
	if grep -q 'still running\|expression expected\|line [0-9]*:' "${progress_dir}/${mode}.out"; then
		echo "Expected nothing printed while a command reads keys (${mode})" >&2
		cat "${progress_dir}/${mode}.out" >&2
		exit 1
	fi
	grep -q '^==> brew END (OK)' "${progress_dir}/${mode}.out"
done
# A background job sees the terminal mode of its shell's prompt, so it keeps reporting.
if ! grep -q '^brew: brew update: still running ([0-9]*s elapsed; Ctrl+C to cancel)$' "${progress_dir}/background.out"; then
	echo "Expected a background job to keep printing still-running messages" >&2
	cat "${progress_dir}/background.out" >&2
	exit 1
fi
# With a terminal, only the tenth interval's message (five minutes) adds the
# hint. When a prompt hides that message, the next printed one (here also the
# tenth printed) carries it.
for mode in long long-prompt-at-five-minutes; do
	if ! awk -v hint="$hint" '/still running/ { n++; if (n == 10) late = index($0, "elapsed; " hint "Ctrl+C to cancel)") > 0; else if (index($0, hint)) other = 1 } END { exit !(n >= 11 && late && !other) }' "${progress_dir}/${mode}.out"; then
		echo "Expected the input hint on the tenth printed message only (${mode})" >&2
		cat "${progress_dir}/${mode}.out" >&2
		exit 1
	fi
done
if [ "$(grep -c 'still running' "${progress_dir}/long-no-terminal.out")" -lt 11 ] || grep -qF "$hint" "${progress_dir}/long-no-terminal.out"; then
	echo "Expected eleven or more messages, none with the input hint, without a terminal" >&2
	cat "${progress_dir}/long-no-terminal.out" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "still-running messages pause during a raw-mode prompt on a real terminal" <<'UPDATES_TEST_CASE'
pty_dir="${tmp_dir}/pty"
mkdir -p "${pty_dir}/bin"
# Like Homebrew's confirmation, read one key in raw mode. Then wait in cooked
# mode until the driver has seen a still-running message and sends Enter. It
# uses /dev/tty, as sudo does, so it works when stdin is not the terminal.
# shellcheck disable=SC2016
write_stub_to_dir "${pty_dir}/bin" brew '
[ "${1:-}" = update ] || exit 0
saved="$(stty -g </dev/tty)"
stty raw -echo </dev/tty
printf "proceed? [y/n]"
IFS= read -r -n 1 key </dev/tty
stty "$saved" </dev/tty
printf "\nanswered %s\n" "$key"
IFS= read -r _ </dev/tty
'
# A background job never prompts; it runs until its log shows two messages.
mkdir -p "${pty_dir}/background-bin"
# shellcheck disable=SC2016
write_stub_to_dir "${pty_dir}/background-bin" brew '
[ "${1:-}" = update ] || exit 0
deadline=$((SECONDS + 30))
until [ "$(grep -c "still running" "$PTY_BACKGROUND_LOG")" -ge 2 ]; do
	[ "$SECONDS" -lt "$deadline" ] || exit 1
	sleep 0.1
done
'
cat >"${pty_dir}/drive.py" <<'PY'
import os
import pty
import select
import sys
import termios
import time

background_log = os.environ.get("PTY_BACKGROUND_LOG")
pid, fd = pty.fork()
if pid == 0:
    if os.environ.get("PTY_STDIN_NULL"):
        # Keep the terminal as the controlling terminal, but not as stdin.
        os.dup2(os.open(os.devnull, os.O_RDONLY), 0)
    if background_log:
        # Act like an interactive shell at its prompt: stay the terminal's
        # foreground group with echo and line editing off, as zsh's line editor
        # does, and run updates as a background job that writes to a log.
        attrs = termios.tcgetattr(0)
        attrs[3] &= ~(termios.ICANON | termios.ECHO)
        termios.tcsetattr(0, termios.TCSANOW, attrs)
        job = os.fork()
        if job == 0:
            os.setpgid(0, 0)
            log = os.open(background_log, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
            os.dup2(log, 1)
            os.dup2(log, 2)
            os.execvp(sys.argv[1], sys.argv[1:])
        _, job_status = os.waitpid(job, 0)
        os._exit(os.WEXITSTATUS(job_status) if os.WIFEXITED(job_status) else 1)
    os.execvp(sys.argv[1], sys.argv[1:])

out = bytearray()
eof = False


def pump(until, timeout):
    """Collect terminal output until until() holds, EOF, or the timeout."""
    global eof
    deadline = time.monotonic() + timeout
    while not until() and not eof:
        left = deadline - time.monotonic()
        if left <= 0:
            break
        ready, _, _ = select.select([fd], [], [], left)
        if not ready:
            continue
        try:
            chunk = os.read(fd, 4096)
        except OSError:  # Linux reports EIO once the other side closes.
            chunk = b""
        if chunk:
            out.extend(chunk)
        else:
            eof = True
    return until()


def fail(reason):
    sys.stderr.write("%s\n--- terminal output ---\n%s\n" % (reason, out.decode(errors="replace")))
    try:
        os.kill(pid, 15)
    except ProcessLookupError:
        pass
    sys.exit(1)


def finish():
    pump(lambda: False, 90)
    if not eof:
        fail("updates did not exit")
    _, status = os.waitpid(pid, 0)
    if background_log:
        with open(background_log, "rb") as log:
            out.extend(log.read())
    if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0 or b"==> brew END (OK)" not in out:
        fail("updates did not finish cleanly (wait status %d)" % status)


if background_log:
    finish()
    if b"still running" not in out:
        fail("a background job printed no still-running messages")
    sys.exit(0)

prompt = b"proceed? [y/n]"
if not pump(lambda: prompt in out, 60):
    fail("the brew stub never prompted")
# A message that raced the switch to raw mode can land just after the prompt,
# so judge only what arrives over the next three intervals.
pump(lambda: False, 0.5)
start = len(out)
pump(lambda: False, 3)
if b"still running" in out[start:]:
    fail("a still-running message was printed during the raw-mode prompt")
os.write(fd, b"y")
answered = b"answered y"
if not pump(lambda: answered in out and b"still running" in out[out.find(answered):], 60):
    fail("no still-running message after the prompt was answered")
os.write(fd, b"\n")
finish()
PY
# With the terminal on stdin, with only the controlling terminal, and as a
# background job while the shell's prompt holds the terminal.
XDG_CACHE_HOME="${pty_dir}/cache1" PATH="${pty_dir}/bin:${PATH}" UPDATES_PROGRESS_INTERVAL=1 UPDATES_ALLOW_NON_DARWIN=1 \
	"$SYSTEM_PYTHON3" -I "${pty_dir}/drive.py" "$SCRIPT" --only brew --no-emoji --no-color &
pty_stdin=$!
XDG_CACHE_HOME="${pty_dir}/cache2" PATH="${pty_dir}/bin:${PATH}" UPDATES_PROGRESS_INTERVAL=1 UPDATES_ALLOW_NON_DARWIN=1 PTY_STDIN_NULL=1 \
	"$SYSTEM_PYTHON3" -I "${pty_dir}/drive.py" "$SCRIPT" --only brew --no-emoji --no-color &
pty_tty_only=$!
XDG_CACHE_HOME="${pty_dir}/cache3" PATH="${pty_dir}/background-bin:${PATH}" UPDATES_PROGRESS_INTERVAL=1 UPDATES_ALLOW_NON_DARWIN=1 \
	PTY_BACKGROUND_LOG="${pty_dir}/background.log" \
	"$SYSTEM_PYTHON3" -I "${pty_dir}/drive.py" "$SCRIPT" --only brew --no-emoji --no-color &
pty_background=$!
wait "$pty_stdin"
wait "$pty_tty_only"
wait "$pty_background"

UPDATES_TEST_CASE

run_test "--log-file writes output to file" <<'UPDATES_TEST_CASE'
write_stub uname 'echo Darwin'
log_file="${tmp_dir}/test-log-file.log"
logfile_out="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --dry-run --only brew --log-file "$log_file" --no-emoji --no-color 2>&1)"
if [ ! -f "$log_file" ]; then
	echo "Expected log file to exist" >&2
	exit 1
fi
grep -q 'brew START' "$log_file"
echo "$logfile_out" | grep -q 'brew START'

UPDATES_TEST_CASE

run_test "--log-file is complete on return" <<'UPDATES_TEST_CASE'
log_dir="${tmp_dir}/log-complete"
mkdir -p "${log_dir}/bin"
write_stub_to_dir "${log_dir}/bin" tee "sleep 1; exec $(command -v tee) \"\$@\""
PATH="${log_dir}/bin:${PATH}" "$SCRIPT" --only bun --log-file "${log_dir}/log" --no-color >"${log_dir}/out"
grep -q '^==> SUMMARY ' "${log_dir}/log"
grep -q '^==> SUMMARY ' "${log_dir}/out"

UPDATES_TEST_CASE

run_test "--log-file keeps stdout and stderr apart" <<'UPDATES_TEST_CASE'
log_dir="${tmp_dir}/log-streams"
mkdir -p "$log_dir"
rc=0
BUN_STUB_UPDATE_ERROR="error: boom" "$SCRIPT" --only bun --log-file "${log_dir}/log" --no-color >"${log_dir}/out" 2>"${log_dir}/err" || rc=$?
[ "$rc" -eq 1 ]
for stream in out err; do
	case "$stream" in
	out) here='^==> SUMMARY ' elsewhere='^ERROR: Completed ' ;;
	err) here='^ERROR: Completed ' elsewhere='^==> SUMMARY ' ;;
	esac
	grep -q "$here" "${log_dir}/${stream}"
	[ "$(grep -c "$elsewhere" "${log_dir}/${stream}" || true)" -eq 0 ]
	grep -q "$here" "${log_dir}/log"
done

UPDATES_TEST_CASE

run_test "--log-file works when the caller closed the streams" <<'UPDATES_TEST_CASE'
log_dir="${tmp_dir}/log-closed"
mkdir -p "$log_dir"
for args in '>&- 2>&-' '<&- >&- 2>&-' '--json >&- 2>&-'; do
	rm -f "${log_dir}/log"
	(
		# If tee reads its own output, this keeps it from filling the disk.
		ulimit -f 200
		eval 'exec "$SCRIPT" --only bun --log-file "${log_dir}/log" --no-color '"$args"
	)
	[ "$(grep -c '^==> SUMMARY ' "${log_dir}/log")" -eq 1 ]
done

UPDATES_TEST_CASE

run_test "a log file that cannot be written stops the run" <<'UPDATES_TEST_CASE'
: >"$CALL_LOG"
rc=0
out="$("$SCRIPT" --only bun --log-file "$tmp_dir" --no-color 2>&1)" || rc=$?
[ "$rc" -eq 2 ]
[ "$out" = "ERROR: Cannot write to the log file: ${tmp_dir}" ]
[ ! -s "$CALL_LOG" ]

UPDATES_TEST_CASE

run_test "a nested run writes its own log file" <<'UPDATES_TEST_CASE'
nested_dir="${tmp_dir}/nested-log"
mkdir -p "${nested_dir}/bin"
# shellcheck disable=SC2016
write_stub_to_dir "${nested_dir}/bin" brew '[ "$1" != update ] || "$NESTED_SCRIPT" --only bun --log-file "$NESTED_DIR/inner.log" --no-color'
NESTED_SCRIPT="$SCRIPT" NESTED_DIR="$nested_dir" PATH="${nested_dir}/bin:${PATH}" "$SCRIPT" --only brew --log-file "${nested_dir}/outer.log" --no-color >/dev/null 2>&1
grep -q '^==> bun END (OK)' "${nested_dir}/inner.log"
grep -q '^==> brew END (OK)' "${nested_dir}/outer.log"

UPDATES_TEST_CASE

run_test "--log-file + --json interaction" <<'UPDATES_TEST_CASE'
log_file_json="${tmp_dir}/test-log-file-json.log"
json_log_stderr="${tmp_dir}/json-log-stderr.log"
json_log_stdout="$(UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --json --dry-run --only brew --log-file "$log_file_json" --no-emoji --no-color 2>"$json_log_stderr")"
printf '%s\n' "$json_log_stdout" | python3 -c "
import json, sys
found = False
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    obj = json.loads(line)
    if obj.get('event') == 'module_start':
        found = True
assert found, 'Expected module_start event in JSON stdout'
"
grep -q '==> brew START' "$log_file_json"

UPDATES_TEST_CASE

run_test "--parallel validation" <<'UPDATES_TEST_CASE'
write_stub uname 'echo Darwin'
set +e
UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --parallel 0 --dry-run --only brew --no-emoji --no-color >/dev/null 2>&1
rc=$?
set -e
if [ "$rc" -ne 2 ]; then
	echo "Expected exit code 2 for --parallel 0 (got $rc)" >&2
	exit 1
fi
set +e
UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --parallel abc --dry-run --only brew --no-emoji --no-color >/dev/null 2>&1
rc=$?
set -e
if [ "$rc" -ne 2 ]; then
	echo "Expected exit code 2 for --parallel abc (got $rc)" >&2
	exit 1
fi
set +e
UPDATES_ALLOW_NON_DARWIN=1 "$SCRIPT" --parallel 2 --dry-run --only brew --no-emoji --no-color >/dev/null 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
	echo "Expected exit code 0 for --parallel 2 (got $rc)" >&2
	exit 1
fi
rc=0
out="$("$SCRIPT" --parallel 99999999999999999999 --dry-run --only brew --no-color 2>&1)" || rc=$?
[ "$rc" -eq 2 ]
grep -q -- '--parallel must be >= 1 and <= 999' <<<"$out"

UPDATES_TEST_CASE

run_test "--only linux on macOS exits with error" <<'UPDATES_TEST_CASE'
write_stub uname 'echo Darwin'
set +e
linux_on_mac_out="$("$SCRIPT" --only linux --no-emoji --no-color 2>&1)"
rc=$?
set -e
if [ "$rc" -ne 2 ]; then
	echo "Expected exit code 2 for --only linux on macOS (got $rc)" >&2
	exit 1
fi
echo "$linux_on_mac_out" | grep -q 'not supported'

UPDATES_TEST_CASE

run_test "--log-file refuses an option as its path" <<'UPDATES_TEST_CASE'
log_option_dir="${tmp_dir}/log-option"
mkdir -p "$log_option_dir"
: >"$CALL_LOG"
for option in --dry-run --doctor -n -h; do
	rc=0
	out="$(cd "$log_option_dir" && "$SCRIPT" --only brew --log-file "$option" --no-color 2>&1)" || rc=$?
	[ "$rc" -eq 2 ]
	grep -Fq -- "--log-file requires a path (got the option ${option}; for a file with that name, use ./${option})" <<<"$out"
done
if [ -s "$CALL_LOG" ] || [ -n "$(ls -A "$log_option_dir")" ]; then
	echo "Expected a missing --log-file path to stop before running or writing anything" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "JSONL escapes control characters" <<'UPDATES_TEST_CASE'
control_home="${tmp_dir}/home-control"
mkdir -p "$control_home"
printf 'BREW_MODE=a\033[31mb\001c\\u0041\n' >"${control_home}/.updatesrc"
HOME="$control_home" "$SCRIPT" --json --dry-run --only brew --no-color 2>/dev/null | "$SYSTEM_PYTHON3" -c '
import json, sys
events = [json.loads(line) for line in sys.stdin]
assert any(e.get("message", "").endswith("(got: a\x1b[31mb\x01c\\u0041)") for e in events), events
'

UPDATES_TEST_CASE

run_test "a signal while a tool is starting leaves nothing running" <<'UPDATES_TEST_CASE'
gap_dir="${tmp_dir}/gap"
mkdir -p "${gap_dir}/bin"
write_stub_to_dir "${gap_dir}/bin" uname 'echo Darwin'
# A tool with a worker of its own. skills has no version list, so it is the only
# command that this run starts.
# shellcheck disable=SC2016
write_stub_to_dir "${gap_dir}/bin" skills 'sleep 20 &
echo "$!" >"$GAP_WORKER.new"
mv "$GAP_WORKER.new" "$GAP_WORKER"
wait'
# Send the signal right after each step of starting a tool.
# shellcheck disable=SC2016
for step in 'exec_interruptible "$@" <&0' 'COMMAND_PIDS+=("$child")' 'COMMAND_TOOL_PIDS+=("$child")' 'command_heartbeat '; do
	awk -v step="$step" '{ print } index($0, "\t" step) {
		print "until [ -e \"$GAP_WORKER\" ]; do sleep 0.05; done; kill -TERM $$; :"
	}' "$SCRIPT" >"${gap_dir}/updates"
	rm -f "${gap_dir}/worker"
	rc=0
	GAP_WORKER="${gap_dir}/worker" PATH="${gap_dir}/bin:${BASE_PATH}" "$SYSTEM_BASH" "${gap_dir}/updates" --only skills --no-color >"${gap_dir}/out" 2>&1 || rc=$?
	if [ "$rc" -ne 143 ]; then
		echo "Expected exit 143 from a signal after: ${step}, got ${rc}" >&2
		exit 1
	fi
	worker="$(cat "${gap_dir}/worker")"
	# On Linux the worker can stay in the list as a zombie until it is reaped.
	if ps -o stat= -p "$worker" | grep -qv '^Z' || ps -A -o args= | grep -F "${gap_dir}/updates" | grep -Fv grep; then
		kill "$worker" 2>/dev/null || true
		echo "Expected nothing to survive a signal after: ${step}" >&2
		exit 1
	fi
done

UPDATES_TEST_CASE

run_test "JSONL leaves out bytes that are not UTF-8" <<'UPDATES_TEST_CASE'
{ "$SCRIPT" --json --only $'caf\351-\303\251' 2>/dev/null || true; } | "$SYSTEM_PYTHON3" -c '
import json, sys
event = json.loads(sys.stdin.buffer.read().decode("utf-8"))
assert event["message"] == "Unknown module in --only: caf-\u00e9", event
'

UPDATES_TEST_CASE

run_test "tools see the values the user exported" <<'UPDATES_TEST_CASE'
exported_bin="${tmp_dir}/exported-bin"
mkdir -p "$exported_bin"
# shellcheck disable=SC2016
write_stub_to_dir "$exported_bin" bun 'echo "bun saw [$DRY_RUN] [$LOG_LEVEL]" >>"$CALL_LOG"'
: >"$CALL_LOG"
DRY_RUN=1 LOG_LEVEL='my trace' PATH="${exported_bin}:${PATH}" "$SCRIPT" --only bun --no-color >/dev/null
grep -Fxq 'bun saw [1] [my trace]' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "a full disk does not hide the modules" <<'UPDATES_TEST_CASE'
# Bash 5.1 and later need the older behavior to write here-strings to a file.
out="$(
	trap '' XFSZ
	ulimit -f 0
	BASH_COMPAT=5.0 "$SCRIPT" --only brew --dry-run --no-color 2>&1
)"
grep -q '^==> SUMMARY ok=1 ' <<<"$out"

UPDATES_TEST_CASE

run_test "a tool's background process does not hold our output open" <<'UPDATES_TEST_CASE'
daemon_bin="${tmp_dir}/daemon-bin"
mkdir -p "$daemon_bin"
write_stub_to_dir "$daemon_bin" brew 'sleep 6 </dev/null >/dev/null 2>&1 &'
started="$SECONDS"
PATH="${daemon_bin}:${PATH}" "$SCRIPT" --only brew --no-brew-cleanup --no-color 2>&1 | cat >/dev/null
[ $((SECONDS - started)) -lt 5 ] || {
	echo "Expected the pipeline to close when updates exits" >&2
	exit 1
}

UPDATES_TEST_CASE

run_test "an inherited CDPATH does not redirect post-pull scripts" <<'UPDATES_TEST_CASE'
write_git_ready_stub
cdpath_root="${tmp_dir}/cdpath"
for base in here elsewhere; do
	mkdir -p "${cdpath_root}/${base}/repos/aman-x-setup/.git" "${cdpath_root}/${base}/repos/aman-x-setup/scripts"
	printf '#!/bin/sh\necho "ran %s" >>"$CALL_LOG"\n' "$base" >"${cdpath_root}/${base}/repos/aman-x-setup/scripts/update.sh"
	chmod +x "${cdpath_root}/${base}/repos/aman-x-setup/scripts/update.sh"
done
cdpath_home="${tmp_dir}/home-cdpath"
mkdir -p "$cdpath_home"
echo 'REPOS_DIR=repos' >"${cdpath_home}/.updatesrc"
: >"$CALL_LOG"
(cd "${cdpath_root}/here" && CDPATH="${cdpath_root}/elsewhere" HOME="$cdpath_home" "$SCRIPT" --only repos --no-color >/dev/null 2>&1)
grep -q '^ran here$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "python upgrades an active virtual environment only when asked" <<'UPDATES_TEST_CASE'
venv_bin="${tmp_dir}/venv-bin"
mkdir -p "$venv_bin"
write_stub_to_dir "$venv_bin" uname 'echo Darwin'
# The base interpreter carries the marker of a system-managed Python.
# shellcheck disable=SC2016
write_stub_to_dir "$venv_bin" python '
echo "python $*" >>"$CALL_LOG"
case "$*" in
*sys.base_prefix*) echo "venv:/work/project/.venv" ;;
*EXTERNALLY-MANAGED*) echo 1 ;;
*"list --editable"*) echo "[]" ;;
*json.load*) cat >/dev/null; echo django ;;
esac'
venv_others="brew,shell,repos,linux,winget,node,bun,uv,mas,pipx,rustup,gh,claude,codex,opencode,cursor,pi,skills,mise,go,macos"
run_venv() { PATH="${venv_bin}:${BASE_PATH}" "$SCRIPT" --no-emoji --no-color "$@" 2>&1; }
for args in '' '--pip-force' '--dry-run'; do
	: >"$CALL_LOG"
	# shellcheck disable=SC2086
	out="$(run_venv --skip "$venv_others" $args)"
	grep -Fq 'Skipping python: a virtual environment is active (/work/project/.venv); deactivate it to upgrade global packages, or use --only python to upgrade this environment.' <<<"$out"
	if grep -q -- '-m pip' "$CALL_LOG"; then
		echo "Expected pip not to run in a virtual environment" >&2
		exit 1
	fi
done
# --only python names the environment once, and does not use the user site.
: >"$CALL_LOG"
out="$(run_venv --only python)"
[ "$(grep -c '^WARN: python: using the active virtual environment (/work/project/.venv), not global packages$' <<<"$out")" -eq 1 ]
grep -q '^Warnings (1)$' <<<"$out"
grep -q '^python -m pip --disable-pip-version-check install -U --no-input django$' "$CALL_LOG"
if grep -q -- '--user' "$CALL_LOG"; then
	echo "Expected no user-site commands in a virtual environment" >&2
	exit 1
fi
# A required python that was skipped fails the run. Following a retry hint would
# change the project instead.
rc=0
out="$(run_venv --skip "$venv_others" --require python)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^ERROR: python: required, but skipped: a virtual environment is active' <<<"$out"
if grep -q '^Retry just the failures' <<<"$out"; then
	echo "Expected no retry hint for a module that was skipped" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "pip check problems are new when the earlier check printed nothing" <<'UPDATES_TEST_CASE'
printf 'a requires b\n' >"${tmp_dir}/pip-after"
: >"${tmp_dir}/pip-before"
sed '/^ORIGINAL_ARGS=(/,$d' "$SCRIPT" >"${tmp_dir}/updates-functions"
subset() { "$SYSTEM_BASH" -c '. "$1"; file_lines_subset_of "$2" "$3"' _ "${tmp_dir}/updates-functions" "$1" "$2"; }
if subset "${tmp_dir}/pip-after" "${tmp_dir}/pip-before"; then
	echo "Expected a problem missing from an empty baseline to count as new" >&2
	exit 1
fi
printf 'a requires b\nc requires d\n' >"${tmp_dir}/pip-before"
subset "${tmp_dir}/pip-after" "${tmp_dir}/pip-before"
subset /dev/null /dev/null

UPDATES_TEST_CASE

run_test "mas does not ask for a password under --non-interactive" <<'UPDATES_TEST_CASE'
mas_bin="${tmp_dir}/mas-password-bin"
mkdir -p "$mas_bin"
# shellcheck disable=SC2016
write_stub_to_dir "$mas_bin" sudo 'echo "sudo banner"; exit "${SUDO_STUB_RC:-1}"'
# shellcheck disable=SC2016
write_stub_to_dir "$mas_bin" mas 'echo "mas $*" >>"$CALL_LOG"
case "$1" in
version) echo "${MAS_STUB_VERSION:-7.0.0}" ;;
outdated) printf "%s" "${MAS_STUB_OUTDATED-497799835 Xcode (1 -> 2)}"; exit "${MAS_STUB_OUTDATED_RC:-0}" ;;
esac'
run_mas() { env "$@" PATH="${mas_bin}:${PATH}" "$SCRIPT" --only mas -n --no-emoji --no-color 2>&1; }
: >"$CALL_LOG"
if out="$(run_mas A=1)"; then
	echo "Expected mas to fail when it would need a password" >&2
	exit 1
fi
grep -q '^ERROR: mas: installing App Store updates needs an administrator password' <<<"$out"
if grep -q '^mas upgrade$' "$CALL_LOG"; then
	echo "Expected mas upgrade not to start" >&2
	exit 1
fi
if grep -q 'sudo banner' <<<"$out"; then
	echo "Expected sudo output to stay hidden" >&2
	exit 1
fi
# A failed check is not a password problem.
if out="$(run_mas MAS_STUB_OUTDATED_RC=1)"; then
	echo "Expected mas to fail when it cannot check for updates" >&2
	exit 1
fi
grep -q '^ERROR: mas: failed to check for App Store updates$' <<<"$out"
# Nothing to install, a cached sudo session, or an older mas needs no password.
for ok in MAS_STUB_OUTDATED= SUDO_STUB_RC=0 MAS_STUB_VERSION=3.1.0; do
	: >"$CALL_LOG"
	run_mas "$ok" >/dev/null
	grep -q '^mas upgrade$' "$CALL_LOG"
done

UPDATES_TEST_CASE

run_test "--check lists updates without running any updater" <<'UPDATES_TEST_CASE'
check_bin="${tmp_dir}/check-bin"
check_home="${tmp_dir}/home-check"
mkdir -p "$check_bin" "$check_home"
# Each stub prints what the real tool prints; anything but a query fails loudly.
check_stub() {
	# shellcheck disable=SC2016
	write_stub_to_dir "$check_bin" "$1" 'echo "$(basename "$0") $*" >>"$CALL_LOG"
case "$*" in
'"$2"'
*) echo "unexpected: $*" >&2; exit 64 ;;
esac'
}
check_stub brew '"outdated --verbose --formula") printf "jq (1.7) < 1.8\npython@3.13 (3.13.1, 3.13.2) < 3.13.3\nheld (1.0) < 2.0 [pinned at 1.0]\n" ;;'
check_stub ncu '"--help enginesNode") echo "--enginesNode" ;;
"-g --enginesNode --jsonUpgraded --packageManager npm") echo "{\"@scope/tool\":\"2.0.0\",\"plain\":\"1.1.0\"}" ;;'
# npm lists everything before it exits 1 for a problem, here in a linked package.
check_stub npm '"ls -g --depth=0 --parseable --long") printf "/lib:lib@\n/lib/node_modules/@scope/tool:@scope/tool@1.0.0:/src/@scope/tool\n/lib/node_modules/plain:plain@1.0.0:INVALID\n"; echo "npm error code ELSPROBLEMS" >&2; exit 1 ;;'
check_stub bun '"outdated -g") printf "bun outdated v1.4.5\n| Package | Current | Update | Latest |\n|---|---|---|---|\n│ @s/a (dev) │ 1.0.0 │ 1.1.0 │ 2.0.0 │\n| same | 1.0.0 | 1.0.0 | 2.0.0 |\n" ;;'
check_stub uv '"tool list --outdated") printf "ruff v0.1.0 [latest: 0.2.0]\n- ruff\n" ;;
"self update --dry-run") echo "Would update uv from v0.13.0 to v0.14.0" >&2 ;;'
check_stub pipx '"list --outdated") echo "pycowsay: 0.0.0.1 -> 0.0.0.2" ;;'
check_stub rustup '"check") printf "stable-x - Update available : 1.99.0 (aaa 2026-01-01) -> 1.100.1 (bbb 2026-02-02)\nnightly-x - Up to date : 1.102.0 (c)\nrustup - update available : 1.29.3 -> 1.29.4\n"; exit 100 ;;'
check_stub mas '"outdated") printf " 497799835  Microsoft Outlook  (27.2     -> 27.3)\n" ;;'
check_stub gh '"extension list") printf "gh stack\tgithub/gh-stack\tv0.1.1\n" ;;
"extension upgrade --all --dry-run") echo "[     stack]: would have upgraded from v0.1.1 to v0.3.0" ;;'
check_stub mise '"outdated --no-header") printf "jq  1  1.7  1.8.2 ~/.config/mise/config.toml\nnew  1  [MISSING]  2 x\n" ;;
"version --json") printf "{\n  \"version\": \"2026.11.0 linux-x64 (2026-11-03)\",\n  \"latest\": \"2026.12.16\"\n}\n" ;;
doctor) echo "self_update_available: yes"; exit 1 ;;'
check_stub claude '"never") ;;'
check_stub softwareupdate '"-l") printf "* Label: macOS 27.3.1-26C91\n\tTitle: macOS 27.3.1, Version: 27.3.1, Size: 6277347KiB, Recommended: YES,\n" ;;'
write_stub_to_dir "$check_bin" uname 'echo Darwin'
check_modules=brew,node,bun,uv,mas,pipx,rustup,gh,claude,mise,macos
run_check_cli() { HOME="$check_home" PATH="${check_bin}:${BASE_PATH}" "$SCRIPT" --check --no-color "$@"; }
rc=0
: >"$CALL_LOG"
out="$(run_check_cli --only "$check_modules" 2>&1)" || rc=$?
[ "$rc" -eq 3 ]
diff - <(grep -v '^Checking' <<<"$out") <<'EXPECTED'
  brew      2 outdated
              jq 1.7 -> 1.8
              python@3.13 3.13.2 -> 3.13.3
  node      2 outdated
              @scope/tool 1.0.0 -> 2.0.0
              plain 1.0.0 -> 1.1.0
  bun       1 outdated
              @s/a 1.0.0 -> 1.1.0
  uv        2 outdated
              ruff 0.1.0 -> 0.2.0
              uv 0.13.0 -> 0.14.0
  mas       1 outdated
              Microsoft Outlook 27.2 -> 27.3
  pipx      1 outdated
              pycowsay 0.0.0.1 -> 0.0.0.2
  rustup    2 outdated
              stable-x 1.99.0 -> 1.100.1
              rustup 1.29.3 -> 1.29.4
  gh        1 outdated
              stack v0.1.1 -> v0.3.0
  claude    can't tell (claude has no command that only checks)
  mise      2 outdated
              jq 1.7 -> 1.8.2
              mise 2026.11.0 -> 2026.12.16
  macos     1 outdated
              macOS 27.3.1 27.3.1
==> CHECK packages=15 outdated=10 current=0 unknown=1 skip=0 fail=0
EXPECTED

# JSONL carries every package and one result per module.
run_check_cli --json --only "$check_modules" 2>/dev/null >"${tmp_dir}/check.jsonl" || [ "$?" -eq 3 ]
"$SYSTEM_PYTHON3" - "${tmp_dir}/check.jsonl" <<'PYTHON'
import json, sys
events = [json.loads(line) for line in open(sys.argv[1])]
outdated = [e for e in events if e["event"] == "outdated"]
assert len(outdated) == 15, outdated
assert {k: outdated[1][k] for k in ("module", "package", "from", "to")} == {"module": "brew", "package": "python@3.13", "from": "3.13.2", "to": "3.13.3"}
results = {e["module"]: (e["status"], e["count"]) for e in events if e["event"] == "check_result"}
assert results["brew"] == ("outdated", 2) and results["claude"] == ("unknown", 0), results
summary = events[-1]
assert summary["event"] == "check_summary" and summary["packages"] == 15 and summary["unknown"] == 1, summary
assert not any(e["event"].startswith("module_") for e in events)
PYTHON

# Exit 0 when current, 1 when a query fails, 2 for a contradiction.
check_stub brew '"outdated --verbose --formula") ;;'
out="$(run_check_cli --only brew 2>&1)"
grep -q '^  brew      up to date$' <<<"$out"
check_stub brew '"outdated --verbose --formula") echo "Error: no network" >&2; exit 1 ;;'
rc=0
out="$(run_check_cli --only brew,pipx 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  brew      failed (Error: no network)$' <<<"$out"
grep -q '^  pipx      1 outdated$' <<<"$out"

# uv: a package manager's uv refuses, which is fine; other failures are not, and
# the tools found before one are still listed.
check_uv_stub() {
	check_stub uv '"tool list --outdated") printf "ruff v0.1.0 [latest: 0.2.0]\n" ;;
"self update --dry-run") echo "error: '"$1"'" >&2; exit 2 ;;'
}
check_uv_stub 'uv was installed through an external package manager and cannot update itself.'
rc=0
out="$(run_check_cli --only uv 2>&1)" || rc=$?
[ "$rc" -eq 3 ]
grep -q '^  uv        1 outdated$' <<<"$out"
check_uv_stub 'no network'
rc=0
out="$(run_check_cli --only uv 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  uv        failed (error: no network)$' <<<"$out"
grep -q '^              ruff 0.1.0 -> 0.2.0$' <<<"$out"
grep -q '^==> CHECK packages=1 outdated=0 current=0 unknown=0 skip=0 fail=1$' <<<"$out"

# Older versions of uv do not name the new version, or cannot list tools.
check_stub uv '"tool list --outdated") echo "error: unexpected argument '"'--outdated'"' found" >&2; exit 2 ;;
"self update --dry-run") echo "Would update uv from v0.10.8 to the latest version" >&2 ;;'
rc=0
out="$(run_check_cli --only uv 2>&1)" || rc=$?
[ "$rc" -eq 3 ]
grep -q '^  uv        1 outdated (this uv has no uv tool list --outdated)$' <<<"$out"
grep -q '^              uv 0.10.8 -> latest$' <<<"$out"
check_stub uv '*) echo "error: unexpected argument found" >&2; exit 2 ;;'
out="$(run_check_cli --only uv 2>&1)"
grep -q "^  uv        can't tell (this uv has no uv tool list --outdated)$" <<<"$out"

# pipx and gh list what they found before they fail for another package.
check_stub pipx '"list --outdated") echo "pycowsay: 0.0.0.1 -> 0.0.0.2"; echo "black: no index" >&2; exit 1 ;;'
check_stub gh '"extension list") printf "gh stack\tgithub/gh-stack\tv0.1.1\n" ;;
"extension upgrade --all --dry-run") printf "[stack]: would have upgraded from v0.1.1 to v0.3.0\n[ dash]: HTTP 404\n"; echo "X Failed upgrading extensions" >&2; exit 1 ;;'
rc=0
out="$(run_check_cli --only pipx,gh 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  pipx      failed (black: no index)$' <<<"$out"
grep -q '^              pycowsay 0.0.0.1 -> 0.0.0.2$' <<<"$out"
grep -q '^  gh        failed (X Failed upgrading extensions)$' <<<"$out"
grep -q '^              stack v0.1.1 -> v0.3.0$' <<<"$out"
grep -q '^==> CHECK packages=2 outdated=0 current=0 unknown=0 skip=0 fail=2$' <<<"$out"

# mise: a package manager updates its own copy, and a failed lookup is no answer.
for case in '\"2026.12.16\"|no|up to date' '\"2026.11.0\"|yes|up to date' "null|yes|can't tell (could not find the newest version of mise)"; do
	IFS='|' read -r latest available expected <<<"$case"
	check_stub mise '"outdated --no-header") ;;
"version --json") echo "{\"version\": \"2026.11.0 linux-x64\", \"latest\": '"$latest"'}" ;;
doctor) echo "self_update_available: '"$available"'"; exit 1 ;;'
	out="$(run_check_cli --only mise 2>&1)"
	grep -Fxq "  mise      ${expected}" <<<"$out"
done

# npm-check-updates fails without a word when it finds VOLTA_HOME, and gh needs
# a login. A run skips both, unless --only asks for them.
check_stub ncu '"--help enginesNode") echo "--enginesNode" ;;
"-g --enginesNode --jsonUpgraded --packageManager npm") [ -z "${VOLTA_HOME:-}" ] || exit 1; echo "{\"plain\":\"1.1.0\"}" ;;'
export VOLTA_HOME="${tmp_dir}/volta"
# Without Volta itself, the setting is a leftover that must not get in the way.
rc=0
out="$(run_check_cli --only node 2>&1)" || rc=$?
[ "$rc" -eq 3 ]
grep -q '^              plain 1.0.0 -> 1.1.0$' <<<"$out"
write_stub_to_dir "$check_bin" volta 'exit 0'
check_stub gh '"extension list") echo "To get started with GitHub CLI, please run:  gh auth login" >&2; exit 4 ;;'
rc=0
out="$(run_check_cli --only node,gh 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  node      failed (Volta manages global npm packages; update them with volta install)$' <<<"$out"
grep -q '^  gh        failed (could not list extensions (gh auth status may explain why))$' <<<"$out"
out="$(run_check_cli --skip "shell,repos,brew,bun,python,uv,pipx,rustup,claude,codex,opencode,cursor,pi,skills,mise,go" 2>&1)"
grep -q '^  node      skipped (Volta manages' <<<"$out"
grep -q '^==> CHECK packages=0 outdated=0 current=0 unknown=0 skip=2 fail=0$' <<<"$out"
out="$(HOME="$check_home" PATH="${check_bin}:${BASE_PATH}" "$SCRIPT" --only node --no-color 2>&1)" && exit 1
grep -q '^ERROR: node: Volta manages global npm packages' <<<"$out"
rm "${check_bin}/volta"
unset VOLTA_HOME

# What --only asked for and cannot be checked is a failure. A skills CLI that
# would run through npx is present, but cannot tell.
rm "${check_bin}/ncu"
write_stub_to_dir "$check_bin" npx 'echo "npx $*" >>"$CALL_LOG"'
echo SKILLS_NPX=1 >"${check_home}/.updatesrc"
: >"$CALL_LOG"
out="$(run_check_cli --only skills 2>&1)"
grep -q "^  skills    can't tell (skills has no command that only checks)$" <<<"$out"
[ ! -s "$CALL_LOG" ]
rm "${check_bin}/npx" "${check_home}/.updatesrc"
rc=0
out="$(run_check_cli --only node 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  node      failed (npm-check-updates not available (need ncu or npx))$' <<<"$out"
for other in --dry-run --doctor; do
	rc=0
	run_check_cli "$other" >/dev/null 2>&1 || rc=$?
	[ "$rc" -eq 2 ]
done

UPDATES_TEST_CASE

run_test "--check reads system package managers in any language" <<'UPDATES_TEST_CASE'
locale_bin="${tmp_dir}/locale-bin"
mkdir -p "$locale_bin"
write_stub_to_dir "$locale_bin" uname 'echo Linux'
write_stub_to_dir "$locale_bin" apt-get 'exit 64'
# shellcheck disable=SC2016
write_stub_to_dir "$locale_bin" apt 'word="aktualisierbar von"; [ "${LC_ALL:-}" != C ] || word="upgradable from"
echo "bash/stable 5.2.15-2+b13 arm64 [$word: 5.2.15-2+b2]"'
rc=0
out="$(LC_ALL=de_DE.UTF-8 PATH="${locale_bin}:${BASE_PATH}" "$SCRIPT" --only linux --check --no-color 2>/dev/null)" || rc=$?
[ "$rc" -eq 3 ]
grep -q '^              bash 5.2.15-2+b2 -> 5.2.15-2+b13$' <<<"$out"

UPDATES_TEST_CASE

run_test "--check lists what dnf, yum, and zypper report" <<'UPDATES_TEST_CASE'
ensure_linux_pm_path
pm_bin="${tmp_dir}/pm-bin"
mkdir -p "$pm_bin"
write_stub_to_dir "$pm_bin" uname 'echo Linux'
write_stub_to_dir "$pm_bin" rpm 'printf "short.noarch\t1-1\nold.x86_64\t1.0-1\n"'
# check_pm <expected exit status>: compare the lines on stdin with the output.
check_pm() {
	local rc=0
	PATH="${pm_bin}:${LINUX_PM_PATH#*:}" "$SCRIPT" --only linux --check --no-color >"${pm_bin}.out" 2>&1 || rc=$?
	[ "$rc" -eq "$1" ]
	diff - <(grep -v -e '^Checking' -e '^==>' "${pm_bin}.out")
}
# A long value moves the rest of its row to indented lines. dnf 5 has a heading
# for upgrades, and packages that replace others can be the only ones.
write_stub_to_dir "$pm_bin" dnf 'cat <<ROWS
Upgrades
a-package-with-a-very-long-name.x86_64
                         1:1.2.3-1.el7
                                              updates
short.noarch             2-1                  updates

Obsoleting Packages
new.x86_64               2.0-1                updates
    old.x86_64           1.0-1                @System
short.noarch             2-1                  updates
    short-old.noarch     1-1                  @System
ROWS
exit 100'
check_pm 3 <<'EXPECTED'
  linux     3 outdated
              a-package-with-a-very-long-name.x86_64 1:1.2.3-1.el7
              short.noarch 1-1 -> 2-1
              new.x86_64 2.0-1
EXPECTED
write_stub_to_dir "$pm_bin" dnf 'exit 100'
check_pm 1 <<<'  linux     failed (could not parse the dnf output)'
write_stub_to_dir "$pm_bin" dnf ':'
check_pm 0 <<<'  linux     up to date'
rm "${pm_bin}/dnf"

# zypper refreshes only as root. It exits 106 when it skipped a repository.
# shellcheck disable=SC2016
write_stub_to_dir "$pm_bin" zypper '[ -z "${ZYPPER_ROW:-}" ] || echo "v | Main | curl | 8.0-1 | 8.1-1 | x86_64"
[ "$ZYPPER_RC" -eq 0 ] || echo "Some of the repositories have not been refreshed because of an error." >&2
exit "$ZYPPER_RC"'
ZYPPER_RC=0 check_pm 0 <<<'  linux     up to date (as of the last zypper refresh)'
ZYPPER_RC=106 ZYPPER_ROW=1 check_pm 3 <<'EXPECTED'
  linux     1 outdated (as of the last zypper refresh; zypper skipped repositories it could not use)
              curl 8.0-1 -> 8.1-1
EXPECTED
ZYPPER_RC=106 check_pm 0 <<<"  linux     can't tell (as of the last zypper refresh; zypper skipped repositories it could not use)"
ZYPPER_RC=4 check_pm 1 <<<'  linux     failed (Some of the repositories have not been refreshed because of an error.)'

UPDATES_TEST_CASE

run_test "--check fetches repos and counts what a pull would bring" <<'UPDATES_TEST_CASE'
check_repo_root="${tmp_dir}/check-repos"
check_repo_home="${tmp_dir}/home-check-repos"
mkdir -p "$check_repo_root" "${check_repo_home}/GitRepos"
rm -f "${stub_bin}/git"
create_tracked_git_repo "${check_repo_home}/GitRepos/aman-behind-setup" "$check_repo_root" behind
create_tracked_git_repo "${check_repo_home}/GitRepos/aman-dirty-setup" "$check_repo_root" dirty
printf 'local\n' >>"${check_repo_home}/GitRepos/aman-dirty-setup/tracked.txt"
# A run skips a repo with local changes, so its broken remote does not matter.
"$SYSTEM_GIT" -C "${check_repo_home}/GitRepos/aman-dirty-setup" remote set-url origin "${check_repo_root}/gone.git"
mkdir -p "${check_repo_root}/bin"
run_check_repos() { HOME="$check_repo_home" PATH="${check_repo_root}/bin:$(dirname "$SYSTEM_GIT"):${PATH}" "$SCRIPT" --only repos --no-color "$@" 2>&1; }
out="$(run_check_repos --check)"
grep -q '^  repos     up to date (1 of 2 repos cannot be pulled' <<<"$out"
printf 'more\n' >>"${check_repo_root}/behind-seed/tracked.txt"
git_test_commit "${check_repo_root}/behind-seed" "more"
"$SYSTEM_GIT" -C "${check_repo_root}/behind-seed" push -q
head_before="$("$SYSTEM_GIT" -C "${check_repo_home}/GitRepos/aman-behind-setup" rev-parse HEAD)"
rc=0
out="$(run_check_repos --check)" || rc=$?
[ "$rc" -eq 3 ]
grep -Eq '^              aman-behind-setup [0-9a-f]+ -> [0-9a-f]+$' <<<"$out"
[ "$("$SYSTEM_GIT" -C "${check_repo_home}/GitRepos/aman-behind-setup" rev-parse HEAD)" = "$head_before" ]
# A real run records the same change.
out="$(run_check_repos)"
grep -Eq '^  ✓ repos +[0-9]+s  1 changed; 1 warning$' <<<"$out"
grep -q '^Changed (1)$' <<<"$out"
grep -Eq '^  repos: aman-behind-setup [0-9a-f]+ -> [0-9a-f]+$' <<<"$out"

# Diverged history fails a run, so it fails a check. An SSH remote is asked
# without a chance to prompt. Neither stops the other repos from being checked.
create_tracked_git_repo "${check_repo_home}/GitRepos/aman-apart-setup" "$check_repo_root" apart
printf 'local\n' >"${check_repo_home}/GitRepos/aman-apart-setup/local.txt"
git_test_commit "${check_repo_home}/GitRepos/aman-apart-setup" "local"
create_tracked_git_repo "${check_repo_home}/GitRepos/aman-key-setup" "$check_repo_root" key
"$SYSTEM_GIT" -C "${check_repo_home}/GitRepos/aman-key-setup" remote set-url origin git@example.invalid:x.git
# shellcheck disable=SC2016
write_stub_to_dir "${check_repo_root}/bin" ssh 'echo "ssh $*" >>"$CALL_LOG"; echo "Permission denied (publickey)." >&2; exit 255'
for seed in apart behind; do
	printf 'again\n' >>"${check_repo_root}/${seed}-seed/tracked.txt"
	git_test_commit "${check_repo_root}/${seed}-seed" "again"
	"$SYSTEM_GIT" -C "${check_repo_root}/${seed}-seed" push -q
done
: >"$CALL_LOG"
rc=0
out="$(run_check_repos --check)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  repos     failed (aman-apart-setup: local and upstream histories have diverged; reconcile manually; aman-key-setup: Permission denied (publickey).)$' <<<"$out"
grep -Eq '^              aman-behind-setup [0-9a-f]+ -> [0-9a-f]+$' <<<"$out"
grep -q '^ssh -o BatchMode=yes ' "$CALL_LOG"
# When git cannot read a repo at all, both give its reason.
rm -rf "${check_repo_home}/GitRepos/"aman-{apart,key}-setup
printf '%064d' 0 >"${check_repo_home}/GitRepos/aman-behind-setup/.git/index"
unreadable='aman-behind-setup: failed to inspect worktree state: error: bad signature 0x30303030'
out="$(run_check_repos --check)" && exit 1
grep -q "^  repos     failed (${unreadable})$" <<<"$out"
out="$(run_check_repos)" && exit 1
grep -q "^ERROR: git: .*/${unreadable}$" <<<"$out"
# When no repo can be pulled, a run skips the module, and so does a check.
rm -rf "${check_repo_home}/GitRepos/aman-behind-setup"
out="$(run_check_repos --check)"
grep -q '^  repos     skipped (Git repo not eligible)$' <<<"$out"

UPDATES_TEST_CASE

run_test "a run lists the versions it changed" <<'UPDATES_TEST_CASE'
changes_bin="${tmp_dir}/changes-bin"
changes_state="${tmp_dir}/changes-state"
mkdir -p "$changes_bin"
write_stub_to_dir "$changes_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$changes_bin" brew 'case "$*" in
"list --versions --formula") if [ -e "$CHANGES_STATE" ]; then printf "jq 1.8\nkept 1.0\nadded 0.1\n"; else printf "jq 1.7\nkept 1.0\nremoved 3\n"; fi ;;
"upgrade --formula") touch "$CHANGES_STATE"; exit "${CHANGES_RC:-0}" ;;
esac'
run_changes() { rm -f "$changes_state"; env CHANGES_STATE="$changes_state" PATH="${changes_bin}:${BASE_PATH}" "$@"; }
out="$(run_changes "$SCRIPT" --only brew --no-color 2>&1)"
diff - <(sed -n '/^Changed/,/^$/p' <<<"$out") <<'EXPECTED'
Changed (2)
  brew: jq 1.7 -> 1.8
  brew: added (new) -> 0.1

EXPECTED
# A module that fails partway still reports what it changed.
out="$(run_changes CHANGES_RC=1 "$SCRIPT" --only brew --no-color 2>&1)" || :
grep -q '^  brew: jq 1.7 -> 1.8$' <<<"$out"
run_changes "$SCRIPT" --only brew --json --no-color 2>/dev/null >"${tmp_dir}/changes.jsonl"
"$SYSTEM_PYTHON3" - "${tmp_dir}/changes.jsonl" <<'PYTHON'
import json, sys
events = [json.loads(line) for line in open(sys.argv[1])]
upgrades = [(e["module"], e["package"], e["from"], e["to"]) for e in events if e["event"] == "upgrade"]
assert upgrades == [("brew", "jq", "1.7", "1.8"), ("brew", "added", "", "0.1")], upgrades
names = [e["event"] for e in events]
assert names.index("upgrade") < names.index("module_end")
PYTHON
# One of several installed versions of a tool is replaced.
# shellcheck disable=SC2016
write_stub_to_dir "$changes_bin" mise 'case "$*" in
--version) echo "2026.1.1 macos-arm64" ;;
"ls --installed --no-header") if [ -e "$CHANGES_STATE" ]; then echo "node 20.18.1"; else echo "node 20.18.0"; fi; echo "node 22.11.0" ;;
upgrade) touch "$CHANGES_STATE" ;;
esac'
out="$(run_changes "$SCRIPT" --only mise --no-color 2>&1)"
diff - <(sed -n '/^Changed/,/^$/p' <<<"$out") <<'EXPECTED'
Changed (1)
  mise: node 20.18.0 -> 20.18.1

EXPECTED
# rustup also moves itself, and a toolchain named after a version without a patch.
# shellcheck disable=SC2016
write_stub_to_dir "$changes_bin" rustup 'if [ -e "$CHANGES_STATE" ]; then new=1; else new=0; fi
case "$*" in
"toolchain list")
	# A rust-toolchain.toml here names a toolchain, which rustup would install.
	[ "${RUSTUP_AUTO_INSTALL:-1}" = 0 ] || exit 64
	printf "stable-x (active, default)\n1.95-x\n1.94.0-x\n"
	;;
"run stable-x rustc --version") echo "rustc 1.96.$new (aaa 2026-01-01)" ;;
"run 1.95-x rustc --version") echo "rustc 1.95.$new (bbb 2026-01-01)" ;;
"run 1.94.0-x rustc --version") echo "rustc 1.94.0 (ddd 2026-01-01)" ;;
--help) printf "rustup 1.29.%s (ccc 2026-01-01)\n\nThe Rust toolchain installer\n" "$((new + 3))" ;;
update) touch "$CHANGES_STATE" ;;
*) echo "unexpected: $*" >&2; exit 64 ;;
esac'
out="$(run_changes "$SCRIPT" --only rustup --no-color 2>&1)"
diff - <(sed -n '/^Changed/,/^$/p' <<<"$out") <<'EXPECTED'
Changed (3)
  rustup: stable-x 1.96.0 (aaa 2026-01-01) -> 1.96.1 (aaa 2026-01-01)
  rustup: 1.95-x 1.95.0 (bbb 2026-01-01) -> 1.95.1 (bbb 2026-01-01)
  rustup: rustup 1.29.3 -> 1.29.4

EXPECTED
out="$(run_changes "$SCRIPT" --only brew --dry-run --no-color 2>&1)"
if grep -q '^Changed' <<<"$out"; then
	echo "Expected a dry run to change nothing" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "only one run changes things at a time" <<'UPDATES_TEST_CASE'
lock_bin="${tmp_dir}/lock-bin"
lock_cache="${tmp_dir}/lock-cache"
lock_file="${lock_cache}/updates/run.lock"
mkdir -p "$lock_bin"
write_stub_to_dir "$lock_bin" uname 'echo Darwin'
# shellcheck disable=SC2016
write_stub_to_dir "$lock_bin" brew 'echo "brew $*" >>"$CALL_LOG"
[ "$1" = update ] || exit 0
[ -z "${LOCK_NESTED:-}" ] || "$LOCK_NESTED" --only brew --dry-run >/dev/null 2>&1
[ -z "${LOCK_NESTED:-}" ] || LOCK_NESTED= "$LOCK_NESTED" --only brew --no-color >"$LOCK_NESTED_OUT" 2>&1
[ -z "${LOCK_HOLD:-}" ] || { touch "$LOCK_HOLD.ready"; while [ ! -e "$LOCK_HOLD.go" ]; do sleep 0.05; done; }'
run_lock() { env XDG_CACHE_HOME="$lock_cache" PATH="${lock_bin}:${BASE_PATH}" "$@"; }
: >"$CALL_LOG"
run_lock LOCK_HOLD="${tmp_dir}/hold" "$SCRIPT" --only brew --no-color >/dev/null 2>&1 &
holder=$!
until [ -e "${tmp_dir}/hold.ready" ]; do sleep 0.05; done
: >"$CALL_LOG"
rc=0
out="$(run_lock "$SCRIPT" --only brew --json --no-color 2>/dev/null)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '"event":"error".*another updates run is in progress (PID [0-9]*); try again when it finishes' <<<"$out"
[ ! -s "$CALL_LOG" ]
# Modes that change nothing do not wait for a turn.
run_lock "$SCRIPT" --only brew --dry-run --no-color >/dev/null 2>&1
touch "${tmp_dir}/hold.go"
wait "$holder"
[ ! -e "$lock_file" ]

# A lock whose run was killed, or whose PID now belongs to another process, is
# cleared.
for owner in '99999999 Thu Jan  1 00:00:00 1970' "$$ Thu Jan  1 00:00:00 1970" ''; do
	printf '%s\n' "$owner" >"$lock_file"
	run_lock "$SCRIPT" --only brew --no-color >/dev/null 2>&1
	[ ! -e "$lock_file" ]
done

# Of two runs that find the same leftover lock, the slower one must not replace
# the faster one's lock: here another run takes the lock just before "ln" does.
mkdir -p "${tmp_dir}/lock-race-bin"
# shellcheck disable=SC2016
write_stub_to_dir "${tmp_dir}/lock-race-bin" ln 'case "$2" in *.takeover) printf "%s\n" "$LOCK_WINNER" >"${2%.takeover}" ;; esac
exec /bin/ln "$@"'
echo '99999999 gone' >"$lock_file"
: >"$CALL_LOG"
rc=0
out="$(PATH="${tmp_dir}/lock-race-bin:${PATH}" LOCK_WINNER="$$ " XDG_CACHE_HOME="$lock_cache" "$SCRIPT" --only repos --no-color 2>&1)" || rc=$?
[ "$rc" -eq 1 ]
grep -q "another updates run is in progress (PID $$)" <<<"$out"
[ "$(cat "$lock_file")" = "$$ " ]
[ "$(ls "${lock_cache}/updates")" = run.lock ]
rm "$lock_file"

# A script that a run started may run updates itself.
run_lock LOCK_NESTED="$SCRIPT" LOCK_NESTED_OUT="${tmp_dir}/nested.out" "$SCRIPT" --only brew --no-color >/dev/null 2>&1
grep -q '^==> brew END (OK)' "${tmp_dir}/nested.out"
[ ! -e "$lock_file" ]

# A cache directory that cannot be made does not stop a run.
: >"${tmp_dir}/not-a-directory"
env XDG_CACHE_HOME="${tmp_dir}/not-a-directory" PATH="${lock_bin}:${BASE_PATH}" "$SCRIPT" --only brew --no-color >/dev/null 2>&1

UPDATES_TEST_CASE

run_test "--require fails a run whose module is skipped" <<'UPDATES_TEST_CASE'
require_home="${tmp_dir}/home-require"
require_bin="${tmp_dir}/require-bin"
mkdir -p "$require_home" "$require_bin"
write_stub_to_dir "$require_bin" uname 'echo Darwin'
write_stub_to_dir "$require_bin" rustup ':'
# Skip every other module, so the test never reaches a real tool.
require_skip="brew,shell,repos,linux,winget,node,bun,python,uv,gh,claude,codex,opencode,cursor,pi,skills,go,macos"
run_require() { HOME="$require_home" PATH="${require_bin}:${BASE_PATH}" "$SCRIPT" --no-color --no-emoji --skip "$require_skip" "$@" 2>&1; }
run_require --require rustup >/dev/null
rc=0
out="$(run_require --require pipx,rustup --require mise)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^ERROR: pipx: required, but skipped: pipx not found$' <<<"$out"
grep -q '^==> SUMMARY ok=1 .* fail=2 .*failures=pipx,mise$' <<<"$out"
rc=0
out="$(run_require --check --require pipx)" || rc=$?
[ "$rc" -eq 1 ]
grep -q '^  pipx      failed (required, but skipped: pipx not found)$' <<<"$out"
# Contradictions and unknown names are usage errors.
for args in '--require nope' '--require mas' '--require pipx --skip pipx' '--require linux' '--require'; do
	rc=0
	# shellcheck disable=SC2086
	run_require $args >/dev/null || rc=$?
	[ "$rc" -eq 2 ]
done
# In the config, it applies to runs that select the module.
echo 'REQUIRE_MODULES=pipx' >"${require_home}/.updatesrc"
if run_require >/dev/null; then
	echo "Expected REQUIRE_MODULES to fail a run without pipx" >&2
	exit 1
fi
run_require --only rustup >/dev/null

UPDATES_TEST_CASE

run_test "a run where every module is skipped says so" <<'UPDATES_TEST_CASE'
all_skipped_args=(--skip "brew,shell,repos,linux,winget,node,bun,python,uv,mas,pipx,rustup,gh,claude,codex,opencode,cursor,pi,skills,mise,macos" --no-emoji --no-color)
out="$("$SCRIPT" "${all_skipped_args[@]}" 2>&1)"
grep -q '^WARN: no module ran: all 1 selected modules were skipped; if this is a scheduled run, check its PATH$' <<<"$out"
out="$("$SCRIPT" --only brew --dry-run --no-color 2>&1)"
if grep -q 'no module ran' <<<"$out"; then
	echo "Expected no warning when a module ran" >&2
	exit 1
fi

UPDATES_TEST_CASE

# Install the script and a stubbed next release; sets su_dir, su_script, su_env.
# shellcheck disable=SC2034 # used by the test bodies run_test evaluates
setup_self_update_case() {
	su_dir="${tmp_dir}/self-update-$1"
	su_script="$(make_installed_copy "${su_dir}/install")"
	mkdir -p "${su_dir}/bin" "${su_dir}/xdg"
	write_stub_to_dir "${su_dir}/bin" uname 'echo Darwin'
	# shellcheck disable=SC2016
	write_stub_to_dir "${su_dir}/bin" brew 'echo "brew $*" >>"$CALL_LOG"'
	write_self_update_curl_stub "${su_dir}/bin"
	create_self_update_fixture "${su_dir}/fixture" "$SELF_UPDATE_NEXT_TEST_VERSION"
	su_env=(env CI= UPDATES_SELF_UPDATE=1 "XDG_CACHE_HOME=${su_dir}/xdg" "SELF_UPDATE_FIXTURE_DIR=${su_dir}/fixture" "PATH=${su_dir}/bin:${BASE_PATH}")
}

run_test "Unix self-update tests a system-wide copy before replacing it" <<'UPDATES_TEST_CASE'
setup_self_update_case system-wide
# This sudo can write to the locked directory; it logs what it was asked to do.
# shellcheck disable=SC2016
write_stub_to_dir "${su_dir}/bin" sudo '
echo "sudo $*" >>"$CALL_LOG"
[ "$1" != -n ] || shift
chmod u+w "$SU_INSTALL_DIR"
"$@" || rc=$?
chmod u-w "$SU_INSTALL_DIR"
exit "${rc:-0}"'
chmod u-w "${su_dir}/install"
: >"$CALL_LOG"
# Without --self-update it only says so, and does not download anything.
mv "${su_dir}/bin/curl" "${su_dir}/bin/curl-real"
# shellcheck disable=SC2016
write_stub_to_dir "${su_dir}/bin" curl 'echo "curl $*" >>"$CALL_LOG"; exec curl-real "$@"'
out="$(SU_INSTALL_DIR="${su_dir}/install" "${su_env[@]}" "$su_script" --only brew --no-color 2>&1)"
grep -Fq "WARN: updates: ${SELF_UPDATE_NEXT_TEST_VERSION} is available (you have ${SELF_UPDATE_CURRENT_TEST_VERSION}), but replacing ${su_dir}/install/updates needs administrator rights. Add --self-update to install it with sudo, or reinstall to ~/.local/bin" <<<"$out"
[ "$("$su_script" --version)" = "$SELF_UPDATE_CURRENT_TEST_VERSION" ]
[ "$(grep -c '^curl ' "$CALL_LOG")" -eq 1 ]
grep -q '^brew update$' "$CALL_LOG"
if grep -q '^sudo' "$CALL_LOG"; then
	echo "Expected no sudo without --self-update" >&2
	exit 1
fi
mv "${su_dir}/bin/curl-real" "${su_dir}/bin/curl"
: >"$CALL_LOG"
SU_INSTALL_DIR="${su_dir}/install" "${su_env[@]}" "$su_script" --only brew -n --self-update --no-color >/dev/null 2>&1
[ "$("$su_script" --version)" = "$SELF_UPDATE_NEXT_TEST_VERSION" ]
[ "$(grep -c '^sudo -n ' "$CALL_LOG")" -eq 1 ]
grep -q '^brew update$' "$CALL_LOG"

# Put the old version back for another attempt.
restore_old_version() {
	chmod u+w "${su_dir}/install"
	cp "$SCRIPT" "$su_script"
	chmod u-w "${su_dir}/install"
	rm -rf "${su_dir}/xdg/updates"
	: >"$CALL_LOG"
}

# A failed rename leaves the old version and no extra file.
restore_old_version
write_stub_to_dir "${su_dir}/bin" mv 'exit 1'
out="$(SU_INSTALL_DIR="${su_dir}/install" "${su_env[@]}" "$su_script" --only brew --self-update --no-color 2>&1)"
rm "${su_dir}/bin/mv"
# The password prompt is announced first.
grep -Fq "WARN: updates: replacing ${su_dir}/install/updates needs administrator rights, so sudo may ask for your password" <<<"$out"
[ "$("$su_script" --version)" = "$SELF_UPDATE_CURRENT_TEST_VERSION" ]
[ "$(ls "${su_dir}/install")" = updates ]
grep -q '^brew update$' "$CALL_LOG"

# A copy that cannot run must never replace the installed one, or ask for sudo.
restore_old_version
create_self_update_fixture "${su_dir}/fixture" "$SELF_UPDATE_NEXT_TEST_VERSION" broken-script
out="$(SU_INSTALL_DIR="${su_dir}/install" "${su_env[@]}" "$su_script" --only brew --self-update --no-color 2>&1)"
grep -q 'self-update downloaded script does not run' <<<"$out"
[ "$("$su_script" --version)" = "$SELF_UPDATE_CURRENT_TEST_VERSION" ]
[ "$(ls "${su_dir}/install")" = updates ]
if grep -q '^sudo' "$CALL_LOG"; then
	echo "Expected no sudo for a script that does not run" >&2
	exit 1
fi

# Ctrl+C at the sudo prompt stops the run.
restore_old_version
create_self_update_fixture "${su_dir}/fixture" "$SELF_UPDATE_NEXT_TEST_VERSION"
write_stub_to_dir "${su_dir}/bin" sudo 'exit 130'
rc=0
"${su_env[@]}" "$su_script" --only brew --self-update --no-color >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 130 ]
[ ! -s "$CALL_LOG" ]
chmod u+w "${su_dir}/install"

UPDATES_TEST_CASE

run_test "Unix self-update works when started as a bare file name" <<'UPDATES_TEST_CASE'
setup_self_update_case bare-name
# Python must not import this instead of its own json module.
echo 'raise SystemExit(1)' >"${su_dir}/install/json.py"
(cd "${su_dir}/install" && "${su_env[@]}" /bin/bash updates --only brew --no-color >/dev/null 2>&1)
[ "$("$su_script" --version)" = "$SELF_UPDATE_NEXT_TEST_VERSION" ]

UPDATES_TEST_CASE

run_test "a script read from standard input does not self-update the shell" <<'UPDATES_TEST_CASE'
setup_self_update_case stdin
# Stands in for the real bash, which $0 names here and PATH would find.
printf '#!/bin/bash\nexec -a bash /bin/bash "$@"\n' >"${su_dir}/bin/bash"
chmod +x "${su_dir}/bin/bash"
cp "${su_dir}/bin/bash" "${su_dir}/bash-before"
: >"$CALL_LOG"
rc=0
(cd "$su_dir" && "${su_env[@]}" bash -s -- --only brew --no-color <"$su_script" >/dev/null 2>&1) || rc=$?
cmp "${su_dir}/bash-before" "${su_dir}/bin/bash"
[ "$rc" -eq 0 ]
grep -q '^brew update$' "$CALL_LOG"

UPDATES_TEST_CASE

run_test "Unix self-update leaves a git checkout alone when git cannot read it" <<'UPDATES_TEST_CASE'
setup_self_update_case checkout
"$SYSTEM_GIT" init -q "${su_dir}/install"
# As when git is missing, or refuses a checkout that another user owns.
write_stub_to_dir "${su_dir}/bin" git 'exit 128'
# A linked folder, such as a ~/bin that points into a dotfiles checkout.
ln -s "${su_dir}/install" "${su_dir}/link"
"${su_env[@]}" "${su_dir}/link/updates" --only brew --no-color >/dev/null 2>&1
[ "$("$su_script" --version)" = "$SELF_UPDATE_CURRENT_TEST_VERSION" ]
out="$("${su_env[@]}" "${su_dir}/link/updates" --doctor --no-color)"
grep -q '^WARN  self_update_path     git checkout detected' <<<"$out"

UPDATES_TEST_CASE

run_test "an unusable self-update cache neither stops nor clutters a run" <<'UPDATES_TEST_CASE'
setup_self_update_case bad-cache
cache_file="${su_dir}/xdg/updates/self-update-amanthanvi_updates.cache"
mkdir "${su_dir}/xdg/updates"
# Bash would read the first as octal; the second does not fit into a number.
for checked_at in 0999 99999999999999999999; do
	printf 'checked_at=%s\nlatest_tag=v%s\n' "$checked_at" "$SELF_UPDATE_CURRENT_TEST_VERSION" >"$cache_file"
	cp "$SCRIPT" "$su_script"
	out="$("${su_env[@]}" "$su_script" --only brew --log-level error --no-color 2>&1)"
	[ "$("$su_script" --version)" = "$SELF_UPDATE_NEXT_TEST_VERSION" ]
	[ -z "$out" ]
done
rm "$cache_file"
# A cache directory that another user owns, open or closed to others.
for mode in u-w u-rwx; do
	cp "$SCRIPT" "$su_script"
	chmod "$mode" "${su_dir}/xdg/updates"
	out="$("${su_env[@]}" "$su_script" --only brew --log-level error --no-color 2>&1)"
	chmod u+rwx "${su_dir}/xdg/updates"
	[ "$("$su_script" --version)" = "$SELF_UPDATE_NEXT_TEST_VERSION" ]
	[ -z "$out" ]
done

UPDATES_TEST_CASE

run_test "--self-update says when the release check fails" <<'UPDATES_TEST_CASE'
setup_self_update_case offline
write_stub_to_dir "${su_dir}/bin" curl 'exit 22'
out="$("${su_env[@]}" "$su_script" --only brew --self-update --no-color 2>&1)"
grep -q '^WARN: updates: self-update metadata fetch failed; continuing$' <<<"$out"
out="$("${su_env[@]}" "$su_script" --only brew --no-color 2>&1)"
if grep -q 'self-update' <<<"$out"; then
	echo "Expected no message about a check that nobody asked for" >&2
	exit 1
fi

UPDATES_TEST_CASE

run_test "Unix self-update installs nothing whose digest or checksum is wrong" <<'UPDATES_TEST_CASE'
setup_self_update_case checksums
sums="${su_dir}/fixture/SHA256SUMS"
sums_digest="$(sha256_file_test "$sums")"
# The digest in the release belongs to another script.
echo '# changed' >>"${su_dir}/fixture/updates"
out="$("${su_env[@]}" "$su_script" --only brew --no-color 2>&1)"
grep -q 'self-update script digest mismatch; continuing' <<<"$out"
[ "$("$su_script" --version)" = "$SELF_UPDATE_CURRENT_TEST_VERSION" ]
# The digests match, but SHA256SUMS lists another script.
create_self_update_fixture "${su_dir}/fixture" "$SELF_UPDATE_NEXT_TEST_VERSION"
printf '%064d  updates\n' 0 >"$sums"
sed -i.bak "s/${sums_digest}/$(sha256_file_test "$sums")/" "${su_dir}/fixture/release.json"
out="$("${su_env[@]}" "$su_script" --only brew --no-color 2>&1)"
grep -q 'self-update checksum mismatch; continuing' <<<"$out"
[ "$("$su_script" --version)" = "$SELF_UPDATE_CURRENT_TEST_VERSION" ]

UPDATES_TEST_CASE

run_test "a self-updated run keeps and releases its lock" <<'UPDATES_TEST_CASE'
setup_self_update_case lock
# shellcheck disable=SC2016
write_stub_to_dir "${su_dir}/bin" brew 'cat "$XDG_CACHE_HOME/updates/run.lock" >>"$CALL_LOG"'
: >"$CALL_LOG"
"${su_env[@]}" "$su_script" --only brew --log-file "${su_dir}/log" --no-color >/dev/null 2>&1
[ "$("$su_script" --version)" = "$SELF_UPDATE_NEXT_TEST_VERSION" ]
[ -s "$CALL_LOG" ]
[ ! -e "${su_dir}/xdg/updates/run.lock" ]
# The restarted run does not log its output a second time.
[ "$(grep -c '^==> brew START' "${su_dir}/log")" -eq 1 ]

UPDATES_TEST_CASE

run_test "Unix self-update does not downgrade a copy another run updated" <<'UPDATES_TEST_CASE'
setup_self_update_case concurrent
newer="${SELF_UPDATE_NEXT_TEST_VERSION%.*}.99"
sed "s/^UPDATES_VERSION=.*/UPDATES_VERSION=\"${newer}\"/" "$SCRIPT" >"${su_dir}/newer"
chmod +x "${su_dir}/newer"
# Another run finishes its own update while this one is downloading.
mv "${su_dir}/bin/curl" "${su_dir}/bin/curl-real"
# shellcheck disable=SC2016
write_stub_to_dir "${su_dir}/bin" curl 'curl-real "$@"; case "$*" in *SHA256SUMS)
cp "$SU_NEWER" "$SU_SCRIPT.tmp"; mv "$SU_SCRIPT.tmp" "$SU_SCRIPT"; chmod u-w "${SU_SCRIPT%/*}" ;; esac'
# The directory is locked by then, but nothing needs installing any more.
write_stub_to_dir "${su_dir}/bin" sudo 'echo "sudo $*" >>"$CALL_LOG"; exit 1'
: >"$CALL_LOG"
out="$(SU_NEWER="${su_dir}/newer" SU_SCRIPT="$su_script" "${su_env[@]}" "$su_script" --only brew --no-color 2>&1)"
[ "$("$su_script" --version)" = "$newer" ]
grep -q "another run already updated to ${newer}; restarting" <<<"$out"
[ "$(ls "${su_dir}/install")" = updates ]
grep -q '^brew update$' "$CALL_LOG"
if grep -q '^sudo' "$CALL_LOG"; then
	echo "Expected no sudo when another run already updated" >&2
	exit 1
fi
chmod u+w "${su_dir}/install"

UPDATES_TEST_CASE

if [ -n "$TEST_FILTER" ] && [ "$TEST_MATCHED" -eq 0 ]; then
	echo "No selectable test matched: $TEST_FILTER" >&2
	exit 2
fi
if [ -n "$TEST_FILTER" ]; then
	echo "Selected tests passed."
else
	echo "All tests passed."
fi
