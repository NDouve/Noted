#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# One life of an installation of deploy/noted with a real Docker: each function real_*
# goes on from the one before. Microsoft, the people and Cloudflare's program are
# test/deploy_client.dart; nothing leaves this computer but what the two builds fetch.
# For ci.yml's `connector-deploy` job; needs Docker, dart and openssl. It takes the names
# "noted", "noted-next" and "noted-tunnel", which must be free, and restarts Docker, so
# nothing else may run in it. All it makes has the label $MINE, and it removes nothing
# else. From the root of the repository.

set -Eeuo pipefail
umask 022

ORIGIN=https://noted.example.com
APP=11111111-2222-3333-4444-555555555555
WRONG_APP=99999999-2222-3333-4444-555555555555
# Of the form of a real one; it is nobody's.
TOKEN=$(printf '{"a":"00000000000000000000000000000000","t":"00000000-0000-0000-0000-000000000001","s":"ZmFrZS10dW5uZWwtdG9rZW4tb2YtYS10ZXN0"}' | base64 -w 0)
# This run, in the names and the label of what it makes.
RUN=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
MINE=org.noted.test=$RUN
OTHERS=org.noted.test.others=$RUN
WORLD=noted-world-$RUN
WORLD_IMAGE=noted-world:$RUN
TAKER=noted-taker-$RUN
REAL_TUNNEL=noted-cloudflared-$RUN
WORK=$(mktemp -d)
REPO=$WORK/repo
DEPLOY=$REPO/packages/noted_connector/deploy
STATE=$WORK/home/.local/state/noted-connector
DOCKER=$(command -v docker)
DART=$(sed -n 's/\r$//; s/^FROM \(dart:[^ ]*\) AS build$/\1/p' packages/noted_connector/Dockerfile)
STAND_IN=
NOW=setup
SAMPLER=
MOUNTED=

fail() {
  echo "::error title=deploy/noted::$NOW: $1"
  for c in noted noted-next noted-tunnel "$WORLD"; do
    echo "--- $c"
    docker logs "$c" 2>&1 | tail -n 20 || true
  done
  exit 1
}
trap 'fail "line $LINENO"' ERR

clean() { # label
  for c in $(docker ps -aq --filter "label=$1"); do docker rm -f "$c" > /dev/null 2>&1 || true; done
  for v in $(docker volume ls -q --filter "label=$1"); do docker volume rm "$v" > /dev/null 2>&1 || true; done
  for n in $(docker network ls -q --filter "label=$1"); do docker network rm "$n" > /dev/null 2>&1 || true; done
  for i in $(docker image ls -q --filter "label=$1" | sort -u); do docker image rm -f "$i" > /dev/null 2>&1 || true; done
}
finish() {
  [ -z "$SAMPLER" ] || kill "$SAMPLER" 2> /dev/null || true
  [ -z "$MOUNTED" ] || sudo umount "$MOUNTED" || true
  clean "$MINE"
  clean "$OTHERS"
}

setting() { sed -n "s/^$1=//p" "$STATE/deployment"; }

# Everything a secret could show in, as it is now.
collect() {
  local all
  {
    all=$(docker ps -aq --filter "label=$MINE")
    # shellcheck disable=SC2086
    [ -z "$all" ] || docker inspect $all
    for c in noted noted-tunnel; do docker logs "$c" 2>&1 || true; done
    cat "$STATE/deployment" 2> /dev/null || true
  } >> "$WORK/seen"
}

# Runs deploy/noted, which must end with $1. What it says is in $WORK/out, without the
# owner key, which goes to $WORK/owner.key. IN is a file for its input.
IN=/dev/null
noted() {
  local want=$1 code=0
  shift
  echo "\$ deploy/noted $*"
  HOME=$WORK/home PATH=$WORK/bin:$PATH STAND_IN=$STAND_IN "$DEPLOY/noted" "$@" < "$IN" > "$WORK/raw" 2>&1 || code=$?
  sed -n '/^The owner key, shown only now/{n;p;}' "$WORK/raw" > "$WORK/new.key"
  if [ -s "$WORK/new.key" ]; then
    mv "$WORK/new.key" "$WORK/owner.key"
    cat "$WORK/owner.key" >> "$WORK/secrets"
  fi
  sed '/^The owner key, shown only now/{n;s/.*/(the key)/;}' "$WORK/raw" > "$WORK/out"
  sed 's/^/    /' "$WORK/out"
  cat "$WORK/out" >> "$WORK/seen"
  collect
  [ "$code" = "$want" ] || fail "\"$*\" ended with $code, not $want"
}
says() { grep -qF -e "$1" "$WORK/out" || fail "it didn't say: $1"; }

