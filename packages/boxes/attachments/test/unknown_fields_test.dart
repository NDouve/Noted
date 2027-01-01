// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'image_page.dart';

void main() {
  const source = {'page': 3};
  final hash = contentHash(redPng);
  final codecs = <String, BoxCodec<Object?>>{'image': const ImageCodec(), 'file': const FileCodec()};

  // The stored data of a box whose reference has a field this version doesn't
  // know.
  Map<String, Object?> stored(String key, {required bool embedded, Object? unknown = source}) => {
    key: {
      'name': 'red.png',
      'size': redPng.length,
      'hash': hash,
      if (embedded) 'data': base64Encode(redPng) else 'file': '$hash.png',
      'source': ?unknown,
    },
    if (key == 'image') ...{'width': 4, 'height': 4, 'alt': 'A'},
  };

  Object? unknownIn(BoxRecord b, String key) => ((b.data!.decode()! as Map)[key] as Map)['source'];

  group('unknown fields of an attachment reference (area R-3)', () {
    testWidgets('stay through an alt text edit', (t) async {
      final c = CanvasController(
        pageOf([recordOf(const ImageCodec(), stored('image', embedded: true))]),
        attachmentModules(),
      );
      await pumpPage(t, c, FakeStore());
      await t.enterText(find.byKey(const ValueKey('image-alt-text')), 'A2');
      await t.pump();
      final b = c.page.node('b')! as BoxRecord;
      expect((b.data!.decode()! as Map)['alt'], 'A2');
      expect(unknownIn(b, 'image'), source);
    });

    for (final MapEntry(:key, value: codec) in codecs.entries) {
      for (final to in AttachmentStorage.values) {
        testWidgets('stay when a $key box is converted to ${to.name}', (t) async {
          final toFolder = to == AttachmentStorage.folder;
          final store = PageFolderFakeStore()..folder['$hash.png'] = redPng;
          final c = CanvasController(pageOf([recordOf(codec, stored(key, embedded: toFolder))]), attachmentModules());
          final r = await t.runAsync(
            () => convertPageAttachments(c, store, to, failedDestinations: store.failedDestinations),
          );
          expect(r!.changed, 1);
          final b = c.page.node('b')! as BoxRecord;
          expect(((b.data!.decode()! as Map)[key] as Map).containsKey(toFolder ? 'file' : 'data'), isTrue);
          expect(unknownIn(b, key), source);
        });
      }

      test('a $key box copied through its codec keeps them', () {
        final json = stored(key, embedded: false);
        expect(codec.encode(codec.decode(json, 1)), json);
      });

      test('two $key boxes that differ only in them are not the same', () {
        final a = codec.decode(stored(key, embedded: false), 1);
        final b = codec.decode(stored(key, embedded: false, unknown: {'page': 4}), 1);
        expect(codec.merge(a, a, b), isA<Conflicted<Object?>>());
        expect(codec.merge(a, a, codec.decode(stored(key, embedded: false), 1)), isA<Merged<Object?>>());
      });
    }

    test('a new file has none', () async {
      final ref = await storeIncoming(IncomingFile('red.png', redPng), FakeStore());
      expect(ref.toJson().keys, ['name', 'size', 'hash', 'file']);
    });
  });
}
