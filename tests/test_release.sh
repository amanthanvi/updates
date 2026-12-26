#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016
set -euo pipefail

# Release fixtures must not inherit signing, hooks, aliases, or other host Git
# policy. Each fixture supplies its own repository-local author identity below.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# These checks take well under a second and build on each other, so
# tests/run_cases.py treats them as one case.
SUITE_NAME="release guards"
DONE_FILE=""
case "${1:-}" in
--list)
	printf '%s\n' "$SUITE_NAME"
	exit 0
	;;
--case) DONE_FILE="$3" ;;
esac
PASS=0
FAIL=0
pass() {
	PASS=$((PASS + 1))
	printf 'ok - %s\n' "$1"
}
fail() {
	FAIL=$((FAIL + 1))
	printf 'not ok - %s\n' "$1" >&2
}
expect_failure() {
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		fail "$name"
	else
		pass "$name"
	fi
}
expect_success() {
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		pass "$name"
	else
		fail "$name"
	fi
}

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/updates-release-tests.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT
fixture="$TMP_ROOT/invariants"
mkdir -p "$fixture"
cp "$ROOT/scripts/release-lib.sh" "$fixture/release-lib.sh"
printf 'UPDATES_VERSION="9.8.7"\n' >"$fixture/updates"
printf '$script:UpdatesVersion = '\''9.8.7'\''\n' >"$fixture/updates-main.ps1"
printf '# Changelog\n\n## [9.8.7]\n' >"$fixture/CHANGELOG.md"
printf '    [string]$Version = '\''9.8.7'\'',\n' >"$fixture/install-windows.ps1"
printf '$version = '\''9.8.7'\''\n' >"$fixture/README.md"
printf '# Specification (v9.8.7)\n' >"$fixture/SPEC.md"

validate_fixture() {
	(
		cd "$fixture"
		# shellcheck source=/dev/null
		source ./release-lib.sh
		release_validate_invariants "$@"
	)
}

expect_success "shared validator accepts aligned inputs" validate_fixture 9.8.7 v9.8.7
expect_failure "shared validator rejects malformed version" validate_fixture 9.8 v9.8
expect_failure "shared validator rejects mismatched tag" validate_fixture 9.8.7 v9.8.6
printf 'UPDATES_VERSION="9.8.6"\n' >"$fixture/updates"
expect_failure "shared validator rejects Unix mismatch" validate_fixture 9.8.7 v9.8.7
printf 'UPDATES_VERSION="9.8.7"\n' >"$fixture/updates"
printf '$script:UpdatesVersion = '\''9.8.6'\''\n' >"$fixture/updates-main.ps1"
expect_failure "shared validator rejects Windows mismatch" validate_fixture 9.8.7 v9.8.7
printf '$script:UpdatesVersion = '\''9.8.7'\''\n' >"$fixture/updates-main.ps1"
printf '# Changelog\n' >"$fixture/CHANGELOG.md"
expect_failure "shared validator rejects missing changelog entry" validate_fixture 9.8.7 v9.8.7
printf '# Changelog\n\n## [9.8.7]\n' >"$fixture/CHANGELOG.md"
printf 'UPDATES_VERSION="9.8.7"\nUPDATES_VERSION="9.8.6"\n' >"$fixture/updates"
expect_failure "shared validator rejects duplicate Unix version assignments" validate_fixture 9.8.7 v9.8.7
printf 'UPDATES_VERSION="9.8.7"\n' >"$fixture/updates"
printf '$script:UpdatesVersion = '\''9.8.7'\''\n$script:UpdatesVersion = Get-Version\n' >"$fixture/updates-main.ps1"
expect_failure "shared validator rejects Windows version reassignment" validate_fixture 9.8.7 v9.8.7
printf '$script:UpdatesVersion = '\''9.8.7'\''\n' >"$fixture/updates-main.ps1"
for file in install-windows.ps1 README.md SPEC.md; do
	cp "$fixture/$file" "$TMP_ROOT/current"
	sed 's/9\.8\.7/9.8.6/' "$TMP_ROOT/current" >"$fixture/$file"
	expect_failure "shared validator rejects an old version in $file" validate_fixture 9.8.7 v9.8.7
	cp "$TMP_ROOT/current" "$fixture/$file"
done

validate_output() {
	(
		# shellcheck source=/dev/null
		source "$ROOT/scripts/release-lib.sh"
		release_validate_output_dir "$1" "$2"
	)
}
expect_failure "output guard rejects repository root" validate_output . "$ROOT"
expect_failure "output guard rejects parent traversal" validate_output ../dist "$ROOT/../dist"
expect_failure "output guard rejects filesystem root" validate_output / /
out="$TMP_ROOT/out"
expect_success "output guard accepts a new folder" validate_output "$out" "$out"
mkdir "$out"
: >"$out/updates"
: >"$out/SHA256SUMS"
expect_success "output guard accepts an earlier build" validate_output "$out" "$out"
: >"$out/.notes"
expect_failure "output guard rejects a folder with other files" validate_output "$out" "$out"
mkdir -p "$TMP_ROOT/parent/updates"
expect_failure "output guard rejects the parent of a clone" validate_output "$TMP_ROOT/parent" "$TMP_ROOT/parent"
expect_failure "output guard rejects a file" validate_output updates "$ROOT/updates"

