// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:re_editor/re_editor.dart';

import 'code_test_support.dart';

void main() {
  codeTest('a code block inserted while the canvas has the keyboard takes the caret', (t) async {
    final h = await CodeHarness.pump(t);
    insertCodeBlock(h.c, const Offset(700, 500));
    await t.pump();
    await t.pump();
    final added = h.c.page.nodes.last;
    expect(added.id, isNot(h.id));
    expect(h.c.selectedId, added.id);
    expect(h.c.editingId, added.id, reason: 'typing right after the insert goes into the block');
    expect(t.widgetList<CodeEditor>(find.byType(CodeEditor)).last.focusNode!.hasFocus, isTrue);
  });
}
