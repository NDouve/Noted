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
  });
}
