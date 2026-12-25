// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_core/noted_core.dart';

// BoxCodec.attachments and embedAttachment (Box API 0.35) of the image and
// file boxes, on data as it is stored.
void main() {
  final bytes = Uint8List.fromList(utf8.encode('the bytes'));
  final other = Uint8List.fromList(utf8.encode('some others'));
  final hash = contentHash(bytes);

  Map<String, Object?> stored(Map<String, Object?> more) => {'name': 'a.png', 'size': bytes.length, 'hash': hash, ...more};

  final types = <String, (BoxCodec<Object?>, Object? Function(Map<String, Object?> ref))>{
    'image': (const ImageCodec(), (ref) => {'image': ref, 'width': 3, 'height': 2, 'alt': 'A cat', 'later': 1}),
    'file': (const FileCodec(), (ref) => {'file': ref, 'later': 1}),
  };

  for (final MapEntry(key: type, value: (codec, box)) in types.entries) {
    group(type, () {
      Object? read(Map<String, Object?> more) => codec.decode(box(stored(more)), 1);

      test('lists the folder file, or the bytes embedded', () {
        final folder = codec.attachments(read({'file': '$hash.png'})).single;
        expect((folder.hash, folder.file, folder.isEmbedded), (hash, '$hash.png', false));
        final embedded = codec.attachments(read({'data': base64Encode(bytes)})).single;
        expect((embedded.hash, embedded.file), (hash, null));
        expect(embedded.bytes, bytes);
        expect(codec.attachments(null), isEmpty);
      });

      test('lists a file whose name is refused, or whose data is damaged, as held nowhere', () {
        for (final more in [
          {'file': '../secret.png'},
          {'data': base64Encode(other)},
          {'data': 'not base64'},
        ]) {
          final a = codec.attachments(read(more)).single;
          expect((a.hash, a.file, a.bytes), (hash, null, null), reason: '$more');
        }
      });

      test('embeds the file again and keeps everything else', () {
        final before = read({'file': '$hash.png', 'later': 2});
        final after = codec.embedAttachment(before, hash, bytes);
        expect(codec.encode(after), box(stored({'data': base64Encode(bytes), 'later': 2})));
        expect(codec.attachments(after).single.bytes, bytes);
        expect(codec.encode(before), box(stored({'file': '$hash.png', 'later': 2})), reason: 'the old data is as it was');
      });

      test('embeds nothing for another file, other bytes, embedded data, or where a stored value would go', () {
        final folder = read({'file': '$hash.png'});
        expect(codec.embedAttachment(folder, contentHash(other), other), isNull);
        expect(codec.embedAttachment(folder, hash, other), isNull);
        expect(codec.embedAttachment(read({'data': base64Encode(bytes)}), hash, bytes), isNull);
        expect(codec.embedAttachment(read({'file': '$hash.png', 'data': base64Encode(other)}), hash, bytes), isNull);
        expect(codec.embedAttachment(read({'file': '$hash.png', 'data': 5}), hash, bytes), isNull);
        expect(codec.embedAttachment(null, hash, bytes), isNull);
      });
    });
  }
}
