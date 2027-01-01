// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Three-way page merges of a drawing box two devices drew in, moved, cropped
// or erased from (data integrity R-7): ink keeps its place on the page and a
// new stroke stays inside the box. The edits are made with the real tools.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const _codec = DrawingCodec();
const _boxId = 'b000000000000001';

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

ToolPointer _at(Offset p, int ms) =>
    ToolPointer(position: p, kind: PointerDeviceKind.mouse, time: Duration(milliseconds: ms));

BoxRecord _box(NotedPage page) => page.node(_boxId)! as BoxRecord;

DrawingData _data(NotedPage page) => _codec.decode(_box(page).data!.decode(), 1);

/// Where content zero of the box is on [page].
Offset _anchor(NotedPage page) {
  final d = _data(page);
  return _box(page).bounds.rect.topLeft + Offset(d.originX, d.originY);
}

/// The page rectangle of every stroke's ink, by stroke id.
Map<String, Rect> _ink(NotedPage page) {
  final a = _anchor(page);
  return {
    for (final s in _data(page).strokes)
      s.id: Rect.fromLTRB(s.extent.$1, s.extent.$2, s.extent.$3, s.extent.$4).inflate(s.size / 2).shift(a),
  };
}

bool _contains(Rect outer, Rect inner) =>
    inner.left >= outer.left - 1e-6 &&
    inner.top >= outer.top - 1e-6 &&
    inner.right <= outer.right + 1e-6 &&
    inner.bottom <= outer.bottom + 1e-6;

/// The page open on one device.
class _Device {
  _Device(NotedPage page) {
    final modules = ModuleRegistry()..register(drawing);
    c = CanvasController(page, modules)..onHistoryRefused = refused.add;
  }

  final DrawingModule drawing = DrawingModule();
  late final CanvasController c;
  final List<bool> refused = [];

  NotedPage get page => c.page;
  Rect get rect => _box(page).bounds.rect;

  void _run(CanvasTool tool, List<Offset> points) {
    c.beginToolMark();
    final s = tool.start(_Ctx(c), _at(points.first, 0))!;
    c.beginToolSession();
    for (var i = 1; i < points.length; i++) {
      s.update(_at(points[i], i * 10));
    }
    s.end();
    c.endToolSession();
  }

  /// Draws from [a] to [b] (page coordinates) and returns the stroke's id.
  String draw(Offset a, Offset b) {
    final before = {for (final s in _data(page).strokes) s.id};
    _run(drawing.pen, [a, b]);
    return _data(page).strokes.map((s) => s.id).singleWhere((id) => !before.contains(id));
  }

  void eraseAt(Offset p) => _run(drawing.eraser, [p]);

  void setBounds(Rect r) {
    c.beginGesture(_boxId);
    c.updateGesture(_boxId, r.bounds);
    c.endGesture(_boxId);
  }

  void move(Offset by) => setBounds(rect.shift(by));
}

NotedPage _merge(NotedPage base, NotedPage mine, NotedPage theirs) {
  final r = mergePage(base, mine, theirs, CodecRegistry()..register(_codec), theirsTime: 5);
  expect(r.conflictedIds, isEmpty);
  return r.page;
}

/// The base: a box at (100, 100), 200 x 200, with the stroke `a` in it.
NotedPage _basePage({BoxLayout? layout, Bounds bounds = const Bounds(100, 100, 200, 200)}) {
  final d = _Device(
    NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
        .insertNode(commitBox(createBox(_codec, bounds).withId(_boxId), _codec, DrawingData())),
  );
  final o = Offset(bounds.x, bounds.y);
  d.draw(o + const Offset(60, 60), o + const Offset(90, 90));
  expect(d.rect, bounds.rect);
  final page = d.page;
  return layout == null
      ? page
      : page.withMeta(page.meta.withManaged(true)).replaceNode(_box(page).withRawLayout(layout.toRaw()));
}

