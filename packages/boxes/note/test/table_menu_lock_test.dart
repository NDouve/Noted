// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The menu on a table's row or column handle, in an encrypted box, closes when
// the box locks (invariant 3, 0247): its route must not outlive the lock.

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/note_editor_state.dart';
import 'package:noted_box_note/src/note_options.dart';
import 'package:noted_box_note/src/table_formulas.dart';
import 'package:noted_box_note/src/table_menu.dart';
import 'package:noted_canvas/noted_canvas.dart';

class _Pulse extends ChangeNotifier {
  void fire() => notifyListeners();
}

void main() {
  late _Pulse lock;
  late NoteEditorState editor;
  var shown = 0;
  var hidden = 0;

  Future<void> pumpHandle(WidgetTester t, {Listenable? signal}) async {
    shown = hidden = 0;
    editor = NoteEditorState(
      document: Document.blank()..insert([0], [paragraphNode(text: 'x')]),
      options: NoteEditorOptions(lockSignal: signal),
    );
    addTearDown(editor.dispose);
    final scheme = notedThemeData(Brightness.light).colorScheme;
    final builder = tableMenuBuilder(TableFormulas(editor), scheme);
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (_) => builder(
                editor.document.root.children.first,
                editor,
                0,
                TableDirection.row,
                () => shown++,
                () => hidden++,
              ),
            ),
          ),
        ),
      ),
    );
  }

  final handle = find.byKey(const ValueKey('table-handle-row-0'));

  setUp(() => lock = _Pulse());

  testWidgets('the open menu closes on the lock signal', (t) async {
    await pumpHandle(t, signal: lock);
    await t.tap(handle);
    await t.pumpAndSettle();
    expect(find.byType(NotedMenuItem<Object>), findsWidgets);
    expect(shown, 1);
    lock.fire();
    await t.pumpAndSettle();
    expect(find.byType(NotedMenuItem<Object>), findsNothing);
    expect(hidden, 1);
  });

  testWidgets('a menu that is not open is left alone by the signal', (t) async {
    await pumpHandle(t, signal: lock);
    lock.fire();
    await t.pumpAndSettle();
    expect(handle, findsOneWidget);
    expect(hidden, 0);
  });

  testWidgets('without a signal the menu stays', (t) async {
    await pumpHandle(t);
    await t.tap(handle);
    await t.pumpAndSettle();
    expect(find.byType(NotedMenuItem<Object>), findsWidgets);
  });
}
