// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A code block in Focus view keeps its editor, caret and typing session.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:re_editor/re_editor.dart';

import 'code_test_support.dart';

void main() {
  codeTest('the editor and its session go on through Focus view, as one Undo', (t) async {
    final h = await CodeHarness.pump(t, data: const CodeData(text: 'int a;'));
    await h.focusEditor(t);
    h.controllerIn(t).selection = const CodeLineSelection.collapsed(index: 0, offset: 3);
    await h.type(t, 'X');
    final state = h.editor(t);
    final ctl = h.controllerIn(t);
    final page = h.c.page;
    expect(h.c.enterFocusView(h.id), isTrue);
    await t.pump();
    await t.pump();
    expect(h.editor(t), same(state));
    expect(h.controllerIn(t), same(ctl));
    expect(ctl.selection.extentOffset, 4);
    expect(h.c.editingId, h.id);
    expect(identical(h.c.page, page), isTrue);
    await h.type(t, 'Y');
    expect(h.saved.text, 'intXY a;');
    h.c.leaveFocusView();
    await t.pump();
    expect(h.editor(t), same(state));
    await h.type(t, 'Z');
    expect(h.saved.text, 'intXYZ a;');
    await h.blur(t);
    h.c.undo();
    await t.pump();
    expect(h.saved.text, 'int a;');
    expect(h.c.canUndo, isFalse);
  });
}
