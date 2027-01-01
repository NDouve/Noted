#!/bin/sh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# deploy/noted against a docker that keeps its things in files (the program beside
# this one): what it says and leaves in each state of deploy/STATES.md, and what a stop
# at any point leaves. It needs no Docker.
#
#   sh packages/noted_connector/test/deploy/deploy_test.sh [the names of tests]

set -u
umask 077
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
NOTED=${NOTED:-$HERE/../../deploy/noted}
SHELL_USED=${SHELL_USED:-sh}
ALL=$(mktemp -d)
trap 'rm -rf -- "${ALL:?}"' EXIT
REAL_PATH=$PATH

ORIGIN=https://noted.example.com
APP=11111111-2222-3333-4444-555555555555
TOKEN=eyJhIjoiZmFrZSIsInQiOiJmYWtlIiwicyI6ImZha2UtdHVubmVsLXRva2VuIn0
FAILED=0 COUNT=0

mkdir "$ALL/bin"
cp "$HERE/docker" "$ALL/bin/docker"
# These two would only take time.
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ -z "${1:-}" ] || [ ! -f "$FAKE/dead-disk" ]\n' > "$ALL/bin/sync"
printf '#!/bin/sh\n' > "$ALL/bin/sleep"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = "-${2:+s}" ] || :\ncase $1 in -s) cat "$FAKE/uname-s" ;; *) cat "$FAKE/uname-m" ;; esac\n' > "$ALL/bin/uname"
ON_LINUX=yes
if [ "$(uname -s)" != Linux ]; then
  # Rights and locks as they are there. On Linux the real ones are used.
  ON_LINUX=
  # shellcheck disable=SC2016
  printf '#!/bin/sh\n[ ! -f "$FAKE/held" ] || exit 1\n[ "$2" = 9 ] || [ -f "$FAKE/no-locks" ]\n' > "$ALL/bin/flock"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nr=------\n[ ! -f "$FAKE/open" ] || ! grep -qxF "$3" "$FAKE/open" || r=r--r--\n[ -e "$3" ] || exit 1\nif [ -d "$3" ]; then echo "drwx$r 1 $(id -u) 0"; else echo "-rw-$r 1 $(id -u) 0"; fi\n' > "$ALL/bin/ls"
