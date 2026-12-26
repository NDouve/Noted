// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The module beside its widgets: what it keeps of a box away from the screen.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'model_ui_support.dart';

void main() {
  final module = ModelModule();

  test('a template box keeps its proportions within limits', () {
    final folder = ModelFolder(), data = modelData(folder, rackStl());
    expect(module.templateSize(data, const Size(480, 360)), const Size(480, 360));
    expect(module.templateSize(data, const Size(1920, 1440)), const Size(960, 720));
    expect(module.templateSize(data, const Size(100, 90)), const Size(240, 180));
    expect(module.templateSize(ModelData.empty(), const Size(480, 360)), isNull);
  });

  test('its file is embedded and moved back with the same bytes', () async {
    final folder = ModelFolder(), bytes = rackStl(), data = modelData(folder, bytes);
    final embedded = await module.convertAttachments(data, AttachmentStorage.embedded, folder, []);
    expect(base64Decode(embedded!.file!['data']! as String), bytes);
    expect(embedded.file!.containsKey('file'), isFalse);
    expect(await module.convertAttachments(ModelData.empty(), AttachmentStorage.embedded, folder, []), isNull);
  });

  test('a copy and another device see equal data, and the picture beside it', () {
    final folder = ModelFolder(), data = modelData(folder, rackStl());
    final box = commitBox(createBox(module.codec, const Bounds(0, 0, 480, 360)), module.codec, data);
    expect(box.picture, base64Encode(data.pictureBytes!));
    final page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box);
    final copy = BoxRecord.unsealedCopy(box, newId: 'other');
    expect(copy.data, box.data);
    expect(page.nodes.single, box);
    expect(module.codec.decode(box.data!.decode(), 1), data);
  });

  testWidgets('with the module off the saved picture shows and the box is as it was', (t) async {
    final folder = ModelFolder(), data = modelData(folder, rackStl());
    final box = commitBox(createBox(module.codec, const Bounds(40, 40, 480, 360)), module.codec, data);
    final controller = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module, isDefault: true),
    )..disallowedTypes = {ModelCodec.id};
    addTearDown(controller.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(controller: controller, disallowedTypes: const {ModelCodec.id}, attachments: folder),
        ),
      ),
    );
    await t.pump();
    expect(find.byType(ModelBoxView), findsNothing);
    expect(find.byType(Image), findsOneWidget);
    expect(identical(controller.page.nodes.single, box), isTrue);
    expect(folder.asked, isEmpty);
  });

  test('the caps follow the kind of device', () {
    expect(modelLimitsFor(TargetPlatform.android).triangles, 500000);
    expect(modelLimitsFor(TargetPlatform.iOS).triangles, 500000);
    expect(modelLimitsFor(TargetPlatform.windows).triangles, 2000000);
  });
}
