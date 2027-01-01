// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_detail_controls.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

// What is typed in a field and not written yet, against everything that can
// happen to the box: it lands, or is kept beside what came, or is told.

/// The box of these tests. What differs from it is what another device did.
PhotosData _house({
  String caption = 'Old',
  String date = '2026-05-01',
  String file = 'hash-one',
  num meters = 1,
  bool hasScale = true,
  String unit = 'cm',
  String label = 'Old',
  int number = 3,
  String? follows,
  String trackName = 'Crack',
  String other = '',
  bool hasPhoto = true,
  bool hasPin = true,
  bool hasLine = true,
  bool hasTrack = true,
  bool isTaken = false,
}) => boxOf(
  unit: unit,
  tracks: [if (hasTrack) track('t1', trackName), track('t2', 'Gap')],
  photos: [
    if (hasPhoto)
      photo(
        'one',
        date: date,
        file: {'hash': file, 'file': '$file.jpg'},
        more: {'caption': caption, if (hasScale) ...scaleOf(meters)},
        marks: [
          if (hasPin)
            mark(
              'pin',
              'pin',
              [
                [300, 100],
              ],
              {'number': number, 'label': label},
            ),
          if (hasLine) line('line', 50, track: follows),
          if (isTaken) line('taken', 80, track: 't1'),
        ],
      ),
    photo('two', date: '2026-06-01', more: {if (other.isNotEmpty) 'caption': other}),
  ],
);

/// Each field there is, with what is typed in it.
enum _Field {
  caption('caption', 'Mine'),
  label('label', 'Mine'),
  trackName('track', 'Mine'),
  follow('follow', 'Mine'),
  newText('', 'Mine'),
  date('date', '2020-02-02'),
  drawnLength('scale', '7 m'),
  length('scale', '7 m'),
  number('number', '12');

  const _Field(this.field, this.typed);

  final String field;
  final String typed;

  static const numbers = [date, drawnLength, length, number];

  /// Another device changes what this field is for.
  PhotosData clash() => switch (this) {
    caption => _house(caption: 'Theirs'),
    label => _house(label: 'Theirs'),
    trackName => _house(trackName: 'Theirs'),
    follow => _house(follows: 't2'),
    newText => _house(file: 'hash-other'),
    date => _house(date: '2021-01-01'),
    drawnLength || length => _house(meters: 5),
    number => _house(number: 9),
  };

  /// Another device takes away what this field is for.
  PhotosData gone() => switch (this) {
    label || number => _house(hasPin: false),
    follow => _house(hasLine: false),
    trackName => _house(hasTrack: false),
    _ => _house(hasPhoto: false),
  };

  /// Whether [data] has what was typed.
  bool isIn(PhotosData data) => switch (this) {
    caption => data.photo('one')?.caption == typed,
    label => data.mark('pin')?.label == typed,
    trackName => data.track('t1')?.name == typed,
    follow => data.tracks.any((track) => track.name == typed && data.mark('line')?.trackId == track.id),
    newText => data.photo('one')?.marks.any((mark) => mark.kind == MarkKind.text && mark.label == typed) ?? false,
    date => data.photo('one')?.date?.text == typed,
    drawnLength => switch (data.photo('one')?.scale) {
      final scale? => scale.meters == 7 && scale.a.y > 200 && scale.b.x > scale.a.x + 50,
      _ => false,
    },
    length => switch (data.photo('one')?.scale) {
      final scale? => scale.meters == 7 && scale.a == at(0, 0) && scale.b == at(100, 0),
      _ => false,
    },
    number => data.mark('pin')?.number == 12,
  };
}

Finder _find(_Field field) =>
    field == _Field.newText ? find.byKey(photosTextKey) : find.byKey(photosFieldKey(field.field)).first;