# Has the world do a step. A secret for it is in the file $1, or in none.
world() {
  local secret=$1
  shift
  docker exec -i "$WORLD" /deploy_client "do" "$@" < "$secret" || fail "the step $*"
}
start_world() {
  docker rm -f "$WORLD" > /dev/null 2>&1 || true
  docker run -d --name "$WORLD" --label "$MINE" --restart unless-stopped --network "noted-$(setting id)" \
    --network-alias graph.microsoft.com --network-alias login.microsoftonline.com \
    "$WORLD_IMAGE" world "$APP" > /dev/null
  wait_for 'The world is there.' docker logs "$WORLD"
}
wait_for() { # text, command...
  local text=$1 n
  shift
  for n in $(seq 1 60); do
    if "$@" 2>&1 | grep -F -e "$text" > /dev/null; then return; fi
    sleep 1
  done
  fail "no \"$text\" after $n seconds"
}
health() { docker inspect -f '{{.State.Health.Status}}' "$1"; }
is_healthy() { [ "$(health "$1")" = healthy ]; }
healthy() {
  for _ in $(seq 1 60); do
    if is_healthy noted; then return; fi
    sleep 1
  done
  fail "its health is \"$(health noted)\""
}
reads() { world "$1" read; }
id_of() { docker inspect -f '{{.Id}}' "$1"; }
is_running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2> /dev/null)" = true ]; }
data_volumes() { docker volume ls -q --filter "label=$MINE" --filter name=noted-data- | wc -l; }

# Someone else's, with names like those of this test. They have to be there at the end.
neighbours() {
  printf 'FROM scratch\nLABEL %s\n' "$OTHERS" | docker build -q -t "noted-neighbour:$RUN" - > /dev/null
  for c in noted-world noted-taker noted-cloudflared; do
    docker create --name "$c" "noted-neighbour:$RUN" none > /dev/null || fail "There is a container \"$c\" already."
  done
  docker volume create --label "$OTHERS" noted-cloudflared > /dev/null
  docker volume create --label "$OTHERS" noted-data-neighbour > /dev/null
}
real_neighbours() {
  clean "$MINE"
  for what in "ps -aq" 'volume ls -q' 'network ls -q' 'image ls -q'; do
    # shellcheck disable=SC2086
    [ -z "$(docker $what --filter "label=$MINE")" ] || fail "\"docker $what\" has something of this test"
  done
  for c in noted-world noted-taker noted-cloudflared; do docker rm "$c" > /dev/null || fail "$c is gone"; done
  for v in noted-cloudflared noted-data-neighbour; do
    [ "$(docker volume ls -q --filter "label=$OTHERS" --filter "name=$v")" = "$v" ] || fail "the volume $v is gone"
    docker volume rm "$v" > /dev/null
  done
  docker image rm "noted-neighbour:$RUN" > /dev/null
}

