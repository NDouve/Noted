// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A click on a link opens Noted's own link dialog (open, edit, copy, remove),
// never appflowy's link menu, which lives in the root overlay where no lock
// reaches it (invariant 3, decisions 0247 and 0250).


import 'dart:async';

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:appflowy_editor/src/editor/toolbar/desktop/items/link/link_menu.dart' show LinkMenu;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/note_light_view.dart' show NoteLightView, lightHitTest;
import 'package:noted_box_note/src/note_link.dart' show linkTextSpanDecorator;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const _href = 'https://click.example/a';

final class _Pulse extends ChangeNotifier {
  void fire() => notifyListeners();
}

final class _LinkModule extends BoxModule<NoteData> {
  _LinkModule(this.options);

  final NoteEditorOptions options;

  @override
  BoxCodec<NoteData> get codec => const NoteCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<NoteData> box) =>
      NoteEditorView(box: box, editable: true, options: options);

  @override
  Widget buildView(BuildContext context, BoxContext<NoteData> box) =>
      NoteEditorView(box: box, editable: false, options: options);
}

BoxRecord _note([List<Map<String, Object?>>? runs, double width = 400]) {
  const codec = NoteCodec();
  final data = NoteData({
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': runs ?? [
              {'insert': 'see '},
              {
                'insert': 'the linked words',
                'attributes': {'href': _href},
              },
              {'insert': ' end'},
            ],
          },
        },
      ],
    },
  });
  return BoxRecord.create(
    id: 'n',
    typeId: NoteCodec.id,
    dataVersion: 1,
    bounds: Bounds(100, 100, width, 40),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r',
  );
}

