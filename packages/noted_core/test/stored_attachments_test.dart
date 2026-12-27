// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final bytes = Uint8List.fromList(utf8.encode('the bytes')), other = Uint8List.fromList(utf8.encode('some others'));
  final hash = contentHash(bytes);
  final inFolder = {'name': 'a', 'hash': hash, 'file': '$hash.png', 'later': 1};
  final embedded = {'name': 'a', 'hash': hash, 'later': 1, 'data': base64Encode(bytes)};

  test('every reference is found, at any depth; one that is refused or damaged is held nowhere', () {
    final found = attachmentsInJson({
      'a': [inFolder, 1, null],
      'b': {
        'c': embedded,
        'd': {'hash': hash, 'file': '../a.png'},
        'e': {'hash': hash, 'data': base64Encode(other)},
        'f': {'hash': hash},
      },
    });
    expect([for (final a in found) (a.file, a.bytes == null ? null : utf8.decode(a.bytes!))], [
      ('$hash.png', null),
      (null, 'the bytes'),
      (null, null),
      (null, null),
    ]);
    expect(attachmentsInJson(null), isEmpty);
  });

  test('every reference that is not embedded is, and nothing else changes', () {
    final json = {
      'x': 1,
      'a': [inFolder, embedded],
      'b': {
        'c': {'hash': 'other', 'file': 'b.png'},
      },
      'd': inFolder,
    };
    final before = jsonEncode(json);
    expect(embedInJson(json, hash, bytes), {
      ...json,
      'a': [embedded, embedded],
      'd': embedded,
    });
    expect(jsonEncode(json), before);
  });

  test('null without such a reference, with other bytes, or where a stored value would go', () {
    expect(embedInJson({'a': embedded}, hash, bytes), isNull);
    expect(embedInJson({'a': inFolder}, contentHash(other), other), isNull);
    expect(embedInJson({'a': inFolder}, hash, other), isNull);
    for (final more in [
      {'data': base64Encode(other)},
      {'data': 5},
      {'file': 5, 'data': 'not base64'},
    ]) {
      expect(embedInJson({'a': inFolder, 'b': {...inFolder, ...more}}, hash, bytes), isNull, reason: '$more');
    }
  });
}
