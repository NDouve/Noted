// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The view the user turned belongs to the file it was turned on.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/src/ui/model_viewport.dart';

import 'model_ui_support.dart';

void main() {
  late ModelFolder folder;
  late ModelData first, second;
  setUp(() {
    folder = ModelFolder();
    first = modelData(folder, rackStl());
    second = modelData(folder, partsStl());
  });

  Future<ModelWorld> open(WidgetTester t) async {
    final w = ModelWorld(t, folder: folder, data: first);
    await w.pump();
    await w.select();
    return w;
  }

  Future<ModelPlace> turn(ModelWorld w, double by) async {
    w.control.viewport
      ..turnBy(by, 10)
      ..zoomBy(2);
    await w.settle();
    return w.control.viewport.place!;
  }

  Future<void> put(ModelWorld w, ModelData data) async {
    expect(w.c.editBox(w.id, data, undo: ModelSwap(before: w.saved, after: data)), isNotNull);
    await w.settle();
    expect(w.control.hasModel, isTrue);
  }

  testWidgets('another file in Focus view starts fitted, and undo back to the first finds its view', (t) async {
    final w = await open(t);
    await w.enter();
    final turned = await turn(w, 40);
    await put(w, second);
    expect(w.control.viewport.place, isNull);
    final other = await turn(w, -25);
    w.c.undo();
    await w.settle();
    expect(w.control.viewport.place, turned);
    w.c.redo();
    await w.settle();
    expect(w.control.viewport.place, other, reason: 'each file has its own');
  });

  testWidgets('another file that came while Focus view was left is fitted when it opens', (t) async {
    final w = await open(t);
    await w.enter();
    final turned = await turn(w, 40);
    await w.leave();
    await w.outsideData(second);
    await w.enter();
    expect(w.control.viewport.place, isNull);
    await w.outsideData(first);
    expect(w.control.viewport.place, turned);
  });

  testWidgets('another file on the page starts fitted', (t) async {
    final w = await open(t);
    await turn(w, 40);
    await w.outsideData(second);
    expect(w.control.hasModel, isTrue);
    expect(w.control.viewport.place, isNull);
  });

  testWidgets('the same file stored another way keeps its view', (t) async {
    final w = await open(t);
    await w.enter();
    final turned = await turn(w, 40);
    final embedded = {...first.file!, 'data': base64Encode(rackStl())}..remove('file');
    await put(w, ModelData.read({...first.json, 'file': embedded}));
    expect(w.control.viewport.place, turned);
    await w.leave();
    await w.enter();
    expect(w.control.viewport.place, turned);
  });
}
