#!/usr/bin/env bash
# shellcheck disable=SC2154 # Values are assigned by sourced GitHub output files.
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT

configure_git() {
  git -C "$1" config user.name Test
  git -C "$1" config user.email test@example.com
}

upstream=$test_root/upstream
origin=$test_root/origin.git
work=$test_root/work
mkdir -p "$upstream"
git -C "$upstream" init -b main >/dev/null
configure_git "$upstream"
mkdir -p "$upstream/.github/workflows"
printf 'v1\n' >"$upstream/app.txt"
printf 'old workflow\n' >"$upstream/.github/workflows/ci.yml"
git -C "$upstream" add .
git -C "$upstream" commit -m initial >/dev/null
git init --bare --initial-branch=main "$origin" >/dev/null
git -C "$upstream" remote add origin "$origin"
git -C "$upstream" push origin main >/dev/null

git clone "$origin" "$work" >/dev/null
configure_git "$work"
git -C "$work" switch -c napp >/dev/null
rm "$work/.github/workflows/ci.yml"
printf 'wrapper\n' >"$work/.github/workflows/sync_rebase_publish.yml"
printf 'feature\n' >"$work/napp.txt"
git -C "$work" add .
git -C "$work" commit -m nappify >/dev/null
old_sha=$(git -C "$work" rev-parse HEAD)
git -C "$work" push origin napp >/dev/null

printf 'v2\n' >>"$upstream/app.txt"
printf 'new workflow\n' >"$upstream/.github/workflows/ci.yml"
git -C "$upstream" add .
git -C "$upstream" commit -m 'upstream workflow change' >/dev/null
upstream_sha=$(git -C "$upstream" rev-parse HEAD)

output=$test_root/output
SOURCE_DIR=$work UPSTREAM_URL=$upstream UPSTREAM_BRANCH=main REPOSITORY_NAME=test \
EVENT_NAME=schedule RUNNER_TEMP=$test_root GITHUB_OUTPUT=$output \
  "$project_root/scripts/prepare.sh"
# shellcheck disable=SC1090
source "$output"
[[ $(git -C "$work" show -s --format='%(trailers:key=Napp-Upstream-SHA,valueonly)' "$candidate_sha") == "$upstream_sha" ]]
SOURCE_DIR=$work BUNDLE_PATH=$bundle METADATA_PATH=$metadata RUNNER_TEMP=$test_root \
FORCE_FILTERED_IMPORT=true "$project_root/scripts/push.sh"

tip=$(git --git-dir="$origin" rev-parse napp)
[[ "$tip" != "$candidate_sha" ]]
[[ $(git --git-dir="$origin" show "$tip:app.txt") == $'v1\nv2' ]]
[[ $(git --git-dir="$origin" show "$tip:napp.txt") == feature ]]
[[ $(git --git-dir="$origin" ls-tree -r --name-only "$tip" .github/workflows) == .github/workflows/sync_rebase_publish.yml ]]
[[ $(git --git-dir="$origin" show -s --format='%(trailers:key=Napp-Upstream-SHA,valueonly)' "$tip") == "$upstream_sha" ]]
[[ $(git --git-dir="$origin" show -s --format='%(trailers:key=Napp-Mode,valueonly)' "$tip") == filtered-import ]]
filtered_upstream_sha=$upstream_sha
filtered_base=$(git --git-dir="$origin" rev-parse "$tip^")
[[ $(git --git-dir="$origin" show -s --format=%an "$filtered_base") == Test ]]
[[ $(git --git-dir="$origin" show -s --format=%s "$filtered_base") == 'upstream workflow change' ]]
[[ $(git --git-dir="$origin" rev-parse "$filtered_base^") == "$old_sha" ]]

# The following run accepts the sanitized base and advances normally.
printf 'v3\n' >>"$upstream/app.txt"
git -C "$upstream" add app.txt
git -C "$upstream" commit -m next >/dev/null
next_output=$test_root/next-output
git -C "$work" fetch origin napp:refs/remotes/origin/napp >/dev/null
[[ $(git -C "$work" rev-parse refs/remotes/origin/napp) == "$tip" ]]
[[ $(git -C "$work" show -s --format='%(trailers:key=Napp-Upstream-SHA,valueonly)' refs/remotes/origin/napp) == "$upstream_sha" ]]
SOURCE_DIR=$work UPSTREAM_URL=$upstream UPSTREAM_BRANCH=main REPOSITORY_NAME=test \
EVENT_NAME=schedule RUNNER_TEMP=$test_root GITHUB_OUTPUT=$next_output \
  "$project_root/scripts/prepare.sh"
# shellcheck disable=SC1090
source "$next_output"
[[ "$skip" == false ]]
[[ $(git -C "$work" show "$candidate_sha:app.txt") == $'v1\nv2\nv3' ]]
# shellcheck disable=SC1090
source "$metadata"
[[ "$BASE_UPSTREAM_SHA" == "$filtered_upstream_sha" ]]

printf 'filtered push test passed\n'
