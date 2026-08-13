#!/usr/bin/env bash
set -euo pipefail

source_dir=${SOURCE_DIR:?SOURCE_DIR is required}
bundle=${BUNDLE_PATH:?BUNDLE_PATH is required}
metadata=${METADATA_PATH:?METADATA_PATH is required}

case "$source_dir" in
  /|""|.) echo "::error::Unsafe SOURCE_DIR: $source_dir"; exit 1 ;;
esac

# shellcheck disable=SC1090
source "$metadata"
cd "$source_dir"
git fetch --no-tags origin napp:refs/remotes/origin/napp
current_sha=$(git rev-parse refs/remotes/origin/napp)
if [[ "$current_sha" != "$OLD_SHA" ]]; then
  echo "::error::origin/napp moved from $OLD_SHA to $current_sha while the workflow was running."
  exit 1
fi

git fetch "$bundle" refs/napp-candidate:refs/napp-candidate
candidate_sha=$(git rev-parse refs/napp-candidate)
# shellcheck disable=SC2153 # Assigned by the sourced candidate metadata.
if [[ "$candidate_sha" != "$CANDIDATE_SHA" ]]; then
  echo "::error::Candidate bundle SHA does not match its metadata."
  exit 1
fi
if [[ $(git rev-parse "$candidate_sha^") != "$UPSTREAM_SHA" ]]; then
  echo "::error::Candidate is not directly based on the expected upstream SHA."
  exit 1
fi

workflow_files=$(git ls-tree -r --name-only "$candidate_sha" .github/workflows)
if [[ "$workflow_files" != .github/workflows/sync_rebase_publish.yml ]]; then
  echo "::error::Candidate contains unexpected workflow files:"
  printf '%s\n' "$workflow_files"
  exit 1
fi

old_wrapper=$(git rev-parse "$OLD_SHA:.github/workflows/sync_rebase_publish.yml")
new_wrapper=$(git rev-parse "$candidate_sha:.github/workflows/sync_rebase_publish.yml")
if [[ "$old_wrapper" != "$new_wrapper" ]]; then
  echo "::error::The workflow wrapper changed during an automated sync."
  exit 1
fi

push_candidate() {
  git push origin "$candidate_sha:refs/heads/napp" \
    --force-with-lease="refs/heads/napp:$OLD_SHA"
}

if [[ "${FORCE_FILTERED_IMPORT:-false}" != true ]]; then
  set +e
  push_output=$(push_candidate 2>&1)
  push_status=$?
  set -e
  printf '%s\n' "$push_output"
  if [[ $push_status -eq 0 ]]; then
    exit 0
  fi
  if [[ "$push_output" != *workflow* && "$push_output" != *Workflow* ]]; then
    exit "$push_status"
  fi
  echo "GitHub rejected the workflow-bearing history; retrying with a filtered import."
fi

wrapper_blob=$(git rev-parse "$OLD_SHA:.github/workflows/sync_rebase_publish.yml")
filtered_parent=$OLD_SHA
filtered_index=${RUNNER_TEMP:-/tmp}/napp-filtered-index
message_file=${RUNNER_TEMP:-/tmp}/napp-filtered-message
rm -f "$filtered_index" "$message_file"

while IFS= read -r upstream_commit; do
  GIT_INDEX_FILE=$filtered_index git read-tree "$upstream_commit"
  GIT_INDEX_FILE=$filtered_index git rm -r --cached --ignore-unmatch \
    .github/workflows workflows >/dev/null 2>&1 || true
  GIT_INDEX_FILE=$filtered_index git update-index --add \
    --cacheinfo "100644,$wrapper_blob,.github/workflows/sync_rebase_publish.yml"
  filtered_tree=$(GIT_INDEX_FILE=$filtered_index git write-tree)
  git show -s --format=%B "$upstream_commit" >"$message_file"
  filtered_parent=$(
    GIT_AUTHOR_NAME="$(git show -s --format=%an "$upstream_commit")" \
    GIT_AUTHOR_EMAIL="$(git show -s --format=%ae "$upstream_commit")" \
    GIT_AUTHOR_DATE="$(git show -s --format=%aI "$upstream_commit")" \
    GIT_COMMITTER_NAME="$(git show -s --format=%cn "$upstream_commit")" \
    GIT_COMMITTER_EMAIL="$(git show -s --format=%ce "$upstream_commit")" \
    GIT_COMMITTER_DATE="$(git show -s --format=%cI "$upstream_commit")" \
      git commit-tree "$filtered_tree" -p "$filtered_parent" <"$message_file"
  )
done < <(git rev-list --first-parent --reverse "$BASE_UPSTREAM_SHA..$UPSTREAM_SHA")

git show -s --format=%B "$candidate_sha" \
  | sed '/^Napp-Upstream-SHA: /d; /^Napp-Mode: /d' >"$message_file"
{
  echo
  echo "Napp-Upstream-SHA: $UPSTREAM_SHA"
  echo "Napp-Mode: filtered-import"
} >>"$message_file"

filtered_candidate=$(
  GIT_AUTHOR_NAME="$(git show -s --format=%an "$candidate_sha")" \
  GIT_AUTHOR_EMAIL="$(git show -s --format=%ae "$candidate_sha")" \
  GIT_AUTHOR_DATE="$(git show -s --format=%aI "$candidate_sha")" \
  GIT_COMMITTER_NAME="$(git show -s --format=%cn "$candidate_sha")" \
  GIT_COMMITTER_EMAIL="$(git show -s --format=%ce "$candidate_sha")" \
  GIT_COMMITTER_DATE="$(git show -s --format=%cI "$candidate_sha")" \
    git commit-tree "$(git rev-parse "$candidate_sha^{tree}")" \
      -p "$filtered_parent" <"$message_file"
)

git push origin "$filtered_candidate:refs/heads/napp" \
  --force-with-lease="refs/heads/napp:$OLD_SHA"
