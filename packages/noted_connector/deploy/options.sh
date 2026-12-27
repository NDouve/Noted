# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
# shellcheck shell=sh
# shellcheck disable=SC2034,SC2086

# Every container `noted` starts, with its options. This is the one place that has
# them; docs/mcp.md shows the server's. It is sourced, with the settings set.

# The label of all that is made here; its value is the installation's id.
LABEL=org.noted.connector
# What a container was made with, to see when it has to be made anew.
MADE=org.noted.connector.made

SERVER=noted
NEXT=noted-next
TUNNEL=noted-tunnel

# cloudflared 2026.12.2 (Apache-2.0). The digest is what counts.
TUNNEL_IMAGE=cloudflare/cloudflared:2026.12.2@sha256:1984c699f48667554b8249e4f4953bf3d217ec20a9f6974a3770fb79712087e4
# The user it runs as, who alone may read the token.
TUNNEL_USER=65532:65532
TUNNEL_READY=20241

LIMITS='--cap-drop ALL --security-opt no-new-privileges --memory 512m'
LOGS='--log-driver json-file --log-opt max-size=10m --log-opt max-file=3'

# The server as the container $1. The other arguments are options for `docker run`.
run_server() {
  _name=$1
  shift
  set -- --name "$_name" "$@" --stop-timeout 30 --read-only $LIMITS $LOGS \
    -v "$VOLUME:/data" -e "NOTED_MS_CLIENT_ID=$CLIENT_ID" \
    "$IMAGE" --data-dir /data --storage onedrive --public-origin "$ORIGIN" --listen 0.0.0.0
  # For the account the probe passed for, and for none without a pass.
  { [ "$FILING" = on ] && [ -n "$PASSED" ]; } && set -- "$@" --onedrive-filing --onedrive-filing-account "$PASSED"
  docker run -d "$@"
}

# The server that is used, on this computer's loopback only. $1 is what it is made with.
run_live_server() {
  run_server "$SERVER" --restart unless-stopped -p "127.0.0.1:$PORT:8787" \
    --network "$NETWORK" --label "$LABEL=$ID" --label "$MADE=$1"
}

# A server that is tried: no port, no way to it from the tunnel, not back after a restart.
run_next_server() {
  run_server "$NEXT" --restart no --network none --label "$LABEL=$ID"
}

# `init` or `replace-owner`, which prints the owner key. Docker keeps no log of it.
run_owner_command() {
  docker run --rm --log-driver none --read-only $LIMITS --network none \
    --label "$LABEL=$ID" -v "$VOLUME:/data" "$IMAGE" "$1" --data-dir /data
}

# $1 is what it is made with.
run_tunnel() {
  docker run -d --name "$TUNNEL" --restart unless-stopped --read-only $LIMITS $LOGS \
    --network "$NETWORK" --label "$LABEL=$ID" --label "$MADE=$1" -v "$TUNNEL_VOLUME:/token:ro" \
    "$TUNNEL_IMAGE" tunnel --metrics "0.0.0.0:$TUNNEL_READY" run --token-file /token/token
}

# Something that ends by itself, in the tools' image: $1 is more options for
# `docker run`, none with a space in it, and the rest is what to run.
run_tool() {
  _more=$1
  shift
  docker run --rm --init --log-driver none $LIMITS --label "$LABEL=$ID" $_more "$TOOLS" "$@"
}
