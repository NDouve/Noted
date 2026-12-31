// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// BoxCodec.mergeFrame (Box API 0.32) in the three-way page merge: when it is
// asked, what it gets, and what the merge does with its answer. The drawing
// box's own answer is tested in its package.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

typedef _Call = ({
  String base,
  Bounds baseBounds,
  String mine,
  Bounds mineBounds,
  String theirs,
  Bounds theirsBounds,
  String merged,
  Bounds mergedBounds,
  bool positionFromLayout,
});

/// Text that merges as mine then theirs, and never answers [mergeFrame].
class _Plain extends BoxCodec<String> {
  const _Plain();

  @override
  String get typeId => 'test.frame';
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
  AiExposure aiExposure(String data) => AiText(data);
  @override
  MergeResult<String> merge(String base, String mine, String theirs) => Merged('$mine+$theirs');
}

/// Notes what it decodes.
class _Counted extends _Plain {
  final List<String> decoded = [];

  @override
  String decode(Object? json, int storedVersion) {
    final data = super.decode(json, storedVersion);
    decoded.add(data);
    return data;
  }
}

/// Answers with [answer] and notes every call.
class _Framed extends _Counted {
  _Framed(this.answer);

  final ({String data, Bounds bounds})? Function(_Call call) answer;
  final List<_Call> calls = [];

  @override
  bool get fitsFrame => true;

  @override
  ({String data, Bounds bounds})? mergeFrame({
    required String base,
    required Bounds baseBounds,
    required String mine,
    required Bounds mineBounds,
    required String theirs,
    required Bounds theirsBounds,
    required String merged,
    required Bounds mergedBounds,
    required bool positionFromLayout,
  }) {
    calls.add((
      base: base,
      baseBounds: baseBounds,
      mine: mine,
      mineBounds: mineBounds,
      theirs: theirs,
      theirsBounds: theirsBounds,
      merged: merged,
      mergedBounds: mergedBounds,
      positionFromLayout: positionFromLayout,
    ));
    return answer(calls.last);
  }
}

const _b0 = Bounds(0, 0, 100, 50);
const _b1 = Bounds(10, 20, 100, 50);
const _b2 = Bounds(-40, 0, 140, 50);
const _fit = Bounds(-7, -8, 200, 90);

BoxRecord _box(
  String text,
  String rev, {
  String? baseRev,
  Bounds bounds = _b0,
  int v = 1,
  Object? data,
  BoxLayout? layout,
  String? device,
}) => BoxRecord.create(
  id: 'n',
  typeId: 'test.frame',
  dataVersion: v,
  bounds: bounds,
  data: RawJson.encode(data ?? text),
  snapshotText: text,
  rev: rev,
  device: device,
).withLayoutRestored(layout?.toRaw(), rev: rev, baseRev: baseRev);

NotedPage _page(BoxRecord? box, {bool managed = false}) {
  final page = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0).withManaged(managed));
  return box == null ? page : page.insertNode(box);
}

PageMerge _merge(NotedPage base, NotedPage mine, NotedPage theirs, _Plain codec) =>
    mergePage(base, mine, theirs, CodecRegistry()..register(codec), theirsTime: 7);

BoxRecord _of(PageMerge r) => _box2(r.page);

BoxRecord _box2(NotedPage page) => page.node('n')! as BoxRecord;

