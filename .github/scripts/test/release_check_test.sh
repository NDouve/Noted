#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Tests release.yml's scripts: release_check.sh and release_number.sh in a
# scratch repository with a stand-in gh, which applies the script's own --jq
# filters (needs jq), release_collect.sh, release_commit.sh, release_publish.sh,
# and the conditions in release.yml that run them. Run by release.yml.
# release_sign_test.sh tests the signing steps: they need the compiled tool.
set -uo pipefail

scripts="$(cd "$(dirname "$0")/.." && pwd)"
script="$scripts/release_check.sh"
collect="$scripts/release_collect.sh"
number="$scripts/release_number.sh"
publish="$scripts/release_publish.sh"
names="$scripts/release_commit.sh"
workflow="$scripts/../workflows/release.yml"
notes="$scripts/../../docs/testing/release-notes.md"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo/app/lib/src/update" "$work/repo/.github/workflows" "$work/api"

# Public keys for the tests only: 32 bytes of one value each.
bytes() { head -c "$1" /dev/zero | tr '\0' "$2" | base64; }
key1=$(bytes 32 '\001')
key2=$(bytes 32 '\002')
zero=$(bytes 32 '\000')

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
keys=app/lib/src/update/update_keys.dart
# set_keys <in use> <spare>
set_keys() {
  printf "// A header.\n\n/// The keys.\nconst String updateKeyInUse = '%s';\nconst String updateKeySpare = '%s';\n" "$1" "$2" > "$keys"
}
set_keys "$key1" "$key2"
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
# Build numbers only rise, across versions.
reset; echo '[{"tag_name":"v0.1.0-build10"}]' > "$work/api/releases"
expect 'a higher build released' 1 'not higher than v0.1.0-build10'
expect 'a higher build released, dry run' 0 'tag=' DRY_RUN=true
reset; echo '[{"ref":"refs/tags/v0.2.0-build1"}]' > "$work/api/refs"
expect 'the same build of another version' 1 'not higher than v0.2.0-build1'
reset; echo '[{"ref":"refs/tags/v0.0.9-build3"}]' > "$work/api/refs"
expect 'a higher build of a lower version, tag only' 1 'not higher than v0.0.9-build3'
reset; echo '[{"tag_name":"v9.9.9-build0002"}]' > "$work/api/releases"
expect 'leading zeros are not octal or text' 1 'not higher than v9.9.9-build0002'
reset; echo '[{"tag_name":"v0.0.9-build0"},{"tag_name":"v2-notes"},{"tag_name":"nightly-build7"}]' > "$work/api/releases"
expect 'lower builds and other names' 0 'tag=v0.1.0-build1'
reset; echo '[{"tag_name":"v1.0.0-build99999999999999999999"}]' > "$work/api/releases"
expect 'a build number too long to compare' 1 'too long'
reset; rm "$work/api/refs"
expect 'tags cannot be read' 1 ''
reset; echo '[{"ref":"refs/tags/v0.1.0-build1"}]' > "$work/api/refs"
expect 'tag exists' 1 'tag v0.1.0-build1 exists'
# The released commit's own update keys.
# refused <name> <text> <in use> <spare>
refused() { set_keys "$3" "$4"; expect "$1" 1 "$2"; }
reset
expect 'the key in use is passed on' 0 "key_in_use=$key1"
expect 'the spare key is passed on' 0 "key_spare=$key2"
refused 'placeholders' 'in use is not a key' PLACEHOLDER PLACEHOLDER
expect 'placeholders, dry run' 0 'tag=' DRY_RUN=true
refused 'placeholder spare' 'spare update key is not a key' "$key1" PLACEHOLDER
refused 'zero key in use' 'in use is not a key' "$zero" "$key2"
refused 'zero spare' 'spare update key is not a key' "$key1" "$zero"
refused 'the same key twice' 'are the same' "$key1" "$key1"
refused '31 bytes' 'in use is not a key' "$(bytes 31 '\001')" "$key2"
refused '33 bytes' 'in use is not a key' "$(bytes 33 '\001')" "$key2"
refused 'not base64' 'in use is not a key' 'not a key, but forty-four characters long..=' "$key2"
refused 'spare bits set' 'in use is not a key' "${key1%??}F=" "$key2"
set_keys "$key1" "$key2"; sed -i 's/$/\r/' "$keys"
expect 'CRLF keys file' 0 "key_spare=$key2"
{ echo '/*'; set_keys "$key1" "$key2"; cat "$keys"; echo '*/'; echo "const String updateKeyInUse ="; echo "    'PLACEHOLDER';"; } > "$work/odd"
cp "$work/odd" "$keys"
expect 'keys in a block comment' 1 'exactly the two key lines'
set_keys "$key1" "$key2"; echo "const String updateKeyInUse = '$key1';" >> "$keys"
expect 'a third line' 1 'exactly the two key lines'
rm "$keys"
expect 'no keys file' 1 'no app/lib/src/update/update_keys.dart'
set_keys "$key1" "$key2"
out=$(env PATH="$work/bin:$PATH" API="$work/api" REPO=o/r COMMIT="$sha" DRY_RUN=true bash "$script" 2> /dev/null)
if [ $? -eq 0 ] && ! grep -q '^key_' <<< "$out"; then echo 'ok   a dry run passes no keys on'; else echo "FAIL a dry run passes no keys on: '$out'"; failed=1; fi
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
mac="Noted-macos-$v.zip"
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
for f in "$mac" "$apk"; do
  lacks "windows: no sum of $f" files/SHA256SUMS.txt "$f"
  lacks "windows: nothing of $f in the notes" notes.md "$f"
