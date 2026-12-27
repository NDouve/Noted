#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Checks that each file of compiled Dart code given names COMMIT, the full id of
# the commit it was built from, by its first 8 characters: About and a problem
# report show it. A "+" after it would say uncommitted changes. Runs on macOS
# and Linux; windows-installer.yml does the same for Windows.
set -euo pipefail

refuse() { echo "::error title=Not released::$1" >&2; exit 1; }

[[ "${COMMIT:-}" =~ ^[0-9a-f]{40}$ ]] || refuse "COMMIT is not a full commit id."
[ $# -gt 0 ] || refuse "No file to look at."
short=${COMMIT:0:8}
for f in "$@"; do
  named=$(LC_ALL=C grep -aoE "$short\+?" "$f" | sort -u || true)
  [ "$named" = "$short" ] || refuse "$f names '$named', not the commit $short."
  echo "$f names $short."
done
