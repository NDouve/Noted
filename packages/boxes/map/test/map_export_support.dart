// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the tests of a map's export share: the host's picture of the view, and
/// an export that can be held while it is drawn.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_ui_support.dart';

/// What the host draws of a box for its export: the module's read-only view,
/// offscreen, in the light theme on white, out of view in the app's overlay.
Future<Uint8List> hostPicture(
  WidgetTester t,
  MapModule module,
  MapData data,
  Size size,
) async {
  if (find.byType(Overlay).evaluate().isEmpty) {
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
  }
  final key = GlobalKey();
  final entry = OverlayEntry(
    builder: (context) => Positioned(
      left: -size.width - 200,
      top: 0,
      width: size.width,
      height: size.height,
      child: Theme(
        data: notedThemeData(Brightness.light),
        child: RepaintBoundary(
          key: key,
          child: ColoredBox(
            color: Colors.white,
            child: Material(
              type: MaterialType.transparency,
              child: Builder(
                builder: (context) => module.hostBuild(
                  context,
                  BoxBinding(
                    boxId: '0123456789abcdef',
                    data: data,
                    bounds: Offset.zero & size,
                    readOnly: true,
                    autoHeight: false,
                    autofocus: false,
                    commit: (_) {},
                    requestBounds: (_) {},
                    offscreen: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  t.state<OverlayState>(find.byType(Overlay).first).insert(entry);
  await t.pump();
  await t.pump();
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final png = (await t.runAsync(() async {
    final image = await boundary.toImage(
      pixelRatio: exportRasterSize(size, 2).scale,
    );
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return bytes!.buffer.asUint8List();
  }))!;
  entry.remove();
  entry.dispose();
  await t.pump();
  return png;
}

/// Holds [bytes] against the golden [name]; a file is read outside fake time.
Future<void> matchesPicture(WidgetTester t, Uint8List bytes, String name) => t
    .runAsync(() => expectLater(bytes, matchesGoldenFile('goldens/$name.png')));

/// Runs [module]'s export of [data] as [format]. [whileHeld] runs when the
/// host's picture is asked for, before it is drawn.
Future<ExportedFile?> exportOf(
  WidgetTester t,
  MapModule module,
  MapData data, {
  ExportFormat format = ExportFormat.png,
  MapFolder? folder,
  Size size = newMapBoxSize,
  Future<void> Function()? whileHeld,
  bool hasNoView = false,
}) async {
  final asked = Completer<void>(), answer = Completer<Uint8List?>();
  ExportedFile? file;
  Object? error;
  var isDone = false;
  unawaited(
    module
        .export(
          data,
          format,
          ExportContext(
            attachments: folder,
            size: size,
            viewRenderer: () {
              asked.complete();
              return answer.future;
            },
          ),
        )
        .then(
          (value) => file = value,
          onError: (Object e) {
            error = e;
            return null;
          },
        )
        .whenComplete(() => isDone = true),
  );
  for (var i = 0; i < 100 && !isDone; i++) {
    await t.pump(const Duration(milliseconds: 1));
    if (asked.isCompleted && !answer.isCompleted) {
      await whileHeld?.call();
      answer.complete(
        hasNoView ? null : await hostPicture(t, module, data, size),
      );
    }
  }
  expect(isDone, isTrue, reason: 'the export didn\'t end');
  if (error != null) throw error!;
  return file;
}
