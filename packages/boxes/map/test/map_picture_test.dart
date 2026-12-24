// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/ui/map_painting.dart';
import 'package:noted_box_map/src/ui/map_picture.dart';

import 'scene_support.dart';

const MapLook look = MapLook.imagery;

/// How many images and pictures there are that weren't disposed.
final class Alive {
  Alive() {
    ui.Image.onCreate = (_) => images++;
    ui.Image.onDispose = (_) => images--;
    ui.Picture.onCreate = (_) => pictures++;
    ui.Picture.onDispose = (_) => pictures--;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = ui.Picture.onCreate = ui.Picture.onDispose = null);
  }

  int images = 0;
  int pictures = 0;
}

/// The color of the pixel at [x], [y] of what [paint] puts on a canvas.
Future<int> pixelAt(WidgetTester tester, void Function(Canvas canvas) paint, int x, int y) async {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  final picture = recorder.endRecording();
  final data = await tester.runAsync(() async {
    final image = await picture.toImage(800, 600);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    image.dispose();
    return bytes;
  });
  picture.dispose();
  return data!.getUint32((y * 800 + x) * 4);
}

/// Pumps until [picture] has drawn, and gives the number of frames.
Future<int> drawn(WidgetTester tester, MapPicture picture) async {
  var frames = 0;
  while (picture.isDrawing) {
    await tester.pump();
    frames++;
    expect(frames, lessThan(1000));
  }
  return frames;
}

