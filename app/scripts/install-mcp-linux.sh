#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Installs the MCP server (noted_mcp) on Linux, for its owner only:
#
#   bash install-mcp-linux.sh [--target DIR] [PACKAGE_DIR]
#
# PACKAGE_DIR holds noted_mcp and noted_mcp.version (default: this script's
# folder). DIR is ${XDG_DATA_HOME:-$HOME/.local/share}/noted/mcp unless given,
# other files in it are left alone. A folder this script makes is for its owner
# only; one that exists and is open to others is refused and left as it is.
#
# The new server is copied beside the old one, must answer as noted_mcp of the
# package's version, and is then renamed over it: a running server keeps the
# old file. When anything fails, the old version stays.

set -euo pipefail
umask 077

die() {
  echo "install-mcp-linux: $*" >&2
  exit 1
}

target=
given=
package=
while [ $# -gt 0 ]; do
  case $1 in
    --target)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--target needs a folder"
      target=$2
      given=1
      shift 2
      ;;
    -*) die "unknown option: $1" ;;
    *)
      [ -z "$package" ] || die "more than one package folder"
      package=$1
      shift
      ;;
  esac
done
[ -n "$package" ] || package=$(dirname -- "${BASH_SOURCE[0]}")

# A folder that may be written to: not a link, and the user's own.
check_folder() {
  [ ! -L "$1" ] || die "$1 is a symbolic link; nothing installed"
  [ -e "$1" ] || return 0
  [ -d "$1" ] || die "$1 is not a folder; nothing installed"
  [ -O "$1" ] || die "$1 belongs to another user; nothing installed"
}

if [ -z "$given" ]; then
  data=${XDG_DATA_HOME:-}
  # The XDG specification: a relative path there is ignored.
  if [ -n "$data" ] && [[ $data != /* ]]; then
    echo "install-mcp-linux: ignoring XDG_DATA_HOME, a relative path ($data)" >&2
    data=
  fi
  if [ -z "$data" ]; then
    [[ ${HOME:-} == /* ]] || die "HOME is not an absolute path"
    data=$HOME/.local/share
  fi
  check_folder "${data%/}/noted"
  target=${data%/}/noted/mcp
fi
# "link/" would be followed by the checks.
while [[ $target == ?*/ ]]; do target=${target%/}; done
[[ $target == /* ]] || die "the target must be an absolute path: $target"
# "link/." is the folder behind the link, so the last part must be a real name.
case $target/ in
  */./* | */../*) die "the target must have no '.' or '..' part: $target" ;;
esac

# The whole package, before anything is made.
for f in noted_mcp noted_mcp.version; do
  [ -f "$package/$f" ] && [ ! -L "$package/$f" ] && [ -s "$package/$f" ] ||
    die "the package is incomplete: $package/$f is missing, empty or not a plain file"
done
version=$(cat -- "$package/noted_mcp.version")
version=${version%$'\r'}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]] ||
  die "$package/noted_mcp.version is not a server version"
[ "$(head -c 4 -- "$package/noted_mcp" | od -An -tx1 | tr -d ' \n')" = 7f454c46 ] ||
  die "$package/noted_mcp is not a Linux program"

check_folder "$target"
# Only a folder made here gets its mode set.
made=
if [ -e "$target" ]; then
  mode=$(stat -c %a -- "$target")
  (((8#$mode & 8#077) == 0)) ||
    die "$target is open to others (mode $mode) and is left as it is. If it is for noted_mcp alone, run: chmod 700 '$target'; otherwise give another --target"
else
  made=1
fi
mkdir -p -- "$target"
check_folder "$target"
for f in noted_mcp noted_mcp.version noted_mcp.install.lock; do
  if [ -e "$target/$f" ] || [ -L "$target/$f" ]; then
    [ ! -L "$target/$f" ] && [ -f "$target/$f" ] && [ -O "$target/$f" ] ||
      die "$target/$f is not a plain file of yours; nothing installed"
  fi
done
[ -z "$made" ] || chmod 700 -- "$target"

# One install at a time.
exec 9>> "$target/noted_mcp.install.lock"
flock -n 9 || die "another install into $target is running"

stage=
swapping=
finish() {
  local status=$? f kept=
  if [ -n "$swapping" ]; then
    for f in noted_mcp noted_mcp.version; do
      if [ -e "$stage/old-$f" ]; then
        [ "$stage/old-$f" -ef "$target/$f" ] || mv -fT -- "$stage/old-$f" "$target/$f" || kept=1
      else
        rm -f -- "$target/$f" || kept=1
      fi
    done
  fi
  if [ -n "$kept" ]; then
    echo "install-mcp-linux: the old version could not be put back; it is in $stage" >&2
  elif [ -n "$stage" ]; then
    rm -rf -- "$stage"
  fi
  exit "$status"
}
trap finish EXIT
trap 'exit 130' HUP INT TERM

stage=$(mktemp -d "$target/.install.XXXXXX")
cp -- "$package/noted_mcp" "$stage/noted_mcp"
printf '%s' "$version" > "$stage/noted_mcp.version"
chmod 700 "$stage/noted_mcp"
chmod 600 "$stage/noted_mcp.version"

# The staged copy is started once, with an empty folder as its home and data
# folder, and asked who it is.
answers() {
  local empty=$stage/empty line='' pid
  mkdir "$empty"
  mkfifo "$stage/in" "$stage/out"
  env HOME="$empty" XDG_DATA_HOME="$empty" timeout 30 "$stage/noted_mcp" \
    --data-dir "$empty" < "$stage/in" > "$stage/out" 2> /dev/null 9>&- &
  pid=$!
  exec 3> "$stage/in" 4< "$stage/out"
  # A server that already ended must not end this script with SIGPIPE.
  trap '' PIPE
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"install","version":"1"}}}' >&3 2> /dev/null || true
  trap - PIPE
  IFS= read -r -t 30 line <&4 || true
  exec 3>&- 4<&-
  kill "$pid" 2> /dev/null || true
  wait "$pid" 2> /dev/null || true
  [[ $line == *'"name":"noted"'* && $line == *"\"version\":\"$version\""* ]]
}
answers || die "the package's server did not answer as noted_mcp $version; nothing installed"

# Second names for the old files, to put back if a rename fails.
for f in noted_mcp noted_mcp.version; do
  [ ! -e "$target/$f" ] || ln -- "$target/$f" "$stage/old-$f"
done
swapping=1
mv -fT -- "$stage/noted_mcp" "$target/noted_mcp"
mv -fT -- "$stage/noted_mcp.version" "$target/noted_mcp.version"
swapping=

# Stages of earlier runs that were killed, named as mktemp names them above.
# Under the lock no run is using one. Only after a success: one of them may hold
# the last copy of an old version.
for old in "$target"/.install.??????; do
  if [[ ${old##*/} =~ ^\.install\.[[:alnum:]]{6}$ ]] && [ -d "$old" ] && [ ! -L "$old" ] && [ -O "$old" ]; then
    rm -rf -- "$old" || echo "install-mcp-linux: could not remove $old" >&2
  fi
done

echo "Installed noted_mcp $version in $target"
echo "Give your AI client the command $target/noted_mcp (stdio)."
