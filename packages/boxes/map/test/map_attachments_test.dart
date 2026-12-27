// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_box_map/map_model.dart';

// BoxCodec.attachments and embedAttachment (Box API 0.37) of the map box: with
// them the host never lets the last copy of its file go.
void main() {
  const codec = MapCodec();
  final bytes = Uint8List.fromList(utf8.encode('the bytes')), other = Uint8List.fromList(utf8.encode('some others'));
  final hash = contentHash(bytes);
  Object? box(Map<String, Object?> file) => {
    'units': 'metric',
    // Of a kind this version can't use.
    'layers': [
      {
        'id': 'a',
        'kind': 'later',
        'files': {
          'main': {'name': 'a.bin', 'size': bytes.length, 'hash': hash, 'later': 1, ...file},
        },
      },
    ],
  };

  test('lists the file in the folder or embedded', () {
    final folder = codec.attachments(codec.decode(box({'file': '$hash.bin'}), 1)).single;
    expect((folder.hash, folder.file, folder.bytes), (hash, '$hash.bin', null));
    expect(codec.attachments(codec.decode(box({'data': base64Encode(bytes)}), 1)).single.bytes, bytes);
    expect(codec.attachments(codec.create()), isEmpty);
  });

  test('embeds the file again and keeps everything else', () {
    final before = codec.decode(box({'file': '$hash.bin'}), 1), after = codec.embedAttachment(before, hash, bytes)!;
    expect(codec.encode(after), box({'data': base64Encode(bytes)}));
    expect(codec.encode(before), box({'file': '$hash.bin'}));
    expect(codec.embedAttachment(before, hash, other), isNull);
    expect(codec.embedAttachment(after, hash, bytes), isNull);
    expect(codec.embedAttachment(codec.decode(box({'file': '$hash.bin', 'data': base64Encode(other)}), 1), hash, bytes), isNull);
  });
}