/// A box in Focus view with the field for [field] open, and [typed] in it.
Future<PhotosWorld> _open(WidgetTester t, _Field field, {String? typed, MemoryStore? store}) async {
  final w = PhotosWorld(t, _house(), details: true, store: store);
  await w.pump(window: const Size(1200, 1400));
  await w.enter();
  await _begin(w, field, typed ?? field.typed);
  return w;
}

Future<void> _begin(PhotosWorld w, _Field field, String typed) async {
  final active = w.active..choosePhoto('one');
  switch (field) {
    case _Field.caption || _Field.date || _Field.length:
      active.showDetailsTab(PhotosDetailsTab.photo);
    case _Field.label || _Field.number:
      active.select(['pin']);
    case _Field.follow:
      active.select(['line']);
    case _Field.trackName:
      active.showDetailsTab(PhotosDetailsTab.followed);
    case _Field.newText:
      await w.tool(PhotosTool.text);
      await w.click(w.place(60, 240));
    case _Field.drawnLength:
      await w.tool(PhotosTool.setScale);
      await w.drag([w.place(50, 250), w.place(100, 250), w.place(150, 250)]);
  }
  await w.settle();
  await w.t.enterText(_find(field), typed);
  await w.settle();
  expect(active.text?.controller.text, typed);
}

Future<void> _submit(PhotosWorld w) async {
  await w.t.testTextInput.receiveAction(TextInputAction.done);
  await w.settle();
}

PhotosData _read(BoxRecord box) => codec.decode(box.data!.decode(), 1);

/// The box, and the versions that were kept beside it.
List<PhotosData> _versions(PhotosWorld w) => [
  _read(w.record!),
  if (nextBoxConflict(w.record!)?.node case final other?) _read(readNode(other, fallbackId: w.id) as BoxRecord),
];

void _expectBoth(PhotosWorld w, _Field field, PhotosData theirs) {
  expect(w.record!.isConflicted, isTrue);
  final versions = _versions(w);
  expect(versions, hasLength(2));
  expect(versions.where(field.isIn), hasLength(1), reason: 'what was typed');
  expect(versions.where((data) => data == theirs), hasLength(1), reason: 'what came');
}

int _steps(PhotosWorld w) {
  w.c
    ..readOnly = false
    ..disallowedTypes = const {};
  var steps = 0;
  while (w.c.canUndo) {
    w.c.undo();
    steps++;
  }
  return steps;
}

String _unsaved(String typed) => 'This wasn\'t saved: $typed';

/// What can come for the box as a whole.
final _comes = <String, NotedPage Function(PhotosWorld w)>{
  'deletes the box': (w) => w.c.page.removeNode(w.id),
  'seals the box': (w) => w.c.page.replaceNode(w.record!.withSeal(BoxSeal(rev: w.record!.rev, at: 5, by: 'steward'))),
  'has a newer version of the box': (w) => w.c.page.replaceNode(
    BoxRecord.create(
      id: w.id,
      typeId: PhotosCodec.id,
      dataVersion: 2,
      bounds: w.record!.bounds,
      data: RawJson.encode({'v': 2, 'more': 'theirs'}),
      snapshotText: '',
      rev: 'newer',
    ),
  ),
};

/// What ends editing without the user having said what to do with the field.
final _ends = <String, Future<void> Function(PhotosWorld w)>{
  'a page switch': (w) async {
    w.c.commitOpenEditors();
    await w.t.pumpWidget(const SizedBox());
  },
  'the page turning read-only': (w) async => w.c.readOnly = true,
  'the type disallowed': (w) async => w.c.disallowedTypes = {PhotosCodec.id},
  'the panel closed': (w) async => w.active.showsDetails = false,
  'Focus view left': (w) async => w.c.leaveFocusView(),
};

