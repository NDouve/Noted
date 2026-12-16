// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The editor and what it pulls in are held at exact versions (0269): newer
// isolate_manager 4.x needs web ^0.5.1, which the workspace doesn't have, and
// every one of these was checked for its licence at this version.
void main() {
  const pins = {
    're_editor': '0.10.0',
    're_highlight': '0.0.3',
    'isolate_manager': '4.1.5+1',
    'isolate_contactor': '4.1.0',
  };

  String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

  test('the workspace lockfile holds the four versions', () {
    final lock = read('../../../pubspec.lock');
    for (final e in pins.entries) {
      final m = RegExp('^  ${e.key}:\n(?:    .*\n)*?    version: "([^"]+)"', multiLine: true).firstMatch(lock);
      expect(m, isNotNull, reason: '${e.key} is in the lockfile');
      expect(m!.group(1), e.value, reason: e.key);
    }
  });

  test('the package pins re_editor exactly', () {
    final pubspec = read('pubspec.yaml');
    expect(RegExp(r'^  re_editor: 0\.10\.0$', multiLine: true).hasMatch(pubspec), isTrue);
  });
}
