// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Paste in Focus view: files and pictures on the clipboard become photos of the
// box, and a text field keeps its own paste.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photos_controls.dart';
import 'package:noted_box_photos/src/ui/photos_detail_controls.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

Future<PhotosWorld> _open(WidgetTester t, {bool details = false, bool enter = true}) async {
  final w = PhotosWorld(
    t,
    boxOf(
      photos: [
        photo(
          'one',
          date: '2026-05-01',
          marks: [
            mark('pin', 'pin', [
              [100, 100],
            ]),
          ],
        ),
      ],
    ),
    details: details,
    store: MemoryStore(),
  );
  await w.pump();
  if (enter) await w.enter();
  return w;
}

/// A picture and the text `wall` are on the clipboard. Gives how often the
/// picture was asked for.
int Function() _clipboard(WidgetTester t) {
  final picture = pngOf(40, 30, (x, y) => const Color(0xFF336699));
  var reads = 0;
  FileClipboard.read = () async {
    reads++;
    return [IncomingFile('clipboard.png', picture)];
  };
  addTearDown(() => FileClipboard.read = () async => const []);
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async => switch (call.method) {
      'Clipboard.getData' => {'text': 'wall'},
      'Clipboard.hasStrings' => {'value': true},
      _ => null,
    },
  );
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return () => reads;
}

Future<void> _paste(PhotosWorld w) async {
  final command = defaultTargetPlatform == TargetPlatform.macOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;
  await w.t.sendKeyDownEvent(command);
  await w.t.sendKeyEvent(LogicalKeyboardKey.keyV);
  await w.t.sendKeyUpEvent(command);
  await w.settle();
}

/// The photo is hashed and decoded in real time.
Future<void> _added(PhotosWorld w) async {
  for (var i = 0; _photos(w) < 2; i++) {
    expect(i, lessThan(1000), reason: 'the picture is added');
    await w.t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await w.t.pump();
  }
}

int _photos(PhotosWorld w) => w.saved.photos.length;

String _textOf(WidgetTester t, Key key) =>
    t.widget<EditableText>(find.descendant(of: find.byKey(key), matching: find.byType(EditableText))).controller.text;

void main() {
  testWidgets('Ctrl+V on the photo adds the clipboard\'s picture to the box', (t) async {
    final w = await _open(t);
    _clipboard(t);
    final boxes = w.c.page.nodes.length;
    expect(w.hasFocus, isTrue);
    await _paste(w);
    await _added(w);
    expect((_photos(w), w.c.page.nodes.length, w.c.focusViewId), (2, boxes, w.id));
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('Ctrl+V beside the photo, on a tab of the details, adds it too', (t) async {
    final w = await _open(t, details: true);
    _clipboard(t);
    Focus.of(t.element(find.text(PhotosDetailsTab.marks.label))).requestFocus();
    await w.settle();
    expect(w.hasFocus, isFalse);
    await _paste(w);
    await _added(w);
    expect(_photos(w), 2);
  });

  testWidgets('the field over the photo keeps its own paste', (t) async {
    final w = await _open(t);
    final reads = _clipboard(t);
    w.active.select(['pin']);
    w.active.editSelection();
    await w.settle();
    await _paste(w);
    expect((reads(), _textOf(t, photosTextKey)), (0, 'wall'));
  });

  testWidgets('a field of the details keeps its own paste', (t) async {
    final w = await _open(t, details: true);
    final reads = _clipboard(t);
    final caption = find.byKey(photosFieldKey('caption'));
    await t.ensureVisible(caption);
    await t.tap(caption);
    await w.settle();
    await _paste(w);
    expect((reads(), _textOf(t, photosFieldKey('caption'))), (0, 'wall'));
  });

  testWidgets('on the page Ctrl+V with the box selected is the canvas\'s', (t) async {
    final w = await _open(t, enter: false);
    final reads = _clipboard(t);
    w.c.select(w.id);
    await w.settle();
    await _paste(w);
    // Read once, by the canvas, and not by the box.
    expect((reads(), _photos(w)), (1, 1));
  });
}
