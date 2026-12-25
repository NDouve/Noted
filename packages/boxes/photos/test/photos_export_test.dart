// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Export of a Photo comparison: what the picture shows, the pictures it holds
// while it is made, what the notice names, and the table.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_box_photos/src/ui/photos_look.dart';
import 'package:noted_box_photos/src/ui/photos_picture.dart';
import 'package:noted_box_photos/src/ui/photos_session.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart' show pumpPicture;
import 'pictures_test_support.dart';

const _before = PhotoSide.before, _after = PhotoSide.after;

final _files = {'a': pngOf(400, 300, shade: 1), 'b': pngOf(400, 300, shade: 2), 'c': pngOf(400, 300, shade: 3)};
const _dates = {'a': '2026-05-01', 'b': '2026-06-01', 'c': '2026-07-01'};

PhotosData _house({Map<String, Map<String, Object?>> more = const {}, bool isFollowed = true, bool embedded = false}) =>
    boxOf(
      tracks: [if (isFollowed) track('t1', 'Crack')],
      photos: [
        for (final (index, MapEntry(key: id, value: bytes)) in _files.entries.indexed)
          {
            ...pictureJson(id, bytes, embedded: embedded),
            'date': _dates[id],
            'caption': 'Secret $id',
            ...scaleOf(1),
            'marks': [line('line-$id', 100 + 10 * index, track: isFollowed ? 't1' : null)],
            ...?more[id],
          },
      ],
    );

PhotosSubject _subject(PhotosData data, CompareMode mode, {String before = 'a', String after = 'c'}) =>
    PhotosSubject.comparisonOf(
      PhotosSession()
        ..mode = mode
        ..sides[_before] = before
        ..sides[_after] = after,
      data,
    )!;

