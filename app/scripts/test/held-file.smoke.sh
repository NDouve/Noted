#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Smoke test: a running noted_mcp, and a page another process has locked, both
# survive a replacement of the installed server.
#
#   bash app/scripts/test/held-file.smoke.sh PACKAGE_DIR
#
# Installs the package into a temporary XDG_DATA_HOME. Another process takes a
# POSIX (fcntl) lock on a page file. The server reads that page, the package is
# installed again while it runs, it keeps answering, a new one starts from the
# new file, and the page and the lock are as they were. POSIX locks are
# advisory: this does not show that a lock stops a reader or a writer. Needs
# dart on PATH. Exits 1 on the first thing that is not as expected.

set -euo pipefail

[ $# -eq 1 ] || {
  echo 'usage: held-file.smoke.sh PACKAGE_DIR' >&2
  exit 2
}
package=$(CDPATH='' cd -- "$1" && pwd)
scripts=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
repo=$(dirname -- "$(dirname -- "$scripts")")
root=$(mktemp -d)
pids=()
clean() {
  local p
  for p in "${pids[@]}"; do kill "$p" 2> /dev/null || true; done
  rm -rf -- "$root"
}
trap clean EXIT

# Compiled first: the Flutter SDK's dart command needs the real HOME.
dart compile exe "$repo/packages/noted_mcp/test/lock_holder.dart" -o "$root/holder" > /dev/null

export HOME=$root/home
export XDG_DATA_HOME=$root/xdg
mkdir -p "$HOME" "$root/data/pages"
page=$root/data/pages/a000000000000001.canvas
cat > "$page" <<'PAGE'
{
  "nodes": [
    {"id":"n1","type":"text","x":0,"y":0,"width":100,"height":40,"text":"","noted":{"type":"noted.note","v":1,"rev":"r","data":{"document":{"type":"page","children":[{"type":"paragraph","data":{"delta":[{"insert":"zebra socks"}]}}]}}}}
  ],
  "edges": [],
  "noted": {"format":1,"pageId":"a000000000000001","parentId":null,"title":"Packing list","order":0,"ai":"open"}
}
PAGE
cp "$page" "$root/page.before"

fail() {
  echo "FAIL $*"
  exit 1
}
ok() { echo "ok   $*"; }

bash "$scripts/install-mcp-linux.sh" "$package" > /dev/null || fail 'the package did not install'
server=$XDG_DATA_HOME/noted/mcp/noted_mcp

# The lock is held by another process until its input closes.
mkfifo "$root/hold-in" "$root/hold-out"
"$root/holder" "$page" keep < "$root/hold-in" > "$root/hold-out" &
holder=$!
pids+=("$holder")
exec 5> "$root/hold-in" 6< "$root/hold-out"
line=
IFS= read -r -t 30 line <&6 && [ "$line" = locked ] || fail 'the page file was not locked'
# True when another process can't take the lock.
held() { ! "$root/holder" "$page" keep < /dev/null > /dev/null 2>&1; }
held || fail 'a second process could lock the page file'
ok 'another process holds a lock on the page file'

# start NAME IN_FD OUT_FD: a server over two pipes.
start() {
  mkfifo "$root/$1-in" "$root/$1-out"
  "$server" --data-dir "$root/data" < "$root/$1-in" > "$root/$1-out" 5>&- &
  pids+=("$!")
  eval "exec $2> '$root/$1-in' $3< '$root/$1-out'"
}
# ask IN_FD OUT_FD REQUEST: the server's answer in $answer.
ask() {
  printf '%s\n' "$3" >&"$1"
  IFS= read -r -t 30 answer <&"$2" || fail "no answer to $3"
}
initialize='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}'
read_page='{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"read_page","arguments":{"page_id":"a000000000000001"}}}'

start first 3 4
first=${pids[-1]}
ask 3 4 "$initialize"
[[ $answer == *'"name":"noted"'* ]] || fail "initialize: $answer"
printf '%s\n' '{"jsonrpc":"2.0","method":"notifications/initialized"}' >&3
ask 3 4 '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_pages","arguments":{}}}'
[[ $answer == *'Packing list'* ]] || fail "list_pages: $answer"
ask 3 4 "$read_page"
[[ $answer == *'zebra socks'* ]] || fail "read_page: $answer"
held || fail 'the lock was lost'
cmp -s "$page" "$root/page.before" || fail 'the page file changed'
ok 'the installed server lists and reads the locked page and leaves it as it was'

before=$(stat -c %i "$server")
bash "$scripts/install-mcp-linux.sh" "$package" > /dev/null || fail 'the install over a running server failed'
[ "$(stat -c %i "$server")" != "$before" ] || fail 'the server file was not replaced'
kill -0 "$first" 2> /dev/null || fail 'the running server ended'
ask 3 4 "$read_page"
[[ $answer == *'zebra socks'* ]] || fail "read_page after the replacement: $answer"
ok 'the running server keeps answering after its file was replaced'

start second 7 8
ask 7 8 "$initialize"
[[ $answer == *'"name":"noted"'* ]] || fail "the new server: $answer"
ok 'a server started from the new file answers'

held || fail 'the lock was lost'
exec 5>&-
wait "$holder" || fail 'the lock holder failed'
! held || fail 'the page file stayed locked'
cmp -s "$page" "$root/page.before" || fail 'the page file changed'
ok "the lock stayed the other process's until it let go"
exec 3>&- 7>&-
echo 'held-file smoke: all checks passed'
