#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds the image of noted_connector and runs the scripted client
# (packages/noted_connector/test/container_client.dart) against it, with no network:
# the client and a fake Microsoft share the connector's loopback, where the names of
# Microsoft's servers lead. For ci.yml's `connector-container` job; needs Docker, dart
# and openssl, from the root of the repository. Nothing is published.

set -euo pipefail

IMAGE=noted_connector:test
NAME=noted-connector-test
VOLUME=noted-connector-test
MAX_IMAGE_MIB=40
WORK=$(mktemp -d)
# The client is run in the image the connector is built in.
DART=$(sed -n 's/\r$//; s/^FROM \(dart:[^ ]*\) AS build$/\1/p' packages/noted_connector/Dockerfile)

fail() {
  echo "::error title=Container::$1"
  docker logs "$NAME" 2>&1 | tail -n 50 || true
  exit 1
}

clean() {
  docker rm -f "$NAME" > /dev/null 2>&1 || true
  docker volume rm -f "$VOLUME" > /dev/null 2>&1 || true
}
trap clean EXIT
clean

[ -n "$DART" ] || fail "No base image in the Dockerfile."

echo "== build"
docker build --platform linux/amd64 -f packages/noted_connector/Dockerfile -t "$IMAGE" .
bytes=$(docker image inspect -f '{{.Size}}' "$IMAGE")
echo "NOTED_IMAGE_MIB=$((bytes / 1048576))"
[ "$bytes" -le $((MAX_IMAGE_MIB * 1048576)) ] || fail "The image is over $MAX_IMAGE_MIB MiB."
[ "$(docker image inspect -f '{{.Config.User}}' "$IMAGE")" = 10001:10001 ] || fail "The image doesn't run as 10001."

echo "== the image's certificates"
# Dart on Linux takes its roots from the first bundle it finds, this one, and then reads
# nothing beside it. What checks the real Microsoft must be there; the test's CA is added
# to it below.
BUNDLE=/etc/ssl/certs/ca-certificates.crt
docker create --name "$NAME" "$IMAGE" > /dev/null
docker cp "$NAME:$BUNDLE" "$WORK/image.crt" || fail "The image has no $BUNDLE."
docker rm -v "$NAME" > /dev/null
roots=$(grep -c 'BEGIN CERTIFICATE' "$WORK/image.crt" || true)
echo "Roots in the image: $roots"
[ "$roots" -ge 50 ] || fail "$BUNDLE of the image holds $roots certificates."
case $(stat -c %a "$WORK/image.crt") in *[4-7]) ;; *) fail "User 10001 can't read $BUNDLE." ;; esac

echo "== certificates"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$WORK/ca.key" -out "$WORK/ca.crt" -subj "/CN=Noted test" 2> /dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$WORK/tls.key" -out "$WORK/tls.csr" -subj "/CN=graph.microsoft.com" 2> /dev/null
printf 'subjectAltName=DNS:graph.microsoft.com,DNS:login.microsoftonline.com\n' > "$WORK/names"
openssl x509 -req -in "$WORK/tls.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial -days 2 -extfile "$WORK/names" -out "$WORK/tls.crt" 2> /dev/null
{ cat "$WORK/image.crt"; echo; cat "$WORK/ca.crt"; } > "$WORK/bundle.crt"
chmod 755 "$WORK"
chmod 644 "$WORK"/*

echo "== client"
dart compile exe packages/noted_connector/test/container_client.dart -o "$WORK/container_client"

# As docs/mcp.md says to run it, but with no network and one more certificate among
# those of the image.
LIMITS=(--network none --read-only --cap-drop ALL --security-opt no-new-privileges -v "$VOLUME:/data")
SERVE=(--data-dir /data --storage onedrive --onedrive-filing --public-origin https://noted.example.com --listen 0.0.0.0)

echo "== init"
docker run --rm "${LIMITS[@]}" "$IMAGE" init --data-dir /data > "$WORK/owner.key" || fail "init failed."
[ "$(wc -l < "$WORK/owner.key")" = 1 ] || fail "init didn't print one line."
if docker run --rm "${LIMITS[@]}" "$IMAGE" init --data-dir /data > /dev/null; then fail "A second init was not refused."; fi
docker run --rm --network none -v "$VOLUME:/data:ro" "$DART" sh -c 'stat -c "%u %a" /data; find /data -type f -exec stat -c "%u %a" {} +' > "$WORK/rights"
[ "$(head -n 1 "$WORK/rights")" = '10001 700' ] || fail "The data folder is '$(head -n 1 "$WORK/rights")'."
if tail -n +2 "$WORK/rights" | grep -v '^10001 600$'; then fail "A file of the data folder has other rights."; fi

echo "== start"
docker run -d --name "$NAME" "${LIMITS[@]}" --memory 512m --stop-timeout 30 \
  --add-host graph.microsoft.com:127.0.0.1 --add-host login.microsoftonline.com:127.0.0.1 \
  -v "$WORK/bundle.crt:$BUNDLE:ro" -e NOTED_MS_CLIENT_ID=test-app \
  "$IMAGE" "${SERVE[@]}" > /dev/null

healthy() {
  for _ in $(seq 1 60); do
    case $(docker inspect -f '{{.State.Status}} {{.State.Health.Status}}' "$NAME") in
      'running healthy') return 0 ;;
      running*) sleep 1 ;;
      *) break ;;
    esac
  done
  fail "The server isn't healthy."
}
healthy

if docker run --rm "${LIMITS[@]}" "$IMAGE" "${SERVE[@]}" 2> "$WORK/second"; then fail "A second server on the same volume was not refused."; fi
grep -q 'in use' "$WORK/second" || fail "The second server said: $(cat "$WORK/second")"

client() {
  timeout 180 docker run --rm --network "container:$NAME" -v "$WORK:/work" "$DART" /work/container_client "$@"
}

docker logs "$NAME" 2>&1 | grep 'filing to inboxes on' || fail "Filing isn't on."

echo "== an empty setup to a read and a filing"
client setup /work/tls.crt /work/tls.key /work/owner.key /work/token | tee "$WORK/setup.log" || fail "The client failed."
grep -qx 'hosts: graph.microsoft.com login.microsoftonline.com' "$WORK/setup.log" || fail "Other hosts were asked."
grep -qx 'ok: the inbox on OneDrive holds the entry once (1)' "$WORK/setup.log" || fail "Nothing was filed."
echo "NOTED_MEMORY=$(docker stats --no-stream --format '{{.MemUsage}}' "$NAME")"

stop() {
  local since=$SECONDS
  docker stop "$NAME" > /dev/null
  [ "$(docker inspect -f '{{.State.ExitCode}}' "$NAME")" = 0 ] || fail "SIGTERM ended the server with $(docker inspect -f '{{.State.ExitCode}}' "$NAME")."
  echo "Stopped in $((SECONDS - since)) s"
}

echo "== stop, start, read with OneDrive out of reach"
stop
docker start "$NAME" > /dev/null
healthy
client offline /work/token || fail "The client failed after the restart."
stop

if docker logs "$NAME" 2>&1 | grep -F -f <(cat "$WORK/owner.key" "$WORK/token"; echo; echo device-secret; echo refresh-); then fail "The log has a secret."; fi
if docker logs "$NAME" 2>&1 | grep -i 'tram\|tempauth'; then fail "The log has a filed text or an upload address."; fi
echo "NOTED_CONTAINER_OK"
