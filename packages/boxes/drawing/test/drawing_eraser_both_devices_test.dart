// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two devices erase from one drawing, and their pages merge as sync merges
// them: a local Undo never takes back what the other device erased (0204).

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const _codec = DrawingCodec();

class _Ctx implements ToolContext {
  _Ctx(this.controller);
  @override
  final CanvasController controller;
  @override
  double get scale => 1;
  @override
  Brightness get brightness => Brightness.light;
  @override
  NotedColors get colors => NotedColors.light;
  @override
  void repaintOverlay() {}
}

ToolPointer _at(double y) => ToolPointer(position: Offset(200, y), kind: PointerDeviceKind.mouse, time: Duration.zero);

Stroke _line(String id, double y) =>
    Stroke(id: id, points: Float64List.fromList([10, y, 0.5, 0, 190, y, 0.5, 10]));

/// One device with the page open.
class _Device {
  _Device(NotedPage page) {
    c = CanvasController(page, ModuleRegistry()..register(drawing))..onHistoryRefused = refused.add;
  }

  final drawing = DrawingModule();
  final refused = <bool>[];
  late final CanvasController c;

  DrawingData get data => _codec.decode((c.page.node('a')! as BoxRecord).data!.decode(), 1);
  Set<String> get ink => {for (final s in data.strokes) s.id};

  /// Drags the eraser down x = 200 through every y of [path]; [during] runs after
  /// the point with its index.
  void erase(List<double> path, {Map<int, void Function()> during = const {}}) {
    c.beginToolMark();
    final s = drawing.eraser.start(_Ctx(c), _at(path.first))!;
    c.beginToolSession();
    for (final (i, y) in path.indexed) {
      if (i > 0) s.update(_at(y));
      during[i]?.call();
    }
    s.end();
    c.endToolSession();
  }

  void add(Stroke s) => c.editBox(
    'a',
    data.copyWith(strokes: [...data.strokes, s]),
    undo: StrokeEdit(remove: {s.id}),
  );

  /// Takes in what [other] has, both having started from [base].
  void merge(NotedPage base, _Device other) {
    final r = mergePage(base, c.page, other.c.page, CodecRegistry()..register(_codec), theirsTime: 5);
    expect(r.conflictedIds, isEmpty);
    c.applyExternal(r.page);
  }
}

