// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A change from outside reaches the page at once and the editor a frame later.
// What is typed in between is merged with it (0051): neither is lost.

import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart';
import 'package:noted_box_note/src/math_input.dart' show insertMathInline;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

Map<String, Object?> _para(String text) => {
  'type': 'paragraph',
  'data': {
    'delta': [
      {'insert': text},
    ],
  },
};

NoteData _data(List<String> lines) => NoteData({
  'document': {'type': 'page', 'children': [for (final l in lines) _para(l)]},
});

BoxRecord _record(List<String> lines) => commitBox(
  createBox(const NoteCodec(), const Bounds(100, 100, 400, 80)),
  const NoteCodec(),
  _data(lines),
).withId('n');

List<String> _lines(BoxRecord r) => [
  for (final b in ((r.data!.decode()! as Map)['document'] as Map)['children'] as List)
    [for (final op in ((b as Map)['data'] as Map)['delta'] as List) (op as Map)['insert']].join(),
];

/// Expects [now], a box that a step was undone in, to be [was] byte for byte but for
/// its stamps: a new revision, made from the version undone, [over], and as late as
/// the later of the two (0315).
void expectBoxBack(BoxRecord now, BoxRecord was, {required BoxRecord over}) {
  expect(now.rev, isNot(anyOf(isNull, was.rev, over.rev)));
  expect(now.baseRev, over.rev);
  final times = [?was.editedAt, ?over.editedAt]..sort();
  expect(now.editedAt, times.lastOrNull);
  var noted = was.noted.set('rev', now.noted['rev']!).set('baseRev', now.noted['baseRev']!);
  if (now.noted['at'] case final at?) noted = noted.set('at', at);
  expect(now.toRaw().text, was.fields.set('noted', noted.toRaw()).toRaw().text);
}

