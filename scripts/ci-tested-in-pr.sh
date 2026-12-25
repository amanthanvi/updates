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

read -r tree parent <<<"$(gh api "repos/${repo}/commits/${commit}" --jq '.commit.tree.sha + " " + .parents[0].sha')"

# Only a branch of this repository counts, not a fork.
head="$(gh api "repos/${repo}/commits/${commit}/pulls" \
	--jq "map(select(.merge_commit_sha == \"${commit}\" and .head.repo.full_name == \"${repo}\")) | .[0].head.sha // \"\"")"
[ -n "$head" ] || no "not merged from a pull request"

[ "$(gh api "repos/${repo}/commits/${head}" --jq .commit.tree.sha)" = "$tree" ] ||
	no "the files differ from pull request commit ${head}"

# A pull request is tested merged into main. That merge had the files of its own
# last commit only if the branch already contained everything on main.
[ "$(gh api "repos/${repo}/compare/${parent}...${head}" --jq .behind_by)" = 0 ] ||
	no "pull request commit ${head} was behind main"

[ "$(gh api "repos/${repo}/actions/workflows/ci.yml/runs?head_sha=${head}&event=pull_request&status=success" --jq .total_count)" -gt 0 ] ||
	no "no successful CI run for pull request commit ${head}"

echo "same files as pull request commit ${head}, which passed CI" >&2
echo true