fi
chmod 755 "$ALL"/bin/*

# A computer with nothing on it.
fresh() {
  T=$ALL/$1
  FAKE=$T/fake
  mkdir -p "$T/home" "$FAKE/containers" "$FAKE/volumes" "$FAKE/networks" "$FAKE/images"
  echo 28.3.1 > "$FAKE/version"
  echo 'Debian GNU/Linux 13|true' > "$FAKE/info"
  echo Linux > "$FAKE/uname-s"
  echo x86_64 > "$FAKE/uname-m"
  echo 1 > "$FAKE/version-server"
  echo 1 > "$FAKE/version-tools"
  : > "$FAKE/calls"
  here
}
here() {
  STATE=$T/home/.local/state/noted-connector
  export FAKE
}

# The computer $1 as install left it, with one connection made since.
installed() {
  T=$ALL/$1
  cp -Rp "$ALL/${2:-installed}" "$T"
  FAKE=$T/fake
  here
  : > "$FAKE/calls"
}

# Runs deploy/noted with IN as its input, and the programs in OVER first. OUT is all it prints, CODE how it ends.
IN='' OVER=''
noted() {
  printf 0 > "$FAKE/count"
  OUT=$(printf '%s' "$IN" | HOME=$T/home PATH=${OVER:+$OVER:}$ALL/bin:$REAL_PATH "$SHELL_USED" -c 'echo $$ > "$FAKE/pid"; exec "$@"' sh "$SHELL_USED" "$NOTED" "$@" 2>&1)
  CODE=$?
  IN=''
}

not_ok() {
  printf '  FAILED: %s\n' "$1"
  [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/    | /'
  FAILED=$((FAILED + 1))
}
must() { # what, command...
  _what=$1
  shift
  "$@" || not_ok "$_what" "$OUT"
}
ends() { [ "$CODE" = "$1" ] || not_ok "it ended with $CODE, not $1" "$OUT"; }
says() {
  case $OUT in *"$1"*) ;; *) not_ok "it didn't say: $1" "$OUT" ;; esac
}
never_says() {
  case $OUT in *"$1"*) not_ok "it said: $1" "$OUT" ;; esac
}
setting() { sed -n "s/^$1=//p" "$STATE/deployment"; }
is_set() { [ "$(setting "$1")" = "$2" ] || not_ok "the setting $1 is \"$(setting "$1")\", not \"$2\"" "$OUT"; }
asked() { grep -qF -e "$1" "$FAKE/calls"; }
count() { grep -cF -e "$1" "$FAKE/calls"; }
data() { echo "$FAKE/volumes/$(setting volume)"; }
runs() { [ "$(sed -n 3p "$FAKE/containers/$1" 2> /dev/null)" = true ]; }
is_gone() { [ ! -e "$1" ]; }
volumes() { find "$FAKE/volumes" -mindepth 1 -maxdepth 1 -type d -name 'noted-data-*' | wc -l | tr -d ' '; }
is_equal() { [ "$1" = "$2" ]; }
refuses() { # the rest is as it was
  ends 1
  says "$1"
}
# What a stop must not leave behind, once the next command is through.
is_whole() {
  must 'the server runs' runs noted
  must 'the tunnel runs' runs noted-tunnel
  is_set pending ''
  is_set next_volume ''
  is_set key shown
  must 'no server is being tried' is_gone "$FAKE/containers/noted-next"
  must 'no part of a backup is left' is_equal "$(find "$STATE" -name '*.part' -o -name 'noted.link' | wc -l | tr -d ' ')" 0
  must 'no number of a part is kept' is_gone "$STATE/part-number"
  must 'the server has the volume of the settings' is_equal "$(sed -n 5p "$FAKE/containers/noted")" "$(setting volume)"
  must 'the server has the image of the settings' is_equal "$(sed -n 4p "$FAKE/containers/noted")" "$(setting image)"
}
install_all() { IN="$TOKEN
" && noted install --address "$ORIGIN" --app-id "$APP" --proxy tunnel; }
connection() { echo a-connection >> "$(data)/state.v1.jsonl"; }
has_connection() { grep -q a-connection "$(data)/state.v1.jsonl"; }
sign_in() { echo "${1:-aaaaaaaaaaaaaaaaaaaaaaaa}" > "$(data)/account"; }
filing_on() {
  sign_in
  : > "$FAKE/probe"
  noted probe 'Noted probe'
  noted filing-on
}
open_up() {
  chmod "$2" "$1"
  echo "$1" >> "$FAKE/open"
}
a_backup() { find "$STATE/backups" -name '*.tar' | sort | tail -n 1; }
nothing_in_backups() { must 'nothing is left of it' is_equal "$(find "$STATE/backups" -type f | wc -l | tr -d ' ')" 0; }
# Until OVER is empty again the program $1 is another one: the lines $2 and then, when they
# go on, the program itself.
instead_of() {
  OVER=$T/over
  mkdir -p "$OVER"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nPATH="%s"\n%s\nexec %s "$@"\n' "$ALL/bin:$REAL_PATH" "$2" "$1" > "$OVER/$1"
  chmod 755 "$OVER/$1"
}

# --- this computer ---

computer_is_refused() {
  while IFS='|' read -r file text message; do
    fresh "computer-$COUNT-$file"
    COUNT=$((COUNT + 1))
    printf '%s\n' "$text" | tr '/' '|' > "$FAKE/$file"
    install_all
    refuses "$message"
    must "nothing was made ($message)" is_equal "$(count run)$(count create)" 00
  done << 'END'
uname-s|Darwin|This works on Linux only.
uname-m|aarch64|This needs a 64-bit Intel or AMD processor (x86_64). This computer has aarch64.
version|27.5.1|This Docker is version 27.5.1. Version 28 or later is needed
version|x|Docker's version can't be read: x
info|Docker Desktop/true|This is Docker Desktop. Use Docker Engine on Linux.
info|Debian/false|Docker can't limit a container's memory here
END
}
programs_are_missing() {
  for name in docker flock; do
    fresh "missing-$name"
    mkdir "$T/bin"
    # Everything it uses but one.
    for tool in dirname cat uname id ls mkdir chmod od tr sed cksum sync tail rm mv date find; do
      printf '#!/bin/sh\nPATH="%s"\nexec %s "$@"\n' "$ALL/bin:$REAL_PATH" "$tool" > "$T/bin/$tool"
    done
    for tool in docker flock; do [ $tool = $name ] || printf '#!/bin/sh\n' > "$T/bin/$tool"; done
    chmod 755 "$T"/bin/*
    _sh=$(command -v "$SHELL_USED")
    OUT=$(HOME=$T/home PATH=$T/bin "$_sh" "$NOTED" check 2>&1 < /dev/null)
    CODE=$?
    case $name in
      docker) refuses 'Docker is missing. Install Docker Engine 28 or later' ;;
      *) refuses 'The program flock is missing.' ;;
    esac
  done
}
no_rights_to_docker() {
  fresh no-rights
  echo 'version*|permission denied while trying to connect to the Docker daemon socket' > "$FAKE/fail"
  install_all
  refuses 'You may not use Docker. Run this with sudo, now and every time.'
  echo 'version*|Cannot connect to the Docker daemon' > "$FAKE/fail"
  install_all
  refuses "Docker doesn't answer. Start it"
}
rights_of_the_state() {
  installed state-rights
  open_up "$STATE/deployment" 644
  noted check
  refuses "Others can open $STATE/deployment"
}
one_at_a_time() {
  installed one-at-a-time
  if [ -n "$ON_LINUX" ]; then
    (exec 7>> "$STATE/lock" && flock -n 7 && : > "$T/held" && exec /bin/sleep 3) &
    until [ -f "$T/held" ]; do /bin/sleep 0.1; done
  else
    : > "$FAKE/held"
  fi
  noted update
  refuses 'Another deploy/noted is running. Wait until it has ended.'
  wait
}
locks_that_hold_nobody() {
  installed no-locks
  if [ -n "$ON_LINUX" ]; then
    mkdir "$T/bin2"
    printf '#!/bin/sh\n' > "$T/bin2/flock"
    chmod 755 "$T/bin2/flock"
    REAL_PATH=$T/bin2:$REAL_PATH
    noted check
    REAL_PATH=${REAL_PATH#*:}
  else
    : > "$FAKE/no-locks"
    noted check
  fi
  refuses "keeps no locks. Use a disk of this computer."
}
settings_are_read_not_run() {
  for line in 'origin=https://a.example$(touch HERE)' 'port=99999' 'more=1' 'id=`id`' 'filing=perhaps' 'version=2'; do
    installed "bad-settings-$COUNT"
    COUNT=$((COUNT + 1))
    name=${line%%=*}
    grep -v "^$name=" "$STATE/deployment" > "$T/s"
    printf '%s\n' "$line" | sed "s|HERE|$T/was-run|" >> "$T/s"
    cat "$T/s" > "$STATE/deployment"
    noted check
    refuses "isn't as deploy/noted wrote it. Nothing was changed."
    must 'nothing of it was run' is_gone "$T/was-run"
  done
  installed short-settings
  sed '$d' "$STATE/deployment" > "$T/s"
  cat "$T/s" > "$STATE/deployment"
  noted check
  refuses "isn't as deploy/noted wrote it. Nothing was changed."
}

# --- install ---

installs() {
  fresh first
  install_all
  ends 0
  for text in 'The owner key, shown only now.' owner-key- 'Installed.' "$ORIGIN/setup" "$ORIGIN/mcp" 'http://noted:8787'; do says "$text"; done
  is_whole
  is_set filing off
  is_set port 8787
  must 'the token is where the tunnel reads it' is_equal "$(cat "$FAKE"/volumes/noted-tunnel-*/token)" "$TOKEN"
  never_says "$TOKEN"
  must 'no call has the token' is_equal "$(count "$TOKEN")" 0
  must 'no call has the owner key' is_equal "$(count owner-key)" 0
  must 'no file here has the token or the key' is_equal "$(grep -rlE "$TOKEN|owner-key" "$STATE" | wc -l | tr -d ' ')" 0
}
asks_for_what_is_missing() {
  fresh asks
  noted install
  refuses 'The public address is missing. Give it with --address https://HOST.'
  noted install --address "$ORIGIN"
  refuses 'The Microsoft app id is missing. README.md, step 1, says where it is.'
  noted install --address "$ORIGIN" --app-id "$APP"
  refuses 'Say how the connector is reached: --proxy tunnel or --proxy own.'
  noted install --address "$ORIGIN" --app-id "$APP" --proxy tunnel
  refuses "The tunnel's token is missing."
  must 'nothing was made' is_equal "$(count create)" 0
  # All of it typed, the token with the command around it that Cloudflare shows.
  IN="HTTPS://Noted.Example.com/
$APP
tunnel
sudo cloudflared service install $TOKEN
"
  noted install
  ends 0
  is_set origin "$ORIGIN"
  must 'the token is the last word' is_equal "$(cat "$FAKE"/volumes/noted-tunnel-*/token)" "$TOKEN"
}
refuses_what_cannot_be() {
  fresh bad-values
  for origin in http://noted.example.com https://noted https://noted.example.com/setup 'https://a.example.com:0' 'https://a b.example.com' https://a..b; do
    noted install --address "$origin" --app-id "$APP" --proxy own
    refuses 'The public address must be like https://noted.example.com, with nothing after it.'
  done
  noted install --address "$ORIGIN" --app-id noted --proxy own
  refuses 'The Microsoft app id must be like 00000000-0000-0000-0000-000000000000.'
  noted install --address "$ORIGIN" --app-id "$APP" --proxy nginx
  refuses 'Say how the connector is reached'
  noted install --address "$ORIGIN" --app-id "$APP" --proxy own --port 70000
  refuses "70000 isn't a port."
  IN='not a token!
' && noted install --address "$ORIGIN" --app-id "$APP" --proxy tunnel
  refuses "This isn't a tunnel's token."
  noted install --token "$TOKEN"
  ends 64
  noted
  ends 64
}
own_proxy() {
  fresh own
  noted install --address "$ORIGIN" --app-id "$APP" --proxy own --port 9000
  ends 0
  says "Your proxy leads $ORIGIN to http://127.0.0.1:9000, with the Host header as it came."
  must 'there is no tunnel' is_gone "$FAKE/containers/noted-tunnel"
  must 'the port is on the loopback' asked '-p 127.0.0.1:9000:8787'
}
installs_again() {
  installed again
  key=$(cat "$(data)/state.v1.jsonl")
  noted install --address "$ORIGIN" --port 8787
  ends 0
  says 'Already installed. It runs.'
  never_says owner-key
  must 'nothing was made anew' is_equal "$(count 'run -d')" 0
  must 'the data is the same' is_equal "$(cat "$(data)/state.v1.jsonl")" "$key"
}
starts_what_is_stopped() {
  installed stopped
  for name in noted noted-tunnel; do sed -i.old '3s/true/false/' "$FAKE/containers/$name" && rm "$FAKE/containers/$name.old"; done
  noted install
  ends 0
  is_whole
}
volume_without_container() {
  installed no-container
  rm "$FAKE/containers/noted" "$FAKE/containers/noted-tunnel" "$FAKE"/networks/*
  noted install
  ends 0
  is_whole
  never_says owner-key
  must 'the connection is there' has_connection
}
container_without_volume() {
  installed no-volume
  rm -rf "${FAKE:?}/volumes/$(setting volume)" "${FAKE:?}/volumes/$(setting volume).label"
  noted install
  refuses "The volume with the connector's data is gone: $(setting volume). Put a backup back: deploy/noted restore FILE."
  must 'no empty volume took its place' is_equal "$(volumes)" 0
  noted check
  refuses "The volume with the connector's data is gone"
  # Without a backup: starting anew.
  noted remove --volume "$(setting volume)"
  ends 0
  noted install
  ends 0
  says 'The owner key, shown only now.'
  is_whole
}
other_values_are_refused() {
  installed other
  cp "$STATE/deployment" "$T/before"
  noted install --address https://other.example.com
  refuses "It is installed with another public address: $ORIGIN. Nothing was changed. To change it: deploy/noted install --change --address https://other.example.com"
  noted install --app-id "00000000${APP#????????}"
  refuses 'It is installed with another Microsoft app id'
  noted install --proxy own
  refuses 'It is installed with another proxy: tunnel.'
  noted install --port 9000
  refuses 'It is installed with another port: 8787.'
  must 'the settings are as they were' cmp -s "$STATE/deployment" "$T/before"
}
changes_a_value() {
  installed change
  noted install --change --address https://other.example.com
  ends 0
  says 'Changed.'
  says https://other.example.com/setup
  is_whole
  must 'the connection is there' has_connection
  must 'the server has the address' asked '--public-origin https://other.example.com'
  noted install --change --port 9000
  must 'the server has the port' asked '127.0.0.1:9000:8787'
  noted install --change --app-id 99999999-2222-3333-4444-555555555555
  must 'the server has the app id' asked NOTED_MS_CLIENT_ID=99999999-2222-3333-4444-555555555555
  noted install --change --proxy own
  ends 0
  must 'the tunnel went' is_gone "$FAKE/containers/noted-tunnel"
  must 'its token went' is_equal "$(find "$FAKE/volumes" -name 'noted-tunnel-*' | wc -l | tr -d ' ')" 0
  IN="${TOKEN}2
" && noted install --change --proxy tunnel
  ends 0
  must 'the new token is there' is_equal "$(cat "$FAKE"/volumes/noted-tunnel-*/token)" "${TOKEN}2"
  is_whole
}
a_new_token() {
  installed new-token
  IN="${TOKEN}2
" && noted install --change --proxy tunnel
  ends 0
  must 'the new token is there' is_equal "$(cat "$FAKE"/volumes/noted-tunnel-*/token)" "${TOKEN}2"
  must 'the tunnel is a new one' is_equal "$(count 'run -d --name noted-tunnel')" 1
  fresh change-nothing
  noted install --change --port 9000
  refuses 'Nothing is installed.'
}
port_is_taken() {
  fresh port
  echo 8787 > "$FAKE/busy-port"
  install_all
  refuses 'Port 8787 is used by another program. Choose another: deploy/noted install --change --port PORT'
  IN="$TOKEN
" && noted install --change --port 9000
  ends 0
  is_whole
  is_set port 9000
  # When the connector is there already, it stays where it is.
  echo 9001 > "$FAKE/busy-port"
  noted install --change --port 9001
  refuses 'Port 9001 is used by another program.'
  is_set port 9000
  is_whole
}
disk_is_full() {
  fresh full
  echo 'build *|write /x: no space left on device' > "$FAKE/fail"
  install_all
  refuses 'The disk is full. Free some space, then run this again.'
  echo 'volume create*|no space left on device' > "$FAKE/fail"
  install_all
  refuses 'The disk is full. Free some space, then run this again.'
  rm "$FAKE/fail"
  install_all
  ends 0
  is_whole
}
settings_cannot_be_written() {
  installed no-settings
  # In the way of the new file.
  mkdir "$STATE/deployment.new"
  noted filing-off
  noted install --change --port 9000
  ends 1
  says "The settings can't be written to $STATE. Is the disk full?"
  is_set port 8787
  rmdir "$STATE/deployment.new"
  noted install
  ends 0
  is_whole
}
things_of_others() {
  fresh others
  printf '%s\n' '' '' true sha256:1 v > "$FAKE/containers/noted"
  install_all
  refuses "Docker has a container named \"noted\" that isn't of this installation. It was left as it is."
  must 'it was left' runs noted
  must 'nothing was saved' is_gone "$STATE/deployment"
  installed others-volume
  echo another > "$FAKE/volumes/$(setting volume).label"
  for command in install update backup replace-owner; do
    noted $command
    refuses "Docker has a volume named \"$(setting volume)\" that isn't of this installation."
  done
  # The tunnel's volume too, with its token kept and no tunnel there.
  installed others-tunnel-volume
  rm "$FAKE/containers/noted-tunnel"
  echo another > "$FAKE/volumes/noted-tunnel-$(setting id).label"
  noted install
  refuses "Docker has a volume named \"noted-tunnel-$(setting id)\" that isn't of this installation."
  must 'no tunnel was started on it' is_gone "$FAKE/containers/noted-tunnel"
  installed others-network
  echo another > "$FAKE/networks/noted-$(setting id)"
  noted install
  refuses 'Docker has a network named'
  noted remove
  refuses 'Docker has a network named'
  must 'the server still runs' runs noted
}
volume_elsewhere() {
  installed elsewhere
  echo 'nfs 2' > "$FAKE/volumes/$(setting volume).driver"
  noted install
  refuses "isn't on a plain disk of this computer. It was left as it is."
  # The tunnel's volume too, before a tunnel is made on it again.
  installed elsewhere-tunnel
  rm "$FAKE/containers/noted-tunnel"
  echo 'nfs 2' > "$FAKE/volumes/noted-tunnel-$(setting id).driver"
  noted install
  refuses "The volume \"noted-tunnel-$(setting id)\" isn't on a plain disk of this computer."
  must 'no tunnel was started on it' is_gone "$FAKE/containers/noted-tunnel"
}
server_that_says_nothing() {
  fresh silent
  : > "$FAKE/silent"
  install_all
  refuses "The connector doesn't answer. It says: The last words of the server."
}

