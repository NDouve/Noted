#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Tests of package-mcp-linux.sh and install-mcp-linux.sh:
#
#   bash app/scripts/test/mcp-linux.tests.sh [PACKAGE_DIR]
#
# PACKAGE_DIR is a built package (noted_mcp-linux-x64); without it one is built.
# Everything is in a temporary folder, HOME and XDG_DATA_HOME included. Needs
# Linux, and root or passwordless sudo for the other-user case. Exits 1 when a
# check fails.

set -uo pipefail

scripts=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
pack=$scripts/package-mcp-linux.sh
install=$scripts/install-mcp-linux.sh
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT

if [ $# -gt 0 ]; then
  good=$(CDPATH='' cd -- "$1" && pwd) || exit 1
else
  bash "$pack" --out "$root/built" || exit 1
  good=$root/built/noted_mcp-linux-x64
fi
export HOME=$root/home
export XDG_DATA_HOME=$root/xdg
mkdir "$HOME"

failed=0
expect() { # expect WHAT COMMAND...
  local what=$1
  shift
  if "$@"; then echo "ok   $what"; else
    echo "FAIL $what"
    failed=$((failed + 1))
  fi
}
mode() { stat -c %a -- "$1"; }
is() { [ "$1" = "$2" ] || {
  echo "     got '$1', expected '$2'"
  return 1
}; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
# The installer must fail and say why.
refuses() { # refuses TEXT ARGS...
  local text=$1 out status
  shift
  out=$(bash "$install" "$@" 2>&1)
  status=$?
  [ "$status" -ne 0 ] && [[ $out == *"$text"* ]] || {
    echo "     exit $status: $out"
    return 1
  }
}
installs() {
  local out
  out=$(bash "$install" "$@" 2>&1) || {
    echo "     $out"
    return 1
  }
}
# An installed old version, with a file of the server's beside it.
old_install() {
  mkdir -m 700 "$1"
  echo 'old server' > "$1/noted_mcp"
  echo '0.0.1' > "$1/noted_mcp.version"
  echo 'other' > "$1/other.json"
}
untouched() {
  [ "$(cat "$1/noted_mcp")" = 'old server' ] && [ "$(cat "$1/noted_mcp.version")" = '0.0.1' ] &&
    [ "$(cat "$1/other.json")" = other ] && [ -z "$(find "$1" -name '.install.*')" ]
}
half() { # half NAME: a copy of the good package, to break
  cp -r -- "$good" "$root/$1"
  echo "$root/$1"
}

# --- The package -----------------------------------------------------------

version=$(sed -n 's/^version:[[:space:]]*\([^[:space:]]*\).*/\1/p' "$scripts/../../packages/noted_mcp/pubspec.yaml")
expect "the version file is the server's version with no newline" cmp -s <(printf '%s' "$version") "$good/noted_mcp.version"
expect 'the package carries the installer' cmp -s "$install" "$good/install-mcp-linux.sh"

# A tree with only the scripts and the two pubspecs, and a dart that notes that
# it was called.
fake=$root/repo
mkdir -p "$fake/app/scripts" "$fake/packages/noted_mcp" "$root/bin"
cp "$pack" "$install" "$fake/app/scripts/"
cat > "$root/bin/dart" <<'DART'
#!/bin/sh
echo called >> "$DART_CALLS"
while [ "$1" != -o ]; do shift; done
echo built > "$2"
DART
chmod +x "$root/bin/dart"
export DART_CALLS=$root/dart-calls
fake_pack() { # fake_pack APP_PUBSPEC SERVER_PUBSPEC
  rm -rf -- "$DART_CALLS" "$root/fake-out"
  printf '%b' "$1" > "$fake/app/pubspec.yaml"
  printf '%b' "$2" > "$fake/packages/noted_mcp/pubspec.yaml"
  PATH=$root/bin:$PATH bash "$fake/app/scripts/package-mcp-linux.sh" --out "$root/fake-out" > /dev/null 2>&1
}
stops_before_compiling() { ! fake_pack "$1" "$2" && absent "$DART_CALLS" && absent "$root/fake-out"; }
expect 'no version: line in the app pubspec: fails before compiling' stops_before_compiling 'name: app\n' 'version: 1.2.3\n'
expect 'no version: line in the server pubspec: fails before compiling' stops_before_compiling 'version: 1.0.0+1\n' 'name: noted_mcp\n'
expect 'both lines, with CRLF: it compiles' fake_pack 'version: 1.0.0+1\r\n' 'version: 1.2.3\r\n'
expect 'the CR is not part of the version' cmp -s <(printf '1.2.3') "$root/fake-out/noted_mcp-linux-x64/noted_mcp.version"
rm "$root/bin/dart"

# --- Where it goes, and for whom --------------------------------------------

installs_with_mask() { (umask "$1" && installs "$good"); }
for mask in 000 777; do
  export XDG_DATA_HOME=$root/data-$mask
  mkdir -m 755 "$XDG_DATA_HOME"
  dir=$XDG_DATA_HOME/noted/mcp
  expect "installs under XDG_DATA_HOME with umask $mask" installs_with_mask "$mask"
  expect "umask $mask: noted is 700" is "$(mode "$XDG_DATA_HOME/noted")" 700
  expect "umask $mask: mcp is 700" is "$(mode "$dir")" 700
  expect "umask $mask: the server is 700" is "$(mode "$dir/noted_mcp")" 700
  expect "umask $mask: the version file is 600" is "$(mode "$dir/noted_mcp.version")" 600
  expect "umask $mask: the server is the package's" cmp -s "$good/noted_mcp" "$dir/noted_mcp"
  expect "umask $mask: the version is the package's" cmp -s "$good/noted_mcp.version" "$dir/noted_mcp.version"
done

unset XDG_DATA_HOME
expect 'without XDG_DATA_HOME it installs under HOME' installs "$good"
expect 'in .local/share/noted/mcp' test -x "$HOME/.local/share/noted/mcp/noted_mcp"
finds_itself() { XDG_DATA_HOME=$root/self bash "$good/install-mcp-linux.sh" > /dev/null 2>&1; }
expect 'the installer in the package finds the package' finds_itself

mkdir "$root/cwd"
relative_refused() { (cd "$root/cwd" && export XDG_DATA_HOME=rel && refuses 'relative path' "$good"); }
expect 'a relative XDG_DATA_HOME is refused' relative_refused
expect 'nothing was made for it' is "$(ls -A "$root/cwd")" ''

t=$root/upgrade
old_install "$t"
chmod 755 "$t"
expect 'an old version is replaced' installs --target "$t" "$good"
expect 'by the new server' cmp -s "$good/noted_mcp" "$t/noted_mcp"
expect 'its folder is closed to others' is "$(mode "$t")" 700
expect 'another file stays' is "$(cat "$t/other.json")" other
expect 'no stage is left' is "$(find "$t" -name '.install.*')" ''

# --- Targets that are refused ----------------------------------------------

old_install "$root/real"
ln -s "$root/real" "$root/link"
expect 'a symlinked target is refused' refuses 'symbolic link' --target "$root/link" "$good"
expect 'also with a slash after it' refuses 'symbolic link' --target "$root/link/" "$good"
expect 'what it points to is untouched' untouched "$root/real"

mkdir "$root/data-link" "$root/elsewhere"
ln -s "$root/elsewhere" "$root/data-link/noted"
noted_link_refused() { (export XDG_DATA_HOME=$root/data-link && refuses 'symbolic link' "$good"); }
expect 'a symlinked noted folder is refused' noted_link_refused
expect 'nothing was made behind it' is "$(ls -A "$root/elsewhere")" ''

old_install "$root/linked-file"
echo 'outside' > "$root/outside"
ln -sf "$root/outside" "$root/linked-file/noted_mcp"
expect 'a symlinked server file is refused' refuses 'not a plain file' --target "$root/linked-file" "$good"
expect 'the link stays' test -L "$root/linked-file/noted_mcp"

old_install "$root/foreign"
if [ "$(id -u)" = 0 ]; then chown 65534 "$root/foreign"; else sudo -n chown 0 "$root/foreign"; fi
expect "another user's folder is refused" refuses 'another user' --target "$root/foreign" "$good"
# 700 and another's: only root can still read it.
as_owner() { if [ "$(id -u)" = 0 ]; then chown -R 0 "$1"; else sudo -n chown -R "$(id -u)" "$1"; fi; }
as_owner "$root/foreign"
expect 'it is untouched' untouched "$root/foreign"

# --- Half packages and failures leave the old version whole ------------------

count=0
broken() { # broken WHAT TEXT PACKAGE
  count=$((count + 1))
  local t=$root/old-$count
  old_install "$t"
  expect "$1: refused" refuses "$2" --target "$t" "$3"
  expect "$1: the old version is whole" untouched "$t"
}
p=$(half no-version)
rm "$p/noted_mcp.version"
broken 'no version file' 'incomplete' "$p"
p=$(half no-server)
rm "$p/noted_mcp"
broken 'no server' 'incomplete' "$p"
p=$(half empty-server)
: > "$p/noted_mcp"
broken 'an empty server' 'incomplete' "$p"
p=$(half bad-version)
echo 'soon' > "$p/noted_mcp.version"
broken 'a version file with no version' 'not a server version' "$p"
p=$(half script)
printf '#!/bin/sh\necho "{\\"name\\":\\"noted\\",\\"version\\":\\"%s\\"}"\n' "$version" > "$p/noted_mcp"
broken 'a script for a server' 'not a Linux program' "$p"
p=$(half cut)
head -c "$(($(stat -c %s "$good/noted_mcp") / 2))" "$good/noted_mcp" > "$p/noted_mcp"
broken 'half a server' 'did not answer' "$p"
p=$(half other-version)
printf '9.9.9' > "$p/noted_mcp.version"
broken 'another version than it says' 'did not answer' "$p"

# An mv that fails on the second rename, after the server was replaced.
cat > "$root/bin/mv" <<MV
#!/bin/sh
n=\$((\$(cat "$root/mv-count" 2> /dev/null || echo 0) + 1))
echo \$n > "$root/mv-count"
[ \$n != 2 ] || exit 1
exec $(command -v mv) "\$@"
MV
chmod +x "$root/bin/mv"
rename_fails() {
  rm -f -- "$root/mv-count"
  ! PATH=$root/bin:$PATH bash "$install" --target "$1" "$good" > /dev/null 2>&1
}
old_install "$root/swap"
expect 'a failed second rename fails the install' rename_fails "$root/swap"
expect 'the second rename was reached' test "$(cat "$root/mv-count")" -ge 2
expect 'and the old version is whole' untouched "$root/swap"
expect 'a failed first install fails' rename_fails "$root/first"
expect 'and leaves no server' absent "$root/first/noted_mcp"
expect 'nor a version file' absent "$root/first/noted_mcp.version"

old_install "$root/busy"
exec 8>> "$root/busy/noted_mcp.install.lock"
flock 8
second_refused() { refuses 'another install' --target "$root/busy" "$good" 8>&-; }
expect 'a second install at once is refused' second_refused
expect 'the old version is whole' untouched "$root/busy"
exec 8>&-

if [ "$failed" -ne 0 ]; then
  echo "$failed check(s) failed"
  exit 1
fi
echo 'mcp-linux: all checks passed'
