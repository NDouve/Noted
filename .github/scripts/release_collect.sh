#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# release.yml's collect job. PLATFORMS is windows or all.
#
# release_collect.sh jobs
#   CHECK, WINDOWS, MACOS, ANDROID   how each job ended
#   Exits 1 unless every job asked for passed and no other ran. The draft job
#   needs this one, so it is not made then.
#
# release_collect.sh files
#   VERSION, COMMIT   what was built
#   TEMPLATE          docs/testing/release-notes.md of the commit
#   files/ in the current folder holds exactly what was asked for. Writes
#   files/SHA256SUMS.txt and notes.md, whose table lists only those files.
set -euo pipefail

refuse() { echo "::error title=Not released::$1" >&2; exit 1; }

case "${PLATFORMS:-}" in
  windows) others=skipped ;;
  all) others=success ;;
  *) refuse "PLATFORMS must be windows or all." ;;
esac

case "${1:-}" in
  jobs)
    bad=()
    # job <name> <how it ended> <how it must have ended>
    job() { if [ "$2" != "$3" ]; then bad+=("$1 is ${2:-unknown}, not $3."); fi; }
    job 'Check the commit' "${CHECK:-}" success
    job Windows "${WINDOWS:-}" success
    job macOS "${MACOS:-}" "$others"
    job Android "${ANDROID:-}" "$others"
    [ ${#bad[@]} -eq 0 ] || refuse "${bad[*]}"
    echo "All the jobs asked for passed."
    ;;
  files)
    [[ "${VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+-build[0-9]+$ ]] || refuse "VERSION is not like 0.1.0-build1."
    [[ "${COMMIT:-}" =~ ^[0-9a-f]{40}$ ]] || refuse "COMMIT is not a full commit id."
    windows=("Noted-setup-$VERSION.exe" "Noted-windows-x64-$VERSION.zip")
    other=("Noted-macos-$VERSION.zip" "Noted-android-$VERSION.apk")
    want=("${windows[@]}")
    if [ "$PLATFORMS" = all ]; then want+=("${other[@]}"); fi
    diff <(printf '%s\n' "${want[@]}" | sort) <(cd files && find . -type f -printf '%P\n' | sort) >&2 ||
      refuse "The files made are not the ones asked for."
    (cd files && sha256sum "${want[@]}" > SHA256SUMS.txt)
    sed -e "s/{VERSION}/$VERSION/g" -e "s/{COMMIT}/$COMMIT/g" "$TEMPLATE" > notes.md
    # A file that wasn't made has no row in the table.
    if [ "$PLATFORMS" = windows ]; then
      for f in "${other[@]}"; do
        row="| \`$f\`" awk 'index($0, ENVIRON["row"]) != 1' notes.md > notes.tmp
        mv notes.tmp notes.md
      done
    fi
    for f in "${want[@]}"; do
      grep -qF "| \`$f\`" notes.md || refuse "The notes' table has no row for $f."
    done
    { echo; echo '```'; cat files/SHA256SUMS.txt; echo '```'; } >> notes.md
    if grep -nE '\{[A-Z]+\}' notes.md >&2; then refuse "A placeholder is left in the notes."; fi
    echo "Wrote files/SHA256SUMS.txt and notes.md for ${#want[@]} files."
    ;;
  *) refuse "Say jobs or files." ;;
esac
