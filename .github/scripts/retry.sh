#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# Runs a command that downloads, and runs it again while it fails: outside
# servers answer 429 or 5xx for a while. Only for commands that fetch; a build
# or a test is run once.
#
# Usage: retry.sh <command> [argument...]
# RETRY_WAITS: the seconds before each further attempt (default "15 30 60").
# The exit code is the last attempt's.

for wait in ${RETRY_WAITS-15 30 60}; do
  "$@" && exit 0
  echo "::warning title=Download retried::'$*' exited $?; again in ${wait}s."
  sleep "$wait"
done
exec "$@"