# --- check ---

checks() {
  installed check
  noted check
  ends 0
  for text in 'Docker works.' 'The connector runs.' 'The connector answers on this computer, at 127.0.0.1:8787.' "The Microsoft app id is set: $APP." "isn't signed in to Microsoft: $ORIGIN/setup" 'The tunnel is connected to Cloudflare.' 'The public address leads to the connector' 'Filing is off.'; do says "$text"; done
  sign_in
  noted check
  says 'The connector keeps a sign-in to Microsoft.'
}
checks_each_part() {
  installed check-parts
  for kind in local tunnel public; do
    echo "The $kind part is bad." > "$FAKE/look-$kind"
    noted check
    refuses "The $kind part is bad."
    rm "$FAKE/look-$kind"
  done
  sed -i.old 's/^true$/false/' "$FAKE/containers/noted-tunnel" && rm "$FAKE/containers/noted-tunnel.old"
  noted check
  refuses 'The tunnel is down. Run: deploy/noted install'
  sed -i.old 's/^true$/false/' "$FAKE/containers/noted" && rm "$FAKE/containers/noted.old"
  noted check
  refuses 'The connector is stopped. Run: deploy/noted install'
  rm "$FAKE/containers/noted"
  noted check
  refuses "The connector isn't there. Run: deploy/noted install"
  must 'a check starts nothing' is_equal "$(count 'run -d')$(count 'start ')" 00
}
nothing_is_installed() {
  fresh nothing
  for command in check update backup replace-owner filing-on filing-off 'probe x' remove 'remove --volume noted-data-1'; do
    # shellcheck disable=SC2086
    noted $command
    refuses 'Nothing is installed.'
  done
  : > "$T/file"
  noted restore "$T/file"
  refuses 'Nothing is installed.'
}

# --- filing ---

filing_needs_the_pass() {
  installed filing
  noted filing-on
  refuses "Filing can't be switched on: the probe hasn't passed"
  sign_in
  noted filing-on
  refuses "Filing can't be switched on: the probe hasn't passed"
  must 'the server was not made with filing' is_equal "$(count --onedrive-filing)" 0
  : > "$FAKE/probe"
  noted probe 'Noted probe'
  ends 0
  says 'The probe passed.'
  noted filing-on
  ends 0
  says 'Filing is on.'
  must 'the server files' asked --onedrive-filing
  must 'the folder came as one word' asked '/tools/graph_probe --account aaaaaaaaaaaaaaaaaaaaaaaa Noted probe'
  is_whole
  noted filing-on
  ends 0
  noted filing-off
  ends 0
  says 'Filing is off.'
  is_set filing off
}
probe_fails() {
  installed probe-fails
  noted probe x
  refuses "Sign in to Microsoft first: $ORIGIN/setup"
  # A try refused for want of a sign-in ends the pass and the filing too.
  filing_on
  rm "$(data)/account"
  noted probe x
  refuses "Sign in to Microsoft first: $ORIGIN/setup"
  is_set passed ''
  is_set filing off
  must 'the server does not file' may_not_file
  sign_in
  rm "$FAKE/probe"
  noted probe x
  refuses "The probe didn't pass. Filing stays off."
  is_set passed ''
  # An older pass doesn't outlive it.
  filing_on
  rm "$FAKE/probe"
  noted probe x
  refuses "The probe didn't pass. Filing stays off."
  is_set passed ''
}
probe_is_stopped() {
  installed probe-stopped
  filing_on
  noted filing-off
  : > "$FAKE/calls"
  noted probe x
  at=$(grep -n '/tools/graph_probe' "$FAKE/calls" | cut -d: -f1)
  echo "$at" > "$FAKE/kill"
  noted probe x
  rm "$FAKE/kill"
  is_set passed ''
  noted filing-on
  refuses "Filing can't be switched on"
}
probe_of_another_account() {
  installed probe-account
  sign_in
  : > "$FAKE/probe"
  echo bbbbbbbbbbbbbbbbbbbbbbbb > "$FAKE/account-after"
  noted probe x
  refuses "The probe didn't pass."
  is_set passed ''
}
account_changes_and_back() {
  installed probe-a-b-a
  sign_in
  : > "$FAKE/probe"
  # Setup goes to B before the person signs in as B, and back to A while the checks run.
  echo bbbbbbbbbbbbbbbbbbbbbbbb > "$FAKE/account-during"
  cp "$FAKE/account-during" "$FAKE/signs-in"
  cp "$(data)/account" "$FAKE/account-after"
  noted probe x
  refuses "The probe didn't pass. Filing stays off."
  says "This isn't the account the connector is signed in to. Nothing was written."
  is_set passed ''
  noted filing-on
  refuses "Filing can't be switched on"
}
# What the server that runs may do, not what the settings say.
may_file() { grep -q -e --onedrive-filing "$FAKE/containers/noted"; }
may_not_file() { ! may_file; }
probe_ends_filing() {
  installed probe-live
  filing_on
  must 'the server files' may_file
  rm "$FAKE/probe"
  noted probe x
  refuses "The probe didn't pass. Filing stays off."
  says 'Filing is off now. To have it again once the probe has passed: deploy/noted filing-on'
  must 'it was off before the probe began' is_equal "$(grep -c -e --onedrive-filing "$FAKE/server-at-probe")" 0
  must 'the server does not file' may_not_file
  is_set filing off
  is_whole
  noted check
  ends 0
  says 'Filing is off.'
  # A pass alone brings it not back.
  : > "$FAKE/probe"
  noted probe x
  ends 0
  must 'the server does not file' may_not_file
  noted filing-on
  ends 0
  must 'the server files' may_file
  # Not when the server can't be put back: then nothing is probed.
  echo 'stop *|a fault of Docker' > "$FAKE/fail"
  : > "$FAKE/calls"
  noted probe x
  ends 1
  must 'nothing was probed' is_equal "$(count graph_probe)" 0
  noted check
  ends 1
  says 'Filing is switched off, but the connector that runs may still file. Run: deploy/noted install'
  never_says 'Filing is off.'
  rm "$FAKE/fail"
  noted install
  ends 0
  must 'the server does not file' may_not_file
}
check_says_what_runs() {
  installed live
  filing_on
  noted filing-off
  # The settings are ahead of the server, and it is the server that files or not.
  sed -i.old 's/^filing=off$/filing=on/' "$STATE/deployment" && rm "$STATE/deployment.old"
  noted check
  ends 1
  says 'Filing is switched on, but the connector that runs files nothing. Run: deploy/noted filing-on'
  noted filing-on
  ends 0
  sed -i.old 's/^filing=on$/filing=off/' "$STATE/deployment" && rm "$STATE/deployment.old"
  noted check
  ends 1
  says 'Filing is switched off, but the connector that runs may still file.'
  sed -i.old '3s/true/false/' "$FAKE/containers/noted" && rm "$FAKE/containers/noted.old"
  noted check
  ends 1
  says "Nothing is filed while the connector doesn't run."
  never_says 'Filing is'
}
account_changes() {
  installed account
  filing_on
  noted check
  ends 0
  says 'Filing is on.'
  sign_in bbbbbbbbbbbbbbbbbbbbbbbb
  noted check
  refuses "Filing is on, but the probe hasn't passed for this Microsoft account, so nothing is filed. Run the probe again, or: deploy/noted filing-off"
  noted filing-on
  refuses "Filing can't be switched on"
}

# --- backup and restore ---

