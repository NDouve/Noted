// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// `flutter_map` and `latlong2` stay behind one file, and `dart:io` behind the
// one the browser build leaves out.
void main() {
  Map<String, String> sources() => {
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>())
      file.uri.pathSegments.last: file.readAsStringSync().replaceAll('\r\n', '\n'),
  };

  List<String> importing(String package) => [
    for (final MapEntry(key: name, value: text) in sources().entries)
      if (RegExp('''^(?:import|export) ['"]$package''', multiLine: true).hasMatch(text)) name,
  ];

  test('one file uses flutter_map and latlong2', () {
    expect(importing('package:flutter_map/'), ['imagery_tiles.dart']);
    expect(importing('package:latlong2/'), ['imagery_tiles.dart']);
  });

  test('their types are in no public signature', () {
    final text = sources()['imagery_tiles.dart']!;
    // Both are imported with a prefix, so every use can be seen.
    expect(text, contains("import 'package:flutter_map/flutter_map.dart' as fm;\n"));
    expect(text, contains("import 'package:latlong2/latlong.dart' as ll;\n"));
    // From one declaration at the left edge to the next.
    final declarations = text.split(RegExp(r'\n(?=(?:(?:abstract |final |sealed |base )?class |enum |mixin |extension |typedef |const |final |[A-Z]\w*[<?]* \w+\())'));
    final using = declarations.skip(1).where((d) => RegExp(r'\b(?:fm|ll)\.').hasMatch(d));
    expect(using, isNotEmpty);
    for (final declaration in using) {
      final head = declaration.split('\n').first;
      expect(head, matches(RegExp(r'^(?:final )?class _|^(?:const|final) (?:\w+ )?_')), reason: head);
    }
  });

  test('dart:io is imported only where the browser build does not look', () {
    expect(importing('dart:io'), ['imagery_client_io.dart']);
  });
}
