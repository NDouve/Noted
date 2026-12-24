// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every phrase the problem log looks for still starts a printed line in
// app/lib, and main() installs the log first.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/problem_log.dart';

String _read(File f) => f.readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('every listed log phrase starts a string in app/lib', () {
    final source = [
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            !f.path.endsWith('problem_log.dart'))
          _read(f),
    ].join('\n');
    bool starts(String text) =>
        source.contains("'$text") || source.contains('"$text');
    final gone = [
      for (final p in logPhrases)
        if (!starts(p)) p,
      for (final p in providerLogPhrases)
        if (!starts('\$providerName: $p')) p,
    ];
    expect(gone, isEmpty);
  });

  test('main() installs the problem log straight after the binding', () {
    expect(
      _read(File('lib/main.dart')),
      contains(
        '  WidgetsFlutterBinding.ensureInitialized();\n  installProblemLog();\n',
      ),
    );
  });
}