backs_up() {
  installed backup
  sign_in
  noted backup
  ends 0
  says 'Backup verified.'
  says 'Keep it private.'
  is_whole
  file=$(a_backup)
  mkdir "$T/seen"
  tar -xf "$file" -C "$T/seen"
  must 'it has the data' cmp -s "$T/seen/data/state.v1.jsonl" "$(data)/state.v1.jsonl"
  must 'it has the hashes' is_equal "$(wc -l < "$T/seen/manifest" | tr -d ' ')" 2
  [ -z "$ON_LINUX" ] || must 'only its owner can open it' is_equal "$(stat -c %a "$file")" 600
}
backup_that_others_could_open() {
  # The folder, and then the file in it, as a file system that keeps no rights shows them.
  for name in . noted.part; do
    installed "backup-open-$COUNT"
    COUNT=$((COUNT + 1))
    instead_of ls "[ \"\$3\" != $name ] || { r=-; [ ! -d $name ] || r=d; echo \"\${r}rwxrwxrwx 1 \$(id -u) 0\"; exit; }"
    noted backup
    OVER=
    refuses "Others could open a backup in $STATE/backups"
    nothing_in_backups
    must 'the server was not stopped' is_equal "$(count 'stop ')" 0
  done
}
backup_of_a_stopped_server() {
  installed backup-stopped
  sed -i.old '3s/true/false/' "$FAKE/containers/noted" && rm "$FAKE/containers/noted.old"
  noted backup
  ends 0
  must 'it stays stopped' is_equal "$(sed -n 3p "$FAKE/containers/noted")" false
}
backup_with_a_full_disk() {
  installed backup-full
  echo '*manifest data*|no space left on device' > "$FAKE/fail"
  noted backup
  refuses "The backup can't be written. Is the disk full? Nothing is left of it."
  rm "$FAKE/fail"
  must 'nothing is left of it' is_equal "$(find "$STATE/backups" -type f | wc -l | tr -d ' ')" 0
  is_whole
  # A disk that is full halfway, and a Docker that doesn't mind.
  installed backup-full-2
  : > "$FAKE/full"
  # shellcheck disable=SC2016
  instead_of docker 'case "$*" in *sort=name*) [ ! -f "$FAKE/full" ] || { rm "$FAKE/full"; docker "$@" | head -c 2000; exit 0; } ;; esac'
  noted backup
  OVER=
  must 'the disk was full' is_gone "$FAKE/full"
  refuses "The backup can't be written. Is the disk full? Nothing is left of it."
  never_says 'Backup verified.'
  nothing_in_backups
  is_whole
}
backup_that_reads_back_wrong() {
  installed backup-wrong
  # The second reading isn't the first.
  mkdir "$T/bin2"
  printf '#!/bin/sh\nexit 1\n' > "$T/bin2/cmp"
  chmod 755 "$T/bin2/cmp"
  REAL_PATH=$T/bin2:$REAL_PATH
  noted backup
  REAL_PATH=${REAL_PATH#*:}
  refuses "The backup can't be written."
  never_says 'Backup verified.'
  is_whole
}
backup_never_over_a_file() {
  installed backup-over
  mkdir "$T/bin2"
  # The same second twice.
  printf '#!/bin/sh\necho 20261225T000000Z\n' > "$T/bin2/date"
  chmod 755 "$T/bin2/date"
  REAL_PATH=$T/bin2:$REAL_PATH
  noted backup
  ends 0
  before=$(cksum < "$(a_backup)")
  connection
  noted backup
  REAL_PATH=${REAL_PATH#*:}
  refuses "The backup can't be written."
  must 'the first is as it was' is_equal "$(cksum < "$(a_backup)")" "$before"
}
restores() {
  installed restore
  filing_on
  noted backup
  file=$(a_backup)
  echo later >> "$(data)/state.v1.jsonl"
  old=$(setting volume)
  noted restore "$file"
  ends 0
  for text in 'The owner key, shown only now.' 'Restored. Every connection has ended' "1. Sign in with the new owner key and to Microsoft" "2. Connect Claude again: $ORIGIN/mcp" '3. Filing is off.' "deploy/noted remove --volume $old"; do says "$text"; done
  is_whole
  is_set filing off
  is_set passed ''
  must 'another volume is used' [ "$(setting volume)" != "$old" ]
  must 'the store forgot' grep -q forgot "$(data)/state.v1.jsonl"
  must 'the change after the backup is gone' is_equal "$(grep -c later "$(data)/state.v1.jsonl")" 0
  must 'the old volume is as it was' grep -q later "$FAKE/volumes/$old/state.v1.jsonl"
  noted filing-on
  refuses "Filing can't be switched on"
}
restore_of_no_backup() {
  installed restore-bad
  noted backup
  file=$(a_backup)
  noted restore "$T/none"
  refuses "There is no such backup: $T/none"
  before=$(setting volume)
  echo no > "$T/bad.tar"
  # One byte of the data is another.
  mkdir "$T/x" && tar -xf "$file" -C "$T/x" && echo more >> "$T/x/data/state.v1.jsonl"
  tar -C "$T/x" -cf "$T/changed.tar" manifest data
  # A file the list doesn't have.
  mkdir "$T/y" && tar -xf "$file" -C "$T/y" && echo more > "$T/y/data/more"
  tar -C "$T/y" -cf "$T/more.tar" manifest data
  for bad in bad changed more; do
    noted restore "$T/$bad.tar"
    refuses "Nothing was restored, and what was there is as it was. The file isn't a whole backup"
    is_set volume "$before"
    must "the new volume went ($bad)" is_equal "$(volumes)" 1
    is_whole
  done
  echo '*forget*|damaged' > "$FAKE/fail"
  noted restore "$file"
  refuses "The data can't be used. Docker says: damaged"
  is_whole
}
restore_without_a_volume() {
  installed restore-gone
  noted backup
  cp "$(a_backup)" "$T/file.tar"
  rm -rf "${FAKE:?}/volumes/$(setting volume)" "${FAKE:?}/volumes/$(setting volume).label"
  noted restore "$T/file.tar"
  ends 0
  is_whole
  must 'the connection was in the backup' has_connection
}
replaces_the_owner_key() {
  installed owner
  noted replace-owner
  ends 0
  says 'The owner key, shown only now.'
  says 'The old owner key has ended. Connections stay.'
  is_whole
  must 'the connection is there' has_connection
}

# --- update ---

updates() {
  installed update
  old=$(setting volume)
  noted update
  ends 0
  says 'Already current. It runs.'
  is_set volume "$old"
  echo 2 > "$FAKE/version-server"
  noted update
  ends 0
  for text in 'Backup verified.' 'Updated.' "deploy/noted remove --volume $old"; do says "$text"; done
  never_says owner-key
  is_whole
  must 'the images before went' is_equal "$(find "$FAKE/images" -type f | wc -l | tr -d ' ')" 2
  must 'the connection is there' has_connection
  must 'another volume is used' [ "$(setting volume)" != "$old" ]
  must 'the old volume is kept' [ -d "$FAKE/volumes/$old" ]
  must 'the new one was tried without a network' asked 'run -d --name noted-next --restart no --network none'
  noted remove --volume "$old"
  ends 0
  must 'the old volume went' is_gone "$FAKE/volumes/$old"
}
update_goes_back() {
  installed update-bad
  old=$(setting volume)
  image=$(setting image)
  echo 2 > "$FAKE/version-server"
  noted update
  cp -Rp "$T" "$ALL/update-bad-2" # to learn the id
  bad=$(sed -n 's/^image=//p' "$ALL/update-bad-2/home/.local/state/noted-connector/deployment")
  installed update-bad-3
  echo 2 > "$FAKE/version-server"
  echo "$bad" > "$FAKE/broken"
  noted update
  refuses "The update failed, and the version before runs with its data. It doesn't answer. It says: The last words of the server."
  is_whole
  is_set volume "$old"
  is_set image "$image"
  must 'the copy went' is_equal "$(volumes)" 1
  must 'the connection is there' has_connection
}
update_cannot_be_built() {
  installed update-build
  echo 'build *|a compile error' > "$FAKE/fail"
  noted update
  refuses "noted_connector can't be built. Docker says: a compile error"
  must 'the server was not stopped' is_equal "$(count 'stop ')" 0
  is_whole
}
image_is_gone() {
  installed image-gone
  rm "$FAKE"/images/* "$FAKE/containers/noted"
  noted install
  refuses "The connector's image is gone from Docker. Run: deploy/noted update"
  echo 2 > "$FAKE/version-server"
  noted update
  ends 0
  is_whole
  must 'the connection is there' has_connection
}

# --- remove ---

removes() {
  installed remove
  noted backup
  file=$(a_backup)
  id=$(setting id)
  noted remove
  ends 0
  for text in 'Removed.' "deploy/noted remove --volume $(setting volume)" "rm '$file'" "rm '$STATE/deployment'"; do says "$text"; done
  must 'no container is left' is_equal "$(find "$FAKE/containers" -type f | wc -l | tr -d ' ')" 0
  must 'no network is left' is_gone "$FAKE/networks/noted-$id"
  must 'the token went' is_gone "$FAKE/volumes/noted-tunnel-$id"
  must 'the data is left' has_connection
  must 'the backup is left' [ -f "$file" ]
  noted remove
  ends 0
  says 'Already removed.'
  # Back again, on the same data.
  # Two backups in one second would have one name.
  /bin/sleep 1.1
  IN="$TOKEN
" && noted install
  ends 0
  is_whole
  says 'Backup verified.'
  must 'the connection is there' has_connection
}
removes_data_by_name() {
  installed remove-data
  noted remove --volume "$(setting volume)"
  refuses 'The connector uses this volume. To delete all its data, run first: deploy/noted remove'
  noted remove --volume noted-data-99
  refuses 'There is no such volume: noted-data-99'
  noted remove --volume other
  refuses "This isn't a volume with the connector's data: other"
  mkdir "$FAKE/volumes/noted-data-1" && echo another > "$FAKE/volumes/noted-data-1.label"
  noted remove --volume noted-data-1
  refuses "isn't of this installation"
  must 'it was left' [ -d "$FAKE/volumes/noted-data-1" ]
  noted remove
  noted remove --volume "$(setting volume)"
  ends 0
  says "Deleted: $(setting volume)"
  must 'the data went' is_gone "$(data)"
}

# --- the pages ---

# The words of a `docker run`, in order, with this installation's names made those of
# docs/mcp.md, and without what only an installation has.
as_in_the_docs() {
  tr -d '\r\\' | tr ' ' '\n' | grep . | sed -e "s|^$1:|noted-data:|" -e "s|^$2\$|noted_connector|" -e "s|$APP|ID|" \
    | awk '{ if (skip) { skip = 0; next } if ($0 == "--label" || ($0 == "--network" && live)) { skip = 1; next } if ($0 == "-d") live = 1; print }' | sort
}
docs_have_the_options() {
  installed docs
  noted replace-owner
  docs=$HERE/../../../../docs/mcp.md
  volume=$(setting volume)
  image=$(setting image)
  # Lines that go on are made one.
  tr -d '\r' < "$docs" | sed -e ':a' -e '/\\$/N; s/\\\n/ /; ta' > "$T/docs"
  grep '^docker run -d --name noted ' "$T/docs" | as_in_the_docs no-volume no-image > "$T/1"
  grep '^run -d --name noted ' "$FAKE/calls" | sed 's/^/docker /; s/ --label org.noted.connector.made=.*--stop-timeout/ --stop-timeout/' | as_in_the_docs "$volume" "$image" > "$T/2"
  grep '^docker run --rm .* init ' "$T/docs" | as_in_the_docs no-volume no-image > "$T/3"
  grep '^run --rm .* replace-owner ' "$FAKE/calls" | sed 's/^/docker /; s/ replace-owner / init /' | as_in_the_docs "$volume" "$image" > "$T/4"
  OUT=$(diff "$T/1" "$T/2" && diff "$T/3" "$T/4") || not_ok "docs/mcp.md has other options (<) than options.sh (>)" "$OUT"
  must 'both were found' [ "$(cat "$T/1" "$T/3" | wc -l)" -gt 40 ]
}
# Every command and option the pages, the usage and the messages name is there, and the
# usage has every command.
pages_name_what_is_there() {
  T=$ALL/pages
  mkdir "$T"
  deploy=$HERE/../../deploy
  sed -n '/^usage() {/,/^}/p' "$NOTED" > "$T/usage"
  sed '/^usage() {/,/^}/d' "$NOTED" > "$T/script"
  sed -n '/^case \$_command in/,/^esac/s/^  \([a-z][a-z-]*\)[ |)].*/\1/p' "$NOTED" > "$T/commands"
  cat "$T/usage" "$T/script" "$deploy/README.md" "$deploy/STATES.md" "$HERE/../../../../docs/mcp.md" | tr -d '\r' > "$T/all"
  # "deploy/noted is running" and "as deploy/noted wrote it" are no commands.
  for name in $(grep -oE 'deploy/noted [a-z][a-z-]*' "$T/all" | cut -d ' ' -f 2 | grep -vxE 'is|wrote' | sort -u) \
    $(tr -d '\r' < "$deploy/STATES.md" | sed -n '/^## Every/d; s/^## //p' | tr -d ','); do
    grep -qx -e "$name" "$T/commands" || not_ok "there is no command $name"
  done
  for name in $(grep 'deploy/noted' "$T/usage" "$deploy/README.md" | grep -oE -e '--[a-z][a-z-]*' | sort -u); do
    grep -qE -e "$name( ?[|)]|\" ?\]| \])" "$T/script" || not_ok "there is no option $name"
  done
  while read -r name; do
    [ "$name" = help ] || grep -q "^deploy/noted $name" "$T/usage" || not_ok "the usage has no $name"
  done < "$T/commands"
  must 'the commands were read' [ "$(wc -l < "$T/commands")" -ge 11 ]
}
states_are_as_the_script() {
  T=$ALL/states
  mkdir "$T"
  OUT=''
  tr -d '\r' < "$HERE/../../deploy/STATES.md" | grep '^| ' | grep -v '^| State' > "$T/rows"
  sed "s/'\\\\''/'/g; s/\\\\\"/\"/g; s/\\\$[A-Za-z_]*/…/g" "$NOTED" > "$T/script"
  count=0
  while IFS='|' read -r _ state _ _ messages tests _; do
    printf '%s' "$messages" | grep -o '`[^`]*`' | tr -d '`' | sed 's/…/\n/g' | while IFS= read -r part; do
      part=$(printf '%s' "$part" | sed 's/^[ .,:]*//; s/[ .,:]*$//')
      [ ${#part} -lt 4 ] || grep -qF -e "$part" "$T/script" || echo "$state: the script doesn't say: $part"
    done >> "$T/wrong"
    for name in $(printf '%s' "$tests" | tr -d ','); do
      case $name in
        real_*) grep -q "^$name() {" "$HERE/deploy_container.sh" || echo "$state: no test $name" ;;
        *) grep -q "^$name() {" "$HERE/deploy_test.sh" && printf '%s' " $TESTS " | tr '\n' ' ' | grep -q " $name " || echo "$state: no test $name" ;;
      esac >> "$T/wrong"
    done
    [ -n "$(printf '%s' "$tests" | tr -d ' ')" ] || echo "$state: no test at all" >> "$T/wrong"
    count=$((count + 1))
  done < "$T/rows"
  [ ! -s "$T/wrong" ] || not_ok 'STATES.md differs from what is there' "$(cat "$T/wrong")"
  must 'the rows were read' [ $count -gt 70 ]
}

check_after_a_stop() {
  installed check-stop
  echo 14 > "$FAKE/kill"
  noted install --change --app-id 99999999-2222-3333-4444-555555555555
  rm "$FAKE/kill"
  must 'it was stopped in the middle' [ -n "$(setting pending)" ]
  noted check
  refuses 'The last change was stopped. Run: deploy/noted install'
}
filing_starts_the_server() {
  installed filing-starts
  filing_on
  noted filing-off
  sed -i.old '3s/true/false/' "$FAKE/containers/noted" && rm "$FAKE/containers/noted.old"
  noted filing-on
  ends 0
  is_whole
  rm "$FAKE/containers/noted"
  noted filing-off
  ends 0
  is_whole
}
commands_without_a_volume() {
  installed no-volume-2
  rm -rf "${FAKE:?}/volumes/$(setting volume)" "${FAKE:?}/volumes/$(setting volume).label"
  : > "$T/file"
  for command in 'probe x' filing-on filing-off backup update replace-owner; do
    # shellcheck disable=SC2086
    noted $command
    refuses "The volume with the connector's data is gone: $(setting volume)"
    must "no empty volume took its place ($command)" is_equal "$(volumes)" 0
  done
}
update_with_a_full_disk() {
  for step in 'ro */work/manifest*|The backup before it' 'tar -xpf*|The data can'; do
    installed "update-full-$COUNT"
    COUNT=$((COUNT + 1))
    old=$(setting volume)
    echo 2 > "$FAKE/version-server"
    pattern=${step%%|*}
    echo "*${pattern#ro \*}|no space left on device" > "$FAKE/fail"
    noted update
    refuses 'The update failed, and the version before runs with its data.'
    says "${step#*|}"
    rm "$FAKE/fail"
    is_whole
    is_set volume "$old"
    must 'the copy went' is_equal "$(volumes)" 1
  done
}

# --- Docker that doesn't say ---

# Fails each call of Docker of the command $2... once, in turn, from the state $1 on.
# No data may be lost and none copied while a server writes to it, and $AFTER goes on.
failed_at_every_step() {
  from=$1
  shift
  at=$FIRST
  while :; do
    installed "fail-$COUNT" "$from"
    COUNT=$((COUNT + 1))
    [ -z "$SETUP" ] || $SETUP
    old=$(setting volume)
    echo $at > "$FAKE/fail-at"
    IN="$TOKEN
" && noted "$@"
    read -r last < "$FAKE/count"
    rm "$FAKE/fail-at"
    [ "$last" -ge $at ] || break
    must 'the data is there' grep -q a-connection "$FAKE/volumes/$old/state.v1.jsonl"
    must 'no copy was made while a server wrote' is_gone "$FAKE/live-copy"
    # A server is down only while something says so.
    [ "$CODE" = 0 ] || [ "$1" = remove ] || runs noted || [ -n "$(setting pending)" ] || says 'Run: deploy/noted install'
    [ "$AFTER" != update ] || /bin/sleep 1.1
    IN="$TOKEN
"
    # shellcheck disable=SC2086
    noted $AFTER
    [ "$CODE" = 0 ] || not_ok "after call $at failed ($(sed -n "${at}p" "$FAKE/calls" | cut -c 1-80)) it can't go on" "$OUT"
    is_whole
    must 'the connection is there' has_connection
    [ $FAILED = 0 ] || { echo "    call $at failed of: $*: $(sed -n "${at}p" "$FAKE/calls" | cut -c 1-120)"; return; }
    at=$((at + STEP))
    rm -rf "${T:?}"
  done
  echo "  each of its $last calls failed once: $*"
}
failed_change() {
  SETUP='' AFTER=install
  failed_at_every_step installed install --change --port 9000 --proxy tunnel
}
failed_backup() {
  SETUP='' AFTER=install
  failed_at_every_step installed backup
}
failed_update() {
  SETUP=newer AFTER=install
  failed_at_every_step installed update
}
failed_restore() {
  installed with-backup-2
  noted backup
  cp "$(a_backup)" "$ALL/the-other.tar"
  SETUP='' AFTER=install
  failed_at_every_step installed restore "$ALL/the-other.tar"
}
failed_remove() {
  SETUP='' AFTER=install
  failed_at_every_step installed remove
  failed_at_every_step installed remove --volume "$(sed -n 's/^volume=//p' "$ALL/installed/home/.local/state/noted-connector/deployment")"
}
# After a finished `remove` the data goes, or stays and is still named.
failed_remove_data() {
  installed removed
  noted remove
  at=1
  while :; do
    installed "fail-$COUNT" removed
    COUNT=$((COUNT + 1))
    old=$(setting volume)
    echo $at > "$FAKE/fail-at"
    noted remove --volume "$old"
    read -r last < "$FAKE/count"
    rm "$FAKE/fail-at"
    [ "$last" -ge $at ] || break
    if [ "$CODE" = 0 ]; then
      # Settled by asking in another way: then it is done.
      must "the data went (call $at)" is_gone "$FAKE/volumes/$old"
    else
      must "the data is there (call $at)" has_connection
      is_set key shown
    fi
    at=$((at + 1))
  done
  ends 0
  must 'the data went' is_gone "$FAKE/volumes/$old"
}
# A `remove` that was stopped leaves the data to the next one.
data_after_a_stopped_remove() {
  installed remove-half
  echo 'rm -f noted-tunnel|Error response from daemon: context deadline exceeded' > "$FAKE/fail"
  noted remove
  ends 1
  must 'the server went' is_gone "$FAKE/containers/noted"
  rm "$FAKE/fail"
  noted remove --volume "$(setting volume)"
  refuses 'The connector uses this volume. To delete all its data, run first: deploy/noted remove'
  must 'the data is there' has_connection
}
docker_does_not_say() {
  installed not-said
  noted backup
  file=$(a_backup)
  volume=$(setting volume)
  echo 2 > "$FAKE/version-server"
  cp -Rp "$T" "$ALL/not-said-0"
  for pattern in 'container inspect*' 'volume inspect*' 'image inspect*' '* inspect*'; do
    for command in "remove" "remove --volume $volume" update "restore $file" 'install --change --port 9000' backup install replace-owner; do
      # These ask nothing about an image.
      case "$pattern $command" in "image inspect* remove"*) continue ;; esac
      rm -rf "${T:?}"
      cp -Rp "$ALL/not-said-0" "$T"
      echo "$pattern|Error response from daemon: context deadline exceeded" > "$FAKE/fail"
      # shellcheck disable=SC2086
      noted $command
      ends 1
      says 'Docker doesn'\''t say'
      must "the server runs ($pattern, $command)" runs noted
      must 'the data is there' has_connection
      must 'no other volume was left' is_equal "$(setting volume)" "$volume"
      must 'no copy was made while a server wrote' is_gone "$FAKE/live-copy"
    done
  done
  rm -rf "${T:?}"
  cp -Rp "$ALL/not-said-0" "$T"
  echo 'info *|Error response from daemon: context deadline exceeded' > "$FAKE/fail"
  noted check
  refuses "Docker doesn't answer. Start it"
}
what_stays_is_said_or_not() {
  installed stays
  printf '%s\n' 'volume ls -q --filter*|gone away' 'image rm*|image is being used' > "$FAKE/fail"
  noted remove
  ends 1
  says "Docker doesn't say which volumes stay."
  says "can't be removed. Docker says: image is being used"
  must 'the data is there' has_connection
}
# What was not ours, or did not run, is not started when a command ends.
starts_only_what_it_stopped() {
  installed foreign-stopped
  printf '%s\n' '' '' false sha256:1 v '' f0f0f0f0f0f0f0f0 > "$FAKE/containers/noted"
  for command in 'install --change --port 9000' backup update install 'filing-off' replace-owner; do
    # shellcheck disable=SC2086
    noted $command
    refuses 'Docker has a container named "noted" that isn'\''t of this installation. It was left as it is.'
    must "theirs stays stopped ($command)" is_equal "$(sed -n 3p "$FAKE/containers/noted")" false
    never_says 'still stopped'
  done
  must 'nothing was started' is_equal "$(count 'start ')" 0
  # Ours, which its owner stopped, and a change that is refused.
  installed ours-stopped
  sed -i.old '3s/true/false/' "$FAKE/containers/noted" && rm "$FAKE/containers/noted.old"
  echo 'volume inspect*|Error response from daemon: context deadline exceeded' > "$FAKE/fail"
  noted install --change --port 9000
  ends 1
  must 'ours stays stopped' is_equal "$(sed -n 3p "$FAKE/containers/noted")" false
  rm "$FAKE/fail"
  echo 9000 > "$FAKE/busy-port"
  noted install --change --port 9000
  refuses 'Port 9000 is used by another program.'
  must 'the connector does not run' [ "$(sed -n 3p "$FAKE/containers/noted" 2> /dev/null)" != true ]
  is_set port 8787
  noted install
  ends 0
  is_whole
  # Another one that has the name by the time the command ends.
  installed name-taken
  printf '%s\n' '' '' false sha256:1 v '' f0f0f0f0f0f0f0f0 > "$FAKE/theirs"
  mkdir "$T/bin2"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\n[ ! -f "$FAKE/theirs" ] || mv "$FAKE/theirs" "$FAKE/containers/noted"\nexit 1\n' > "$T/bin2/cmp"
  chmod 755 "$T/bin2/cmp"
  REAL_PATH=$T/bin2:$REAL_PATH
  noted backup
  REAL_PATH=${REAL_PATH#*:}
  ends 1
  must 'theirs stays stopped' is_equal "$(sed -n 3p "$FAKE/containers/noted")" false
}
server_that_does_not_start_again() {
  installed not-again
  echo 'start *|a fault of Docker' > "$FAKE/fail"
  noted backup
  ends 1
  says 'Backup verified.'
  says "The connector can't be started. Docker says: a fault of Docker"
  says 'The connector is still stopped. Run: deploy/noted install'
  is_set pending backup
  rm "$FAKE/fail"
  noted install
  ends 0
  is_whole
}
a_look_that_says_nothing() {
  installed silent-look
  : > "$FAKE/look-silent"
  noted check
  ends 1
  says "The look at the connector's port failed and says nothing."
  old=$(setting volume)
  echo 2 > "$FAKE/version-server"
  noted update
  refuses 'The update failed, and the version before runs with its data.'
  is_set volume "$old"
  rm "$FAKE/look-silent"
  is_whole
  # Another answer than the one that is right.
  : > "$FAKE/look-other"
  noted update
  refuses 'The update failed, and the version before runs with its data.'
}
backup_the_disk_does_not_take() {
  installed dead-disk
  : > "$FAKE/dead-disk"
  noted backup
  refuses "The backup can't be written. Is the disk full? Nothing is left of it."
  never_says 'Backup verified.'
  nothing_in_backups
  rm "$FAKE/dead-disk"
  is_whole
}
# Backup and update are refused while the server runs, and other commands go on. None
# changes or deletes what is in the folder $1, whatever its name.
refuses_the_folder() {
  newer
  echo 'their part' > "$1/noted.part"
  echo 'their link' > "$1/noted.link"
  echo 'their file' > "$1/theirs.tar"
  # shellcheck disable=SC2016
  instead_of chmod 'echo "$(pwd -P) $*" >> "$FAKE/chmods"'
  for command in check backup update install filing-off; do
    : > "$FAKE/chmods"
    # shellcheck disable=SC2086
    noted $command
    case $command in
      backup | update)
        refuses "$STATE/backups is a link or another disk. Backups are written only to a plain folder there."
        must "the server was not stopped ($command)" is_equal "$(count 'stop ')" 0
        ;;
      *) ends 0 ;;
    esac
    must "the server runs ($command)" runs noted
    is_set pending ''
    must "what is there is as it was ($command)" is_equal "$(cd "$1" && cat noted.part noted.link theirs.tar 2>&1)" 'their part
their link
their file'
    must "nothing else is there ($command)" is_equal "$(find "$1" -type f | wc -l | tr -d ' ')" 3
    must "the rights of other files were set ($command)" [ -s "$FAKE/chmods" ]
    must "its rights are as they were ($command)" is_equal "$(grep -E '(/backups|/elsewhere)( |$)' "$FAKE/chmods")" ''
  done
  rm "$1/noted.part" "$1/noted.link" "$1/theirs.tar"
}
backups_that_are_a_link() {
  installed backups-link
  mv "$STATE/backups" "$T/elsewhere"
  # Git Bash makes a copy without the setting; elsewhere it means nothing.
  MSYS=winsymlinks:sys ln -s "$T/elsewhere" "$STATE/backups"
  must 'it is a link' [ -h "$STATE/backups" ]
  refuses_the_folder "$T/elsewhere"
  OVER=
  # To nowhere, as when the disk it leads to is away.
  rmdir "$T/elsewhere"
  noted backup
  refuses "This folder can't be opened: $STATE/backups"
  must 'the server runs' runs noted
  noted check
  ends 0
}
# A real one is mounted in deploy_container.sh.
backups_on_another_disk() {
  installed backups-disk
  instead_of stat '[ "$*" != "-c %d .." ] || { echo 99999; exit; }'
  refuses_the_folder "$STATE/backups"
  OVER=
  nothing_in_backups
}
backup_that_is_not_in_its_place() {
  installed not-in-place
  # shellcheck disable=SC2016
  instead_of stat 'case "$*" in */backups/noted-*) echo 1:1; exit ;; esac'
  noted backup
  OVER=
  refuses "The backup can't be written. Is the disk full? Nothing is left of it."
  never_says 'Backup verified.'
  nothing_in_backups
  is_whole
}
# Another folder, with a part of its own, comes to where the backups are: right after the
# part was compared, and right after it got its name.
folder_changes_meanwhile() {
  # Only there a directory that was entered stays the same one when it is moved.
  [ -n "$ON_LINUX" ] || { echo '  only on Linux'; return; }
  for at in 'cmp *' 'ln *.tar'; do
    for command in backup update; do
      installed "change-$COUNT"
      COUNT=$((COUNT + 1))
      newer
      mkdir "$T/other"
      echo 'other bytes' > "$T/other/noted.part"
      echo "$STATE/backups" > "$FAKE/change"
      # shellcheck disable=SC2016
      instead_of "${at%% *}" 'case "$*" in '"${at#* }"') "${0##*/}" "$@" || exit
        read -r backups < "$FAKE/change" && mv "$backups" "$FAKE/../entered" && mv "$FAKE/../other" "$backups" && rm "$FAKE/change"
        exit ;; esac'
      noted $command
      OVER=
      must "the folder was changed ($at, $command)" is_gone "$FAKE/change"
      ends 1
      never_says 'Backup verified.'
      says 'Nothing is left of it.'
      must 'nothing is left in the one that was entered' is_equal "$(find "$T/entered" -type f | wc -l | tr -d ' ')" 0
      must 'the other one has no backup' is_equal "$(a_backup)" ''
      must 'the other one is as it was' is_equal "$(cat "$STATE/backups/noted.part")" 'other bytes'
      # A later command doesn't take it for a part that a stop left.
      noted check
      ends 1
      says "This file can't be shown to be from a backup made here, so it isn't deleted."
      never_says 'was written here'
      must 'a later command leaves it' is_equal "$(cat "$STATE/backups/noted.part" 2> /dev/null)" 'other bytes'
      # The right folder comes back. The other one keeps its file.
      mv "$STATE/backups" "$T/other"
      mv "$T/entered" "$STATE/backups"
      noted install
      ends 0
      is_whole
      must 'the other one kept its file' is_equal "$(cat "$T/other/noted.part")" 'other bytes'
      must 'the connection is there' has_connection
    done
  done
}
# Another file, an older backup that is whole, gets the name of the part or of the backup
# in the folder that was entered: right after the comparison, right before the part gets
# its second name, and while the part is deleted, so that an update would load it.
file_changes_meanwhile() {
  installed older
  noted backup
  cp "$(a_backup)" "$ALL/older.tar"
  for at in 'cmp after' 'ln before' 'rm before'; do
    for command in backup update; do
      installed "file-$COUNT"
      COUNT=$((COUNT + 1))
      connection
      newer
      volume=$(setting volume)
      cp "$ALL/older.tar" "$T/other"
      echo "$STATE/backups" > "$FAKE/change"
      change='read -r backups < "$FAKE/change" && mv -f "$FAKE/../other" "$backups/noted.part" && rm "$FAKE/change"'
      case $at in
        cmp*) instead_of cmp '"${0##*/}" "$@" || exit
          '"$change; exit" ;;
        ln*) instead_of ln 'case "$*" in *.tar) '"$change"' ;; esac' ;;
        # Only when the backup has its name.
        rm*) instead_of rm 'case "$*" in *noted.part*) for tar in noted-*.tar; do [ ! -f "$tar" ] || [ ! -f "$FAKE/change" ] || { rm "$FAKE/change"; mv -f "$FAKE/../other" "$tar"; }; done ;; esac' ;;
      esac
      noted $command
      OVER=
      must "the file was changed ($at, $command)" is_gone "$FAKE/change"
      case $at in
        rm*) name=$(a_backup) ;;
        *)
          name=$STATE/backups/noted.part
          never_says 'Backup verified.'
          says "This isn't the file that was written here, so it isn't deleted. Don't restore it, and move it away: "
          says "$(cd "$STATE/backups" && pwd -P)/noted.part"
          says 'Nothing is left of it.'
          ;;
      esac
      ends 1
      must "their file is as it was ($at, $command)" cmp -s "$name" "$ALL/older.tar"
      must 'the server runs' runs noted
      is_set volume "$volume"
      must "the data isn't the older one ($at, $command)" has_connection
      [ $FAILED = 0 ] || return
      rm -f "$name"
      noted install
      ends 0
      is_whole
    done
  done
}
# The backup was verified, and gets replaced or deleted before the update reads it.
backup_changes_before_the_update() {
  installed older-two
  noted backup
  cp "$(a_backup)" "$ALL/older.tar"
  for how in replaced deleted; do
    installed "verified-$how"
    connection
    newer
    volume=$(setting volume)
    [ $how = deleted ] || cp "$ALL/older.tar" "$T/other"
    # shellcheck disable=SC2016
    instead_of docker 'case "$*" in "volume create"*) for tar in "$FAKE"/../home/.local/state/noted-connector/backups/noted-*.tar; do
      [ ! -f "$tar" ] || { rm -f "$tar"; echo done > "$FAKE/change"; [ ! -f "$FAKE/../other" ] || mv "$FAKE/../other" "$tar"; }; done ;; esac'
    noted update
    OVER=
    must "it was $how" [ -s "$FAKE/change" ]
    refuses "The update failed, and the version before runs with its data. The data can't be copied. Is the disk full?"
    must 'the server runs' runs noted
    is_set volume "$volume"
    must 'the connection is there' has_connection
    [ $how = deleted ] || must 'their file is as it was' cmp -s "$(a_backup)" "$ALL/older.tar"
  done
}
# Another file has the name of the part right before it would be made.
file_before_the_part() {
  installed part-before
  newer
  for command in backup update; do
    # shellcheck disable=SC2016
    instead_of ls 'case "$*" in *" .") echo theirs > noted.part ;; esac'
    noted $command
    OVER=
    refuses "No backup is made while this file is there. Move or delete it, then run this again: $(cd "$STATE/backups" && pwd -P)/noted.part"
    must "their file is there ($command)" is_equal "$(cat "$STATE/backups/noted.part")" theirs
    must "the server was not stopped ($command)" is_equal "$(count 'stop ')" 0
    rm -f "$STATE/backups/noted.part"
  done
}
# A part of a backup whose number isn't there: left by an older deploy/noted, or the number
# got lost.
part_without_a_number() {
  installed part-unnumbered
  echo 'a sign-in' > "$STATE/backups/noted.part"
  noted check
  ends 1
  says "This file can't be shown to be from a backup made here, so it isn't deleted. It may hold your OneDrive sign-in. Move or delete it before the next backup: $(cd "$STATE/backups" && pwd -P)/noted.part"
  never_says 'was written here'
  must 'it was left' is_equal "$(cat "$STATE/backups/noted.part")" 'a sign-in'
  # The next backup names the file that is in its way, and not the folder or the disk.
  for name in noted.part noted.link; do
    rm -f "$STATE/backups/noted.part"
    echo 'a sign-in' > "$STATE/backups/$name"
    noted backup
    refuses "No backup is made while this file is there. Move or delete it, then run this again: $(cd "$STATE/backups" && pwd -P)/$name"
    must "the server was not stopped ($name)" is_equal "$(count 'stop ')" 0
    must "$name was left" is_equal "$(cat "$STATE/backups/$name")" 'a sign-in'
  done
}
# The part is moved to another name while it is written: nobody can say that it is gone.
part_is_moved() {
  installed part-moved
  # shellcheck disable=SC2016
  instead_of cmp 'mv noted.part moved'
  noted backup
  OVER=
  refuses "The backup can't be written. Is the disk full?"
  never_says 'Nothing is left'
  never_says 'Backup verified.'
  says "A file of a backup was moved while it was written, and it holds your OneDrive sign-in. Look for it and delete it. It was: "
  must 'it is there' [ -s "$STATE/backups/moved" ]
}
# Each name is deleted, and said, by itself.
each_file_that_stays_is_said() {
  for stays in noted.link noted.part 'noted.part noted.link'; do
    installed "stays-$COUNT"
    COUNT=$((COUNT + 1))
    # As a stop leaves them: the file a backup wrote, under both names, and its number.
    echo 1 > "$STATE/backups/noted.part"
    ln "$STATE/backups/noted.part" "$STATE/backups/noted.link"
    stat -c %i "$STATE/backups/noted.part" > "$STATE/part-number"
    # shellcheck disable=SC2016
    instead_of rm 'bad=0; for a; do case "$a" in -*) ;; *) case " '"$stays"' " in *" $a "*) bad=1 ;; *) rm -f -- "$a" ;; esac ;; esac; done; exit $bad'
    noted check
    OVER=
    ends 1
    for name in noted.part noted.link; do
      case " $stays " in
        *" $name "*) says "Delete it: $(cd "$STATE/backups" && pwd -P)/$name" ;;
        *)
          never_says "$name"
          must "$name is gone" is_gone "$STATE/backups/$name"
          ;;
      esac
    done
    noted check
    ends 0
    nothing_in_backups
  done
}
part_that_stays() {
  installed part-stays
  # shellcheck disable=SC2016
  instead_of rm 'case "$*" in *noted.part*) exit 1 ;; esac'
  : > "$FAKE/dead-disk"
  noted backup
  refuses "The backup can't be written. Is the disk full?"
  never_says 'Nothing is left'
  says "it holds your OneDrive sign-in. Delete it: $(cd "$STATE/backups" && pwd -P)/noted.part"
  must 'it is there' [ -s "$STATE/backups/noted.part" ]
  rm "$FAKE/dead-disk"
  noted check
  ends 1
  says 'noted.part'
  # It is never written over: that is known before the server is stopped.
  : > "$FAKE/calls"
  noted backup
  refuses "No backup is made while this file is there. Move or delete it, then run this again: $(cd "$STATE/backups" && pwd -P)/noted.part"
  must 'the server was not stopped' is_equal "$(count 'stop ')" 0
  OVER=
  noted check
  ends 0
  never_says 'noted.part'
  nothing_in_backups
  # An update that fails says it too, and one that is whole.
  installed part-stays-2
  newer
  # shellcheck disable=SC2016
  instead_of rm 'case "$*" in *noted.part*) exit 1 ;; esac'
  : > "$FAKE/dead-disk"
  noted update
  refuses "The backup before it can't be written. Is the disk full?"
  never_says 'Nothing is left'
  says 'Delete it: '
  OVER=
  rm "$FAKE/dead-disk"
  noted check
  # shellcheck disable=SC2016
  instead_of rm 'case "$*" in *noted.part*) exit 1 ;; esac'
  noted backup
  OVER=
  ends 0
  says 'Backup verified.'
  says 'Delete it: '
}
# A stop while the data is read or written, of deploy/noted alone (kill) and of all it
# started too (Ctrl-C): it says so, once, whatever the step does with its own messages.
stop_says_so() {
  for at in 'sort=name 1 backup' 'sort=name 2 backup' 'sort=name 1 update' 'xpf 1 update' 'xpf 1 restore'; do
    for all in '' yes; do
      installed "says-stop-$COUNT"
      COUNT=$((COUNT + 1))
      newer
      # shellcheck disable=SC2086
      set -- $at
      [ "$3" != restore ] || {
        noted backup
        set -- "$1" "$2" restore "$(a_backup)"
        : > "$FAKE/calls"
      }
      echo "$2" > "$FAKE/kill-step"
      echo 0 > "$FAKE/steps"
      # shellcheck disable=SC2016
      instead_of docker 'case "$*" in *'"$1"'*)
        read -r n < "$FAKE/steps"; read -r at < "$FAKE/kill-step"; n=$((n + 1)); echo $n > "$FAKE/steps"
        [ $n != "$at" ] || { read -r pid < "$FAKE/pid"; kill -TERM "$pid"; [ -z "'$all'" ] || { kill -TERM "$PPID"; exit 143; }; } ;; esac'
      shift 2
      noted "$@"
      OVER=
      must "the stop's code ($at $all)" is_equal "$CODE" 130
      says 'Stopped. Run the same command again, or "deploy/noted install" to put the connector right.'
      must 'it is said once' is_equal "$(printf '%s\n' "$OUT" | grep -c '^Stopped\.')" 1
      never_says 'Nothing is left'
      must 'no part is left' is_equal "$(find "$STATE/backups" -name 'noted.*' | wc -l | tr -d ' ')" 0
      must 'the server runs' runs noted
      must 'it was started once at most' [ "$(count 'start ')" -le 1 ]
      noted install
      ends 0
      is_whole
      [ $FAILED = 0 ] || { echo "    stopped at: $at $all"; return; }
    done
  done
}
# The shell that has the traps never runs a group or a function with its messages turned
# away: a stop there would say nothing. A subshell or a pipe may.
messages_stay_on() {
  names=$(sed -n 's/^\([a-z_]*\)() .*/\1/p' "$NOTED" | paste -sd '|' -)
  must 'the functions were found' [ "${#names}" -gt 400 ]
  found=$(tr -d '\r' < "$NOTED" | grep -nE "((^|[;&|!{]|if|then|do|else) +($names)( [^|()]*)?|\}) 2> ?[^ ]+( *$| [^|]| \|\|)")
  [ -z "$found" ] || not_ok 'a stop would say nothing there' "$found"
}
lock_cannot_be_written() {
  installed no-lock
  rm "$STATE/lock"
  mkdir "$STATE/lock"
  noted check
  refuses "This folder can't be written: $STATE"
}
# Kills a backup and an update before each step they take in the folder, between the calls
# of Docker that [stopped_backup] and [stopped_update] have. The next command may be one
# that only looks.
part_goes_with_the_next_command() {
  for command in backup update; do
    at=1 seen=0
    while :; do
      installed "part-$COUNT"
      COUNT=$((COUNT + 1))
      newer
      echo $at > "$FAKE/kill-step"
      echo 0 > "$FAKE/steps"
      for tool in rm ln sync cmp date stat; do
        # shellcheck disable=SC2016
        instead_of $tool 'case "$0 $*" in */sync* | */date* | *noted.part* | *noted.link* | */stat* | */cmp*)
          read -r n < "$FAKE/steps"; read -r at < "$FAKE/kill-step"; n=$((n + 1)); echo $n > "$FAKE/steps"
          [ $n != "$at" ] || { read -r pid < "$FAKE/pid"; kill -9 "$pid"; exit 1; } ;; esac'
      done
      noted $command
      OVER=
      read -r last < "$FAKE/steps"
      [ "$last" -ge $at ] || break
      must "it was stopped ($at)" [ "$CODE" -gt 1 ]
      [ -z "$ON_LINUX" ] || /bin/sleep 0.05
      [ ! -e "$STATE/backups/noted.part" ] || seen=$((seen + 1))
      noted check
      must "$command: no part is left after a stop before step $at" is_equal "$(find "$STATE/backups" -name 'noted.*' | wc -l | tr -d ' ')" 0
      must "$command: no number is kept after a stop before step $at" is_gone "$STATE/part-number"
      file=$(a_backup)
      [ -z "$file" ] || must "what has a name is whole ($at)" tar -tf "$file" > /dev/null
      [ $FAILED = 0 ] || return
      at=$((at + 1))
      rm -rf "${T:?}"
    done
    must "some of the stops left a part ($seen)" [ $seen -gt 2 ]
    echo "  stopped before each of its $last steps in the folder: $command"
  done
}
token_changed_before_a_stop() {
  installed token-stop
  IN="${TOKEN}2
" && noted install --change --proxy tunnel
  at=$(grep -n '/token/new' "$FAKE/calls" | cut -d: -f1)
  installed token-stop-2
  : > "$FAKE/calls"
  echo "$at" > "$FAKE/kill-after"
  IN="${TOKEN}2
" && noted install --change --proxy tunnel
  rm "$FAKE/kill-after"
  must 'the new token is there' is_equal "$(cat "$FAKE"/volumes/noted-tunnel-*/token)" "${TOKEN}2"
  must 'the tunnel is still the old one' is_equal "$(count 'run -d --name noted-tunnel')" 0
  IN="${TOKEN}2
" && noted install
  ends 0
  must 'the tunnel is a new one' is_equal "$(count 'run -d --name noted-tunnel')" 1
  is_whole
}
no_buildx() {
  fresh no-buildx
  echo "buildx*|docker: 'buildx' is not a docker command." > "$FAKE/fail"
  install_all
  refuses "Docker can't build here. Install its plugin buildx"
  must 'nothing was saved' is_gone "$STATE/deployment"
  # With the tools' image gone, every command would build it.
  installed no-buildx-2
  noted backup
  file=$(a_backup)
  rm "$FAKE/images/$(setting tools | cut -d: -f2)"
  echo "buildx*|docker: 'buildx' is not a docker command." > "$FAKE/fail"
  for command in update backup "restore $file" 'probe x' filing-on filing-off replace-owner install; do
    : > "$FAKE/calls"
    # shellcheck disable=SC2086
    noted $command
    refuses "Docker can't build here. Install its plugin buildx"
    must "nothing was built ($command)" is_equal "$(count 'build --platform')" 0
    must "the server was not stopped ($command)" runs noted
  done
  # An update builds, whatever is there.
  installed no-buildx-3
  echo "buildx*|docker: 'buildx' is not a docker command." > "$FAKE/fail"
  noted update
  refuses "Docker can't build here. Install its plugin buildx"
  must 'nothing was built' is_equal "$(count 'build --platform')" 0
}
backup_without_links() {
  installed no-links
  newer
  instead_of ln 'exit 1'
  for command in backup update; do
    noted $command
    refuses "The disk of $STATE/backups keeps no hard links, which a backup needs."
    must "the server was not stopped ($command)" is_equal "$(count 'stop ')" 0
  done
  OVER=
  nothing_in_backups
}
update_with_open_backups() {
  installed open-backups
  echo 2 > "$FAKE/version-server"
  mkdir "$T/bin2"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\ncase $3 in *.part) echo "-rwxrwxrwx 1 $(id -u) 0" ;; *) PATH="%s"; exec ls "$@" ;; esac\n' "$ALL/bin:$REAL_PATH" > "$T/bin2/ls"
  chmod 755 "$T/bin2/ls"
  # Before the other `ls`, where there is one.
  mv "$ALL/bin" "$ALL/bin-kept"
  cp -Rp "$ALL/bin-kept" "$ALL/bin"
  sed "s|$ALL/bin:|$ALL/bin-kept:|" "$T/bin2/ls" > "$T/ls"
  cp "$T/ls" "$ALL/bin/ls" && chmod 755 "$ALL/bin/ls"
  noted update
  first="$CODE $OUT"
  installed open-backups-2
  noted remove
  /bin/sleep 1.1
  IN="$TOKEN
