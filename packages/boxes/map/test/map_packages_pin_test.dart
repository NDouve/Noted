// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The map packages and what they bring are held at the versions whose licences
// were checked (0269, 0275).
void main() {
  const pins = {
    'flutter_map': '8.4.0',
    'proj4dart': '3.0.1',
    'latlong2': '0.10.1',
    'dart_earcut': '1.2.0',
    'dart_polylabel2': '1.0.0',
    'mgrs_dart': '3.0.0',
    'wkt_parser': '2.0.0',
    'unicode': '1.1.9',
    'simple_sparse_list': '0.1.4',
  };

  String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');

  test('the workspace lockfile holds the versions', () {
    final lock = read('../../../pubspec.lock');
    for (final e in pins.entries) {
      final m = RegExp('^  ${e.key}:\n(?:    .*\n)*?    version: "([^"]+)"', multiLine: true).firstMatch(lock);
      expect(m?.group(1), e.value, reason: e.key);
    }
  });

  test('the package pins what it imports exactly', () {
    final pubspec = read('pubspec.yaml');
    expect(pubspec, contains('\n  flutter_map: 8.4.0\n'));
    expect(pubspec, contains('\n  latlong2: 0.10.1\n'));
    expect(pubspec, contains('\n  proj4dart: 3.0.1\n'));
  });
}