List<String> _words(
  PhotosData data,
  PhotosSubject subject, [
  Size size = newPhotosBoxSize,
  Set<String> missing = const {},
]) {
  final layout = PhotosPictureLayout(
    data,
    subject,
    size,
    PhotosLook.ofPicture(notedThemeData(Brightness.light)),
    missing: missing,
  );
  final words = layout.words;
  layout.dispose();
  return words;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final png = Uint8List.fromList([1, 2, 3]);
  late MemoryStore store;
  late DecodedImages images;
  late PhotosModule module;
  setUp(() {
    store = MemoryStore();
    for (final bytes in _files.values) {
      store.folder[fileNameOf(bytes)] = bytes;
    }
    images = DecodedImages();
    module = PhotosModule();
  });

  /// The box `b` compares two photos.
  PhotosSession compare(PhotosModule module, {CompareMode mode = CompareMode.sideBySide, String after = 'b'}) =>
      module.sessionOf('b')
        ..mode = mode
        ..sides[_before] = 'a'
        ..sides[_after] = after;

  Future<ExportedFile?> export(
    PhotosData data,
    FutureOr<Uint8List?> Function() render, {
    bool files = true,
    ExportFormat format = ExportFormat.png,
    Size size = newPhotosBoxSize,
  }) => module.hostExport(
    data,
    format,
    ExportContext(size: size, attachments: files ? store : null, viewRenderer: () async => await render()),
  );

  /// What the host's view of the box [boxId] does.
  void draw(PhotosData data, {String boxId = 'b'}) => module.exported.draws(data, module.subjectOf(boxId, data));

  Future<String?> notice(PhotosData data, {bool files = true, Size size = newPhotosBoxSize}) async =>
      (await export(data, () => png, files: files, size: size))!.notice;

  group('the pictures', () {
    test('of the photo on the page are there before the view is made, and freed after', () async {
      final data = _house();
      ui.Image? seen;
      final file = await export(data, () {
        seen = module.exported[data.photo('c')!];
        expect(seen!.debugDisposed, isFalse);
        expect(module.exported[data.photo('a')!], isNull);
        return png;
      });
      expect((seen!.width, seen!.height), (400, 300));
      expect((file!.bytes, file.notice), (png, null));
      expect((module.exported.length, images.alive.length), (0, 0));
    });

    test('of a comparison are there too, whether the files are in the folder or the page', () async {
      compare(module);
      for (final embedded in [false, true]) {
        final data = _house(embedded: embedded), there = <List<String>>[];
        await export(data, () {
          draw(data);
          there.add([
            for (final photo in data.photos)
              if (module.exported[photo] != null) photo.id,
          ]);
          return png;
        });
        expect(there, [
          isEmpty,
          ['a', 'b'],
        ], reason: 'the first tells which box it is');
        expect((module.exported.length, images.alive.length), (0, 0));
      }
    });

    test('are only of the photo on the page when another box compares the same photos', () async {
      compare(module);
      module.sessionOf('never');
      final data = _house(), there = <String>{};
      store.folder.remove(fileNameOf(_files['a']!));
      for (final boxId in ['never', 'unseen']) {
        final file = await export(data, () {
          draw(data, boxId: boxId);
          there.addAll([
            for (final photo in data.photos)
              if (module.exported[photo] != null) photo.id,
          ]);
          return png;
        });
        expect((module.subjectOf(boxId, data).pair, file!.notice), (null, null));
      }
      expect((there.toList().join(), images.made), ('c', 2));
      // Also when the host says nothing of the box.
      expect(await notice(data), isNull);
    });

    test('are those the view shows, whatever the user goes to while they load', () async {
      final leave = <String, void Function(PhotosSession session)>{
        'another photo': (session) => session.sides[_after] = 'c',
        'one photo': (session) => session.mode = CompareMode.single,
      };
      for (final MapEntry(key: name, value: go) in leave.entries) {
        final session = compare(module), data = _house();
        var views = 0;
        await export(data, () {
          draw(data);
          if (++views == 1) go(session);
          if (views == 2) {
            final shown = module.subjectOf('b', data).photos;
            expect([for (final photo in shown) photo.id], ['a', 'b'], reason: name);
            expect(shown.map((photo) => module.exported[photo]), everyElement(isNotNull), reason: name);
          }
          return png;
        });
        expect(views, 2);
        // The next export is of what the user has now.
        expect(module.subjectOf('b', data).photos.map((photo) => photo.id), isNot(['a', 'b']), reason: name);
      }
    });

    test('are freed when the view fails, or there is none', () async {
      compare(module);
      final data = _house();
      for (final last in [1, 2]) {
        var views = 0;
        await expectLater(
          export(data, () {
            draw(data);
            return ++views < last ? png : throw StateError('x');
          }),
          throwsStateError,
        );
        expect((views, module.exported.length, images.alive.length), (last, 0, 0));
        views = 0;
        final none = await export(data, () {
          draw(data);
          return ++views < last ? png : null;
        });
        expect((none, views), (null, last));
      }
      expect((module.exported.length, images.alive.length), (0, 0));
      expect(images.made, greaterThan(0));
    });

    test('are shared by two exports, until the last one is done', () async {
      final data = _house(), photo = data.photo('c')!;
      final gates = [Completer<Uint8List?>(), Completer<Uint8List?>()], drawn = <ui.Image?>[];
      final files = [
        for (final gate in gates)
          export(data, () {
            drawn.add(module.exported[photo]);
            return gate.future;
          }),
      ];
      await until(() => drawn.length == 2);
      expect(drawn[1], same(drawn[0]));
      expect((module.exported.length, images.alive.length), (1, 1));
      gates[0].complete(png);
      await files[0];
      expect((drawn[0]!.debugDisposed, module.exported.length), (false, 1));
      gates[1].completeError(StateError('x'));
      await expectLater(files[1], throwsStateError);
      expect((drawn[0]!.debugDisposed, module.exported.length, images.alive.length), (true, 0, 0));
    });

    testWidgets('are kept by the view when the export ends before it', (t) async {
      compare(module);
      final data = _house(), photo = data.photo('b')!;
      await t.runAsync(() async {
        await module.exported.hold(data.photo('a')!, store, longSide: 960);
        await module.exported.hold(photo, store, longSide: 960);
      });
      await pumpPicture(t, data, module: module);
      for (final id in ['a', 'b']) {
        module.exported.release(data.photo(id)!, longSide: 960);
      }
      t.renderObject(find.byType(PhotosPicture)).markNeedsPaint();
      await t.pump();
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      expect(images.alive, isEmpty);
    });
  });

  group('the notice', () {
    test('names a photo that isn\'t there by its date and why, and never what the user wrote', () async {
      compare(module);
      expect(await notice(_house()), isNull);
      store.folder.remove(fileNameOf(_files['c']!));
      store.folder[fileNameOf(_files['a']!)] = Uint8List.fromList(List.filled(_files['a']!.length, 7));
      module = PhotosModule();
      expect(await notice(_house()), 'The photo of 2026-07-01 isn\'t there (still syncing).');
      compare(module);
      final both = (await _pumpless(module, _house(), store))!;
      expect(both, startsWith('The photo of 2026-05-01 isn\'t there (damaged)'));
      expect(both, isNot(contains('2026-07-01')), reason: 'it isn\'t in the comparison');
      expect(both, isNot(contains('Secret')));
      expect(images.alive, isEmpty);
    });

    test('counts the lines a small box has no room for', () async {
      final text = await notice(_house(), size: const Size(120, 90));
      expect(text, matches(RegExp(r'^\d lines? left out: the box is too small\.$')));
    });
  });

  group('what it shows', () {
    testWidgets('is the comparison of its own box, or else the newest photo', (t) async {
      final data = _house();
      compare(module, mode: CompareMode.overlay);
      PhotosSubject drawn() => t.widget<PhotosPicture>(find.byType(PhotosPicture)).subject;
      await pumpPicture(t, data, module: module);
      expect((drawn().mode, drawn().pair!.before.id, drawn().pair!.after.id), (CompareMode.overlay, 'a', 'b'));
      await t.pumpWidget(const SizedBox());
      // Another box has the same photos.
      final other = PhotosModule();
      other.sessionOf('another')
        ..mode = CompareMode.overlay
        ..sides[_before] = 'a'
        ..sides[_after] = 'b';
      await pumpPicture(t, data, module: other);
      expect((drawn().mode, drawn().photo!.id), (CompareMode.single, 'c'));
      await t.pumpWidget(const SizedBox());
      // In the place of a photo that is gone is the newest, as in Focus view.
      compare(module, after: 'gone');
      await pumpPicture(t, data, module: module);
      expect((drawn().pair!.before.id, drawn().pair!.after.id), ('a', 'c'));
    });

    test('dates, the followed marks, the line-up and the scale are in words', () {
      final data = _house(more: {'a': frame, 'c': moved(40, 20)});
      final words = _words(data, _subject(data, CompareMode.sideBySide));
      expect(words.first, 'Before · 2026-05-01 · Secret a');
      expect(words[1], 'After · 2026-07-01 · Secret c');
      expect(words, contains('Crack: Before 100.00 cm, After 120.00 cm, change +20.00 cm'));
      expect(words, contains('Lined up. 2 points: the fit can\'t be checked.'));
      expect(words, contains('Lengths are right only on the surface the scale was set on.'));
      final one = _words(data, PhotosSubject.ofPage(data));
      expect(one, contains('Crack: 120.00 cm'));
      expect(one.join(), isNot(contains('Lined up')));
    });

    test('a photo without a scale or a line-up says so, and gives no change', () {
      final half = _house(
        more: {
          'c': {'scale': null},
        },
      );
      final words = _words(half, _subject(half, CompareMode.slider)).join('\n');
      expect(words, allOf(contains('Not lined up.'), contains('After has no scale.'), isNot(contains('change'))));
      final none = _house(
        more: {
          'a': {'scale': null},
          'c': {'scale': null},
        },
      );
      final all = _words(none, _subject(none, CompareMode.slider)).join('\n');
      expect(all, contains('$noScaleText: lengths are in pixels of the photo.'));
      expect(all, isNot(contains('surface the scale')));
    });

    test('in an overlay no length covers one of the other photo', () {
      final data = _house();
      final layout = PhotosPictureLayout(
        data,
        _subject(data, CompareMode.overlay),
        newPhotosBoxSize,
        PhotosLook.ofPicture(notedThemeData(Brightness.light)),
      );
      addTearDown(layout.dispose);
      final [(before, _), (after, _)] = layout.panes;
      expect((before.photo.id, after.photo.id), ('a', 'c'));
      expect(before.laid.single.tagArea!.inflate(3).overlaps(after.laid.single.tagArea!), isFalse);
    });

    test('an overlay says how strong it is and whose marks are dashed', () {
      final data = _house();
      expect(
        _words(data, _subject(data, CompareMode.overlay)),
        contains('After is 50 % over Before, whose marks are dashed.'),
      );
    });

    test('a photo that isn\'t there is named in its place', () {
      final data = _house();
      final words = _words(data, _subject(data, CompareMode.sideBySide), newPhotosBoxSize, {'a'});
      expect(words.where((text) => text == 'This photo isn\'t here'), hasLength(1));
    });

    test('a box without photos has a picture that says so', () async {
      expect(_words(boxOf(), PhotosSubject.ofPage(boxOf())), ['There are no photos yet']);
      expect((await export(boxOf(), () => png))!.notice, isNull);
    });
  });

  group('the table', () {
    test('is offered once a mark is followed', () {
      expect(module.exportFormats(_house()), [ExportFormat.png, ExportFormat.csv]);
      expect(module.exportFormats(_house(isFollowed: false)), [ExportFormat.png]);
    });

    test('is the CSV of the followed marks', () async {
      final data = _house(), file = (await export(data, () => throw StateError('no view'), format: ExportFormat.csv))!;
      expect(file.bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      final rows = const LineSplitter().convert(utf8.decode(file.bytes));
      expect(rows, hasLength(4));
      expect(rows.last, 'Crack,2026-07-01,typed,Secret c,120.00,cm,20.00');
      expect(images.made, 0);
    });
  });
}

/// The notice of an export whose view is drawn as the comparison of the box `b`.
Future<String?> _pumpless(PhotosModule module, PhotosData data, AttachmentStore store) async {
  final file = await module.hostExport(
    data,
    ExportFormat.png,
    ExportContext(
      size: newPhotosBoxSize,
      attachments: store,
      viewRenderer: () async {
        module.exported.draws(data, PhotosSubject.comparisonOf(module.sessionOf('b'), data)!);
        return Uint8List(1);
      },
    ),
  );
  return file!.notice;
}
