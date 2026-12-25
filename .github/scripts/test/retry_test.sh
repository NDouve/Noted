#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# Run with: bash .github/scripts/test/retry_test.sh
# Checks .github/scripts/retry.sh. A shell script, because `bash` started from
# Dart on a Windows runner is not the one the workflow steps use.

retry="$(dirname "$0")/../retry.sh"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
failures=0

check() { # <what> <expected> <actual>
  if [ "$2" != "$3" ]; then
    echo "FAILED: $1: expected '$2', got '$3'" >&2
    failures=$((failures + 1))
  fi
}

# Fails with exit code $2 until its $1th call, keeping the arguments it got.
cat > "$dir/flaky" <<'EOF'
#!/usr/bin/env bash
calls=$(($(cat "$STATE/calls" 2>/dev/null || echo 0) + 1))
echo "$calls" > "$STATE/calls"
passes=$1 code=$2
shift 2
printf '[%s]' "$@" > "$STATE/args"
[ "$calls" -ge "$passes" ] || exit "$code"
EOF
chmod +x "$dir/flaky"
export STATE="$dir"

run() { # <passes on call> <RETRY_WAITS> ; sets code, calls, out
  rm -f "$dir/calls"
  code=0
  out=$(RETRY_WAITS="$2" bash "$retry" "$dir/flaky" "$1" 7 'two words' last) || code=$?
  calls=$(cat "$dir/calls")
}

run 1 '0 0'
check 'a first success: exit code' 0 "$code"
check 'a first success: calls' 1 "$calls"
check 'a first success: output' '' "$out"

run 3 '0 0'
check 'a late success: exit code' 0 "$code"
check 'a late success: calls' 3 "$calls"
check 'a late success: warnings' 2 "$(printf '%s\n' "$out" | grep -c '^::warning .*exited 7;')"
check 'the arguments' '[two words][last]' "$(cat "$dir/args")"

run 9 '0 0'
check 'always failing: the last exit code' 7 "$code"
check 'always failing: one call more than waits' 3 "$calls"

# The waits are the ones slept, in order.
cat > "$dir/sleep" <<'EOF'
#!/usr/bin/env bash
echo "$1" >> "$STATE/slept"
EOF
chmod +x "$dir/sleep"
rm -f "$dir/calls" "$dir/slept"
(unset RETRY_WAITS; PATH="$dir:$PATH" bash "$retry" "$dir/flaky" 9 7 > /dev/null)
check 'the default waits' '15 30 60' "$(tr '\n' ' ' < "$dir/slept" | sed 's/ $//')"

[ "$failures" -eq 0 ] || exit 1
echo 'retry_test: ok'
