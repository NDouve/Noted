#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Decides whether a commit may become a test release, for release.yml. Outside
# a dry run the commit needs real update keys and a build number higher than
# every one used (release_number.sh). It changes nothing. The commit is the
# checkout in the current folder.
#
#   COMMIT   the full commit id asked for
#   DRY_RUN  true: only artifacts are made, so the commit may be on any branch
#            and the release may exist already
#   REPO     owner/name; gh is signed in
#
# Prints version=, tag= and flutter= lines for $GITHUB_OUTPUT on stdout, outside
# a dry run also key_in_use= and key_spare= (the public update keys), and
# says why on stderr. Exits 1 when the commit is refused.
set -euo pipefail

refuse() { echo "::error title=Not released::$1" >&2; exit 1; }

[[ "${COMMIT:-}" =~ ^[0-9a-f]{40}$ ]] || refuse "Give the full 40-character commit id."
[[ "${DRY_RUN:-}" =~ ^(true|false)$ ]] || refuse "DRY_RUN must be true or false."
[ "$(git rev-parse HEAD)" = "$COMMIT" ] || refuse "The checkout is not $COMMIT."

# One version number: app/pubspec.yaml. 0.1.0+1 becomes 0.1.0-build1 in file
# names and the tag, where a + needs escaping in links.
raw=$(sed -nE 's/^version:[[:space:]]*([^[:space:]#]+).*$/\1/p' app/pubspec.yaml | tr -d '\r')
[[ "$raw" =~ ^([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)$ ]] || refuse "app/pubspec.yaml's version is '$raw', not like 0.1.0+1."
version="${BASH_REMATCH[1]}-build${BASH_REMATCH[2]}"
tag="v$version"

flutter=$(sed -nE 's/^  FLUTTER_VERSION:[[:space:]]*([0-9.]+).*$/\1/p' .github/workflows/ci.yml | tr -d '\r')
[[ "$flutter" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "No FLUTTER_VERSION in ci.yml."

# The commit's own update keys: what its build will accept, so what the update
# file is checked against. Comments aside, the file is the two lines and nothing
# else, so no other text in it can pass for a key.
# The base64 of 32 bytes, and of 32 zero bytes (a point signatures can be forged for).
key='^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$'
zero='AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
in_use=''
spare=''
if [ "$DRY_RUN" = false ]; then
  file=app/lib/src/update/update_keys.dart
  [ -f "$file" ] || refuse "The commit has no $file."
  code=$(tr -d '\r' < "$file" | grep -vE '^[[:space:]]*(//.*)?$' || true)
  lines="^const String updateKeyInUse = '([^']*)';"$'\n'"const String updateKeySpare = '([^']*)';\$"
  [[ "$code" =~ $lines ]] || refuse "$file does not hold exactly the two key lines."
  in_use=${BASH_REMATCH[1]}
  spare=${BASH_REMATCH[2]}
  keys="Make them with app/scripts/update-keys.ps1."
  [[ "$in_use" =~ $key && "$in_use" != "$zero" ]] || refuse "The update key in use is not a key. $keys"
  [[ "$spare" =~ $key && "$spare" != "$zero" ]] || refuse "The spare update key is not a key. $keys"
  [ "$in_use" != "$spare" ] || refuse "The two update keys are the same. $keys"
fi

if [ "$DRY_RUN" = false ]; then
  # ahead or identical: main holds the commit.
  status=$(gh api "repos/$REPO/compare/$COMMIT...main" --jq .status)
  case "$status" in
    ahead | identical) ;;
    *) refuse "$COMMIT is not on main (compare says '$status')." ;;
  esac
  # A token that can only read doesn't see drafts: release.yml looks again, with
  # one that can write, before it makes the draft.
  TAG="$tag" REPO="$REPO" bash "$(dirname "${BASH_SOURCE[0]}")/release_number.sh"
fi

# The newest CI run of exactly this commit, from a push or a manual run (a pull
# request's run tests a merge, not the commit). For a release only main's own
# run counts: another branch's run leaves jobs out.
on_main=''
if [ "$DRY_RUN" = false ]; then on_main=' and .head_branch == "main"'; fi
run=$(gh api "repos/$REPO/actions/workflows/ci.yml/runs?head_sha=$COMMIT&per_page=100" \
  --jq '[.workflow_runs[] | select((.event == "push" or .event == "workflow_dispatch")'"$on_main"')] | sort_by(.id) | last // empty | [.id, .status, (.conclusion // "none")] | @tsv')
[ -n "$run" ] || refuse "CI has not run on $COMMIT."
IFS=$'\t' read -r id state conclusion <<< "$run"
[ "$state" = completed ] || refuse "CI run $id on $COMMIT is still $state."

if [ "$conclusion" != success ]; then
  # GitHub is short of Apple Silicon machines: that build may be cancelled when
  # the Intel build of the same app passed. Nothing else may be missing.
  jobs=$(gh api --paginate "repos/$REPO/actions/runs/$id/jobs?filter=latest&per_page=100" \
    --jq '.jobs[] | [.name, (.conclusion // "none")] | @tsv')
  intel=false
  bad=()
  arm=false
  while IFS=$'\t' read -r name result; do
    [ -n "$name" ] || continue
    if [ "$name" = "macOS release build (Intel fallback)" ] && [ "$result" = success ]; then intel=true; fi
    case "$result" in
      success | skipped) ;;
      cancelled) if [ "$name" = "macOS release build" ]; then arm=true; else bad+=("$name: $result"); fi ;;
      *) bad+=("$name: $result") ;;
    esac
  done <<< "$jobs"
  if [ ${#bad[@]} -gt 0 ] || [ "$arm" = false ] || [ "$intel" = false ]; then
    refuse "CI run $id on $COMMIT ended '$conclusion'. ${bad[*]:-}"
  fi
  echo "CI run $id: only the Apple Silicon build is missing (cancelled); the Intel build passed." >&2
fi

echo "Commit $COMMIT, version $version, CI run $id." >&2
echo "version=$version"
echo "tag=$tag"
echo "flutter=$flutter"
if [ "$DRY_RUN" = false ]; then
  echo "key_in_use=$in_use"
  echo "key_spare=$spare"
fi
