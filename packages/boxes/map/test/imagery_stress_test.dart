// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Views, answers and the app's state changed at random, with frames drawn or
// not: nothing is thrown, and every image made is disposed in the end.

import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';

import 'imagery_support.dart';

void main() {
  blockNetwork();

  // Even seeds stay where the world repeats across the view.
  for (var seed = 0; seed < 4; seed++) {
    testWidgets('random use of a map, seed $seed', (tester) async {
      final random = Random(seed);
      var made = 0;
      var disposed = 0;
      ui.Image.onCreate = (_) => made++;
      ui.Image.onDispose = (_) => disposed++;
      addTearDown(() {
        ui.Image.onCreate = null;
        ui.Image.onDispose = null;
        lifecycle(tester, AppLifecycleState.resumed);
      });
      final page = ImageryPage(tester)..size = const Size(600, 300);
      await page.show();
      for (var step = 0; step < 600; step++) {
        switch (random.nextInt(9)) {
          case 0:
            page.zoom = seed.isEven ? random.nextDouble() * 2 - 0.7 : random.nextInt(5) - 0.4;
          case 1:
            page.zoom += random.nextDouble() - 0.5;
          case 2:
            page.longitude = random.nextDouble() * 720 - 360;
          case 3:
            page.latitude = random.nextDouble() * 140 - 70;
          case 4:
            page.open = random.nextInt(4) != 0;
          case 5:
            page.hidden = random.nextInt(4) == 0;
          case 6:
            for (final request in page.client.open) {
              if (random.nextBool()) {
                request.answer(
                  random.nextInt(5) == 0
                      ? const TileMissing()
                      : TileBytes(tile(), keep: Duration(hours: random.nextInt(2))),
                );
              }
            }
          case 7:
            lifecycle(tester, random.nextInt(3) == 0 ? AppLifecycleState.paused : AppLifecycleState.resumed);
          case 8:
            page.longitude += 1;
        }
        await page.draw();
        if (random.nextBool()) {
          await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: random.nextInt(4))));
        }
        if (random.nextBool()) await tester.pump();
        expect(tester.takeException(), isNull, reason: 'step $step');
      }
      lifecycle(tester, AppLifecycleState.resumed);
      page.open = false;
      for (var i = 0; i < 4; i++) {
        await page.show();
      }
      expect(tester.takeException(), isNull);
      expect(made, greaterThan(0));
      expect(disposed, made);
    });
  }
}
