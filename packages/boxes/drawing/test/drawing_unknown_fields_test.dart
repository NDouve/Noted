// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What a drawing holds that this version doesn't know (another key, or a known
// one with a value of another type) is written back unchanged by every edit,
// and never dropped silently by a merge.

import 'dart:convert';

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

typedef _Json = Map<String, Object?>;

/// A horizontal line across the box at [y], with [extra] over its fields.
_Json _stroke(String id, num y, [_Json extra = const {}]) => {
  'id': id,
  'tool': 'pen',
  'color': '#ff000000',
  'size': 4,
  'pressure': false,
  't0': 1,
  'pts': [10, y, 0.5, 0, 190, y, 0.5, 10],
  ...extra,
};

_Json _drawing(List<_Json> strokes, [_Json extra = const {}]) => {
  'origin': [0, 0],
  'strokes': strokes,
  ...extra,
};

const _odd = {'pressure': 'soft', 't0': 1.5, 'tilt': [1, {'a': null}]};

NotedPage _pageOf(_Json data) => NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
  BoxRecord.create(
    id: _boxId,
    typeId: DrawingCodec.id,
    dataVersion: 1,
    bounds: const Bounds(100, 100, 200, 200),
    data: RawJson.encode(data),
    snapshotText: '',
    rev: newId(),
  ),
);

_Json _json(NotedPage page) => (page.node(_boxId)! as BoxRecord).data!.decode()! as _Json;
_Json _strokeOf(_Json data, String id) =>
    (data['strokes']! as List).cast<_Json>().singleWhere((s) => s['id'] == id);

class _Device {
  _Device(NotedPage page) : c = CanvasController(page, ModuleRegistry()..register(_module));

  static final _module = DrawingModule();
  final CanvasController c;

  _Json get data => _json(c.page);

  void _run(CanvasTool tool, List<Offset> points) {
    ToolPointer at(Offset p) => ToolPointer(position: p, kind: PointerDeviceKind.mouse, time: Duration.zero);
    c.beginToolMark();
    final s = tool.start(_Ctx(c), at(points.first))!;
    c.beginToolSession();
    points.skip(1).map(at).forEach(s.update);
    s.end();
    c.endToolSession();
  }

  void draw(Offset a, Offset b) => _run(_module.pen, [a, b]);
  void erase(Offset a, [Offset? b]) => _run(_module.eraser, [a, ?b]);
}

