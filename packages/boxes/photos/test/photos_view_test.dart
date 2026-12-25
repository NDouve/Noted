// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photo_pane.dart';
import 'package:noted_box_photos/src/ui/photo_viewport.dart';
import 'package:noted_box_photos/src/ui/photos_detail_controls.dart';
import 'package:noted_box_photos/src/ui/photos_details.dart';
import 'package:noted_box_photos/src/ui/photos_look.dart';
import 'package:noted_box_photos/src/ui/photos_session.dart';
import 'package:noted_box_photos/src/ui/photos_strip.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';
import 'pictures_test_support.dart' as pictures;

// How the box is shown on the page and in Focus view: which photo, the strip,
// zoom and pan, the pictures that are asked for, and the files that are taken.

final Uint8List _gray = pngOf(400, 300, (_, _) => const Color(0xFF808080));

PhotosData _three([Map<String, Object?> Function(String id)? file]) => boxOf(
  photos: [
    photo(
      'two',
      date: '2026-06-01',
      marks: [
        mark('pin', 'pin', [
          [100, 100],
        ]),
      ],
      more: {'caption': 'After'},
      file: file?.call('two') ?? {},
    ),
    photo('one', date: '2026-05-01', more: scaleOf(1), file: file?.call('one') ?? {}),
    photo('none', file: file?.call('none') ?? {}),
  ],
);

PhotosData _many(int count) => boxOf(
  photos: [
    for (var i = 0; i < count; i++)
      photo(
        'p$i',
        date: '20${(10 + i ~/ 12).toString().padLeft(2, '0')}-${(i % 12 + 1).toString().padLeft(2, '0')}-01',
      ),
  ],
);

List<String> _asked(PhotosWorld w) => [for (final (:photo, longSide: _) in w.state.wanted) photo.id];

IncomingFile _file(String name, Uint8List bytes) => IncomingFile(name, bytes);

