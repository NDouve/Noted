#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Decides whether a commit may become a test release, for release.yml. It
# changes nothing. The commit is the checkout in the current folder.
#
#   COMMIT   the full commit id asked for
#   DRY_RUN  true: only artifacts are made, so the commit may be on any branch
#            and the release may exist already
#   REPO     owner/name; gh is signed in
#
# Prints version=, tag= and flutter= lines for $GITHUB_OUTPUT on stdout and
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

if [ "$DRY_RUN" = false ]; then
  # ahead or identical: main holds the commit.
  status=$(gh api "repos/$REPO/compare/$COMMIT...main" --jq .status)
  case "$status" in
    ahead | identical) ;;
    *) refuse "$COMMIT is not on main (compare says '$status')." ;;
  esac
  # A token that can only read doesn't see drafts: release.yml looks again, with
  # one that can write, before it makes the draft. A tag can exist without a release.
  used=$(gh api --paginate "repos/$REPO/releases?per_page=100" --jq '.[].tag_name')
  if grep -qxF "$tag" <<< "$used"; then
    refuse "There is a release or draft $tag already. Raise the version in app/pubspec.yaml, or delete the draft."
  fi
  tags=$(gh api "repos/$REPO/git/matching-refs/tags/$tag" --jq '.[].ref')
  if grep -qxF "refs/tags/$tag" <<< "$tags"; then
    refuse "The tag $tag exists already. Raise the version in app/pubspec.yaml."
  fi
fi

# The newest CI run and the newest Mac builds run (mac-builds.yml) of exactly
# this commit, each from a push or a manual run (a pull request's run tests a
# merge, not the commit). For a release only main's own runs count: another
# branch's run leaves jobs out. A dry run asks for both too.
on_main=''
if [ "$DRY_RUN" = false ]; then on_main=' and .head_branch == "main"'; fi
# newest <workflow file>: "id<TAB>status<TAB>conclusion", or nothing.
newest() {
  gh api "repos/$REPO/actions/workflows/$1/runs?head_sha=$COMMIT&per_page=100" \
    --jq '[.workflow_runs[] | select((.event == "push" or .event == "workflow_dispatch")'"$on_main"')] | sort_by(.id) | last // empty | [.id, .status, (.conclusion // "none")] | @tsv'
}
# jobs <run id>: "id<TAB>name<TAB>conclusion<TAB>runner<TAB>steps" per job of
# the latest attempt; "-" stands for no runner, so read never sees an empty field.
jobs() {
  gh api --paginate "repos/$REPO/actions/runs/$1/jobs?filter=latest&per_page=100" \
    --jq '.jobs[] | [(.id // 0), .name, (.conclusion // "none"), ((.runner_name // "") | if . == "" then "-" else . end), (.steps | length)] | @tsv'
}

run=$(newest ci.yml)
[ -n "$run" ] || refuse "CI has not run on $COMMIT."
IFS=$'\t' read -r id state conclusion <<< "$run"
[ "$state" = completed ] || refuse "CI run $id on $COMMIT is still $state."
if [ "$conclusion" != success ]; then
  list=$(jobs "$id")
  bad=()
  while IFS=$'\t' read -r _ name result _ _; do
    case "$result" in
      '' | success | skipped) ;;
      *) bad+=("$name: $result") ;;
    esac
  done <<< "$list"
  refuse "CI run $id on $COMMIT ended '$conclusion'. ${bad[*]:-}"
fi

run=$(newest mac-builds.yml)
[ -n "$run" ] || refuse "Mac builds has not run on $COMMIT: there is no green Mac build."
IFS=$'\t' read -r mac state conclusion <<< "$run"
[ "$state" = completed ] || refuse "Mac builds run $mac on $COMMIT is still $state: there is no green Mac build yet."
if [ "$conclusion" != success ]; then
  # GitHub is often short of Mac machines: one of the two builds of the same app
  # is enough when no machine took the other (GitHub's annotation says so; a
  # hand cancel and a timeout end cancelled too). A failed job never is.
  list=$(jobs "$mac")
  passed=0
  starved=0
  bad=()
  while IFS=$'\t' read -r job name result runner steps; do
    [ -n "$name" ] || continue
    case "$name" in
      'macOS release build' | 'macOS release build (Intel fallback)') ;;
      *) bad+=("$name: $result"); continue ;;
    esac
    case "$result" in
      success) passed=$((passed + 1)) ;;
      cancelled)
        said=0
        if [ "$runner" = - ] && [ "$steps" = 0 ]; then
          said=$(gh api "repos/$REPO/check-runs/$job/annotations?per_page=100" \
            --jq '[.[] | select((.message // "") | startswith("The job was not acquired by Runner"))] | length') ||
            refuse "Mac builds run $mac: why '$name' was cancelled could not be read."
        fi
        if [ "$said" -gt 0 ]; then starved=$((starved + 1)); else bad+=("$name: $result"); fi
        ;;
      *) bad+=("$name: $result") ;;
    esac
  done <<< "$list"
  if [ ${#bad[@]} -gt 0 ] || [ "$passed" -ne 1 ] || [ "$starved" -ne 1 ]; then
    refuse "No green Mac build: Mac builds run $mac on $COMMIT ended '$conclusion'. ${bad[*]:-}"
  fi
  echo "Mac builds run $mac: one build had no machine; the other passed." >&2
fi

echo "Commit $COMMIT, version $version, CI run $id, Mac builds run $mac." >&2
echo "version=$version"
echo "tag=$tag"
echo "flutter=$flutter"
