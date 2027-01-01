// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The release notes, the README, the "Try Noted" page and the first start each
// say that Noted has had little testing by others, that a backup is needed and
// how to report a problem.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/getting_started.dart';

String _read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  final places = {
    'the release notes': () => _read('../docs/testing/release-notes.md'),
    'the README': () => _read('../README.md'),
    'Try Noted': () => _read('../docs/testing/try-noted.md'),
    'the first start': () => GettingStartedOffer.text,
  };
  for (final MapEntry(key: name, value: text) in places.entries) {
    test('$name says how tested Noted is, to keep a backup, and how to report', () {
      expect(text(), contains('little testing by others'));
      expect(text(), contains('backup'));
      expect(text(), contains('Report a problem'));
    });
  }

  test('every page linked from the README and the release notes is there', () {
    for (final page in ['../README.md', '../docs/testing/release-notes.md', '../docs/testing/try-noted.md']) {
      final linked = RegExp(r'docs/testing/[a-z-]+\.md').allMatches(_read(page)).map((m) => m[0]!).toSet();
      for (final file in linked) {
        expect(File('../$file').existsSync(), isTrue, reason: '$page links to $file');
      }
    }
  });

  test('the README offers no build to download until there is a public one', () {
    final readme = _read('../README.md');
    expect(readme, contains('There is no public build yet.'));
    expect(readme, isNot(contains('Download them from')));
  });
}
