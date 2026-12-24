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

// Known keys holding a value of a type this version doesn't write.
void main() {
  final hash = contentHash(redPng);
  final folder = {'name': 'red.png', 'size': redPng.length, 'hash': hash, 'file': '$hash.png'};
  final embedded = {'name': 'red.png', 'size': redPng.length, 'hash': hash, 'data': base64Encode(redPng)};
  const chunks = {
    'chunks': [1, 2],
  };
  Map<String, Object?> image(Map<String, Object?> ref, {Object? width = 4, Object? height = 4, Object? alt = 'A'}) => {
    'image': ref,
    'width': width,
    'height': height,
    'alt': alt,
  };
  final codecs = <String, BoxCodec<Object?>>{'image': const ImageCodec(), 'file': const FileCodec()};
  Map<String, Object?> stored(String key, Map<String, Object?> ref) => key == 'image' ? image(ref) : {'file': ref};

  final refs = <String, Map<String, Object?>>{
    'a number as name': {...folder, 'name': 7},
    'size 1.0': {...folder, 'size': 1.0},
    'text as size': {...folder, 'size': '12'},
    'a map as data beside a good file': {...folder, 'data': chunks},
    'a number as file beside good data': {...embedded, 'file': 5},
    'null as file beside good data': {...embedded, 'file': null},
    'null as data beside a good file': {...folder, 'data': null},
  };

  group('a known key of another type is written back unchanged', () {
    for (final MapEntry(:key, value: codec) in codecs.entries) {
      for (final MapEntry(key: name, value: ref) in refs.entries) {
        test('$key box, $name', () {
          final json = stored(key, ref);
          final d = codec.decode(json, 1);
          expect(d, isNotNull);
          expect(jsonDecode(jsonEncode(codec.encode(d))), json);
          expect(jsonEncode(codec.encode(d)), contains(jsonEncode(ref['size'])));
        });

        test('$key box, $name: a side without it is another version', () {
          final a = codec.decode(stored(key, ref), 1);
          final plain = codec.decode(stored(key, ref.containsKey('data') && ref['data'] is String ? embedded : folder), 1);
          expect(codec.merge(a, a, plain), isA<Conflicted<Object?>>());
          expect(codec.merge(a, a, codec.decode(stored(key, ref), 1)), isA<Merged<Object?>>());
        });
      }
    }

    for (final (name, json) in [
      ('width 800.0', image(folder, width: 800.0, height: 600.0)),
      ('width 0', image(folder, width: 0)),
      ('text as width', image(folder, width: '800')),
      ('a map as alt', image(folder, alt: {'en': 'cat'})),
      ('null as alt', image(folder, alt: null)),
    ]) {
      test('image box, $name', () {
        const codec = ImageCodec();
        final d = codec.decode(json, 1);
        expect(jsonEncode(codec.encode(d)), jsonEncode(json));
        expect(codec.merge(d, d, codec.decode(image(folder), 1)), isA<Conflicted<ImageData?>>());
        expect(codec.merge(d, d, codec.decode(json, 1)), isA<Merged<ImageData?>>());
      });
    }
  });

  test('a whole number written as 800.0 is read as 800', () {
    final d = const ImageCodec().decode(image({...folder, 'size': 77.0}, width: 800.0, height: 600.0), 1)!;
    expect((d.width, d.height, d.ref.size), (800, 600, 77));
    expect(const ImageModule().aspectRatio(d), closeTo(4 / 3, 1e-9));
    final odd = const ImageCodec().decode(image({...folder, 'size': 1.5}, width: 1.5, height: -4.0), 1)!;
    expect((odd.width, odd.height, odd.ref.size), (1, 1, 0));
  });

  test('a box that was unreadable stays unreadable', () {
    for (final ref in [
      {...folder, 'hash': 5},
      {...folder, 'file': 5},
      {...embedded, 'data': chunks},
      {...folder, 'file': null, 'data': null},
    ]) {
      for (final MapEntry(:key, value: codec) in codecs.entries) {
        expect(codec.decode(stored(key, ref), 1), isNull);
      }
    }
  });

  test('missing and usual values encode as before', () {
    const codec = ImageCodec();
    String again(Object? json) => jsonEncode(codec.encode(codec.decode(json, 1)));
    expect(again(image(folder)), jsonEncode(image(folder)));
    expect(again(image(embedded)), jsonEncode(image(embedded)));
    expect(
      again({
        'image': {'hash': hash, 'file': 'f'},
      }),
      jsonEncode({
        'image': {'name': 'f', 'size': 0, 'hash': hash, 'file': 'f'},
        'width': 1,
        'height': 1,
        'alt': '',
      }),
    );
  });

  group('typed alt text replaces only the alt', () {
    final alt = find.byKey(const ValueKey('image-alt-text'));
    final json = image({...folder, 'name': 7, 'data': chunks}, width: 800.0, height: 600.0, alt: {'en': 'cat'});

    for (final typed in [
      ['dog'],
      ['d', ''],
    ]) {
      testWidgets('${typed.last.isEmpty ? 'typed and cleared' : 'typed'}: the rest stays, and Undo gives the stored alt back', (t) async {
        final c = CanvasController(pageOf([recordOf(const ImageCodec(), json)]), attachmentModules());
        Object? now() => (c.page.node('b')! as BoxRecord).data!.decode();
        await pumpPage(t, c, FakeStore());
        await t.tap(alt);
        await t.pump();
        for (final text in typed) {
          t.testTextInput.enterText(text);
          await t.pump();
        }
        final edited = {...json, 'alt': typed.last};
        expect(jsonEncode(now()), jsonEncode(edited));
        c.undo();
        await t.pump();
        expect(jsonEncode(now()), jsonEncode(json));
        c.redo();
        expect(jsonEncode(now()), jsonEncode(edited));
      });
    }
  });

  group('a conversion', () {
    Future<(AttachmentConversion, BoxRecord, BoxRecord, FakeStore)> convert(
      WidgetTester t,
      BoxRecord box,
      AttachmentStorage to,
    ) async {
      final store = PageFolderFakeStore()..folder['$hash.png'] = redPng;
      final c = CanvasController(pageOf([box]), attachmentModules());
      final r = await t.runAsync(() => convertPageAttachments(c, store, to, failedDestinations: store.failedDestinations));
      return (r!, box, c.page.node('b')! as BoxRecord, store);
    }

    for (final MapEntry(:key, value: codec) in codecs.entries) {
      for (final (to, ref) in [
        (AttachmentStorage.embedded, {...folder, 'data': chunks}),
        (AttachmentStorage.folder, {...embedded, 'file': 5}),
      ]) {
        testWidgets('to ${to.name} that would drop a stored value leaves the $key box as it is and says so', (t) async {
          final (r, before, after, store) = await convert(t, recordOf(codec, stored(key, ref)), to);
          expect((r.changed, r.failed), (0, 0));
          expect(after.toRaw().text, before.toRaw().text);
          expect(store.notices.single, contains('"red.png" was not'));
        });
      }

      for (final (to, ref) in [
        (AttachmentStorage.embedded, {...folder, 'name': 7, 'data': null}),
        (AttachmentStorage.folder, {...embedded, 'name': 7, 'file': null}),
      ]) {
        testWidgets('to ${to.name} keeps the other values of a $key box; null is nothing to lose', (t) async {
          final (r, _, after, _) = await convert(t, recordOf(codec, stored(key, ref)), to);
          expect(r.changed, 1);
          final now = (after.data!.decode()! as Map)[key] as Map;
          expect(now['name'], 7);
          expect(now.containsKey('file'), to == AttachmentStorage.folder);
          expect(now.containsKey('data'), to == AttachmentStorage.embedded);
        });
      }
    }
  });
}
