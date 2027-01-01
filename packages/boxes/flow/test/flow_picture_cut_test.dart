// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A flow's picture shows what its view shows; the export says when that isn't
// the whole flow.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

void main() {
  final module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);

  /// What the PNG export of [data] at [size] says.
  Future<String?> notice(WidgetTester t, FlowData data, Size size) async {
    t.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final file = await module.export(
      data,
      ExportFormat.png,
      ExportContext(
        size: size,
        viewRenderer: () async {
          await t.pumpWidget(
            MaterialApp(
              home: Material(
                child: Builder(
                  builder: (context) => module.buildView(context, FakeFlowBox(data, readOnly: true, offscreen: true)),
                ),
              ),
            ),
          );
          return Uint8List(1);
        },
      ),
    );
    return file!.notice;
  }

  for (final view in ['timeline', 'flow', 'org', 'roadmap']) {
    testWidgets('$view: only a picture that leaves something out says so', (t) async {
      final data = sampleFlow().withTop({'view': view});
      expect(await notice(t, data, const Size(2400, 1200)), isNull);
      expect(await notice(t, data, const Size(700, 110)), 'The picture shows only the part of the flow that is in view.');
      expect(await notice(t, data, const Size(2400, 1200)), isNull, reason: 'each export anew');
    });
  }
}