done
holds 'the sums are in the notes' notes.md "  $setup_exe"
holds 'the notes name the commit' notes.md "$sha"
files 'all: four files' 0 'Wrote' all "$setup_exe" "$zip" "$mac" "$apk"
for f in "$setup_exe" "$zip" "$mac" "$apk"; do
  holds "all: the sum of $f" files/SHA256SUMS.txt "  $f"
  holds "all: a row for $f" notes.md "| \`$f\`"
done
files 'windows: a file missing' 1 'not the ones asked for' windows "$setup_exe"
files 'all: a file missing' 1 'not the ones asked for' all "$setup_exe" "$zip" "$mac"
files 'windows: an extra file' 1 'not the ones asked for' windows "$setup_exe" "$zip" "$apk"
files 'all: an extra file' 1 'not the ones asked for' all "$setup_exe" "$zip" "$mac" "$apk" notes.txt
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
job() { tr -d '\r' < "$workflow" | awk -v id="  $1:" '$0 == id { on = 1; next } /^  [a-z-]+:$/ { on = 0 } on'; }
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
says 'no draft in a dry run' draft '!inputs.dry_run &&'
says 'a draft only from main' draft "github.ref == 'refs/heads/main'"
says 'macOS names the commit' macos 'release_commit.sh'
says 'Android names the commit' android 'release_commit.sh'
# holds_true <name> <command ...>
holds_true() {
  local name=$1
  shift
  if "$@" > /dev/null 2>&1; then echo "ok   $name"; else echo "FAIL $name"; failed=1; fi
}
# count <text>: lines of release.yml, comments left out, that have it.
count() { tr -d '\r' < "$workflow" | grep -v '^ *#' | grep -cF -- "$1"; }
# never <name> <job> <pattern>: the job exists and no line of it matches.
never() {
  local text
  text=$(job "$2" | grep -v '^ *#')
  if [ -n "$text" ] && ! grep -qE -- "$3" <<< "$text"; then echo "ok   $1"; else echo "FAIL $1: the $2 job is missing or has '$3'"; failed=1; fi
}

holds_true 'two jobs can write' test "$(count ': write')" = 2
says 'the draft job can write' draft 'contents: write'
says 'the publish job can write' publish 'contents: write'
says 'the draft job repeats the number check' draft 'release_number.sh'
says 'no draft without a signed update file' draft "needs.sign.result == 'success'"
says 'the draft takes the signed update file' draft 'name: Noted-update-file'
for f in noted-update.json noted-update.json.sig; do
  says "the draft uploads $f" draft "update/$f"
done
says 'check passes the key in use on' check 'key_in_use: ${{ steps.check.outputs.key_in_use }}'
says 'check passes the spare on' check 'key_spare: ${{ steps.check.outputs.key_spare }}'

for j in tool sign-dry sign publish; do
  says "a left out job does not skip $j" "$j" '!cancelled() &&'
  says "$j needs the check" "$j" "needs.check.result == 'success'"
done
says 'the tool is compiled after every build' tool 'needs: [check, collect]'
says 'the tool needs collect' tool "needs.collect.result == 'success'"
says 'the tool keeps to the lock file' tool 'flutter pub get --enforce-lockfile'
says 'the tool is built from the workflow commit' tool 'ref: ${{ github.workflow_sha }}'
says 'the signing steps are tested' tool 'release_sign_test.sh'
never 'the tool is compiled without secrets' tool 'secrets\.|environment:'
never 'the tool is compiled without a cache' tool 'cache: true'
for j in sign-dry sign; do
  says "$j needs collect" "$j" "needs.collect.result == 'success'"
  says "$j needs the tool" "$j" "needs.tool.result == 'success'"
  says "$j uploads the update file" "$j" 'name: Noted-update-file'
  never "$j: no checkout, cache, package fetch or script" "$j" 'checkout|cache|pub get|\.github/'
  holds_true "$j: only GitHub's artifact actions" test -z "$(job "$j" | grep 'uses:' | grep -vE 'actions/(up|down)load-artifact@v4$')"
