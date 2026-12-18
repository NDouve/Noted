// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Box API 0.23 `templateSize` and the host's `fitTemplateBoxes`.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec(this.id);
  final String id;
  @override
  String get typeId => id;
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
}

class _Module extends BoxModule<String> {
  _Module(this.id, this.size);
  final String id;
  final Size? size;

  @override
  BoxCodec<String> get codec => _Codec(id);
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => const SizedBox();
  @override
  Size? templateSize(String data, Size current) => size;
}

class _ThrowingModule extends _Module {
  _ThrowingModule(String id) : super(id, null);
  @override
  Size? templateSize(String data, Size current) => throw StateError('no');
}

BoxRecord _box(String id, String type, {Bounds at = const Bounds(10, 20, 300, 100), Object data = 'x'}) =>
    BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: 1,
      bounds: at,
      data: RawJson.encode(data),
      snapshotText: 'x',
      rev: 'r1',
    );

BoxRecord _laid(BoxRecord b) => b.withRawLayout(
  BoxLayout(area: LayoutArea.main, order: 'a0000').toRaw(),
);

NotedPage _page(List<BoxRecord> boxes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
  for (final b in boxes) {
    p = p.insertNode(b);
  }
  return p;
}

NotedPage _managed(NotedPage p) => p.withMeta(p.meta.withManaged(true));

Bounds _at(NotedPage p, String id) => (p.node(id)! as BoxRecord).bounds;