setup() {
  [ -n "$DART" ] || fail 'No base image in the Dockerfile.'
  docker ps -a --format '{{.Names}}' > "$WORK/taken"
  for c in noted noted-next noted-tunnel; do
    # Not this test's: it stays.
    if grep -qx "$c" "$WORK/taken"; then fail "There is a container \"$c\" already."; fi
  done
  [ -z "$(docker ps -q)" ] || fail 'Other containers run, and this test restarts Docker.'
  trap finish EXIT
  neighbours
  mkdir -p "$WORK/home" "$WORK/bin" "$WORK/image"
  chmod 755 "$WORK"
  git archive --format=tar --prefix=repo/ HEAD | tar -xf - -C "$WORK"

  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$WORK/ca.key" -out "$WORK/image/ca.crt" -subj '/CN=Noted test' 2> /dev/null
  for name in tls bad; do
    openssl req -newkey rsa:2048 -nodes -keyout "$WORK/image/$name.key" -out "$WORK/$name.csr" -subj '/CN=noted.example.com' 2> /dev/null
  done
  printf 'subjectAltName=DNS:graph.microsoft.com,DNS:login.microsoftonline.com,DNS:noted.example.com\n' > "$WORK/names"
  openssl x509 -req -in "$WORK/tls.csr" -CA "$WORK/image/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial -days 2 -extfile "$WORK/names" -out "$WORK/image/tls.crt" 2> /dev/null
  # Signed by nobody the connector knows.
  openssl x509 -req -in "$WORK/bad.csr" -signkey "$WORK/image/bad.key" -days 2 -extfile "$WORK/names" -out "$WORK/image/bad.crt" 2> /dev/null
  dart compile exe packages/noted_connector/test/deploy_client.dart -o "$WORK/image/deploy_client" > /dev/null
  printf 'FROM %s\nCOPY deploy_client /deploy_client\nCOPY *.crt *.key /tls/\nRUN chmod 755 /deploy_client /tls && chmod 644 /tls/*\nENTRYPOINT ["/deploy_client"]\n' "$DART" > "$WORK/image/Dockerfile"
  docker build -q --label "$MINE" -t "$WORLD_IMAGE" "$WORK/image"
  docker run --rm --entrypoint cat "$WORLD_IMAGE" /etc/ssl/certs/ca-certificates.crt > "$WORK/bundle.crt"
  { echo; cat "$WORK/image/ca.crt"; } >> "$WORK/bundle.crt"
  chmod 644 "$WORK/bundle.crt"

  # The docker of deploy/noted: the real one, with the test's certificate among those
  # that are trusted, and the stand-in for cloudflared. It notes every call, and what is
  # made has this test's label.
  cat > "$WORK/bin/docker" << END
#!/bin/sh
echo "\$*" >> '$WORK/calls'
case "\$1 \$2" in
  'volume create' | 'network create') what=\$1; shift 2; exec '$DOCKER' "\$what" create --label '$MINE' "\$@" ;;
  'build '*) shift; exec '$DOCKER' build --label '$MINE' "\$@" ;;
  'run '*) shift ;;
  *) exec '$DOCKER' "\$@" ;;
esac
case " \$* " in
  *' cloudflare/cloudflared:'*)
    for a; do
      shift
      case \$a in cloudflare/cloudflared:*) a=$WORLD_IMAGE ;; esac
      set -- "\$@" "\$a"
    done
    exec '$DOCKER' run --label '$MINE' --user 65532:65532 --network-alias noted.example.com -e "STAND_IN=\$STAND_IN" "\$@"
    ;;
esac
[ ! -e '$WORK/slow' ] || sleep 3
exec '$DOCKER' run --label '$MINE' -v '$WORK/bundle.crt:/etc/ssl/certs/ca-certificates.crt:ro' "\$@"
END
  chmod 755 "$WORK/bin/docker"
  : > "$WORK/calls"
  chmod 666 "$WORK/calls"
  printf '%s\n' "$TOKEN" > "$WORK/token"
  printf '%s\ndevice-secret\nrefresh-\ngraph-access-secret\n' "$TOKEN" > "$WORK/secrets"
  (while :; do ps -eo args; sleep 0.2; done >> "$WORK/processes") &
  SAMPLER=$!
}

