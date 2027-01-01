#!/usr/bin/env bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Packages the MCP server (noted_mcp) for Linux x64:
#
#   bash app/scripts/package-mcp-linux.sh [--out DIR]
#
# Writes DIR/noted_mcp-linux-x64/ (noted_mcp, noted_mcp.version and
# install-mcp-linux.sh) and DIR/noted_mcp-linux-x64.tar.gz; DIR is app/build
# unless given. Needs dart on PATH and `flutter pub get` done in the
# repository's root. It fails, before compiling, when app/pubspec.yaml or
# packages/noted_mcp/pubspec.yaml has no version: line.

set -euo pipefail

die() {
  echo "package-mcp-linux: $*" >&2
  exit 1
}

scripts=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
app=$(dirname -- "$scripts")
repo=$(dirname -- "$app")

out=$app/build
while [ $# -gt 0 ]; do
  case $1 in
    --out)
      [ $# -ge 2 ] && [ -n "$2" ] || die "--out needs a folder"
      out=$2
      shift 2
      ;;
    *) die "unknown argument: $1" ;;
  esac
done

# The value of the version: line of a pubspec.yaml; empty when there is none.
pubspec_version() {
  sed -n 's/^version:[[:space:]]*\([^[:space:]]*\).*/\1/p' "$1" | head -n 1
}

[ -n "$(pubspec_version "$app/pubspec.yaml")" ] || die "no version: line in $app/pubspec.yaml"
# The version the server must report; it travels with the binary.
version=$(pubspec_version "$repo/packages/noted_mcp/pubspec.yaml")
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]] ||
  die "no version: line (major.minor.patch) in $repo/packages/noted_mcp/pubspec.yaml"

[ "$(uname -sm)" = "Linux x86_64" ] || die "this builds on Linux x64 only, not $(uname -sm)"

name=noted_mcp-linux-x64
mkdir -p -- "$out"
out=$(CDPATH='' cd -- "$out" && pwd)
work=$(mktemp -d "$out/.mcp-package.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/$name"

dart compile exe "$repo/packages/noted_mcp/bin/noted_mcp.dart" -o "$work/$name/noted_mcp"
printf '%s' "$version" > "$work/$name/noted_mcp.version"
cp -- "$scripts/install-mcp-linux.sh" "$work/$name/"
chmod 755 "$work/$name" "$work/$name/noted_mcp" "$work/$name/install-mcp-linux.sh"
chmod 644 "$work/$name/noted_mcp.version"
tar -C "$work" --owner=0 --group=0 -czf "$work/$name.tar.gz" "$name"

rm -rf -- "${out:?}/$name"
mv -- "$work/$name" "$out/$name"
mv -f -- "$work/$name.tar.gz" "$out/$name.tar.gz"
echo "Wrote $out/$name and $out/$name.tar.gz (noted_mcp $version)"
