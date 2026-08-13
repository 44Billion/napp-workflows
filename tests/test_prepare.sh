#!/usr/bin/env bash
# shellcheck disable=SC2154 # Values are assigned by sourced GitHub output files.
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

git_config() {
  git -C "$1" config user.name Test
  git -C "$1" config user.email test@example.com
}

upstream=$test_root/upstream
origin=$test_root/origin.git
work=$test_root/work
mkdir -p "$upstream"
git -C "$upstream" init -b main >/dev/null
git_config "$upstream"
mkdir -p "$upstream/src" "$upstream/.github/workflows"
printf 'one\n' >"$upstream/src/app.txt"
printf 'upstream\n' >"$upstream/.github/workflows/ci.yml"
git -C "$upstream" add .
git -C "$upstream" commit -m initial >/dev/null
git init --bare --initial-branch=main "$origin" >/dev/null
git -C "$upstream" remote add origin "$origin"
git -C "$upstream" push origin main >/dev/null

git clone "$origin" "$work" >/dev/null
git_config "$work"
git -C "$work" switch -c napp >/dev/null
mkdir -p "$work/.github/workflows"
printf 'wrapper\n' >"$work/.github/workflows/sync_rebase_publish.yml"
rm "$work/.github/workflows/ci.yml"
printf 'napp\n' >"$work/src/napp.txt"
git -C "$work" add .
git -C "$work" commit -m nappify >/dev/null
git -C "$work" push origin napp >/dev/null

printf 'two\n' >>"$upstream/src/app.txt"
printf 'changed upstream workflow\n' >"$upstream/.github/workflows/ci.yml"
git -C "$upstream" add .
git -C "$upstream" commit -m upstream-change >/dev/null

output=$test_root/output
SOURCE_DIR=$work \
UPSTREAM_URL=$upstream \
UPSTREAM_BRANCH=main \
REPOSITORY_NAME=test \
EVENT_NAME=schedule \
RUNNER_TEMP=$test_root \
GITHUB_OUTPUT=$output \
"$project_root/scripts/prepare.sh"

# shellcheck disable=SC1090
source "$output"
[[ "$skip" == false ]]
[[ $(git -C "$work" rev-parse "$candidate_sha^") == "$upstream_sha" ]]
[[ $(git -C "$work" show "$candidate_sha:src/app.txt") == $'one\ntwo' ]]
[[ $(git -C "$work" show "$candidate_sha:src/napp.txt") == napp ]]
[[ $(git -C "$work" ls-tree -r --name-only "$candidate_sha" .github/workflows) == .github/workflows/sync_rebase_publish.yml ]]

BUNDLE_PATH=$bundle \
METADATA_PATH=$metadata \
SOURCE_DIR=$work \
RUNNER_TEMP=$test_root \
"$project_root/scripts/push.sh"
[[ $(git --git-dir="$origin" rev-parse napp) == "$candidate_sha" ]]

# An unchanged scheduled run skips based on the recorded upstream SHA.
unchanged_output=$test_root/unchanged-output
SOURCE_DIR=$work \
UPSTREAM_URL=$upstream \
UPSTREAM_BRANCH=main \
REPOSITORY_NAME=test \
EVENT_NAME=schedule \
RUNNER_TEMP=$test_root \
GITHUB_OUTPUT=$unchanged_output \
"$project_root/scripts/prepare.sh"
# shellcheck disable=SC1090
source "$unchanged_output"
[[ "$skip" == true ]]

# A competing update is rejected by the lease check.
git -C "$work" switch -C napp origin/napp >/dev/null
printf 'concurrent\n' >"$work/concurrent.txt"
git -C "$work" add concurrent.txt
git -C "$work" commit -m concurrent >/dev/null
git -C "$work" push origin napp >/dev/null
if BUNDLE_PATH=$bundle METADATA_PATH=$metadata SOURCE_DIR=$work RUNNER_TEMP=$test_root \
  "$project_root/scripts/push.sh" >/dev/null 2>&1; then
  echo 'expected stale lease validation to fail' >&2
  exit 1
fi

# Conflicting source edits produce structured failure details and no push.
conflict_upstream=$test_root/conflict-upstream
conflict_origin=$test_root/conflict-origin.git
conflict_work=$test_root/conflict-work
mkdir -p "$conflict_upstream"
git -C "$conflict_upstream" init -b main >/dev/null
git_config "$conflict_upstream"
mkdir -p "$conflict_upstream/.github/workflows"
printf 'base\n' >"$conflict_upstream/app.txt"
printf 'ci\n' >"$conflict_upstream/.github/workflows/ci.yml"
git -C "$conflict_upstream" add .
git -C "$conflict_upstream" commit -m initial >/dev/null
git init --bare --initial-branch=main "$conflict_origin" >/dev/null
git -C "$conflict_upstream" remote add origin "$conflict_origin"
git -C "$conflict_upstream" push origin main >/dev/null
git clone "$conflict_origin" "$conflict_work" >/dev/null
git_config "$conflict_work"
git -C "$conflict_work" switch -c napp >/dev/null
printf 'napp\n' >"$conflict_work/app.txt"
rm "$conflict_work/.github/workflows/ci.yml"
printf 'wrapper\n' >"$conflict_work/.github/workflows/sync_rebase_publish.yml"
git -C "$conflict_work" add .
git -C "$conflict_work" commit -m nappify >/dev/null
git -C "$conflict_work" push origin napp >/dev/null
printf 'upstream\n' >"$conflict_upstream/app.txt"
git -C "$conflict_upstream" add app.txt
git -C "$conflict_upstream" commit -m conflict >/dev/null
conflict_output=$test_root/conflict-output
if SOURCE_DIR=$conflict_work UPSTREAM_URL=$conflict_upstream UPSTREAM_BRANCH=main \
  REPOSITORY_NAME=test EVENT_NAME=schedule RUNNER_TEMP=$test_root \
  GITHUB_OUTPUT=$conflict_output "$project_root/scripts/prepare.sh" >/dev/null 2>&1; then
  echo 'expected replay conflict' >&2
  exit 1
fi
grep -q 'Replay conflict' "$conflict_output"
# shellcheck disable=SC2016 # Literal Markdown code span.
conflict_pattern='`app.txt`'
grep -Fq "$conflict_pattern" "$conflict_output"

printf 'prepare test passed\n'