# What deploy/noted and the fake docker of deploy_test.sh take Docker to say.
real_docker_says() {
  local none=noted-none-$RUN said
  if said=$(docker image inspect "$none" 2>&1); then fail 'an image that isn'\''t there is there'; fi
  case $said in *'No such image'*) ;; *) fail "of an image that isn't there Docker says: $said" ;; esac
  docker run -d --name "$TAKER" --label "$MINE" --health-cmd false --health-interval 1s --health-retries 1 --entrypoint sleep "$WORLD_IMAGE" 600 > /dev/null
  for _ in $(seq 1 30); do
    [ "$(health "$TAKER")" != unhealthy ] || break
    sleep 1
  done
  [ "$(health "$TAKER")" = unhealthy ] || fail 'the health check never failed'
  if is_healthy "$TAKER"; then fail '"unhealthy" counts as healthy'; fi
  docker rm -f "$TAKER" > /dev/null
}

real_install() {
  IN=$WORK/token
  noted 0 install --address "$ORIGIN" --app-id "$WRONG_APP" --proxy tunnel
  IN=/dev/null
  says 'Installed.'
  [ -s "$WORK/owner.key" ] || fail 'no owner key was shown'
  [ "$(docker port noted)" = '8787/tcp -> 127.0.0.1:8787' ] || fail "the port is $(docker port noted)"
  [ -z "$(docker port noted-tunnel)" ] || fail 'the tunnel has a port'
  for c in noted noted-tunnel; do
    [ "$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}} {{.HostConfig.Memory}} {{.HostConfig.LogConfig.Type}}' "$c")" = \
      'unless-stopped true [ALL] 536870912 json-file' ] || fail "$c has other options"
  done
  [ "$(stat -c %a "$STATE") $(stat -c %a "$STATE/deployment")" = '700 600' ] || fail 'others can read the settings'
  noted 0 check
  says 'The connector runs.'
  says 'The connector answers on this computer, at 127.0.0.1:8787.'
  says 'The tunnel is connected to Cloudflare.'
  says "The public address leads to the connector, with a valid certificate: $ORIGIN"
  says "The connector isn't signed in to Microsoft: $ORIGIN/setup"
  says 'Filing is off.'
  start_world
}

real_wrong_app() {
  world "$WORK/owner.key" wrong-app
  noted 0 install --change --app-id "$APP"
  says 'Changed.'
}

real_connect() {
  world "$WORK/owner.key" connect > "$WORK/ai1"
  [ -s "$WORK/ai1" ] || fail 'no token'
  cat "$WORK/ai1" >> "$WORK/secrets"
  reads "$WORK/ai1"
  noted 0 check
  says 'The connector keeps a sign-in to Microsoft.'
}

real_again() {
  local before
  before="$(id_of noted) $(id_of noted-tunnel)"
  noted 0 install
  says 'Already installed. It runs.'
  [ "$before" = "$(id_of noted) $(id_of noted-tunnel)" ] || fail 'the containers were made anew'
  docker restart noted > /dev/null
  healthy
  reads "$WORK/ai1"
}

# Before the probe has passed the AI only reads, and filing can't be switched on.
real_filing_refused() {
  noted 1 filing-on
  says "Filing can't be switched on"
}

# Does what the probe asks a person for.
probe() {
  local want=$1 code=0
  HOME=$WORK/home PATH=$WORK/bin:$PATH "$DEPLOY/noted" probe 'Noted probe' < /dev/null 2>&1 | while IFS= read -r line; do
    printf '%s\n' "$line"
    case $line in
      'Delete '*) world /dev/null delete ;;
      'Rename '*) world /dev/null rename ;;
    esac
  done > "$WORK/out" || code=$?
  sed 's/^/    /' "$WORK/out"
  cat "$WORK/out" >> "$WORK/seen"
  [ "$code" = "$want" ] || fail "the probe ended with $code, not $want"
}

real_probe_other_account() {
  world /dev/null account account-2
  probe 1
  says "This isn't the account the connector is signed in to. Nothing was written."
  says "The probe didn't pass. Filing stays off."
  world /dev/null account account-1
}

