#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Tests release_check.sh in a scratch repository with a stand-in gh, which
# applies the script's own --jq filters (needs jq). Run by release.yml.
set -uo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/release_check.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo/app" "$work/repo/.github/workflows" "$work/api"

# gh api [--paginate] <path> --jq <filter>: answers from a file named by the
# path's kind, and fails for a path it doesn't know.
cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
shift
[ "$1" = --paginate ] && shift
path=$1
filter=$3
case "$path" in
  */compare/*) f=compare ;;
  */releases*) f=releases ;;
  */matching-refs/*) f=refs ;;
  */workflows/ci.yml/runs*) f=runs ;;
  */jobs*) f=jobs ;;
  *) echo "unexpected call: $path" >&2; exit 9 ;;
esac
[ -f "$API/$f" ] || exit 1
jq -r "$filter" "$API/$f"
GH
chmod +x "$work/bin/gh"

cd "$work/repo" || exit 1
git init -q .
printf 'name: noted\nversion: 0.1.0+1\n' > app/pubspec.yaml
printf 'env:\n  FLUTTER_VERSION: 3.47.8\n' > .github/workflows/ci.yml
git add -A
git -c user.name=t -c user.email=t@example.invalid commit -qm one
sha=$(git rev-parse HEAD)

reset() {
  echo '{"status":"ahead"}' > "$work/api/compare"
  echo '[]' > "$work/api/releases"
  echo '[]' > "$work/api/refs"
  echo '{"workflow_runs":[{"id":7,"event":"push","head_branch":"main","status":"completed","conclusion":"success"}]}' > "$work/api/runs"
  echo '{"jobs":[]}' > "$work/api/jobs"
}
failed=0
# expect <name> <exit> <text in the output> [VAR=value ...]
expect() {
  local name=$1 want=$2 text=$3
  shift 3
  local out code
  out=$(env PATH="$work/bin:$PATH" API="$work/api" REPO=o/r COMMIT="$sha" DRY_RUN=false "$@" bash "$script" 2>&1)
  code=$?
  if [ "$code" -ne "$want" ] || ! grep -qF -- "$text" <<< "$out"; then
    echo "FAIL $name: exit $code, wanted $want with '$text'"
    printf '%s\n' "$out"
    failed=1
  else
    echo "ok   $name"
  fi
}
run() { echo "{\"workflow_runs\":[$1]}" > "$work/api/runs"; }
jobs() { echo "{\"jobs\":[$1]}" > "$work/api/jobs"; }
red='{"id":7,"event":"push","head_branch":"main","status":"completed","conclusion":"failure"}'
arm='{"name":"macOS release build","conclusion":"cancelled"}'
intel='{"name":"macOS release build (Intel fallback)","conclusion":"success"}'

reset; expect 'green commit on main' 0 'tag=v0.1.0-build1'
expect 'flutter version' 0 'flutter=3.47.8'
expect 'short commit id' 1 'full 40-character' COMMIT=abc1234
expect 'command in the commit id' 1 'full 40-character' 'COMMIT=$(touch x)'
expect 'another commit than the checkout' 1 'is not' COMMIT=0123456789012345678901234567890123456789
reset; echo '{"status":"diverged"}' > "$work/api/compare"
expect 'not on main' 1 'not on main'
expect 'not on main, dry run' 0 'tag=v0.1.0-build1' DRY_RUN=true
reset; echo '[{"tag_name":"v0.1.0-build1"}]' > "$work/api/releases"
expect 'draft exists' 1 'already'
expect 'draft exists, dry run' 0 'tag=' DRY_RUN=true
reset; echo '[{"tag_name":"v0.1.0-build10"}]' > "$work/api/releases"
expect 'another build number' 0 'tag='
reset; echo '[{"ref":"refs/tags/v0.1.0-build1"}]' > "$work/api/refs"
expect 'tag exists' 1 'tag v0.1.0-build1 exists'
reset; rm "$work/api/releases"
out=$(env PATH="$work/bin:$PATH" API="$work/api" REPO=o/r COMMIT="$sha" DRY_RUN=false bash "$script" 2> /dev/null)
if [ $? -eq 0 ] || [ -n "$out" ]; then echo "FAIL releases cannot be read: '$out'"; failed=1; else echo 'ok   releases cannot be read'; fi
reset
expect 'DRY_RUN neither true nor false' 1 'must be true or false' DRY_RUN=no
run '{"id":7,"event":"workflow_dispatch","head_branch":"main","status":"completed","conclusion":"success"}'
expect 'a manual run of CI' 0 'tag='
run '{"id":7,"event":"push","head_branch":"run/x","status":"completed","conclusion":"success"}'
expect 'green on another branch only' 1 'has not run'
expect 'green on another branch only, dry run' 0 'tag=' DRY_RUN=true
reset; run ''
expect 'no CI run' 1 'has not run'
expect 'no CI run, dry run' 1 'has not run' DRY_RUN=true
run '{"id":7,"event":"pull_request","head_branch":"main","status":"completed","conclusion":"success"}'
expect 'only a pull request run' 1 'has not run'
run '{"id":7,"event":"push","head_branch":"main","status":"in_progress","conclusion":null}'
expect 'CI still running' 1 'still in_progress'
run '{"id":7,"event":"push","head_branch":"main","status":"completed","conclusion":"success"},{"id":9,"event":"push","head_branch":"main","status":"completed","conclusion":"failure"}'
jobs '{"name":"Windows release build","conclusion":"failure"}'
expect 'the newest run counts' 1 'run 9'
run "$red"; jobs "$arm,$intel"
expect 'Apple Silicon cancelled, Intel passed' 0 'tag='
jobs "$arm"
expect 'Apple Silicon cancelled, no Intel' 1 'ended'
jobs "$arm,$intel,"'{"name":"Analyze and test (windows-latest, app-1)","conclusion":"cancelled"}'
expect 'a cancelled test job' 1 'app-1'
jobs '{"name":"macOS release build","conclusion":"failure"},'"$intel"
expect 'Apple Silicon failed' 1 'macOS release build: failure'
jobs "$intel"
expect 'red with no job to blame' 1 'ended'
reset; printf 'version: 0.1.0\n' > app/pubspec.yaml
expect 'no build number' 1 'not like 0.1.0+1'
printf 'version: 0.1.0+1\n' > app/pubspec.yaml
echo 'env:' > .github/workflows/ci.yml
expect 'no Flutter version in ci.yml' 1 'No FLUTTER_VERSION'

[ "$failed" -eq 0 ] && echo 'All passed.'
exit "$failed"
