#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Tests release.yml's scripts: release_check.sh in a scratch repository with a
# stand-in gh, which applies the script's own --jq filters (needs jq),
# release_collect.sh, release_commit.sh, and the conditions in release.yml that
# run them. Run by release.yml.
set -uo pipefail

scripts="$(cd "$(dirname "$0")/.." && pwd)"
script="$scripts/release_check.sh"
collect="$scripts/release_collect.sh"
names="$scripts/release_commit.sh"
workflow="$scripts/../workflows/release.yml"
notes="$scripts/../../docs/testing/release-notes.md"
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
  */workflows/mac-builds.yml/runs*) f=macruns ;;
  */actions/runs/8/jobs* | */actions/runs/10/jobs*) f=macjobs ;;
  */check-runs/*/annotations*) f=${path#*/check-runs/}; f=ann${f%%/*} ;;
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
  echo '{"workflow_runs":[{"id":8,"event":"push","head_branch":"main","status":"completed","conclusion":"success"}]}' > "$work/api/macruns"
  echo '{"jobs":[]}' > "$work/api/macjobs"
  rm -f "$work/api"/ann*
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
arm='macOS release build'
intel='macOS release build (Intel fallback)'
# mac <job id> <name> <conclusion> [runner] [steps]
mac() { echo "{\"id\":$1,\"name\":\"$2\",\"conclusion\":\"$3\",\"runner_name\":\"${4:-}\",\"steps\":[$(seq -s, 1 "${5:-0}")]}"; }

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
run "$red"; jobs '{"name":"Analyze and test (windows-latest, app-1)","conclusion":"cancelled"}'
expect 'a cancelled test job' 1 'app-1'
run "$red"; jobs ''
expect 'red with no job to blame' 1 'ended'
run "$red"; jobs "$(mac 1 "$arm" cancelled),$(mac 2 "$intel" success)"
expect 'a cancelled Mac job in ci.yml is not excused' 1 "ended 'failure'"

# The Mac builds have their own workflow.
macrun() { echo "{\"workflow_runs\":[$1]}" > "$work/api/macruns"; }
macjobs() { echo "{\"jobs\":[$1]}" > "$work/api/macjobs"; }
# why <job id> <message>: the job's annotation.
why() { echo "[{\"message\":\"$2\"}]" > "$work/api/ann$1"; }
starved='The job was not acquired by Runner of type hosted even after multiple attempts'
macred='{"id":8,"event":"push","head_branch":"main","status":"completed","conclusion":"failure"}'
maccut='{"id":8,"event":"push","head_branch":"main","status":"completed","conclusion":"cancelled"}'

for dry in false true; do
  reset; macrun ''
  expect "no Mac build, dry run $dry" 1 'Mac builds has not run' DRY_RUN=$dry
  macrun "$maccut"; macjobs "$(mac 1 "$arm" cancelled),$(mac 2 "$intel" cancelled)"; why 1 "$starved"; why 2 "$starved"
  expect "no Mac machine for either job, dry run $dry" 1 'No green Mac build' DRY_RUN=$dry
  macrun "$macred"; macjobs "$(mac 1 "$arm" failure x 9),$(mac 2 "$intel" success)"
  expect "Apple Silicon failed, dry run $dry" 1 'macOS release build: failure' DRY_RUN=$dry
done
reset; macrun '{"id":8,"event":"push","head_branch":"run/x","status":"completed","conclusion":"success"}'
expect 'Mac green on another branch only' 1 'Mac builds has not run'
expect 'Mac green on another branch only, dry run' 0 'tag=' DRY_RUN=true
macrun '{"id":8,"event":"pull_request","head_branch":"main","status":"completed","conclusion":"success"}'
expect 'only a pull request Mac build' 1 'Mac builds has not run'
macrun '{"id":8,"event":"push","head_branch":"main","status":"queued","conclusion":null}'
expect 'Mac build still queued' 1 'still queued'
macrun '{"id":8,"event":"workflow_dispatch","head_branch":"main","status":"completed","conclusion":"success"}'
expect 'a manual Mac build' 0 'tag='
macrun '{"id":8,"event":"push","head_branch":"main","status":"completed","conclusion":"success"},{"id":10,"event":"push","head_branch":"main","status":"completed","conclusion":"failure"}'
macjobs "$(mac 1 "$intel" failure x 9)"
expect 'the newest Mac run counts' 1 'run 10'
reset; macrun "$maccut"; macjobs "$(mac 1 "$arm" cancelled),$(mac 2 "$intel" success)"; why 1 "$starved"
expect 'Apple Silicon had no machine, Intel passed' 0 'tag='
reset; macrun "$maccut"; macjobs "$(mac 1 "$arm" success),$(mac 2 "$intel" cancelled)"; why 2 "$starved"
expect 'Intel had no machine, Apple Silicon passed' 0 'tag='
reset; macrun "$maccut"; macjobs "$(mac 1 "$arm" cancelled),$(mac 2 "$intel" success)"; why 1 'The operation was canceled.'
expect 'Apple Silicon cancelled by hand' 1 'macOS release build: cancelled'
reset; macrun "$maccut"; macjobs "$(mac 1 "$arm" cancelled x 4),$(mac 2 "$intel" success)"; why 1 "$starved"
expect 'Apple Silicon cancelled after it started' 1 'macOS release build: cancelled'
reset; macrun "$maccut"; macjobs "$(mac 1 "$arm" cancelled),$(mac 2 "$intel" success)"
expect 'why it was cancelled cannot be read' 1 'could not be read'
reset; macrun "$macred"; macjobs "$(mac 1 "$arm" success),$(mac 2 "$intel" failure x 9)"
expect 'Intel failed' 1 'macOS release build (Intel fallback): failure'
reset; macrun "$maccut"; macjobs "$(mac 1 "$intel" success)"
expect 'the other Mac job is not there' 1 'No green Mac build'
reset; macrun "$macred"; macjobs "$(mac 1 "$arm" success),$(mac 2 "$intel" success)"
expect 'Mac run red with no job to blame' 1 'No green Mac build'
for name in "$arm" "$intel"; do
  if tr -d '\r' < "$scripts/../workflows/mac-builds.yml" | grep -qxF "    name: $name"; then
    echo "ok   mac-builds.yml has the job '$name'"
  else
    echo "FAIL mac-builds.yml has no job '$name'"; failed=1
  fi
done
reset; printf 'version: 0.1.0\n' > app/pubspec.yaml
expect 'no build number' 1 'not like 0.1.0+1'
printf 'version: 0.1.0+1\n' > app/pubspec.yaml
echo 'env:' > .github/workflows/ci.yml
expect 'no Flutter version in ci.yml' 1 'No FLUTTER_VERSION'

# check <name> <exit> <text in the output> <command ...>
check() {
  local name=$1 want=$2 text=$3
  shift 3
  local out code
  out=$("$@" 2>&1)
  code=$?
  if [ "$code" -ne "$want" ] || ! grep -qF -- "$text" <<< "$out"; then
    echo "FAIL $name: exit $code, wanted $want with '$text'"
    printf '%s\n' "$out"
    failed=1
  else
    echo "ok   $name"
  fi
}
# gate <name> <exit> <text> <platforms> <check> <windows> <macos> <android>
gate() {
  check "$1" "$2" "$3" env PLATFORMS="$4" CHECK="$5" WINDOWS="$6" MACOS="$7" ANDROID="$8" bash "$collect" jobs
}

gate 'windows: the others left out' 0 'All the jobs asked for passed' windows success success skipped skipped
gate 'all: every job passed' 0 'All the jobs asked for passed' all success success success success
gate 'all: macOS left out' 1 'macOS is skipped' all success success skipped success
gate 'all: Android left out' 1 'Android is skipped' all success success success skipped
gate 'windows: macOS ran' 1 'macOS is success' windows success success success skipped
gate 'windows: Windows left out' 1 'Windows is skipped' windows success skipped skipped skipped
for result in failure cancelled; do
  gate "the check job: $result" 1 "Check the commit is $result" windows "$result" success skipped skipped
  gate "windows: Windows $result" 1 "Windows is $result" windows success "$result" skipped skipped
  gate "all: Windows $result" 1 "Windows is $result" all success "$result" success success
  gate "all: macOS $result" 1 "macOS is $result" all success success "$result" success
  gate "all: Android $result" 1 "Android is $result" all success success success "$result"
done
gate 'another platforms value' 1 'PLATFORMS must be' 'all; touch x' success success success success
gate 'no platforms value' 1 'PLATFORMS must be' '' success success success success

v=0.1.0-build1
setup_exe="Noted-setup-$v.exe"
zip="Noted-windows-x64-$v.zip"
macfile="Noted-macos-$v.zip"
apk="Noted-android-$v.apk"
# files <name> <exit> <text> <platforms> <file ...>: the folder holds those.
files() {
  local name=$1 want=$2 text=$3 platforms=$4 f
  shift 4
  rm -rf "$work/out"
  mkdir -p "$work/out/files"
  for f in "$@"; do mkdir -p "$(dirname "$work/out/files/$f")"; echo "$f" > "$work/out/files/$f"; done
  check "$name" "$want" "$text" env -C "$work/out" PLATFORMS="$platforms" VERSION="$v" COMMIT="$sha" TEMPLATE="$notes" bash "$collect" files
}
# holds <name> <file> <text> / lacks <name> <file> <text>
holds() { if grep -qF -- "$3" "$work/out/$2" 2> /dev/null; then echo "ok   $1"; else echo "FAIL $1: no '$3' in $2"; failed=1; fi; }
lacks() { if [ -f "$work/out/$2" ] && ! grep -qF -- "$3" "$work/out/$2"; then echo "ok   $1"; else echo "FAIL $1: '$3' in $2, or no $2"; failed=1; fi; }

files 'windows: its two files' 0 'Wrote' windows "$setup_exe" "$zip"
for f in "$setup_exe" "$zip"; do
  holds "windows: the sum of $f" files/SHA256SUMS.txt "  $f"
  holds "windows: a row for $f" notes.md "| \`$f\`"
done
for f in "$macfile" "$apk"; do
  lacks "windows: no sum of $f" files/SHA256SUMS.txt "$f"
  lacks "windows: nothing of $f in the notes" notes.md "$f"
done
holds 'the sums are in the notes' notes.md "  $setup_exe"
holds 'the notes name the commit' notes.md "$sha"
files 'all: four files' 0 'Wrote' all "$setup_exe" "$zip" "$macfile" "$apk"
for f in "$setup_exe" "$zip" "$macfile" "$apk"; do
  holds "all: the sum of $f" files/SHA256SUMS.txt "  $f"
  holds "all: a row for $f" notes.md "| \`$f\`"
done
files 'windows: a file missing' 1 'not the ones asked for' windows "$setup_exe"
files 'all: a file missing' 1 'not the ones asked for' all "$setup_exe" "$zip" "$macfile"
files 'windows: an extra file' 1 'not the ones asked for' windows "$setup_exe" "$zip" "$apk"
files 'all: an extra file' 1 'not the ones asked for' all "$setup_exe" "$zip" "$macfile" "$apk" notes.txt
files 'a file in a folder' 1 'not the ones asked for' windows "$setup_exe" "$zip" "more/$zip"
files 'another version' 1 'not the ones asked for' windows "$setup_exe" Noted-windows-x64-0.0.9-build1.zip

# The app's compiled code names the commit it was built from, and only it.
printf 'x\0%s\0y' "${sha:0:8}" > "$work/named"
printf 'x\0%s+\0y' "${sha:0:8}" > "$work/changed"
printf 'x\0y' > "$work/unnamed"
commit() { check "$1" "$2" "$3" env COMMIT="$sha" bash "$names" "${@:4}"; }
commit 'names the commit' 0 'names' "$work/named"
commit 'uncommitted changes' 1 'not the commit' "$work/changed"
commit 'no commit' 1 'not the commit' "$work/unnamed"
commit 'one of two names none' 1 'not the commit' "$work/named" "$work/unnamed"
commit 'no such file' 1 'not the commit' "$work/lib/*/libapp.so"
commit 'nothing to look at' 1 'No file'

# The conditions in release.yml. job <id> prints that job's lines.
job() { tr -d '\r' < "$workflow" | awk -v id="  $1:" '$0 == id { on = 1; next } /^  [a-z]+:$/ { on = 0 } on'; }
# says <name> <job> <text>
says() { if job "$2" | grep -qF -- "$3"; then echo "ok   $1"; else echo "FAIL $1: the $2 job doesn't say '$3'"; failed=1; fi; }
says 'macOS only when all is asked for' macos "if: \${{ inputs.platforms == 'all' }}"
says 'Android only when all is asked for' android "if: \${{ inputs.platforms == 'all' }}"
says 'a left out job does not skip collect' collect 'if: ${{ !cancelled() }}'
says 'collect judges the jobs' collect 'release_collect.sh jobs'
for j in check windows macos android; do
  says "collect is told how $j ended" collect "needs.$j.result"
done
says 'collect checks the files' collect 'release_collect.sh files'
says 'a left out job does not skip the draft' draft '!cancelled() &&'
says 'no draft without collect' draft "needs.collect.result == 'success' &&"
if tr -d '\r' < "$workflow" | grep -q '^  checks: read'; then echo 'ok   the check can read annotations'; else echo 'FAIL release.yml has no checks: read'; failed=1; fi
says 'no draft in a dry run' draft '!inputs.dry_run &&'
says 'a draft only from main' draft "github.ref == 'refs/heads/main'"
says 'macOS names the commit' macos 'release_commit.sh'
says 'Android names the commit' android 'release_commit.sh'
if [ "$(grep -c ': write' "$workflow")" = 1 ] && job draft | grep -qF 'contents: write'; then
  echo 'ok   only the draft job can write'
else
  echo 'FAIL only the draft job can write'; failed=1
fi

[ "$failed" -eq 0 ] && echo 'All passed.'
exit "$failed"
