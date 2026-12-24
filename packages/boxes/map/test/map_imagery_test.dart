// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_box_map/src/ui/imagery_client.dart';
import 'package:noted_box_map/src/ui/imagery_store.dart';
import 'package:noted_box_map/src/ui/imagery_tiles.dart';

import 'imagery_support.dart';

/// One map on a page, and what surrounds it. At longitude and latitude 0 the
/// view's middle is a corner of four tiles.
final class _Page {
  _Page(this.tester) {
    store = ImageryStore(open: () => client);
  }

  final WidgetTester tester;
  final client = FakeClient();
  late final ImageryStore store;
  FakePermission? permission = FakePermission();
  MapData data = mapData();
  bool offscreen = false;
  bool encrypted = false;
  bool hidden = false;
  bool open = true;
  double longitude = 0;
  double latitude = 0;
  double zoom = 10;
  Size size = const Size(256, 256);
  Offset pan = Offset.zero;
  Widget Function(Widget map) around = (map) => map;

  Widget _map() => MapImagery(
    boxId: 'box',
    data: data,
    permission: permission,
    offscreen: offscreen,
    inEncryptedBox: encrypted,
    longitude: longitude,
    latitude: latitude,
    zoom: zoom,
    size: size,
    store: store,
  );

  Future<void> draw() => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: open
            ? Offstage(
                offstage: hidden,
                child: Transform.translate(offset: pan, child: around(_map())),
              )
            : const SizedBox(),
      ),
    ),
  );

  /// Drawn, measured, and what that leads to drawn.
  Future<void> show() async {
    await draw();
    await settle(tester);
  }

  bool get layer => find.byType(TileLayer).evaluate().isNotEmpty;
}

void _lifecycle(WidgetTester tester, AppLifecycleState state) => tester.binding.handleAppLifecycleStateChanged(state);

