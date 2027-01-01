// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('nothing in the map starts an isolate itself: a browser has none', () {
    final files = Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart')).toList();
    expect(files, isNotEmpty);
    expect([
      for (final file in files)
        if (RegExp(r'\bIsolate\s*\.\s*(run|spawn)|dart:isolate').hasMatch(file.readAsStringSync())) file.path,
    ], isEmpty);
  });
}
