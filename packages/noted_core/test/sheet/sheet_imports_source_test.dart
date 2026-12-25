// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);

  test('the sheet model reaches no other part of noted_core but the text helpers', () {
    const allowed = {
      'dart:convert', 'dart:math', 'dart:typed_data', //
      '../../code_box_text.dart', '../../note_blocks_build.dart',
    };
    final files = Directory('lib/src/format/sheet').listSync(recursive: true).whereType<File>().toList();
    expect(files, hasLength(greaterThan(25)));
    for (final file in files) {
      for (final match in directive.allMatches(file.readAsStringSync())) {
        final uri = match[1]!;
        expect(
          allowed.contains(uri) || RegExp(r'^(?:\.\./engine/)?\w+\.dart$').hasMatch(uri),
          isTrue,
          reason: '${file.path}: $uri',
        );
      }
    }
  });

  test('only sheet.dart exports it', () {
    for (final name in ['noted_core', 'noted_core_read']) {
      expect(File('lib/$name.dart').readAsStringSync(), isNot(contains('format/sheet')));
    }
    expect(File('lib/sheet.dart').readAsStringSync(), contains('format/sheet/engine/'));
  });
}
