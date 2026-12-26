// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The picture snapshot (`noted.picture`, Box API 0.36) through the page merge's
// codec merge, which keeps a side's saved text when a side holds the result.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

/// A PNG as far as a picture snapshot is checked, ending in [text].
Uint8List _png(String text) {
  final head = ByteData(33)
    ..setUint32(0, 0x89504E47)
    ..setUint32(4, 0x0D0A1A0A)
    ..setUint32(8, 13)
    ..setUint32(12, 0x49484452)
    ..setUint32(16, 4)
    ..setUint32(20, 3)
    ..setUint8(24, 8)
    ..setUint8(25, 6);
  final data = utf8.encode(text);
  return Uint8List.fromList([
    ...head.buffer.asUint8List(),
    ...(ByteData(4)..setUint32(0, data.length)).buffer.asUint8List(),
    ...ascii.encode('IDAT'),
    ...data,
    0, 0, 0, 0, //
  ]);
}

/// Its picture shows its text; a merge takes theirs.
class _Codec extends BoxCodec<String> {
  const _Codec();

  @override
  String get typeId => 'test.pic';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  Uint8List? snapshotPicture(String data) => _png(data);
  @override
  AiExposure aiExposure(String data) => AiText(data);
  @override
  MergeResult<String> merge(String base, String mine, String theirs) => Merged(theirs);
}

NotedPage _page(String text, String rev, {String? baseRev}) =>
    NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).insertNode(
      BoxRecord.create(
        id: 'n',
        typeId: 'test.pic',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode(text),
        snapshotText: text,
        picture: encodeBoxPicture(_png(text)),
        rev: rev,
      ).withLayoutRestored(null, rev: rev, baseRev: baseRev),
    );

void main() {
  test('a merge that takes one side\'s data keeps its picture', () {
    final merged = mergePage(
      _page('b', 'r0'),
      _page('m', 'r1', baseRev: 'r0'),
      _page('t', 'r2', baseRev: 'r0'),
      CodecRegistry()..register(const _Codec()),
      theirsTime: 7,
    );
    final box = merged.page.node('n')! as BoxRecord;
    expect(box.snapshotText, 't');
    expect(box.picture, base64Encode(_png('t')));
  });
}
