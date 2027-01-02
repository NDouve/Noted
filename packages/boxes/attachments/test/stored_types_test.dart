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

  // The same references as this version would write what it reads of them.
  final readAs = <String, Map<String, Object?>>{
    'a number as name': {...folder, 'name': '$hash.png'},
    'size 1.0': {...folder, 'size': 1},
    'text as size': {...folder, 'size': 0},
    'a map as data beside a good file': folder,
    'a number as file beside good data': embedded,
    'null as file beside good data': embedded,
    'null as data beside a good file': folder,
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
          final plain = codec.decode(stored(key, readAs[name]!), 1);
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

  // `1e999` decodes to infinity, which can't be encoded again: a box edited
  // would lose it, or not be written at all (2026-12-30 discovery-7 R-5).
  group('a box holding a number JSON can\'t write is read-only and kept as it is', () {
    const huge = '1e999';
    // [json] with the number in the place of every '@'.
    BoxRecord record(BoxCodec<Object?> codec, Object? json, {String rev = 'r-1'}) {
      final usual = recordOf(codec, null, rev: rev);
      return BoxRecord.create(
        id: usual.id,
        typeId: usual.typeId,
        dataVersion: usual.dataVersion,
        bounds: usual.bounds,
        data: RawJson.parse(jsonEncode(json).replaceAll('"@"', huge)),
        snapshotText: 'kept',
        rev: rev,
      );
    }

    final registry = attachmentModules().codecs;
    for (final MapEntry(:key, value: codec) in codecs.entries) {
      for (final (place, json) in [
        ('a field of the box', {...stored(key, folder), 'later': '@'}),
        ('a nested field of the box', {
          ...stored(key, folder),
          'later': {
            'a': [1, '@'],
          },
        }),
        ('a field of the reference', stored(key, {...folder, 'later': '@'})),
        ('the size of the file', stored(key, {...embedded, 'size': '@'})),
        ('the file name beside good data', stored(key, {...embedded, 'file': '@'})),
        if (key == 'image') ...[
          ('the width', image(folder, width: '@')),
          ('the alt text', image(folder, alt: {'en': '@'})),
        ],
      ]) {
        test('$key box, $place', () {
          final box = record(codec, json);
          expect(() => codec.decode(box.data!.decode(), 1), throwsFormatException);
          expect(
            registry.resolve(box),
            isA<UnsupportedBox>().having((u) => u.reason, 'reason', UnsupportedReason.unreadable),
          );
        });

        testWidgets('$key box, $place: a conversion and a merge keep every byte', (t) async {
          final box = record(codec, json, rev: 'r-2');
          final store = PageFolderFakeStore()..folder['$hash.png'] = redPng;
          for (final to in AttachmentStorage.values) {
            final c = CanvasController(pageOf([box]), attachmentModules());
            await t.runAsync(
              () => convertPageAttachments(c, store, to, failedDestinations: store.failedDestinations),
            );
            expect(c.page.node('b')!.toRaw().text, box.toRaw().text);
          }
          final base = recordOf(codec, stored(key, folder));
          final other = recordOf(codec, stored(key, {...folder, 'name': 'other.png'}), rev: 'r-3');
          final merged = mergePage(pageOf([base]), pageOf([other]), pageOf([box]), registry, theirsTime: 1);
          final now = merged.page.node('b')! as BoxRecord;
          expect(now.data!.text, other.data!.text);
          expect(now.conflicts.single.node!.text, box.toRaw().text);
        });
      }
    }

    test('references holding one can be compared', () {
      AttachmentRef ref(Object? later) => AttachmentRef.fromJson({...folder, 'later': later})!;
      expect(ref(double.infinity), ref(double.infinity));
      expect(ref(double.infinity), isNot(ref(double.negativeInfinity)));
      expect(ref(double.infinity), isNot(ref('Infinity')));
      // A list holding its text is another value (2026-12-30 verification R-11).
      for (final (number, text) in [
        (double.infinity, 'Infinity'),
        (double.negativeInfinity, '-Infinity'),
        (double.nan, 'NaN'),
      ]) {
        for (final other in <Object?>[text, [text], [number], null, 1, {'0': number}]) {
          expect(ref(number), isNot(ref(other)));
          expect(ref(other), isNot(ref(number)));
        }
        expect(ref([number, {'k': number}]), ref([number, {'k': number}]));
        expect(ref([number]), isNot(ref([[text]])));
      }
      expect(ref(double.nan), ref(double.nan));
      // As written: 1 isn't 1.0, and the order of keys counts.
      expect(ref(1), isNot(ref(1.0)));
      expect(ref({'a': 1, 'b': 2}), isNot(ref({'b': 2, 'a': 1})));
      expect(ref({'a': 1, 'b': [2.5, null, true]}), ref({'a': 1, 'b': [2.5, null, true]}));
      ImageData picture(Object? later) => ImageData(ref: ref(1), width: 1, height: 1, extra: {'later': later});
      expect(ImageCodec.sameImage(picture(double.infinity), picture(double.infinity)), isTrue);
      expect(ImageCodec.sameImage(picture(double.infinity), picture(1)), isFalse);
      FileData file(Object? later) => FileData(ref: ref(1), extra: {'later': later});
      const codec = FileCodec();
      expect(codec.merge(null, file(double.infinity), file(double.infinity)), isA<Merged<FileData?>>());
      expect(codec.merge(null, file(double.infinity), file(1)), isA<Conflicted<FileData?>>());
    });
  });

  test('embedded data has its own length whatever the stored size says, a folder file has the stored one', () {
    AttachmentRef ref(Map<String, Object?> json) => AttachmentRef.fromJson(json)!;
    expect(ref({...embedded, 'size': 999.0}).size, redPng.length);
    expect(ref({...embedded, 'size': 999.0}).toJson()['size'], 999.0);
    expect(ref({...folder, 'size': 999.0}).size, 999);
    // Damaged embedded data isn't the file: its length says nothing of it.
    expect(ref({...folder, 'size': 999.0, 'data': base64Encode([1, 2])}).size, 999);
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
      AttachmentStorage to, {
      bool fail = false,
    }) async {
      final store = PageFolderFakeStore()
        ..folder['$hash.png'] = redPng
        ..failPut = fail;
      final c = CanvasController(pageOf([box]), attachmentModules());
      final r = await t.runAsync(() => convertPageAttachments(c, store, to, failedDestinations: store.failedDestinations));
      return (r!, box, c.page.node('b')! as BoxRecord, store);
    }

    for (final MapEntry(:key, value: codec) in codecs.entries) {
      for (final size in [999.0, redPng.length.toDouble(), 'abc', null]) {
        testWidgets('to the folder of a $key box with size $size writes the real one, and a failed one keeps it', (t) async {
          final box = recordOf(codec, stored(key, {...embedded, 'size': size}));
          final (r, _, after, store) = await convert(t, box, AttachmentStorage.folder);
          expect((r.changed, r.failed), (1, 0));
          expect(jsonEncode((after.data!.decode()! as Map)[key]), jsonEncode(folder));
          expect(store.folder['$hash.png'], redPng);
          final (failed, before, same, _) = await convert(t, box, AttachmentStorage.folder, fail: true);
          expect((failed.changed, failed.failed), (0, 1));
          expect(same.toRaw().text, before.toRaw().text);
        });
      }

      for (final size in [999.0, 'abc']) {
        testWidgets('to the folder of a $key box with size $size: the box shows its file', (t) async {
          final box = recordOf(codec, stored(key, {...embedded, 'size': size}));
          final (_, _, after, store) = await convert(t, box, AttachmentStorage.folder);
          await pumpPage(t, CanvasController(pageOf([after]), attachmentModules()), store);
          final picture = find.byKey(const ValueKey('image-box-picture'));
          if (key == 'image') await realUntil(t, () => picture.evaluate().isNotEmpty, 'the picture');
          await settleReal(t);
          expect(find.byKey(const ValueKey('still-syncing')), findsNothing);
          if (key == 'image') expect(picture, findsOneWidget);
          final read = await readAttachment(AttachmentRef.fromJson((after.data!.decode()! as Map)[key])!, store);
          expect(read.bytes, redPng);
        });
      }

      for (final size in [redPng.length.toDouble(), 'abc', 1]) {
        testWidgets('to embedded of a $key box with size $size writes the real one', (t) async {
          final box = recordOf(codec, stored(key, {...folder, 'size': size}));
          final (r, _, after, _) = await convert(t, box, AttachmentStorage.embedded);
          expect(r.changed, 1);
          expect(jsonEncode((after.data!.decode()! as Map)[key]), jsonEncode(embedded));
        });
      }

      for (final (to, ref) in [
        (AttachmentStorage.embedded, {...folder, 'data': chunks}),
        (AttachmentStorage.folder, {...embedded, 'file': 5}),
      ]) {
        testWidgets('to ${to.name} that would drop a stored value leaves the $key box as it is, says so and counts it (2026-12-30 discovery-7 R-6)', (t) async {
          final (r, before, after, store) = await convert(t, recordOf(codec, stored(key, ref)), to);
          expect((r.changed, r.failed), (0, 1));
          expect(after.toRaw().text, before.toRaw().text);
          expect(store.notices.single, contains('"red.png" was not'));
        });
      }

      for (final (to, ref) in [
        (AttachmentStorage.folder, {...embedded, 'data': base64Encode([1, 2])}),
        (AttachmentStorage.embedded, {...folder, 'data': base64Encode([1, 2])}),
      ]) {
        testWidgets('to ${to.name} of a $key box with damaged data in the page leaves it as it is, says so and counts it (R-6)', (t) async {
          final (r, before, after, store) = await convert(t, recordOf(codec, stored(key, ref)), to);
          expect((r.changed, r.failed), (0, 1));
          expect(after.toRaw().text, before.toRaw().text);
          expect(store.notices.single, contains('the data stored in the page is damaged'));
        });
      }

      testWidgets('to the folder of a page with a refused $key box beside a good one counts each (R-6)', (t) async {
        final refused = recordOf(codec, stored(key, {...embedded, 'file': 5}));
        final good = recordOf(codec, stored(key, embedded), id: 'good');
        final store = PageFolderFakeStore();
        final c = CanvasController(pageOf([refused, good]), attachmentModules());
        final r = await t.runAsync(
          () => convertPageAttachments(c, store, AttachmentStorage.folder, failedDestinations: store.failedDestinations),
        );
        expect((r!.changed, r.failed), (1, 1));
        expect(c.page.node('b')!.toRaw().text, refused.toRaw().text);
      });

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
