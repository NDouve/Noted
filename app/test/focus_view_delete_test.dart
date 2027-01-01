// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Delete and Backspace in Focus view never remove the box shown, for the app's
// own box types and both toolbar layouts. Its context menu still does.

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart' show shellNote;
import 'support/spy_modules.dart' show spyStroke;

const _at = Bounds(100, 100, 700, 400);

BoxRecord _box<D>(BoxCodec<D> codec, D data) =>
    commitBox(createBox(codec, _at), codec, data);

AttachmentRef _embedded(String name, Uint8List bytes) => AttachmentRef(
  name: name,
  size: bytes.length,
  hash: contentHash(bytes),
  bytes: bytes,
);

// One transparent pixel.
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

final Map<String, BoxRecord Function()> _boxes = {
  'note': () => shellNote('note', 'alpha', at: _at),
  'code': () => _box(const CodeCodec(), const CodeData(text: 'print(1)')),
  'text file': () => _box(
    const TextFileCodec(),
    TextFileData(
      file: _embedded('a.txt', utf8.encode('alpha')),
      preview: 'alpha',
    ),
  ),
  'flow': () => _box(
    const FlowCodec(),
    FlowData(
      top: const {'view': 'timeline', 'zoom': 'day'},
      statuses: FlowData.defaultStatuses(),
      groups: const [],
      items: [
        FlowItem(const {
          'id': 'a',
          'title': 'Design',
          'status': 'todo',
          'order': 'a',
        }),
      ],
      links: const [],
    ),
  ),
  'image': () => _box(
    const ImageCodec(),
    ImageData(ref: _embedded('a.png', _png), width: 1, height: 1),
  ),
  'drawing': () =>
      _box(const DrawingCodec(), DrawingData(strokes: [spyStroke('s', 40)])),
  'sheet': () => _box(
    const SheetCodec(),
    const SheetCodec().decode({
      'v': 1,
      'sheets': [
        {
          'id': 's1',
          'name': 'Sheet1',
          'rows': [
            [1, 2],
          ],
        },
      ],
    }, 1),
  ),
};

void main() {
  for (final toolbar in ToolbarStyle.values) {
    for (final MapEntry(key: name, value: make) in _boxes.entries) {
      testWidgets('$name, ${toolbar.name} toolbar', (t) async {
        t.view.physicalSize = const Size(1200, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final box = make();
        final id = box.id;
        final c = CanvasController(
          NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
              .insertNode(box),
          buildModules(),
        );
        final key = GlobalKey<PageCanvasState>();
        await t.pumpWidget(
          MaterialApp(
            theme: notedThemeData(Brightness.light, touch: false),
            home: Scaffold(
              body: ListenableBuilder(
                listenable: c,
                builder: (_, _) => PageCanvas(
                  key: key,
                  controller: c,
                  toolbar: toolbar.layout,
                ),
              ),
            ),
          ),
        );
        Future<void> frames() async {
          for (var i = 0; i < 4; i++) {
            await t.pump(const Duration(milliseconds: 50));
          }
        }

        Future<void> press(LogicalKeyboardKey k) async {
          await t.sendKeyEvent(k);
          await frames();
        }

        await frames();
        c.select(id);
        key.currentState!.focusCanvas();
        await frames();
        await press(LogicalKeyboardKey.f11);
        expect(c.focusViewId, id);
        key.currentState!.focusCanvas();
        await frames();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'PageCanvas');
        for (final k in [
          LogicalKeyboardKey.delete,
          LogicalKeyboardKey.backspace,
        ]) {
          await press(k);
          expect(
            (c.page.node(id) as BoxRecord?)?.data,
            box.data,
            reason: k.keyLabel,
          );
          expect(c.canUndo, isFalse, reason: k.keyLabel);
          expect(c.focusViewId, id, reason: k.keyLabel);
        }

        // After Focus view the key deletes it, as one step.
        await press(LogicalKeyboardKey.f11);
        expect(c.focusViewId, isNull);
        await press(LogicalKeyboardKey.delete);
        expect(c.page.node(id), isNull);
        c.undo();
        await frames();
        expect(c.page.node(id), isNotNull);

        // In Focus view the box's context menu still deletes it. A note opens
        // for typing there, with the text's own menu: the focus goes back first.
        expect(c.enterFocusView(id), isTrue);
        await frames();
        key.currentState!.focusCanvas();
        await frames();
        await t.tapAt(
          t.getCenter(find.byKey(PageCanvas.overlayKey)),
          buttons: kSecondaryMouseButton,
          kind: PointerDeviceKind.mouse,
        );
        await frames();
        final delete = find.byKey(const ValueKey('context-canvas.delete'));
        await t.ensureVisible(delete); // The Sheet box's menu is long.
        await frames();
        await t.tap(delete);
        await frames();
        expect(c.page.node(id), isNull);
        await t.pumpWidget(const SizedBox());
        c.dispose();
        await t.pump(const Duration(seconds: 1));
      });
    }
  }
}
