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

  test('the data side imports only itself and pure Dart libraries', () {
    const allowed = {'dart:async', 'dart:convert', 'dart:math', 'dart:typed_data'};
    final files = importsUnder('lib/src/data');
    expect(files, isNotEmpty);
    files.forEach((path, imports) {
      for (final uri in imports) {
        expect(allowed.contains(uri) || RegExp(r'^\w+\.dart$').hasMatch(uri), isTrue, reason: '$path: $uri');
      }
    });
  });

  test('the table files know nothing of queries or charts', () {
    final files = importsUnder('lib/src/data');
    for (final name in ['source_table', 'data_value', 'data_field', 'delimited_table', 'json_table']) {
      final imports = files.entries.singleWhere((file) => file.key.endsWith('$name.dart')).value;
      expect(imports.where((uri) => uri.contains('query') || uri.contains('aggregate')), isEmpty, reason: name);
    }
  });

  test('report_data.dart exports the data side only', () {
    final exports = directive.allMatches(File('lib/report_data.dart').readAsStringSync()).map((match) => match[1]);
    expect(exports, isNotEmpty);
    expect(exports, everyElement(startsWith('src/data/')));
  });
}