" && noted install
  second="$CODE $OUT"
  rm -rf "${ALL:?}/bin"
  mv "$ALL/bin-kept" "$ALL/bin"
  for OUT in "$first" "$second"; do
    CODE=${OUT%% *}
    refuses 'Others could open a backup in'
  done
}
names_the_volume_before_it_fails() {
  installed update-named
  old=$(setting volume)
  echo 2 > "$FAKE/version-server"
  echo 'run -d --name noted *|a fault of Docker' > "$FAKE/fail"
  noted update
  ends 1
  says "deploy/noted remove --volume $old"
  must 'another volume is used' [ "$(setting volume)" != "$old" ]
}
sign_in_that_ended() {
  installed ended
  sign_in
  : > "$(data)/ended"
  noted check
  ends 1
  says "Microsoft doesn't take the connector's sign-in any more. Sign in again: $ORIGIN/setup"
  rm "$(data)/ended"
  noted check
  ends 0
  says "The connector keeps a sign-in to Microsoft. Only its next use shows whether Microsoft still takes it."
}
files_for_one_account() {
  installed one-account
  filing_on
  must 'the server has the account' asked '--onedrive-filing --onedrive-filing-account aaaaaaaaaaaaaaaaaaaaaaaa'
  # Another account passes: the server that runs is for the first.
  sign_in bbbbbbbbbbbbbbbbbbbbbbbb
  noted probe x
  ends 0
  must 'the server files for nobody yet' may_not_file
  noted filing-on
  ends 0
  must 'the server has the new one' asked '--onedrive-filing-account bbbbbbbbbbbbbbbbbbbbbbbb'
  # Without a pass there is no account, and the server isn't made to file for any.
  rm "$FAKE/probe"
  noted probe x
  ends 1
  : > "$FAKE/calls"
  noted install --change --port 9000
  ends 0
  must 'it files for nobody' is_equal "$(count --onedrive-filing)" 0
}

