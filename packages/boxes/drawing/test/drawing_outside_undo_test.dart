// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An eraser drag that meets an outside change (a merge into the box it is
// erasing): its undo is refused, never put over the merged strokes (design
// 2026-11-30-01 section 11).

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
  const codec = DrawingCodec();
  const boxId = 'b000000000000001';
  late CanvasController c;
  late _Ctx ctx;
  late DrawingModule drawing;
  late List<bool> refused;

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
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
          .insertNode(box),
      modules,
    );
    refused = [];
    c.onHistoryRefused = refused.add;
    ctx = _Ctx(c);
  }

  DrawingData dataOf() =>
      codec.decode((c.page.node(boxId)! as BoxRecord).data!.decode(), 1);

  // Another device adds stroke [id] at [y] to the box, merged in.
  void mergeStroke(String id, double y) {
    final box = c.page.node(boxId)! as BoxRecord;
    final data = dataOf();
    c.applyExternal(
      c.page.replaceNode(
        commitBox(
          box,
          codec,
          data.copyWith(strokes: [...data.strokes, _line(id, y, 9)]),
        ),
      ),
    );
  }

  // The canvas takes the mark before Tool.start and ends the session after it.
  ToolSession drag(double x, double y) {
    c.beginToolMark();
    final s = drawing.eraser.start(ctx, _at(x, y))!;
    c.beginToolSession();
    return s;
  }

  test('a box emptied after a merge into it stays, and Undo gives back what went after the merge', () {
    setup([30]);
    final s = drag(250, 130); // erases s0, the box is empty for now
    expect(dataOf().strokes, isEmpty);
    mergeStroke('m', 50);
    s.update(_at(250, 150)); // erases the merged stroke too
    s.end();
    c.endToolSession();
    expect(dataOf().strokes, isEmpty, reason: 'emptied, but not deleted');
    c.undo();
    expect(refused, [false], reason: 's0 may be erased there too');
    c.undo();
    expect(refused, [false]);
    expect({for (final s in dataOf().strokes) s.id}, {'m'});
  });

  test(
    'a drag that leaves strokes, after a merge into the box: Undo of what it took before is refused',
    () {
      setup([30, 120]);
      final s = drag(250, 130);
      mergeStroke('m', 160);
      s.end();
      c.endToolSession();
      c.undo();
      expect(refused, [false]);
      expect({for (final s in dataOf().strokes) s.id}, {'s1', 'm'});
      expect(c.canUndo, isFalse);
    },
  );

  test('a drag with no outside change: Undo brings the box back whole', () {
    setup([30]);
    final s = drag(250, 130);
    s.end();
    c.endToolSession();
    expect(c.page.node(boxId), isNull);
    c.undo();
    expect(refused, isEmpty);
    expect(dataOf().strokes.map((x) => x.id), ['s0']);
  });
}
