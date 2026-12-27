// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Export: the view as a PNG of a chosen size, and the original file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/render/model_work.dart';
import 'package:noted_box_model/src/ui/model_export.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_ui_support.dart';

/// A line along the front edge of the parts' base, which the front view shows.
const Map<String, Object?> _measured = {
  'measurements': [
    {
      'id': 'one',
      'a': [0, 0, 5],
      'b': [40, 0, 5],
    },
  ],
};

Future<ModelWorld> _world(
  WidgetTester t, {
  ModelFolder? folder,
  Uint8List? bytes,
  String name = 'rack.stl',
  Map<String, Object?> more = const {},
  ModelLimits? limits,
  FakeRenderers? fake,
  bool isThere = true,
}) async {
  final from = folder ?? ModelFolder();
  final data = modelData(from, bytes ?? partsStl(), name: name, more: more, isThere: isThere);
  final w = ModelWorld(t, folder: from, data: data, isReal: fake == null, fake: fake, limits: limits);
  await w.pump(window: const Size(1100, 1500));
  return w;
}

/// Runs the export as the host does, with frames going on.
Future<({ExportedFile? file, Object? error})> _export(
  ModelWorld w, [
  ExportFormat format = ExportFormat.png,
  ModelData? data,
]) async {
  ExportedFile? file;
  Object? error;
  var isDone = false;
  w.module
      .export(data ?? w.saved, format, ExportContext(attachments: w.folder, size: const Size(480, 360)))
      .then<void>(
        (made) => file = made,
        onError: (Object e) {
          error = e;
        },
      )
      .whenComplete(() => isDone = true);
  for (var i = 0; i < 100 && !isDone; i++) {
    await w.settle();
  }
  expect(isDone, isTrue);
  return (file: file, error: error);
}

typedef _Image = ({int width, int height, Uint8List rgba});

Future<_Image> _decode(WidgetTester t, Uint8List png) async => (await t.runAsync(() async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final rgba = (await image.toByteData())!.buffer.asUint8List();
  return (width: image.width, height: image.height, rgba: rgba);
}))!;

/// How many pixels of [image] are [color].
int _count(_Image image, Color color) {
  final want = [color.r, color.g, color.b, color.a].map((v) => (v * 255).round()).toList();
  var found = 0;
  for (var i = 0; i < image.rgba.length; i += 4) {
    if (image.rgba[i] == want[0] &&
        image.rgba[i + 1] == want[1] &&
        image.rgba[i + 2] == want[2] &&
        image.rgba[i + 3] == want[3]) {
      found++;
    }
  }
  return found;
}

Future<_Image> _png(ModelWorld w, [ModelData? data]) async {
  final made = await _export(w, ExportFormat.png, data);
  expect(made.error, isNull);
  return _decode(w.t, made.file!.bytes);
}