void main() {
  _Json roundTrip(_Json data) =>
      jsonDecode(jsonEncode(_codec.encode(_codec.decode(jsonDecode(jsonEncode(data)), 1)))) as _Json;

  test('unknown keys and values of another type are written back', () {
    final data = _drawing(
      [
        _stroke('a', 30, _odd),
        _stroke('b', 60, {'tool': null, 'pressure': null, 't0': null}),
        _stroke('c', 90, {'t0': 1e30}),
      ],
      {'erased': {'x': 1}, 'layer': 'top', 'none': null},
    );
    final out = roundTrip(data);
    expect({...out, 'strokes': null}, {...data, 'strokes': null});
    for (final id in ['a', 'b', 'c']) {
      expect(_strokeOf(out, id), _strokeOf(data, id));
    }
    // Read as leniently as before.
    final d = _codec.decode(data, 1);
    expect(d.erased, isEmpty);
    final a = d.strokes.singleWhere((s) => s.id == 'a');
    expect((a.hasPressure, a.t0, a.tool), (false, 1, 'pen'));
    expect(roundTrip(_drawing([], {'erased': null})), containsPair('erased', null));
  });

  // `1e999` reads as infinity, which can't be written again (2026-12-30
  // discovery-7 R-5).
  group('a drawing holding a number too large to write is read-only and kept as it is:', () {
    final registry = CodecRegistry()..register(_codec);
    for (final (place, data) in [
      ('an unknown field', _drawing([_stroke('a', 30)], {'later': '@'})),
      ('a nested one', _drawing([_stroke('a', 30)], {'later': {'a': [1, '@']}})),
      ('the erased list\'s place', _drawing([_stroke('a', 30)], {'erased': {'x': '@'}})),
      ('the origin', _drawing([_stroke('a', 30)], {'origin': [0, '@']})),
      ('an unknown field of a stroke', _drawing([_stroke('a', 30, {'tilt': '@'})])),
      ('the pressure of a stroke', _drawing([_stroke('a', 30, {'pressure': '@'})])),
      ('the size of a stroke', _drawing([_stroke('a', 30, {'size': '@'})])),
      ('the start of a stroke', _drawing([_stroke('a', 30, {'t0': '@'})])),
      ('a point', _drawing([_stroke('a', 30, {'pts': [10, 30, 0.5, 0, '@', 30, 0.5, 10]})])),
    ]) {
      test(place, () {
        final raw = RawJson.parse(jsonEncode(data).replaceAll('"@"', '1e999'));
        final base = _pageOf(_drawing([_stroke('a', 30)]));
        final box = BoxRecord.create(
          id: _boxId,
          typeId: DrawingCodec.id,
          dataVersion: 1,
          bounds: const Bounds(100, 100, 200, 200),
          data: raw,
          snapshotText: '',
          rev: newId(),
        );
        expect(
          registry.resolve(box),
          isA<UnsupportedBox>().having((u) => u.reason, 'reason', UnsupportedReason.unreadable),
        );
        final d = _Device(base)..draw(const Offset(120, 270), const Offset(160, 270));
        final r = mergePage(base, d.c.page, base.replaceNode(box), registry, theirsTime: 5);
        final now = r.page.node(_boxId)! as BoxRecord;
        expect(now.data!.text, (d.c.page.node(_boxId)! as BoxRecord).data!.text);
        expect(now.conflicts.single.node!.text, box.toRaw().text);
      });
    }
  });

  test('data without unknown parts is written byte for byte as before', () {
    String text(String stored) => jsonEncode(_codec.encode(_codec.decode(jsonDecode(stored), 1)));
    expect(
      text(
        '{"erased":["z","y"],"strokes":[{"pts":[1.26,2,0.505,0.4],"id":"s","color":"#FF0000AB","size":4.0,'
        '"t0":7.0}],"origin":[0.5,-3.0]}',
      ),
      '{"origin":[0.5,-3],"strokes":[{"id":"s","tool":"pen","color":"#ff0000ab","size":4,"pressure":false,'
      '"t0":7,"pts":[1.3,2,0.51,0]}],"erased":["y","z"]}',
    );
    expect(text('{"origin":[0,0],"strokes":[],"erased":[]}'), '{"origin":[0,0],"strokes":[]}');
  });

  group('edits:', () {
    final stored = _drawing([_stroke('a', 30, _odd), _stroke('b', 120)], {
      'erased': {'x': 1},
      'layer': 'top',
    });
    late _Device d;
    setUp(() => d = _Device(_pageOf(stored)));

    test('draw, undo and redo', () {
      d.draw(const Offset(120, 270), const Offset(60, 270));
      final drawn = d.data;
      expect(drawn['strokes'], hasLength(3));
      expect(drawn['erased'], {'x': 1});
      expect(drawn['layer'], 'top');
      expect(_strokeOf(drawn, 'a'), _strokeOf(stored, 'a'));
      d.c.undo();
      expect(d.data['strokes'], stored['strokes']);
      expect(d.data['erased'], isA<List<Object?>>(), reason: 'undoing a stroke records its id');
      expect(d.data['layer'], 'top');
      d.c.redo();
      expect(d.data, drawn);
    });

    test('erase, undo and redo', () {
      d.erase(const Offset(250, 130));
      expect(d.data, {
        'origin': [0, 0],
        'strokes': [_stroke('b', 120)],
        'erased': ['a'],
        'layer': 'top',
      });
      d.c.undo();
      expect(d.data, stored);
      d.c.redo();
      expect(d.data['erased'], ['a']);
      expect(d.data['layer'], 'top');
      d.c.undo();
      expect(d.data, stored);
    });

    test('one drag that erases twice', () {
      d = _Device(_pageOf({...stored, 'strokes': [...stored['strokes']! as List, _stroke('c', 180)]}));
      final before = d.data;
      d.erase(const Offset(250, 130), const Offset(250, 220));
      expect(d.data['erased'], ['a', 'b']);
      d.c.undo();
      expect(d.data, before);
    });

    test('a box erased empty stays while it holds an unknown key', () {
      d.erase(const Offset(250, 130), const Offset(250, 220));
      expect(d.data['strokes'], isEmpty);
      expect(d.data['layer'], 'top');
      d.c.undo();
      expect(d.data, stored);
    });
  });

  group('merge:', () {
    // Both ways round; null: conflicted.
    void merges(_Json base, _Json a, _Json b, _Json? want) {
      for (final (m, t) in [(a, b), (b, a)]) {
        final r = _codec.merge(_codec.decode(base, 1), _codec.decode(m, 1), _codec.decode(t, 1));
        if (want == null) {
          expect(r, isA<Conflicted<DrawingData>>());
        } else {
          expect(r, isA<Merged<DrawingData>>());
          expect(_codec.encode((r as Merged<DrawingData>).data), want);
        }
      }
    }

    final s = _stroke('s', 30);
    final m = _stroke('m', 60), t = _stroke('t', 90);

    test('an unknown key is the side\'s that changed, added or removed it', () {
      merges(
        _drawing([s], {'k': 1, 'gone': 1, 'same': 1}),
        _drawing([s, m], {'k': {'v': 2}, 'gone': 1, 'same': 2}),
        _drawing([s, t], {'k': 1, 'new': null, 'same': 2}),
        _drawing([m, s, t], {'k': {'v': 2}, 'new': null, 'same': 2}),
      );
    });

    test('an unknown key both changed differently is a conflict', () {
      merges(_drawing([s], {'k': 1}), _drawing([s], {'k': 2}), _drawing([s], {'k': 3}), null);
      merges(_drawing([s], {'k': 1}), _drawing([s], {'k': 2}), _drawing([s]), null);
      merges(_drawing([s]), _drawing([s], {'k': null}), _drawing([s], {'k': 3}), null);
    });

    test('a stroke is the side\'s that changed it', () {
      final tilted = _stroke('s', 30, {'tilt': [1]});
      merges(_drawing([s]), _drawing([tilted]), _drawing([s, t]), _drawing([tilted, t]));
      final plain = _stroke('s', 30, {'size': 8});
      merges(_drawing([s]), _drawing([plain]), _drawing([s, t]), _drawing([plain, t]));
      merges(_drawing([s]), _drawing([tilted, m]), _drawing([tilted, t]), _drawing([m, tilted, t]));
      // An erase holds whatever the other side did to the stroke (0041).
      merges(_drawing([s]), _drawing([tilted]), _drawing([], {'erased': ['s']}), _drawing([], {'erased': ['s']}));
    });

    test('a stroke both changed differently is a conflict', () {
      merges(_drawing([s]), _drawing([_stroke('s', 30, {'k': 1})]), _drawing([_stroke('s', 30, {'k': 2})]), null);
      merges(_drawing([s]), _drawing([_stroke('s', 31)]), _drawing([_stroke('s', 32)]), null);
      merges(_drawing([]), _drawing([s]), _drawing([_stroke('s', 30, {'k': 2})]), null);
    });

    test('a stored erased that is no list', () {
      const odd = {'erased': {'x': 1}};
      merges(_drawing([s], odd), _drawing([s, m], odd), _drawing([s, t], odd), _drawing([m, s, t], odd));
      final erased = _drawing([m], {'erased': ['s']});
      merges(_drawing([s], odd), erased, _drawing([s, t], odd), _drawing([m, t], {'erased': ['s']}));
      // Both replaced it by erasing: the union, as ever.
      merges(
        _drawing([s, m, t], odd),
        _drawing([m, t], {'erased': ['s']}),
        _drawing([s, m], {'erased': ['t']}),
        _drawing([m], {'erased': ['s', 't']}),
      );
      merges(_drawing([s], odd), erased, _drawing([s], {'erased': 5}), null);
      merges(_drawing([s]), _drawing([s], odd), _drawing([s], {'erased': 5}), null);
    });

    test('a page merge that moves the origin keeps them, and a conflict keeps both versions', () {
      final base = _pageOf(_drawing([_stroke('s', 30, _odd)], {'layer': 'top', 'erased': 5}));
      final a = _Device(base)..draw(const Offset(120, 150), const Offset(64, 150));
      final b = _Device(base)..draw(const Offset(150, 200), const Offset(200, 220));
      PageMerge merge(NotedPage m, NotedPage t) =>
          mergePage(base, m, t, CodecRegistry()..register(_codec), theirsTime: 5);
      for (final (m, t) in [(a, b), (b, a)]) {
        final r = merge(m.c.page, t.c.page);
        final out = _json(r.page);
        expect(r.conflictedIds, isEmpty);
        expect(out['origin'], [40, 0]);
        expect(out['strokes'], hasLength(3));
        expect(_strokeOf(out, 's'), _strokeOf(_json(base), 's'));
        expect((out['layer'], out['erased']), ('top', 5));
      }
      NotedPage layer(String to) {
        final box = base.node(_boxId)! as BoxRecord;
        return base.replaceNode(commitBox(box, _codec, _codec.decode({..._json(base), 'layer': to}, 1)));
      }

      final r = merge(layer('mine'), layer('theirs'));
      expect(r.conflictedIds, {_boxId});
      expect(_json(r.page)['layer'], 'mine');
      expect((r.page.node(_boxId)! as BoxRecord).conflicts.single.node!.text, contains('"theirs"'));
    });
  });
}
