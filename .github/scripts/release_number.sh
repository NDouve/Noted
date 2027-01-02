#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Build numbers only rise, across versions: refuses unless TAG's build number
# is higher than that of every v*-build<N> tag and release. It changes nothing.
# release_check.sh runs it, and release.yml's draft job runs it again: only a
# token that can write sees drafts.
#
#   REPO   owner/name; gh is signed in
#   TAG    the release to make, like v0.1.0-build2
set -euo pipefail

refuse() { echo "::error title=Not released::$1" >&2; exit 1; }

[[ "${TAG:-}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-build([0-9]{1,9})$ ]] || refuse "TAG is not like v0.1.0-build2."
number=$((10#${BASH_REMATCH[1]}))

used=$(gh api --paginate "repos/$REPO/releases?per_page=100" --jq '.[].tag_name')
if grep -qxF "$TAG" <<< "$used"; then
  refuse "There is a release or draft $TAG already. Raise the version in app/pubspec.yaml, or delete the draft."
fi
tags=$(gh api --paginate "repos/$REPO/git/matching-refs/tags/v" --jq '.[].ref')
if grep -qxF "refs/tags/$TAG" <<< "$tags"; then
  refuse "The tag $TAG exists already. Raise the version in app/pubspec.yaml."
fi
while read -r other; do
  other=${other#refs/tags/}
  [[ "$other" =~ ^v.*-build([0-9]+)$ ]] || continue
  digits=${BASH_REMATCH[1]}
  [ ${#digits} -le 9 ] || refuse "The build number of $other is too long to compare."
  if ((10#$digits >= number)); then
    refuse "Build $number is not higher than $other's. Raise the build number in app/pubspec.yaml."
  fi
done <<< "$used"$'\n'"$tags"