real_filing() {
  probe 0
  says 'The probe passed.'
  noted 0 filing-on
  noted 0 check
  says 'Filing is on.'
  healthy
  # As README.md says it: the connection that read until now is given more, and files.
  cat "$WORK/owner.key" "$WORK/ai1" > "$WORK/owner-ai1"
  world "$WORK/owner-ai1" file
  # Another probe ends that before it begins, and one that fails leaves it so.
  world /dev/null account account-2
  probe 1
  world /dev/null account account-1
  says 'Filing is off now.'
  if docker inspect -f '{{.Config.Cmd}}' noted | grep -e --onedrive-filing; then fail 'the server may still file'; fi
  noted 0 check
  says 'Filing is off.'
  noted 1 filing-on
  noted 0 filing-off
  reads "$WORK/ai1"
}

real_tunnel_down() {
  docker stop noted-tunnel > /dev/null
  noted 1 check
  says 'The tunnel is down. Run: deploy/noted install'
  noted 0 install
  with_tunnel down "The tunnel isn't connected to Cloudflare."
  noted 0 check
}
# The tunnel with something wrong at Cloudflare: check must end with 1 and say $2.
with_tunnel() {
  docker rm -f noted-tunnel > /dev/null
  STAND_IN=$1
  noted 0 install
  noted 1 check
  says "$2"
  STAND_IN=
  docker rm -f noted-tunnel > /dev/null
  noted 0 install
}
real_wrong_host() {
  local status
  status=$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: other.example.com' http://127.0.0.1:8787/setup)
  [ "$status" = 421 ] || fail "another Host got $status"
  with_tunnel other-host 'the Host header is changed on the way'
}
real_wrong_certificate() {
  with_tunnel bad-certificate "The certificate of $ORIGIN isn't valid."
}

real_backup() {
  noted 0 backup
  says 'Backup verified.'
  BACKUP=$(sed -n 's/^Backup verified\. //p' "$WORK/out")
  [ "$(stat -c %a "$BACKUP")" = 600 ] || fail 'others can read the backup'
  mkdir "$WORK/open"
  tar -xf "$BACKUP" -C "$WORK/open"
  [ -s "$WORK/open/data/state.v1.jsonl" ] || fail 'the backup has no store'
  [ -s "$WORK/open/data/ms.v1.json" ] || fail 'the backup has no sign-in'
  (cd "$WORK/open/data" && sha256sum -c --quiet --strict ../manifest) || fail 'the backup is damaged'
  is_running noted || fail 'the server stayed stopped'
  reads "$WORK/ai1"
}

# Backups are written only to a plain folder beside the settings.
real_backups_elsewhere() {
  mv "$STATE/backups" "$WORK/kept"
  mkdir "$WORK/elsewhere" "$STATE/backups"
  MOUNTED=$STATE/backups
  sudo mount -t tmpfs -o "uid=$(id -u),mode=700" tmpfs "$MOUNTED"
  refuses_the_folder
  sudo umount "$MOUNTED"
  MOUNTED=
  rmdir "$STATE/backups"
  ln -s "$WORK/elsewhere" "$STATE/backups"
  refuses_the_folder
  rm "$STATE/backups"
  mv "$WORK/kept" "$STATE/backups"
  noted 0 check
}
# What is in the folder isn't the script's, whatever its name. Its rights stay too.
refuses_the_folder() {
  local server rights
  server=$(docker inspect -f '{{.Id}} {{.State.StartedAt}}' noted)
  echo 'their part' > "$STATE/backups/noted.part"
  echo 'their link' > "$STATE/backups/noted.link"
  chmod 750 "$STATE/backups/."
  rights=$(stat -c '%a %u %d:%i' "$STATE/backups/.")
  noted 1 backup
  says 'is a link or another disk. Backups are written only to a plain folder there.'
  [ "$(docker inspect -f '{{.Id}} {{.State.StartedAt}}' noted)" = "$server" ] || fail 'the server was stopped'
  is_running noted || fail 'the server is stopped'
  noted 0 check
  [ "$(cat "$STATE/backups/noted.part" "$STATE/backups/noted.link")" = $'their part\ntheir link' ] || fail 'a file there was changed or deleted'
  [ "$(ls -A "$STATE/backups/" | wc -l)" = 2 ] || fail 'something was written there'
  [ "$(stat -c '%a %u %d:%i' "$STATE/backups/.")" = "$rights" ] || fail 'the rights there were changed'
}