# --- stopped at every step ---

# Kills the command $2... before each of its calls of Docker in turn, from the state
# $1 on. Then $AFTER must put all right, and nothing that was there may be gone.
stopped_at_every_step() {
  from=$1
  shift
  at=$FIRST
  while :; do
    installed "stop-$COUNT" "$from"
    COUNT=$((COUNT + 1))
    [ -z "$SETUP" ] || $SETUP
    echo $at > "$FAKE/kill"
    IN="$TOKEN
" && noted "$@"
    read -r last < "$FAKE/count"
    rm "$FAKE/kill"
    [ "$last" -ge $at ] || break
    [ -z "$ON_LINUX" ] || /bin/sleep 0.05
    # Two backups in one second would have one name; between real ones is a build.
    [ "$AFTER" != update ] || /bin/sleep 1.1
    IN="$TOKEN
"
    # shellcheck disable=SC2086
    noted $AFTER
    [ "$CODE" = 0 ] || not_ok "after a stop before call $at ($(sed -n "${at}p" "$FAKE/calls" | cut -c 1-80)) it can't go on" "$OUT"
    is_whole
    $STILL
    [ $FAILED = 0 ] || { echo "    stopped before call $at of: $*"; return; }
    at=$((at + STEP))
    rm -rf "${T:?}"
  done
  echo "  stopped before each of its $last calls: $*"
}
# Every STEP-th call from the FIRST on: the parts of a run side by side.
STEP=${STEP:-1} FIRST=${FIRST:-1}
still_connected() { must 'the connection is there' has_connection; }
still_filing() { still_connected && is_set filing on; }
newer() { echo 2 > "$FAKE/version-server"; }
no_more() { :; }

