#!/usr/bin/env bash

# Print "true" when a commit on main has exactly the files that already passed
# CI in the pull request it came from, and "false" otherwise.
# Usage: scripts/ci-tested-in-pr.sh <owner/repo> <commit>

set -euo pipefail

repo="$1"
commit="$2"

no() {
	echo "$1" >&2
	echo false
	exit 0
}

api() {
	gh api "repos/${repo}/$1" --jq "$2"
}

files="$(api "commits/${commit}" .commit.tree.sha)"
parent="$(api "commits/${commit}" '.parents[0].sha')"

# Only a branch of this repository counts, not a fork.
pull="$(api "commits/${commit}/pulls" \
	"map(select(.merge_commit_sha == \"${commit}\" and .head.repo.full_name == \"${repo}\")) | .[0] // empty | \"\(.number) \(.head.sha)\"")"
[ -n "$pull" ] || no "not merged from a pull request"
number="${pull% *}"
head="${pull#* }"

head_files="$(api "commits/${head}" .commit.tree.sha)"
[ "$head_files" = "$files" ] || no "the files differ from pull request commit ${head}"

# CI tests a pull request merged into its base. That merge had the files of the
# pull request's last commit only if the branch already contained everything on
# main, and the run started after the last change of base.
behind="$(api "compare/${parent}...${head}" .behind_by)"
[ "$behind" = 0 ] || no "pull request commit ${head} was behind main"
base_changes="$(gh api --paginate "repos/${repo}/issues/${number}/events" \
	--jq '.[] | select(.event | test("base")) | .created_at')"
since="$(sort <<<"$base_changes" | tail -n 1)"
passed="$(api "actions/workflows/ci.yml/runs?head_sha=${head}&event=pull_request&status=success" \
	"[.workflow_runs[] | select(.created_at > \"${since}\")] | length")"
[ "$passed" -gt 0 ] || no "no successful CI run for pull request commit ${head} on its final base"

echo "same files as pull request commit ${head}, which passed CI" >&2
echo true
