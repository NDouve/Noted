// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the model imports noted_core, itself and pure Dart libraries only', () {
    const allowed = {
      'dart:convert',
      'dart:isolate',
      'dart:math',
      'dart:typed_data',
      'package:noted_core/noted_core.dart',
      'package:noted_core/foreign_files.dart',
    };
    final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
    final files = Directory('lib/src/model').listSync(recursive: true).whereType<File>().toList();
    expect(files, isNotEmpty);
    for (final file in files) {
      final isPngWriter = file.uri.pathSegments.last == 'model_png.dart';
      for (final match in directive.allMatches(file.readAsStringSync())) {
        final uri = match[1]!;
        expect(
          allowed.contains(uri) ||
              (isPngWriter && uri == 'dart:io') ||
              RegExp(r'^\w+\.dart$').hasMatch(uri),
          isTrue,
          reason: '${file.path}: $uri',
        );
      }
    }
  });

  test('model_model.dart exports the model only', () {
    final exports = RegExp("export '([^']+)'").allMatches(File('lib/model_model.dart').readAsStringSync());
    expect(exports, isNotEmpty);
    expect(exports.map((match) => match[1]), everyElement(startsWith('src/model/')));
  });
}
