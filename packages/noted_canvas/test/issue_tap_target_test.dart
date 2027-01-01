// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The focus ring of an issue warning, as it is painted: the red fill, a gap in
// the surface colour, then the ring, which stands out from what is beside it.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_canvas/src/issue_tap_target.dart';

void main() {
  for (final brightness in Brightness.values) {
    for (final circle in [true, false]) {
      testWidgets('the focus ring is seen, ${brightness.name}, circle: $circle', (t) async {
        final theme = notedThemeData(brightness);
        final scheme = theme.colorScheme;
        t.view.physicalSize = const Size(400, 300);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.pumpWidget(
          MaterialApp(
            theme: theme,
            home: ColoredBox(
              color: scheme.surfaceContainerLowest,
              child: Center(
                child: IssueTapTarget(
                  label: 'issue',
                  circle: circle,
                  onTap: () {},
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: scheme.error, borderRadius: BorderRadius.circular(999)),
                    child: const SizedBox(width: 34, height: 34),
                  ),
                ),
              ),
            ),
          ),
        );
        final idle = t.getRect(find.byType(IssueTapTarget));

        // The colours in, 1px, 3px and 6px outside the left edge.
        Future<List<Color>> outwards() async {
          final view = t.binding.renderViews.single;
          final width = view.size.width.toInt();
          final data = (await t.runAsync(() async {
            final image = await (view.debugLayer! as OffsetLayer).toImage(Offset.zero & view.size);
            final bytes = await image.toByteData();
            image.dispose();
            return bytes!;
          }))!;
          return [
            for (final x in [idle.left.toInt() + 4, idle.left.toInt() - 1, idle.left.toInt() - 3, idle.left.toInt() - 6])
              () {
                final i = (idle.center.dy.toInt() * width + x) * 4;
                return Color.fromARGB(data.getUint8(i + 3), data.getUint8(i), data.getUint8(i + 1), data.getUint8(i + 2));
              }(),
          ];
        }

        final ground = scheme.surfaceContainerLowest;
        expect(await outwards(), [scheme.error, ground, ground, ground], reason: 'no ring without the focus');

        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
        expect(t.getRect(find.byType(IssueTapTarget)), idle, reason: 'the ring takes no room');
        expect(await outwards(), [scheme.error, scheme.surface, scheme.primary, ground]);
        for (final beside in [scheme.surface, ground, scheme.surfaceContainerLow]) {
          expect(contrastRatio(scheme.primary, beside), greaterThanOrEqualTo(3));
        }
      });
    }
  }

  testWidgets("the focus ring's width and gap are the focus-ring token", (t) async {
    final theme = notedThemeData(Brightness.light);
    final metrics = theme.extension<NotedMetrics>()!;
    expect(metrics.focusRing, DesignMetrics.focusRing);
    await t.pumpWidget(
      MaterialApp(
        theme: theme.copyWith(
          extensions: [...theme.extensions.values.where((e) => e is! NotedMetrics), metrics.copyWith(focusRing: 5)],
        ),
        home: Center(
          child: IssueTapTarget(label: 'issue', onTap: () {}, child: const SizedBox(width: 34, height: 34)),
        ),
      ),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    final box = t.widget<DecoratedBox>(
      find.descendant(of: find.byType(IssueTapTarget), matching: find.byType(DecoratedBox)),
    );
    expect((box.decoration as BoxDecoration).boxShadow!.map((s) => s.spreadRadius), [10, 5]);
  });
}