void main() {
  late CanvasController c;
  late List<MethodCall> platform;
  late List<String> opened;

  setUp(() {
    platform = [];
    opened = [];
    AppFlowyClipboard.lastText = null;
    final before = linkOpener;
    linkOpener = (url) async => opened.add(url);
    addTearDown(() => linkOpener = before);
  });

  Future<void> frames(WidgetTester t, [int n = 6]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pump(WidgetTester t, {NoteEditorOptions options = const NoteEditorOptions(), bool readOnly = false, BoxRecord? note}) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platform.add(call);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final modules = ModuleRegistry()..register(_LinkModule(options), alwaysOn: true, isDefault: true);
    c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(note ?? _note()), modules, readOnly: readOnly);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(body: PageCanvas(controller: c)),
      ),
    );
    await t.pumpAndSettle();
  }

  PageCanvasState canvas(WidgetTester t) => t.state<PageCanvasState>(find.byType(PageCanvas));

  Offset onLink(WidgetTester t) {
    final b = c.page.node('n')!.bounds!;
    return canvas(t).view!.toScreen(Offset(b.x + 80, b.y + 14)) + const Offset(0, CommandToolbar.height);
  }

  // The first click makes the editor; the second one lands on the link.
  Future<EditorState> editNote(WidgetTester t) async {
    final b = c.page.node('n')!.bounds!;
    await t.tapAt(canvas(t).view!.toScreen(Offset(b.x + 380, b.y + 14)) + const Offset(0, CommandToolbar.height));
    await frames(t);
    expect(c.editingId, 'n');
    return t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
  }

  Future<void> clickLink(WidgetTester t) async {
    await t.tapAt(onLink(t));
    // Past the wait for a second click, then the frame that shows the dialog.
    await t.pump(const Duration(milliseconds: 220));
    await frames(t);
  }

  List<Map<String, Object?>> delta(EditorState e) =>
      e.document.root.children.first.delta!.toJson().cast<Map<String, Object?>>();

  final key = find.byKey(const ValueKey('link-address'));

  testWidgets('a click on a link opens Noted\'s dialog with the address and its actions', (t) async {
    await pump(t);
    await editNote(t);
    await clickLink(t);
    expect(key, findsOneWidget);
    expect(t.widget<TextField>(key).controller!.text, _href);
    expect(find.byKey(const ValueKey('link-open')), findsOneWidget);
    expect(find.byKey(const ValueKey('link-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('link-remove')), findsOneWidget);
    // Nothing of appflowy's menu: its field, its buttons.
    expect(find.byType(LinkMenu), findsNothing);
    expect(find.byType(EditableText), findsOneWidget);
  });

  testWidgets('Open link opens the address', (t) async {
    await pump(t);
    await editNote(t);
    await clickLink(t);
    await t.tap(find.byKey(const ValueKey('link-open')));
    await frames(t);
    expect(opened, [_href]);
    expect(key, findsNothing);
  });

  testWidgets('Copy link in an ordinary note writes the clipboard', (t) async {
    await pump(t);
    await editNote(t);
    await clickLink(t);
    await t.tap(find.byKey(const ValueKey('link-copy')));
    await frames(t);
    final sets = platform.where((m) => m.method == 'Clipboard.setData').toList();
    expect(sets, hasLength(1));
    expect((sets.single.arguments as Map)['text'], _href);
    expect(key, findsNothing);
  });

  testWidgets('Copy link with a copy handler goes to it, never the clipboard', (t) async {
    final copied = <String>[];
    await pump(t, options: NoteEditorOptions(copyHandler: (text) {
      copied.add(text);
      return true;
    }));
    await editNote(t);
    await clickLink(t);
    await t.tap(find.byKey(const ValueKey('link-copy')));
    await frames(t);
    expect(copied, [_href]);
    expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
    expect(AppFlowyClipboard.lastText, isNull);
  });

  testWidgets('a refused secure copy keeps the dialog and writes nothing', (t) async {
    final copied = <String>[];
    await pump(t, options: NoteEditorOptions(copyHandler: (text) {
      copied.add(text);
      return false;
    }));
    await editNote(t);
    await clickLink(t);
    await t.tap(find.byKey(const ValueKey('link-copy')));
    await frames(t);
    expect(copied, [_href]);
    expect(key, findsOneWidget);
    expect(platform.where((m) => m.method == 'Clipboard.setData'), isEmpty);
  });

  testWidgets('a copy that ends after the dialog was dismissed closes nothing else', (t) async {
    final done = Completer<bool>();
    var asked = 0;
    await pump(t, options: NoteEditorOptions(copyHandler: (text) {
      asked++;
      return done.future;
    }));
    await editNote(t);
    await clickLink(t);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const Text('a page above'))));
    await t.pumpAndSettle();
    nav.pop();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('link-copy')));
    await t.tap(find.byKey(const ValueKey('link-copy')));
    expect(asked, 1, reason: 'one copy at a time');
    await t.tap(find.text('Cancel'));
    await t.pump(const Duration(milliseconds: 10));
    expect(key, findsOneWidget, reason: 'drawn closing');
    done.complete(true);
    await t.pump();
    await t.pumpAndSettle();
    expect(key, findsNothing);
    expect(find.byType(PageCanvas), findsOneWidget);
  });

  testWidgets('Remove link takes the link off the text', (t) async {
    await pump(t);
    final editor = await editNote(t);
    await clickLink(t);
    await t.tap(find.byKey(const ValueKey('link-remove')));
    await frames(t);
    expect(delta(editor), [
      {'insert': 'see the linked words end'},
    ]);
  });

  testWidgets('editing the address in the dialog changes the link', (t) async {
    await pump(t);
    final editor = await editNote(t);
    await clickLink(t);
    await t.enterText(key, 'other.example');
    await t.tap(find.byKey(const ValueKey('link-save')));
    await frames(t);
    expect(delta(editor)[1]['attributes'], {'href': 'https://other.example'});
  });

  testWidgets('a second click, or Ctrl+click, opens the link without the dialog', (t) async {
    await pump(t);
    await editNote(t);
    await t.tapAt(onLink(t));
    await t.pump(const Duration(milliseconds: 40));
    await t.tapAt(onLink(t));
    await frames(t);
    expect(opened, [_href]);
    expect(key, findsNothing);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tapAt(onLink(t));
    await frames(t);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(opened, [_href, _href]);
    expect(key, findsNothing);
  });

  testWidgets('the lock closes the dialog and clears the address', (t) async {
    final lock = _Pulse();
    addTearDown(lock.dispose);
    await pump(t, options: NoteEditorOptions(lockSignal: lock, copyHandler: (_) => true, privateInput: true));
    await editNote(t);
    await clickLink(t);
    expect(key, findsOneWidget);
    final controller = t.widget<TextField>(key).controller!;
    lock.fire();
    await frames(t);
    expect(key, findsNothing);
    expect(controller.text, isEmpty);
    expect(find.byType(EditableText), findsNothing);
  });

  testWidgets('a lock just after a click on a link: no dialog opens', (t) async {
    final lock = _Pulse();
    addTearDown(lock.dispose);
    await pump(t, options: NoteEditorOptions(lockSignal: lock, copyHandler: (_) => true, privateInput: true));
    await editNote(t);
    await t.tapAt(onLink(t));
    await t.pump(const Duration(milliseconds: 20));
    lock.fire();
    await t.pump(const Duration(milliseconds: 220));
    await frames(t);
    expect(key, findsNothing);
  });

  testWidgets('an editor that goes just after a click on a link leaves no timer', (t) async {
    await pump(t);
    await editNote(t);
    await t.tapAt(onLink(t));
    await t.pump(const Duration(milliseconds: 20));
    // The test fails if a timer is still pending when it ends.
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('in an encrypted box the field turns keyboard learning off', (t) async {
    await pump(t, options: NoteEditorOptions(copyHandler: (_) => true, privateInput: true));
    await editNote(t);
    await clickLink(t);
    final field = t.widget<EditableText>(find.byType(EditableText));
    expect(field.enableIMEPersonalizedLearning, isFalse);
    expect(field.enableSuggestions, isFalse);
    expect(field.autocorrect, isFalse);
  });

  testWidgets('the wait for a second click ends harmlessly when the editor is gone first', (t) async {
    await pump(t);
    await editNote(t);
    await t.tapAt(onLink(t));
    await t.pump(const Duration(milliseconds: 50));
    // The note goes back to its light view, and its editor is disposed.
    c.delete('n');
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await frames(t);
    expect(t.takeException(), isNull);
    expect(key, findsNothing);
  });

  testWidgets('appflowy\'s link menu can\'t be opened from Noted: its entry point goes to the dialog', (t) async {
    await pump(t);
    final editor = await editNote(t);
    editor.selection = Selection.single(path: [0], startOffset: 4, endOffset: 20);
    await frames(t);
    final context = t.element(find.byType(AppFlowyEditor));
    showLinkMenu(context, editor, editor.selection!, true);
    await frames(t);
    expect(find.byType(LinkMenu), findsNothing);
    expect(key, findsOneWidget);
  });

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    testWidgets('a double click (${kind.name}) opens the link and no dialog', (t) async {
      await pump(t);
      await editNote(t);
      await t.tapAt(onLink(t), kind: kind);
      await t.pump(const Duration(milliseconds: 80));
      await t.tapAt(onLink(t), kind: kind);
      await t.pump(const Duration(milliseconds: 300));
      await frames(t);
      expect(opened, [_href]);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('a single click (${kind.name}) opens exactly one dialog', (t) async {
      await pump(t);
      await editNote(t);
      await t.tapAt(onLink(t), kind: kind);
      await t.pump(const Duration(milliseconds: 220));
      await frames(t);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(opened, isEmpty);
    });
  }

  testWidgets('a click with Shift held opens no dialog and no link', (t) async {
    await pump(t);
    final editor = await editNote(t);
    editor.selection = Selection.collapsed(Position(path: [0], offset: 1));
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.tapAt(onLink(t), kind: PointerDeviceKind.mouse);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump(const Duration(milliseconds: 300));
    await frames(t);
    expect(find.byType(AlertDialog), findsNothing);
    expect(opened, isEmpty);
  });

  for (final (how, close) in <(String, Future<void> Function(WidgetTester t))>[
    ('Escape', (t) => t.sendKeyEvent(LogicalKeyboardKey.escape)),
    ('Cancel', (t) => t.tap(find.text('Cancel'))),
  ]) {
    testWidgets('$how in the link dialog (click) puts the selection and the keyboard back', (t) async {
      await pump(t);
      final editor = await editNote(t);
      await clickLink(t);
      expect(key, findsOneWidget);
      await close(t);
      await frames(t);
      expect(key, findsNothing);
      expect(editor.selection, Selection.collapsed(Position(path: [0], offset: 20)), reason: 'at the end of the link: typing does not replace it');
      expect(t.testTextInput.hasAnyClients, isTrue, reason: 'the editor has the keyboard');
    });

    testWidgets('$how in the link dialog (Ctrl+K) puts the selection and the keyboard back', (t) async {
      await pump(t);
      final editor = await editNote(t);
      editor.selection = Selection.collapsed(Position(path: [0], offset: 2));
      await frames(t);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await frames(t);
      expect(key, findsOneWidget);
      await close(t);
      await frames(t);
      expect(editor.selection, Selection.collapsed(Position(path: [0], offset: 2)));
      expect(t.testTextInput.hasAnyClients, isTrue);
    });
  }

  // One click on a link does the same in every note (0267): also in the light
  // view (a note not yet entered) and in one that can't be edited.
  Future<void> withKey(WidgetTester t, LogicalKeyboardKey held, Future<void> Function() body) async {
    await t.sendKeyDownEvent(held);
    await body();
    await t.sendKeyUpEvent(held);
  }

  Future<void> doubleClick(WidgetTester t, PointerDeviceKind kind) async {
    await t.tapAt(onLink(t), kind: kind);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(onLink(t), kind: kind);
    await t.pump(const Duration(milliseconds: 300));
    await frames(t);
  }

  void expectViewDialog(WidgetTester t) {
    expect(t.widget<TextField>(key).controller!.text, _href);
    expect(t.widget<TextField>(key).readOnly, isTrue);
    expect(find.byKey(const ValueKey('link-open')), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);
    expect(find.byKey(const ValueKey('link-save')), findsNothing);
    expect(find.byKey(const ValueKey('link-remove')), findsNothing);
  }

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    testWidgets('light view: one click (${kind.name}) enters the note, selects the link and opens the dialog', (t) async {
      await pump(t);
      await t.tapAt(onLink(t), kind: kind);
      await t.pump(const Duration(milliseconds: 100));
      expect(c.editingId, 'n');
      expect(key, findsNothing, reason: 'still waiting for a second click');
      await t.pump(const Duration(milliseconds: 120));
      await frames(t);
      expect(key, findsOneWidget);
      expect(find.byKey(const ValueKey('link-remove')), findsOneWidget);
      expect(opened, isEmpty);
      await t.tap(find.text('Cancel'));
      await frames(t);
      final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
      // The link was selected, so the caret is at its end, in the note entered.
      expect(editor.selection, Selection.collapsed(Position(path: [0], offset: 20)));
      expect(c.editingId, 'n');
      expect(t.testTextInput.hasAnyClients, isTrue);
    });

    testWidgets('light view: a double click (${kind.name}) opens the link once and no dialog', (t) async {
      await pump(t);
      await doubleClick(t, kind);
      expect(opened, [_href]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(c.editingId, 'n');
    });

    testWidgets('read-only: one click (${kind.name}) shows the address, with nothing that changes the note', (t) async {
      await pump(t, readOnly: true);
      await t.tapAt(onLink(t), kind: kind);
      await t.pump(const Duration(milliseconds: 100));
      expect(key, findsNothing);
      await t.pump(const Duration(milliseconds: 120));
      await frames(t);
      expectViewDialog(t);
      expect(opened, isEmpty);
      await t.tap(find.text('Close'));
      await frames(t);
      expect(key, findsNothing);
      expect(opened, isEmpty);
    });

    testWidgets('read-only: a double click (${kind.name}) opens the link once and no dialog', (t) async {
      await pump(t, readOnly: true);
      await doubleClick(t, kind);
      expect(opened, [_href]);
      expect(find.byType(AlertDialog), findsNothing);
    });
  }

  // Codex 2026-12-29 R-6: a link is the place it starts at, not its address.
  testWidgets('read-only: a click on each of two links to one address in one paragraph is not a double click', (t) async {
    Map<String, Object?> link(String text) => {
      'insert': text,
      'attributes': {'href': _href},
    };
    await pump(t, readOnly: true, note: _note([link('first'), {'insert': ' and '}, link('second')]));
    final b = c.page.node('n')!.bounds!;
    // Where each link is on the screen, by the text offset it starts at.
    final at = <int, Offset>{};
    final root = t.renderObject(find.byType(NoteLightView));
    for (var x = 4.0; x < b.width; x += 4) {
      final p = canvas(t).view!.toScreen(Offset(b.x + x, b.y + 14)) + const Offset(0, CommandToolbar.height);
      if (lightHitTest(root, p)?.linkStart case final start?) at.putIfAbsent(start, () => p + const Offset(4, 0));
    }
    expect(at.keys, [0, 10]);

    await t.tapAt(at[0]!);
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(at[10]!);
    await t.pump(const Duration(milliseconds: 100));
    expect(opened, isEmpty);
    expect(key, findsNothing, reason: 'the second link waits for its own second click');
    await t.pump(const Duration(milliseconds: 120));
    await frames(t);
    expectViewDialog(t);
    expect(opened, isEmpty);
    await t.tap(find.text('Close'));
    await frames(t);

    await t.tapAt(at[10]!);
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(at[10]!);
    await frames(t);
    expect(opened, [_href]);
    expect(key, findsNothing);
  });

  // Codex 2026-12-29 R-12: a link is its place and its address together.
  for (final readOnly in [true, false]) {
    testWidgets('${readOnly ? 'read-only' : 'editor'}: the address changes between two clicks: the second is a first click', (t) async {
      const other = 'https://click.example/changed';
      await pump(t, readOnly: readOnly);
      final editor = readOnly ? null : await editNote(t);
      await t.tapAt(onLink(t));
      await t.pump(const Duration(milliseconds: 50));
      if (editor == null) {
        // As a change from another computer comes in.
        c.readOnly = false;
        c.replaceBoxData({
          'n': const NoteCodec().decode(
            (_note([
              {'insert': 'see '},
              {
                'insert': 'the linked words',
                'attributes': {'href': other},
              },
              {'insert': ' end'},
            ]).data!.decode()! as Map).cast<String, Object?>(),
            1,
          ),
        });
        c.readOnly = true;
      } else {
        await editor.apply(
          editor.transaction..formatText(editor.document.nodeAtPath([0])!, 4, 16, {AppFlowyRichTextKeys.href: other}),
        );
      }
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(onLink(t));
      await t.pump(const Duration(milliseconds: 50));
      expect(opened, isEmpty, reason: 'nobody clicked the new address twice');
      expect(key, findsNothing);
      await t.pump(const Duration(milliseconds: 170));
      await frames(t);
      expect(key, findsOneWidget);
      expect(opened, isEmpty);
      await t.tap(find.byKey(const ValueKey('link-open')));
      await frames(t);
      expect(opened, [other]);
      expect(key, findsNothing);
    });
  }

  testWidgets('read-only: Open link in the dialog opens the address', (t) async {
    await pump(t, readOnly: true);
    await clickLink(t);
    await t.tap(find.byKey(const ValueKey('link-open')));
    await frames(t);
    expect(opened, [_href]);
    expect(key, findsNothing);
  });

  testWidgets('read-only with its editor there: one click shows the same dialog, a double click opens', (t) async {
    await pump(t, readOnly: true);
    // A click beside the link mounts the (read-only) editor.
    final b = c.page.node('n')!.bounds!;
    await t.tapAt(canvas(t).view!.toScreen(Offset(b.x + 380, b.y + 14)) + const Offset(0, CommandToolbar.height));
    await frames(t);
    expect(find.byType(AppFlowyEditor), findsOneWidget);
    await clickLink(t);
    expectViewDialog(t);
    expect(opened, isEmpty);
    await t.tap(find.text('Close'));
    await frames(t);
    await doubleClick(t, PointerDeviceKind.mouse);
    expect(opened, [_href]);
    expect(find.byType(AlertDialog), findsNothing);
  });

  for (final readOnly in [false, true]) {
    final where = readOnly ? 'read-only' : 'light view';
    testWidgets('$where: Ctrl or Cmd opens the link, Shift does neither', (t) async {
      await pump(t, readOnly: readOnly);
      await withKey(t, LogicalKeyboardKey.shiftLeft, () async {
        await t.tapAt(onLink(t));
        await t.pump(const Duration(milliseconds: 300));
        await frames(t);
      });
      expect(opened, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      // A new note: the click with Shift entered this one.
      await t.pumpWidget(const SizedBox());
      await pump(t, readOnly: readOnly);
      await withKey(t, LogicalKeyboardKey.shiftLeft, () async {
        await withKey(t, LogicalKeyboardKey.controlLeft, () async {
          await t.tapAt(onLink(t));
          await t.pump(const Duration(milliseconds: 300));
          await frames(t);
        });
      });
      expect(opened, isEmpty, reason: 'Ctrl+Shift');
      await t.pumpWidget(const SizedBox());
      for (final held in [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.metaLeft]) {
        opened.clear();
        await pump(t, readOnly: readOnly);
        await withKey(t, held, () async {
          await t.tapAt(onLink(t));
          await t.pump(const Duration(milliseconds: 300));
          await frames(t);
        });
        expect(opened, [_href]);
        expect(find.byType(AlertDialog), findsNothing);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('$where: a lock just after the click leaves no dialog', (t) async {
      final lock = _Pulse();
      addTearDown(lock.dispose);
      await pump(t, readOnly: readOnly, options: NoteEditorOptions(lockSignal: lock, copyHandler: (_) => true, privateInput: true));
      await t.tapAt(onLink(t));
      await t.pump(const Duration(milliseconds: 20));
      lock.fire();
      await t.pump(const Duration(milliseconds: 220));
      await frames(t);
      expect(key, findsNothing);
    });
  }

  testWidgets('a lock closes the read-only dialog and clears the address', (t) async {
    final lock = _Pulse();
    addTearDown(lock.dispose);
    await pump(t, readOnly: true, options: NoteEditorOptions(lockSignal: lock, copyHandler: (_) => true, privateInput: true));
    await clickLink(t);
    final controller = t.widget<TextField>(key).controller!;
    lock.fire();
    await frames(t);
    expect(key, findsNothing);
    expect(controller.text, isEmpty);
  });

  // In the light view the link is what is drawn under the pointer, to the
  // edges of its first and last letter, as in the editor.
  final link = {
    'insert': 'linked',
    'attributes': {'href': _href},
  };
  for (final (where, runs, width) in <(String, List<Map<String, Object?>>, double)>[
    ('in a line', [{'insert': 'ab '}, link, {'insert': ' cd'}], 400),
    ('at the start of a line', [link, {'insert': ' tail'}], 400),
    ('at the end of a line', [{'insert': 'head '}, link], 400),
    (
      'wrapping',
      [
        {'insert': 'see '},
        {
          'insert': 'a link long enough to wrap over lines',
          'attributes': {'href': _href},
        },
        {'insert': ' end'},
      ],
      220,
    ),
  ]) {
    testWidgets('light view: a link $where is hit to the edges of its glyphs and no further', (t) async {
      await pump(t, note: _note(runs, width));
      final paragraph = t.renderObject<RenderParagraph>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('link')),
      );
      final text = paragraph.text.toPlainText();
      var start = 0;
      var length = 0;
      var at = 0;
      for (final run in runs) {
        final n = (run['insert']! as String).length;
        if (run['attributes'] != null) (start, length) = (at, n);
        at += n;
      }
      List<Rect> glyphs(int from, int to) => [
        for (final b in paragraph.getBoxesForSelection(TextSelection(baseOffset: from, extentOffset: to)))
          Rect.fromPoints(paragraph.localToGlobal(b.toRect().topLeft), paragraph.localToGlobal(b.toRect().bottomRight)),
      ];
      final root = t.renderObject(find.byType(NoteLightView));
      String? hrefAt(Offset p) => lightHitTest(root, p)?.href;
      // Each letter of the text, near both its edges: only the link's are it.
      for (var i = 0; i < text.length; i++) {
        final rect = glyphs(i, i + 1).firstOrNull;
        if (rect == null || rect.width < 3) continue;
        final expected = i >= start && i < start + length ? _href : null;
        expect(hrefAt(Offset(rect.left + 1, rect.center.dy)), expected, reason: 'left half of "${text[i]}" at $i');
        expect(hrefAt(Offset(rect.right - 1, rect.center.dy)), expected, reason: 'right half of "${text[i]}" at $i');
      }
      if (where == 'wrapping') expect(glyphs(start, start + length).map((r) => r.top).toSet().length, greaterThan(1));
    });
  }

  for (final readOnly in [false, true]) {
    final where = readOnly ? 'read-only' : 'light view';
    for (final (edge, offset, isLink) in [
      ('the right half of the last letter', 19, true),
      ('the right half of the letter before it', 3, false),
    ]) {
      testWidgets('$where: a click on $edge ${isLink ? 'is' : 'is not'} a click on the link', (t) async {
        await pump(t, readOnly: readOnly);
        final paragraph = t.renderObject<RenderParagraph>(
          find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('linked')),
        );
        final b = paragraph.getBoxesForSelection(TextSelection(baseOffset: offset, extentOffset: offset + 1)).single.toRect();
        await t.tapAt(paragraph.localToGlobal(Offset(b.right - 2, b.center.dy)));
        await t.pump(const Duration(milliseconds: 220));
        await frames(t);
        expect(t.takeException(), isNull);
        expect(key, isLink ? findsOneWidget : findsNothing);
      });
    }
  }

  testWidgets('clicks on two links within 200 ms are two first clicks: neither link opens', (t) async {
    Map<String, Object?> para(String text, String href) => {
      'type': 'paragraph',
      'data': {
        'delta': [
          {
            'insert': text,
            'attributes': {'href': href},
          },
        ],
      },
    };
    final editor = EditorState(
      document: Document.fromJson({
        'document': {
          'type': 'page',
          'children': [para('one', 'https://one.example'), para('two', 'https://two.example')],
        },
      }),
    );
    addTearDown(editor.dispose);
    final menus = <String>[];
    final decorate = linkTextSpanDecorator(
      editor,
      onMenu: (_, node, _, _) async => menus.add(node.delta!.toPlainText()),
    );
    late BuildContext context;
    await t.pumpWidget(
      Builder(
        builder: (c) {
          context = c;
          return const SizedBox();
        },
      ),
    );
    void click(int n) {
      final node = editor.document.root.children[n];
      final op = node.delta!.single as TextInsert;
      const plain = TextSpan(text: '');
      final span = decorate(context, node, 0, op, plain, plain) as TextSpan;
      (span.recognizer! as TapGestureRecognizer).onTap!();
    }

    click(0);
    await t.pump(const Duration(milliseconds: 50));
    click(1);
    await t.pump(const Duration(milliseconds: 300));
    await t.pump();
    expect(opened, isEmpty);
    expect(menus, ['two']);
    click(1);
    click(1);
    expect(opened, ['https://two.example']);
  });
}