done
says 'the dry signing only in a dry run' sign-dry '&& inputs.dry_run }}'
never 'the dry signing names no environment or secret' sign-dry 'environment:|secrets\.'
says 'signing never in a dry run' sign '!inputs.dry_run &&'
says 'signing only by hand' sign "github.event_name == 'workflow_dispatch'"
says 'signing only from main' sign "github.ref == 'refs/heads/main'"
says 'signing in its environment' sign 'environment: release-signing'
holds_true 'one environment' test "$(count 'environment:')" = 1
holds_true 'the secret is named once' test "$(count 'secrets.')" = 1
says 'the secret goes to the signing step' sign 'UPDATE_SIGNING_KEY: ${{ secrets.UPDATE_SIGNING_KEY }}'
holds_true 'no job inherits secrets' test "$(count 'secrets: inherit')" = 0

says 'publishing is asked for' publish 'inputs.publish &&'
says 'publishing never in a dry run' publish '!inputs.dry_run &&'
says 'publishing only by hand' publish "github.event_name == 'workflow_dispatch'"
says 'publishing only from main' publish "github.ref == 'refs/heads/main'"
says 'publishing only after the draft' publish "needs.draft.result == 'success'"
says 'publishing checks first' publish 'release_publish.sh'
holds_true 'publishing is off by default' grep -qE 'default: false' <(tr -d '\r' < "$workflow" | awk '/^      publish:$/ { on = 1; next } /^      [a-z_]+:$|^[a-z]/ { on = 0 } on')

# release_publish.sh, with a stand-in gh and signing tool.
pub="$work/pub"
cat > "$work/bin/tool" <<'TOOL'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$PUB/tool-args"
[ -z "${TOOL_FAILS:-}" ] || { echo 'update_sign: the app refuses it: wrongSignature' >&2; exit 1; }
echo "The app accepts Noted-setup-$VERSION.exe, commit ${SIGNED:-$COMMIT}."
TOOL
mkdir -p "$work/pubbin"
cat > "$work/pubbin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$PUB/calls"
case "$1 $2" in
  'release view') echo "${IS_DRAFT:-true}" ;;
  'release download') cp "$PUB"/draft/* "$5" ;;
  'release edit') ;;
  *) echo "unexpected call: $*" >&2; exit 9 ;;
esac
GH
chmod +x "$work/bin/tool" "$work/pubbin/gh"
draft_files() {
  rm -rf "$pub"
  mkdir -p "$pub/draft"
  local f
  for f in "$setup_exe" "$zip"; do echo "$f" > "$pub/draft/$f"; done
  env -C "$pub/draft" sha256sum "$setup_exe" "$zip" > "$pub/draft/SHA256SUMS.txt"
  cp "$pub/draft/SHA256SUMS.txt" "$pub/sums"
  echo '{}' > "$pub/draft/noted-update.json"
  echo 'sig' > "$pub/draft/noted-update.json.sig"
}
# publishes <name> <exit> <text> [VAR=value ...]; a refusal must not edit.
publishes() {
  local name=$1 want=$2 text=$3
  shift 3
  : > "$pub/calls"
  check "$name" "$want" "$text" env PATH="$work/pubbin:$PATH" PUB="$pub" TAG="v$v" VERSION="$v" COMMIT="$sha" \
    KEY_IN_USE="$key1" KEY_SPARE="$key2" TOOL="$work/bin/tool" SUMS="$pub/sums" "$@" bash "$publish"
  local edits
  edits=$(grep -c '^release edit' "$pub/calls")
  holds_true "$name: published $((want == 0)) times" test "$edits" = "$((want == 0))"
}
draft_files; publishes 'publish a good draft' 0 'Published'
holds_true 'only the draft flag changes' grep -qxF "release edit v$v --draft=false" "$pub/calls"
holds_true 'both keys are checked against' test "$(tail -n 2 "$pub/tool-args")" = "$key1
$key2"
draft_files; publishes 'not a draft' 1 'not a draft' IS_DRAFT=false
draft_files; echo x >> "$pub/draft/$zip"; publishes 'a changed file' 1 'sums'
draft_files; echo x >> "$pub/draft/$zip"; env -C "$pub/draft" sha256sum "$setup_exe" "$zip" > "$pub/draft/SHA256SUMS.txt"
publishes 'a changed file with its sums' 1 'not the run'
draft_files; rm "$pub/draft/noted-update.json.sig"; publishes 'no signature' 1 'not the ones'
draft_files; echo x > "$pub/draft/extra.exe"; publishes 'an extra file in the draft' 1 'not the ones'
draft_files; publishes 'the app refuses the update file' 1 'wrongSignature' TOOL_FAILS=1
draft_files; publishes 'signed for another commit' 1 'another commit' SIGNED=0123456789012345678901234567890123456789

[ "$failed" -eq 0 ] && echo 'All passed.'
exit "$failed"
