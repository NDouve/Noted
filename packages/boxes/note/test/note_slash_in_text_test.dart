// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A "/" in an address is text. The menu it opened typed the keys that
// came next into the note itself: before the letters still on their way through
// the platform's text input, and without the shortcuts (no link was made).

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

/// Types as Linux does: a key goes to the app first, and if nothing there takes
/// it, its letter comes through the text input, [behind] keys later.
Future<void> _type(WidgetTester t, String text, {int behind = 0}) async {
  final engine = LateEngine(t);
  final coming = <String>[];
  for (final ch in text.split('')) {
    if (!await t.sendKeyEvent(LogicalKeyboardKey.keyA, character: ch)) coming.add(ch);
    if (coming.length > behind) await engine.type(coming.removeAt(0));
    await t.pump(const Duration(milliseconds: 18));
    engine.read();
  }
  for (final ch in coming) {
    await engine.type(ch);
    engine.read();
  }
  await t.pump(const Duration(milliseconds: 18));
}

void main() {
  for (final behind in [0, 1, 3]) {
    testWidgets('a typed link is made and nothing after it is swapped, $behind keys behind', (t) async {
      final p = NotePage(t);
      await p.pumpLines(['']);
      final e = await p.edit();
      await _type(t, '[link](http://x.y) quick brown', behind: behind);
      final delta = e.document.root.children.single.delta!;
      expect(delta.toPlainText(), 'link quick brown');
      expect((delta.first as TextInsert).text, 'link');
      expect(delta.first.attributes, {'href': 'http://x.y'});
      expect(debugSlashMenuService, isNull);
    }, variant: onWindows);
  }

  for (final (before, opens) in [
    ('', true),
    ('word ', true),
    ('word', true),
    ('http:', false),
    ('http:/', false),
    ('see http://x.y/a', false),
    ('http://x.y ', true),
    ('[a](docs', false),
  ]) {
    testWidgets('"/" after "$before" ${opens ? 'opens' : 'does not open'} the menu', (t) async {
      final p = NotePage(t);
      await p.pumpLines([before]);
      final e = await p.edit([0], before.length);
      await _type(t, '/');
      await p.frames();
      expect(debugSlashMenuService, opens ? isNotNull : isNull);
      expect(e.document.root.children.single.delta!.toPlainText(), '$before/');
      debugSlashMenuService?.dismiss();
      await p.frames();
    }, variant: onWindows);
  }
}