void main() {
  late NotedPage base;
  late _Device here, there;

  // One drawing at y 100 with S at 120, T at 150, U at 180 and a stroke that
  // nothing erases at 290.
  setUp(() {
    final box = createBox(_codec, const Bounds(100, 100, 200, 200)).withId('a');
    base = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
      commitBox(box, _codec, DrawingData(strokes: [_line('S', 20), _line('T', 50), _line('U', 80), _line('rest', 190)])),
    );
    here = _Device(base);
    there = _Device(base);
  });

  /// Undo says "Not undone" and changes nothing, and there is no Redo of it.
  void refuses() {
    final before = here.c.page;
    here.c.undo();
    expect(here.refused, [false]);
    expect(identical(here.c.page, before), isTrue);
    expect(here.c.canRedo, isFalse);
  }

  group('both erase S, and theirs merges during the drag:', () {
    test('with a stroke they added', () {
      there
        ..erase([110, 130])
        ..add(_line('m', 140));
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there)});
      refuses();
      expect(here.c.canUndo, isFalse);
      here.c.redo();
      expect(here.ink, {'T', 'U', 'rest', 'm'});
      expect(here.data.erased, {'S'});
      // So the other device doesn't get it back either.
      there.merge(base, here);
      expect(there.ink, {'T', 'U', 'rest', 'm'});
    });

    test('with nothing else in it', () {
      there.erase([110, 130]);
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there)});
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
      expect(here.data.erased, {'S'});
    });

    test('of several strokes, what was erased after the merge comes back', () {
      there
        ..erase([110, 130])
        ..add(_line('m', 140));
      // S and T before the merge (which of them they erased can't be told), U after.
      here.erase([110, 165, 195], during: {1: () => here.merge(base, there)});
      expect(here.ink, {'rest', 'm'});
      refuses();
      for (var again = 0; again < 2; again++) {
        here.c.undo();
        expect(here.ink, {'U', 'rest', 'm'});
        expect(here.data.erased, {'S', 'T'});
        expect(here.c.canUndo, isFalse);
        here.c.redo();
        expect(here.ink, {'rest', 'm'});
        expect(here.data.erased, {'S', 'T', 'U'});
      }
      expect(here.refused, [false]);
    });

    test('another box of the drag comes back on the next press', () {
      final b = createBox(_codec, const Bounds(100, 400, 200, 100)).withId('b');
      base = base.insertNode(commitBox(b, _codec, DrawingData(strokes: [_line('b', 20)])));
      here = _Device(base);
      there = _Device(base)..erase([110, 130]);
      here.erase([110, 130, 230, 430], during: {1: () => here.merge(base, there)});
      // U and T went after the merge, and so did b, which is deleted.
      expect(here.c.page.node('b'), isNull);
      refuses();
      here.c.undo();
      expect(here.c.page.node('b')!.toRaw(), base.node('b')!.toRaw());
      expect(here.ink, {'T', 'U', 'rest'});
      expect(here.c.canUndo, isFalse);
    });

    test('while the type is disallowed', () {
      there.erase([110, 130]);
      here.erase([110, 130, 131], during: {
        1: () {
          here.c.disallowedTypes = {_codec.typeId};
          here.merge(base, there);
        },
      });
      here.c.disallowedTypes = const {};
      refuses();
      expect(here.ink, {'T', 'U', 'rest'});
    });
  });

  group('both erase S, and theirs merges after the drag, before Undo:', () {
    for (final added in [true, false]) {
      test(added ? 'with a stroke they added' : 'with nothing else in it', () {
        there.erase([110, 130]);
        if (added) there.add(_line('m', 140));
        here.erase([110, 130]);
        here.merge(base, there);
        refuses();
        expect(here.ink, {'T', 'U', 'rest', if (added) 'm'});
        expect(here.data.erased, {'S'});
      });
    }

    test('undone already, Redo is refused', () {
      here.erase([110, 130]);
      here.c.undo();
      there.erase([110, 130]);
      here.merge(base, there);
      here.c.redo();
      expect(here.refused, [true]);
      expect(here.ink, {'T', 'U', 'rest'});
    });
  });

  group('the other device erases S and undoes it:', () {
    setUp(() => there.erase([110, 130]));

    test('only that: its drawing is as it was, and S was erased here only', () {
      there.c.undo();
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there)});
      expect(here.ink, {'T', 'U', 'rest'});
      here.c.undo();
      expect(here.refused, isEmpty);
      expect(here.ink, {'S', 'T', 'U', 'rest'});
      here.c.redo();
      expect(here.ink, {'T', 'U', 'rest'});
    });

    test('and adds a stroke: the merged drawing does not tell, so Undo is refused', () {
      there.c.undo();
      there.add(_line('m', 140));
      here.erase([110, 130, 131], during: {1: () => here.merge(base, there)});
      refuses();
      expect(here.ink, {'T', 'U', 'rest', 'm'});
    });

    test('and both arrive during the drag, one after the other: S is there, and nothing to undo', () {
      final theirs = there.c.page;
      here.erase([110, 130, 131], during: {
        1: () => here.merge(base, there),
        2: () {
          there.c.undo();
          here.merge(theirs, there);
        },
      });
      expect(here.ink, {'S', 'T', 'U', 'rest'});
      expect(here.c.canUndo, isFalse);
    });
  });

  test('a stroke that came back and is erased again is this drag\'s own', () {
    there.add(_line('m', 140));
    here.erase([110, 130, 131, 110], during: {
      1: () => here.merge(base, there),
      // Another editor puts S back as it was.
      2: () {
        final box = here.c.page.node('a')! as BoxRecord;
        here.c.applyExternal(
          here.c.page.replaceNode(
            commitBox(box, _codec, here.data.copyWith(strokes: [...here.data.strokes, _line('S', 20)], erased: const {})),
          ),
        );
      },
    });
    expect(here.ink, {'T', 'U', 'rest', 'm'});
    here.c.undo();
    expect(here.refused, isEmpty);
    expect(here.ink, {'S', 'T', 'U', 'rest', 'm'});
  });

  test('they only move the box: S comes back, where they put it', () {
    there.c
      ..beginGesture('a')
      ..updateGesture('a', const Bounds(140, 160, 200, 200))
      ..endGesture('a');
    here.erase([110, 130, 131], during: {1: () => here.merge(base, there)});
    here.c.undo();
    expect(here.refused, isEmpty);
    expect(here.ink, {'S', 'T', 'U', 'rest'});
    expect(here.c.page.node('a')!.bounds, const Bounds(140, 160, 200, 200));
  });
}
