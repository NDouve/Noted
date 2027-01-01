// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the engine imports only itself and pure Dart libraries', () {
    const allowed = {'dart:math', 'dart:typed_data'};
    final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
    final engine = Directory('../../noted_core/lib/src/format/sheet/engine');
    final files = engine.listSync(recursive: true).whereType<File>().toList();
    expect(files, isNotEmpty);
    for (final file in files) {
      for (final match in directive.allMatches(file.readAsStringSync())) {
        final uri = match[1]!;
        expect(allowed.contains(uri) || RegExp(r'^\w+\.dart$').hasMatch(uri), isTrue, reason: '${file.path}: $uri');
      }
    }
  });

  test('the data side imports noted_core, the engine and pure Dart libraries only', () {
    const allowed = {
      'dart:collection', 'dart:convert', 'dart:math', 'dart:typed_data', //
      'package:noted_core/noted_core.dart', 'package:noted_core/sheet.dart',
    };
    final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
    final files = Directory('lib/src/model').listSync(recursive: true).whereType<File>().toList();
    expect(files, isNotEmpty);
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

  test('sheet_model.dart exports the engine and the data side only', () {
    final exports = RegExp("export '([^']+)'").allMatches(File('lib/sheet_model.dart').readAsStringSync());
    expect(exports, isNotEmpty);
    expect(
      exports.map((match) => match[1]),
      everyElement(anyOf('package:noted_core/sheet.dart', startsWith('src/model/'))),
    );
  });
}