void main() {
  late NotedPage base;
  late _Device a;
  late _Device b;

  setUp(() {
    base = _basePage();
    a = _Device(base);
    b = _Device(base);
  });

  /// Merges both ways round and checks that all ink is where it was drawn but
  /// for [moved], that it is inside the box, and the box is [box].
  void check(Rect box, {Offset moved = Offset.zero, Set<String> cropped = const {}}) {
    final drawn = {..._ink(base)};
    for (final d in [a, b]) {
      final shift = _anchor(d.page) - _anchor(base);
      _ink(d.page).forEach((id, r) => drawn[id] = r.shift(-shift));
    }
    final erased = {..._data(a.page).erased, ..._data(b.page).erased};
    drawn.removeWhere((id, _) => erased.contains(id));
    for (final (name, mine, theirs) in [('a into b', b, a), ('b into a', a, b)]) {
      final out = _merge(base, mine.page, theirs.page);
      final ink = _ink(out);
      expect(ink.keys.toSet(), drawn.keys.toSet(), reason: name);
      ink.forEach((id, r) {
        expect(r, drawn[id]!.shift(moved), reason: '$name: stroke $id moved');
        if (!cropped.contains(id)) {
          expect(_contains(_box(out).bounds.rect, r), isTrue, reason: '$name: stroke $id is clipped');
        }
      });
      expect(_box(out).bounds.rect, box, reason: name);
    }
  }

  group('growth against a stroke inside:', () {
    void inside() => b.draw(const Offset(150, 200), const Offset(200, 220));

    test('left', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      inside();
      expect(a.rect, const Rect.fromLTRB(60, 100, 300, 300));
      check(a.rect);
    });

    test('up', () {
      a.draw(const Offset(150, 120), const Offset(150, 64));
      inside();
      expect(a.rect, const Rect.fromLTRB(100, 60, 300, 300));
      check(a.rect);
    });

    test('right', () {
      a.draw(const Offset(250, 150), const Offset(336, 150));
      inside();
      expect(a.rect, const Rect.fromLTRB(100, 100, 340, 300));
      check(a.rect);
    });

    test('down', () {
      a.draw(const Offset(150, 250), const Offset(150, 336));
      inside();
      expect(a.rect, const Rect.fromLTRB(100, 100, 300, 340));
      check(a.rect);
    });
  });

  test('both grew left: the outer edge', () {
    a.draw(const Offset(120, 150), const Offset(64, 150));
    b.draw(const Offset(120, 250), const Offset(24, 250));
    check(const Rect.fromLTRB(20, 100, 300, 300));
  });

  test('one grew left, the other right', () {
    a.draw(const Offset(120, 150), const Offset(64, 150));
    b.draw(const Offset(280, 250), const Offset(336, 250));
    check(const Rect.fromLTRB(60, 100, 340, 300));
  });

  test('one grew up and left, the other down and right', () {
    a.draw(const Offset(120, 120), const Offset(64, 34));
    b.draw(const Offset(280, 280), const Offset(336, 376));
    check(const Rect.fromLTRB(60, 30, 340, 380));
  });

  test('growth against a move: the ink moves with the box', () {
    a.draw(const Offset(120, 150), const Offset(64, 150));
    b.move(const Offset(200, 50));
    check(const Rect.fromLTRB(260, 150, 500, 350), moved: const Offset(200, 50));
  });

  test('growth against a move and a stroke', () {
    a.draw(const Offset(120, 150), const Offset(64, 150));
    b.move(const Offset(200, 50));
    b.draw(const Offset(350, 200), const Offset(400, 220));
    check(const Rect.fromLTRB(260, 150, 500, 350), moved: const Offset(200, 50));
  });

  test('moves on both sides, each along another axis: one move is taken whole (2026-12-30 discovery-7 R-3)', () {
    a.move(const Offset(50, 0));
    a.draw(const Offset(180, 250), const Offset(230, 250));
    b.move(const Offset(0, 80));
    b.draw(const Offset(120, 300), const Offset(64, 300));
    expect((_anchor(a.page), _anchor(b.page)), (const Offset(150, 100), const Offset(100, 180)));
    for (final (m, t, at) in [(a, b, const Offset(150, 100)), (b, a, const Offset(100, 180))]) {
      final out = _merge(base, m.page, t.page);
      expect(_anchor(out), at);
      expect(_box(out).bounds.rect, Rect.fromLTRB(at.dx - 40, at.dy, at.dx + 200, at.dy + 200));
      final ink = _ink(out);
      expect(ink, hasLength(3));
      for (final side in [m, t]) {
        _ink(side.page).forEach((id, r) => expect(ink[id], r.shift(at - _anchor(side.page))));
      }
      for (final r in ink.values) {
        expect(_contains(_box(out).bounds.rect, r), isTrue);
      }
    }
  });

  test('growth against a crop: the crop stays, with the new stroke inside', () {
    a.draw(const Offset(120, 250), const Offset(64, 250));
    b.setBounds(const Rect.fromLTRB(100, 100, 260, 220));
    check(const Rect.fromLTRB(60, 100, 260, 254));
  });

  test('ink cropped on one side stays cropped when the other side draws', () {
    final old = _data(base).strokes.single.id;
    a.setBounds(const Rect.fromLTRB(100, 100, 300, 140));
    b.draw(const Offset(120, 120), const Offset(64, 120));
    check(const Rect.fromLTRB(60, 100, 300, 140), cropped: {old});
  });

  test('a stroke drawn and then cropped by the same user stays cropped', () {
    final s = a.draw(const Offset(120, 250), const Offset(180, 250));
    a.setBounds(const Rect.fromLTRB(100, 100, 300, 220));
    b.draw(const Offset(120, 150), const Offset(64, 150));
    check(const Rect.fromLTRB(60, 100, 300, 220), cropped: {s});
  });

  test('growth against an erase', () {
    a.draw(const Offset(120, 150), const Offset(64, 150));
    b.draw(const Offset(150, 250), const Offset(200, 250));
    b.eraseAt(const Offset(175, 175));
    expect(_data(b.page).strokes, hasLength(1));
    check(a.rect);
  });

  test('one side unchanged: the other is taken as it is', () {
    a.draw(const Offset(120, 250), const Offset(64, 250));
    a.setBounds(Rect.fromLTRB(a.rect.left, 100, 300, 220));
    expect(_box(_merge(base, base, a.page)).toRaw(), _box(a.page).toRaw());
    expect(_box(_merge(base, a.page, base)).toRaw(), _box(a.page).toRaw());
  });

  test('moves and resizes on both sides stay last write wins (0051)', () {
    a.move(const Offset(50, 0));
    b.setBounds(const Rect.fromLTRB(100, 100, 260, 220));
    expect(_box(_merge(base, a.page, b.page)).bounds, _box(a.page).bounds);
    expect(_box(_merge(base, b.page, a.page)).bounds, _box(b.page).bounds);
    // A stroke drawn and erased again leaves only its erased id.
    a.draw(const Offset(200, 150), const Offset(250, 150));
    a.eraseAt(const Offset(225, 150));
    expect(_data(a.page).erased, hasLength(1));
    expect(_box(_merge(base, a.page, b.page)).bounds, _box(a.page).bounds);
    expect(_box(_merge(base, b.page, a.page)).bounds, _box(b.page).bounds);
  });

  test('a conflict keeps each version as it is, with its own frame (2026-12-30 discovery-7 R-1)', () {
    // Edited outside Noted: the revision stayed, the snapshot text didn't.
    final was = _box(base);
    final mine = base.replaceNode(
      was.withContent(data: was.data!, dataVersion: 1, snapshotText: 'kept', newRev: 'x').withLayoutRestored(
        null,
        rev: was.rev,
        baseRev: was.baseRev,
      ),
    );
    expect((_box(mine).rev, _data(mine).originX), (was.rev, 0));
    b.draw(const Offset(120, 150), const Offset(64, 150));
    expect((b.rect.left, _data(b.page).originX), (60, 40));
    for (final (m, t) in [(mine, b.page), (b.page, mine)]) {
      final r = mergePage(base, m, t, CodecRegistry()..register(_codec), theirsTime: 5);
      expect(r.conflictedIds, {_boxId});
      expect(_box(r.page).withoutConflicts().toRaw(), _box(m).toRaw());
      expect(_box(r.page).conflicts.single.node, _box(t).toRaw());
      expect(_ink(r.page), _ink(m));
    }
  });

  test('a drawing edited outside Noted is not rewritten to fit a move made here (2026-12-30 verification R-9)', () {
    // The revision stayed; the origin and the snapshot text didn't.
    final was = _box(base);
    final outside = base.replaceNode(
      commitBox(was, _codec, _data(base).copyWith(originX: 0.5))
          .withContent(
            data: RawJson.encode(_codec.encode(_data(base).copyWith(originX: 0.5))),
            dataVersion: 1,
            snapshotText: 'written elsewhere',
            newRev: 'x',
          )
          .withLayoutRestored(null, rev: was.rev, baseRev: was.baseRev),
    );
    expect((_box(outside).rev, _box(outside).snapshotText), (was.rev, 'written elsewhere'));
    a.move(const Offset(50, 0));
    expect((a.rect.left, _box(a.page).data), (150, was.data));
    final r = mergePage(base, a.page, outside, CodecRegistry()..register(_codec), theirsTime: 5);
    expect(r.conflictedIds, {_boxId});
    expect(_box(r.page).withoutConflicts().toRaw(), _box(outside).toRaw());
    expect(_box(r.page).conflicts.single.node, _box(a.page).toRaw());
    expect(_ink(r.page), _ink(outside));
    // The other way round the new origin moved the ink here too: mine wins
    // (0051), and its place needs no other data.
    expect(_box(_merge(base, outside, a.page)).toRaw(), _box(outside).toRaw());
  });

  test('an origin that is not whole keeps the ink exactly in place', () {
    final box = _box(base);
    final d = _data(base);
    base = base.replaceNode(commitBox(box, _codec, d.copyWith(originX: 0.5)));
    a = _Device(base);
    b = _Device(base);
    a.draw(const Offset(120, 150), const Offset(64, 150));
    b.move(const Offset(200, 0));
    b.draw(const Offset(350, 200), const Offset(400, 220));
    for (final (m, t) in [(a, b), (b, a)]) {
      final out = _merge(base, m.page, t.page);
      expect(_anchor(out), _anchor(b.page));
      expect(_box(out).bounds.rect, const Rect.fromLTRB(260, 100, 500, 300));
    }
  });

  test('merging the result again changes nothing', () {
    a.draw(const Offset(120, 150), const Offset(64, 150));
    b.draw(const Offset(280, 250), const Offset(336, 250));
    final out = _merge(base, a.page, b.page);
    expect(_box(out).bounds.rect, const Rect.fromLTRB(60, 100, 340, 300));
    // Against the file it was merged from, and saved.
    expect(_box(_merge(b.page, out, b.page)).toRaw(), _box(out).toRaw());
    expect(_box(_merge(out, out, out)).toRaw(), _box(out).toRaw());
    // From the old base with either side: the same box but for its revision.
    for (final again in [
      _merge(base, out, b.page),
      _merge(base, b.page, out),
      _merge(base, out, a.page),
      _merge(base, a.page, out),
    ]) {
      expect(_box(again).bounds, _box(out).bounds);
      expect(_box(again).data, _box(out).data);
    }
  });

  group('undo and redo of a growing stroke:', () {
    test('before the merge', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      b.draw(const Offset(280, 250), const Offset(336, 250));
      a.c.undo();
      check(const Rect.fromLTRB(100, 100, 340, 300));
      a.c.redo();
      expect(a.refused, isEmpty);
      // Redone, the stroke and its growth are back (0204).
      check(const Rect.fromLTRB(60, 100, 340, 300));
    });

    test('of a growth the base has, against a stroke in the grown part', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      base = a.page;
      b = _Device(base);
      a.c.undo();
      b.draw(const Offset(84, 250), const Offset(150, 250));
      check(const Rect.fromLTRB(80, 100, 300, 300));
    });

    test('after the merge: refused, the merged box stays (0204)', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      b.draw(const Offset(280, 250), const Offset(336, 250));
      a.c.applyExternal(_merge(base, a.page, b.page));
      final merged = a.page;
      expect(_box(merged).bounds.rect, const Rect.fromLTRB(60, 100, 340, 300));
      a.c.undo();
      expect(a.refused, [false]);
      expect(a.page, same(merged));
    });

    test('a redo left from before the merge is refused too', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      a.c.undo();
      b.draw(const Offset(120, 250), const Offset(24, 250));
      a.c.applyExternal(_merge(base, a.page, b.page));
      final merged = a.page;
      expect(_box(merged).bounds.rect, const Rect.fromLTRB(20, 100, 300, 300));
      a.c.redo();
      expect(a.refused, [true]);
      expect(a.page, same(merged));
    });

    test('of a stroke drawn after the merge', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      b.draw(const Offset(280, 250), const Offset(336, 250));
      a.c.applyExternal(_merge(base, a.page, b.page));
      final merged = a.page;
      a.draw(const Offset(80, 200), const Offset(14, 200));
      expect(a.rect, const Rect.fromLTRB(10, 100, 340, 300));
      final drawn = _ink(a.page);
      a.c.undo();
      expect(a.rect, _box(merged).bounds.rect);
      expect(_ink(a.page), _ink(merged));
      a.c.redo();
      expect(a.rect, const Rect.fromLTRB(10, 100, 340, 300));
      expect(_ink(a.page), drawn);
      expect(a.refused, isEmpty);
    });
  });

  group('an older file put back by sync (ReplacedVersions):', () {
    /// [mine], whose saved file is [newer], takes in [older], which [newer] replaced.
    NotedPage putBack(NotedPage older, NotedPage newer, [NotedPage? mine]) {
      final replaced = ReplacedVersions()..saved(older, newer);
      return replaced.merge(newer, mine ?? newer, older, a.c.modules.codecs, theirsTime: 5).page;
    }

    /// Every stroke of [from] is where it is there, inside the box.
    void asIn(NotedPage out, NotedPage from) {
      expect(_ink(out), _ink(from));
      expect(_box(out).bounds.rect, _box(from).bounds.rect);
      _ink(out).forEach((id, r) {
        expect(_contains(_box(out).bounds.rect, r), isTrue, reason: 'stroke $id is clipped');
      });
    }

    for (final (side, from, to) in [
      ('left', const Offset(120, 150), const Offset(64, 150)),
      ('up', const Offset(150, 120), const Offset(150, 64)),
      ('right', const Offset(250, 150), const Offset(336, 150)),
      ('down', const Offset(150, 250), const Offset(150, 336)),
    ]) {
      test('grown $side since: the ink stays and is inside the box', () {
        a.draw(from, to);
        asIn(putBack(base, a.page), a.page);
      });
    }

    test('grown and cropped since: the ink stays, and the crop', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      a.setBounds(const Rect.fromLTRB(60, 100, 300, 220));
      final out = putBack(base, a.page);
      expect(_ink(out), _ink(a.page));
      expect(_box(out).bounds.rect, a.rect);
    });

    test('moved and drawn in since: the ink stays where the newer version has it', () {
      a.move(const Offset(200, 50));
      a.draw(const Offset(320, 200), const Offset(264, 200));
      asIn(putBack(base, a.page), a.page);
    });

    test('only moved since: the older place, the ink with the box, as before', () {
      a.move(const Offset(200, 50));
      final out = putBack(base, a.page);
      expect(_box(out).bounds.rect, _box(base).bounds.rect);
      expect(_box(out).data, _box(a.page).data);
    });

    test('a move made here and not saved yet is kept', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      final newer = a.page;
      a.move(const Offset(200, 50));
      asIn(putBack(base, newer, a.page), a.page);
    });

    test('a stroke drawn here and not saved yet stays where it was drawn', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      final newer = a.page;
      a.draw(const Offset(280, 250), const Offset(336, 250));
      asIn(putBack(base, newer, a.page), a.page);
    });

    test('the result saved: it and the other device are at rest', () {
      a.draw(const Offset(120, 150), const Offset(64, 150));
      final newer = a.page;
      NotedPage read(NotedPage p) => readPage(writePage(p));
      final here = ReplacedVersions()..saved(base, newer);
      final codecs = a.c.modules.codecs;
      final file = read(here.merge(newer, newer, base, codecs, theirsTime: 5).page);
      asIn(file, newer);
      // The same older file again before that save changes nothing more.
      final once = here.merge(newer, newer, base, codecs, theirsTime: 5).page;
      expect(writePage(here.merge(base, once, base, codecs, theirsTime: 5).page), writePage(once));
      here.saved(base, file);
      expect(writePage(here.merge(file, file, file, codecs, theirsTime: 5).page), writePage(file));
      // Another device that had the newer file takes the result, and has nothing to save.
      final there = ReplacedVersions()..saved(base, newer);
      expect(writePage(there.merge(newer, newer, file, codecs, theirsTime: 6).page), writePage(file));
    });

    test('managed page: the layout places the box, and the grown drawing keeps its frame', () {
      final layout = BoxLayout(area: LayoutArea.side, order: 'm');
      base = _basePage(layout: layout, bounds: Bounds(LayoutArea.side.x, 0, LayoutArea.side.width, 200));
      a = _Device(base);
      a.draw(const Offset(850, 180), const Offset(850, 236));
      final out = putBack(base, a.page);
      expect(_box(out).layout, layout);
      asIn(out, a.page);
      expect(reflowManaged(out), same(out));
    });
  });

  group('managed page:', () {
    final layout = BoxLayout(area: LayoutArea.side, order: 'm');
    final column = Bounds(LayoutArea.side.x, 0, LayoutArea.side.width, 200);

    setUp(() {
      base = _basePage(layout: layout, bounds: column);
      expect(reflowManaged(base), same(base));
      a = _Device(base);
      b = _Device(base);
    });

    void inBox(NotedPage page) {
      _ink(page).forEach((id, r) {
        expect(_contains(_box(page).bounds.rect, r), isTrue, reason: 'stroke $id is clipped');
      });
    }

    test('growth up: the layout keeps x and y, the origin and height follow', () {
      a.draw(const Offset(850, 20), const Offset(850, -36));
      // The box stays in the layout, whose reflow put its top back.
      expect(_box(a.page).layout, layout);
      expect(a.rect, Rect.fromLTWH(column.x, 0, column.width, 240));
      b.draw(const Offset(850, 100), const Offset(900, 120));
      for (final (m, t) in [(a, b), (b, a)]) {
        final out = _merge(base, m.page, t.page);
        expect(_box(out).layout, layout);
        expect(_box(out).bounds.rect, Rect.fromLTWH(column.x, 0, column.width, 240));
        expect(_data(out).originY, 40);
        inBox(out);
        expect(reflowManaged(out), same(out));
      }
    });

    test('both grew, up and down', () {
      a.draw(const Offset(850, 20), const Offset(850, -36));
      b.draw(const Offset(850, 180), const Offset(850, 236));
      for (final (m, t) in [(a, b), (b, a)]) {
        final out = _merge(base, m.page, t.page);
        expect(_box(out).bounds.rect, Rect.fromLTWH(column.x, 0, column.width, 280));
        inBox(out);
      }
    });

    test('growth to the side takes the box out of the layout: it stays put', () {
      a.draw(const Offset(800, 50), const Offset(748, 50));
      expect(_box(a.page).rawLayout, isNull);
      b.draw(const Offset(850, 100), const Offset(900, 120));
      for (final (m, t) in [(a, b), (b, a)]) {
        final out = _merge(base, m.page, t.page);
        expect(_box(out).rawLayout, isNull);
        expect(_box(out).bounds.rect, a.rect);
        expect(_anchor(out), _anchor(base));
        inBox(out);
      }
    });

    test('a pin against growth: the pinned place holds', () {
      final pinned = _box(base).withLayoutChange(layout.withPinned(true).toRaw(), newRev: newId());
      final p = base.replaceNode(pinned);
      a.draw(const Offset(850, 20), const Offset(850, -36));
      for (final (m, t) in [(a.page, p), (p, a.page)]) {
        final out = _merge(base, m, t);
        expect(_box(out).layout!.pinned, isTrue);
        expect(_box(out).bounds.rect, Rect.fromLTWH(column.x, 0, column.width, 240));
        inBox(out);
      }
    });

    test('a drag out of the layout and a stroke against another area: the dropped place holds', () {
      b.setBounds(Rect.fromLTWH(300, 400, column.width, 200));
      b.draw(const Offset(350, 450), const Offset(280, 450));
      final area = placeManagedMove(base, _box(base), area: LayoutArea.main)!;
      final moved = reflowManaged(base.replaceNode(area));
      expect(_box(moved).bounds.x, 0);
      for (final (m, t) in [(b.page, moved), (moved, b.page)]) {
        final out = _merge(base, m, t);
        expect(_box(out).rawLayout, isNull);
        expect(_anchor(out), const Offset(300, 400));
        inBox(out);
      }
    });

    test('a drag along the top against growth up in another area: the dropped place holds on both axes (R-3)', () {
      b.setBounds(Rect.fromLTWH(300, 0, column.width, 200));
      expect(_box(b.page).rawLayout, isNull);
      a.draw(const Offset(850, 20), const Offset(850, -36));
      final moved = reflowManaged(a.page.replaceNode(placeManagedMove(a.page, _box(a.page), area: LayoutArea.main)!));
      expect((_box(moved).bounds.x, _box(moved).bounds.y, _data(moved).originY), (0, 0, 40));
      for (final (m, t) in [(b.page, moved), (moved, b.page)]) {
        final out = _merge(base, m, t);
        expect(_box(out).rawLayout, isNull);
        expect(_anchor(out), const Offset(300, 0));
        inBox(out);
      }
    });

    test('a drag out of the layout against growth up: it stays where it was dropped', () {
      a.draw(const Offset(850, 20), const Offset(850, -36));
      b.setBounds(Rect.fromLTWH(300, 400, column.width, 200));
      expect(_box(b.page).rawLayout, isNull);
      for (final (m, t) in [(a, b), (b, a)]) {
        final out = _merge(base, m.page, t.page);
        expect(_box(out).rawLayout, isNull);
        expect(_anchor(out), const Offset(300, 400));
        expect(_box(out).bounds.rect, Rect.fromLTWH(300, 360, column.width, 240));
        inBox(out);
      }
    });
  });

  // Any pair of edits, fixed seeds. What is checked against:
  // - the ink's place: the drawing's anchor is the side's that moved it (mine
  //   when both did), so all strokes keep their distances to each other;
  // - a stroke added since the base that its own side shows whole is inside
  //   the merged rectangle, and so is an old one that both sides show whole.
  // - the strokes themselves: every one drawn on either side, and every old one
  //   that neither side erased, also when the other side changed it (0041).
  // The second round starts from the merged page, as the devices do: a base that
  // was grown, moved and cropped before.
  test('random edits on both sides: ink keeps its place and new strokes show', () {
    const changed = 0xFF123456;
    var erasedAndChanged = 0;
    for (var seed = 1; seed <= 1000; seed++) {
      final r = math.Random(seed);
      double within(double lo, double hi) => (lo + r.nextDouble() * (hi - lo)).roundToDouble();
      var base = _basePage();
      for (var round = 1; round <= 2; round++) {
        _Device edited() {
          final d = _Device(base);
          for (var i = 1 + r.nextInt(4); i > 0; i--) {
            final box = d.rect;
            switch (r.nextInt(7)) {
              case 0:
                d.move(Offset(within(-80, 80), within(-80, 80)));
              case 1:
                d.setBounds(Rect.fromLTRB(
                  box.left + within(-30, 30),
                  box.top + within(-30, 30),
                  box.right + within(-60, 30),
                  box.bottom + within(-60, 30),
                ));
              case 2 when _data(d.page).strokes.length > 1:
                final s = _data(d.page).strokes[r.nextInt(_data(d.page).strokes.length)];
                d.c.editBox(
                  _boxId,
                  _data(d.page).copyWith(
                    strokes: _data(d.page).strokes.where((x) => x.id != s.id),
                    erased: {..._data(d.page).erased, s.id},
                  ),
                );
              case 3 when _data(d.page).strokes.isNotEmpty:
                final s = _data(d.page).strokes[r.nextInt(_data(d.page).strokes.length)];
                d.c.editBox(
                  _boxId,
                  _data(d.page).copyWith(
                    strokes: [
                      for (final x in _data(d.page).strokes)
                        x.id != s.id
                            ? x
                            : Stroke(id: x.id, points: x.points, tool: x.tool, color: changed, size: x.size, hasPressure: x.hasPressure, t0: x.t0),
                    ],
                  ),
                );
              default:
                d.draw(
                  Offset(within(box.left, box.right), within(box.top, box.bottom)),
                  Offset(within(box.left - 90, box.right + 90), within(box.top - 90, box.bottom + 90)),
                );
            }
          }
          return d;
        }

        final x = edited(), y = edited();
        final old = {for (final s in _data(base).strokes) s.id};
        for (final (mine, theirs) in [(x.page, y.page), (y.page, x.page)]) {
          final out = _merge(base, mine, theirs);
          final at = _anchor(out), m = _anchor(mine), t = _anchor(theirs), o = _anchor(base);
          bool inked(NotedPage p) {
            final ids = {for (final s in _data(p).strokes) s.id};
            return _data(p).originX != _data(base).originX || _data(p).originY != _data(base).originY || !setEquals(ids, old);
          }

          // Otherwise the box is a moved or resized one: last write wins.
          if (inked(mine) || inked(theirs)) {
            expect(at, Offset(m.dx == o.dx ? t.dx : m.dx, m.dy == o.dy ? t.dy : m.dy), reason: 'seed $seed.$round');
          }
          final ink = _ink(out);
          Map<String, int> colors(NotedPage p) => {for (final s in _data(p).strokes) s.id: s.color};
          final cm = colors(mine), ct = colors(theirs), was = colors(base);
          final gone = {for (final id in old) if (!cm.containsKey(id) || !ct.containsKey(id)) id};
          erasedAndChanged += gone.where((id) => {cm[id], ct[id]}.contains(changed) && was[id] != changed).length;
          expect(colors(out), {
            for (final id in {...cm.keys, ...ct.keys}.difference(gone))
              id: cm[id] == changed || ct[id] == changed ? changed : cm[id] ?? ct[id],
          }, reason: 'seed $seed.$round: the strokes');
          for (final side in [mine, theirs]) {
            _ink(side).forEach((id, rect) {
              if (gone.contains(id)) return;
              final want = rect.shift(at - _anchor(side));
              expect((ink[id]!.topLeft - want.topLeft).distance, lessThan(1e-6), reason: 'seed $seed.$round: $id moved');
              bool whole(NotedPage p) => _ink(p)[id] == null || _contains(_box(p).bounds.rect, _ink(p)[id]!);
              if (old.contains(id) ? !whole(mine) || !whole(theirs) : !_contains(_box(side).bounds.rect, rect)) return;
              expect(_contains(_box(out).bounds.rect, ink[id]!), isTrue, reason: 'seed $seed.$round: $id is clipped');
            });
          }
        }
        base = _merge(base, x.page, y.page);
      }
    }
    expect(erasedAndChanged, isPositive, reason: 'set-up: erased on one side, changed on the other');
  });
}