make_release_repo() {
	local repo="$1" script=""
	mkdir -p "$repo/scripts" "$repo/tests"
	cp "$ROOT/scripts/release.sh" "$repo/scripts/release.sh"
	cp "$ROOT/scripts/release-lib.sh" "$repo/scripts/release-lib.sh"
	printf 'UPDATES_VERSION="9.8.7"\n' >"$repo/updates"
	printf '$script:UpdatesVersion = '\''9.8.7'\''\n' >"$repo/updates-main.ps1"
	printf '# Changelog\n\n## [9.8.7]\n' >"$repo/CHANGELOG.md"
	cp "$fixture/install-windows.ps1" "$fixture/README.md" "$fixture/SPEC.md" "$repo/"
	for script in lint test release-build release-verify-dist; do
		printf '#!/usr/bin/env bash\nexit 0\n' >"$repo/scripts/$script.sh"
		chmod +x "$repo/scripts/$script.sh"
	done
	printf '#!/usr/bin/env bash\nexit 0\n' >"$repo/tests/test_release.sh"
	chmod +x "$repo/tests/test_release.sh"
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$repo" init -q
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$repo" config user.name test
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$repo" config user.email test@example.com
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$repo" add .
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$repo" commit -qm initial
}

repo="$TMP_ROOT/release-repo"
make_release_repo "$repo"
expect_success "release orchestration creates a tag" bash "$repo/scripts/release.sh" 9.8.7
if [ "$(git -C "$repo" cat-file -t v9.8.7 2>/dev/null)" = tag ]; then
	pass "release tag is annotated"
else
	fail "release tag is annotated"
fi
expect_failure "release orchestration rejects existing tag" bash "$repo/scripts/release.sh" 9.8.7

dirty_repo="$TMP_ROOT/dirty-repo"
make_release_repo "$dirty_repo"
printf 'dirty\n' >>"$dirty_repo/CHANGELOG.md"
expect_failure "release orchestration rejects dirty tree" bash "$dirty_repo/scripts/release.sh" 9.8.7

verify_repo="$TMP_ROOT/verify-repo"
make_release_repo "$verify_repo"
printf '#!/usr/bin/env bash\nexit 1\n' >"$verify_repo/scripts/release-verify-dist.sh"
chmod +x "$verify_repo/scripts/release-verify-dist.sh"
git -C "$verify_repo" add scripts/release-verify-dist.sh
git -C "$verify_repo" commit -qm verifier
expect_failure "release orchestration stops on verification failure" bash "$verify_repo/scripts/release.sh" 9.8.7
if git -C "$verify_repo" rev-parse -q --verify refs/tags/v9.8.7 >/dev/null; then
	fail "verification failure leaves no tag"
else
	pass "verification failure leaves no tag"
fi

build_repo="$TMP_ROOT/build-repo"
make_release_repo "$build_repo"
cp "$ROOT/scripts/release-build.sh" "$build_repo/scripts/release-build.sh"
: >"$build_repo/updates.cmd"
: >"$build_repo/updates.ps1"
build_stubs="$TMP_ROOT/build-stubs"
mkdir "$build_stubs"
printf '#!/bin/sh\n: >"$3"\n' >"$build_stubs/zip"
chmod +x "$build_stubs/zip"
build_release() {
	PATH="$build_stubs:$PATH" bash "$build_repo/scripts/release-build.sh" 9.8.7
}
expect_success "release build succeeds" build_release
printf '#!/bin/sh\nexit 1\n' >"$build_stubs/sha256sum"
chmod +x "$build_stubs/sha256sum"
expect_failure "release build stops when a checksum fails" build_release

lint_stubs="$TMP_ROOT/lint-stubs"
mkdir "$lint_stubs"
for tool in pwsh shellcheck shfmt; do
	printf '#!/bin/sh\nexit 0\n' >"$lint_stubs/$tool"
done
printf '#!/bin/sh\nexit 1\n' >"$lint_stubs/powershell.exe"
printf '#!/bin/sh\necho Linux\n' >"$lint_stubs/uname"
chmod +x "$lint_stubs"/*
expect_success "lint runs in WSL when powershell.exe fails" \
	env WSL_INTEROP=1 PATH="$lint_stubs:$PATH" bash "$ROOT/scripts/lint.sh"

if command -v make >/dev/null 2>&1; then
	expect_success "make install creates the bin folder" make -C "$ROOT" install BINDIR="$TMP_ROOT/prefix/bin"
fi

printf 'release tests: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
[ -z "$DONE_FILE" ] || printf '%s' "$SUITE_NAME" >"$DONE_FILE"
