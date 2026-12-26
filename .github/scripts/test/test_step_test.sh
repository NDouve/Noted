#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Run with: bash .github/scripts/test/test_step_test.sh
# Runs the Test step of ci.yml, as packages-1 of one shard, on a made-up
# repository with a fake flutter: with no time left every package is "Not run"
# and the step fails; with time and passing packages it succeeds.
set -uo pipefail

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# A path that both bash and dart read.
win() { if command -v cygpath > /dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
work=$(win "$tmp")

mkdir -p "$tmp/repo/.github" "$tmp/repo/packages/a/test" "$tmp/repo/packages/b/test" "$tmp/bin"
cp -r .github/scripts "$tmp/repo/.github/"
echo '[]' > "$tmp/repo/.github/quarantine.json"

# The step's script: the lines of its `run: |` block.
tr -d '\r' < .github/workflows/ci.yml | awk '
  /^      - name: / { step = ($0 == "      - name: Test") ; body = 0; next }
  step && /^        run: \|$/ { body = 1; next }
  body && length($0) && !/^          / { body = 0; step = 0 }
  body { print substr($0, 11) }
' | sed 's/\${{ matrix\.shard }}/packages-1/g' > "$tmp/step.sh"

cat > "$tmp/bin/flutter" <<'FAKE'
#!/bin/sh
for a in "$@"; do
  case "$a" in json:*) echo '{"type":"done","success":true,"time":1}' > "${a#json:}" ;; esac
done
echo '00:01 +1: All tests passed!'
FAKE
# Never the machine's own processes.
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/pkill"
cp "$tmp/bin/pkill" "$tmp/bin/taskkill"
chmod +x "$tmp/bin/"*

failures=0
check() { if ! eval "$1"; then echo "FAILED: $2" >&2; failures=$((failures + 1)); fi; }

# $1: minutes since the job began.
run_step() {
  (cd "$tmp/repo" && PATH="$tmp/bin:$PATH" GITHUB_WORKSPACE="$work/repo" RUNNER_TEMP="$work" \
    GITHUB_STEP_SUMMARY="$work/summary.md" APP_SHARDS=1 PACKAGE_SHARDS=1 \
    JOB_START=$(($(date +%s) - $1 * 60)) \
    bash --noprofile --norc -eo pipefail "$work/step.sh" > "$tmp/out.txt" 2>&1)
  code=$?
}

check '[ -s "$tmp/step.sh" ]' 'ci.yml has a Test step'

run_step 40
check '[ "$code" -eq 1 ]' "no time left fails the step (exit $code)"
check 'grep -q "::error title=Not run: packages/a::" "$tmp/out.txt"' 'the first package is reported'
check 'grep -q "::error title=Not run: packages/b::" "$tmp/out.txt"' 'the second package is reported'
check 'grep -q "::error::Tests failed in: packages/a packages/b" "$tmp/out.txt"' 'both count as failed'
[ "$failures" -eq 0 ] || cat "$tmp/out.txt"

before=$failures
run_step 0
check '[ "$code" -eq 0 ]' "passing packages succeed (exit $code)"
check '! grep -q "::error" "$tmp/out.txt"' 'with no error'
[ "$failures" -eq "$before" ] || cat "$tmp/out.txt"

[ "$failures" -eq 0 ] || exit 1
echo 'test_step_test: ok'
