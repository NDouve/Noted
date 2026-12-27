// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the map says while imagery isn't on the screen, and that it looks as
// without imagery until a tile is there.


import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';
import 'package:noted_box_map/src/ui/imagery_retry.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';
import 'package:noted_box_map/src/ui/map_overlay.dart';
import 'package:noted_box_map/src/ui/map_painting.dart';

import 'imagery_support.dart' show FakeClient, FakePermission, blockNetwork, deliver, settle, tile;
import 'map_ui_support.dart';

void main() {
  blockNetwork();

  late FakeClient client;
  late ImageryStore store;
  setUp(() {
    client = FakeClient();
    store = ImageryStore(open: () => client);
  });

  const on = {
    'imagery': {'on': true, 'source': 'usgs-imagery'},
  };

  Future<MapWorld> open(
    WidgetTester t, {
    bool focus = true,
    Size size = newMapBoxSize,
    Size window = const Size(1100, 800),
    double textScale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    final folder = MapFolder();
    final permission = FakePermission(const []);
    final w = MapWorld(
      t,
      seaMap(folder, more: on),
      size: size,
      folder: folder,
      permission: permission,
      tiles: store,
    );
    await w.pump(window: window, textScale: textScale, brightness: brightness);
    permission.allow(w.id);
    if (focus) await w.enter();
    await w.settle();
    return w;
  }

  Future<void> fail(WidgetTester t, {bool isAbsent = false}) async {
    while (client.open.isNotEmpty) {
      for (final request in client.open) {
        request.answer(TileMissing(isAbsent: isAbsent));
      }
      await settle(t);
    }
  }

  Finder note(String words) => find.text(words);

  Color barColor(WidgetTester t) => t.widget<MapScaleBarView>(find.byType(MapScaleBarView)).look.text;
  final white = MapLook.imagery.text;

  for (final focus in [false, true]) {
    final where = focus ? 'Focus view' : 'on the page';

    testWidgets('loading, then the credit and the white look, $where', (t) async {
      await open(t, focus: focus);
      expect(note(imageryLoadingText), findsOneWidget);
      expect(find.byKey(mapCreditKey), findsNothing);
      expect(barColor(t), isNot(white));
      await deliver(t, client);
      expect(note(imageryCredit), findsOneWidget);
      expect(note(imageryLoadingText), findsNothing);
      expect(barColor(t), white);
    });

    testWidgets('when every tile fails it says so, without credit or white, $where', (t) async {
      await open(t, focus: focus);
      final asked = client.requests.length;
      await fail(t);
      // Only where the map can be moved is that said to help.
      expect(note(focus ? imageryFailedText : imageryFailedOnPageText), findsOneWidget);
      expect(note(focus ? imageryFailedOnPageText : imageryFailedText), findsNothing);
      expect(find.byKey(mapCreditKey), findsNothing);
      expect(barColor(t), isNot(white));
      // Nothing more is sent, and no frame is waiting.
      await settle(t);
      expect(client.requests.length, greaterThanOrEqualTo(asked));
      final after = client.requests.length;
      await settle(t);
      await settle(t);
      expect(client.requests.length, after);
      // What entering Focus view animates has ended.
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(t.binding.hasScheduledFrame, isFalse);
    });
  }

  testWidgets('where the service has no picture it says so', (t) async {
    await open(t);
    await fail(t, isAbsent: true);
    expect(note(imageryAbsentText), findsOneWidget);
    expect(note(imageryFailedText), findsNothing);
    expect(barColor(t), isNot(white));
  });

  testWidgets('any tile failing otherwise is a failure, not an empty area', (t) async {
    await open(t);
    client.open.first.answer(const TileMissing());
    await fail(t, isAbsent: true);
    expect(note(imageryFailedText), findsOneWidget);
  });

  testWidgets('one tile on the screen is enough for the credit', (t) async {
    await open(t);
    client.open.first.answer(TileBytes(tile(), keep: Duration.zero));
    await settle(t);
    await fail(t);
    expect(note(imageryCredit), findsOneWidget);
  });

  testWidgets('a tile that is no longer in view does not keep the credit', (t) async {
    final w = await open(t);
    await deliver(t, client);
    expect(note(imageryCredit), findsOneWidget);
    // Far enough that the old tiles, which the layer may still hold, are out.
    w.view.panBy(const Offset(-2000, 0));
    await w.settle();
    await fail(t);
    expect(note(imageryCredit), findsNothing);
    expect(note(imageryFailedText), findsOneWidget);
    expect(barColor(t), isNot(white));
  });

  testWidgets('after a failure, moving the map asks again once it rests', (t) async {
    final w = await open(t);
    await fail(t);
    final before = client.requests.length;
    w.view.panBy(const Offset(3, 0));
    await w.settle();
    expect(client.requests.length, before);
    await t.pump(imageryRetryPause);
    await w.settle();
    expect(client.requests.length, greaterThan(before), reason: 'a small move is a move');
    expect(note(imageryLoadingText), findsOneWidget);
    await deliver(t, client);
    expect(note(imageryCredit), findsOneWidget);
  });

  testWidgets('words that change are a live region, not said again for each tile', (t) async {
    final semantics = t.ensureSemantics();
    await open(t);
    final node = t.getSemantics(note(imageryLoadingText));
    expect(node.flagsCollection.isLiveRegion, isTrue);
    expect(client.open.length, greaterThan(1));
    client.open.first.answer(const TileMissing());
    await settle(t);
    expect(t.getSemantics(note(imageryLoadingText)).label, imageryLoadingText);
    await deliver(t, client);
    expect(t.getSemantics(note(imageryCredit)).flagsCollection.isLiveRegion, isFalse);
    semantics.dispose();
  });

  for (final brightness in Brightness.values) {
    for (final textScale in [1.0, 2.0]) {
      for (final focus in [false, true]) {
        testWidgets('the words clear the scale bar: 320x240, text $textScale, ${brightness.name}, '
            '${focus ? 'Focus view' : 'on the page'}', (t) async {
          await open(
            t,
            focus: focus,
            size: const Size(320, 240),
            window: const Size(390, 780),
            textScale: textScale,
            brightness: brightness,
          );
          // At this text size the canvas's own Focus view strip is too
          // wide for the window.
          if (focus && textScale == 2) expect('${t.takeException()}', contains('overflowed'));
          await fail(t);
          final words = t.getRect(note(focus ? imageryFailedText : imageryFailedOnPageText)), bar = t.getRect(find.byType(MapScaleBarView));
          expect(words.overlaps(bar), isFalse, reason: '$words $bar');
          expect(words.right, lessThanOrEqualTo(t.getRect(find.byKey(mapSurfaceKey)).right));
          expect(t.takeException(), isNull);
        });
      }
    }
  }
}