real_interrupted() {
  local pid code=0
  touch "$WORK/slow"
  HOME=$WORK/home PATH=$WORK/bin:$PATH "$DEPLOY/noted" backup < /dev/null > "$WORK/out" 2>&1 &
  pid=$!
  for _ in $(seq 1 200); do
    is_running noted || break
    sleep 0.1
  done
  if is_running noted; then fail 'the server was never stopped'; fi
  kill -TERM "$pid"
  wait "$pid" || code=$?
  rm "$WORK/slow"
  [ "$code" = 130 ] || fail "it ended with $code"
  says 'Stopped. Run the same command again'
  is_running noted || fail 'the server stayed stopped'
  [ -z "$(find "$STATE" -name '*.part')" ] || fail 'a part of a backup is left'
  noted 0 install
  says 'The last backup was stopped. Putting the connector right.'
}

real_update() {
  world "$WORK/owner.key" another-ai > "$WORK/ai2"
  cat "$WORK/ai2" >> "$WORK/secrets"
  echo 'LABEL test.version=2' >> "$REPO/packages/noted_connector/Dockerfile"
  noted 0 update
  says 'Backup verified.'
  says 'Updated.'
  [ "$(docker inspect -f '{{index .Config.Labels "test.version"}}' noted)" = 2 ] || fail 'the old version runs'
  [ "$(data_volumes)" = 2 ] || fail 'the data before is gone'
  reads "$WORK/ai1"
  reads "$WORK/ai2"
  noted 0 update
  says 'Already current. It runs.'
}

real_update_fails() {
  local volume
  volume=$(setting volume)
  cp "$REPO/packages/noted_connector/Dockerfile" "$WORK/good"
  echo 'ENTRYPOINT ["/noted_connector", "--no-such-option"]' >> "$REPO/packages/noted_connector/Dockerfile"
  noted 1 update
  says 'The update failed, and the version before runs with its data.'
  cp "$WORK/good" "$REPO/packages/noted_connector/Dockerfile"
  [ "$(setting volume)" = "$volume" ] || fail 'it runs on other data'
  [ "$(data_volumes)" = 2 ] || fail 'the copy is left'
  healthy
  reads "$WORK/ai1"
  reads "$WORK/ai2"
}

real_restore() {
  local volume
  volume=$(setting volume)
  noted 0 restore "$BACKUP"
  says 'Restored.'
  healthy
  # The first was in the backup, the second came after it.
  world "$WORK/ai1" refused
  world "$WORK/ai2" refused
  world "$WORK/owner.key" connect-again > "$WORK/ai3"
  cat "$WORK/ai3" >> "$WORK/secrets"
  reads "$WORK/ai3"
  docker volume inspect "$volume" > /dev/null || fail 'the data before is gone'
  noted 0 check
  says 'Filing is off.'
}

real_no_rights() {
  local code=0
  mkdir -p "$WORK/nobody"
  chmod 777 "$WORK/nobody"
  # shellcheck disable=SC2024
  sudo -u nobody env HOME="$WORK/nobody" PATH="$WORK/bin:$PATH" "$DEPLOY/noted" check > "$WORK/out" 2>&1 || code=$?
  sed 's/^/    /' "$WORK/out"
  [ "$code" = 1 ] || fail "it ended with $code"
  says 'You may not use Docker. Run this with sudo, now and every time.'
}

real_reboot() {
  collect
  sudo systemctl restart docker
  healthy
  wait_for 'The world is there.' docker logs "$WORLD"
  is_running noted-tunnel || fail 'the tunnel stayed stopped'
  reads "$WORK/ai3"
  noted 0 check
}

