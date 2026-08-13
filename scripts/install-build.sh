#!/usr/bin/env bash
set -euo pipefail

source_dir=${SOURCE_DIR:?SOURCE_DIR is required}
repository_name=${REPOSITORY_NAME:-${GITHUB_REPOSITORY##*/}}
output_file=${GITHUB_OUTPUT:-${RUNNER_TEMP:-/tmp}/build-output}

cd "$source_dir"

package_manager=${NAPPUP_PACKAGE_MANAGER:-}
if [[ -z "$package_manager" ]]; then
  if [[ -f pnpm-lock.yaml ]]; then
    package_manager=pnpm
  elif jq -e '.packageManager // "" | startswith("bun@")' package.json >/dev/null 2>&1; then
    package_manager=bun
  else
    package_manager=npm
  fi
fi

install_args=${NAPPUP_INSTALL_ARGS:-}
if [[ -z "$install_args" ]]; then
  case "$repository_name" in
    ditto|nostria) install_args=--legacy-peer-deps ;;
  esac
fi
read -r -a install_args_array <<<"$install_args"

case "$package_manager" in
  npm)
    # bitmap's upstream lock contains literal "latest" package versions, which
    # npm rejects. Resolve from package.json without rewriting the repository.
    if [[ "$repository_name" == bitmap || "$repository_name" == nostube ]]; then
      npm install --package-lock=false "${install_args_array[@]}"
    elif [[ -f package-lock.json || -f npm-shrinkwrap.json ]]; then
      npm ci "${install_args_array[@]}"
    else
      npm install "${install_args_array[@]}"
    fi
    ;;
  pnpm)
    corepack enable
    if ! jq -e '.packageManager // "" | startswith("pnpm@")' package.json >/dev/null 2>&1; then
      corepack prepare pnpm@10.33.0 --activate
    fi
    if [[ -f pnpm-lock.yaml ]]; then
      pnpm install --frozen-lockfile "${install_args_array[@]}"
    else
      pnpm install "${install_args_array[@]}"
    fi
    ;;
  bun)
    if [[ -f bun.lock || -f bun.lockb ]]; then
      bun install --frozen-lockfile "${install_args_array[@]}"
    else
      bun install "${install_args_array[@]}"
    fi
    ;;
  *)
    echo "::error::Unsupported package manager: $package_manager"
    exit 1
    ;;
esac

dist_path=${NAPPUP_DIST_PATH:-}
if [[ -z "$dist_path" ]]; then
  case "$repository_name" in
    flotilla|zap-stream) dist_path=build ;;
    nostria) dist_path=dist/app/browser ;;
    *) dist_path=dist ;;
  esac
fi

case "$dist_path" in
  /*|.|..|../*|*/../*|*/..) echo "::error::Unsafe NAPPUP_DIST_PATH: $dist_path"; exit 1 ;;
esac

if [[ -e "$dist_path" ]]; then
  find "$dist_path" -depth -mindepth 1 -delete
  rmdir "$dist_path" 2>/dev/null || true
fi

build_command=${NAPPUP_BUILD_COMMAND:-}
if [[ -z "$build_command" ]]; then
  if [[ "$repository_name" == bitmap ]]; then
    build_command='npx vite build && cp dist/index.html dist/404.html'
  else
    build_command="$package_manager run build"
  fi
fi
bash -o pipefail -c "$build_command"

if [[ ! -d "$dist_path" ]]; then
  echo "::error::Build completed but output directory was not found: $dist_path"
  exit 1
fi

asset_map=${NAPPUP_ASSET_MAP:-}
if [[ -z "$asset_map" ]]; then
  case "$repository_name" in
    blobbi) asset_map='public/blob.png=favicon.ico' ;;
    primal) asset_map='src/assets/favicon.ico=favicon.ico' ;;
    wisp) asset_map='src/assets/wisp-logo.svg=favicon.svg' ;;
    yakbak) asset_map='public/yakbak-logo.png=favicon.ico' ;;
  esac
fi

while IFS='=' read -r source destination; do
  [[ -z "${source// }" ]] && continue
  if [[ -z "$destination" || "$source" == /* || "$destination" == /* || "$source" == *..* || "$destination" == *..* ]]; then
    echo "::error::Invalid NAPPUP_ASSET_MAP entry: $source=$destination"
    exit 1
  fi
  if [[ ! -f "$source" ]]; then
    echo "::error::Asset source does not exist: $source"
    exit 1
  fi
  mkdir -p "$dist_path/$(dirname "$destination")"
  cp "$source" "$dist_path/$destination"
done <<<"$asset_map"

project_name=${NAPPUP_PROJECT_NAME:-$repository_name}
{
  echo "package_manager=$package_manager"
  echo "dist_path=$dist_path"
  echo "project_name=$project_name"
} >>"$output_file"
