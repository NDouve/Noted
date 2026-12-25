// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the model imports noted_core, the plan'
      "'"
      's model, itself and pure Dart libraries only', () {
    const allowed = {
      'dart:convert',
      'dart:math',
      'dart:typed_data',
      'package:noted_core/noted_core.dart',
      'package:noted_box_plan/plan_model.dart',
    };
    final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
    final files = Directory('lib/src/model').listSync(recursive: true).whereType<File>().toList();
    expect(files, isNotEmpty);
    for (final file in files) {
      for (final match in directive.allMatches(file.readAsStringSync())) {
        final uri = match[1]!;
        expect(allowed.contains(uri) || RegExp(r'^\w+\.dart$').hasMatch(uri), isTrue, reason: '${file.path}: $uri');
      }
    }
  });

  test('photos_model.dart exports the model only', () {
    final exports = RegExp("export '([^']+)'").allMatches(File('lib/photos_model.dart').readAsStringSync());
    expect(exports, isNotEmpty);
    expect(exports.map((match) => match[1]), everyElement(startsWith('src/model/')));
  });
}
