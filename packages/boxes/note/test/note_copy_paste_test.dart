// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Copy and paste of formatted text: inside Noted, from other programs, and of
// tab-separated cells.

import 'dart:async';
import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart' show Image, SizedBox;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show maxPasteHtmlChars;

import '../../../noted_core/test/support/clipboard_html.dart';
import 'note_editor_support.dart';

void main() {
  tearDown(() {
    NoteClipboard.readHtml = () async => null;
    NoteClipboard.changeCount = null;
    FileClipboard.read = () async => const [];
  });

  /// The system clipboard: only its text. While [clipboardBusy], another program
  /// holds it; it takes a text when [clipboardWait] is done.
  String? clipboard;
  var clipboardBusy = false;
  var clipboardReadFails = false;
  Completer<void>? clipboardWait;

  /// How often it changed.
  var clipboardChanges = 0;

  /// False while another program owns it: Windows then gives no number.
  var clipboardIsOurs = true;
  void useClipboard(WidgetTester t, [String? text]) {
    clipboard = text;
    clipboardBusy = clipboardReadFails = false;
    clipboardWait = null;
    clipboardIsOurs = text == null;
    NoteClipboard.changeCount = () async => clipboardIsOurs ? clipboardChanges : null;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        await clipboardWait?.future;
        if (clipboardBusy) throw PlatformException(code: 'Clipboard error');
        clipboard = (call.arguments as Map)['text'] as String?;
        clipboardChanges++;
        clipboardIsOurs = true;
      }
      if (call.method == 'Clipboard.getData') {
        if (clipboardReadFails) throw PlatformException(code: 'Clipboard error');
        return clipboard == null ? null : {'text': clipboard};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  /// Another program copies [text], with [html].
  void copyElsewhere(String text, [String? html]) {
    clipboard = text;
    clipboardChanges++;
    NoteClipboard.readHtml = () async => html;
  }

  /// Another program copies [text] (null: the same) without HTML just before, or
  /// just after, the number of the clipboard is read for the first time.
  void copyAtFirstNumber(String? text, {required bool before}) {
    final count = NoteClipboard.changeCount!;
    NoteClipboard.changeCount = () async {
      NoteClipboard.changeCount = count;
      if (before) copyElsewhere(text ?? clipboard!);
      final number = await count();
      if (!before) copyElsewhere(text ?? clipboard!);
      return number;
    };
  }

  final replaced = <(String, void Function())>[
    ('has another text before its number is read', () => copyAtFirstNumber('elsewhere', before: true)),
    ('has another text once its number is read', () => copyAtFirstNumber('elsewhere', before: false)),
    ("has another program's same text once its number is read", () => copyAtFirstNumber(null, before: false)),
  ];

  Future<void> copy(NotePage p, Selection s) async {
    p.editor.selection = s;
    await p.key(LogicalKeyboardKey.keyC, ctrl: true);
  }

  Future<void> paste(NotePage p) => p.key(LogicalKeyboardKey.keyV, ctrl: true);
  Future<void> undo(NotePage p) => p.key(LogicalKeyboardKey.keyZ, ctrl: true);

  Position at(List<int> path, int offset) => Position(path: path, offset: offset);

  /// The note, a line per block: its type, its text, its marks.
  List<String> shape(List<Node> nodes, [String indent = '']) => [
    for (final n in nodes)
      if (n.type == 'table')
        '${indent}table ${[
          for (final c in n.children) [for (final b in c.children) b.delta?.toPlainText() ?? b.type].join('/'),
        ]}'
      else ...[
        '$indent${n.type}${n.attributes['level'] ?? ''}${n.attributes['checked'] == true ? ' done' : ''}: ${[for (final op in n.delta ?? Delta()) '${(op as TextInsert).text}${op.attributes == null ? '' : '{${op.attributes!.entries.map((e) => e.value == true ? e.key : e.value).join(',')}}'}'].join()}',
        ...shape(n.children, '$indent  '),
      ],
  ];

  List<Object?> everything() => [
    block('heading', text: 'Plan', data: {'level': 2}),
    block(
      'paragraph',
      data: {
        'delta': [
          {'insert': 'a '},
          {
            'insert': 'bold',
            'attributes': {'bold': true},
          },
          {'insert': ' '},
          {
            'insert': 'link',
            'attributes': {'href': 'https://example.com/'},
          },
        ],
      },
    ),
    block(
      'bulleted_list',
      text: 'one',
      children: [block('numbered_list', text: 'inner')],
    ),
    block('todo_list', text: 'done', data: {'checked': true}),
    tableBlock([
      ['Item', 'Price'],
      ['Tiles', '120'],
    ]),
    block('quote', text: 'last'),
    block('paragraph', text: ''),
  ];

  final everythingShape = [
    'heading2: Plan',
    'paragraph: a bold{bold} link{https://example.com/}',
    'bulleted_list: one',
    '  numbered_list: inner',
    'todo_list done: done',
    'table [Item, Tiles, Price, 120]',
    'quote: last',
  ];

  group('inside Noted', () {
    testWidgets('a copy keeps headings, lists, ticks, marks, links and tables, one Undo takes it back', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([5], 4)));
      expect(clipboard, 'Plan\na bold link\none\ninner\ndone\nItem\tPrice\nTiles\t120\nlast');
      await p.caret([6], 0);
      final before = shape(p.blocks);
      await paste(p);
      expect(shape(p.blocks), [...everythingShape, ...everythingShape]);
      expect(p.editor.selection, Selection.collapsed(at([11], 4)));
      expect(p.text, contains('Tiles | 120'));
      await undo(p);
      expect(shape(p.blocks), before);
    }, variant: onWindows);

    testWidgets('only the selected text of the first and last block is copied', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection(start: at([0], 2), end: at([1], 4)));
      expect(clipboard, 'an\na bo');
      await p.caret([6], 0);
      await paste(p);
      expect(shape(p.blocks.sublist(6)), ['heading2: an', 'paragraph: a bo{bold}']);
    }, variant: onWindows);

    testWidgets('a cut goes and comes back with its formatting', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      p.editor.selection = Selection(start: at([1], 0), end: at([1], 11));
      await p.key(LogicalKeyboardKey.keyX, ctrl: true);
      expect(p.blocks[1].delta, isEmpty);
      await p.caret([6], 0);
      await paste(p);
      expect(shape([p.blocks[6]]), ['paragraph: a bold{bold} link{https://example.com/}']);
    }, variant: onWindows);

    testWidgets('a selected table is copied, and other text on the clipboard ends it', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection.single(path: [4], startOffset: 0, endOffset: 1));
      expect(clipboard, 'Item\tPrice\nTiles\t120');
      expect(NoteClipboard.debugCopied, isNotNull);
      copyElsewhere('elsewhere');
      await p.caret([6], 0);
      await paste(p);
      expect(shape([p.blocks[6]]), ['paragraph: elsewhere']);
      expect(NoteClipboard.debugCopied, isNull, reason: 'no longer kept');
    }, variant: onWindows);

    group('the same text copied by another program is that copy:', () {
      /// [before] runs between the write of the copy and the first read of the
      /// clipboard's number.
      Future<NotePage> copied(WidgetTester t, {bool hasNumber = true, void Function()? before}) async {
        useClipboard(t);
        if (!hasNumber) NoteClipboard.changeCount = null;
        if (before != null) {
          final count = NoteClipboard.changeCount!;
          NoteClipboard.changeCount = () {
            before();
            NoteClipboard.changeCount = count;
            return count();
          };
        }
        final p = NotePage(t);
        await p.pump([
          block(
            'paragraph',
            data: {
              'delta': [
                {
                  'insert': 'Open',
                  'attributes': {'href': 'https://a.example/'},
                },
              ],
            },
          ),
          block('paragraph', text: ''),
        ]);
        await p.edit();
        await copy(p, Selection.single(path: [0], startOffset: 0, endOffset: 4));
        await p.caret([1], 0);
        return p;
      }

      testWidgets('with its link', (t) async {
        final p = await copied(t);
        copyElsewhere('Open', '<a href="https://b.example/">Open</a>');
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open{https://b.example/}']);
        expect(NoteClipboard.debugCopied, isNull, reason: 'no longer kept');
      }, variant: onWindows);

      testWidgets('with its link, copied before the number of the first copy was read', (t) async {
        final p = await copied(t, before: () => copyElsewhere('Open', '<a href="https://b.example/">Open</a>'));
        expect(NoteClipboard.debugCopied, isNull, reason: "Noted never writes HTML: that isn't its copy");
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open{https://b.example/}']);
      }, variant: onWindows);

      testWidgets('as plain text', (t) async {
        final p = await copied(t);
        copyElsewhere('Open');
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open']);
      }, variant: onWindows);

      testWidgets('also when the number of the clipboard can not be read', (t) async {
        final p = await copied(t);
        NoteClipboard.changeCount = () async => throw PlatformException(code: '0');
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open']);
      }, variant: onWindows);

      for (final (how, html, pasted) in [
        ('with its link', '<a href="https://b.example/">Open</a>', 'Open{https://b.example/}'),
        ('as plain text', null, 'Open'),
      ]) {
        testWidgets('$how, while that program owns the clipboard', (t) async {
          final p = await copied(t);
          copyElsewhere('Open', html);
          clipboardIsOurs = false;
          await paste(p);
          expect(shape([p.blocks[1]]), ['paragraph: $pasted']);
        }, variant: onWindows);
      }

      testWidgets('and the copy of the note is pasted while the clipboard has that', (t) async {
        final p = await copied(t);
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open{https://a.example/}']);
      }, variant: onWindows);

      testWidgets('where the clipboard has no number, by its HTML', (t) async {
        final p = await copied(t, hasNumber: false);
        copyElsewhere('Open', '<a href="https://b.example/">Open</a>');
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open{https://b.example/}']);
      }, variant: onWindows);

      // What is left of R-8, and the way back from it.
      testWidgets("without a number, and with HTML that can't be read, Noted's older link is pasted: "
          'one Undo takes it back, and a paste as plain text gives the text', (t) async {
        final p = await copied(t, hasNumber: false);
        copyElsewhere('Open');
        NoteClipboard.readHtml = () async => throw PlatformException(code: '0');
        final before = p.stored;
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open{https://a.example/}']);
        await undo(p);
        expect(p.stored, before);
        await p.key(LogicalKeyboardKey.keyV, ctrl: true, shift: true);
        expect(shape(p.blocks), ['paragraph: Open{https://a.example/}', 'paragraph: Open']);
      }, variant: onWindows);

      // What is left of R-16, and the way back from it: nothing tells that copy
      // from the note's.
      testWidgets("copied without HTML before the number of the first copy was read, Noted's older link is pasted: "
          'one Undo takes it back, and a paste as plain text gives the text', (t) async {
        final p = await copied(t, before: () => copyElsewhere('Open'));
        final before = p.stored;
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open{https://a.example/}']);
        await undo(p);
        expect(p.stored, before);
        await p.key(LogicalKeyboardKey.keyV, ctrl: true, shift: true);
        expect(shape(p.blocks), ['paragraph: Open{https://a.example/}', 'paragraph: Open']);
      }, variant: onWindows);

      testWidgets('and without a number or HTML the copy of the note is pasted', (t) async {
        final p = await copied(t, hasNumber: false);
        await paste(p);
        expect(shape([p.blocks[1]]), ['paragraph: Open{https://a.example/}']);
      }, variant: onWindows);
    });

    testWidgets('a paste of another text does not wait for a copy that is not answered', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      clipboardWait = Completer();
      await copy(p, Selection(start: at([1], 2), end: at([1], 6)));
      await p.caret([6], 0);
      copyElsewhere('elsewhere');
      await paste(p);
      expect(shape([p.blocks[6]]), ['paragraph: elsewhere']);
      clipboardWait!.complete();
      await p.frames();
    }, variant: onWindows);

    testWidgets('a paste while two copies wait for the clipboard has the last one', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      clipboardWait = Completer();
      await copy(p, Selection(start: at([0], 0), end: at([0], 4)));
      await copy(p, Selection(start: at([1], 2), end: at([1], 6)));
      await p.caret([6], 0);
      clipboard = 'bold';
      await paste(p);
      clipboardWait!.complete();
      await p.frames();
      expect(shape([p.blocks[6]]), ['paragraph: bold{bold}']);
    }, variant: onWindows);

    testWidgets('a mark of another box type stays behind', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump([
        block('paragraph', text: 'one', data: {'aiMark': 'x'}),
        block('paragraph', text: 'two'),
      ]);
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([1], 3)));
      expect(NoteClipboard.debugCopied!.blocks, isNot(contains('aiMark')));
    }, variant: onWindows);

    testWidgets('an equation is copied with its formula', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump([
        block('paragraph', text: 'one'),
        block('math_equation', data: {'formula': 'x^2'}),
        block('paragraph', text: ''),
      ]);
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([1], 1)));
      expect(clipboard, 'one\n\$\$x^2\$\$');
      await p.caret([2], 0);
      await paste(p);
      expect(p.blocks[3].attributes['formula'], 'x^2');
    }, variant: onWindows);

    testWidgets('Ctrl+Shift+V pastes the text alone', (t) async {
      useClipboard(t);
      final p = NotePage(t);
      await p.pump(everything());
      await p.edit();
      await copy(p, Selection(start: at([0], 0), end: at([1], 11)));
      await p.caret([6], 0);
      final before = shape(p.blocks);
      await p.key(LogicalKeyboardKey.keyV, ctrl: true, shift: true);
      expect(shape(p.blocks.sublist(6)), ['paragraph: Plan', 'paragraph: a bold link']);
      await undo(p);
      expect(shape(p.blocks), before);
    }, variant: onWindows);
  });

  // The note's own Ctrl+X, and the editor's cut (its context menu).
  for (final (how, cut) in <(String, Future<void> Function(NotePage))>[
    ('Ctrl+X', (p) => p.key(LogicalKeyboardKey.keyX, ctrl: true)),
    (
      "the editor's cut",
      (p) async {
        handleCut(p.editor);
        await p.frames();
      },
    ),
  ]) {
    group('$how deletes only what is on the clipboard:', () {
      Map<String, Object?> image() =>
          block('image', data: {'url': '', 'width': 40.0, 'height': 20.0, 'align': 'left'});

      Future<NotePage> page(WidgetTester t, List<Object?> blocks, Selection selection) async {
        useClipboard(t, 'before');
        final p = NotePage(t);
        await p.pump(blocks);
        await p.edit();
        p.editor.selection = selection;
        await p.frames();
        return p;
      }

      final lines = [
        block('paragraph', text: 'one'),
        block('paragraph', text: 'two'),
        block('paragraph', text: 'three'),
      ];

      for (final (state, end) in [('selected', 1), ('with the caret on it', 0)]) {
        testWidgets('an image $state stays', (t) async {
          final p = await page(t, [
            block('paragraph', text: 'above'),
            image(),
            block('paragraph', text: 'below'),
          ], Selection.single(path: [1], startOffset: 0, endOffset: end));
          await cut(p);
          expect(shape(p.blocks), ['paragraph: above', 'image: ', 'paragraph: below']);
          expect(clipboard, 'before');
        }, variant: onWindows);
      }

      // The editor's cut takes no text with an image.
      for (final hasNumber in [if (how == 'Ctrl+X') ...[true, false]]) {
        testWidgets('text with an image goes, and a paste has both, ${hasNumber ? 'while another program owns the clipboard' : 'where the clipboard has no number'}', (t) async {
          final p = await page(t, [
            block('paragraph', text: 'above'),
            image(),
            block('paragraph', text: 'below'),
          ], Selection(start: at([0], 0), end: at([2], 5)));
          if (!hasNumber) NoteClipboard.changeCount = null;
          await cut(p);
          expect(clipboard, contains('below'));
          expect(shape(p.blocks), ['paragraph: ']);
          await paste(p);
          expect(shape(p.blocks), ['paragraph: above', 'image: ', 'paragraph: below']);
        }, variant: onWindows);
      }

      // The formatted copy isn't kept when the number can't be read after the
      // write, or another program's copy came right after it.
      if (how == 'Ctrl+X') {
        Map<String, Object?> run(String text, Map<String, Object?> attributes) => block(
          'paragraph',
          data: {
            'delta': [
              {'insert': text, 'attributes': attributes},
            ],
          },
        );
        for (final (what, more) in [
          ('an image', image()),
          ('an equation', block('math_equation', data: {'formula': 'x^2'})),
          ('an inline equation', run(r'$', {'formula': 'x^2'})),
          ('a link', run('Open', {'href': 'https://a.example/'})),
          ('a table', tableBlock([['Item', '=1+1']])),
          ('a divider', block('divider')),
        ]) {
          for (final (why, fail) in <(String, void Function())>[
            ('has no number', () => NoteClipboard.changeCount = () async => null),
            ('fails to give its number', () => NoteClipboard.changeCount = () async => throw PlatformException(code: '0')),
            ('has the copy of another program', () => NoteClipboard.readHtml = () async => '<b>elsewhere</b>'),
          ]) {
            testWidgets('text with $what stays when the clipboard $why after the write', (t) async {
              final p = await page(t, [
                block('paragraph', text: 'above'),
                more,
                block('paragraph', text: 'below'),
              ], Selection(start: at([0], 0), end: at([2], 5)));
              final before = p.stored;
              fail();
              await cut(p);
              expect(clipboard, contains('below'), reason: 'control: the text is there');
              expect(NoteClipboard.debugCopied, isNull, reason: 'control');
              expect(p.stored, before);
            }, variant: onWindows);
          }
        }

        for (final (why, fail) in replaced) {
          for (final (what, more) in [
            ('an image', image()),
            ('a link', run('Open', {'href': 'https://a.example/'})),
            ('a table', tableBlock([['Item', '=1+1']])),
          ]) {
            testWidgets('text with $what stays when the clipboard $why', (t) async {
              final p = await page(t, [
                block('paragraph', text: 'above'),
                more,
                block('paragraph', text: 'below'),
              ], Selection(start: at([0], 0), end: at([2], 5)));
              final before = p.stored;
              fail();
              final changes = clipboardChanges;
              await cut(p);
              expect(clipboardChanges, changes + 2, reason: 'control: both copies');
              expect(NoteClipboard.debugCopied, isNull);
              expect(p.stored, before);
            }, variant: onWindows);
          }
        }

        testWidgets("text with an image stays when the clipboard's text can't be read back", (t) async {
          final p = await page(t, [
            block('paragraph', text: 'above'),
            image(),
            block('paragraph', text: 'below'),
          ], Selection(start: at([0], 0), end: at([2], 5)));
          clipboardReadFails = true;
          await cut(p);
          expect(clipboard, contains('below'), reason: 'control');
          expect(shape(p.blocks), ['paragraph: above', 'image: ', 'paragraph: below']);
        }, variant: onWindows);

        for (final (why, fail) in [
          ('has no number after the write', () => NoteClipboard.changeCount = () async => null),
          ...replaced,
        ]) {
          testWidgets('a link in a table cell stays when the clipboard $why', (t) async {
            final cell = Selection.single(path: [0, 0, 0], startOffset: 0, endOffset: 4);
            final p = await page(t, [
              tableBlock([['Open', 'b']]),
              block('paragraph', text: ''),
            ], cell);
            await p.editor.formatDelta(cell, {'href': 'https://a.example/'});
            await p.frames();
            p.editor.selection = cell;
            fail();
            await cut(p);
            expect(clipboard, anyOf('Open', 'elsewhere'), reason: 'control');
            final run = p.editor.getNodeAtPath([0, 0, 0])!.delta!.single as TextInsert;
            expect((run.text, run.attributes?['href']), ('Open', 'https://a.example/'));
          }, variant: onWindows);
        }

        testWidgets('text with an image stays when another copy came before the clipboard answered', (t) async {
          final p = await page(t, [
            block('paragraph', text: 'above'),
            image(),
            block('paragraph', text: 'below'),
          ], Selection(start: at([0], 0), end: at([2], 5)));
          clipboardWait = Completer();
          await cut(p);
          // As a copy in another note does: this one's selection stays.
          unawaited(NoteClipboard.copySelection(
            EditorState(document: Document(root: pageNode(children: [paragraphNode(text: 'other')])))
              ..selection = Selection.single(path: [0], startOffset: 0, endOffset: 5),
          ));
          clipboardWait!.complete();
          await p.frames();
          expect(NoteClipboard.debugCopied!.text, 'other', reason: 'control');
          expect(shape(p.blocks), ['paragraph: above', 'image: ', 'paragraph: below']);
        }, variant: onWindows);

        testWidgets('text alone goes, also when the clipboard has no number after the write (guard)', (t) async {
          final p = await page(t, lines, Selection(start: at([0], 0), end: at([2], 5)));
          NoteClipboard.changeCount = () async => null;
          await cut(p);
          expect(clipboard, 'one\ntwo\nthree');
          expect(shape(p.blocks), ['paragraph: ']);
        }, variant: onWindows);
      }

      for (final (what, selection) in [
        ('a selection', Selection(start: at([0], 1), end: at([1], 2))),
        ('a line', Selection.collapsed(at([1], 1))),
      ]) {
        testWidgets('$what that the clipboard did not take stays', (t) async {
          final p = await page(t, lines, selection);
          clipboardBusy = true;
          await cut(p);
          expect(shape(p.blocks), ['paragraph: one', 'paragraph: two', 'paragraph: three']);
          expect(clipboard, 'before');
          expect(t.takeException(), isNull);
          clipboardBusy = false;
          await cut(p);
          expect(p.text, isNot(contains('two')));
          expect(clipboard, contains('tw'));
        }, variant: onWindows);
      }

      testWidgets('text that the clipboard can not hold whole stays', (t) async {
        final p = await page(t, [
          block('paragraph', text: 'first\u0000second'),
          block('paragraph', text: 'below'),
        ], Selection.single(path: [0], startOffset: 0, endOffset: 12));
        await cut(p);
        expect(p.blocks.first.delta!.toPlainText(), 'first\u0000second');
      }, variant: onWindows);

      testWidgets('text that changed before the clipboard answered stays', (t) async {
        final p = await page(t, lines, Selection.single(path: [1], startOffset: 0, endOffset: 3));
        clipboardWait = Completer();
        await cut(p);
        final selection = p.editor.selection!;
        await p.editor.apply(p.editor.transaction..insertText(p.blocks[1], 1, 'NEW'));
        p.editor.selection = selection;
        clipboardWait!.complete();
        await p.frames();
        expect(shape(p.blocks), ['paragraph: one', 'paragraph: tNEWwo', 'paragraph: three']);
        expect(clipboard, 'two');
      }, variant: onWindows);

      testWidgets('a line goes with the lines inside it on the clipboard, and an empty one goes', (t) async {
        final p = await page(t, [
          block(
            'bulleted_list',
            text: 'one',
            children: [
              block('bulleted_list', text: 'inner'),
              block('bulleted_list', text: 'more'),
            ],
          ),
          block('paragraph', text: ''),
          block('paragraph', text: 'end'),
        ], Selection.collapsed(at([0], 1)));
        await cut(p);
        expect(clipboard, 'one\ninner\nmore');
        expect(shape(p.blocks), ['paragraph: ', 'paragraph: end']);
        p.editor.selection = Selection.collapsed(at([0], 0));
        await cut(p);
        expect(shape(p.blocks), ['paragraph: end']);
        expect(clipboard, 'one\ninner\nmore', reason: 'nothing to copy');
      }, variant: onWindows);
    });
  }

  group('from another program', () {
    Future<NotePage> pasted(
      WidgetTester t, {
      String? html,
      String? text,
      List<Object?>? into,
      List<int> path = const [0],
      int offset = 0,
    }) async {
      useClipboard(t, text);
      NoteClipboard.readHtml = () async => html;
      await t.pumpWidget(const SizedBox()); // the last page, if there was one
      final p = NotePage(t);
      await p.pump(into ?? [block('paragraph', text: '')]);
      await p.edit(path, offset);
      await paste(p);
      return p;
    }

    for (final (name, html, want) in [
      (
        'a browser',
        browserHtml,
        [
          'heading2',
          'paragraph',
          'bulleted_list',
          'bulleted_list',
          'numbered_list',
          'numbered_list',
          'quote',
          'paragraph',
          'divider',
          'table',
          'paragraph',
        ],
      ),
      (
        'Word',
        wordHtml,
        [
          'heading1',
          'heading2',
          'paragraph',
          'bulleted_list',
          'bulleted_list',
          'numbered_list',
          'numbered_list',
          'table',
          'paragraph',
        ],
      ),
      ('Excel', excelHtml, ['table', 'paragraph']),
      ('Google Docs', googleDocsHtml, ['heading1', 'paragraph', 'bulleted_list', 'todo_list', 'todo_list']),
    ]) {
      testWidgets('$name: a clipboard with only HTML pastes its blocks, one Undo takes them back', (t) async {
        final p = await pasted(t, html: html);
        expect([for (final n in p.blocks) '${n.type}${n.attributes['level'] ?? ''}'], want);
        expect(t.takeException(), isNull);
        // It is stored as it is shown.
        final again = const NoteCodec().decode(jsonDecode(p.stored), 1);
        expect(const NoteCodec().snapshotText(again), p.text);
        await undo(p);
        expect(shape(p.blocks), ['paragraph: ']);
      }, variant: onWindows);
    }

    testWidgets('HTML with less text than the plain text is not used', (t) async {
      final p = await pasted(t, html: '<h1>Title</h1>', text: 'Title\nand more');
      expect(shape(p.blocks), ['paragraph: Title', 'paragraph: and more']);
    }, variant: onWindows);

    testWidgets('HTML that adds nothing leaves the plain text, with its empty lines', (t) async {
      final p = await pasted(t, html: '<p>one</p><p>two</p>', text: 'one\n\ntwo');
      expect(shape(p.blocks), ['paragraph: one', 'paragraph: ', 'paragraph: two']);
    }, variant: onWindows);

    testWidgets('a reader that fails leaves the plain text', (t) async {
      useClipboard(t, 'plain');
      NoteClipboard.readHtml = () async => throw PlatformException(code: '0');
      final p = NotePage(t);
      await p.pumpLines(['']);
      await p.edit();
      await paste(p);
      expect(shape(p.blocks), ['paragraph: plain']);
    }, variant: onWindows);

    testWidgets('pasted inside a line it loses none of the line', (t) async {
      const html = '<h2>Title</h2><p>mid <b>dle</b></p>';
      final into = [block('paragraph', text: 'before after'), block('paragraph', text: 'end')];
      var p = await pasted(t, html: html, into: into, offset: 7);
      expect(shape(p.blocks), [
        'paragraph: before ',
        'heading2: Title',
        'paragraph: mid dle{bold}after',
        'paragraph: end',
      ]);
      expect(p.editor.selection, Selection.collapsed(at([2], 7)));

      p = await pasted(t, html: '<p>x <b>y</b></p><hr>', into: into, offset: 7);
      expect(shape(p.blocks), ['paragraph: before x y{bold}', 'divider: ', 'paragraph: after', 'paragraph: end']);
      expect(p.editor.selection, Selection.collapsed(at([2], 0)));

      p = await pasted(t, html: html, into: into);
      expect(shape(p.blocks), ['heading2: Title', 'paragraph: mid dle{bold}before after', 'paragraph: end']);

      p = await pasted(t, html: '<table><tr><td>a</td><td>b</td></tr></table>', into: into, offset: 12);
      expect(shape(p.blocks), ['paragraph: before after', 'table [a, b]', 'paragraph: end']);
      expect(p.editor.selection, Selection.collapsed(at([2], 0)));

      // One formatted line goes into the line.
      p = await pasted(t, html: '<h1>big <i>one</i></h1>', into: into, offset: 7);
      expect(shape(p.blocks), ['paragraph: before big one{italic}after', 'paragraph: end']);
    }, variant: onWindows);

    testWidgets('pasted into a nested list item, a table goes after the list', (t) async {
      final p = await pasted(
        t,
        html: '<p>x</p><table><tr><td>a</td><td>b</td></tr></table>',
        into: [
          block(
            'bulleted_list',
            text: 'one',
            children: [
              block('bulleted_list', text: 'inner'),
              block('bulleted_list', text: 'more'),
            ],
          ),
          block('paragraph', text: 'end'),
        ],
        path: [0, 0],
        offset: 5,
      );
      expect(shape(p.blocks), [
        'bulleted_list: one',
        '  bulleted_list: innerx',
        '  bulleted_list: more',
        'table [a, b]',
        'paragraph: end',
      ]);
    }, variant: onWindows);

    testWidgets('pasted into a table cell, text becomes lines of the cell', (t) async {
      final p = await pasted(
        t,
        html: '<ul><li>one</li><li><b>two</b></li></ul>',
        into: [
          tableBlock([
            ['Tap', 'Sink'],
          ]),
          block('paragraph', text: 'end'),
        ],
        path: [0, 0, 0],
        offset: 3,
      );
      expect(shape(p.blocks), ['table [Tapone\ntwo, Sink]', 'paragraph: end']);
    }, variant: onWindows);

    testWidgets('pasted over a selection, one Undo brings the selected text back', (t) async {
      useClipboard(t, 'x\ny');
      final p = NotePage(t);
      await p.pumpLines(['one', 'two', 'three']);
      await p.edit();
      final selected = Selection(start: at([0], 1), end: at([2], 2));
      for (final html in [null, '<h1>x</h1><p>y</p>']) {
        NoteClipboard.readHtml = () async => html;
        p.editor.selection = selected;
        await paste(p);
        expect(
          shape(p.blocks),
          html == null ? ['paragraph: ox', 'paragraph: yree'] : ['paragraph: o', 'heading1: x', 'paragraph: yree'],
        );
        await undo(p);
        expect(shape(p.blocks), ['paragraph: one', 'paragraph: two', 'paragraph: three']);
      }
    }, variant: onWindows);

    testWidgets('a picture beside tab-separated cells, no HTML: the cells are pasted', (t) async {
      FileClipboard.read = () async => [
        IncomingFile('Pasted image.png', Uint8List.fromList([1, 2, 3])),
      ];
      final p = await pasted(t, text: 'Item\tPrice\r\nTiles\t120\r\n');
      expect(p.blocks.first.type, 'table');
    }, variant: onWindows);

    testWidgets('a picture of copied cells beside them is not pasted instead of them', (t) async {
      FileClipboard.read = () async => [
        IncomingFile('Pasted image.png', Uint8List.fromList([1, 2, 3])),
      ];
      final p = await pasted(t, html: excelHtml, text: 'Item\tPrice\t\r\nTiles\t120.50\ttotal\r\nGrout\t\t\r\n');
      expect(p.blocks.first.type, 'table');
    }, variant: onWindows);

    testWidgets('kept line breaks stay, and too long HTML gives the plain text', (t) async {
      const text = 'Hi\nsecond line\nthird';
      const html = '<div style="white-space: pre-wrap;"><b>Hi</b>\nsecond line\nthird</div>';
      var p = await pasted(t, html: html, text: text);
      expect(shape(p.blocks), ['paragraph: Hi{bold}\nsecond line\nthird']);
      p = await pasted(t, html: '$html${' ' * maxPasteHtmlChars}', text: text);
      expect(shape(p.blocks), ['paragraph: Hi', 'paragraph: second line', 'paragraph: third']);
    }, variant: onWindows);

    testWidgets('nothing in the HTML is fetched', (t) async {
      final p = await pasted(
        t,
        html: '<p><b>x</b></p><img src="https://evil.example/a.png" alt="plan"><p style="background:url(https://evil.example/b)">y</p>',
      );
      expect(shape(p.blocks), ['paragraph: x{bold}', 'paragraph: plan', 'paragraph: y']);
      expect(p.stored, isNot(contains('evil')));
      expect(find.byType(Image), findsNothing);
    }, variant: onWindows);
  });

  group('tab-separated cells', () {
    const cells = 'Item\tPrice\r\nTiles\t120\r\n';

    testWidgets('become a table, one Undo takes it back, Ctrl+Shift+V keeps the lines', (t) async {
      useClipboard(t, cells);
      final p = NotePage(t);
      await p.pumpLines(['']);
      await p.edit();
      await LateEngine(t).type('a');
      await paste(p);
      expect(shape(p.blocks), ['paragraph: a', 'table [Item, Tiles, Price, 120]', 'paragraph: ']);
      await undo(p);
      expect(shape(p.blocks), ['paragraph: a'], reason: 'one step, and not the letter typed just before');
      await p.key(LogicalKeyboardKey.keyV, ctrl: true, shift: true);
      expect(p.blocks.first.delta!.toPlainText(), 'aItem\tPrice');
    }, variant: onWindows);

    testWidgets('fill the cells of a table from the caret on, if they fit', (t) async {
      useClipboard(t, cells);
      final p = NotePage(t);
      await p.pump([
        tableBlock([
          ['a', 'b', 'c'],
          ['d', 'e', 'f'],
          ['g', 'h', 'i'],
        ]),
        block('paragraph', text: 'end'),
      ]);
      await p.edit([0, 4, 0], 1);
      final before = shape(p.blocks);
      await paste(p);
      expect(shape(p.blocks), ['table [a, d, g, b, Item, Tiles, c, Price, 120]', 'paragraph: end']);
      expect(p.editor.selection, Selection.collapsed(at([0, 4, 0], 4)));
      expect(t.takeException(), isNull);
      await undo(p);
      expect(shape(p.blocks), before);

      // Past the edge: below the table, and nothing is lost or overwritten.
      await p.caret([0, 8, 0], 1);
      await paste(p);
      expect(shape(p.blocks), [...before.take(1), 'table [Item, Tiles, Price, 120]', 'paragraph: end']);
    }, variant: onWindows);

    testWidgets('replace a selection that goes on outside the table, they fill no cells', (t) async {
      useClipboard(t, cells);
      final p = NotePage(t);
      await p.pump([
        block('paragraph', text: 'start'),
        tableBlock([
          ['a', 'b'],
          ['c', 'd'],
        ]),
        block('paragraph', text: 'end'),
      ]);
      await p.edit();
      final before = shape(p.blocks);
      for (final selected in [
        Selection(start: at([1, 0, 0], 0), end: at([2], 2)),
        Selection(start: at([2], 2), end: at([1, 0, 0], 0)),
      ]) {
        p.editor.selection = selected;
        await paste(p);
        expect(shape(p.blocks), [
          'paragraph: start',
          'table [, , , ]',
          'table [Item, Tiles, Price, 120]',
          'paragraph: d',
        ]);
        expect(t.takeException(), isNull);
        await undo(p);
        expect(shape(p.blocks), before);
      }
    }, variant: onWindows);

    testWidgets('of a list with its marks become the list', (t) async {
      useClipboard(t, '•\tFirst\n•\tSecond');
      final p = NotePage(t);
      await p.pumpLines(['']);
      await p.edit();
      await paste(p);
      expect(shape(p.blocks), ['bulleted_list: First', 'bulleted_list: Second']);
    }, variant: onWindows);

    testWidgets('a cell that starts with = stays text', (t) async {
      useClipboard(t, '=1+1\tb\nc\td');
      final p = NotePage(t);
      await p.pumpLines(['']);
      await p.edit();
      await paste(p);
      expect(p.stored, isNot(contains('formulaValue')));
      expect(p.text, contains('=1+1'));
    }, variant: onWindows);
  });
}
