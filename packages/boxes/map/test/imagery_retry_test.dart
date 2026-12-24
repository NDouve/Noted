// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Where nothing came, when the view is asked for again: counted in requests.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';
import 'package:noted_box_map/src/ui/imagery_status.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';
import 'package:noted_box_map/src/ui/imagery_tiles.dart' show ImageryView;
import 'package:noted_box_map/src/ui/map_imagery.dart';

import 'imagery_support.dart';

/// A map 768 by 512 whose every request fails at once.
final class _Drag {
  _Drag(this.t) {
    store = ImageryStore(open: () => client, now: () => t.binding.clock.now());
    addTearDown(status.dispose);
  }

  final WidgetTester t;
  final client = FakeClient();
  late final ImageryStore store;
  final status = ImageryStatus();
  double longitude = 0;
  double zoom = 10;

  /// One logical pixel, in degrees of longitude.
  double get pixel => 360 / (256 * 1024);

  Future<void> draw() => t.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: MapImagery(
          boxId: 'box',
          data: mapData(),
          permission: FakePermission(),
          offscreen: false,
          inEncryptedBox: false,
          longitude: longitude,
          latitude: 0,
          zoom: zoom,
          size: const Size(768, 512),
          store: store,
          status: status,
        ),
      ),
    ),
  );

  Future<void> fail([TileReply reply = const TileMissing()]) async {
    while (client.open.isNotEmpty) {
      for (final request in client.open) {
        request.answer(reply);
      }
      await t.pump();
    }
    await t.pump();
  }

  /// A frame of a drag, [by] pixels on, 16 ms after the last.
  Future<void> move(double by) async {
    longitude += by * pixel;
    await draw();
    await t.pump(const Duration(milliseconds: 16));
    await fail();
  }

  /// Time passing with the view at rest.
  Future<void> rest(int milliseconds) async {
    await t.pump(Duration(milliseconds: milliseconds));
    await t.pump();
    await fail();
  }

  Future<int> start() async {
    await draw();
    await settle(t);
    await fail();
    return client.requests.length;
  }

  int get sent => client.requests.length;

  ImageryView get view =>
      ImageryView.of(longitude: longitude, latitude: 0, zoom: zoom, size: const Size(768, 512))!;
}

void main() {
  blockNetwork();

  testWidgets('a long drag of small moves asks for nothing', (t) async {
    final map = _Drag(t);
    final first = await map.start();
    // Longer than the pause, never resting.
    for (var i = 0; i < 1000; i++) {
      await map.move(i.isEven ? 0.5 : -0.5);
    }
    expect(map.sent, first);
  });

  testWidgets('a drag across tiles asks for each new one once, and for no old one', (t) async {
    final map = _Drag(t);
    final first = await map.start();
    for (var i = 0; i < 40; i++) {
      await map.move(40);
    }
    final asked = [for (final request in map.client.requests) request.address];
    expect(map.sent, greaterThan(first), reason: 'what enters is asked for, as before');
    expect(asked.toSet().length, asked.length);
  });

  testWidgets('it asks again when the view has moved, rested a second and ten seconds are over', (t) async {
    final map = _Drag(t);
    final first = await map.start();
    await map.rest(60000);
    expect(map.sent, first, reason: 'the view has not changed');
    await map.move(1);
    await map.rest(900);
    expect(map.sent, first);
    await map.rest(200);
    expect(map.sent, 2 * first, reason: 'rested, and the last asking is long ago');

    await map.move(1);
    await map.rest(1100);
    expect(map.sent, 2 * first, reason: 'within ten seconds of the last asking');
    await map.rest(8000);
    expect(map.sent, 2 * first);
    await map.rest(1000);
    expect(map.sent, 3 * first);
  });

  testWidgets('the wait the service asked for wins when it is longer', (t) async {
    final map = _Drag(t);
    const busy = TileBusy(Duration(seconds: 40));
    await map.draw();
    await settle(t);
    final tiles = map.client.requests.map((request) => request.address).toSet().length;
    await map.fail(busy);
    // Each tile is tried twice; the queue waits out every answer.
    while (map.sent < 2 * tiles || map.status.phaseOf(map.view, const Size(768, 512)) != ImageryPhase.failed) {
      await t.pump(const Duration(seconds: 41));
      await map.fail(busy);
    }
    final before = map.sent;
    await map.move(1);
    await map.rest(11000);
    expect(map.sent, before, reason: 'the service is still waited for');
    await map.rest(40000);
    expect(map.sent, greaterThan(before));
  });

  testWidgets('in the background no timer runs, and the ten seconds begin again', (t) async {
    addTearDown(() => lifecycle(t, AppLifecycleState.resumed));
    final map = _Drag(t);
    final first = await map.start();
    await map.move(1);
    lifecycle(t, AppLifecycleState.hidden);
    await map.rest(60000);
    expect(map.sent, first);
    lifecycle(t, AppLifecycleState.resumed);
    await settle(t);
    await map.rest(60000);
    expect(map.sent, first, reason: 'what was wanted is dropped');
    lifecycle(t, AppLifecycleState.hidden);
    lifecycle(t, AppLifecycleState.resumed);
    await settle(t);
    await map.move(1);
    await map.rest(1100);
    expect(map.sent, first, reason: 'the layer on return is an asking');
    await map.rest(10000);
    expect(map.sent, 2 * first);
  });

  testWidgets('a map that goes takes its timers with it', (t) async {
    final map = _Drag(t);
    await map.start();
    await map.move(1);
    await t.pumpWidget(const SizedBox());
    // The test fails if a timer is left.
  });
}
