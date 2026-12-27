// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/src/ui/on_screen.dart';

// The window is 800 by 600; the probe is 100 square.
Future<List<bool>> _pump(WidgetTester tester, Widget Function(Widget probe) around) async {
  final reports = <bool>[];
  final probe = SizedBox(width: 100, height: 100, child: OnScreen(onChanged: reports.add));
  await tester.pumpWidget(
    Directionality(textDirection: TextDirection.ltr, child: Align(alignment: Alignment.topLeft, child: around(probe))),
  );
  return reports;
}

/// A clipped canvas 400 square whose view is moved and scaled.
Widget _canvas(Widget child, {Offset pan = Offset.zero, double zoom = 1}) => SizedBox(
  width: 400,
  height: 400,
  child: ClipRect(
    child: OverflowBox(
      alignment: Alignment.topLeft,
      maxWidth: 4000,
      maxHeight: 4000,
      child: Transform(
        transform: Matrix4.translationValues(pan.dx, pan.dy, 0)..scaleByDouble(zoom, zoom, 1, 1),
        child: Align(alignment: Alignment.topLeft, child: child),
      ),
    ),
  ),
);

void main() {
  testWidgets('a box in the window is on the screen', (tester) async {
    expect(await _pump(tester, (probe) => probe), [true]);
  });

  testWidgets('panned out of the canvas, though still in the window', (tester) async {
    expect(await _pump(tester, (p) => _canvas(p, pan: const Offset(399, 0))), [true]);
    await tester.pumpWidget(const SizedBox());
    expect(await _pump(tester, (p) => _canvas(p, pan: const Offset(400, 0))), [false]);
    await tester.pumpWidget(const SizedBox());
    expect(await _pump(tester, (p) => _canvas(p, pan: const Offset(0, -100))), [false]);
  });

  testWidgets('zoomed out of view', (tester) async {
    Widget far(Widget p) => Padding(padding: const EdgeInsets.only(left: 300), child: p);
    expect(await _pump(tester, (p) => _canvas(far(p))), [true]);
    await tester.pumpWidget(const SizedBox());
    expect(await _pump(tester, (p) => _canvas(far(p), zoom: 2)), [false]);
  });

  testWidgets('outside the window', (tester) async {
    expect(
      await _pump(tester, (p) => Transform.translate(offset: const Offset(800, 0), child: p)),
      [false],
    );
  });

  testWidgets('under a parent that paints none of it', (tester) async {
    expect(await _pump(tester, (p) => Offstage(child: p)), [false]);
    await tester.pumpWidget(const SizedBox());
    expect(await _pump(tester, (p) => Opacity(opacity: 0, child: p)), [false]);
  });

  testWidgets('each drawn frame that changes it is told, and no frame is asked for', (tester) async {
    final reports = <bool>[];
    final offset = ValueNotifier(Offset.zero);
    addTearDown(offset.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: ValueListenableBuilder(
            valueListenable: offset,
            child: SizedBox(width: 100, height: 100, child: OnScreen(onChanged: reports.add)),
            builder: (context, value, child) => Transform.translate(offset: value, child: child),
          ),
        ),
      ),
    );
    expect(tester.binding.hasScheduledFrame, isFalse);
    offset.value = const Offset(10, 0);
    await tester.pump();
    expect(reports, [true]);
    offset.value = const Offset(900, 0);
    await tester.pump();
    offset.value = Offset.zero;
    await tester.pump();
    expect(reports, [true, false, true]);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
