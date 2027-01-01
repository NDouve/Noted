// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The focus outline of the theme's buttons, in the pixels that are painted: the
// fill of a focused, hovered or pressed button must not hide it.

import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

void main() {
  final buttons =
      <String, Widget Function(BuildContext context, FocusNode focus)>{
        'a primary button': (_, focus) => FilledButton(
          focusNode: focus,
          onPressed: () {},
          child: const Text('Keep'),
        ),
        'a secondary button': (_, focus) => OutlinedButton(
          focusNode: focus,
          onPressed: () {},
          child: const Text('Keep'),
        ),
        'a secondary button with its own border': (context, focus) =>
            OutlinedButton(
              focusNode: focus,
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: Theme.of(context).colorScheme.outline),
              ),
              onPressed: () {},
              child: const Text('Keep'),
            ),
        'a destructive button': (context, focus) => OutlinedButton(
          focusNode: focus,
          style: notedDestructiveButtonStyle(context),
          onPressed: () {},
          child: const Text('Keep'),
        ),
        'an elevated button': (_, focus) => ElevatedButton(
          focusNode: focus,
          onPressed: () {},
          child: const Text('Keep'),
        ),
        'a ghost button': (_, focus) => TextButton(
          focusNode: focus,
          onPressed: () {},
          child: const Text('Keep'),
        ),
        'an icon button': (_, focus) => IconButton(
          focusNode: focus,
          onPressed: () {},
          icon: const Icon(Icons.close_rounded),
        ),
      };

  for (final brightness in Brightness.values) {
    for (final MapEntry(key: name, value: build) in buttons.entries) {
      testWidgets(
        '$name has a 2 px accent outline with the keyboard, ${brightness.name}',
        (t) async {
          // As with a keyboard; a test begins as on a touch screen.
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.alwaysTraditional;
          addTearDown(
            () => FocusManager.instance.highlightStrategy =
                FocusHighlightStrategy.automatic,
          );
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          final focus = FocusNode();
          addTearDown(focus.dispose);
          const boundary = ValueKey('boundary');
          final theme = notedThemeData(brightness),
              accent = theme.colorScheme.primary;
          await t.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Center(
                  child: RepaintBoundary(
                    key: boundary,
                    child: Builder(builder: (context) => build(context, focus)),
                  ),
                ),
              ),
            ),
          );

          /// The three outer pixels in the middle of each side, from the outside in.
          Future<Map<String, List<Color>>> edges() async {
            final image = t
                .renderObject<RenderRepaintBoundary>(find.byKey(boundary))
                .toImageSync();
            final bytes = (await t.runAsync(
              () =>
                  image.toByteData(format: ui.ImageByteFormat.rawStraightRgba),
            ))!;
            final width = image.width, height = image.height;
            image.dispose();
            Color at(int x, int y) {
              final i = (y * width + x) * 4;
              return Color.fromARGB(
                bytes.getUint8(i + 3),
                bytes.getUint8(i),
                bytes.getUint8(i + 1),
                bytes.getUint8(i + 2),
              );
            }

            return {
              'left': [for (var i = 0; i < 3; i++) at(i, height ~/ 2)],
              'right': [
                for (var i = 1; i <= 3; i++) at(width - i, height ~/ 2),
              ],
              'top': [for (var i = 0; i < 3; i++) at(width ~/ 2, i)],
              'bottom': [
                for (var i = 1; i <= 3; i++) at(width ~/ 2, height - i),
              ],
            };
          }

          Future<void> expectOutline(String state) async {
            await t.pumpAndSettle();
            for (final MapEntry(key: side, value: colors)
                in (await edges()).entries) {
              expect(
                colors.take(2),
                everyElement(accent),
                reason: '$side, $state',
              );
              expect(
                colors[2],
                isNot(accent),
                reason: 'inside the $side, $state',
              );
            }
          }

          // The fill of a primary button is the accent itself.
          final inside = (await edges()).values
              .map((colors) => colors[2])
              .toSet();
          expect(inside.contains(accent), name == 'a primary button');
          if (name != 'a primary button') {
            expect(
              (await edges()).values.expand((colors) => colors),
              isNot(contains(accent)),
              reason: 'without it',
            );
          }

          focus.requestFocus();
          await expectOutline('focused');
          final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: t.getCenter(find.byKey(boundary)));
          addTearDown(mouse.removePointer);
          await expectOutline('focused, under the pointer');
          await mouse.down(t.getCenter(find.byKey(boundary)));
          await expectOutline('focused and pressed');
          await mouse.up();
        },
      );
    }
  }
}
