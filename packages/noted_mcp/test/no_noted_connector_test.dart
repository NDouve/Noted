// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Invariant 4: the remote connector has the sockets, the sign-in and the
// tokens. This package and the core it is built on never reach it.
void main() {
  test('noted_connector is named by no pubspec and no source of noted_mcp or noted_core', () {
    // flutter test runs from the package folder.
    final files = [
      for (final package in ['.', '../noted_core']) ...[
        File('$package/pubspec.yaml'),
        for (final folder in ['lib', 'bin'])
          if (Directory('$package/$folder').existsSync())
            ...Directory('$package/$folder').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
      ],
    ];
    expect(files.length, greaterThan(50), reason: 'the walk finds both');
    // An import or a dependency; a comment may name it.
    final named = RegExp(r'''package:noted_connector/|^\s+noted_connector:|['"][^'"\n]*/noted_connector/''', multiLine: true);
    expect([for (final f in files) if (named.hasMatch(f.readAsStringSync())) f.path], isEmpty);
  });
}
