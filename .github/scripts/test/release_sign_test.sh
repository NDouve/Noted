#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Runs release.yml's own signing steps with the compiled app/tool/update_sign.dart
# (the argument) and throwaway keys: a dry run's files pass the app's check, a
# key the commit doesn't name is refused, and no private key shows in any
# output. release.yml's tool job runs it.
set -uo pipefail

[ -f "${1:-}" ] || { echo 'Say where the compiled update_sign is.'; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
workflow="$here/../../workflows/release.yml"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$1" "$work/update_sign"
chmod +x "$work/update_sign"

# step <job> <name>: the lines of that step's run block.
step() {
  tr -d '\r' < "$workflow" | awk -v job="  $1:" -v name="      - name: $2" '
    /^  [a-z-]+:$/ { j = ($0 == job); s = 0; r = 0; next }
    /^      - / { s = (j && $0 == name); r = 0; next }
    s && /^        run: \|$/ { r = 1; next }
    r && /^          / { print substr($0, 11); next }
    r && !/^$/ { r = 0 }'
}

v=0.1.0-build2
sha=0123456789012345678901234567890123456789
failed=0
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; failed=1; }

# A job's folder as its download steps leave it. tool/update_sign passes on to
# the real one, noting its arguments and, for the search below, any key it made.
fresh() {
  rm -rf "$work/job" "$work/seen"
  mkdir -p "$work/job/tool" "$work/job/release/files" "$work/seen"
  cat > "$work/job/tool/update_sign" <<TOOL
#!/usr/bin/env bash
echo "\$*" >> "$work/seen/args"
if [ "\$1" = keygen ]; then "$work/update_sign" "\$@" | tee "$work/seen/pair"; else exec "$work/update_sign" "\$@"; fi
TOOL
  chmod +x "$work/job/tool/update_sign"
  echo 'not really a setup' > "$work/job/release/files/Noted-setup-$v.exe"
  env -C "$work/job/release/files" sha256sum "Noted-setup-$v.exe" > "$work/job/release/files/SHA256SUMS.txt"
}
# runs <job> <step> [VAR=value ...]: as the runner does (bash -eo pipefail);
# the output is added to $work/seen/out and the status returned.
runs() {
  local script
  script=$(step "$1" "$2")
  shift 2
  [ -n "$script" ] || { echo 'no such step' >> "$work/seen/out"; return 9; }
  env -C "$work/job" VERSION="$v" COMMIT="$sha" "$@" bash -eo pipefail -c "$script" >> "$work/seen/out" 2>&1
}
# clean <name> <private key>: the key is in no output, argument or file made.
clean() {
  if [ -n "$2" ] && ! grep -rqF -- "$2" "$work/seen/out" "$work/seen/args" "$work/job"; then ok "$1"; else fail "$1"; fi
}

fresh
if runs sign-dry 'Sign with a throwaway pair'; then ok 'a dry run signs and checks'; else fail 'a dry run signs and checks'; cat "$work/seen/out"; fi
private=$(head -n 1 "$work/seen/pair" 2> /dev/null)
public=$(tail -n 1 "$work/seen/pair" 2> /dev/null)
if "$work/update_sign" check "$work/job/release/files/Noted-setup-$v.exe" "$work/job/update" "$public" > /dev/null 2>&1; then
  ok "the app accepts a dry run's files"
else
  fail "the app accepts a dry run's files"
fi
clean 'a dry run shows no private key' "$private"

mapfile -t use < <("$work/update_sign" keygen)
mapfile -t spare < <("$work/update_sign" keygen)
mapfile -t other < <("$work/update_sign" keygen)
# real <name> <0 or 1> <secret> <private key to search for>
real() {
  fresh
  local code=0
  { runs sign 'Check the files' && runs sign 'Sign' UPDATE_SIGNING_KEY="$3" &&
    runs sign 'Check what was signed' KEY_IN_USE="${use[1]}" KEY_SPARE="${spare[1]}"; } || code=1
  if [ "$code" = "$2" ]; then ok "$1"; else fail "$1"; cat "$work/seen/out"; fi
  [ -z "$4" ] || clean "$1: no private key shown" "$4"
}
real 'the key in use signs' 0 "${use[0]}" "${use[0]}"
real 'the spare key signs' 0 "${spare[0]}" "${spare[0]}"
real 'a secret ending in CRLF signs' 0 "${use[0]}"$'\r\n' "${use[0]}"
real 'a key the commit does not name' 1 "${other[0]}" "${other[0]}"
if grep -qF 'wrongSignature' "$work/seen/out"; then ok 'refused by the app check'; else fail 'refused by the app check'; fi
real 'no secret' 1 '' ''
real 'a secret that is not a key' 1 'c2hvcnQ=' 'c2hvcnQ='

[ "$failed" -eq 0 ] && echo 'All passed.'
exit "$failed"
