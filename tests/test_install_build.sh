#!/usr/bin/env bash
# shellcheck disable=SC2016 # Mock script bodies intentionally expand when executed.
set -euo pipefail

project_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT
mock_bin=$test_root/bin
mkdir -p "$mock_bin"

make_mock() {
  local name=$1
  local path=$mock_bin/$name
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' \
    'printf "%s %s\n" "$(basename "$0")" "$*" >>"$COMMAND_LOG"' \
    'if [[ " $* " == *" run build "* ]]; then mkdir -p "${EXPECTED_DIST:-dist}"; printf built >"${EXPECTED_DIST:-dist}/index.html"; fi' \
    >"$path"
  chmod +x "$path"
}

for command in npm pnpm bun corepack; do make_mock "$command"; done

run_case() {
  local manager=$1
  local lockfile=$2
  local dist_path=$3
  local project=$test_root/$manager
  mkdir -p "$project/public"
  printf '{"scripts":{"build":"build"}}\n' >"$project/package.json"
  : >"$project/$lockfile"
  printf icon >"$project/public/icon.png"
  local output=$test_root/$manager-output
  local log=$test_root/$manager-log
  PATH="$mock_bin:$PATH" COMMAND_LOG=$log EXPECTED_DIST=$dist_path \
    SOURCE_DIR=$project REPOSITORY_NAME=test NAPPUP_PACKAGE_MANAGER=$manager \
    NAPPUP_INSTALL_ARGS='--strict-test' NAPPUP_DIST_PATH=$dist_path \
    NAPPUP_ASSET_MAP='public/icon.png=assets/icon.png' GITHUB_OUTPUT=$output \
    "$project_root/scripts/install-build.sh"
  grep -q "^$manager " "$log"
  grep -q -- '--strict-test' "$log"
  [[ -f "$project/$dist_path/index.html" ]]
  [[ -f "$project/$dist_path/assets/icon.png" ]]
  grep -q "package_manager=$manager" "$output"
}

run_case npm package-lock.json dist
run_case pnpm pnpm-lock.yaml build
run_case bun bun.lock output

printf 'install/build test passed\n'
