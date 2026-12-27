# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# What `noted` runs beside the connector: the programs of tool/ and, for the files of a
# volume, a shell with tar and sha256sum. DART is the build image of ../Dockerfile, the
# one place that names it.
ARG DART
FROM ${DART} AS build
WORKDIR /src
COPY . .
# The workspace without the packages that need Flutter, as in ../Dockerfile.
RUN sed -i '/^dev_dependencies:/,$d' packages/*/pubspec.yaml \
 && { printf 'name: noted_workspace\npublish_to: none\nenvironment:\n  sdk: ^3.13.0\nworkspace:\n'; \
      for p in packages/*; do printf '  - %s\n' "$p"; done; } > pubspec.yaml \
 && dart pub get \
 && mkdir /tools \
 && for t in graph_probe look store; do dart compile exe "packages/noted_connector/tool/$t.dart" -o "/tools/$t" || exit 1; done

FROM ${DART}
COPY --from=build /tools /tools
# A data volume is mounted at /work/data, and a new one takes over these rights.
RUN mkdir -m 1777 /work && mkdir -m 0700 /work/data && chown 10001:10001 /work/data
WORKDIR /work
USER 10001:10001