# The real one, with no network: it takes the options and can read the token.
real_cloudflared() {
  docker volume create --label "$MINE" "$REAL_TUNNEL" > /dev/null
  docker run --rm -i --label "$MINE" -v "$REAL_TUNNEL:/token" "$DART" sh -c 'cat > /token/token && chmod 0400 /token/token && chown 65532:65532 /token/token' < <(printf '%s' "$TOKEN")
  (
    set +u
    # shellcheck source=/dev/null
    . "$DEPLOY/options.sh"
    # shellcheck disable=SC2034
    NETWORK=none ID=test TUNNEL=$REAL_TUNNEL TUNNEL_VOLUME=$REAL_TUNNEL
    docker() { command docker run --label "$MINE" "${@:2}"; }
    run_tunnel test > /dev/null
  )
  wait_for 'tunnelID=00000000-0000-0000-0000-000000000001' docker logs "$REAL_TUNNEL"
  docker logs "$REAL_TUNNEL" 2>&1 | tail -n 20
  [ "$(docker inspect -f '{{.Config.User}}' "$REAL_TUNNEL")" = 65532:65532 ] || fail 'cloudflared has another user'
  docker rm -f "$REAL_TUNNEL" > /dev/null
  docker volume rm "$REAL_TUNNEL" > /dev/null
}

real_secrets() {
  collect
  if grep -c '^$' "$WORK/secrets"; then fail 'an empty secret'; fi
  [ "$(wc -l < "$WORK/secrets")" -ge 9 ] || fail 'not every secret is known'
  grep -q . "$WORK/processes" || fail 'no processes were seen'
  # That the search finds one.
  grep -qF -f "$WORK/secrets" "$WORK/owner.key" || fail 'the search finds nothing'
  for file in seen calls processes; do
    if grep -qF -f "$WORK/secrets" "$WORK/$file"; then fail "a secret is in $file"; fi
  done
}

real_remove() {
  local volume
  docker rm -f "$WORLD" > /dev/null
  noted 0 remove
  says 'Removed.'
  says "deploy/noted remove --volume $(setting volume)"
  says "$BACKUP"
  for c in noted noted-next noted-tunnel; do
    if docker container inspect "$c" > /dev/null 2>&1; then fail "$c is left"; fi
  done
  if docker network inspect "noted-$(setting id)" > /dev/null 2>&1; then fail 'the network is left'; fi
  if docker volume inspect "noted-tunnel-$(setting id)" > /dev/null 2>&1; then fail 'the token is left'; fi
  [ "$(data_volumes)" = 3 ] || fail "$(data_volumes) volumes with data are left"
  [ -z "$(docker image ls -q --filter "label=$MINE" noted_connector)$(docker image ls -q --filter "label=$MINE" noted_connector_tools)" ] || fail 'an image is left'
  [ -f "$BACKUP" ] || fail 'the backup is gone'
  noted 0 remove
  says 'Already removed.'
  for volume in $(docker volume ls -q --filter "label=$MINE" --filter name=noted-data-); do noted 0 remove --volume "$volume"; done
  [ "$(data_volumes)" = 0 ] || fail 'a volume is left'
}

real_port() {
  rm "$STATE/deployment"
  docker run -d --name "$TAKER" --label "$MINE" -p 127.0.0.1:8788:9 --entrypoint sleep "$WORLD_IMAGE" 600 > /dev/null
  IN=$WORK/token
  noted 1 install --address "$ORIGIN" --app-id "$APP" --proxy tunnel --port 8788
  says 'Port 8788 is used by another program. Choose another: deploy/noted install --change --port PORT'
  noted 0 install --change --port 8787
  IN=/dev/null
  says 'Changed.'
  noted 0 check
  noted 1 install --change --port 8788
  says 'Port 8788 is used by another program.'
  noted 0 check
  noted 0 remove
  noted 0 remove --volume "$(setting volume)"
}

for step in setup real_docker_says real_install real_wrong_app real_connect real_again real_filing_refused real_probe_other_account \
  real_filing real_tunnel_down real_wrong_host real_wrong_certificate real_backup real_backups_elsewhere real_interrupted real_update \
  real_update_fails real_restore real_no_rights real_reboot real_cloudflared real_secrets real_remove real_port \
  real_neighbours; do
  NOW=$step
  since=$SECONDS
  echo "== $step"
  $step
  echo "ok: $step ($((SECONDS - since)) s)"
done
trap - ERR
echo 'NOTED_DEPLOY_CONTAINER_OK'
