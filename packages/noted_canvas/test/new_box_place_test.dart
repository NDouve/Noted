// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Where a new box goes: in the middle of the view, clear of the boxes there.
// A point the user chose and a managed page are left alone.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_canvas/src/new_box_place.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();
  @override
  String get typeId => 'test.box';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => 'x';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

/// Inserts a box as the modules' Insert commands do: centred on the host's
/// view centre, the corner in whole units.
class _Module extends BoxModule<String> {
  const _Module();
  @override
  BoxCodec<String> get codec => const _Codec();
  @override
  int fileAffinity(IncomingFile file) => 1;
  @override
  Future<(String, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async => (file.name, const Size(400, 200));
  @override
  List<Command> commands(CommandHost host) => [
    for (final (id, size) in [('test.insert', const Size(300, 100)), ('test.large', const Size(700, 400))])
      Command(
        id: id,
        label: id,
        icon: Icons.add,
        invoke: () {
          final at = Rect.fromCenter(center: host.viewCentre!, width: size.width, height: size.height);
          final b = Bounds(at.left.roundToDouble(), at.top.roundToDouble(), at.width, at.height);
          host.controller.insertBox(createBox(codec, b), autofocus: true);
        },
      ),
  ];
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

class _InkCodec extends _Codec {
  const _InkCodec();
  @override
  String get typeId => 'noted.drawing';
}

/// Stands in for the Drawing module.
class _InkModule extends BoxModule<String> {
  const _InkModule();
  @override
  BoxCodec<String> get codec => const _InkCodec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => const SizedBox.expand();
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => const SizedBox.expand();
}

class _Store implements AttachmentStore {
  @override
  void notify(String message) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

IncomingFile _file(String name) => IncomingFile(name, Uint8List.fromList(const [1]));

void main() {
  NotedPage pageOf(List<Bounds> boxes, {bool managed = false}) {
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    if (managed) page = page.withMeta(page.meta.withManaged(true));
    for (final (i, b) in boxes.indexed) {
      page = page.insertNode(
        BoxRecord.create(
          id: 'b$i',
          typeId: 'test.box',
          dataVersion: 1,
          bounds: b,
          data: RawJson.encode('x'),
          snapshotText: 'x',
          rev: 'r',
        ),
      );
    }
    return page;
  }

  group('freePlaceFor', () {
    const at = Bounds(100, 100, 200, 100);
    Bounds place(List<Bounds> boxes) => freePlaceFor(pageOf(boxes), at, view: const Size(1000, 700));

    test('keeps a free place, also right against another box', () {
      expect(place([]), at);
      expect(place([const Bounds(100, 200, 200, 100), const Bounds(300, 100, 50, 50)]), at);
    });

    test('goes to the nearer of below and right', () {
      expect(place([at]), const Bounds(100, 216, 200, 100));
      expect(place([const Bounds(0, 0, 150, 900)]), const Bounds(166, 100, 200, 100));
    });

    test('steps past every box in the way', () {
      expect(
        place([const Bounds(100, 100, 900, 100), const Bounds(100, 220, 900, 100)]),
        const Bounds(100, 336, 200, 100),
      );
    });
  });

  late CanvasController c;

  Future<PageCanvasState> pump(WidgetTester t, {List<Bounds> boxes = const [], bool managed = false}) async {
    t.view.physicalSize = const Size(1000, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final store = _Store();
    c = CanvasController(
      pageOf(boxes, managed: managed),
      ModuleRegistry()
        ..register(const _Module(), isDefault: true)
        ..register(const _InkModule()),
    );
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c, attachments: store))));
    await t.pump();
    return t.state<PageCanvasState>(find.byType(PageCanvas));
  }

  Offset centre(PageCanvasState s) => s.viewCentre!;
  Rect rect(int i) => c.page.nodes.elementAt(i).bounds!.rect;
  bool inView(PageCanvasState s, Rect r) {
    final v = s.view!, size = viewSize(s);
    final shown = Rect.fromPoints(v.toScreen(r.topLeft), v.toScreen(r.bottomRight));
    return (Offset.zero & size).inflate(0.5).expandToInclude(shown) == (Offset.zero & size).inflate(0.5);
  }

  void clear() {
    final all = [for (final n in c.page.nodes) n.bounds!.rect];
    for (var i = 0; i < all.length; i++) {
      for (var j = i + 1; j < all.length; j++) {
        expect(all[i].overlaps(all[j]), isFalse, reason: 'box $i ${all[i]} and box $j ${all[j]}');
      }
    }
  }

  testWidgets('boxes inserted one after another lie beside each other, each in view', (t) async {
    final s = await pump(t);
    final first = centre(s);
    for (var i = 0; i < 4; i++) {
      await s.commands.invoke(i == 2 ? 'test.large' : 'test.insert');
      await t.pump();
      await t.pump();
      expect(inView(s, rect(i)), isTrue, reason: 'box $i ${rect(i)} view ${s.view}');
    }
    expect((rect(0).center - first).distance, lessThan(0.1), reason: 'the first is centred');
    clear();
    c.undo();
    expect(c.page.nodes, hasLength(3), reason: 'one insert is one step');
  });

