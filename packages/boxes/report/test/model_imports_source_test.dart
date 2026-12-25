// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);

  Map<String, List<String>> importsUnder(String folder) => {
    for (final file in Directory(folder).listSync(recursive: true).whereType<File>())
      file.path: [for (final match in directive.allMatches(file.readAsStringSync())) match[1]!],
  };

  test('the model imports noted_core, the data side, itself and pure Dart libraries only', () {
    const allowed = {'dart:convert', 'dart:typed_data', 'package:noted_core/noted_core.dart'};
    final files = importsUnder('lib/src/model');
    expect(files, isNotEmpty);
    files.forEach((path, imports) {
      for (final uri in imports) {
        expect(
          allowed.contains(uri) || RegExp(r'^(\.\./data/)?\w+\.dart$').hasMatch(uri),
          isTrue,
          reason: '$path: $uri',
        );
      }
    });
  });

  test('report_model.dart exports the model only', () {
    final exports = directive.allMatches(File('lib/report_model.dart').readAsStringSync()).map((match) => match[1]);
    expect(exports, isNotEmpty);
    expect(exports, everyElement(startsWith('src/model/')));
  });

  test('the source side has no widgets', () {
    final files = importsUnder('lib/src/source');
    expect(files, isNotEmpty);
    files.forEach((path, imports) {
      final flutter = imports.where((uri) => uri.startsWith('package:flutter/'));
      expect(flutter.where((uri) => uri != 'package:flutter/foundation.dart'), isEmpty, reason: path);
    });
  });
}
