#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# release.yml's publish job: downloads the draft's files again, checks them and
# only then publishes the draft.
#
#   TAG, VERSION, COMMIT     the draft, and what it was built from
#   GH_REPO                  owner/name; gh is signed in
#   TOOL                     the compiled app/tool/update_sign.dart
#   SUMS                     the SHA256SUMS.txt this run made
#   KEY_IN_USE, KEY_SPARE    the commit's public update keys
set -euo pipefail

refuse() { echo "::error title=Not published::$1" >&2; exit 1; }

draft=$(gh release view "$TAG" --json isDraft --jq .isDraft)
[ "$draft" = true ] || refuse "$TAG is not a draft."
got=$(mktemp -d)
trap 'rm -rf "$got"' EXIT
gh release download "$TAG" --dir "$got"

want=$({ tr -d '\r' < "$SUMS" | awk '{ print $2 }'; printf '%s\n' SHA256SUMS.txt noted-update.json noted-update.json.sig; } | sort)
diff <(echo "$want") <(find "$got" -type f -printf '%P\n' | sort) >&2 ||
  refuse "The draft's files are not the ones this run made."
cmp "$SUMS" "$got/SHA256SUMS.txt" >&2 || refuse "The draft's sums are not the run's."
(cd "$got" && sha256sum --quiet -c SHA256SUMS.txt) >&2 || refuse "The draft's files don't match their sums."
# The app's own check of the update file, and of the setup it names.
said=$("$TOOL" check "$got/Noted-setup-$VERSION.exe" "$got" "$KEY_IN_USE" "$KEY_SPARE") ||
  refuse "The update file is not accepted."
grep -qF "commit $COMMIT." <<< "$said" || refuse "The update file names another commit."

gh release edit "$TAG" --draft=false
echo "Published $TAG."
