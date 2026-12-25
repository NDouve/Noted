# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# The remote connector for Linux x64. From the root of the repository:
#   docker build --platform linux/amd64 -f packages/noted_connector/Dockerfile -t noted_connector .
# How to run it is in docs/mcp.md, "In a container".

# dart:3.13.7, the Dart of the Flutter version in ci.yml.
FROM dart:3.13.7@sha256:854f3c50b1cbd4a5a54c9fa67d4f5b6702ac49b4a26d21a80e7712a72528b215 AS build
WORKDIR /src
COPY . .
# The workspace without the packages that need Flutter, at the versions of pubspec.lock.
RUN sed -i '/^dev_dependencies:/,$d' packages/*/pubspec.yaml \
 && { printf 'name: noted_workspace\npublish_to: none\nenvironment:\n  sdk: ^3.13.0\nworkspace:\n'; \
      for p in packages/*; do printf '  - %s\n' "$p"; done; } > pubspec.yaml \
 && dart pub get \
 && dart compile exe packages/noted_connector/bin/noted_connector.dart -o /noted_connector \
 && mkdir /image && mkdir -m 0700 /image/data && chown 10001:10001 /image/data

FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /noted_connector /noted_connector
COPY LICENSE /LICENSE
# What is in a folder is copied with its rights and owner, the folder itself isn't: so
# the one that holds /data, for its owner only. A new volume takes over all of that.
COPY --from=build /image/ /
USER 10001:10001
VOLUME /data
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s CMD ["/noted_connector", "health"]
ENTRYPOINT ["/noted_connector"]
