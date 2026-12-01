#!/usr/bin/env bash
# soft_collections — regenerate app source(s), merge them, and build proxy mirrors.
# Run: ./update.sh              (regenerate every app source, merge, then proxy)
#      ./update.sh <AppName>    (regenerate just one app, merge, then proxy)
# A single-app run is enough for local verification after editing a
# config.toml — the CI workflow regenerates and commits everything on push,
# so there is no need to update every app locally.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

target="${1:-}"

if [[ -n "$target" && ! -f "apps/$target/config.toml" ]]; then
  echo "Error: no config.toml at apps/$target/config.toml" >&2
  echo "Usage: ./update.sh [<AppName>]" >&2
  exit 1
fi

# apps/Local holds committed IPAs rather than a GitHub repo. A full run leaves
# it alone (local.yml regenerates it on every apps/Local change), but asking
# for it explicitly regenerates it offline.
if [[ "$target" == "Local" ]]; then
  echo "==> Updating apps/Local (offline, from the committed IPAs)"
  "${PYTHON:-python3}" scripts/local_source.py
fi

# 1. Regenerate each apps/<AppName>/apps.json from its config.toml —
#    every app, or only the targeted one.
#    apps/Local/ is skipped on purpose: it holds committed IPAs rather than a
#    GitHub repo, and scripts/local_source.py builds its source offline
#    (.github/workflows/local.yml runs it on every apps/Local change).
for app_dir in apps/*/; do
  if [[ "$app_dir" == "apps/Local/" ]]; then
    continue
  fi
  if [[ -f "$app_dir/config.toml" ]]; then
    name="${app_dir%/}"
    if [[ -n "$target" && "$name" != "apps/$target" ]]; then
      continue
    fi
    echo "==> Updating $name"
    # If the upstream repo deleted all matching IPA releases, altgen exits
    # with an error (and may have already written an empty/partial source).
    # Back up the last good source and restore it on failure so the build can
    # continue without dropping or corrupting this app's entry.
    backup=""
    if [[ -f "$app_dir/apps.json" ]]; then
      backup="$(mktemp)"
      cp "$app_dir/apps.json" "$backup"
    fi
    if (cd "$app_dir" && uvx altgen -c config.toml); then
      :
    elif [[ -n "$backup" ]]; then
      cp "$backup" "$app_dir/apps.json"
      echo "==> Warning: failed to regenerate $name; restored its previous apps.json" >&2
    else
      echo "Error: failed to regenerate $name and no existing apps.json to keep" >&2
      exit 1
    fi
    if [[ -n "$backup" ]]; then
      rm -f "$backup"
    fi
  fi
done

# 2. Merge every existing source into the repo-root all-apps.json. All sources
#    are inputs whether or not they were regenerated this run, so the merged
#    file always reflects the full gallery.
apps=()
for app_dir in apps/*/; do
  if [[ -f "$app_dir/apps.json" ]]; then
    apps+=("$app_dir/apps.json")
  fi
done

if [[ ${#apps[@]} -gt 0 ]]; then
  echo "==> Merging ${#apps[@]} source(s) into all-apps.json"
  uvx altgen merge -c assets/merge.toml "${apps[@]}"
else
  echo "No app sources found — nothing to merge."
fi

# 3. Build gh-proxy.com mirrors of the combined source and every app source.
#    Always refresh all mirrors, even on a single-app run: merging rewrites
#    all-apps.json, so its proxy must stay in sync too.
echo "==> Generating proxy sources"
"${PYTHON:-python3}" scripts/make_proxy.py --all