void main() {
  final base = _page(_box('b', 'r0'));
  final mine = _page(_box('m', 'r1', baseRev: 'r0', bounds: _b1));
  final theirs = _page(_box('t', 'r2', baseRev: 'r0', bounds: _b2));

  group('each content is decoded once, and only for a codec that needs it (2026-12-30 discovery-7 R-7)', () {
    final moved = _page(_box('b', 'r0', bounds: _b2));

    test('a type that fits no frames', () {
      final merge = _Counted();
      expect(_of(_merge(base, mine, theirs, merge)).data!.decode(), 'm+t');
      expect(merge.decoded, ['b', 'm', 't']);
      final move = _Counted();
      expect(_of(_merge(base, mine, moved, move)).data!.decode(), 'm');
      expect(move.decoded, isEmpty);
    });

    test('a type that fits them', () {
      final merge = _Framed((_) => null);
      _merge(base, mine, theirs, merge);
      expect(merge.calls, hasLength(1));
      expect(merge.decoded, ['b', 'm', 't', 'm+t']);
      for (final (m, t) in [(mine, moved), (moved, mine)]) {
        final move = _Framed((_) => null);
        _merge(base, m, t, move);
        expect(move.calls, hasLength(1));
        expect(move.decoded, unorderedEquals(['b', 'm']));
      }
    });
  });

  test('it gets every version with the chosen data and bounds', () {
    final codec = _Framed((_) => null);
    _merge(base, mine, theirs, codec);
    expect(codec.calls, [
      (
        base: 'b',
        baseBounds: _b0,
        mine: 'm',
        mineBounds: _b1,
        theirs: 't',
        theirsBounds: _b2,
        merged: 'm+t',
        mergedBounds: _b1,
        positionFromLayout: false,
      ),
    ]);
  });

  test('its data is committed under a new revision and its bounds are set', () {
    final r = _merge(base, mine, theirs, _Framed((_) => (data: 'fit', bounds: _fit)));
    final box = _of(r);
    expect(r.conflictedIds, isEmpty);
    expect(box.data!.decode(), 'fit');
    expect(box.snapshotText, 'fit');
    expect(box.bounds, _fit);
    expect(box.rev, isNot(anyOf('r0', 'r1', 'r2')));
    expect(box.baseRev, 'r1', reason: 'the revision it is based on is a saved one');
  });

  test('bounds alone change no revision', () {
    // Only mine changed the content; theirs moved.
    final moved = _page(_box('b', 'r0', bounds: _b2));
    final stay = _page(_box('m', 'r1', baseRev: 'r0', device: 'pc'));
    final box = _of(_merge(base, stay, moved, _Framed((c) => (data: c.merged, bounds: _fit))));
    expect(box.bounds, _fit);
    expect(box.rev, 'r1');
    final fitted = _of(_merge(base, stay, moved, _Framed((_) => (data: 'fit', bounds: _fit))));
    expect(fitted.rev, isNot('r1'));
    expect(fitted.baseRev, 'r1');
    expect(fitted.device, 'pc', reason: 'the one who wrote the content');
  });

  test('null, an exception and bounds that are no numbers keep what the core chose', () {
    for (final codec in [
      const _Plain(),
      _Framed((_) => null),
      _Framed((_) => throw StateError('broken')),
      _Framed((_) => (data: 'fit', bounds: const Bounds(double.nan, 0, 10, 10))),
      _Framed((_) => (data: 'fit', bounds: const Bounds(0, 0, double.infinity, 10))),
    ]) {
      final box = _of(_merge(base, mine, theirs, codec));
      expect(box.data!.decode(), 'm+t');
      expect(box.bounds, _b1);
      expect(box.baseRev, 'r1');
    }
  });

  group('not asked, and the box is as without it:', () {
    void same(NotedPage base, NotedPage mine, NotedPage theirs) {
      final codec = _Framed((_) => (data: 'fit', bounds: _fit));
      final r = _merge(base, mine, theirs, codec);
      expect(codec.calls, isEmpty);
      expect(_of(r).toRaw(), _of(_merge(base, mine, theirs, _Framed((_) => null))).toRaw());
    }

    test('one side is the base', () {
      same(base, base, theirs);
      same(base, mine, base);
    });

    test('no base', () => same(_page(null), mine, theirs));

    test('no content changed', () {
      same(base, _page(_box('b', 'r0', bounds: _b1)), _page(_box('b', 'r0', bounds: _b2)));
    });

    test('a sealed side', () {
      final sealed = (mine.node('n')! as BoxRecord).withSeal(BoxSeal(rev: 'r1', at: 1, by: 'user'));
      same(base, _page(sealed), theirs);
      same(base, theirs, _page(sealed));
    });

    test('a version this device does not decode', () {
      final newer = _box('t', 'r2', baseRev: 'r0', bounds: _b2, v: 2);
      final broken = _box('t', 'r2', baseRev: 'r0', bounds: _b2, data: 5);
      for (final other in [newer, broken]) {
        same(base, mine, _page(other));
        same(base, _page(other), mine);
      }
      same(_page(_box('b', 'r0', v: 2)), mine, theirs);
    });

    test('a module that is off', () {
      final codec = _Framed((_) => (data: 'fit', bounds: _fit));
      final off = CodecRegistry()..register(codec, enabled: false);
      final r = _of(mergePage(base, mine, theirs, off, theirsTime: 7));
      expect(codec.calls, isEmpty);
      expect(r.data, (mine.node('n')! as BoxRecord).data);
      expect(r.bounds, _b1);
    });
  });

  test('a box that conflicts keeps its record', () {
    // Theirs was edited outside Noted (0203): the codec doesn't merge it.
    final outside = _page(_box('t', 'r0', bounds: _b2));
    final codec = _Framed((c) => (data: '${c.merged}!', bounds: _fit));
    final r = _merge(base, mine, outside, codec);
    expect(codec.calls, isEmpty);
    expect(r.conflictedIds, {'n'});
    expect(_of(r).withoutConflicts().toRaw(), mine.node('n')!.toRaw());
    expect(_of(r).conflicts.single.node, outside.node('n')!.toRaw());
  });

  test('a box that conflicts still takes a move made on the other side, unless its data may depend on it (0051)', () {
    final outside = _page(_box('t', 'r0', bounds: _b2));
    final edited = _page(_box('m', 'r1', baseRev: 'r0'));
    final own = edited.node('n')! as BoxRecord;
    NotedPage mergeWith(CodecRegistry codecs) => mergePage(base, edited, outside, codecs, theirsTime: 7).page;
    BoxRecord result(NotedPage page) => page.node('n')! as BoxRecord;

    final plain = result(mergeWith(CodecRegistry()..register(const _Plain())));
    expect(plain.bounds, _b2);
    expect((plain.data!.text, plain.snapshotText, plain.rev), (own.data!.text, own.snapshotText, own.rev));
    expect(plain.conflicts.single.node, outside.node('n')!.toRaw());

    // The frame belongs to the data, or nothing here can tell.
    for (final codecs in [CodecRegistry()..register(_Framed((_) => null)), CodecRegistry()]) {
      final kept = result(mergeWith(codecs));
      expect(kept.withoutConflicts().toRaw(), own.toRaw());
      expect(kept.conflicts.single.node, outside.node('n')!.toRaw());
    }
  });

  test('a side with no revision and a text of its own is not merged (2026-12-30 discovery-7 R-2)', () {
    BoxRecord bare(String snapshot) {
      final box = theirs.node('n')! as BoxRecord;
      return box
          .withContent(data: box.data!, dataVersion: 1, snapshotText: snapshot, newRev: 'x')
          .withLayoutRestored(null, rev: null, baseRev: null);
    }

    for (final own in [false, true]) {
      final other = _page(bare(own ? 'own text' : 't'));
      for (final (m, t) in [(mine, other), (other, mine)]) {
        final r = _merge(base, m, t, const _Plain());
        expect(r.conflictedIds, own ? {'n'} : isEmpty);
        if (!own) continue;
        expect(_of(r).withoutConflicts().toRaw(), m.node('n')!.toRaw());
        expect(_of(r).conflicts.single.node, t.node('n')!.toRaw());
      }
    }
  });

  group('a text its codec does not give is never replaced (2026-12-30 verification R-9)', () {
    BoxRecord outside(String text, String? rev, {Bounds bounds = _b0}) => _box(
      text,
      'x',
      bounds: bounds,
    ).withContent(data: RawJson.encode(text), dataVersion: 1, snapshotText: 'own text', newRev: 'x').withLayoutRestored(
      null,
      rev: rev,
      baseRev: null,
    );
    final layout = BoxLayout(area: LayoutArea.side, order: 'm');

    test('fitting a frame: the content keeps its record, the other side is recorded', () {
      final moved = _page(_box('b', 'r0', bounds: _b2));
      final placed = _page(_box('b', 'r3', baseRev: 'r0', bounds: _b2, layout: layout));
      for (final rev in ['r0', 'r9', null]) {
        final edit = _page(outside('o', rev));
        for (final other in [moved, placed]) {
          for (final (m, t) in [(edit, other), (other, edit)]) {
            final r = _merge(base, m, t, _Framed((_) => (data: 'fit', bounds: _fit)));
            expect(r.conflictedIds, {'n'});
            expect(_of(r).withoutConflicts().toRaw(), edit.node('n')!.toRaw());
            expect(_of(r).conflicts.single.node, other.node('n')!.toRaw());
          }
        }
      }
    });

    test('fitting a frame that needs no other data keeps the text and takes the frame', () {
      final moved = _page(_box('b', 'r0', bounds: _b2));
      final edit = _page(outside('o', 'r0'));
      for (final (m, t) in [(edit, moved), (moved, edit)]) {
        final r = _merge(base, m, t, _Framed((c) => (data: c.merged, bounds: _fit)));
        expect(r.conflictedIds, isEmpty);
        expect((_of(r).snapshotText, _of(r).rev, _of(r).bounds), ('own text', 'r0', _fit));
      }
    });

    test('merging the content: a conflict, also under a revision of its own', () {
      final other = _page(outside('t', 'r9'));
      for (final (m, t) in [(mine, other), (other, mine)]) {
        final r = _merge(base, m, t, const _Plain());
        expect(r.conflictedIds, {'n'});
        expect((_of(r).data, _of(r).snapshotText), (_box2(m).data, _box2(m).snapshotText));
        expect(_of(r).conflicts.single.node, t.node('n')!.toRaw());
      }
    });

    test('the same edit on both sides: kept once, with its text', () {
      final r = _merge(base, _page(outside('t', 'r9')), _page(outside('t', 'r9', bounds: _b2)), const _Plain());
      expect(r.conflictedIds, isEmpty);
      expect((_of(r).data!.decode(), _of(r).snapshotText, _of(r).bounds), ('t', 'own text', _b2));
    });
  });

  group('managed layout:', () {
    final layout = BoxLayout(area: LayoutArea.side, order: 'm');
    final column = Bounds(layout.x, 80, layout.width, 50);
    NotedPage side(String text, String rev, {BoxLayout? at, bool managed = true}) =>
        _page(_box(text, rev, bounds: column, layout: at ?? layout), managed: managed);
    final b = side('b', 'r0');
    final taller = Bounds(layout.x + 30, 40, layout.width, 90);

    test('the host keeps the position while the box fits its columns', () {
      final box = _of(_merge(b, side('m', 'r1'), side('t', 'r2'), _Framed((_) => (data: 'fit', bounds: taller))));
      expect(box.bounds, Bounds(layout.x, 80, layout.width, 90));
      expect(box.layout, layout);
      expect(box.data!.decode(), 'fit');
    });

    test('a pinned box, one too wide for its columns and a freeform page take the answer', () {
      final pin = layout.withPinned(true);
      BoxRecord run(NotedPage b, NotedPage m, NotedPage t, Bounds bounds) =>
          _of(_merge(b, m, t, _Framed((_) => (data: 'fit', bounds: bounds))));
      expect(run(side('b', 'r0', at: pin), side('m', 'r1', at: pin), side('t', 'r2', at: pin), taller).bounds, taller);
      final wide = Bounds(layout.x - 40, 40, layout.width + 40, 90);
      expect(run(b, side('m', 'r1'), side('t', 'r2'), wide).bounds, wide);
      expect(
        run(side('b', 'r0', managed: false), side('m', 'r1', managed: false), side('t', 'r2', managed: false), taller)
            .bounds,
        taller,
      );
    });

    test('it is told when the sides have different layouts', () {
      final codec = _Framed((_) => null);
      _merge(b, side('m', 'r1', at: layout.withPinned(true)), side('t', 'r2'), codec);
      _merge(b, side('m', 'r1'), side('t', 'r2'), codec);
      expect(codec.calls.map((c) => c.positionFromLayout), [true, false]);
    });
  });
}