void main() {
  for (final field in _Field.values) {
    group('${field.name}, typed and not written:', () {
      testWidgets('something else in the box changes: the field stays open and both land', (t) async {
        final w = await _open(t, field), entry = w.active.text;
        w.outside(_house(other: 'Theirs'));
        await w.settle();
        expect(w.active.text, same(entry));
        expect((entry!.controller.text, w.active.notice), (field.typed, null));
        expect(w.saved, _house(other: 'Theirs'), reason: 'nothing is written yet');
        await _submit(w);
        expect(w.active.text, isNull);
        expect(field.isIn(w.saved), isTrue);
        expect((w.saved.photo('two')!.caption, w.record!.isConflicted), ('Theirs', false));
      });

      testWidgets('something else changes, and it is written before the next frame', (t) async {
        final w = await _open(t, field);
        w.outside(_house(other: 'Theirs'));
        expect(w.active.commitText(), isTrue);
        expect(field.isIn(w.saved), isTrue);
        expect((w.saved.photo('two')!.caption, w.record!.isConflicted), ('Theirs', false));
        await w.settle();
      });

      for (final (name, change) in [('changes', field.clash), ('is taken away', field.gone)]) {
        testWidgets('what it is for $name: both versions are kept', (t) async {
          final w = await _open(t, field), theirs = change();
          w.outside(theirs);
          _expectBoth(w, field, theirs);
          await w.settle();
          _expectBoth(w, field, theirs);
          expect(w.active.text, isNull);
          expect(t.takeException(), isNull);
        });

        testWidgets('what it is for $name with nothing typed: theirs comes, without a word', (t) async {
          final w = await _open(t, field);
          await t.enterText(_find(field), w.active.text!.start);
          await w.settle();
          final theirs = change();
          w.outside(theirs);
          await w.settle();
          expect((w.saved, w.record!.isConflicted, w.c.canUndo), (theirs, false, false));
          expect(w.active.text, isNull);
          // A line that was drawn is the user's too.
          const drawing = 'The photos changed, so what you were drawing was dropped.';
          expect(w.active.notice?.text, field == _Field.drawnLength ? drawing : null);
        });
      }

      testWidgets('two changes without a frame, the second of what it is for: both versions are kept', (t) async {
        final w = await _open(t, field), theirs = field.clash();
        w.outside(_house(other: 'Theirs'));
        expect(w.record!.isConflicted, isFalse);
        w.outside(theirs);
        _expectBoth(w, field, theirs);
        final mine = _versions(w).firstWhere(field.isIn);
        expect(mine.photo('two')!.caption, 'Theirs', reason: 'it was written on what the first brought');
        await w.settle();
        expect(w.active.text, isNull);
      });

      for (final MapEntry(key: name, value: end) in _ends.entries) {
        // The field over the photo isn't the panel's.
        if (name == 'the panel closed' && field == _Field.newText) continue;
        testWidgets('$name writes it, as one step', (t) async {
          final w = await _open(t, field);
          await end(w);
          expect(field.isIn(w.saved), isTrue, reason: 'at once');
          await w.settle();
          expect(field.isIn(w.saved), isTrue);
          expect(t.takeException(), isNull);
          expect(_steps(w), 1);
          expect(w.saved, _house());
        });

        testWidgets('$name with nothing typed writes nothing', (t) async {
          final w = await _open(t, field);
          await t.enterText(_find(field), w.active.text!.start);
          await end(w);
          await w.settle();
          expect((w.saved, w.c.canUndo), (_house(), false));
        });
      }

      testWidgets('Undo takes it back, and Redo brings it', (t) async {
        final w = await _open(t, field);
        w.active.undo();
        await w.settle();
        expect((w.saved, w.active.text, w.c.canRedo), (_house(), null, true));
        w.active.redo();
        await w.settle();
        expect(field.isIn(w.saved), isTrue);
      });

      testWidgets('Escape drops it, without a word', (t) async {
        final w = await _open(t, field);
        await w.key(LogicalKeyboardKey.escape);
        expect((w.saved, w.active.text, w.active.notice, w.c.canUndo), (_house(), null, null, false));
      });
    });
  }

  group('a page that comes', () {
    for (final MapEntry(key: name, value: page) in _comes.entries) {
      for (final field in _Field.numbers) {
        testWidgets('$name, with a ${field.name} typed: it is kept', (t) async {
          final w = await _open(t, field);
          w.c.applyExternal(page(w), save: false);
          await w.settle();
          final box = w.record!, other = nextBoxConflict(box)?.node;
          final kept = [
            box,
            if (other != null) readNode(other, fallbackId: w.id) as BoxRecord,
          ].where((box) => box.dataVersion == 1).map(_read);
          expect(kept.where(field.isIn), hasLength(1));
          if (name.contains('newer')) {
            expect(box.toRaw().text, contains('theirs'));
          }
          expect(t.takeException(), isNull);
        });
      }

      testWidgets('$name, with nothing typed: it comes as it is', (t) async {
        final w = await _open(t, _Field.date);
        await t.enterText(_find(_Field.date), w.active.text!.start);
        await w.settle();
        final next = page(w);
        w.c.applyExternal(next, save: false);
        await w.settle();
        expect(w.record?.toRaw().text, (next.node(w.id) as BoxRecord?)?.toRaw().text);
        expect(w.c.canUndo, isFalse);
      });

      testWidgets('$name, with a date that can\'t be written: the page says so', (t) async {
        final store = MemoryStore(), w = await _open(t, _Field.date, typed: 'last May', store: store);
        w.c.applyExternal(page(w), save: false);
        await w.settle();
        expect(store.notices, [_unsaved('last May')]);
        expect(w.module.active.box, isNull);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('a page that came without the question: what was typed is told', (t) async {
      final w = await _open(t, _Field.date), theirs = _Field.date.clash();
      // The record is put in the page as a whole, and no editor is asked.
      expect(w.c.replaceBoxData({w.id: theirs}), 1);
      await w.settle();
      expect((w.saved, w.active.text), (theirs, null));
      expect(w.active.notice!.text, _unsaved('2020-02-02'));
    });

    testWidgets('the line that was drawn stays with no field open, while its photo is as it was', (t) async {
      final w = await _open(t, _Field.drawnLength), drawn = w.input.scaleLine;
      await t.enterText(_find(_Field.drawnLength), '');
      w.active.dropText();
      await w.settle();
      expect((w.active.text, w.input.scaleLine), (null, drawn));
      w.outside(_house(other: 'Theirs'));
      await w.settle();
      expect((w.input.scaleLine, w.active.notice), (drawn, null));
      w.outside(_house(file: 'hash-other'));
      await w.settle();
      expect(
        (w.input.scaleLine, w.active.notice?.text),
        (null, 'The photos changed, so what you were drawing was dropped.'),
      );
    });
  });

  group('what can\'t be written', () {
    testWidgets('and what it is for changes: theirs lands, and it is told at once', (t) async {
      for (final (field, typed) in const [
        (_Field.date, 'last May'),
        (_Field.length, 'long'),
        (_Field.drawnLength, 'long'),
        (_Field.number, 'twelve'),
      ]) {
        final w = await _open(t, field, typed: typed), theirs = field.clash();
        w.outside(theirs);
        await w.settle();
        expect((w.saved, w.record!.isConflicted, w.active.text), (theirs, false, null));
        expect(w.active.notice!.text, _unsaved(typed));
        expect(find.text(_unsaved(typed)), findsOneWidget);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('and something else changes: the field stays', (t) async {
      final w = await _open(t, _Field.date, typed: 'last May');
      w.outside(_house(other: 'Theirs'));
      await w.settle();
      expect((w.active.text?.controller.text, w.active.notice), ('last May', null));
    });

    testWidgets('Enter refuses it: the field stays, and nothing else is said', (t) async {
      final w = await _open(t, _Field.date, typed: 'last May');
      await _submit(w);
      expect((w.active.text?.problem, w.active.notice), (dateProblem, null));
    });

    testWidgets('Undo and the panel that closes tell it at once', (t) async {
      final w = await _open(t, _Field.date, typed: 'last May');
      w.active.undo();
      await w.settle();
      expect((w.active.text, w.active.notice!.text), (null, _unsaved('last May')));
      w.active.closeNotice();
      await _begin(w, _Field.number, 'twelve');
      w.active.showsDetails = false;
      await w.settle();
      expect((w.active.text, w.active.notice!.text), (null, _unsaved('twelve')));
      expect(w.saved, _house());
    });

    testWidgets('the user goes on to another field: it is told', (t) async {
      final w = await _open(t, _Field.date, typed: 'last May');
      await _submit(w);
      await t.enterText(_find(_Field.caption), 'Mine');
      await w.settle();
      expect((w.active.text!.target is CaptionText, w.active.notice!.text), (true, _unsaved('last May')));
    });

    testWidgets('Escape says nothing, then and later', (t) async {
      final w = await _open(t, _Field.date, typed: 'last May');
      await _submit(w);
      await w.key(LogicalKeyboardKey.escape);
      expect((w.active.text, w.active.notice), (null, null));
      w.c.leaveFocusView();
      await w.settle();
      await w.enter();
      expect(w.active.notice, isNull);
    });

    for (final name in ['Focus view left', 'the page turning read-only']) {
      testWidgets('$name: it is told when the box is next edited, once', (t) async {
        final store = MemoryStore(), w = await _open(t, _Field.date, typed: 'last May', store: store);
        await _ends[name]!(w);
        await w.settle();
        w.c.leaveFocusView();
        w.c.readOnly = false;
        await w.settle();
        expect((w.saved, w.module.active.box, store.notices.length), (_house(), null, 0));
        final said = announced(t);
        await w.enter();
        expect(w.active.notice!.text, _unsaved('last May'));
        await t.pump(const Duration(milliseconds: 400));
        expect(said.where((words) => words == _unsaved('last May')), hasLength(1));
        w.active.closeNotice();
        w.c.leaveFocusView();
        await w.settle();
        await w.enter();
        expect(w.active.notice, isNull);
      });
    }

    testWidgets('a name that got taken is told when the box is next edited', (t) async {
      final w = await _open(t, _Field.follow, typed: 'Crack');
      w.outside(_house(isTaken: true));
      await w.settle();
      await _submit(w);
      expect(w.active.text?.problem, isNotNull);
      w.c.leaveFocusView();
      await w.settle();
      await w.enter();
      expect((w.saved, w.active.notice!.text), (_house(isTaken: true), _unsaved('Crack')));
    });

    testWidgets('a page switch: it is told when the box is next edited, and not in another box', (t) async {
      final w = await _open(t, _Field.date, typed: 'last May');
      w.c.commitOpenEditors();
      // The file is written meanwhile.
      await w.settle();
      await t.pumpWidget(const SizedBox());
      await w.settle();
      final other = PhotosWorld(t, _house(), module: w.module);
      await other.pump();
      await other.enter();
      expect(other.active.notice, isNull);
      await t.pumpWidget(const SizedBox());
      final again = PhotosWorld.again(w);
      await again.pump();
      await again.enter();
      expect(again.active.notice!.text, _unsaved('last May'));
    });

    testWidgets('the type disallowed: the page says so, and a page without files says nothing', (t) async {
      for (final store in [MemoryStore(), null]) {
        final w = await _open(t, _Field.date, typed: 'last May', store: store);
        w.c.disallowedTypes = {PhotosCodec.id};
        await w.settle();
        if (store != null) expect(store.notices, [_unsaved('last May')]);
        w.c.disallowedTypes = const {};
        await w.settle();
        w.c.leaveFocusView();
        await w.settle();
        await w.enter();
        expect(w.active.notice, isNull);
        expect(jsonEncode(codec.encode(w.saved)), encoded(_house()));
        await t.pumpWidget(const SizedBox());
      }
    });
  });
}
