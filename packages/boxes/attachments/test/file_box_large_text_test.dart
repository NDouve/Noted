// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  for (final (scale, height, shown) in [(1.0, 64.0, true), (2.0, 64.0, false), (2.0, 100.0, true)]) {
    testWidgets('a file box $height high with text at $scale never overflows', (t) async {
      final bytes = utf8.encode('%PDF-1.4');
      final data = {
        'file': {
          'name': 'offer.pdf',
          'type': 'application/pdf',
          'size': bytes.length,
          'hash': contentHash(bytes),
          'data': base64.encode(bytes),
        },
      };
      final page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(
        BoxRecord.create(
          id: 'f',
          typeId: FileCodec.id,
          dataVersion: 1,
          bounds: Bounds(40, 40, 280, height),
          data: RawJson.encode(data),
          snapshotText: '',
          rev: 'r',
        ),
      );
      final c = CanvasController(page, ModuleRegistry()..register(const FileModule()));
      addTearDown(c.dispose);
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          home: MediaQuery.withClampedTextScaling(
            minScaleFactor: scale,
            maxScaleFactor: scale,
            child: Scaffold(body: PageCanvas(controller: c)),
          ),
        ),
      );
      await t.pump();
      expect(t.takeException(), isNull);
      expect(find.byKey(const ValueKey('file-box-name')), findsOneWidget);
      expect(find.byKey(const ValueKey('file-box-size')), shown ? findsOneWidget : findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
}
