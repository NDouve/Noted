// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A sealed drawing box (task 6) is never written by the pen or the eraser: a
// stroke over it makes a new box, and an eraser drag over it records nothing.

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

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

ToolPointer _at(double x, double y) => ToolPointer(
  position: Offset(x, y),
  kind: PointerDeviceKind.mouse,
  time: Duration.zero,
);

Stroke _line(String id, double y, int t0) => Stroke(
  id: id,
  points: Float64List.fromList([10, y, 0.5, 0, 190, y, 0.5, 10]),
  t0: t0,
);

void main() {
  late DrawingModule drawing;
  late CanvasController c;
  late _Ctx ctx;
  const codec = DrawingCodec();
  const boxId = 'b000000000000001';

  // A sealed drawing box at (100, 100) 200x200 with strokes at [ys].
  void setup(List<double> ys) {
    drawing = DrawingModule();
    final modules = ModuleRegistry()..register(drawing);
    var box = createBox(codec, const Bounds(100, 100, 200, 200)).withId(boxId);
    box = commitBox(
      box,
      codec,
      DrawingData(
        strokes: [for (var i = 0; i < ys.length; i++) _line('s$i', ys[i], i)],
      ),
    );
    box = box.withSeal(BoxSeal(rev: box.rev, at: 1, by: 'steward'));
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
          .insertNode(box),
      modules,
    );
    ctx = _Ctx(c);
  }

  String sealedBytes() => c.page.node(boxId)!.toRaw().text;

  test('a pen stroke over a sealed drawing makes a new box; the sealed box is unchanged', () {
    setup([30]);
    final before = sealedBytes();
    c.beginToolMark();
    final s = drawing.pen.start(ctx, _at(150, 150))!;
    s.update(_at(200, 180));
    s.end();
    c.endToolSession();
    expect(sealedBytes(), before);
    expect(c.page.nodes, hasLength(2), reason: 'the stroke is in a new box');
    final added = c.page.nodes.whereType<BoxRecord>().firstWhere(
      (b) => b.id != boxId,
    );
    expect(added.isSealed, isFalse);
  });

  test(
    'an eraser drag over a sealed drawing changes nothing and records no step',
    () {
      setup([30, 50, 70]);
      final before = sealedBytes();
      c.beginToolMark();
      final s = drawing.eraser.start(ctx, _at(250, 100))!;
      s.update(_at(250, 300));
      s.end();
      c.endToolSession();
      expect(sealedBytes(), before);
      expect(c.page.nodes, hasLength(1));
      expect(c.canUndo, isFalse);
    },
  );

  test('a drawing that a newer version replaces is not erased, nor deleted during the drag that emptied it', () {
    setup([30]);
    final plain = c.page.node(boxId)! as BoxRecord;
    final box = commitBox(createBox(codec, plain.bounds).withId(boxId), codec, codec.decode(plain.data!.decode(), 1));
    final newer = box.withContent(
      data: const RawJson.trusted('{"later":[1, 2]}'),
      dataVersion: codec.dataVersion + 1,
      snapshotText: '',
      newRev: 'r-newer',
    );
    for (final during in [false, true]) {
      final page = c.page.replaceNode(during ? box : newer);
      final d = CanvasController(page, c.modules);
      d.beginToolMark();
      final s = drawing.eraser.start(_Ctx(d), _at(250, 100))!;
      d.beginToolSession();
      s.update(_at(250, 300));
      if (during) {
        expect(codec.decode((d.page.node(boxId)! as BoxRecord).data!.decode(), 1).strokes, isEmpty, reason: 'set-up');
        d.applyExternal(page.replaceNode(newer));
      }
      s.end();
      d.endToolSession();
      expect(d.page.node(boxId)?.toRaw(), newer.toRaw(), reason: 'during: $during');
      d.dispose();
    }
  });
}
