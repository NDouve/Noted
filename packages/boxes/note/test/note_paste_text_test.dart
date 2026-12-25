// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Plain text pasted into a note: its line breaks, and what becomes a link.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_support.dart';

void main() {
  Future<NotePage> pasted(WidgetTester t, String text, {bool plain = false}) async {
    final p = NotePage(t);
    await p.pumpLines(['start ']);
    await p.edit([0], 6);
    if (plain) {
      AppFlowyClipboard.mockSetData(AppFlowyClipboardData(text: text));
      addTearDown(() => AppFlowyClipboard.mockSetData(null));
      await p.key(LogicalKeyboardKey.keyV, ctrl: true, shift: true);
    } else {
      await p.paste(text);
    }
    return p;
  }

  List<String?> lines(NotePage p) => [for (final n in p.blocks) n.delta?.toPlainText()];

  List<Object?> links(NotePage p) => [
    for (final n in p.blocks)
      for (final op in n.delta!)
        if (op.attributes?['href'] != null) op.attributes!['href'],
  ];

  for (final (name, end) in [('Windows', '\r\n'), ('old Mac', '\r'), ('Unix', '\n')]) {
    for (final plain in [false, true]) {
      testWidgets('$name line ends paste as lines, nothing left of them (${plain ? 'as text' : 'Ctrl+V'})', (t) async {
        final p = await pasted(t, 'one${end}two${end}${end}three', plain: plain);
        expect(lines(p), ['start one', 'two', '', 'three']);
        expect(p.stored, isNot(contains(r'\r')));
      }, variant: onWindows);
    }
  }

  testWidgets('one pasted line keeps its spaces', (t) async {
    final p = await pasted(t, ' a b ');
    expect(lines(p), ['start  a b ']);
  }, variant: onWindows);

  testWidgets('numbers paste as text, not as phone links', (t) async {
    final p = await pasted(t, '2026\n1199\n+44 20 7946 0958\n12-05-2026');
    expect(lines(p), ['start 2026', '1199', '+44 20 7946 0958', '12-05-2026']);
    expect(links(p), isEmpty);
  }, variant: onWindows);

  testWidgets('a pasted web address is still a link, without its line end', (t) async {
    final p = await pasted(t, 'see https://example.com/a?b=1\r\nhttp://example.org\r\n12');
    expect(lines(p), ['start see https://example.com/a?b=1', 'http://example.org', '12']);
    expect(links(p), ['https://example.com/a?b=1', 'http://example.org']);
  }, variant: onWindows);
}
