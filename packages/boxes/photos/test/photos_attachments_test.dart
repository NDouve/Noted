// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_core/noted_core.dart';

// BoxCodec.attachments and embedAttachment (Box API 0.37) of the Photo comparison box:
// a version of the page that goes must not take the last copy of its file along.
void main() {
  const codec = PhotosCodec();
  final bytes = Uint8List.fromList(utf8.encode('the file'));
  final other = Uint8List.fromList(utf8.encode('some other'));
  final hash = contentHash(bytes);

  Map<String, Object?> ref(Map<String, Object?> place) => {
    'name': 'a.bin',
    'size': bytes.length,
    'hash': hash,
    'later': 1,
    ...place,
  };
  Map<String, Object?> json(Map<String, Object?> file) => {
    'v': 1,
    'unit': 'cm',
    'photos': [
      {'id': 'aaaaaaaaaaaaaaaa', 'file': file, 'width': 4, 'height': 3, 'later': 2},
    ],
  };

  test('its file is listed from the folder or embedded, also when it is damaged', () {
    final folder = codec.attachments(codec.decode(json(ref({'file': '$hash.bin'})), 1)).single;
    expect((folder.hash, folder.file, folder.bytes), (hash, '$hash.bin', null));
    final embedded = codec.attachments(codec.decode(json(ref({'data': base64Encode(bytes)})), 1)).single;
    expect((embedded.hash, embedded.file), (hash, null));
    expect(embedded.bytes, bytes);
    final damaged = codec.attachments(codec.decode(json(ref({'data': base64Encode(other)})), 1)).single;
    expect((damaged.hash, damaged.file, damaged.bytes), (hash, null, null));
    expect(codec.attachments(codec.create()), isEmpty);
  });

  test('it is embedded again with everything else kept', () {
    final before = codec.decode(json(ref({'file': '$hash.bin'})), 1);
    final after = codec.embedAttachment(before, hash, bytes)!;
    expect(codec.encode(after), json(ref({'data': base64Encode(bytes)})));
    expect(codec.encode(before), json(ref({'file': '$hash.bin'})));
    expect(codec.attachments(after).single.bytes, bytes);
  });

  test('a file a later version keeps elsewhere in the box counts, and goes back', () {
    Map<String, Object?> later(Map<String, Object?> place) => {
      ...codec.encode(codec.create()) as Map<String, Object?>,
      'cover': {'later': ref(place)},
    };
    final before = codec.decode(later({'file': '$hash.bin'}), 1);
    expect(codec.attachments(before).single.hash, hash);
    expect(codec.encode(codec.embedAttachment(before, hash, bytes)!), later({'data': base64Encode(bytes)}));
  });

  test('nothing is embedded for another file, other bytes, or over damaged data', () {
    final folder = codec.decode(json(ref({'file': '$hash.bin'})), 1);
    expect(codec.embedAttachment(folder, contentHash(other), other), isNull);
    expect(codec.embedAttachment(folder, hash, other), isNull);
    final damaged = codec.decode(json(ref({'data': base64Encode(other)})), 1);
    expect(codec.embedAttachment(damaged, hash, bytes), isNull);
  });
}