void main() {
  late ModuleRegistry registry;

  setUp(() {
    registry = ModuleRegistry()
      ..register(_Module('t.fit', const Size(500, 250)))
      ..register(_Module('t.huge', const Size(9000, 9000)))
      ..register(_Module('t.null', null))
      ..register(_ThrowingModule('t.throws'))
      ..register(_Module('t.off', const Size(500, 250)));
    registry.setEnabled('t.off', false);
  });

  test('a module that answers a size gets it, its position kept', () {
    final out = fitTemplateBoxes(_page([_box('a', 't.fit')]), registry);
    expect(_at(out, 'a'), const Bounds(10, 20, 500, 250));
  });

  test('null, unregistered, switched off, throwing and undecodable boxes keep their frames', () {
    final keep = const Bounds(10, 20, 300, 100);
    final out = fitTemplateBoxes(
      _page([
        _box('null', 't.null'),
        _box('none', 't.unregistered'),
        _box('off', 't.off'),
        _box('throws', 't.throws'),
        _box('bad', 't.fit', data: 7),
      ]),
      registry,
    );
    for (final id in ['null', 'none', 'off', 'throws', 'bad']) {
      expect(_at(out, id), keep, reason: id);
    }
  });

  test('the size is bounded to 1600 x 1000', () {
    final b = _at(fitTemplateBoxes(_page([_box('c', 't.huge')]), registry), 'c');
    expect((b.width, b.height), (1600.0, 1000.0));
  });

  test('only geometry changes: data and revision stay', () {
    final before = _box('a', 't.fit');
    final a = fitTemplateBoxes(_page([before]), registry).node('a')! as BoxRecord;
    expect(a.rev, before.rev);
    expect(a.data!.text, before.data!.text);
  });

  test('a box with a layout takes only the height; x, width and layout stay', () {
    final laid = _laid(_box('a', 't.fit', at: const Bounds(0, 0, 760, 100)));
    final out = fitTemplateBoxes(_managed(_page([laid])), registry);
    final a = out.node('a')! as BoxRecord;
    expect(a.bounds, const Bounds(0, 0, 760, 250));
    expect(a.layout, isNotNull);
    expect(layoutMismatch(a, a.layout!), isFalse);
  });

  test('a disallowed type is neither fitted nor moved; the others still are', () {
    final page = _page([
      _box('off', 't.fit', at: const Bounds(0, 0, 300, 100)),
      _box('ok', 't.fit', at: const Bounds(600, 0, 300, 100)),
      _box('below', 't.fit', at: const Bounds(0, 120, 100, 50)),
    ]);
    final out = fitTemplateBoxes(page, registry, disallowed: {'t.fit'});
    expect(identical(out, page), isTrue, reason: 'every box is of the disallowed type');
    // Another type is pushed by a fit box, but not when it is the disallowed one.
    final mixed = _page([
      _box('grow', 't.fit', at: const Bounds(0, 0, 300, 100)),
      _box('stay', 't.null', at: const Bounds(0, 120, 100, 50)),
      _box('held', 't.huge', at: const Bounds(0, 130, 100, 50)),
    ]);
    final o = fitTemplateBoxes(mixed, registry, disallowed: {'t.huge'});
    expect(_at(o, 'grow'), const Bounds(0, 0, 500, 250));
    expect(_at(o, 'stay'), const Bounds(0, 270, 100, 50));
    expect(_at(o, 'held'), const Bounds(0, 130, 100, 50), reason: 'neither fitted nor pushed');
  });

  group('boxes the grown frame would cover', () {
    // The fit box is (100, 100, 300 x 100) and grows to 500 x 250 (+200, +150).
    final fit = _box('fit', 't.fit', at: const Bounds(100, 100, 300, 100));

    test('a box below and overlapping moves down; one right and overlapping moves right', () {
      final out = fitTemplateBoxes(
        _page([
          fit,
          _box('below', 't.null', at: const Bounds(150, 220, 100, 50)),
          _box('right', 't.null', at: const Bounds(420, 120, 100, 50)),
          _box('away', 't.null', at: const Bounds(900, 900, 100, 50)),
          _box('above', 't.null', at: const Bounds(150, 0, 100, 50)),
        ]),
        registry,
      );
      expect(_at(out, 'fit'), const Bounds(100, 100, 500, 250));
      expect(_at(out, 'below'), const Bounds(150, 370, 100, 50));
      expect(_at(out, 'right'), const Bounds(620, 120, 100, 50));
      expect(_at(out, 'away'), const Bounds(900, 900, 100, 50));
      expect(_at(out, 'above'), const Bounds(150, 0, 100, 50));
    });

    test('a diagonal box the new frame covers moves too', () {
      final out = fitTemplateBoxes(
        _page([fit, _box('diag', 't.null', at: const Bounds(450, 210, 100, 50))]),
        registry,
      );
      expect(_at(out, 'diag'), const Bounds(450, 360, 100, 50));
    });

    test('what a moved box now covers is pushed in turn', () {
      final out = fitTemplateBoxes(
        _page([
          fit,
          _box('b', 't.null', at: const Bounds(150, 220, 400, 50)),
          _box('c', 't.null', at: const Bounds(500, 400, 100, 50)),
        ]),
        registry,
      );
      expect(_at(out, 'b'), const Bounds(150, 370, 400, 50));
      expect(_at(out, 'c'), const Bounds(500, 550, 100, 50));
    });

    test('a foreign node below the grown frame keeps its exact bytes and position', () {
      const source = '{ "id":"t",  "type":"text", "x":150.0,"y":220,"width":100,"height":50,"text":"hi" }';
      final text = ForeignNode.read(RawJson.trusted(source), fallbackId: 't');
      final out = fitTemplateBoxes(_page([fit]).insertNode(text), registry);
      expect(_at(out, 'fit'), const Bounds(100, 100, 500, 250));
      final t = out.node('t')! as ForeignNode;
      expect(t.raw.text, source);
      expect(t.bounds, const Bounds(150, 220, 100, 50));
    });

    test('a box with a layout on a managed page is not moved', () {
      final laid = _laid(_box('laid', 't.null', at: const Bounds(150, 220, 100, 50)));
      final out = fitTemplateBoxes(_managed(_page([fit, laid])), registry);
      expect(_at(out, 'laid'), const Bounds(150, 220, 100, 50));
    });

    test('a free page whose boxes keep a layout from a managed past is fitted like any other', () {
      // Switching a page to free leaves the boxes' layout records; reflow does
      // nothing there, so the boxes must move here.
      final upper = _laid(_box('upper', 't.fit', at: const Bounds(0, 0, 760, 100)));
      final lower = _laid(_box('lower', 't.null', at: const Bounds(0, 124, 760, 100)));
      final managed = _managed(_page([upper, lower]));
      final free = managed.withMeta(managed.meta.withManaged(false));
      expect(free.meta.isManaged, isFalse);
      expect((free.node('lower')! as BoxRecord).layout, isNotNull);
      final out = fitTemplateBoxes(free, registry);
      expect(_at(out, 'upper'), const Bounds(0, 0, 500, 250));
      expect(_at(out, 'lower').y, greaterThanOrEqualTo(250), reason: 'not covered by the grown box');
    });

    test('a shrinking frame pulls nothing up or left', () {
      final big = _box('big', 't.fit', at: const Bounds(100, 100, 900, 600));
      final out = fitTemplateBoxes(
        _page([big, _box('below', 't.null', at: const Bounds(150, 720, 100, 50))]),
        registry,
      );
      expect(_at(out, 'big'), const Bounds(100, 100, 500, 250));
      expect(_at(out, 'below'), const Bounds(150, 720, 100, 50));
    });
  });
}

