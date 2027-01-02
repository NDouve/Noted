#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# Decides whether a finished run failed only because no Mac runner was free, and
# re-runs its failed jobs if so. For .github/workflows/retry-cancelled-mac.yml,
# which sets the variables: REPO, RUN_ID, RUN_ATTEMPT, WORKFLOW_ID, WORKFLOW_NAME,
# HEAD_BRANCH, EVENT, HEAD_SHA and CONCLUSION (and GH_TOKEN for gh).
# Exits 0 with or without a re-run, and not 0 when GitHub can't be read.

set -euo pipefail
echo "$WORKFLOW_NAME run $RUN_ID, attempt $RUN_ATTEMPT, event $EVENT, conclusion $CONCLUSION"

if [ "$RUN_ATTEMPT" -ge 4 ]; then
  echo "Decision: no retry. Attempt $RUN_ATTEMPT; three automatic retries are used up."
  exit 0
fi

# Jobs of the latest attempt: "id<TAB>name<TAB>conclusion<TAB>runner<TAB>steps"
# per job. "-" stands for no runner, so read never sees an empty
# field (tab is whitespace to read and would collapse it).
jobs=$(gh api --paginate "repos/$REPO/actions/runs/$RUN_ID/jobs?filter=latest" \
  --jq '.jobs[] | [.id, .name, (.conclusion // "none"), ((.runner_name // "") | if . == "" then "-" else . end), (.steps | length)] | @tsv')
echo "Jobs:"
echo "$jobs"

mac_cancelled=0
while IFS=$'\t' read -r id name conclusion runner steps; do
  [ -z "$name" ] && continue
  case "$conclusion" in
    success|skipped|neutral) continue ;;
  esac
  case "$name" in
    # The last two: called by a CI run by hand, named "<caller> / <job>".
    macOS*|iOS*|*' / macOS'*|*' / iOS'*)
      if [ "$conclusion" = "cancelled" ]; then
        # A timeout, a hand cancel and a newer push also end cancelled. Only
        # GitHub's annotation says that no runner took the job; its check run
        # has the job's id.
        if [ "$runner" != "-" ] || [ "${steps:-0}" -ne 0 ]; then
          echo "Decision: no retry. Mac job '$name' started then cancelled (runner '$runner', $steps steps): not a runner shortage."
          exit 0
        fi
        if ! starved=$(gh api "repos/$REPO/check-runs/$id/annotations?per_page=100" \
          --jq '[.[] | select((.message // "") | startswith("The job was not acquired by Runner"))] | length'); then
          echo "::error title=Mac retry::No retry. The annotations of Mac job '$name' could not be read."
          exit 1
        fi
        if [ "${starved:-0}" -eq 0 ]; then
          echo "Decision: no retry. Mac job '$name' was cancelled while it waited, not for want of a runner."
          exit 0
        fi
        mac_cancelled=$((mac_cancelled + 1))
      else
        echo "Decision: no retry. Mac job '$name' ended '$conclusion', not cancelled."
        exit 0
      fi
      ;;
    *)
      echo "Decision: no retry. Non-Mac job '$name' ended '$conclusion'."
      exit 0
      ;;
  esac
done <<< "$jobs"

if [ "$mac_cancelled" -eq 0 ]; then
  echo "Decision: no retry. No cancelled Mac job found."
  exit 0
fi

# Superseded: the workflow's concurrency group cancels an older run
# when a newer one starts on the same branch or pull request, whatever
# the event (push and workflow_dispatch share the group). If a newer
# run of the same workflow exists on this branch, this one was
# replaced, not starved of runners. On main every commit has its own
# group and nothing is cancelled by a newer run, so the check is
# skipped there.
newer=0
if [ "$HEAD_BRANCH" != "main" ]; then
  newer=$(gh api -X GET "repos/$REPO/actions/workflows/$WORKFLOW_ID/runs" \
    -f branch="$HEAD_BRANCH" -F per_page=30 \
    --jq "[.workflow_runs[] | select(.id > $RUN_ID)] | length")
fi
if [ "$newer" -gt 0 ]; then
  echo "Decision: no retry. $newer newer $WORKFLOW_NAME run(s) exist on this branch; this run was superseded."
  exit 0
fi

# Same on main: an older commit's run still matters there, so only
# other branches are checked for a moved head.
branch_sha=$HEAD_SHA
if [ "$HEAD_BRANCH" != "main" ]; then
  branch_sha=$(gh api "repos/$REPO/branches/$HEAD_BRANCH" --jq .commit.sha || echo "")
fi
if [ "$branch_sha" != "$HEAD_SHA" ]; then
  echo "Decision: no retry. Run is for $HEAD_SHA but the branch head is '$branch_sha'."
  exit 0
fi

# Note: a re-run made with GITHUB_TOKEN may not trigger workflow_run
# again, so in practice the cap may be one automatic retry.
echo "Decision: re-run. $mac_cancelled Mac job(s) cancelled, nothing else unsuccessful, not superseded."
gh run rerun "$RUN_ID" --failed --repo "$REPO"