void main() {
  group('on the page', () {
    testWidgets('the newest photo with a date shows, with its marks, its date and the dates', (t) async {
      final w = PhotosWorld(t, _three());
      await w.pump();
      expect((w.pane.photo.id, w.pane.marks.single.id), ('two', 'pin'));
      expect(w.line, '2026-06-01 · After');
      expect(find.text('2026-05-01'), findsOneWidget);
      expect(find.text(noDateText), findsOneWidget);
      expect(find.byKey(photosMoreKey), findsNothing);
      expect((w.state.active, find.byKey(photosStripKey).evaluate().length), (null, 0));
      // Nothing of it takes the focus from the canvas.
      expect(w.state.surfaceFocus.canRequestFocus, isFalse);
    });

    testWidgets('photos that have no room are counted, and the first without a date shows', (t) async {
      final all = _many(30).json['photos']! as List;
      final w = PhotosWorld(t, boxOf(photos: [...all, photo('none'), photo('none2')]));
      await w.pump();
      final tiles = t.widgetList<PhotosTile>(find.byType(PhotosTile)).map((tile) => tile.photo.id).toList();
      expect(tiles, containsAllInOrder(['p29', 'none', 'none2']));
      expect(find.text('+${32 - tiles.length} more'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('a box without photos says what it is for, where it has room', (t) async {
      const line = 'Add photos of the same thing over time to compare and measure them.';
      final title = find.descendant(of: find.byType(PhotosBoxView), matching: find.text('Photo comparison'));
      await PhotosWorld(t, boxOf(), store: MemoryStore()).pump();
      expect(title, findsOneWidget);
      expect(find.text(line), findsOneWidget);
      for (final size in const [Size(40, 40), Size(130, 90), Size(200, 200), Size(1200, 90)]) {
        await t.pumpWidget(const SizedBox());
        await PhotosWorld(t, boxOf(), size: size, store: MemoryStore()).pump(window: const Size(1400, 700), textScale: 2);
        expect(t.takeException(), isNull, reason: '$size');
        expect(title, findsNothing, reason: '$size');
      }
    });

    testWidgets('the button and a double click open Focus view', (t) async {
      final w = PhotosWorld(t, _three());
      await w.pump();
      await t.tap(find.byKey(photosOpenButtonKey));
      await w.settle();
      expect((w.c.focusViewId, w.hasFocus), (w.id, true));
      w.c.leaveFocusView();
      await w.settle();
      expect(w.c.focusViewId, isNull);
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(w.middle, kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.c.focusViewId, w.id);
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('a sealed box has no button; in Focus view its photos can be looked at', (t) async {
      final w = PhotosWorld(t, _three(), sealed: true, store: MemoryStore());
      await w.pump();
      expect(find.byKey(photosOpenButtonKey), findsNothing);
      await w.enter();
      expect((w.state.active, w.pane.photo.id), (null, 'two'));
      await t.tap(find.byKey(photosTileKey('one')));
      await w.settle();
      expect(w.pane.photo.id, 'one');
      await w.key(LogicalKeyboardKey.pageDown);
      expect(w.pane.photo.id, 'two');
      await w.wheel(w.middle, -300);
      final before = w.viewport.center;
      await w.drag([w.middle, w.middle + const Offset(40, 0)]);
      expect(w.viewport.center, isNot(before));
      expect(find.byKey(photosAddTileKey), findsNothing);
    });

    testWidgets('every size of a box lays out', (t) async {
      for (final size in const [Size(40, 40), Size(130, 90), Size(200, 200), Size(320, 240), Size(1200, 160)]) {
        final w = PhotosWorld(t, _three(), size: size, store: MemoryStore());
        await w.pump(window: const Size(1400, 700));
        expect(t.takeException(), isNull, reason: '$size');
        await t.pumpWidget(const SizedBox());
      }
    });
  });

  group('files', () {
    testWidgets('photos added on the page are asked about once, when Focus view opens', (t) async {
      final store = MemoryStore(), w = PhotosWorld(t, boxOf(), store: store);
      await w.pump();
      store.toPick = [
        IncomingFile('dated.png', pictures.pngOf(40, 30, taken: '2026:05:01 10:30:00')),
        _file('wall.png', _gray),
      ];
      await t.tap(find.text('Add photos'));
      await w.load();
      expect(w.pane.photo.width, 40, reason: 'the newest with a date');
      await w.enter();
      expect((w.active.photo!.width, w.active.detailsTab), (400, PhotosDetailsTab.photo));
      expect(find.text('When was this taken?'), findsOneWidget);
      w.active
        ..stepPhoto(-1)
        ..showsDetails = false;
      w.c.leaveFocusView();
      await w.settle();
      await w.enter();
      expect((w.active.photo!.width, w.active.showsDetails), (40, false));
    });

    testWidgets('an empty box asks for photos; the first without a date is asked for its date', (t) async {
      final store = MemoryStore(), w = PhotosWorld(t, boxOf(), store: store);
      await w.pump();
      store.toPick = [_file('wall.png', _gray)];
      await t.tap(find.text('Add photos'));
      await w.load();
      expect((store.picks, w.saved.photos.single.width, w.c.canUndo), (1, 400, true));
      await w.enter();
      store.toPick = [_file('other.png', pngOf(40, 30, (_, _) => const Color(0xFF123456)))];
      await t.tap(find.byKey(photosAddTileKey));
      await w.load();
      expect(w.saved.photos, hasLength(2));
      expect((w.active.photo!.width, w.active.detailsTab), (40, PhotosDetailsTab.photo));
      expect(find.text('When was this taken?'), findsOneWidget);
      // One step for one batch.
      w.active.undo();
      await w.settle();
      expect((w.saved.photos.length, w.active.photo!.width), (1, 400));
    });

    testWidgets('are taken while the box can be changed, on the page and in Focus view', (t) async {
      final w = PhotosWorld(t, _three(), store: MemoryStore());
      await w.pump();
      final taker = w.c.fileTakerOf(w.id);
      expect(taker, isNotNull);
      expect((taker!.takesFile('a.JPG'), taker.takesFile('a.txt')), (true, false));
      await w.enter();
      expect(w.c.fileTakerOf(w.id), same(taker));
      w.c.readOnly = true;
      expect(w.c.fileTakerOf(w.id), isNull);
      await w.settle();
      w.c.readOnly = false;
      await w.settle();
      expect(w.c.fileTakerOf(w.id), isNotNull);
      w.c.disallowedTypes = {PhotosCodec.id};
      await w.settle();
      expect(w.c.fileTakerOf(w.id), isNull);
    });

    testWidgets('are taken by the one that came last, and by none in a sealed box or without a folder', (t) async {
      final w = PhotosWorld(t, _three(), store: MemoryStore()), other = PhotosWorld(t, _three());
      await w.pump();
      final later = other.c.fileTakerOf(other.id) ?? w.c.fileTakerOf(w.id)!;
      final mine = _Other(later);
      w.c.addFileTaker(w.id, mine);
      await t.pumpWidget(const SizedBox());
      expect(w.c.fileTakerOf(w.id), same(mine));
      await other.pump();
      expect(other.c.fileTakerOf(other.id), isNull);
      await t.pumpWidget(const SizedBox());
      final sealed = PhotosWorld(t, _three(), sealed: true, store: MemoryStore());
      await sealed.pump();
      expect(sealed.c.fileTakerOf(sealed.id), isNull);
    });

    testWidgets('a batch in Focus view goes to the box', (t) async {
      final w = PhotosWorld(t, _three(), store: MemoryStore());
      await w.pump();
      await w.enter();
      w.c.fileTakerOf(w.id)!.takeFiles(FileBatch([_file('wall.png', _gray)]));
      await w.load();
      expect(w.saved.photos, hasLength(4));
      expect(w.active.photo!.id, w.saved.photos.last.id);
    });

    for (final isEntering in [true, false]) {
      testWidgets('a batch goes in while Focus view is ${isEntering ? 'entered' : 'left'}, as one step', (t) async {
        final gate = Completer<void>(), store = MemoryStore()..putGate = gate, w = PhotosWorld(t, _three(), store: store);
        await w.pump();
        if (!isEntering) await w.enter();
        final state = w.state;
        w.c.fileTakerOf(w.id)!.takeFiles(
          FileBatch([
            _file('wall.png', _gray),
            _file('door.png', pngOf(40, 30, (_, _) => const Color(0xFF123456))),
          ]),
        );
        await w.load();
        expect((store.puts, w.saved.photos.length), (1, 3), reason: 'it is under way');
        if (isEntering) {
          await w.enter();
        } else {
          w.c.leaveFocusView();
          await w.settle();
        }
        gate.complete();
        await w.load();
        expect(w.state, same(state));
        expect([for (final photo in w.saved.photos.skip(3)) photo.file['name']], ['wall.png', 'door.png']);
        expect(store.notices, isEmpty);
        w.c.undo();
        await w.settle();
        expect((w.saved, w.c.canUndo), (_three(), false));
      });
    }
  });

  group('the strip', () {
    testWidgets('is a list by date whose tiles choose, with words for what is missing', (t) async {
      final semantics = t.ensureSemantics(), w = PhotosWorld(t, _three());
      await w.pump();
      await w.enter();
      final left = [
        for (final id in ['one', 'two', 'none']) t.getTopLeft(find.byKey(photosTileKey(id))).dx,
      ];
      expect(left, [...left]..sort());
      expect(find.bySemanticsLabel('Photo 1 of 3, 2026-05-01'), findsOneWidget);
      expect(find.bySemanticsLabel('Photo 2 of 3, 2026-06-01, After, no scale'), findsOneWidget);
      expect(find.bySemanticsLabel('Photo 3 of 3, No date, no scale'), findsOneWidget);
      expect(find.bySemanticsLabel('Photos by date'), findsOneWidget);
      expect(
        t.getSemantics(find.bySemanticsLabel('Photo 2 of 3, 2026-06-01, After, no scale')),
        isSemantics(isSelected: true, isButton: true, hasTapAction: true),
      );
      await t.tap(find.byKey(photosTileKey('none')));
      await w.settle();
      expect((w.active.photo!.id, w.line, w.hasFocus), ('none', noDateText, true));
      semantics.dispose();
    });

    testWidgets('makes only the tiles in view, and asks for their pictures and the one that shows', (t) async {
      final w = PhotosWorld(t, _many(80));
      await w.pump();
      expect(_asked(w).length, lessThan(8), reason: 'the dates that fit on the page');
      PhotosStrip.tilesMade = 0;
      await w.enter();
      expect(PhotosStrip.tilesMade, lessThan(80));
      expect(_asked(w).toSet(), containsAll(['p79']));
      expect(_asked(w).length, inInclusiveRange(9, 13));
      final asked = w.state.wanted;
      await t.pump();
      expect(w.state.wanted, same(asked));
      // The wheel moves it, and the photo that shows stays.
      await w.wheel(t.getCenter(find.byKey(photosStripKey)), -100000);
      expect(_asked(w), containsAll(['p0', 'p5', 'p79']));
      expect(_asked(w), isNot(contains('p70')));
      expect(w.active.photo!.id, 'p79');
      w.active.choosePhoto('p40');
      await w.settle();
      expect(find.byKey(photosTileKey('p40')), findsOneWidget, reason: 'it scrolls to it');
    });

    testWidgets('the photo is asked for in the size it has on the screen, and never above its own', (t) async {
      final big = boxOf(
        photos: [
          photo('big', date: '2026-05-01', more: {'width': 6000, 'height': 4000}),
        ],
      );
      final w = PhotosWorld(t, big);
      await w.pump();
      int size() => w.state.wanted.single.longSide;
      final onPage = size();
      await w.enter();
      final fitted = size();
      expect((onPage < fitted, fitted < 1200, fitted >= w.pane.longSide(1)), (true, true, true));
      await w.wheel(w.middle, -200);
      expect(size(), greaterThan(fitted));
      for (var i = 0; i < 6; i++) {
        await w.wheel(w.middle, -300);
      }
      expect(size(), 6000);
    });
  });

  group('zoom and pan', () {
    group('the photo in sight stays when the dates change the order:', () {
    /// A caption and a mark made now are for the photo [id].
    Future<void> expectWorkOn(PhotosWorld w, String id) async {
      expect((w.active.photo!.id, w.pane.photo.id), (id, id));
      w.active
        ..showDetailsTab(PhotosDetailsTab.photo)
        ..showsDetails = true;
      await w.settle();
      await w.t.enterText(find.byKey(photosFieldKey('caption')), 'Attic');
      await w.t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      await w.tool(PhotosTool.pin);
      await w.click(w.middle);
      expect([
        for (final photo in w.saved.photos)
          if (photo.caption == 'Attic' && photo.marks.length == 1) photo.id,
      ], [id]);
      expect(w.saved.photos.expand((photo) => photo.marks), hasLength(1));
    }

    testWidgets('a date typed for a photo that was just added', (t) async {
      final store = MemoryStore(), w = PhotosWorld(t, boxOf(), store: store);
      await w.pump();
      await w.enter();
      store.toPick = [
        _file('a.png', pictures.pngOf(400, 300, taken: '2024:01:01 10:00:00')),
        _file('b.png', pictures.pngOf(400, 300, shade: 9, taken: '2025:01:01 10:00:00')),
      ];
      await t.tap(find.text('Add photos'));
      await w.load();
      final b = w.active.photo!;
      expect((w.saved.photos.length, b.file['name']), (2, 'b.png'));
      w.active
        ..showDetailsTab(PhotosDetailsTab.photo)
        ..showsDetails = true;
      await w.settle();
      await t.enterText(find.byKey(photosFieldKey('date')), '2023-01-01');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(w.saved.shown.photos.first.id, b.id);
      await expectWorkOn(w, b.id);
    });

    testWidgets('a change from outside', (t) async {
      final w = PhotosWorld(t, boxOf(photos: [photo('a', date: '2024-01-01'), photo('b', date: '2025-01-01')]));
      await w.pump();
      await w.enter();
      expect(w.active.photo!.id, 'b');
      w.outside(boxOf(photos: [photo('a', date: '2024-01-01'), photo('b', date: '2023-01-01')]));
      await w.settle();
      await expectWorkOn(w, 'b');
    });
  });

  testWidgets('Focus view begins with the photo the page shows, a newer one that came too', (t) async {
    final all = [for (final (index, id) in ['a', 'b', 'c'].indexed) photo(id, date: '202$index-01-01')];
    final w = PhotosWorld(t, boxOf(photos: [all.first]));
    await w.pump();
    for (final count in [2, 3]) {
      w.outside(boxOf(photos: all.sublist(0, count)));
      await w.settle();
    }
    expect(w.pane.photo.id, 'c');
    await w.enter();
    expect(w.active.photo!.id, 'c');
  });

  group('the photo in sight', () {
    PhotoSight sightAfter(List<List<Object?>> steps) {
      final sight = PhotoSight(PhotosSession());
      addTearDown(sight.view.dispose);
      for (final photos in steps) {
        sight.sync(boxOf(photos: photos));
      }
      return sight;
    }

    final early = photo('b', date: '2023-01-01'), a = photo('a', date: '2024-01-01');

    test('stays after the only photo was deleted and others came', () {
      final sight = sightAfter([
        [photo('x', date: '2022-01-01')],
        [],
        [a],
      ]);
      expect((sight.photo!.id, sight.session.photoId), ('a', 'a'));
      sight.sync(boxOf(photos: [early, a]));
      expect(sight.photo!.id, 'a');
    });

    test('stays after the first one was undone and another came', () {
      final sight = sightAfter([
        [],
        [photo('x', date: '2022-01-01')],
        [],
        [a, photo('b', date: '2025-01-01')],
      ]);
      expect(sight.photo!.id, 'b');
      sight.sync(boxOf(photos: [early, a]));
      expect(sight.photo!.id, 'b');
    });
  });

  testWidgets('the photo, the zoom and the place are kept for the session, for each photo', (t) async {
      final w = PhotosWorld(t, _three());
      await w.pump();
      await w.enter();
      w.active.choosePhoto('one');
      await w.settle();
      await w.wheel(w.middle, -300);
      final place = (w.viewport.center, w.viewport.scale);
      w.active.choosePhoto('two');
      await w.settle();
      expect(w.viewport.scale, isNot(place.$2));
      w.active.choosePhoto('one');
      await w.settle();
      expect((w.viewport.center, w.viewport.scale), place);
      w.c.leaveFocusView();
      await w.settle();
      expect(w.pane.photo.id, 'two', reason: 'the page shows the newest');
      await w.enter();
      expect((w.pane.photo.id, w.viewport.center, w.viewport.scale), ('one', place.$1, place.$2));
      await t.tap(find.byKey(photosFitButtonKey));
      await w.settle();
      expect(w.viewport.scale, lessThan(place.$2));
      expect(w.saved, _three());
    });

    test('a fitted view stays fitted, zoom keeps the point under the pointer and has its limits', () {
      final moved = <PhotoPlaceInView?>[];
      final view = PhotoViewController(onMoved: moved.add)..show(const Rect.fromLTWH(0, 0, 400, 300), null);
      addTearDown(view.dispose);
      view.layout(const Size(424, 324));
      expect(view.viewport.scale, 1);
      view.layout(const Size(824, 624));
      expect(view.viewport.scale, 2);
      expect(moved, isEmpty);
      const focal = Offset(100, 80);
      final under = view.viewport.toSurface(focal);
      view.zoomBy(3, focal);
      expect(view.viewport.toSurface(focal).distanceTo(under), lessThan(1e-9));
      view.scaleTo(1e9);
      expect(view.viewport.scale, largestPhotoScale);
      view.panBy(const Offset(1e9, 1e9));
      expect((view.viewport.center.x, view.viewport.center.y), (0, 0));
      view.scaleTo(0.0001);
      expect((view.viewport.scale, moved.last), (2, null));
    });

    test('of a photo that is lined up, points go to the screen and back', () {
      const look = PhotosLook(
        background: Colors.white,
        empty: Colors.grey,
        surface: Colors.white,
        text: Colors.black,
        muted: Colors.grey,
        accent: Colors.blue,
        small: TextStyle(fontSize: 12),
        scaler: TextScaler.noScaling,
      );
      final data = boxOf(
        photos: [
          photo('a', more: frame),
          photo('b', more: moved(30, 40)),
        ],
      );
      final photoB = data.photo('b')!;
      final pane = PhotoPane(
        photo: photoB,
        marks: const [],
        unit: data.unit,
        viewport: const PhotoViewport(size: Size(400, 300), center: PhotoPoint(200, 150), scale: 2),
        look: look,
        texts: PhotoTexts(),
        place: photoB.align!.transform,
      );
      expect(pane.toScreen(const PhotoPoint(170, 110)), const Offset(200, 150));
      expectPoint(pane.toPhoto(const Offset(200, 150)), 170, 110);
    });
  });

  group('marks', () {
    test('each color has an edge that stands out from it, and one of the two from any photo', () {
      double contrast(Color a, Color b) {
        final (one, two) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
        return one > two ? one / two : two / one;
      }

      for (final color in MarkColor.values) {
        expect(contrast(color.fill, color.edge), greaterThan(4.5), reason: color.name);
        for (var gray = 0; gray <= 255; gray += 5) {
          final photo = Color.fromARGB(255, gray, gray, gray);
          final best = [contrast(color.fill, photo), contrast(color.edge, photo)].reduce((a, b) => a > b ? a : b);
          expect(best, greaterThan(2), reason: '${color.name} on $gray');
        }
      }
    });

    testWidgets('keep their size on the screen while the photo is zoomed', (t) async {
      final pin = mark('pin', 'pin', [
        [100, 100],
      ], {'label': 'Damp'});
      final w = PhotosWorld(
        t,
        boxOf(
          photos: [
            photo('p', marks: [pin]),
          ],
        ),
      );
      await w.pump();
      await w.enter();
      final before = w.pane.laid.single, scale = w.pane.scale;
      await w.wheel(w.place(100, 100), -300);
      final after = w.pane.laid.single;
      expect(w.pane.scale, greaterThan(scale * 2));
      expect(after.radius, before.radius);
      expect(after.bounds.size, before.bounds.size);
    });

    testWidgets('a tag stays in the view while its mark is', (t) async {
      final data = boxOf(
        photos: [
          photo(
            'p',
            date: '2026-05-01',
            marks: [
              mark(
                'm',
                'pin',
                [
                  [395, 150],
                ],
                {'label': 'At the very edge'},
              ),
            ],
          ),
        ],
      );
      final w = PhotosWorld(t, data);
      await w.pump(window: const Size(500, 700));
      await w.enter();
      expect(w.pane.laid.single.tagArea!.right, lessThanOrEqualTo(w.viewport.size.width));
    });
  });

  testWidgets('a picture that isn\'t there says why, and the marks still work', (t) async {
    final store = MemoryStore(), good = store.keep(_gray);
    final bad = store.keep(pngOf(41, 30, (_, _) => const Color(0xFF445566)));
    final gone = store.keep(pngOf(42, 30, (_, _) => const Color(0xFF445566)));
    store.folder.remove(gone['file']);
    store.folder[bad['file']! as String] = Uint8List(bad['size']! as int);
    final w = PhotosWorld(
      t,
      _three((id) => {'one': good, 'two': bad, 'none': gone}[id]!),
      store: store,
    );
    await w.pump();
    await w.enter();
    await w.load();
    expect(find.text('This photo is damaged'), findsOneWidget);
    await w.click(w.place(100, 100));
    expect(w.active.selection, {'pin'});
    w.active.choosePhoto('none');
    await w.load();
    expect(find.text('Still syncing'), findsOneWidget);
    w.active.choosePhoto('one');
    await w.load();
    expect(find.text('Still syncing'), findsNothing);
    expect(find.text('This photo is damaged'), findsNothing);
    expect(w.state.pictures.of('one').image, isNotNull);
  });

  testWidgets('the surface is one node that says what shows', (t) async {
    final semantics = t.ensureSemantics(), w = PhotosWorld(t, _three());
    await w.pump();
    await w.enter();
    expect(
      find.bySemanticsLabel(RegExp(r'^Photo comparison\. Photo 2 of 3, 2026-06-01, After, no scale\. 1 mark')),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('the details are beside the photo from 900 px, and a sheet below it under that', (t) async {
    final w = PhotosWorld(t, _three());
    w.module.details.isOpen = null;
    await w.pump(window: const Size(900, 700));
    await w.enter();
    Rect of(Key key) => t.getRect(find.byKey(key));
    expect(of(photosDetailsKey).left, of(photosSurfaceKey).right);
    t.view.physicalSize = const Size(899, 700);
    await w.settle();
    expect(find.byKey(photosDetailsKey), findsNothing);
    await t.tap(find.byKey(photosDetailsButtonKey));
    await w.settle();
    expect(of(photosDetailsKey).top, greaterThan(of(photosSurfaceKey).bottom));
    await t.tap(find.byKey(photosDetailsCloseKey));
    await w.settle();
    expect(find.byKey(photosDetailsKey), findsNothing);
  });

  group('the module', () {
    testWidgets('Insert makes a selected box of 480 by 360 in the unit of the app', (t) async {
      final w = PhotosWorld(t, _three(), newUnit: () => PhotosUnit.inch, store: MemoryStore());
      await w.pump();
      w.canvas.currentState!.commands[PhotosCommandIds.insert]!.run();
      await w.settle();
      final box = w.c.page.nodes.whereType<BoxRecord>().last;
      expect((box.bounds.width, box.bounds.height, w.c.selectedId), (480, 360, box.id));
      expect(w.module.codec.decode(box.data!.decode(), 1).unit, PhotosUnit.inch);
    });

    test('a template has the proportions of the newest photo, within limits', () {
      final module = PhotosModule();
      Size? of(int width, int height) => module.templateSize(
        boxOf(
          photos: [
            photo('p', date: '2026-05-01', more: {'width': width, 'height': height}),
            photo('older', date: '2025-05-01'),
          ],
        ),
        newPhotosBoxSize,
      );
      expect(of(400, 300), const Size(480, 480));
      final high = of(100, 4000)!, wide = of(4000, 100)!;
      expect((high.height, high.width), (640, 320));
      expect((wide.height, wide.width), (240, 480));
      expect(module.templateSize(boxOf(), newPhotosBoxSize), isNull);
      expect(module.exportFormats(_three()), [ExportFormat.png]);
    });

    test('its files are converted', () async {
      final store = MemoryStore(), kept = store.keep(_gray), module = PhotosModule();
      final data = boxOf(photos: [photo('one', file: kept)]);
      final after = await module.convertAttachments(data, AttachmentStorage.embedded, store, []);
      expect(after!.photos.single.file['data'], isA<String>());
      expect(await module.convertAttachments(data, AttachmentStorage.folder, store, []), isNull);
    });

    testWidgets('its commands act on the box that is edited, and are off without one', (t) async {
      final w = PhotosWorld(t, _three(), store: MemoryStore());
      await w.pump();
      Command command(String id) => w.canvas.currentState!.commands[id]!;
      expect(command(PhotosCommandIds.tool(PhotosTool.pin)).enabled, isFalse);
      await w.enter();
      command(PhotosCommandIds.tool(PhotosTool.pin)).run();
      expect(w.active.tool, PhotosTool.pin);
      expect(command(PhotosCommandIds.tool(PhotosTool.pin)).checked, isTrue);
      command(PhotosCommandIds.selectAll).run();
      expect(w.active.selection, {'pin'});
      expect(command(PhotosCommandIds.follow).enabled, isFalse, reason: 'a pin has no length');
      command(PhotosCommandIds.colorOf(MarkColor.green)).run();
      expect(w.saved.mark('pin')!.color, MarkColor.green);
      command(PhotosCommandIds.delete).run();
      expect(w.saved.mark('pin'), isNull);
      command(PhotosCommandIds.previousPhoto).run();
      expect((w.active.photo!.id, command(PhotosCommandIds.previousPhoto).enabled), ('one', false));
      expect(command(PhotosCommandIds.clearScale).enabled, isTrue);
      command(PhotosCommandIds.unitOf(PhotosUnit.mm)).run();
      expect(w.saved.unit, PhotosUnit.mm);
      command(PhotosCommandIds.deletePhoto).run();
      expect(w.saved.photo('one'), isNull);
      final fitted = w.viewport.scale;
      command(PhotosCommandIds.zoomIn).run();
      await w.settle();
      expect(w.viewport.scale, greaterThan(fitted));
      command(PhotosCommandIds.fit).run();
      await w.settle();
      expect(w.viewport.scale, fitted);
      command(PhotosCommandIds.details).run();
      await w.settle();
      expect(find.byKey(photosDetailsKey), findsOneWidget);
      command(PhotosCommandIds.addPhotos).run();
      await w.settle();
      expect(w.store!.picks, 1);
      w.c.leaveFocusView();
      await w.settle();
      expect(command(PhotosCommandIds.tool(PhotosTool.pin)).enabled, isFalse);
    });
  });
}

final class _Other with FileTaker {
  _Other(this.other);

  final FileTaker other;

  @override
  bool takesFile(String name) => other.takesFile(name);

  @override
  int get maxFileBytes => other.maxFileBytes;

  @override
  void takeFiles(FileBatch batch) {}
}
