#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# Run with: bash .github/scripts/test/retry_cancelled_mac_test.sh
# Checks .github/scripts/retry_cancelled_mac.sh with a fake gh that answers from
# files, through jq (on the runners, and what gh's --jq implements).

script="$(dirname "$0")/../retry_cancelled_mac.sh"
dir=$(mktemp -d) || exit 1
trap 'rm -rf "$dir"' EXIT
failures=0

check() { # <what> <expected> <actual>
  if [ "$2" != "$3" ]; then
    echo "FAILED: $1: expected '$2', got '$3'" >&2
    failures=$((failures + 1))
  fi
}

cat > "$dir/gh" <<'EOF'
#!/usr/bin/env bash
if [ "$1 $2" = 'run rerun' ]; then echo "$*" >> "$STATE/reruns"; exit; fi
[ "$1" = api ] || exit 9
filter=.
for ((i = 1; i <= $#; i++)); do
  if [ "${!i}" = --jq ]; then i=$((i + 1)); filter=${!i}; fi
done
all="$*"
case "$all" in
  *"/actions/runs/7/jobs?"*) file=jobs ;;
  *"/check-runs/"*"/annotations"*) file=${all#*/check-runs/}; file=annotations-${file%%/*} ;;
  *"/actions/workflows/5/runs"*) file=runs ;;
  *"/branches/"*) file=branch ;;
  *) exit 9 ;;
esac
[ -f "$STATE/$file" ] || exit 1
jq -r "$filter" "$STATE/$file" | tr -d '\r'
EOF
chmod +x "$dir/gh"
export STATE="$dir"

job() { # <id> <name> <conclusion> <runner> <steps>
  printf '{"id":%s,"name":"%s","conclusion":"%s","runner_name":"%s","steps":%s}' "$1" "$2" "$3" "$4" "$5"
}
jobs() { # <job>... ; also: no newer run, the branch at this commit, no annotations to read
  rm -f "$dir"/annotations-* "$dir/reruns"
  (IFS=,; echo "{\"jobs\":[$*]}") > "$dir/jobs"
  echo '{"workflow_runs":[{"id":7}]}' > "$dir/runs"
  echo '{"commit":{"sha":"abc"}}' > "$dir/branch"
}
annotate() { # <job id> <message>...
  local id=$1
  shift
  printf '%s\n' "$@" | jq -R '{message: .}' | jq -s . > "$dir/annotations-$id"
}
run() { # [attempt] ; sets code, out, reruns
  code=0
  out=$(PATH="$dir:$PATH" REPO=o/r RUN_ID=7 RUN_ATTEMPT="${1:-1}" WORKFLOW_ID=5 WORKFLOW_NAME=CI \
    HEAD_BRANCH=lane/x EVENT=push HEAD_SHA=abc CONCLUSION=cancelled bash "$script" 2>&1) || code=$?
  reruns=$(cat "$dir/reruns" 2>/dev/null)
}
refused() { # <what> <part of the output> [exit code]
  check "$1: exit code" "${3:-0}" "$code"
  check "$1: re-runs" '' "$reruns"
  case "$out" in *"$2"*) ;; *) check "$1: output" "$2" "$out" ;; esac
}

# Texts of real jobs.
starved='The job was not acquired by Runner of type hosted even after multiple attempts'
capacity='Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times.'
by_hand='The run was canceled by @someone.'
by_push='Canceling since a higher priority waiting request for ci-CI-refs/heads/lane/x exists'
ok=$(job 1 'Windows release build' success 'GitHub Actions 1' '[{}]')
mac=$(job 2 'macOS release build' cancelled '' '[]')
ios=$(job 3 'iOS build' cancelled '' '[]')

jobs "$ok" "$mac" "$ios"
annotate 2 "$capacity" "$starved"
annotate 3 "$starved"
run
check 'no runner: exit code' 0 "$code"
check 'no runner: re-runs' 'run rerun 7 --failed --repo o/r' "$reruns"

# A manual CI run calls mac-builds.yml: its jobs carry the caller's name first.
jobs "$ok" "$(job 2 'Mac builds / macOS release build' cancelled '' '[]')" \
  "$(job 3 'Mac builds / iOS build' cancelled '' '[]')"
annotate 2 "$starved"
annotate 3 "$starved"
run
check 'called jobs, no runner: re-runs' 'run rerun 7 --failed --repo o/r' "$reruns"

for reason in "$by_hand" "$by_push" "$capacity"; do
  jobs "$ok" "$mac"
  annotate 2 "$reason"
  run
  refused "cancelled with '$reason'" 'not for want of a runner'
done

jobs "$ok" "$mac"
echo '[]' > "$dir/annotations-2"
run
refused 'no annotation' 'not for want of a runner'

jobs "$mac" "$ios"
annotate 2 "$starved"
annotate 3 "$by_hand"
run
refused 'one of two by hand' "Mac job 'iOS build' was cancelled while it waited"

jobs "$ok" "$mac"
run
refused 'annotations that cannot be read' 'could not be read' 1

jobs "$(job 2 'macOS release build' cancelled 'GitHub Actions 5' '[{}]')"
annotate 2 "$starved"
run
refused 'a Mac job that started' 'started then cancelled'

jobs "$mac" "$(job 1 'Windows release build' failure 'GitHub Actions 1' '[{}]')"
annotate 2 "$starved"
run
refused 'another job failed' "Non-Mac job 'Windows release build' ended 'failure'"

jobs "$mac"
annotate 2 "$starved"
echo '{"workflow_runs":[{"id":7},{"id":8}]}' > "$dir/runs"
run
refused 'a newer run' 'superseded'

jobs "$mac"
annotate 2 "$starved"
run 4
refused 'the fourth attempt' 'used up'

[ "$failures" -eq 0 ] || exit 1
echo 'retry_cancelled_mac_test: ok'
