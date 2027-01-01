// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_detail_controls.dart';
import 'package:noted_box_photos/src/ui/photos_details.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

// The details panel: every field and button of its three parts.

PhotosData _house() => boxOf(
  tracks: [track('t1', 'Crack'), track('t2', 'Gap')],
  photos: [
    photo(
      'one',
      date: '2026-05-01',
      more: scaleOf(1),
      marks: [
        line('a', 100, track: 't1'),
        mark('pin', 'pin', [
          [100, 100],
        ]),
        line('free', 50),
      ],
    ),
    photo(
      'two',
      date: '2026-06-01',
      more: scaleOf(1),
      marks: [line('b', 120, track: 't1')],
    ),
    photo(
      'bare',
      date: '2026-07-01',
      marks: [line('c', 80, track: 't1')],
    ),
    photo(
      'x',
      more: {...scaleOf(1), 'caption': 'Somewhere'},
      marks: [line('d', 90, track: 't1')],
    ),
    photo('y'),
  ],
);

Future<PhotosWorld> _open(WidgetTester t, {PhotosData? data, String photo = 'one'}) async {
  final w = PhotosWorld(t, data ?? _house(), details: true);
  await w.pump(window: const Size(1200, 1400));
  await w.enter();
  w.active.choosePhoto(photo);
  await w.settle();
  return w;
}

Future<void> _type(PhotosWorld w, String field, String text) async {
  await w.t.enterText(find.byKey(photosFieldKey(field)), text);
  await w.t.testTextInput.receiveAction(TextInputAction.done);
  await w.settle();
}

Future<void> _press(PhotosWorld w, String text) async {
  await w.t.tap(find.widgetWithText(PhotosDetailButton, text).first);
  await w.settle();
}

Future<void> _choose(PhotosWorld w, String from, String to) async {
  await w.t.tap(find.text(from).last);
  await w.t.pumpAndSettle();
  await w.t.tap(find.text(to).last);
  await w.t.pumpAndSettle();
}

String _words(PhotosWorld w, Key row) => w.t
    .widgetList<Text>(find.descendant(of: find.byKey(row), matching: find.byType(Text)))
    .map((text) => text.data)
    .join(' | ');