  testWidgets('a box larger than the view shows its start', (t) async {
    final s = await pump(t);
    await s.commands.invoke('test.large');
    s.zoomTo(2);
    await t.pump();
    await s.commands.invoke('test.large');
    await t.pump();
    await t.pump();
    clear();
    final corner = s.view!.toScreen(rect(1).topLeft);
    expect(corner.dx, inInclusiveRange(0, 100));
    expect(corner.dy, inInclusiveRange(0, 100));
    expect(s.view!.scale, 2);
  });

  testWidgets('a box larger than the view shows its start on an empty page too', (t) async {
    final s = await pump(t);
    s.zoomTo(3);
    await t.pump();
    await s.commands.invoke('test.large');
    await t.pump();
    await t.pump();
    final inserted = s.view!.toScreen(rect(0).topLeft);
    c.undo();
    await s.insertImportInto(s.captureImportTarget(null)!, [_file('a')]);
    await t.pump();
    await t.pump();
    final imported = s.view!.toScreen(rect(0).topLeft);
    for (final at in [inserted, imported]) {
      expect(at.dx, inInclusiveRange(0, 100));
      expect(at.dy, inInclusiveRange(0, 100));
    }
  });

  testWidgets('files with no point given: the first is centred, all are clear of each other', (t) async {
    final s = await pump(t);
    final at = centre(s);
    await s.insertFiles([_file('a')]);
    await t.pump();
    expect((rect(0).center - at).distance, lessThan(0.1));
    await s.insertFiles([_file('b'), _file('c')]);
    await t.pump();
    await t.pump();
    expect(inView(s, rect(1)), isTrue);
    clear();
  });

  testWidgets('an import with no point given is placed the same way', (t) async {
    final s = await pump(t);
    final at = centre(s);
    await s.insertImportInto(s.captureImportTarget(null)!, [_file('a'), _file('b')]);
    await t.pump();
    expect((rect(0).center - at).distance, lessThan(0.1));
    await s.insertImportInto(s.captureImportTarget(null)!, [_file('c')]);
    await t.pump();
    clear();
  });

  testWidgets('files at a point the user chose go there, over whatever is there', (t) async {
    final s = await pump(t, boxes: [const Bounds(100, 100, 200, 100)]);
    await s.insertFiles([_file('a'), _file('b')], at: const Offset(120, 120));
    await t.pump();
    expect(rect(1).topLeft, const Offset(120, 120));
    expect(rect(2).topLeft, const Offset(120, 336));
  });

  testWidgets('a box a command puts elsewhere than the middle stays there', (t) async {
    final s = await pump(t, boxes: [const Bounds(100, 100, 200, 100)]);
    centre(s);
    c.insertBox(createBox(const _Codec(), const Bounds(120, 120, 200, 100)), autofocus: true);
    expect(rect(1).topLeft, const Offset(120, 120));
  });

  testWidgets('a managed page is left as it was', (t) async {
    final s = await pump(t, managed: true);
    final at = centre(s);
    await s.commands.invoke('test.insert');
    await s.commands.invoke('test.insert');
    expect(rect(1), rect(0));
    await s.insertFiles([_file('a')]);
    expect((rect(2).topLeft - at).distance, lessThan(0.1), reason: 'its corner is in the middle');
  });

  BoxRecord ink(Rect at) => BoxRecord.create(
    id: 'ink',
    typeId: 'noted.drawing',
    dataVersion: 1,
    bounds: at.bounds,
    data: RawJson.encode('ink'),
    snapshotText: 'ink',
    rev: 'r',
  );

  for (final size in [const Size(80, 60), const Size(900, 200), const Size(200, 600)]) {
    testWidgets('a new box goes clear of a drawing of $size', (t) async {
      final s = await pump(t);
      final sketch = Rect.fromCenter(center: centre(s), width: size.width, height: size.height);
      // Not the centre itself, which is where a command's own box is placed.
      c.insertBox(ink(sketch.translate(10, 10)));
      await t.pump();
      await s.commands.invoke('test.insert');
      await t.pump();
      await t.pump();
      expect(c.page.nodes, hasLength(2));
      clear();
      expect(inView(s, rect(1)), isTrue);
    });
  }

  testWidgets('on an inked page a new box stays in the view, clear of the other boxes', (t) async {
    final s = await pump(t);
    c.insertBox(ink(const Rect.fromLTWH(-1000, -1000, 5000, 5000)));
    await t.pump();
    final (view, at) = (s.view, centre(s));
    await s.commands.invoke('test.insert');
    await t.pump();
    await t.pump();
    expect(rect(1).center, within(distance: 1, from: at));
    expect(s.view, view);
    await s.commands.invoke('test.insert');
    await t.pump();
    expect(rect(2).overlaps(rect(1)), isFalse);
    expect(rect(2).top, rect(1).bottom + newBoxGap);
  });
}

Size viewSize(PageCanvasState s) {
  // The canvas area under the toolbar.
  final centre = s.view!.toScreen(s.viewCentre!);
  return Size(centre.dx * 2, centre.dy * 2);
}
