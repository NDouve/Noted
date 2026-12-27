// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/services.dart' show rootBundle;

/// The commit this build was made from: the packaging script sets it with
/// `--dart-define=NOTED_COMMIT=…`; empty in any other build.
const String notedCommit = String.fromEnvironment('NOTED_COMMIT');

/// The app's version, read from its `pubspec.yaml` (an asset), so there is no
/// second number to keep in step.
class AppVersion {
  const AppVersion(this.name, this.build);

  /// The `version:` line of [pubspec], `name+build`; null without one.
  static AppVersion? parse(String pubspec) {
    final m = RegExp(
      r'^version:[ \t]*([0-9A-Za-z.\-]+)(?:\+([0-9A-Za-z.\-]+))?[ \t\r]*$',
      multiLine: true,
    ).firstMatch(pubspec);
    return m == null ? null : AppVersion(m[1]!, m[2]);
  }

  final String name;
  final String? build;

  /// "0.1.0 (build 1), commit abc1234"; no commit when [commit] is empty.
  String describe({String commit = notedCommit}) => [
    build == null ? name : '$name (build $build)',
    if (commit.isNotEmpty) 'commit $commit',
  ].join(', ');
}

/// This build's version; null if the asset can't be read.
Future<AppVersion?> loadAppVersion() async {
  try {
    // Not cached: a cached future outlives the zone that asked for it.
    return AppVersion.parse(
      await rootBundle.loadString('pubspec.yaml', cache: false),
    );
  } on Object {
    return null;
  }
}
