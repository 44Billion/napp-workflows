# napp-workflows

Reusable GitHub Actions workflow for keeping the `napp` branch of 44Billion
mirrors on top of their upstream repositories, building the web application,
publishing it with `nappup`, and updating only `napp`.

The caller repository keeps a small `.github/workflows/sync_rebase_publish.yml`
containing its triggers and cron schedule. The shared workflow is called from
`44Billion/napp-workflows/.github/workflows/sync-rebase-publish.yml@main`.

## Caller configuration

The only required secret is `NOSTR_SECRET_KEY`. Supported repository variables:

- `UPSTREAM_URL`, `UPSTREAM_BRANCH`
- `NAPPUP_DIST_PATH`, `NAPPUP_PROJECT_NAME`, `NAPPUP_NODE_VERSION`
- `NAPPUP_PACKAGE_MANAGER`, `NAPPUP_INSTALL_ARGS`, `NAPPUP_BUILD_COMMAND`
- `NAPPUP_ASSET_MAP` (`source=destination`, one mapping per line)
- `NOTIFY_USER`

Package manager, project name, and common output directories are autodetected.
`bitmap` ignores its malformed upstream npm lockfile at install time without
changing it in the `nappify` commit.
The workflow never updates the upstream-named branch in the mirror and removes
upstream workflow files from the candidate `napp` tree.

## Update guarantees

The workflow validates that `napp` has one `nappify` change set, applies that
change set to the current upstream tip, and builds and publishes the result
before changing the remote branch. The final push uses `--force-with-lease`
against the SHA observed at the start of the run. A failed build or publication
therefore leaves the published branch untouched and is retried by the next
scheduled run.

Only `.github/workflows/sync_rebase_publish.yml` is retained in the resulting
tree. If GitHub rejects a direct push because the imported upstream history
contains workflow changes, the push job replays the new upstream commits with
workflow paths filtered out, preserving their authors, messages, dates, and
order, and then reapplies `nappify`.

Preparation and build run without repository secrets. Publication downloads a
clean build artifact, resolves `nappup@latest` from npm (falling back to
`nappup@2.3.3` only if the registry lookup fails), and invokes it with `-d`;
the push job runs only after publication succeeds.
