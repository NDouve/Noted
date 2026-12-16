// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An empty drawing box shows its area on screen: an outline and a hint, in
// both themes; not once it has strokes, in an export raster or when read-only.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _FakeBox implements BoxContext<DrawingData> {
  _FakeBox(this.data, {this.offscreen = false, this.readOnly = false});

  @override
  final String boxId = 'd';
  @override
  DrawingData data;
  @override
  final Rect bounds = const Rect.fromLTWH(0, 0, 300, 200);
  @override
  final bool readOnly;
  @override
  final bool autoHeight = false;
  @override
  final bool autofocus = false;
  @override
  final bool offscreen;
  @override
  final ValueNotifier<BoxFind?> find = ValueNotifier(null);

  @override
  void commit(DrawingData data) {}
  @override
  void requestBounds(Rect bounds) {}
  @override
  AttachmentStore? get attachments => null;
  @override
  void insertFilesBeside(List<IncomingFile> files) {}
}

Stroke _stroke() => Stroke(id: 's', points: Float64List.fromList([10, 10, 0.5, 0, 50, 50, 0.5, 10]));

Future<void> _pump(WidgetTester t, DrawingData data, Brightness b, {bool offscreen = false, bool readOnly = false}) {
  final module = DrawingModule();
  return t.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo, brightness: b),
      ),
      home: Scaffold(
        body: SizedBox(
          width: 300,
          height: 200,
          child: Builder(builder: (c) => module.buildEditor(c, _FakeBox(data, offscreen: offscreen, readOnly: readOnly))),
        ),
      ),
    ),
  );
}

void main() {
  for (final b in Brightness.values) {
    testWidgets('an empty box shows an outline and a hint (${b.name})', (t) async {
      await _pump(t, DrawingData(), b);
      final text = t.widget<Text>(find.text('Draw here'));
      final scheme = Theme.of(t.element(find.byType(Scaffold))).colorScheme;
      expect(text.style!.color, scheme.onSurfaceVariant);
      final deco = t.widget<DecoratedBox>(
        find.descendant(of: find.byType(EmptyDrawingHint), matching: find.byType(DecoratedBox)),
      );
      final box = deco.decoration as BoxDecoration;
      expect((box.border! as Border).top.color, scheme.outlineVariant);
      expect(box.borderRadius, BorderRadius.circular(DesignMetrics.radiusMd));
    });

    testWidgets('the hint goes once the box has strokes (${b.name})', (t) async {
      await _pump(t, DrawingData(), b);
      expect(find.text('Draw here'), findsOneWidget);
      await _pump(t, DrawingData(strokes: [_stroke()]), b);
      expect(find.text('Draw here'), findsNothing);
      expect(find.byType(EmptyDrawingHint), findsNothing);
    });
  }

  testWidgets('the hint takes no pointer input', (t) async {
    await _pump(t, DrawingData(), Brightness.light);
    expect(
      find.descendant(of: find.byType(EmptyDrawingHint), matching: find.byType(IgnorePointer)),
      findsOneWidget,
    );
  });

  testWidgets('an off-screen (export) view shows no hint', (t) async {
    await _pump(t, DrawingData(), Brightness.light);
    expect(find.text('Draw here'), findsOneWidget);
    await _pump(t, DrawingData(), Brightness.light, offscreen: true);
    expect(find.text('Draw here'), findsNothing);
    expect(find.byType(EmptyDrawingHint), findsNothing);
  });

  testWidgets('a read-only box shows neither outline nor hint', (t) async {
    await _pump(t, DrawingData(), Brightness.light);
    expect(find.byType(EmptyDrawingHint), findsOneWidget);
    await _pump(t, DrawingData(), Brightness.light, readOnly: true);
    expect(find.text('Draw here'), findsNothing);
    expect(find.byType(EmptyDrawingHint), findsNothing);
  });
}
