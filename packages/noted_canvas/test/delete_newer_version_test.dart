// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A box that sync replaced by one of a newer data version is unsupported here:
// nothing on this device removes or rewrites it (invariant 2, 0035).

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'context_menu_world.dart';

const _type = 'test.text';
const _unreadable = '{"at":5,"variant":{"text":"only here"}}';

BoxRecord _newer(BoxRecord b) => b.withContent(
  data: const RawJson.trusted('{"later":[1, 2]}'),
  dataVersion: 2,
  snapshotText: 'from a newer Noted',
  newRev: 'r-newer',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final box = tbox('a', _type, const Bounds(100, 100, 300, 160), 'alpha');
  CanvasController open(NotedPage page) {
    final c = CanvasController(page, ModuleRegistry()..register(const TModule(_type), isDefault: true));
    addTearDown(c.dispose);
    return c;
  }

  test('a selected box replaced by a newer version: Delete is off and does nothing', () {
    final c = open(tpage([box]))..select('a');
    final newer = _newer(box);
    c.applyExternal(tpage([newer]));
    expect(c.selectedId, 'a', reason: 'the selection survives');
    expect(c.modules.codecs.resolve(newer), isA<UnsupportedBox>());
    c.delete('a');
    expect(c.page.node('a')?.toRaw(), newer.toRaw());
    expect(c.canDelete('a'), isFalse);
  });

  test('of a type the page disallows it can still be deleted (0166)', () {
    final c = open(tpage([_newer(box)]))..disallowedTypes = {_type};
    expect(c.canDelete('a'), isTrue);
    c.delete('a');
    expect(c.page.node('a'), isNull);
  });

  testWidgets('the Delete key keeps it, byte for byte', (t) async {
    final w = World(t);
    await w.pump(nodes: [box]);
    w.c.select('a');
    await t.pump();
    final newer = _newer(box);
    w.c.applyExternal(w.c.page.replaceNode(newer));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.pump();
    expect(w.c.page.node('a')?.toRaw(), newer.toRaw());
  });

  testWidgets('Backspace, the command, the menu and a multiple selection keep it; its frame says why', (t) async {
    final w = World(t);
    final other = tbox('b', _type, const Bounds(500, 100, 200, 100), 'beta');
    await w.pump(nodes: [box, other]);
    w.c.select('a');
    await t.pump();
    final newer = _newer(box);
    w.c.applyExternal(w.c.page.replaceNode(newer));
    await t.pump();
    expect(find.text('Editable on other devices'), findsOneWidget);
    expect(w.state.commands[CanvasCommands.delete]!.enabled, isFalse);
    await w.state.commands[CanvasCommands.delete]!.run();
    await t.sendKeyEvent(LogicalKeyboardKey.backspace);
    await w.rightClick(w.at(const Offset(120, 120)));
    expect(w.enabled(CanvasCommands.delete), isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    w.c
      ..select('b')
      ..toggleMulti('a');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.pump();
    expect(w.c.page.node('a')?.toRaw(), newer.toRaw());
    expect(w.c.page.node('b'), isNotNull);
  });

  test('Redo of its deletion, and leaving its emptied editor, keep it', () {
    final empty = tbox('a', _type, const Bounds(100, 100, 300, 160), '');
    final newer = _newer(empty);
    final c = open(tpage([empty]))
      ..delete('a')
      ..undo()
      ..applyExternal(tpage([newer]))
      ..redo();
    expect(c.page.node('a')?.toRaw(), newer.toRaw());
    final d = open(tpage([empty]))
      ..setEditing('a', true)
      ..applyExternal(tpage([newer]))
      ..setEditing('a', false);
    expect(d.page.node('a')?.toRaw(), newer.toRaw());
  });

  test('Undo of adding a box since replaced by a newer version keeps it', () {
    final c = open(tpage([]));
    final id = c.createBoxAt(const Bounds(10, 10, 100, 40)).id;
    final newer = _newer(c.page.node(id)! as BoxRecord);
    c.applyExternal(tpage([newer]));
    c.undo();
    expect(c.page.node(id)?.toRaw(), newer.toRaw());
  });

  test('a draft in a box deleted elsewhere keeps the box\'s unreadable recorded version (t1-storage V-7)', () {
    final fields = box.fields.set('noted', box.noted.set('conflicts', const RawJson.trusted('[$_unreadable]')).toRaw());
    final held = BoxRecord.tryRead(fields, fields.toRaw())!;
    final c = open(tpage([held]));
    c.addEditorCommit(() => c.commit('a', 'typed'), boxId: 'a');
    c.applyExternal(tpage([]));
    final now = c.page.node('a')! as BoxRecord;
    expect(now.data!.decode(), 'typed');
    expect(writePage(c.page), contains(_unreadable));
    expect(now.noted['conflicts']!.text, startsWith('[$_unreadable,'), reason: 'as written');
    expect(now.conflicts.single.deleted, isTrue, reason: 'the deletion can still be chosen');
  });

  test('a draft in a box deleted elsewhere whose recorded versions are no list: the deletion shows, the box as stored is recorded', () {
    final fields = box.fields.set('noted', box.noted.set('conflicts', const RawJson.trusted('{"v":2}')).toRaw());
    final held = BoxRecord.tryRead(fields, fields.toRaw())!;
    final c = open(tpage([held]));
    c.addEditorCommit(() => c.commit('a', 'typed'), boxId: 'a');
    c.applyExternal(tpage([]));
    final now = readPage(writePage(c.page)).node('a')! as BoxRecord;
    expect(now.data!.decode(), 'typed');
    expect(now.conflicts.where((k) => k.deleted), hasLength(1), reason: 'the deletion is not lost');
    expect(now.conflicts.singleWhere((k) => !k.deleted).node, held.toRaw(), reason: 'its field is as stored');
  });

  test('a draft in a box the outside page disallows but keeps gets no recorded version when another box loses one', () {
    BoxRecord held(BoxRecord b, String records) {
      final fields = b.fields.set('noted', b.noted.set('conflicts', RawJson.trusted(records)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    final kept = held(tbox('b', 'test.other', const Bounds(500, 100, 200, 100), 'beta'), '{"v":2}');
    final page = tpage([held(box, '[$_unreadable]'), kept]);
    final c = CanvasController(page, ModuleRegistry()
      ..register(const TModule(_type), isDefault: true)
      ..register(const TModule('test.other')));
    addTearDown(c.dispose);
    c
      ..addEditorCommit(() => c.commit('a', 'typed'), boxId: 'a')
      ..addEditorCommit(() => c.commit('b', 'typed too'), boxId: 'b');
    final theirs = tpage([kept]);
    c.applyExternal(theirs.withMeta(theirs.meta.withBoxType('test.other', false)));
    expect(writePage(c.page), contains(_unreadable), reason: 'set-up: the record of the deleted box');
    final now = c.page.node('b')! as BoxRecord;
    expect(now.data!.decode(), 'typed too');
    expect(now.noted['conflicts']!.text, '{"v":2}', reason: 'nothing of it was deleted');
  });
  test('the same with records nested to the limit of the reader: the page still reads, the edit and the records stay', () {
    final deep = '{"v":${'[' * 506}${']' * 506}}';
    final fields = box.fields.set('noted', box.noted.set('conflicts', RawJson.trusted(deep)).toRaw());
    final page = tpage([BoxRecord.tryRead(fields, fields.toRaw())!]);
    expect(pageReadProblem(page), isNull);
    final c = open(page);
    c.addEditorCommit(() => c.commit('a', 'typed'), boxId: 'a');
    c.applyExternal(tpage([]));
    final now = readPage(writePage(c.page)).node('a')! as BoxRecord;
    expect(now.data!.decode(), 'typed');
    expect(now.noted['conflicts']!.text, deep);
  });
}
