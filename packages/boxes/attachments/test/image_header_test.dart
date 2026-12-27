// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';

int _crc(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = crc.isOdd ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

/// A white PNG of one bit for a pixel.
Uint8List _png(int width, int height) {
  List<int> uint32(int value) => (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
  List<int> chunk(String name, List<int> data) {
    final body = [...ascii.encode(name), ...data];
    return [...uint32(data.length), ...body, ...uint32(_crc(body))];
  }

  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    ...chunk('IHDR', [...uint32(width), ...uint32(height), 1, 0, 0, 0, 0]),
    ...chunk('IDAT', zlib.encode(Uint8List(((width + 7) ~/ 8 + 1) * height))),
    ...chunk('IEND', const []),
  ]);
}

void main() {
  var decoded = 0;
  setUp(() {
    decoded = 0;
    ui.Image.onCreate = (_) => decoded++;
  });
  tearDown(() => ui.Image.onCreate = null);

  test('the size of an image is read from its header without a decode', () async {
    expect(await imageHeaderSize(_png(300, 20)), (300, 20));
    // A whole decode would fail for want of the pixels.
    expect(await imageHeaderSize(Uint8List.sublistView(_png(20000, 9000), 0, 60)), (20000, 9000));
    expect(await imageHeaderSize(Uint8List.fromList('no image'.codeUnits)), isNull);
    expect(await imageHeaderSize(Uint8List(0)), isNull);
    expect(decoded, 0);
  });

  test('an original with more pixels than asked for has no display copy', () async {
    final cache = Directory.systemTemp.createTempSync('noted_header_cache');
    addTearDown(() => cache.deleteSync(recursive: true));
    final store = FakeStore(cache: cache), bytes = _png(100, 50), hash = contentHash(bytes);
    final ref = AttachmentRef(name: 'a.png', size: bytes.length, hash: hash, bytes: bytes);
    final over = await loadDisplayCopyChecked(ref, store, maxPixels: 4999);
    expect((over.state, over.bytes, decoded), (AttachmentState.ok, null, 0));
    expect(displayCopyFile(cache, hash).existsSync(), isFalse);
    expect((await loadDisplayCopyChecked(ref, store, maxPixels: 5000)).bytes, isNotNull);
    displayCopyFile(cache, hash).deleteSync();
    // The image box asks for none.
    expect((await loadDisplayCopyChecked(ref, store)).bytes, isNotNull);
  });
}