void main() {
  blockNetwork();

  testWidgets('nothing is asked for before the map is measured on the screen', (tester) async {
    final page = _Page(tester);
    await page.draw();
    expect(page.client.requests, isEmpty);
    expect(page.layer, isFalse);
    await settle(tester);
    expect(page.layer, isTrue);
    expect(page.client.requests, hasLength(4));
  });

  testWidgets('the tiles in view are asked for and drawn, and no more', (tester) async {
    final page = _Page(tester);
    await page.show();
    expect(
      {for (final r in page.client.requests) (r.address.level, r.address.row, r.address.column)},
      {(10, 511, 511), (10, 511, 512), (10, 512, 511), (10, 512, 512)},
    );
    page.client.answerAll();
    await settle(tester);
    final drawn = tester.widgetList<RawImage>(find.byType(RawImage)).where((i) => i.image != null);
    expect(drawn, hasLength(4));
    expect(page.client.requests, hasLength(4));
  });

  testWidgets('closer than the last level, its tiles are enlarged', (tester) async {
    final page = _Page(tester)..zoom = 19;
    await page.show();
    expect(page.client.requests, isNotEmpty);
    expect(page.client.requests.map((r) => r.address.level), everyElement(16));
  });

  testWidgets('Noted\'s tile provider takes the header flutter_map writes into it (issue 2306)', (tester) async {
    final page = _Page(tester);
    await page.show();
    expect(tester.takeException(), isNull);
    final headers = tester.widget<TileLayer>(find.byType(TileLayer)).tileProvider.headers;
    expect(headers, contains('User-Agent'));
    // And nothing Noted keeps in them could be lost to it.
    expect(() => headers['another'] = '1', returnsNormally);
  });

  testWidgets('tiles never enter the global image cache', (tester) async {
    final cache = PaintingBinding.instance.imageCache..clear();
    cache.clearLiveImages();
    final page = _Page(tester);
    await page.show();
    expect((cache.pendingImageCount, cache.liveImageCount), (0, 0));
    page.client.answerAll();
    await settle(tester);
    expect((cache.currentSize, cache.liveImageCount, cache.pendingImageCount), (0, 0, 0));
  });

  for (final (name, change) in <(String, void Function(_Page))>[
    ('imagery is off', (p) => p.data = mapData(on: false)),
    ('the data names other imagery', (p) => p.data = mapData(source: 'other')),
    ('this device hasn\'t allowed it', (p) => p.permission = FakePermission(const [])),
    ('there are no permissions', (p) => p.permission = null),
    ('the view is offscreen', (p) => p.offscreen = true),
    ('the box is encrypted', (p) => p.encrypted = true),
  ]) {
    testWidgets('with no layer and no request while $name', (tester) async {
      final page = _Page(tester);
      change(page);
      await page.show();
      expect(page.layer, isFalse);
      expect(page.client.requests, isEmpty);
    });

    testWidgets('requests stop when $name', (tester) async {
      final page = _Page(tester);
      await page.show();
      expect(page.client.open, hasLength(4));
      change(page);
      await page.show();
      expect(page.layer, isFalse);
      expect(page.client.requests.map((r) => r.aborted), everyElement(isTrue));
      expect(page.client.requests, hasLength(4));
    });
  }

  testWidgets('allowing it starts the requests, and taking that back stops them', (tester) async {
    final page = _Page(tester);
    final permission = page.permission = FakePermission(const []);
    await page.show();
    permission.allow('box');
    await settle(tester);
    expect(page.client.open, hasLength(4));
    permission.revoke('box');
    // At once, before any frame.
    expect(page.client.open, isEmpty);
    await settle(tester);
    expect(page.layer, isFalse);
  });

  testWidgets('a hidden app stops its requests without drawing a frame', (tester) async {
    addTearDown(() => _lifecycle(tester, AppLifecycleState.resumed));
    final page = _Page(tester);
    await page.show();
    _lifecycle(tester, AppLifecycleState.inactive);
    await settle(tester);
    expect(page.client.open, hasLength(4));
    _lifecycle(tester, AppLifecycleState.hidden);
    expect(page.client.open, isEmpty);
    expect(page.client.requests, hasLength(4));
    _lifecycle(tester, AppLifecycleState.paused);
    await settle(tester);
    expect(page.client.requests, hasLength(4));
    _lifecycle(tester, AppLifecycleState.resumed);
    await settle(tester);
    expect(page.layer, isTrue);
    expect(page.client.open, hasLength(4));
  });

  testWidgets('a map opened in a hidden app asks for nothing', (tester) async {
    addTearDown(() => _lifecycle(tester, AppLifecycleState.resumed));
    _lifecycle(tester, AppLifecycleState.paused);
    final page = _Page(tester);
    await page.draw();
    // A hidden app draws only frames that are forced, as a first one may be.
    for (var i = 0; i < 3; i++) {
      tester.binding.scheduleForcedFrame();
      await tester.pump();
    }
    expect(find.byType(MapImagery), findsOneWidget);
    expect(page.client.requests, isEmpty);
  });

  for (final (name, leave) in <(String, void Function(_Page))>[
    ('panned out of view', (p) => p.pan = const Offset(-300, 0)),
    (
      'zoomed out of view',
      (p) => p.around = (map) => Transform.scale(
        scale: 20,
        origin: const Offset(2000, 2000),
        child: map,
      ),
    ),
    ('hidden by another box\'s Focus view or an offstage page', (p) => p.hidden = true),
    ('left by a page switch', (p) => p.open = false),
  ]) {
    testWidgets('requests stop when the map is $name', (tester) async {
      final page = _Page(tester);
      await page.show();
      leave(page);
      await page.show();
      expect(page.layer, isFalse);
      expect(page.client.open, isEmpty);
      expect(page.client.requests, hasLength(4));
    });
  }

  testWidgets('it comes back with the map, from the cache', (tester) async {
    final page = _Page(tester);
    await page.show();
    page.client.answerAll();
    await settle(tester);
    page.pan = const Offset(-300, 0);
    await page.show();
    page.pan = Offset.zero;
    await page.show();
    expect(page.layer, isTrue);
    expect(page.client.requests, hasLength(4));
  });

  testWidgets('with the last map the cache and the connections go', (tester) async {
    final page = _Page(tester);
    await page.show();
    page.client.answerAll();
    await settle(tester);
    expect(page.store.cachedBytes, greaterThan(0));
    page.open = false;
    await page.show();
    expect(page.store.cachedBytes, 0);
    expect(page.client.closed, isTrue);
  });

  testWidgets('the layer follows the view it is given', (tester) async {
    final page = _Page(tester);
    await page.show();
    final before = page.client.requests.toList();
    page.longitude = 90;
    await page.show();
    expect(before.map((r) => r.aborted), everyElement(isTrue));
    expect(page.client.open.map((r) => r.address.column).toSet(), {767, 768});
    page.zoom = 4;
    await page.show();
    expect(page.client.open.map((r) => r.address.level).toSet(), {4});
  });

  testWidgets('a failed tile waits for the view to change', (tester) async {
    addTearDown(() => _lifecycle(tester, AppLifecycleState.resumed));
    final page = _Page(tester);
    await page.show();
    for (final request in page.client.open) {
      request.answer(const TileMissing());
    }
    await page.show();
    // A new layer for the same view asks for none of them.
    _lifecycle(tester, AppLifecycleState.hidden);
    _lifecycle(tester, AppLifecycleState.resumed);
    await settle(tester);
    expect(page.layer, isTrue);
    expect(page.client.requests, hasLength(4));
    page.longitude = 0.0001;
    await page.show();
    _lifecycle(tester, AppLifecycleState.hidden);
    _lifecycle(tester, AppLifecycleState.resumed);
    await settle(tester);
    expect(page.client.requests, hasLength(8));
  });

  for (final (name, change) in <(String, void Function(_Page))>[
    ('longitude NaN', (p) => p.longitude = double.nan),
    ('longitude infinite', (p) => p.longitude = double.infinity),
    ('latitude NaN', (p) => p.latitude = double.nan),
    ('latitude infinite', (p) => p.latitude = double.negativeInfinity),
    ('zoom NaN', (p) => p.zoom = double.nan),
    ('zoom infinite', (p) => p.zoom = double.infinity),
    ('zoom beyond any use', (p) => p.zoom = 2000),
    ('a width NaN', (p) => p.size = const Size(double.nan, 256)),
    ('a height infinite', (p) => p.size = const Size(256, double.infinity)),
    ('no width', (p) => p.size = const Size(0, 256)),
  ]) {
    testWidgets('a view with $name never reaches flutter_map (issue 2219)', (tester) async {
      final page = _Page(tester);
      await page.show();
      final (longitude, latitude, zoom, size) = (page.longitude, page.latitude, page.zoom, page.size);
      change(page);
      await page.show();
      expect(tester.takeException(), isNull);
      expect(find.byType(FlutterMap), findsNothing);
      expect(page.client.open, isEmpty);
      page
        ..longitude = longitude
        ..latitude = latitude
        ..zoom = zoom
        ..size = size;
      await page.show();
      expect(page.layer, isTrue);
    });
  }

  test('a longitude goes round the world and a latitude stops at the edge', () {
    ImageryView view(double longitude, double latitude) =>
        ImageryView.of(longitude: longitude, latitude: latitude, zoom: 1, size: const Size(1, 1))!;
    expect(view(540, 90).longitude, -180);
    expect(view(-190, -90).longitude, 170);
    expect(view(180, 0).longitude, 180);
    expect(view(0, 90).latitude, closeTo(85.0511, 0.0001));
    expect(view(0, -90).latitude, closeTo(-85.0511, 0.0001));
  });

  testWidgets('from half a level out, nothing is built or asked for', (tester) async {
    final page = _Page(tester)..size = const Size(800, 600);
    for (final zoom in [-0.5, -11.0, -14.0]) {
      page.zoom = zoom;
      await page.show();
      expect(find.byType(FlutterMap), findsNothing, reason: '$zoom');
      expect(page.client.requests, isEmpty, reason: '$zoom');
    }
    page.zoom = -0.49;
    await page.show();
    expect(page.client.requests, hasLength(1));
  });

  // Tiles are smallest half a level above the one they are taken from: 181
  // pixels, so at most 23 by 13 of them cross a 4K window.
  for (final zoom in [-0.49, 0.0, 0.5, 1.5, 2.5, 4.5, 8.5, 12.49, 15.5, 16.0, 19.0, 30.0]) {
    testWidgets('a 4K window at zoom $zoom asks for and builds a bounded number of tiles', (tester) async {
      const window = Size(3840, 2160);
      tester.view
        ..physicalSize = window
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final page = _Page(tester)
        ..size = window
        ..zoom = zoom;
      await page.show();
      // Failed tiles are not asked for again, so this ends.
      while (page.client.open.isNotEmpty && page.client.requests.length <= 299) {
        for (final request in page.client.open) {
          request.answer(const TileMissing());
        }
        await tester.pump();
      }
      final built = find.byType(RawImage).evaluate().length;
      expect(built, inInclusiveRange(1, 299));
      expect(page.client.requests.length, inInclusiveRange(1, 299));
    });
  }

  for (final (name, answer) in <(String, TileReply)>[
    ('arrives', TileBytes(tile(), keep: Duration.zero)),
    ('fails', const TileMissing()),
  ]) {
    testWidgets('a tile shown in several copies of the world is asked for once when it $name', (tester) async {
      final page = _Page(tester)
        ..zoom = 0
        ..size = const Size(600, 256);
      await page.show();
      page.client.requests.single.answer(answer);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(page.client.requests, hasLength(1));
      final drawn = tester.widgetList<RawImage>(find.byType(RawImage)).where((i) => i.image != null);
      expect(drawn, hasLength(answer is TileBytes ? 3 : 0));
    });
  }

  testWidgets('a tile\'s image is released when the tile leaves the layer', (tester) async {
    final page = _Page(tester);
    List<ui.Image> drawn() => [
      for (final raw in tester.widgetList<RawImage>(find.byType(RawImage))) ?raw.image,
    ];
    Future<List<ui.Image>> answered() async {
      await page.show();
      page.client.answerAll();
      await settle(tester);
      final images = drawn();
      expect(images, hasLength(4));
      expect(images.where((i) => i.debugDisposed), isEmpty);
      return images;
    }

    // Pruned as the view moves on, with the layer staying.
    final first = await answered();
    page.longitude = 90;
    final second = await answered();
    expect(first.map((i) => i.debugDisposed), everyElement(isTrue));
    // Gone with the layer.
    page.pan = const Offset(-300, 0);
    await page.show();
    expect(second.map((i) => i.debugDisposed), everyElement(isTrue));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the layer takes no pointer and no focus', (tester) async {
    var taps = 0;
    final page = _Page(tester);
    page.around = (map) => Stack(
      textDirection: TextDirection.ltr,
      children: [
        Positioned.fill(
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => taps++),
        ),
        map,
      ],
    );
    await page.show();
    await tester.tapAt(const Offset(100, 100));
    await tester.pump(const Duration(seconds: 1));
    expect(taps, 1);
    final primary = FocusManager.instance.primaryFocus;
    final inMap = primary?.context?.findAncestorWidgetOfExactType<MapImagery>();
    expect(inMap, isNull);
  });
}