void main() {
  group('the photo', () {
    testWidgets('a photo without a date is asked about, and the next one comes', (t) async {
      final w = await _open(t, photo: 'x');
      expect(find.text('When was this taken?'), findsOneWidget);
      await _type(w, 'date', '2026-5-2 9:30');
      expect(w.saved.photo('x')!.date!.text, '2026-05-02 09:30');
      expect(find.text('When was this taken?'), findsNothing);
      await _press(w, 'Next photo without a date');
      expect(w.active.photo!.id, 'y');
      expect(find.text('Next photo without a date'), findsNothing);
      // Another photo's field, and nothing of the last one in it.
      expect(t.widget<TextField>(find.byKey(photosFieldKey('date'))).controller!.text, '');
    });

    testWidgets('a date that isn\'t one stays, with why; an empty one takes the date away', (t) async {
      final w = await _open(t);
      await _type(w, 'date', 'last May');
      expect(w.saved.photo('one')!.date!.text, '2026-05-01');
      expect(find.text(dateProblem), findsOneWidget);
      await _type(w, 'date', '2026-02-30');
      expect(find.text(dateProblem), findsOneWidget);
      // The way out is barred until it is right, or dropped.
      w.active.choosePhoto('two');
      await w.settle();
      expect(w.active.photo!.id, 'one');
      await w.key(LogicalKeyboardKey.escape);
      expect(t.widget<TextField>(find.byKey(photosFieldKey('date'))).controller!.text, '2026-05-01');
      await _type(w, 'date', '');
      expect(w.saved.photo('one')!.date, isNull);
    });

    testWidgets('a date is picked from a calendar, and only for the photo it was asked for', (t) async {
      final w = await _open(t);
      await t.tap(find.byKey(photosCalendarKey));
      await t.pumpAndSettle();
      await t.tap(find.text('17'));
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(w.saved.photo('one')!.date!.json, '2026-05-17');
      await t.tap(find.byKey(photosCalendarKey));
      await t.pumpAndSettle();
      w.active.choosePhoto('two');
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(w.saved.photo('two')!.date!.json, '2026-06-01');
      expect(w.saved.photo('one')!.date!.json, '2026-05-17');
    });

    testWidgets('the date of the photo itself says so, until one is typed', (t) async {
      final data = boxOf(
        photos: [
          photo('p', date: '2026-05-01T10:00:00', more: {'dateFrom': 'photo'}),
        ],
      );
      final w = await _open(t, data: data, photo: 'p');
      expect(find.text('From the photo'), findsOneWidget);
      await _type(w, 'date', '2026-05-02');
      expect(find.text('From the photo'), findsNothing);
    });

    testWidgets('a caption, the unit and the scale', (t) async {
      final w = await _open(t);
      await _type(w, 'caption', 'North wall');
      expect(w.saved.photo('one')!.caption, 'North wall');
      expect(w.line, contains('North wall'));
      expect(find.text(scaleSentence), findsOneWidget);
      await _choose(w, 'Centimeters', 'Meters');
      expect(w.saved.unit, PhotosUnit.m);
      await _type(w, 'scale', '250 cm');
      expect(w.saved.photo('one')!.scale!.meters, 2.5);
      await _press(w, 'Remove scale');
      expect(w.saved.photo('one')!.scale, isNull);
      expect(find.text(scaleSentence), findsNothing);
      await _press(w, 'Set scale');
      expect((w.active.tool, w.hasFocus), (PhotosTool.setScale, true));
    });

    testWidgets('a deleted photo gives its place to the next, and says what went', (t) async {
      final w = await _open(t);
      await _press(w, 'Delete photo');
      expect((w.saved.photo('one'), w.active.photo!.id), (null, 'two'));
      expect(w.active.notice!.text, 'Photo of 2026-05-01 and its 3 marks deleted');
      await t.tap(find.text('Undo'));
      await w.settle();
      expect(w.saved, _house());
    });

    testWidgets('a photo without marks or a date, and Undo after another change', (t) async {
      final w = await _open(t, photo: 'y');
      await _press(w, 'Delete photo');
      final notice = w.active.notice!;
      expect(notice.text, 'Photo without a date deleted');
      w.active.setUnit(PhotosUnit.m);
      await w.settle();
      expect(w.active.notice, isNull);
      notice.action!();
      await w.settle();
      expect(w.active.notice!.text, ActivePhotos.changedSinceText);
      expect((w.saved.unit, w.saved.photo('y')), (PhotosUnit.m, null), reason: 'it undoes only its own step');
    });

    for (final (field, typed) in const [('caption', 'North wall'), ('date', '2026-06-09')]) {
      testWidgets('Undo beside a deleted photo keeps a $field that was typed since, and undoes nothing', (t) async {
        final w = await _open(t);
        await _press(w, 'Delete photo');
        await t.enterText(find.byKey(photosFieldKey(field)), typed);
        await w.settle();
        expect(w.active.text, isNotNull, reason: 'it isn\'t written yet');
        await t.tap(find.text('Undo'));
        await w.settle();
        final two = w.saved.photo('two')!;
        expect(field == 'date' ? two.date!.json : two.caption, typed);
        expect((w.saved.photo('one'), w.active.text), (null, null));
        expect(w.active.notice!.text, ActivePhotos.changedSinceText);
      });
    }

    // What changed on the page since the photo was deleted, and the box that is
    // the same all along.
    BoxRecord other(PhotosWorld w) =>
        commitBox(createBox(w.module.codec, const Bounds(900, 40, 300, 200)), w.module.codec, boxOf());
    final since = <String, void Function(PhotosWorld w)>{
      'the page\'s background changed': (w) => w.c.setBackground(PageBackground.graph),
      'another box changed': (w) => w.c.replaceBoxData({w.c.page.nodes.last.id: _house()}),
      'another box was added': (w) => w.c.insertBox(other(w)),
      'this box was moved': (w) => w.c
        ..beginGesture(w.id)
        ..updateGesture(w.id, const Bounds(60, 60, 500, 400))
        ..endGesture(w.id),
    };
    for (final MapEntry(key: name, value: change) in since.entries) {
      testWidgets('Undo beside a deleted photo takes nothing else back when $name', (t) async {
        final w = await _open(t);
        w.c.insertBox(other(w));
        await w.settle();
        await _press(w, 'Delete photo');
        final notice = w.active.notice!;
        change(w);
        final page = w.c.page;
        await w.settle();
        notice.action!();
        await w.settle();
        expect(w.c.page, same(page));
        expect(w.active.notice!.text, ActivePhotos.changedSinceText);
      });
    }

    testWidgets('Undo beside a deleted photo keeps a draft that is open in another box', (t) async {
      final w = await _open(t);
      w.c.insertBox(other(w));
      await w.settle();
      await _press(w, 'Delete photo');
      final id = w.c.page.nodes.last.id;
      void draft() => w.c
        ..removeEditorCommit(draft)
        ..replaceBoxData({id: _house()});
      w.c.addEditorCommit(draft, boxId: id);
      await t.tap(find.text('Undo'));
      await w.settle();
      final drafted = w.c.page.node(id)! as BoxRecord;
      expect(w.module.codec.decode(drafted.data!.decode(), 1), _house());
      expect(w.saved.photo('one'), isNull);
      expect(w.active.notice!.text, ActivePhotos.changedSinceText);
    });

    testWidgets('Undo beside a deleted photo works again only for its own step', (t) async {
      final w = await _open(t);
      await _press(w, 'Delete photo');
      final notice = w.active.notice!;
      since['this box was moved']!(w);
      w.c.undo();
      // Its step is the one that Undo would take, and nothing else changed.
      notice.action!();
      await w.settle();
      expect(w.saved, _house());
      w.c.redo();
      w.c.undo();
      final page = w.c.page;
      notice.action!();
      await w.settle();
      expect(w.c.page, same(page));
      expect(w.active.notice!.text, ActivePhotos.changedSinceText);
    });

    testWidgets('Undo beside a deleted photo waits for a date that is refused', (t) async {
      final w = await _open(t);
      await _press(w, 'Delete photo');
      await t.enterText(find.byKey(photosFieldKey('date')), 'last May');
      await w.settle();
      await t.tap(find.text('Undo'));
      await w.settle();
      expect((w.saved.photo('one'), w.active.text?.controller.text), (null, 'last May'));
      expect(find.text(dateProblem), findsOneWidget);
    });

    testWidgets('the unit is above the length, and is said to be for all', (t) async {
      final w = await _open(t);
      final unit = t.getTopLeft(find.text('Unit')).dy;
      expect(unit, lessThan(t.getTopLeft(find.byKey(photosFieldKey('scale'))).dy));
      expect(unit, greaterThan(t.getTopLeft(find.text('Scale')).dy));
      await w.tool(PhotosTool.setScale);
      expect(w.line, contains('The unit is for the whole box.'));
    });

    testWidgets('Follow as has all the width, and tells a long name', (t) async {
      final name = 'Crack by the door ${'of the long corridor ' * 3}'.trim();
      final w = await _open(
        t,
        data: boxOf(
          tracks: [track('t1', name)],
          photos: [
            photo('one', date: '2026-05-01', marks: [line('a', 100, track: 't1')]),
          ],
        ),
      );
      w.active
        ..select(['a'])
        ..showDetailsTab(PhotosDetailsTab.marks);
      await t.pumpAndSettle();
      final menu = find.widgetWithText(PhotosDetailMenu<String?>, 'Follow as');
      final button = find.descendant(of: menu, matching: find.byType(PhotosFocusRing));
      expect(t.getSize(button).width, t.getSize(menu).width);
      expect(find.byTooltip(name), findsWidgets);
    });

    testWidgets('the tabs stay on one line at 200 %', (t) async {
      final w = PhotosWorld(t, _house(), details: true);
      await w.pump(textScale: 2);
      await w.enter();
      final tops = {for (final tab in PhotosDetailsTab.values) t.getCenter(find.byKey(photosDetailsTabKey(tab))).dy};
      expect(tops, hasLength(1));
      expect(t.takeException(), isNull);
    });

    testWidgets('what can\'t be shown is told, kept, and can be deleted', (t) async {
      final data = boxOf(
        photos: [
          photo(
            'p',
            date: '2026-05-01',
            marks: [
              mark('m', 'star', [
                [1, 1],
              ]),
            ],
          ),
          {'id': 'later', 'panorama': true},
        ],
        tracks: ['what'],
      );
      final w = await _open(t, data: data, photo: 'p');
      for (final name in ['Mark 1 of photo 1', 'Photo 2', 'Followed name 1']) {
        expect(find.text(name), findsOneWidget);
      }
      await _type(w, 'caption', 'Kept');
      expect(w.saved.unusable, hasLength(3));
      final place = data.unusable.first.place;
      await t.tap(find.widgetWithText(PhotosDetailButton, 'Delete').first);
      await w.settle();
      expect(w.saved.unusable, hasLength(2));
      expect(w.saved.unusable.map((item) => item.place), isNot(contains(place)));
    });

    testWidgets('a number that can\'t be saved is offered for removal, and nothing else can be done', (t) async {
      final text = jsonEncode(_house().json).replaceFirst('"width":400', '"note":1e999,"width":400');
      final w = PhotosWorld(t, _house(), details: true);
      final old = w.record!;
      final record = BoxRecord.create(
        id: old.id,
        typeId: old.typeId,
        dataVersion: 1,
        bounds: old.bounds,
        data: RawJson.trusted(text),
        snapshotText: '',
        rev: 'r-2',
      );
      w.c.applyExternal(w.c.page.replaceNode(record), save: false);
      await w.pump(window: const Size(1200, 1400));
      await w.enter();
      expect(find.byKey(photosNoticeActionKey), findsOneWidget);
      w.active
        ..choosePhoto('one')
        ..select(['a']);
      expect(w.active.deleteSelection(), isFalse);
      await w.settle();
      await t.tap(find.byKey(photosNoticeActionKey));
      await w.settle();
      expect(w.saved, _house());
      expect(w.saved.isWritable, isTrue);
      expect(w.active.notice!.text, contains('can\'t be undone'));
    });
  });

  group('the marks', () {
    testWidgets('are a list with a node each, which selects', (t) async {
      final semantics = t.ensureSemantics(), w = await _open(t);
      w.active.showDetailsTab(PhotosDetailsTab.marks);
      await w.settle();
      expect(find.bySemanticsLabel('Line, 100.00 cm'), findsOneWidget);
      expect(find.bySemanticsLabel('Pin 1'), findsOneWidget);
      await w.tool(PhotosTool.pin);
      await t.tap(find.byKey(photosMarkRowKey('pin')));
      await w.settle();
      expect(w.active.selection, {'pin'});
      expect(w.active.tool, PhotosTool.select);
      expect(t.getSemantics(find.byKey(photosMarkRowKey('pin'))), isSemantics(isSelected: true, isButton: true));
      semantics.dispose();
    });

    testWidgets('only the rows in view are made', (t) async {
      final data = boxOf(
        photos: [
          photo(
            'one',
            date: '2026-05-01',
            marks: [
              for (var i = 0; i < 200; i++)
                mark('m$i', 'pin', [
                  [i, 10],
                ]),
            ],
          ),
        ],
      );
      final w = await _open(t, data: data);
      PhotosDetailsPanel.rowsMade = 0;
      w.active.showDetailsTab(PhotosDetailsTab.marks);
      await w.settle();
      expect(PhotosDetailsPanel.rowsMade, inInclusiveRange(10, 120));
    });

    testWidgets('number, label and color of the one that is selected', (t) async {
      final w = await _open(t);
      w.active.select(['pin']);
      await w.settle();
      await _type(w, 'number', '12');
      await _type(w, 'label', 'Damp');
      await _choose(w, 'Red', 'Blue');
      final pin = w.saved.mark('pin')!;
      expect((pin.number, pin.label, pin.color), (12, 'Damp', MarkColor.blue));
      await _type(w, 'number', 'twelve');
      expect(w.saved.mark('pin')!.number, 12);
      expect(w.active.text!.problem, isNotNull);
      await w.key(LogicalKeyboardKey.escape);
      await _press(w, 'Delete mark');
      expect(w.saved.mark('pin'), isNull);
    });

    testWidgets('several get a color and are deleted together', (t) async {
      final w = await _open(t);
      w.active.select(['pin', 'free']);
      await w.settle();
      expect(find.text('2 marks selected'), findsOneWidget);
      await _choose(w, 'Red', 'Green');
      expect(w.saved.mark('free')!.color, MarkColor.green);
      await _press(w, 'Delete marks');
      expect(w.saved.photo('one')!.marks.map((mark) => mark.id), ['a']);
    });

    testWidgets('a line follows a new name, one there is, or nothing', (t) async {
      final w = await _open(t);
      w.active.select(['free']);
      await w.settle();
      await _type(w, 'follow', 'Joint');
      expect(w.saved.trackOf(w.saved.mark('free')!)!.name, 'Joint');
      expect(w.saved.tracks, hasLength(3));
      await _choose(w, 'Joint', 'Gap');
      expect(w.saved.mark('free')!.trackId, 't2');
      await _choose(w, 'Gap', 'Nothing');
      expect(w.saved.mark('free')!.trackId, isNull);
      // A name that is there already is that one.
      await _type(w, 'follow', 'Gap');
      expect((w.saved.mark('free')!.trackId, w.saved.tracks.length), ('t2', 3));
      // One mark of a photo at most.
      w.active.follow(null);
      expect(w.active.follow('t1'), isFalse);
      expect(w.active.notice!.isProblem, isTrue);
    });
  });

  testWidgets('a mark that follows one past those that are shown says which', (t) async {
    final w = await _open(
      t,
      data: boxOf(
        tracks: [for (var i = 0; i <= PhotosLimits.tracks; i++) track('t$i', 'Name $i')],
        photos: [
          photo('one', marks: [line('a', 50, track: 't${PhotosLimits.tracks}')]),
        ],
      ),
    );
    expect(w.active.data.shown.tracks, hasLength(PhotosLimits.tracks));
    w.active.select(['a']);
    await w.settle();
    expect(t.takeException(), isNull);
    expect(find.text('Name ${PhotosLimits.tracks}'), findsOneWidget);
    await _choose(w, 'Name ${PhotosLimits.tracks}', 'Name 99');
    expect(w.saved.mark('a')!.trackId, 't99');
  });

  group('the followed marks', () {
    testWidgets('a row for each photo, with the change since the first', (t) async {
      final w = await _open(t);
      w.active.showDetailsTab(PhotosDetailsTab.followed);
      await w.settle();
      expect(_words(w, photosTrackRowKey('a')), '2026-05-01 | 100.00 cm · First');
      expect(_words(w, photosTrackRowKey('b')), '2026-06-01 | 120.00 cm · Change +20.00 cm');
      expect(_words(w, photosTrackRowKey('c')), '2026-07-01 | 80.0 (No scale) · Change —');
      expect(_words(w, photosTrackRowKey('d')), 'No date, Somewhere | 90.00 cm · Change —');
      expect(find.text('—'), findsOneWidget, reason: 'nothing follows the other name');
      await t.tap(find.byKey(photosTrackRowKey('b')));
      await w.settle();
      expect(w.active.photo!.id, 'two');
      expect(w.active.selection, {'b'});
      expect(w.active.detailsTab, PhotosDetailsTab.followed);
    });

    testWidgets('a name is changed, or deleted with what follows it', (t) async {
      final w = await _open(t);
      w.active.showDetailsTab(PhotosDetailsTab.followed);
      await w.settle();
      await t.enterText(find.byKey(photosFieldKey('track')).first, 'Big crack');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await w.settle();
      expect(w.saved.track('t1')!.name, 'Big crack');
      await _press(w, 'Stop following on all photos');
      expect((w.saved.track('t1'), w.saved.mark('a')!.trackId), (null, null));
    });
  });

  testWidgets('what is typed in a field that goes is written, a number too', (t) async {
    final w = await _open(t);
    await t.enterText(find.byKey(photosFieldKey('caption')), 'North wall');
    w.active.showsDetails = false;
    await w.settle();
    expect(w.saved.photo('one')!.caption, 'North wall');
    w.active.showsDetails = true;
    await w.settle();
    await t.enterText(find.byKey(photosFieldKey('date')), '2020-01-01');
    w.active.showsDetails = false;
    await w.settle();
    expect(w.saved.photo('one')!.date!.text, '2020-01-01');
  });
}