void main() {
  late CanvasController c;
  late List<NotedPage> saved;

  BoxRecord live() => c.page.node('n')! as BoxRecord;
  EditorState ed(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<EditorState> open(WidgetTester t, List<String> lines) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    saved = [];
    final modules = ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true);
    c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(_record(lines)),
      modules,
      onChanged: saved.add,
    );
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text(lines.first, findRichText: true).last);
    await frames(t);
    return ed(t);
  }

  Future<void> type(EditorState editor, int block, int offset, String text) {
    final node = editor.getNodeAtPath([block])!;
    return editor.apply(editor.transaction..insertText(node, offset, text));
  }

  // Another device's edit of the box as the page holds it now.
  void outside(List<String> lines, {Bounds? bounds}) {
    var next = commitBox(live(), const NoteCodec(), _data(lines), device: 'Other');
    if (bounds != null) next = next.withBounds(bounds);
    c.applyExternal(c.page.replaceNode(next), save: false);
  }

  testWidgets('typing before the frame that shows an outside addition keeps both', (t) async {
    final editor = await open(t, ['one', 'two']);
    outside(['one', 'two', 'theirs'], bounds: const Bounds(150, 160, 400, 80));
    await type(editor, 0, 0, 'x');
    expect(_lines(live()), ['xone', 'two', 'theirs']);
    // A second keystroke of the same frame is based on the first.
    await type(editor, 1, 3, 'y');
    expect(_lines(live()), ['xone', 'twoy', 'theirs']);
    expect(live().isConflicted, isFalse);
    expect(_lines(saved.last.node('n')! as BoxRecord), ['xone', 'twoy', 'theirs'], reason: 'the merge is saved');
    await frames(t);
    expect(_lines(live()), ['xone', 'twoy', 'theirs']);
    expect((live().bounds.x, live().bounds.y), (150, 160), reason: 'moved there, only typed here');
    expect(find.text('theirs', findRichText: true), findsWidgets);

    // The editor goes on from the merged note.
    await type(ed(t), 2, 6, '!');
    expect(_lines(live()), ['xone', 'twoy', 'theirs!']);
    expect(live().isConflicted, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('typing before the frame that shows an outside rewrite records a conflict', (t) async {
    final editor = await open(t, ['one']);
    outside(['replaced']);
    await type(editor, 0, 3, 'x');
    await type(editor, 0, 4, 'y');
    void both() {
      expect(_lines(live()), ['onexy']);
      expect(live().conflicts, hasLength(1), reason: 'the replacement is kept');
      final conflict = live().conflicts.single;
      expect(_lines(readNode(conflict.node!, fallbackId: 'n') as BoxRecord), ['replaced']);
      expect(conflict.device, 'Other');
    }

    both();
    await frames(t);
    both();
    // The editor shows its own version still: it is not restarted.
    expect(identical(ed(t), editor), isTrue);
    expect(editor.undoManager.undoStack.isEmpty, isTrue, reason: 'the page undoes it');
    expect(t.takeException(), isNull);
  });

  group('Ctrl+Z after an edit made before the frame that shows an outside change', () {
    Future<void> press(WidgetTester t, {bool redo = false}) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(redo ? LogicalKeyboardKey.keyY : LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await frames(t);
    }

    List<List<String>> others() => [
      for (final k in live().conflicts) _lines(readNode(k.node!, fallbackId: 'n') as BoxRecord),
    ];

    // The edit is undone to exactly [theirs], and redone to exactly what it was.
    Future<void> undoneAndRedone(WidgetTester t, BoxRecord theirs) async {
      final mine = live();
      final both = '${_lines(mine)} ${others()}';
      expect(mine.data, isNot(theirs.data));
      await press(t);
      expectBoxBack(live().withBounds(theirs.bounds), theirs, over: mine);
      expect(ed(t).document.root.children.first.delta!.toPlainText(), _lines(theirs).first);
      await press(t, redo: true);
      expect('${_lines(live())} ${others()}', both);
      expect(live().data, mine.data);
      await press(t);
      expect(live().data, theirs.data);
      expect(live().isConflicted, theirs.isConflicted);
      expect(t.takeException(), isNull);
    }

    final edits = <String, Future<void> Function(EditorState)>{
      'a key': (e) => type(e, 0, 3, 'x'),
      'several keys': (e) async {
        await type(e, 0, 3, 'x');
        await type(e, 0, 4, 'y');
        await type(e, 0, 5, 'z');
      },
      'an IME composition': (e) async {
        for (final (length, text) in [(0, 'k'), (1, 'か'), (1, 'かn'), (2, '缶')]) {
          await e.apply(e.transaction..replaceText(e.getNodeAtPath([0])!, 3, length, text));
        }
      },
      'formatting': (e) => e.apply(e.transaction..formatText(e.getNodeAtPath([0])!, 0, 3, {'bold': true})),
    };
    edits.forEach((name, edit) {
      // Text added at the end merges with a paragraph added above; formatting doesn't.
      for (final merges in [false, if (name != 'formatting') true]) {
        testWidgets('$name, ${merges ? 'merged with the other version' : 'in conflict with it'}', (t) async {
          final editor = await open(t, ['on']);
          await type(editor, 0, 2, 'e'); // a step from before the change
          await frames(t);
          outside(merges ? ['theirs', 'one'] : ['THEIRS']);
          final theirs = live();
          await edit(editor);
          await frames(t);
          // Composing replaces what it typed before, so the last step may not merge.
          if (name != 'an IME composition') expect(live().isConflicted, !merges);
          await undoneAndRedone(t, theirs);
        });
      }
    });

    testWidgets('typing on in later frames is undone first', (t) async {
      final editor = await open(t, ['one']);
      outside(['THEIRS']);
      final theirs = live();
      await type(editor, 0, 3, 'x');
      await frames(t);
      await type(editor, 0, 4, ' later');
      await frames(t);
      await press(t);
      expect(_lines(live()), ['onex']);
      await undoneAndRedone(t, theirs);
    });

    testWidgets('the page\'s own Undo takes what was typed since first, as a step of its own', (t) async {
      final editor = await open(t, ['one']);
      outside(['THEIRS']);
      await type(editor, 0, 3, 'x');
      await frames(t);
      await type(editor, 0, 4, ' later');
      await frames(t);
      c.undo();
      await frames(t);
      expect(_lines(live()), ['onex']);
      expect(others(), [
        ['THEIRS'],
      ]);
    });

    for (final sameFrame in [true, false]) {
      testWidgets('a second outside change ${sameFrame ? 'in the same frame' : 'in a later frame'}: Undo is refused, nothing is lost', (t) async {
        final refused = <bool>[];
        final editor = await open(t, ['one']);
        c.onHistoryRefused = refused.add;
        outside(['THEIRS']);
        await type(editor, 0, 3, 'x');
        if (!sameFrame) await frames(t);
        outside(['THEIRS2']);
        final second = live();
        await press(t);
        expect(refused, [false]);
        expect(live().withBounds(second.bounds).toRaw(), second.toRaw());
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('a key, a second outside change and a key in one frame: Undo gives that change back', (t) async {
      final editor = await open(t, ['one']);
      outside(['THEIRS']);
      await type(editor, 0, 3, 'x');
      outside(['THEIRS2']);
      final second = live();
      await type(editor, 0, 4, 'y');
      await frames(t);
      await undoneAndRedone(t, second);
    });

    testWidgets('typing after the undo ends Redo: what is typed stays', (t) async {
      final editor = await open(t, ['one']);
      outside(['THEIRS']);
      await type(editor, 0, 3, 'x');
      await press(t);
      expect(_lines(live()), ['THEIRS']);
      await type(ed(t), 0, 0, 'NEWTEXT ');
      await press(t, redo: true);
      await frames(t);
      expect(_lines(live()), ['NEWTEXT THEIRS']);
      expect(c.canRedo, isFalse);
    });

    testWidgets('typing after everything in the editor is undone ends Redo too', (t) async {
      final editor = await open(t, ['one']);
      await type(editor, 0, 3, ' first');
      await press(t);
      expect(_lines(live()), ['one']);
      await type(ed(t), 0, 3, ' second');
      await press(t, redo: true);
      expect(_lines(live()), ['one second']);
    });

    testWidgets('steps typed after it are redone after it', (t) async {
      final editor = await open(t, ['one']);
      outside(['THEIRS']);
      await type(editor, 0, 3, 'x');
      await frames(t);
      for (final more in [' a', ' b']) {
        final node = editor.getNodeAtPath([0])!;
        await type(editor, 0, node.delta!.length, more);
        await t.pump(const Duration(seconds: 2));
      }
      for (var i = 0; i < 3; i++) {
        await press(t);
      }
      expect(_lines(live()), ['THEIRS']);
      await press(t, redo: true);
      expect(_lines(live()), ['onex']);
      await press(t, redo: true);
      expect(_lines(live()), ['onex a b']);
      expect(others(), [
        ['THEIRS'],
      ]);
      await press(t);
      await press(t);
      expect(_lines(live()), ['THEIRS']);
    });

    testWidgets('a version recorded and a move between two keys of a frame: Undo is refused, both stay', (t) async {
      final refused = <bool>[];
      final editor = await open(t, ['one']);
      c.onHistoryRefused = refused.add;
      outside(['THEIRS']);
      await type(editor, 0, 3, 'x');
      final other = commitBox(live().withoutConflicts(), const NoteCodec(), _data(['THIRD']), device: 'Third');
      c.applyExternal(
        c.page.replaceNode(
          live().withConflict(BoxConflict.other(node: other.toRaw(), at: 5)).withBounds(const Bounds(300, 200, 400, 80)),
        ),
        save: false,
      );
      await type(editor, 0, 4, 'y');
      await press(t);
      expect(refused, [false]);
      expect(_lines(live()), ['onexy']);
      expect(others(), [
        ['THEIRS'],
        ['THIRD'],
      ]);
      expect((live().bounds.x, live().bounds.y), (300, 200));
    });

    testWidgets('a move elsewhere between two keys of a frame is not taken back', (t) async {
      final editor = await open(t, ['one']);
      outside(['THEIRS']);
      await type(editor, 0, 3, 'x');
      c.applyExternal(c.page.replaceNode(live().withBounds(const Bounds(300, 200, 400, 80))), save: false);
      await type(editor, 0, 4, 'y');
      await press(t);
      expect((_lines(live()).single, live().isConflicted), ('THEIRS', false));
      expect((live().bounds.x, live().bounds.y), (300, 200));
    });

    testWidgets('after a refused undo the next one takes back the step before, in another box too', (t) async {
      final refused = <bool>[];
      final editor = await open(t, ['one']);
      c.onHistoryRefused = refused.add;
      final beside = commitBox(createBox(const NoteCodec(), const Bounds(700, 100, 300, 80)), const NoteCodec(), _data(['beside'])).withId('m');
      c.applyExternal(c.page.insertNode(beside), save: false);
      await frames(t);
      c.replaceBoxData({'n': _data(['one']), 'm': _data(['changed'])});
      await frames(t);
      BoxRecord m() => c.page.node('m')! as BoxRecord;
      outside(['THEIRS']);
      final node = editor.isDisposed ? ed(t) : editor;
      await type(node, 0, 3, 'x');
      outside(['THEIRS2']);
      await press(t);
      expect((refused.length, _lines(live()).single, _lines(m()).single), (1, 'THEIRS2', 'changed'));
      // Of the step over both boxes only the other device's box is refused.
      await press(t);
      expect((refused.length, _lines(live()).single, _lines(m()).single), (2, 'THEIRS2', 'changed'));
      await press(t);
      expect((_lines(live()).single, _lines(m()).single), ('THEIRS2', 'beside'));
      await press(t, redo: true);
      expect((_lines(live()).single, _lines(m()).single), ('THEIRS2', 'changed'));
    });

    testWidgets('a note with a table, measured after the frame', (t) async {
      Map<String, Object?> cell(int col, int row, String text) => {
        'type': 'table/cell',
        'data': {'colPosition': col, 'rowPosition': row},
        'children': [_para(text)],
      };
      NoteData table(String first, String inCell) => NoteData({
        'document': {
          'type': 'page',
          'children': [
            _para(first),
            {
              'type': 'table',
              'data': {
                'colsLen': 1,
                'rowsLen': 1,
                'colDefaultWidth': 80.0,
                'rowDefaultHeight': 40.0,
                'colMinimumWidth': 40.0,
                'borderWidth': 2.0,
              },
              'children': [cell(0, 0, inCell)],
            },
          ],
        },
      });
      void put(NoteData d) =>
          c.applyExternal(c.page.replaceNode(commitBox(live(), const NoteCodec(), d, device: 'Other')), save: false);
      await open(t, ['one']);
      put(table('one', 'a'));
      await frames(t);
      final editor = ed(t);
      put(table('THEIRS', 'a much longer text that takes several lines'));
      final theirs = live();
      await type(editor, 0, 3, 'x');
      await frames(t);
      expect(live().conflicts, hasLength(1));
      await press(t);
      expect((live().data!.decode()! as Map)['document'].toString(), contains('THEIRS'));
      expect(live().isConflicted, theirs.isConflicted);
      await press(t, redo: true);
      expect((live().data!.decode()! as Map)['document'].toString(), contains('onex'));
    });

    testWidgets('a change of the editor\'s own after the frame (a measurement) doesn\'t stand in its way', (t) async {
      final editor = await open(t, ['one']);
      outside(['THEIRS']);
      final theirs = live();
      await type(editor, 0, 3, 'x');
      await frames(t);
      final typed = live().data;
      await editor.apply(
        editor.transaction..updateNode(editor.getNodeAtPath([0])!, {'measured': 1}),
        options: const ApplyOptions(source: TransactionSource.none),
      );
      expect(live().data, isNot(typed));
      await undoneAndRedone(t, theirs);
    });

    testWidgets('ordinary typing records no page step', (t) async {
      final editor = await open(t, ['one']);
      await type(editor, 0, 3, 'x');
      await frames(t);
      expect(c.canUndo, isFalse);
      await press(t);
      expect(_lines(live()), ['one']);
      await press(t, redo: true);
      expect(_lines(live()), ['onex']);
    });
  });

  testWidgets('an outside change of only the settings survives typing', (t) async {
    final editor = await open(t, ['one']);
    final settings = {'v': 1, 'x': 'theirs'};
    final next = commitBox(live(), const NoteCodec(), NoteData({..._data(['one']).document, 'other': settings}));
    c.applyExternal(c.page.replaceNode(next), save: false);
    await type(editor, 0, 3, 'x');
    expect(_lines(live()), ['onex']);
    expect((live().data!.decode()! as Map)['other'], settings);
    expect(live().isConflicted, isFalse);
  });

  testWidgets('ordinary typing, a move of the box and a hover rebuild never merge', (t) async {
    final editor = await open(t, ['one']);
    // A merge tells the canvas to rebuild; a plain commit doesn't.
    var told = 0;
    void count() => told++;
    c.addListener(count);
    await type(editor, 0, 3, 'x');
    expect(told, 1, reason: 'the editing session began: its draft is registered');
    c.requestBounds('n', const Bounds(120, 100, 400, 80));
    told = 0;
    await type(editor, 0, 4, 'y');
    expect(told, 0, reason: 'only moved, not replaced');
    await frames(t);
    await type(editor, 0, 5, 'z');
    await frames(t);
    expect(_lines(live()), ['onexyz']);
    expect(live().isConflicted, isFalse);
    expect(identical(ed(t), editor), isTrue);
    editor.undoManager.undo();
    await frames(t);
    expect(_lines(live()), ['onexy']);
  });

  testWidgets('an outside change back to what the editor was built with is shown, not typed over', (t) async {
    final editor = await open(t, ['one']);
    // A commit doesn't rebuild the box, so its last build still has 'one'.
    await type(editor, 0, 3, 'x');
    expect(_lines(live()), ['onex']);
    outside(['one']);
    await frames(t);
    expect(_lines(live()), ['one']);
    final now = ed(t);
    expect(now.getNodeAtPath([0])!.delta!.toPlainText(), 'one');
    await type(now, 0, 3, '!');
    expect(_lines(live()), ['one!']);
    await frames(t);
    expect(_lines(live()), ['one!']);
    expect(live().isConflicted, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('the pointer entering and leaving the box keeps the editor, its edits and its undo history', (t) async {
    final editor = await open(t, ['one']);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(1100, 700));
    addTearDown(mouse.removePointer);
    await frames(t);
    NoteData shown() => (t
        .widgetList(find.byWidgetPredicate((w) => '${w.runtimeType}' == '_NoteEditor'))
        .single as dynamic).box.data as NoteData;
    final inside = t.getCenter(find.byType(AppFlowyEditor));
    var text = 'one';
    for (final to in [inside, const Offset(1100, 700)]) {
      await type(editor, 0, text.length, 'x');
      text += 'x';
      final before = shown();
      await mouse.moveTo(to);
      await frames(t);
      expect(identical(shown(), before), isFalse, reason: 'the box was built again, with the typed note');
      expect(identical(ed(t), editor), isTrue);
      expect(editor.getNodeAtPath([0])!.delta!.toPlainText(), text);
      expect(_lines(live()), [text]);
    }
    expect(editor.undoManager.undoStack.isNonEmpty, isTrue);
    editor.undoManager.undo();
    await frames(t);
    expect(_lines(live()), isNot([text]));
  });

  testWidgets('a recorded version this build cannot read stays, with the typed note beside it', (t) async {
    final editor = await open(t, ['one']);
    BoxRecord marked(BoxRecord r) {
      final json = r.withoutConflicts().toRaw().text;
      return readNode(RawJson.parse(json.replaceFirst('"noted":{', '"noted":{"conflicts":[{"newer":"entry"}],')), fallbackId: 'n')
          as BoxRecord;
    }

    // The box had the entry before the editor was built, and still has it.
    c.applyExternal(c.page.replaceNode(marked(live())), save: false);
    await frames(t);
    expect(identical(ed(t), editor), isTrue);
    final theirs = marked(commitBox(live(), const NoteCodec(), _data(['replaced'])));
    c.applyExternal(c.page.replaceNode(theirs), save: false);
    await type(editor, 0, 3, 'x');
    expect(c.page.node('n')!.toRaw(), theirs.toRaw());
    expect([for (final n in c.page.nodes) _lines(n as BoxRecord)], [
      ['replaced'],
      ['onex'],
    ]);
    // Later keystrokes of the same frame go into that copy, not into more.
    final copy = c.page.nodes.last.id;
    await type(editor, 0, 4, 'y');
    await type(editor, 0, 5, 'z');
    expect(c.page.node('n')!.toRaw(), theirs.toRaw());
    expect([for (final n in c.page.nodes) _lines(n as BoxRecord)], [
      ['replaced'],
      ['onexyz'],
    ]);
    expect(c.page.nodes.last.id, copy);
    await frames(t);
    expect(find.text('replaced', findRichText: true), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets('a box sealed by the outside change stays as certified, with the typed version recorded', (t) async {
    final editor = await open(t, ['one']);
    final certified = commitBox(live(), const NoteCodec(), _data(['certified']));
    final sealed = certified.withSeal(
      BoxSeal.tryRead(RawJson.parse('{"box":"n","rev":"${certified.rev}","at":1000,"by":"steward"}'))!,
    );
    expect(sealed.isCertifiedSeal, isTrue);
    c.applyExternal(c.page.replaceNode(sealed), save: false);
    await type(editor, 0, 3, 'x');
    expect(live().isSealed, isTrue);
    expect(_lines(live()), ['certified']);
    expect(live().conflicts, hasLength(1), reason: 'the typed version is kept');
    expect(_lines(readNode(live().conflicts.single.node!, fallbackId: 'n') as BoxRecord), ['onex']);
    await frames(t);
    expect(t.takeException(), isNull);
  });

  testWidgets('a box deleted here is not brought back by typing', (t) async {
    final editor = await open(t, ['one']);
    c.delete('n');
    await type(editor, 0, 3, 'x');
    expect(c.page.node('n'), isNull);
    await frames(t);
    expect(t.takeException(), isNull);
  });

  testWidgets('an outside change back to what the box was built with is shown, not typed over', (t) async {
    final editor = await open(t, ['one']);
    await type(editor, 0, 3, 'x');
    expect(_lines(live()), ['onex']);
    outside(['one']); // no build in between
    await frames(t);
    await type(ed(t), 0, 0, 'y');
    expect(_lines(live()), ['yone']);
  });

  testWidgets('typed in the frame after another device deleted the box: it is kept', (t) async {
    final editor = await open(t, ['one']);
    c.applyExternal(c.page.removeNode('n'), save: false);
    await type(editor, 0, 3, 'x');
    await frames(t);
    expect([for (final n in c.page.nodes) ..._lines(n as BoxRecord)], ['onex']);
    expect(live().conflicts.single.deleted, isTrue);
    expect(_lines(saved.last.node('n')! as BoxRecord), ['onex']);
  });

  group('a formula typed in the equation dialog:', () {
    final source = find.byKey(const ValueKey('math-source'));

    // The dialog on an equation block 'a' after the line 'one'.
    Future<EditorState> block(WidgetTester t, String text) async {
      final editor = await open(t, ['one']);
      await editor.apply(editor.transaction..insertNode([1], Node(type: 'math_equation', attributes: {'formula': 'a'})));
      unawaited(editMathBlock(t.element(find.byType(AppFlowyEditor)), editor, editor.getNodeAtPath([1])!));
      await t.pumpAndSettle();
      await t.enterText(source, text);
      await t.pump();
      return editor;
    }

    Future<void> press(WidgetTester t, String button) async {
      await t.tap(find.text(button));
      await t.pumpAndSettle();
    }

    // The notice says [message], stays, and copies all of [text].
    Future<void> expectNotice(WidgetTester t, String message, String text) async {
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      await t.pump(const Duration(minutes: 5));
      await t.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
      await t.tap(find.text('Copy'));
      await t.pumpAndSettle();
      expect((copied, find.byType(SnackBar).evaluate().length), (text, 0));
    }

    testWidgets('stored before the frame that shows an outside change: Ctrl+Z gives that change back', (t) async {
      await block(t, 'typed');
      outside(['THEIRS']);
      final theirs = live();
      c.commitOpenEditors();
      await press(t, 'Done');
      final mine = live().data;
      expect((mine!.text.contains('typed'), live().conflicts.single.node), (true, theirs.toRaw()));
      Future<void> ctrl(LogicalKeyboardKey key) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(key);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await frames(t);
      }

      await ctrl(LogicalKeyboardKey.keyZ);
      expect((live().data, live().isConflicted), (theirs.data, false));
      await ctrl(LogicalKeyboardKey.keyY);
      expect((live().data, live().conflicts.single.node), (mine, theirs.toRaw()));
    });

    testWidgets('stored, then taken out by another device: Done says it isn\'t in the note, and keeps the text', (t) async {
      await block(t, 'typed');
      c.commitOpenEditors();
      expect(live().data!.text, contains('typed'));
      outside(['THEIRS']);
      await frames(t);
      await press(t, 'Done');
      expect(t.widget<TextField>(source).controller!.text, 'typed');
      await press(t, 'Cancel');
      expect(find.byKey(const ValueKey('typed-text-notice')), findsOneWidget);
      expect(find.text('typed'), findsOneWidget);
    });

    testWidgets('a long equation is shortened in the notice, never in the copy', (t) async {
      final long = [for (var i = 0; i < 120; i++) 'x_{$i}'].join(' + ');
      await block(t, long);
      c.commitOpenEditors();
      final gone = commitBox(live(), const NoteCodec(), const NoteCodec().create());
      c.applyExternal(c.page.replaceNode(gone), save: false);
      await t.pumpAndSettle();
      t.view.physicalSize = const Size(390, 844);
      await press(t, 'Cancel');
      expect(t.getRect(find.byType(SnackBar)).height, lessThan(400));
      await expectNotice(t, 'This note was changed elsewhere, so cancelling left it as it is now. You typed:', long);
    });

    for (final (how, keyboard, text) in [('plain', 0.0, 1.0), ('keyboard and large text', 336.0, 2.0)]) {
      testWidgets('on a phone what Done refuses is in sight, above the buttons ($how)', (t) async {
        final long = [for (var i = 0; i < 60; i++) 'x_{$i}'].join(' + ');
        await block(t, long);
        outside(['theirs']);
        t.view.physicalSize = const Size(390, 844);
        t.view.viewInsets = FakeViewPadding(bottom: keyboard);
        t.platformDispatcher.textScaleFactorTestValue = text;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await t.pumpAndSettle();
        t.takeException(); // a red run overflows here already
        await press(t, 'Done');
        final refused = find.byKey(const ValueKey('math-refused'));
        expect(refused.hitTestable(at: const Alignment(-0.95, -0.95)), findsOneWidget);
        expect(t.getRect(refused).top, lessThan(t.getRect(find.text('Done')).top));
        expect(t.takeException(), isNull);
      });
    }

    String? formula() => ((live().data!.decode()! as Map)['document'] as Map)['children'][1]['data']['formula'] as String?;

    testWidgets('the page turns read-only: it is in the note', (t) async {
      await block(t, 'x^2');
      c.readOnly = true;
      await t.pumpAndSettle();
      expect(formula(), 'x^2');
      expect((saved.last.node('n')! as BoxRecord).data!.text, contains('x^2'));
    });

    testWidgets('another device deletes the box: it is kept with it', (t) async {
      await block(t, 'x^2');
      c.applyExternal(c.page.removeNode('n'), save: false);
      await t.pumpAndSettle();
      expect(formula(), 'x^2');
      expect(live().conflicts.single.deleted, isTrue);
    });

    testWidgets('committed with the dialog open: it stays open, Done stores what follows, Cancel drops it', (t) async {
      final editor = await block(t, 'x^2');
      c.commitOpenEditors(); // the app went off the screen and came back
      await t.pumpAndSettle();
      expect((formula(), c.hasOpenEditorCommits), ('x^2', false));
      await t.enterText(source, 'x^3');
      await press(t, 'Done');
      expect(formula(), 'x^3');
      c.commitOpenEditors(); // ends the editing session that Done began (0282)
      expect(c.hasOpenEditorCommits, isFalse);
      unawaited(editMathBlock(t.element(find.byType(AppFlowyEditor)), editor, editor.getNodeAtPath([1])!));
      await t.pumpAndSettle();
      await t.enterText(source, 'x^4');
      await t.pump();
      expect(c.hasOpenEditorCommits, isTrue);
      await press(t, 'Cancel');
      c.commitOpenEditors();
      expect((formula(), c.hasOpenEditorCommits), ('x^3', false));
    });

    testWidgets('the note is changed elsewhere meanwhile: Done says it can not go in, and keeps the text', (t) async {
      await block(t, 'x^2');
      outside(['theirs']);
      await t.pumpAndSettle();
      await press(t, 'Done');
      expect(find.byKey(const ValueKey('math-refused')), findsOneWidget);
      expect(t.widget<TextField>(source).controller!.text, 'x^2');
      await press(t, 'Cancel');
      expect(source, findsNothing);
      expect(_lines(live()), ['theirs']);
    });

    for (final how in ['minimised', 'locked and unlocked']) {
      testWidgets('Cancel after the page was $how puts the equation back as it was', (t) async {
        await block(t, 'x^2');
        if (how == 'minimised') {
          c.commitOpenEditors();
        } else {
          c.readOnly = true;
          await t.pumpAndSettle();
          c.readOnly = false;
        }
        await t.pumpAndSettle();
        expect(formula(), 'x^2');
        await t.enterText(source, 'x^3');
        await press(t, 'Cancel');
        expect(formula(), 'a');
        expect((saved.last.node('n')! as BoxRecord).toRaw(), live().toRaw());
        expect(find.byType(SnackBar), findsNothing);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('Escape after a draft was stored puts the equation back too', (t) async {
      await block(t, 'x^2');
      c.commitOpenEditors();
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect((source.evaluate().isEmpty, formula()), (true, 'a'));
    });

    testWidgets('Cancel after another device changed the note leaves it, and says so', (t) async {
      await block(t, 'x^2');
      c.commitOpenEditors();
      final json = live().data!.text.replaceFirst('one', 'theirs');
      final theirs = commitBox(live(), const NoteCodec(), const NoteCodec().decode(RawJson.parse(json).decode(), 1));
      c.applyExternal(c.page.replaceNode(theirs), save: false);
      await t.pumpAndSettle();
      await press(t, 'Cancel');
      expect((live().rev, live().data), (theirs.rev, theirs.data));
      await expectNotice(t, 'This note was changed elsewhere, so cancelling left it as it is now. You typed:', 'x^2');
    });

    testWidgets('Cancel after the equation was deleted elsewhere, also on a locked page, never says it is still there', (t) async {
      for (final locked in [false, true]) {
        await block(t, 'x^2');
        c.commitOpenEditors();
        final gone = commitBox(live(), const NoteCodec(), const NoteCodec().create());
        c.applyExternal(c.page.replaceNode(gone), save: false);
        c.readOnly = locked;
        await t.pumpAndSettle();
        await press(t, 'Cancel');
        expect(live().data, gone.data);
        expect(find.textContaining('still in the note'), findsNothing);
        expect(find.text('This note was changed elsewhere, so cancelling left it as it is now. You typed:'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('while the page is locked, Done and Cancel say it is locked', (t) async {
      await block(t, 'x^2');
      c.readOnly = true;
      await t.pumpAndSettle();
      await t.enterText(source, 'x^3');
      await press(t, 'Done');
      expect(t.widget<Text>(find.byKey(const ValueKey('math-refused'))).data, contains('This page was locked'));
      expect(t.widget<TextField>(source).controller!.text, 'x^3');
      await press(t, 'Cancel');
      expect(formula(), 'x^2');
      await expectNotice(t, 'This page is locked, so the equation you cancelled is still in the note:', 'x^2');
    });

    String? inline() {
      final delta = ((live().data!.decode()! as Map)['document'] as Map)['children'][0]['data']['delta'] as List;
      // Two of one formula side by side are one run of two characters.
      return [
        for (final op in delta)
          if (((op as Map)['attributes'] as Map?)?['formula'] case final f?) ...List.filled((op['insert'] as String).length, f),
      ].join(',');
    }

    testWidgets('inline: committed once, then changed by Done', (t) async {
      final editor = await open(t, ['one']);
      final node = editor.getNodeAtPath([0])!;
      await editor.apply(editor.transaction..insertText(node, 3, NoteFormat.inlineMathChar, attributes: {'formula': 'a'}));
      unawaited(editMathInline(t.element(find.byType(AppFlowyEditor)), editor, node, 3));
      await t.pumpAndSettle();
      await t.enterText(source, 'y^2');
      c.commitOpenEditors();
      expect(inline(), 'y^2');
      await t.enterText(source, 'y^3');
      await press(t, 'Done');
      expect(inline(), 'y^3');
    });

    testWidgets('a new inline equation: committed once, then changed by Done, never put in twice', (t) async {
      final editor = await open(t, ['one']);
      editor.selection = Selection.collapsed(Position(path: [0], offset: 3));
      unawaited(insertMathInline(editor, editor.getNodeAtPath([0])!, 3, t.element(find.byType(AppFlowyEditor))));
      await t.pumpAndSettle();
      await t.enterText(source, 'y^2');
      c.commitOpenEditors();
      expect(inline(), 'y^2');
      await press(t, 'Done');
      expect(inline(), 'y^2');
      expect(editor.selection, Selection.collapsed(Position(path: [0], offset: 4)));
    });

    testWidgets('inline: Cancel puts back the equation, or takes a new one out', (t) async {
      final editor = await open(t, ['one']);
      final node = editor.getNodeAtPath([0])!;
      final context = t.element(find.byType(AppFlowyEditor));
      await editor.apply(editor.transaction..insertText(node, 3, NoteFormat.inlineMathChar, attributes: {'formula': 'a'}));
      unawaited(editMathInline(context, editor, node, 3));
      await t.pumpAndSettle();
      await t.enterText(source, 'y^2');
      c.commitOpenEditors();
      expect(inline(), 'y^2');
      await press(t, 'Cancel');
      expect(inline(), 'a');
      unawaited(insertMathInline(editor, node, 0, context));
      await t.pumpAndSettle();
      await t.enterText(source, 'z');
      c.commitOpenEditors();
      expect(inline(), 'z,a');
      await press(t, 'Cancel');
      expect(inline(), 'a');
      // Emptied and Done: nothing is inserted either.
      unawaited(insertMathInline(editor, node, 0, context));
      await t.pumpAndSettle();
      await t.enterText(source, 'z');
      c.commitOpenEditors();
      await t.enterText(source, '');
      await press(t, 'Done');
      expect(inline(), 'a');
      expect(_lines(live()), ['one${NoteFormat.inlineMathChar}']);
      expect(t.takeException(), isNull);
    });
  });
}