stopped_install() {
  fresh bare
  SETUP='' AFTER="install --address $ORIGIN --app-id $APP --proxy tunnel" STILL=no_more
  stopped_at_every_step bare install --address "$ORIGIN" --app-id "$APP" --proxy tunnel
}
stopped_change() {
  SETUP='' AFTER='install' STILL=still_connected
  stopped_at_every_step installed install --change --port 9000 --proxy tunnel
}
stopped_update() {
  SETUP=newer AFTER='install' STILL=still_connected
  stopped_at_every_step installed update
  SETUP=newer AFTER='update'
  STEP=5 stopped_at_every_step installed update
}
stopped_backup() {
  SETUP='' AFTER='install' STILL=still_connected
  stopped_at_every_step installed backup
}
stopped_restore() {
  installed with-backup
  noted backup
  cp "$(a_backup)" "$ALL/the.tar"
  SETUP='' AFTER='install' STILL=still_connected
  stopped_at_every_step installed restore "$ALL/the.tar"
}
stopped_replace_owner() {
  SETUP='' AFTER='install' STILL=still_connected
  stopped_at_every_step installed replace-owner
}
stopped_filing() {
  installed filing-ready
  filing_on
  SETUP='' AFTER='install' STILL=still_connected
  stopped_at_every_step filing-ready filing-off
}
# Whatever is done of it, the server may do what the settings say once it is put right.
files_as_set() { still_connected && if [ "$(setting filing)" = on ]; then may_file; else may_not_file; fi || not_ok 'the server files, or not, against the settings'; }
stopped_probe() {
  installed filing-ready-2
  filing_on
  SETUP='' AFTER='install' STILL=files_as_set
  stopped_at_every_step filing-ready-2 probe x
}
stopped_remove() {
  SETUP='' AFTER='install' STILL=still_connected
  stopped_at_every_step installed remove
}

