// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Typing in a flow box while another device's version of the page file is taken
// in, up to a page change: the text is in the page, or in a notice that stays.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/settle_saves.dart';
import 'support/shell_world.dart';

const _id = 'bf00000000000001';
const _codec = FlowCodec();

void main() {
  late ShellWorld w;
  late CanvasController c;
  late File file;

  BoxRecord live() => c.page.node(_id)! as BoxRecord;
  String title(BoxRecord r) => _codec.decode(r.data!.decode(), 1).itemsById['a']!.title;

  // Types [text] in [cell] of the item 'a' of a flow that is saved.
  Future<void> typing(WidgetTester t, String cell, String text) async {
    w = await ShellWorld.open(t);
    c = w.nb.current!;
    c.insertBox(
      commitBox(
        createBox(_codec, const Bounds(20, 20, 1000, 400)),
        _codec,
        FlowData(
          top: const {'view': 'timeline', 'zoom': 'day'},
          statuses: FlowData.defaultStatuses(),
          items: [
            FlowItem(const {'id': 'a', 'title': 'Design', 'status': 'doing', 'start': '2026-12-01', 'end': '2026-12-05', 'order': 'a'}),
            FlowItem(const {'id': 'b', 'title': 'Build', 'status': 'todo', 'order': 'b'}),
          ],
        ),
      ).withId(_id),
    );
    await w.settle(t);
    await settleSaves(t, w.nb);
    file = File('${w.dir.path}/pages/${w.first}.canvas');
    final at = t.getCenter(find.byKey(ValueKey('flow-cell-a-$cell')));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(at);
    await t.pump(const Duration(milliseconds: 400));
    await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), text);
    await t.pump();
  }

  // Another device's version of the file, taken in with no frame after it.
  Future<void> change(WidgetTester t, void Function(List<Object?> items) edit) async {
    final was = c.page;
    await t.runAsync(() async {
      final page = readPage(await file.readAsString());
      final box = page.node(_id)! as BoxRecord;
      final json = jsonDecode(box.data!.text) as Map<String, Object?>;
      edit(json['items']! as List<Object?>);
      await file.writeAsString(writePage(page.replaceNode(commitBox(box, _codec, _codec.decode(json, 1)))));
    });
    // The check runs on the test's clock and real IO in turn, so neither
    // `realIoUntil` nor a pump, which would show the change, can wait for it.
    unawaited(w.nb.checkFile(file.path));
    final end = DateTime.now().add(const Duration(seconds: 10) * realIoScale);
    while (identical(c.page, was)) {
      if (DateTime.now().isAfter(end)) fail('timed out waiting for the change to be taken in');
      await t.runAsync(() => realIoPause(2));
      await t.idle();
    }
  }

  Future<void> openSecond(WidgetTester t) async {
    unawaited(w.nb.open(w.second));
    for (var i = 0; i < 50 && w.nb.currentId != w.second; i++) {
      await w.settle(t);
    }
    expect(w.nb.currentId, w.second);
    await w.settle(t);
  }

  for (final framed in [false, true]) {
    testWidgets('a title typed over another device\'s: both are in the file after a page change${framed ? ', a frame later' : ''}', (t) async {
      await typing(t, 'title', 'Typed');
      await change(t, (items) => (items.first! as Map)['title'] = 'Theirs');
      if (framed) await w.settle(t);
      c.commitOpenEditors();
      final conflicts = framed ? 0 : 1; // seen first, theirs is what was typed over
      expect((title(live()), live().conflicts.length), ('Typed', conflicts));
      await w.settle(t);
      c.undo();
      expect((title(live()), live().isConflicted), ('Theirs', false));
      c.redo();
      expect((title(live()), live().conflicts.length), ('Typed', conflicts));
      await openSecond(t);
      await settleSaves(t, w.nb);
      await t.runAsync(() async => expect(title(readPage(await file.readAsString()).node(_id)! as BoxRecord), 'Typed'));
      await w.close(t);
    });
  }

  for (final (deleted, framed) in [(false, false), (true, false), (false, true), (true, true)]) {
    testWidgets('a date that can\'t be saved${deleted ? ', of an item deleted elsewhere' : ''}, at a page change${framed ? ' a frame later' : ''}: the notice has it', (t) async {
      await typing(t, 'end', 'not a date');
      await change(t, (items) => deleted ? items.removeAt(0) : (items.first! as Map)['title'] = 'Theirs');
      if (framed) await w.settle(t);
      await openSecond(t);
      expect(find.byKey(const ValueKey('typed-text-notice')), findsOneWidget);
      expect(find.text('not a date'), findsOneWidget);
      await t.pump(const Duration(minutes: 5));
      expect(find.text('not a date'), findsOneWidget);
      await settleSaves(t, w.nb);
      await w.close(t);
    });
  }
}