void main() {
  final camera = MapCamera(longitude: -77, latitude: 40, zoom: 15, width: 800, height: 600);
  final square1 = layerOf([
    polygon([square(-77.002, 39.998, 0.004)]),
  ], color: 0xFF0000);
  final blue = layerOf([
    polygon([square(-77.002, 39.998, 0.004)]),
  ], color: 0x0000FF);

  testWidgets('a picture comes in frames, and then no frame is asked for', (tester) async {
    final picture = MapPicture();
    addTearDown(picture.dispose);
    var told = 0;
    picture.addListener(() => told++);
    picture.show(camera, [square1], look);
    expect(told, 0);
    expect(picture.hasPicture, isFalse);
    expect(SchedulerBinding.instance.hasScheduledFrame, isTrue);
    expect(await drawn(tester, picture), 1);
    expect(told, 1);
    expect(picture.hasPicture, isTrue);
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    // The same again, and a pan the margin covers: nothing to draw.
    picture.show(camera, [square1], look);
    picture.show(camera.panned(50, -40), [square1], look);
    expect(picture.started, 1);
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
    expect(await pixelAt(tester, (canvas) => picture.paint(canvas, camera), 400, 300), 0xFF000040);
  });

  testWidgets('the old picture is painted moved until the new one is whole', (tester) async {
    final picture = MapPicture(slice: 1);
    addTearDown(picture.dispose);
    picture.show(camera, [square1], look);
    await drawn(tester, picture);
    final moved = camera.panned(300, 0);
    picture.show(moved, [blue], look);
    await tester.pump();
    expect(picture.isDrawing, isTrue);
    // Red still, where the map is now.
    expect(await pixelAt(tester, (canvas) => picture.paint(canvas, moved), 700, 300), 0xFF000040);
    expect(await pixelAt(tester, (canvas) => picture.paint(canvas, moved), 400, 300), 0);
    await drawn(tester, picture);
    expect(await pixelAt(tester, (canvas) => picture.paint(canvas, moved), 700, 300), 0x0000FF40);
  });

  testWidgets('a zoom paints the old picture scaled', (tester) async {
    final picture = MapPicture();
    addTearDown(picture.dispose);
    picture.show(camera, [square1], look);
    await drawn(tester, picture);
    // The square is 47 px either side of the middle, twice that a level closer.
    final closer = camera.zoomedTo(16, 400, 300);
    expect(await pixelAt(tester, (canvas) => picture.paint(canvas, camera), 470, 300), 0);
    expect(await pixelAt(tester, (canvas) => picture.paint(canvas, closer), 470, 300), 0xFF000040);
  });

  testWidgets('panning and zooming at the caps draw in bounded slices, not anew each frame', (tester) async {
    final layer = MapSceneLayer('a', MapPreparedLayer(parcels()));
    final picture = MapPicture();
    addTearDown(picture.dispose);
    var view = overParcels(layer.prepared);
    picture.show(view, [layer], look);
    final frames = await drawn(tester, picture);
    expect(frames, inInclusiveRange(10, 80));

    // A drag of 2 px a frame for 100 frames.
    final before = picture.started;
    var most = 0;
    for (var i = 0; i < 100; i++) {
      view = view.panned(2, 0);
      picture.show(view, [layer], look);
      await tester.pump();
      if (picture.lastSliceVertices > most) most = picture.lastSliceVertices;
    }
    expect(most, lessThanOrEqualTo(mapSlice));
    expect(picture.started - before, lessThanOrEqualTo(3));
    await drawn(tester, picture);

    // A zoom a little further each frame: each picture begun is finished.
    final begun = picture.started, ended = picture.finished;
    for (var i = 0; i < 100; i++) {
      view = view.zoomedTo(view.zoom + 0.01, 400, 300);
      picture.show(view, [layer], look);
      await tester.pump();
    }
    await drawn(tester, picture);
    expect(picture.finished - ended, picture.started - begun);
    expect(picture.finished - ended, greaterThanOrEqualTo(2));
    expect(picture.shownCamera!.zoom, view.zoom);
  });

  testWidgets('other layers or a far view give up the picture being drawn', (tester) async {
    final picture = MapPicture(slice: 1);
    addTearDown(picture.dispose);
    picture.show(camera, [square1], look);
    await tester.pump();
    picture.show(camera, [blue], look);
    expect(picture.started, 2);
    picture.show(camera.zoomedTo(5, 0, 0), [blue], look);
    expect(picture.started, 3);
    picture.show(camera.zoomedTo(5, 0, 0).resized(400, 300), [blue], look);
    expect(picture.started, 4);
    await drawn(tester, picture);
    expect(picture.finished, 1);
  });

  testWidgets('every image and picture is disposed', (tester) async {
    final alive = Alive();
    final picture = MapPicture(slice: 1);
    final selection = MapSelectionPicture();
    picture.show(camera, [
      square1,
      layerOf([point(-77, 40)], id: 'b', labelField: 0),
    ], look);
    await drawn(tester, picture);
    expect(picture.slices, greaterThan(3));
    expect((alive.images, alive.pictures), (1, 0));
    // One replaced part way, one finished over the last, and one left unfinished.
    picture.show(camera, [blue], look);
    await tester.pump();
    picture.show(camera, [square1], look);
    await drawn(tester, picture);
    expect((alive.images, alive.pictures), (1, 0));
    picture.show(camera, [blue], look);
    await tester.pump();
    expect(alive.images, 2);
    selection.paint(Canvas(ui.PictureRecorder()), camera, square1, 0, look);
    selection.paint(Canvas(ui.PictureRecorder()), camera.zoomedTo(16, 0, 0), square1, 0, look);
    selection.dispose();
    picture.dispose();
    // The two recorders of this test were never ended.
    expect((alive.images, alive.pictures), (0, 0));
    await tester.pump();
    expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
  });

  testWidgets('no layers and a view of no size drop the picture', (tester) async {
    final alive = Alive();
    final picture = MapPicture();
    addTearDown(picture.dispose);
    for (final (view, layers) in [
      (camera, <MapSceneLayer>[]),
      (camera.resized(0, 0), [square1]),
    ]) {
      picture.show(camera, [square1], look);
      await drawn(tester, picture);
      final version = picture.version;
      picture.show(view, layers, look);
      expect(picture.hasPicture, isFalse);
      expect(picture.version, isNot(version));
      expect(picture.isDrawing, isFalse);
      expect(alive.images, 0);
    }
  });

  testWidgets('a large view takes a picture of at most 4096 pixels a side', (tester) async {
    final sizes = <(int, int)>[];
    ui.Image.onCreate = (image) => sizes.add((image.width, image.height));
    addTearDown(() => ui.Image.onCreate = null);
    final picture = MapPicture();
    addTearDown(picture.dispose);
    picture.show(camera.resized(4000, 2000), [square1], look, pixelRatio: 3);
    await drawn(tester, picture);
    expect(sizes.last, (4096, 2048));
  });

  testWidgets('an area too thin to fill still shows without an outline', (tester) async {
    const fillOnly = (line: 0, width: null, fill: 0xFF00FF00);
    final thin = MapSceneLayer(
      'a',
      MapPreparedLayer(
        featuresOf(
          [
            polygon([
              [(-77.001, 40), (-76.999, 40), (-76.999, 40.000001), (-77.001, 40.000001), (-77.001, 40)],
            ]),
          ],
          styles: [fillOnly],
          styleOf: [0],
        ),
      ),
    );
    final color = await pixelAt(tester, (canvas) => paintMapNow(canvas, camera, [thin], look), 400, 300);
    expect(color & 0xFF, greaterThan(0x40));
    expect(color >> 8 & 0xFFFF00, 0x00FF00 >> 8 << 8);
  });

  testWidgets('an export is painted at once, with its labels', (tester) async {
    final names = Names((_) => 'Gate');
    final layers = [
      square1,
      layerOf([point(-77, 40)], id: 'b', labelField: 0, values: names),
    ];
    expect(await pixelAt(tester, (canvas) => paintMapNow(canvas, camera, layers, look), 370, 270), 0xFF000040);
    expect(names.read, 1);
    var leftOut = false;
    final crowd = layerOf([point(-77, 40), point(-77, 40)], labelField: 0);
    await pixelAt(tester, (canvas) => leftOut = paintMapNow(canvas, camera, [crowd], look), 0, 0);
    expect(leftOut, isTrue);
  });

  testWidgets('selecting draws no layer again, and the selection is drawn once while it covers', (tester) async {
    final picture = MapPicture();
    final selection = MapSelectionPicture();
    addTearDown(picture.dispose);
    addTearDown(selection.dispose);
    picture.show(camera, [square1], look);
    await drawn(tester, picture);
    Widget painted(MapCamera view, int feature) => Center(
      child: CustomPaint(
        size: const Size(800, 600),
        painter: MapPainter(picture, view, look: look, selection: selection, selected: square1, feature: feature),
      ),
    );
    await tester.pumpWidget(painted(camera, -1));
    await tester.pumpWidget(painted(camera, 0));
    expect(selection.drawn, 2);
    await tester.pumpWidget(painted(camera.panned(30, 0), 0));
    expect(selection.drawn, 2);
    await tester.pumpWidget(painted(camera.panned(300, 0), 0));
    expect(selection.drawn, 3);
    expect(picture.started, 1);
    // Its edge, moved with the map.
    final color = await pixelAt(
      tester,
      (canvas) => selection.paint(canvas, camera.panned(310, 0), square1, 0, look),
      400 + 310 + 47,
      300,
    );
    expect(color >> 8, 0xFFD43B);
    expect(selection.drawn, 3);
  });
}