TESTS='computer_is_refused programs_are_missing no_rights_to_docker rights_of_the_state one_at_a_time
locks_that_hold_nobody settings_are_read_not_run installs asks_for_what_is_missing refuses_what_cannot_be own_proxy
installs_again starts_what_is_stopped volume_without_container container_without_volume other_values_are_refused
changes_a_value a_new_token port_is_taken disk_is_full settings_cannot_be_written things_of_others volume_elsewhere
server_that_says_nothing checks checks_each_part nothing_is_installed filing_needs_the_pass probe_fails
probe_is_stopped probe_of_another_account account_changes_and_back probe_ends_filing check_says_what_runs account_changes backs_up
backup_that_others_could_open backup_of_a_stopped_server backup_with_a_full_disk backup_the_disk_does_not_take backup_that_reads_back_wrong
backup_never_over_a_file part_without_a_number restores restore_of_no_backup restore_without_a_volume replaces_the_owner_key updates
update_goes_back update_cannot_be_built update_with_a_full_disk image_is_gone removes removes_data_by_name
check_after_a_stop filing_starts_the_server commands_without_a_volume docs_have_the_options pages_name_what_is_there states_are_as_the_script
docker_does_not_say what_stays_is_said_or_not data_after_a_stopped_remove server_that_does_not_start_again
a_look_that_says_nothing starts_only_what_it_stopped backups_that_are_a_link backups_on_another_disk
backup_that_is_not_in_its_place folder_changes_meanwhile file_changes_meanwhile backup_changes_before_the_update file_before_the_part part_is_moved each_file_that_stays_is_said part_that_stays stop_says_so messages_stay_on lock_cannot_be_written part_goes_with_the_next_command token_changed_before_a_stop no_buildx backup_without_links
update_with_open_backups names_the_volume_before_it_fails sign_in_that_ended files_for_one_account
failed_change failed_backup failed_update failed_restore failed_remove failed_remove_data
stopped_install stopped_change
stopped_update stopped_backup stopped_restore stopped_replace_owner stopped_filing stopped_probe stopped_remove'

OUT=''
fresh installed
install_all
[ "$CODE" = 0 ] || not_ok 'the first install' "$OUT"
connection
BAD=''
# shellcheck disable=SC2048
for test in ${*:-$TESTS}; do
  FAILED=0
  $test
  if [ $FAILED = 0 ]; then echo "ok: $test"; else
    echo "NOT OK: $test"
    BAD="$BAD $test"
  fi
done
[ -z "$BAD" ] || { echo "Failed:$BAD"; exit 1; }
echo 'NOTED_DEPLOY_OK'
