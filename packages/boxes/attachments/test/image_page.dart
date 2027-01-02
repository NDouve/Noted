// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart' show Brightness, MaterialApp, Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// The registry the attachment box tests use.
ModuleRegistry attachmentModules() => ModuleRegistry()
  ..register(const ImageModule())
  ..register(const FileModule(), isDefault: true);

/// A page of [nodes].
NotedPage pageOf(List<CanvasNode> nodes) {
  var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
  for (final n in nodes) {
    page = page.insertNode(n);
  }
  return page;
}

/// A box of [codec]'s type holding the stored [json], as a page file could.
BoxRecord recordOf(BoxCodec<Object?> codec, Object? json, {String id = 'b', String rev = 'r-1', String snapshot = ''}) =>
    BoxRecord.create(
      id: id,
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: const Bounds(40, 40, 120, 148),
      data: RawJson.encode(json),
      snapshotText: snapshot,
      rev: rev,
    ).withFixedHeight(true);

/// An image box holding [ref].
BoxRecord imageRecord(AttachmentRef ref, {String alt = 'A', String rev = 'r-1', String id = 'img'}) {
  final data = ImageData(ref: ref, width: 4, height: 4, alt: alt);
  return recordOf(
    const ImageCodec(),
    const ImageCodec().encode(data),
    id: id,
    rev: rev,
    snapshot: const ImageCodec().snapshotText(data),
  );
}

/// Shows [c]'s page on a canvas of 1200 by 800.
Future<void> pumpPage(WidgetTester t, CanvasController c, AttachmentStore store) async {
  t.view.physicalSize = const Size(1200, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: notedThemeData(Brightness.light),
      home: Scaffold(body: PageCanvas(controller: c, attachments: store)),
    ),
  );
  await t.pump();
}

/// Lets real file reads and image decoding finish, then rebuilds. Each real
/// result is taken in by a pump, and a display copy takes about ten of them.
/// A fixed time, so without [until] only to see that something does not happen.
/// A test that expects something to appear names it in [until] (or waits with
/// [realUntil]): a busy machine can need longer than the fixed rounds, so they go
/// on until it is there (at most 20 seconds; the test's own check then says what
/// is missing).
Future<void> settleReal(WidgetTester t, {Finder? until}) async {
  final clock = Stopwatch()..start();
  for (var i = 0; i < 25 || (until != null && until.evaluate().isEmpty && clock.elapsed.inSeconds < 20); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump();
  }
}

/// Real time, with frames, until [done]. Fails after 20 s, saying [what] it
/// waited for.
Future<void> realUntil(WidgetTester t, bool Function() done, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump();
  }
}
