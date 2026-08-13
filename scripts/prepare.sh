#!/usr/bin/env bash
set -euo pipefail

source_dir=${SOURCE_DIR:?SOURCE_DIR is required}
event_name=${EVENT_NAME:-workflow_dispatch}
force_publish=${FORCE_PUBLISH:-false}
input_upstream_branch=${INPUT_UPSTREAM_BRANCH:-}
repository_name=${REPOSITORY_NAME:-${GITHUB_REPOSITORY##*/}}
runner_temp=${RUNNER_TEMP:-/tmp}
output_file=${GITHUB_OUTPUT:-$runner_temp/prepare-output}

case "$source_dir" in
  /|""|.) echo "::error::Unsafe SOURCE_DIR: $source_dir"; exit 1 ;;
esac

cd "$source_dir"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
git fetch --no-tags origin napp:refs/remotes/origin/napp

upstream_url=${UPSTREAM_URL:-}
upstream_branch=${input_upstream_branch:-${UPSTREAM_BRANCH:-}}

if [[ -z "$upstream_url" ]]; then
  case "$repository_name" in
    bitmap) upstream_url=https://gitlab.com/chad.curtis/bitmap.git ;;
    ditto) upstream_url=https://gitlab.com/soapbox-pub/ditto.git ;;
    flotilla) upstream_url=https://gitea.coracle.social/coracle/flotilla.git ;;
    treasures) upstream_url=https://gitlab.com/chad.curtis/treasures.git ;;
    *)
      repo_info=$(gh api "repos/$GITHUB_REPOSITORY" \
        --jq '{url: .parent.clone_url, branch: .parent.default_branch}' 2>/dev/null || printf '{}')
      upstream_url=$(jq -r '.url // empty' <<<"$repo_info")
      if [[ -z "$upstream_branch" ]]; then
        upstream_branch=$(jq -r '.branch // empty' <<<"$repo_info")
      fi
      ;;
  esac
fi

if [[ -z "$upstream_branch" ]]; then
  case "$repository_name" in
    blobbi) upstream_branch=production ;;
    coracle|fevela|flotilla|jumble|yakbak) upstream_branch=master ;;
    *) upstream_branch=main ;;
  esac
fi

if [[ -z "$upstream_url" ]]; then
  echo "::error::Unable to determine upstream URL. Set the UPSTREAM_URL repository variable."
  exit 1
fi

git remote remove upstream 2>/dev/null || true
git remote add upstream "$upstream_url"
git fetch --no-tags upstream "+refs/heads/$upstream_branch:refs/remotes/upstream/$upstream_branch"

old_sha=$(git rev-parse refs/remotes/origin/napp)
upstream_sha=$(git rev-parse "refs/remotes/upstream/$upstream_branch")
actual_parent=$(git rev-parse "$old_sha^")
recorded_upstream=$(
  git show -s --format='%(trailers:key=Napp-Upstream-SHA,valueonly)' "$old_sha" \
    | sed '/^[[:space:]]*$/d' \
    | tail -1
)

if [[ -n "$recorded_upstream" ]]; then
  if ! git cat-file -e "$recorded_upstream^{commit}" 2>/dev/null; then
    echo "::error::The recorded upstream commit is unavailable: $recorded_upstream"
    exit 1
  fi
  if [[ $(git merge-base "$recorded_upstream" "$upstream_sha" || true) != "$recorded_upstream" ]]; then
    echo "::error::The upstream branch was rewritten behind the recorded napp base."
    exit 1
  fi
  if ! git diff --quiet "$recorded_upstream" "$actual_parent" -- . \
    ':(exclude).github/workflows/**' \
    ':(exclude)workflows/**'; then
    echo "::error::The parent of nappify does not match its recorded sanitized upstream base."
    exit 1
  fi
  old_parent=$recorded_upstream
else
  merge_base=$(git merge-base "$old_sha" "$upstream_sha" || true)
  if [[ -z "$merge_base" ]]; then
    echo "::error::The napp and upstream histories do not share a merge base."
    exit 1
  fi
  custom_count=$(git rev-list --count "$merge_base..$old_sha")
  if [[ "$custom_count" != 1 || "$actual_parent" != "$merge_base" ]]; then
    echo "::error::Expected exactly one napp commit directly on its upstream base."
    exit 1
  fi
  old_parent=$actual_parent
fi

wrapper=.github/workflows/sync_rebase_publish.yml
wrapper_copy=$runner_temp/sync_rebase_publish.yml
if ! git show "$old_sha:$wrapper" >"$wrapper_copy"; then
  echo "::error::The napp branch does not contain the canonical workflow wrapper."
  exit 1
fi

if [[ "$event_name" == schedule && "$force_publish" != true && "$old_parent" == "$upstream_sha" ]]; then
  {
    echo "skip=true"
    echo "old_sha=$old_sha"
    echo "upstream_sha=$upstream_sha"
    echo "upstream_branch=$upstream_branch"
    echo "upstream_url=$upstream_url"
  } >>"$output_file"
  exit 0
fi

patch_file=$runner_temp/nappify.patch
git diff --binary "$old_parent" "$old_sha" -- . \
  ':(exclude).github/workflows/**' \
  ':(exclude)workflows/**' >"$patch_file"

git checkout --detach "$upstream_sha"
if [[ -s "$patch_file" ]] && ! git apply --3way --index "$patch_file"; then
  conflicts=$runner_temp/rebase-conflicts.txt
  git diff --name-only --diff-filter=U >"$conflicts"
  echo "::error::Unable to replay nappify changes on $upstream_branch."
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
      echo "### Napp replay conflicts"
      echo
      sed 's/^/- `/' "$conflicts" | sed 's/$/`/'
    } >>"$GITHUB_STEP_SUMMARY"
  fi
  {
    echo "failure_details<<NAPP_FAILURE_EOF"
    echo "Replay conflict between nappify $old_sha and upstream $upstream_sha."
    echo
    echo "Conflicting files:"
    sed 's/^/- `/' "$conflicts" | sed 's/$/`/'
    echo "NAPP_FAILURE_EOF"
  } >>"$output_file"
  exit 2
fi

if [[ -d .github/workflows ]]; then
  find .github/workflows -mindepth 1 -delete
fi
mkdir -p .github/workflows
cp "$wrapper_copy" "$wrapper"

# Remove the historical misplaced workflow directory.
if [[ -d workflows ]]; then
  find workflows -depth -delete
fi

git add -A
commit_message=$runner_temp/nappify-message.txt
printf 'nappify\n\nNapp-Upstream-SHA: %s\n' "$upstream_sha" >"$commit_message"
git commit --no-gpg-sign --file="$commit_message"
candidate_sha=$(git rev-parse HEAD)
git update-ref refs/napp-candidate "$candidate_sha"

bundle=$runner_temp/napp-candidate.bundle
git bundle create "$bundle" refs/napp-candidate
metadata=$runner_temp/napp-candidate.env
cat >"$metadata" <<EOF
OLD_SHA=$old_sha
CANDIDATE_SHA=$candidate_sha
UPSTREAM_SHA=$upstream_sha
BASE_UPSTREAM_SHA=$old_parent
UPSTREAM_BRANCH=$upstream_branch
UPSTREAM_URL=$upstream_url
EOF

{
  echo "skip=false"
  echo "old_sha=$old_sha"
  echo "candidate_sha=$candidate_sha"
  echo "upstream_sha=$upstream_sha"
  echo "upstream_branch=$upstream_branch"
  echo "upstream_url=$upstream_url"
  echo "bundle=$bundle"
  echo "metadata=$metadata"
} >>"$output_file"
