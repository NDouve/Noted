// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Undo and redo of one eraser drag over several drawing boxes.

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

ToolPointer _at(double x, double y) =>
    ToolPointer(position: Offset(x, y), kind: PointerDeviceKind.mouse, time: Duration.zero);

Stroke _line(String id, double y) =>
    Stroke(id: id, points: Float64List.fromList([10, y, 0.5, 0, 190, y, 0.5, 10]));

void main() {
  const codec = DrawingCodec();
  late CanvasController c;
  late DrawingModule drawing;
  late List<bool> refused;

  /// Boxes 200 x 100 below each other from (100, 100), 200 apart, each with a
  /// line at every y given.
  void setup(Map<String, List<double>> boxes) {
    drawing = DrawingModule();
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final (i, MapEntry(key: id, value: ys)) in boxes.entries.indexed) {
      final box = createBox(codec, Bounds(100, 100 + i * 200, 200, 100)).withId(id);
      page = page.insertNode(
        commitBox(box, codec, DrawingData(strokes: [for (final y in ys) _line('$id-${y.toInt()}', y)])),
      );
    }
    refused = [];
    c = CanvasController(page, ModuleRegistry()..register(drawing))..onHistoryRefused = refused.add;
  }

  /// The ids of the strokes of every box on the page, bottom box first.
  Map<String, List<String>> ink() => {
    for (final n in c.page.nodes)
      n.id: [for (final s in codec.decode((n as BoxRecord).data!.decode(), 1).strokes) s.id],
  };

  /// Drags the eraser down x = 200 from [from] to [to]; [during] runs before
  /// the drag ends.
  void erase(double from, double to, {void Function()? during}) {
    c.beginToolMark();
    final s = drawing.eraser.start(_Ctx(c), _at(200, from))!;
    c.beginToolSession();
    s.update(_at(200, to));
    during?.call();
    s.end();
    c.endToolSession();
  }

  test('two boxes that keep strokes: one Undo and one Redo', () {
    setup({'a': [20, 90], 'b': [20, 90]});
    final before = ink();
    erase(180, 330); // a's lower line and b's upper one
    final after = ink();
    expect(after, {'a': ['a-20'], 'b': ['b-90']});
    c.undo();
    expect(ink(), before);
    expect(c.canUndo, isFalse, reason: 'recorded once');
    c.redo();
    expect(ink(), after);
    expect(c.canRedo, isFalse);
    c.undo();
    expect(ink(), before);
    expect(refused, isEmpty);
  });

  test('one of them changed elsewhere during the drag: only the other is restored', () {
    setup({'a': [20, 90], 'b': [20, 90]});
    erase(180, 330, during: () {
      final a = c.page.node('a')! as BoxRecord;
      final data = codec.decode(a.data!.decode(), 1);
      c.applyExternal(
        c.page.replaceNode(commitBox(a, codec, data.copyWith(strokes: [...data.strokes, _line('m', 50)]))),
      );
    });
    // The first press tells the user and drops a's part (0204).
    c.undo();
    expect(refused, [false]);
    expect(ink(), {'a': ['a-20', 'm'], 'b': ['b-90']});
    c.undo();
    expect(ink(), {'a': ['a-20', 'm'], 'b': ['b-20', 'b-90']});
    expect(c.canUndo, isFalse);
    c.redo();
    expect(ink(), {'a': ['a-20', 'm'], 'b': ['b-90']});
    expect(refused, [false]);
  });

  // Known limit: CanvasController.delete records a step of its own, so an
  // emptied box isn't part of the drag's one step.
  test('known limit: one box emptied and two kept take two Undos, which restore all', () {
    setup({'a': [20, 90], 'b': [50], 'c': [20, 90]});
    final before = ink();
    erase(180, 530);
    final after = ink();
    expect(after, {'a': ['a-20'], 'c': ['c-90']});
    c.undo();
    c.undo();
    expect(ink(), before);
    expect(c.canUndo, isFalse, reason: 'recorded once');
    c.redo();
    c.redo();
    expect(ink(), after);
    expect(c.canRedo, isFalse);
    expect(refused, isEmpty);
  });
}
