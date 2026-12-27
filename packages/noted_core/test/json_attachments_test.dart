// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  final bytes = Uint8List.fromList(utf8.encode('the file'));
  final other = Uint8List.fromList(utf8.encode('some other'));
  final hash = contentHash(bytes);
  Map<String, Object?> ref(Map<String, Object?> more) => {'name': 'a.bin', 'size': bytes.length, 'hash': hash, ...more};

  test('references are found however deep; an object with only a hash is none', () {
    final json = [
      ref({'file': '$hash.bin'}),
      {
        'deeper': {'b': ref({'data': base64Encode(bytes)})},
      },
      {'hash': 'the hash of something else'},
      ref({'file': '../a.bin'}),
      ref({'data': 'not base64'}),
      5,
      null,
    ];
    expect([for (final a in attachmentsIn(json)) (a.hash, a.file, a.isEmbedded)], [
      (hash, '$hash.bin', false),
      (hash, null, true),
      (hash, null, false),
      (hash, null, false),
    ]);
  });

  test('a reference in another one is found, and gets the bytes', () {
    final json = ref({'hash': 'other', 'file': 'b.bin', 'preview': ref({'file': '$hash.bin'})});
    expect([for (final a in attachmentsIn(json)) a.hash], ['other', hash]);
    expect(embedAttachmentIn(json, hash, bytes), {...json, 'preview': ref({'data': base64Encode(bytes)})});
  });

  test('every reference that is not embedded gets the bytes; the rest stays as it is', () {
    final damaged = ref({'data': base64Encode(other)});
    final odd = ref({'file': 5});
    final json = {
      'a': [ref({'file': '$hash.bin', 'size': 3, 'later': 1})],
      'b': ref({'file': '$hash.bin'}),
      'c': damaged,
      'd': odd,
      'hash': hash,
    };
    final embedded = ref({'data': base64Encode(bytes)});
    expect(embedAttachmentIn(json, hash, bytes), {
      'a': [
        {...embedded, 'later': 1},
      ],
      'b': embedded,
      'c': damaged,
      'd': odd,
      'hash': hash,
    });
    expect(embedAttachmentIn(json, hash, other), isNull);
    expect(embedAttachmentIn(json, contentHash(other), other), isNull);
    expect(embedAttachmentIn({'c': damaged, 'd': odd}, hash, bytes), isNull);
  });
}
