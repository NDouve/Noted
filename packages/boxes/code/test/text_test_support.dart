// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:re_editor/re_editor.dart';

import 'fake_store.dart';

const textCodec = TextFileCodec();

Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));

/// A ref to [text] stored in [store] under [name], as Insert → Text file makes.
Future<AttachmentRef> storeText(FakeStore store, String text, {String name = 'a.txt'}) =>
    storeIncoming(IncomingFile(name, bytesOf(text)), store);

/// A page canvas with one text file box, opened for editing.
final class TextHarness {
  TextHarness._(this.c, this.id, this.store, this.module);

  final CanvasController c;
  final String id;
  final FakeStore store;
  final TextFileModule module;

  /// The canvas's device name, and (by default) this install's id.
  static const device = 'device-a';

  static Future<TextHarness> pump(
    WidgetTester t, {
    required FakeStore store,
    required TextFileData data,
    String? deviceName = device,
    String? owner = device,
    bool settle = true,
    Set<String> disallowed = const {},
    Map<String, Object?>? raw,
  }) async {
    t.view.physicalSize = const Size(1000, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final module = TextFileModule(draftOwner: () => owner);
    // [raw]: the box's data JSON as another writer may have left it.
    final box = raw == null
        ? commitBox(createBox(textCodec, const Bounds(40, 40, 520, 320)), textCodec, data)
        : BoxRecord.create(
            id: 'raw0000000000001',
            typeId: TextFileCodec.id,
            dataVersion: 1,
            bounds: const Bounds(40, 40, 520, 320),
            data: RawJson.encode(raw),
            snapshotText: '',
            rev: 'r1',
          );
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(module),
      deviceName: deviceName,
    );
    c.disallowedTypes = disallowed;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(controller: c, attachments: store, disallowedTypes: disallowed),
        ),
      ),
    );
    final h = TextHarness._(c, box.id, store, module);
    if (settle) await h.settle(t);
    return h;
  }

  /// Lets reads and saves finish.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump();
    }
  }

  TextFileData get saved => textCodec.decode((c.page.node(id)! as BoxRecord).data!.decode(), 1);

  CodeLineEditingController controllerIn(WidgetTester t) => t.widget<CodeEditor>(find.byType(CodeEditor)).controller!;

  Future<void> focusEditor(WidgetTester t) async {
    await t.tap(find.byType(CodeEditor));
    await t.pump();
  }

  Future<void> type(WidgetTester t, String text) async {
    controllerIn(t).replaceSelection(text);
    await t.pump();
  }

  Future<void> blur(WidgetTester t) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    await settle(t);
  }
}

/// A new text file box's data for [text] in [store].
Future<TextFileData> textData(FakeStore store, String text, {String name = 'a.txt', String? draft, String? draftBy}) async {
  final ref = await storeText(store, text, name: name);
  return TextFileData(file: ref, preview: textFilePreview(text), draft: draft, draftBy: draftBy);
}