void main() {
  testWidgets('a model lists the picture and the original; a box without a file lists nothing', (t) async {
    final w = await _world(t);
    expect(w.module.exportFormats(w.saved), [ExportFormat.png, ExportFormat.original]);
    expect(w.module.exportFormats(ModelData.empty()), isEmpty);
    final made = await _export(w, ExportFormat.png, ModelData.empty());
    expect((made.file, made.error), (null, null));
  });

  for (final storage in [AttachmentStorage.folder, AttachmentStorage.embedded]) {
    testWidgets('the original is the file byte for byte under its name, ${storage.name}', (t) async {
      final bytes = partsStl(), folder = ModelFolder(storage: storage);
      final w = await _world(
        t,
        folder: folder,
        name: 'My rack.stl',
        more: storage == AttachmentStorage.folder
            ? const {}
            : {
                'file': {
                  'name': 'My rack.stl',
                  'size': bytes.length,
                  'hash': contentHash(bytes),
                  'data': base64Encode(bytes),
                },
              },
      );
      final made = await _export(w, ExportFormat.original);
      expect(made.file!.name, 'My rack.stl');
      expect(made.file!.bytes, bytes);
    });
  }

  testWidgets('a file the reader refuses still exports as it is, and gives no picture', (t) async {
    final bytes = Uint8List.fromList(utf8.encode('solid x\nfacet normal 0 0 0\nendsolid x\n'));
    final w = await _world(t, bytes: bytes);
    expect((await _export(w, ExportFormat.original)).file!.bytes, bytes);
    final made = await _export(w);
    expect(made.file, isNull);
    final why = (made.error! as ExportRefused).message;
    expect(why, startsWith('rack.stl '));
    expect(why, endsWith('. Nothing was exported.'));
  });

  testWidgets('a file that has not arrived is refused in words, both ways', (t) async {
    final w = await _world(t, isThere: false);
    for (final format in [ExportFormat.original, ExportFormat.png]) {
      final made = await _export(w, format);
      expect((made.error! as ExportRefused).message, 'Still syncing. Nothing was exported.', reason: format.id);
    }
  });

  testWidgets('a picture has the chosen longest side, in the box\'s proportions', (t) async {
    final w = await _world(t);
    expect(w.module.exports.side, 2048);
    var image = await _png(w);
    expect((image.width, image.height), (2048, 1536));
    for (final side in modelExportSides) {
      w.module.exports.setSide(side);
      image = await _png(w);
      expect((image.width, image.height), (side, side * 3 ~/ 4), reason: '$side');
    }
    expect(w.module.budget.heldBytes, 0, reason: 'nothing is held after it');
  });

  testWidgets('the background is the one shown, or none', (t) async {
    final w = await _world(t, more: const {'background': 'dark'});
    w.module.exports.setSide(1024);
    var image = await _png(w);
    expect(image.rgba.sublist(0, 4), [for (final v in _rgb(DesignColors.dark.surface)) v, 255]);
    w.module.exports.setTransparent(true);
    image = await _png(w);
    expect(image.rgba[3], 0);
    expect(image.rgba.any((v) => v != 0), isTrue, reason: 'the model is there');
  });

  testWidgets('the background of a box that follows the theme is the one on the screen', (t) async {
    final w = ModelWorld(t, data: null, isReal: true);
    final data = modelData(w.folder, partsStl());
    w.c.editBox(w.id, data);
    await w.pump(brightness: Brightness.dark);
    await w.select();
    w.module.exports.setSide(1024);
    final image = await _png(w);
    final surface = Theme.of(t.element(w.surface)).colorScheme.surface;
    expect(image.rgba.sublist(0, 4), [..._rgb(surface), 255]);
  });

  testWidgets('measurements are drawn, and hidden parts are not', (t) async {
    final w = await _world(t, more: _measured);
    w.module.exports
      ..setSide(1024)
      ..setTransparent(true);
    final with_ = await _png(w);
    expect(_count(with_, DesignColors.light.accent), greaterThan(100));
    final plain = await _png(w, w.saved.change({'measurements': null}));
    expect(_count(plain, DesignColors.light.accent), 0);
    // The same view, so that only the part differs.
    final view = ModelView.tryOf(turn: ModelTurn.front, center: (x: 20, y: 15, z: 5), span: 50)!.toJson();
    final all = await _png(w, w.saved.change({'measurements': null, 'view': view}));
    final without = await _png(
      w,
      w.saved.change({
        'measurements': null,
        'view': view,
        'hidden': ['1'],
      }),
    );
    int drawn(_Image image) =>
        [for (var i = 3; i < image.rgba.length; i += 4) image.rgba[i]].where((a) => a != 0).length;
    expect(drawn(without), lessThan(drawn(all)));
  });

  testWidgets('a turned view in Focus view is what is exported, else the saved view', (t) async {
    final top = ModelView.tryOf(turn: ModelTurn.top, center: (x: 20, y: 15, z: 5), span: 50)!;
    final w = await _world(t, more: {'view': top.toJson()});
    w.module.exports
      ..setSide(1024)
      ..setTransparent(true);
    final saved = await _png(w);
    await w.enter();
    expect((await _png(w)).rgba, isNot(saved.rgba), reason: 'Focus view is wider than the box');
    final shown = w.control.viewport.camera!;
    final image = await _png(w);
    expect(image.width / image.height, closeTo(shown.width / shown.height, 0.01));
    w.control.viewport.turnBy(40, 10);
    await w.settle();
    expect((await _png(w)).rgba, isNot(image.rgba));
  });

  testWidgets('a picture too large for the device is refused, and a smaller one is made', (t) async {
    const mib = 1024 * 1024;
    final w = await _world(
      t,
      limits: _limits(held: 48 * mib, all: 512 * mib),
    );
    w.module.exports.setSide(4096);
    final made = await _export(w);
    expect((made.error! as ExportRefused).message, 'Too large for this device. Choose a smaller size.');
    w.module.exports.setSide(1024);
    expect((await _png(w)).width, 1024);
  });

  testWidgets('a picture that other models leave no room for says so', (t) async {
    const mib = 1024 * 1024;
    final w = await _world(
      t,
      limits: _limits(held: 384 * mib, all: 100 * mib),
    );
    final other = w.module.budget.share(onEvicted: () {})..isFocused = true;
    expect(other.take(70 * mib), isTrue);
    w.module.exports.setSide(2048);
    final made = await _export(w);
    expect((made.error! as ExportRefused).message, 'Other models are using the memory. Nothing was exported.');
    expect(w.module.budget.heldBytes, 70 * mib);
  });

  testWidgets('a box deleted while its picture is made stops it', (t) async {
    final fake = FakeRenderers();
    final w = await _world(t, fake: fake);
    await w.select();
    fake.holdsReading = true;
    await w.deselect();
    ExportedFile? file;
    Object? error;
    var isDone = false;
    w.module
        .export(w.saved, ExportFormat.png, ExportContext(attachments: w.folder, size: const Size(480, 360)))
        .then<void>(
          (made) => file = made,
          onError: (Object e) {
            error = e;
          },
        )
        .whenComplete(() => isDone = true);
    await w.settle();
    expect(isDone, isFalse);
    w.c.delete(w.id);
    await w.settle();
    expect((isDone, file, error), (true, null, null));
    expect(fake.made.last.isStopped, isTrue);
    expect(w.module.budget.heldBytes, 0);
  });

  /// Starts an export and lets it go as far as it can.
  Future<Future<({ExportedFile? file, Object? error, bool isDone})> Function()> start(ModelWorld w) async {
    ExportedFile? file;
    Object? error;
    var isDone = false;
    unawaited(
      w.module
          .export(w.saved, ExportFormat.png, ExportContext(attachments: w.folder, size: const Size(480, 360)))
          .then<void>(
            (made) => file = made,
            onError: (Object e) {
              error = e;
            },
          )
          .whenComplete(() => isDone = true),
    );
    await w.settle();
    return () async {
      await w.settle();
      await w.settle();
      return (file: file, error: error, isDone: isDone);
    };
  }

  /// A selected box whose renderer waits with its image.
  Future<(ModelWorld, FakeRenderers)> exporting(WidgetTester t) async {
    final fake = FakeRenderers()..holdsImages = true;
    final w = await _world(t, fake: fake);
    await w.select();
    w.module.exports.setSide(1024);
    return (w, fake);
  }

  for (final (device, limits, held, side) in [
    ('a desktop', ModelLimits.desktop, 240, 2048),
    ('a phone', ModelLimits.phone, 60, 1024),
  ]) {
    testWidgets('a shown model of $held MiB on $device is exported at $side from its own renderer', (t) async {
      final fake = FakeRenderers()..heldBytes = held * 1024 * 1024;
      final w = await _world(t, fake: fake, limits: limits);
      await w.select();
      expect(w.module.budget.heldBytes, held * 1024 * 1024);
      w.module.exports.setSide(side);
      final made = await _export(w);
      expect(made.error, isNull);
      expect((await _decode(t, made.file!.bytes)).width, side);
      expect(fake.made, hasLength(1), reason: 'the file is not held twice');
      expect(fake.made.single.imaged, hasLength(1));
      expect(w.module.budget.heldBytes, held * 1024 * 1024);
      expect(w.control.isExporting, isFalse);
    });
  }

  testWidgets('a drag during an export is drawn, and the view does not take the export\'s frame', (t) async {
    final (w, fake) = await exporting(t);
    final after = await start(w);
    expect(fake.made.single.images, hasLength(1));
    final turn = w.control.viewport.shown!.turn, width = w.control.viewport.image!.width;
    await w.drag(const Offset(60, 0));
    expect(w.control.viewport.shown!.turn, isNot(turn));
    expect((await after()).isDone, isFalse);
    fake.made.single.images.single.complete(fake.made.single.imageFor(fake.made.single.imaged.single));
    final made = await after();
    expect(made.file, isNotNull);
    expect(w.control.viewport.image!.width, width);
  });

  testWidgets('a box deselected during its export keeps its model until the file is made', (t) async {
    final (w, fake) = await exporting(t);
    final after = await start(w);
    await w.deselect();
    expect(fake.made.single.isStopped, isFalse);
    fake.made.single.images.single.complete(fake.made.single.imageFor(fake.made.single.imaged.single));
    expect((await after()).file, isNotNull);
    expect(fake.made.single.isStopped, isTrue, reason: 'let go afterwards');
    expect(w.module.budget.heldBytes, 0);
  });

  testWidgets('a box deleted while its own renderer draws the export ends it with no file', (t) async {
    final (w, fake) = await exporting(t);
    final after = await start(w);
    w.c.delete(w.id);
    final made = await after();
    expect((made.isDone, made.file, made.error), (true, null, null));
    expect(w.module.budget.heldBytes, 0);
  });

  testWidgets('a file replaced while its export is drawn ends it in words', (t) async {
    final (w, fake) = await exporting(t);
    final after = await start(w);
    w.c.editBox(w.id, modelData(w.folder, rackStl(), name: 'other.stl'));
    final made = await after();
    expect(made.file, isNull);
    expect((made.error! as ExportRefused).message, 'The file was replaced. Nothing was exported.');
    expect(fake.made.first.isStopped, isTrue);
  });

  testWidgets('a file replaced while the export reads it itself ends it in words', (t) async {
    final fake = FakeRenderers();
    final w = await _world(t, fake: fake);
    fake.holdsReading = true;
    final after = await start(w);
    final own = fake.made.single;
    fake.holdsReading = false;
    w.c.editBox(w.id, modelData(w.folder, rackStl(), name: 'other.stl'));
    await w.settle();
    own.reading!.complete(own.description);
    final made = await after();
    expect(made.file, isNull);
    expect((made.error! as ExportRefused).message, 'The file was replaced. Nothing was exported.');
  });

  testWidgets('an export of a model that is still being read waits for that one', (t) async {
    final fake = FakeRenderers()..holdsReading = true;
    final w = await _world(t, fake: fake);
    await w.select();
    w.module.exports.setSide(1024);
    final after = await start(w);
    fake.made.single.reading!.complete(fake.made.single.description);
    expect((await after()).file, isNotNull);
    expect(fake.made, hasLength(1));
  });

  testWidgets('the panel chooses the size and the background', (t) async {
    final w = await _world(t);
    await w.enter();
    Future<void> chip(String words) async {
      final chip = find.widgetWithText(ChoiceChip, words);
      await t.scrollUntilVisible(
        chip,
        120,
        scrollable: find.descendant(of: find.byKey(modelPanelKey), matching: find.byType(Scrollable)).first,
      );
      await w.tap(chip);
    }

    await chip('4,096 px');
    expect(w.module.exports.side, 4096);
    expect(t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '4,096 px')).selected, isTrue);
    await chip('Transparent');
    expect(w.module.exports.isTransparent, isTrue);
    await chip('With background');
    expect(w.module.exports.isTransparent, isFalse);
    expect(w.c.canUndo, isFalse, reason: 'nothing of the box changes');
  });

  test('only an export is given every pixel', () {
    final camera = ModelCamera(turn: ModelTurn.top, center: (x: 0, y: 0, z: 0), span: 1, width: 1024, height: 768);
    expect(framePixels(camera, 4, moving: false, isFullSize: true), (4096, 3072));
    final (width, height) = framePixels(camera, 4, moving: false);
    expect(width * height, lessThanOrEqualTo(mostPixels));
  });
}

List<int> _rgb(Color color) => [
  for (final v in [color.r, color.g, color.b]) (v * 255).round(),
];

ModelLimits _limits({required int held, required int all}) => ModelLimits(
  stlBytes: ModelLimits.desktop.stlBytes,
  threeMfBytes: ModelLimits.desktop.threeMfBytes,
  partBytes: ModelLimits.desktop.partBytes,
  unpackedBytes: ModelLimits.desktop.unpackedBytes,
  triangles: ModelLimits.desktop.triangles,
  vertices: ModelLimits.desktop.vertices,
  heldBytes: held,
  allHeldBytes: all,
);
