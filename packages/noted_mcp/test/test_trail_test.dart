// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/test_trail.dart';

// What a test process that ends early leaves behind (support/test_trail.dart).

class _Left implements Exception {}

void main() {
  late Directory root;
  late TestTrail trail;
  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_trail');
    trail = TestTrail(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('a line is in the file when add returns, under the process id', () {
    trail.add('start one');
    expect(trail.file.path, endsWith('-$pid.log'));
    expect(trail.file.readAsStringSync(), endsWith(' start one\n'));
  });

  test('an exit is noted with its code and its caller, before the process ends', () {
    var noted = '';
    void quitsHere() => exit(7);
    expect(
      () => IOOverrides.runWithIOOverrides(
        quitsHere,
        ExitTrail(
          trail,
          leave: (code) {
            noted = trail.file.readAsStringSync();
            throw _Left();
          },
        ),
      ),
      throwsA(isA<_Left>()),
    );
    expect(noted, contains('exit(7) called'));
    expect(noted, contains('quitsHere'));
  });

  test('a trail that can\'t be written is no error', () {
    TestTrail(Directory('${root.path}/none')).add('start one');
    expect(root.listSync(), isEmpty);
  });
}
