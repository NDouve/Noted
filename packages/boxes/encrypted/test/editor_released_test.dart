// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: the unlocked box's editor state (its document, undo history and
// text) is reachable from nowhere once the box locks or goes away, after a full
// garbage collection, whatever the user did in it first. Anything global that
// kept it (a focus node, the last text input connection, a menu, a clipboard
// hook, a pending paste) keeps the weak reference alive and fails the test.
//
// The control pins the editor state with a global, so the check can fail.
//
// To see what holds a failing scenario:
// `flutter test --enable-vmservice --dart-define=paths=true <this file>`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:appflowy_editor/appflowy_editor.dart';
// ignore: implementation_imports
import 'package:appflowy_editor/src/editor/util/file_picker/file_picker_service.dart';
// The editor's own picker result, for a fake one (no dependency of the module).
// ignore: depend_on_referenced_packages
import 'package:file_picker/file_picker.dart' show PlatformFile;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC, formattedRetainingPath;
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_note/src/math_blocks.dart' show MathView;
import 'package:noted_box_note/src/note_commands.dart' show NoteCommandFocus;
import 'package:noted_box_note/src/note_link.dart' show linkMenuDelay;
import 'package:noted_canvas/noted_canvas.dart';

import 'collected.dart';
import 'support.dart';

const pass = 'first passphrase';

Object? pinned; // the positive control

/// The slash menu of an encrypted box has no Image item (the menu's address
/// field is neither private input nor behind the secure copy), but the
/// vendored menu still must let go of the editor, so the tests open it by
/// running appflowy's own Image item.
final class _StubMenu implements SelectionMenuService {
  @override
  Alignment get alignment => Alignment.topLeft;
  @override
  Offset get offset => Offset.zero;
  @override
  SelectionMenuStyle get style => SelectionMenuStyle.light;
  @override
  void dismiss() {}
  @override
  Future<void> show() async {}
  @override
  (double?, double?, double?, double?) getPosition() => (100, 100, null, null);
}

Future<void> showImageMenuOf(WidgetTester t) async {
  final item = standardSelectionMenuItems.firstWhere((i) => i.keywords.contains('image'));
  final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
  await item.handler(editor, _StubMenu(), t.element(find.byType(AppFlowyEditor)));
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
  expect(find.byType(UploadImageMenu), findsOneWidget);
}

// Not async, as [_holdAndCollect].
List<WeakReference<Object>> _textsOf(WidgetTester t) {
  final document = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState.document;
  final note = t.widget<NoteEditorView>(find.byType(NoteEditorView)).box.data;
  Iterable<Node> nodes(Node node) => [node, for (final child in node.children) ...nodes(child)];
  return [
    WeakReference(document),
    for (final node in nodes(document.root)) WeakReference(node),
    WeakReference(note),
    WeakReference(note.document),
  ];
}

// Whether [weak] is still there when only [hold] has it, which takes it from
// [pinned]. Not async: an async function's own frame could keep it.
@pragma('vm:never-inline')
bool _holdAndCollect(WeakReference<EditorState> weak, void Function(EditorState editor) hold) {
  _hold(hold);
  collectGarbage([weak]);
  return weak.target != null;
}

@pragma('vm:never-inline')
void _hold(void Function(EditorState editor) hold) {
  hold(pinned! as EditorState);
  pinned = null;
}

void main() {
  late FakeEncryptedAccess access;
  late ModuleRegistry modules;
  late GlobalKey<PageCanvasState> key;
  Completer<void>? clipGate;
  var clipReads = 0; // Clipboard.getData calls the mock has seen
  var imageReads = 0; // FileClipboard.read calls of a gated image paste
  // What holds the box's text without its editor: the document, its nodes and the
  // decoded note. (Strings and Deltas: text_released_test.dart.)
  var texts = <WeakReference<Object>>[];

  setUp(() {
    debugAllowWeakKdf = true;
    key = GlobalKey<PageCanvasState>();
    access = FakeEncryptedAccess(context: () => key.currentContext);
    modules = ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(EncryptedModule(access: access, derive: fakeDerive));
    clipGate = null;
    clipReads = 0;
    imageReads = 0;
    pinned = null;
    texts = [];
  });

  void expectTextReleased() =>
      expect(texts.where((w) => w.target != null), isEmpty, reason: 'something still holds the text');

  Finder k(String id) => find.byKey(ValueKey(id));
  Future<void> frames(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Map<String, Object?> para(List<Object?> delta) => {'type': 'paragraph', 'data': {'delta': delta}};

  String inner({bool table = false}) => bodyPlaintext('noted.note', 1, jsonEncode({
    'document': {'type': 'page', 'children': [
      para([
        {'insert': 'SECRETLINK', 'attributes': {'href': 'https://secret.example/token'}},
        {'insert': ' tail of the line'},
      ]),
      {'type': 'math_equation', 'data': {'formula': 'SECRETX'}},
      if (table)
        {
          'type': 'table',
          'data': {'colsLen': 1, 'rowsLen': 1, 'colDefaultWidth': 80.0, 'rowDefaultHeight': 40.0, 'colMinimumWidth': 40.0, 'borderWidth': 2.0},
          'children': [
            {'type': 'table/cell', 'data': {'colPosition': 0, 'rowPosition': 0}, 'children': [para([{'insert': '=1+1'}])]},
          ],
        },
    ]},
  }));

  // With [beside], a second box 'f' that stays locked.
  Future<CanvasController> open(WidgetTester t, {bool table = false, bool beside = false}) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        clipReads++;
        await clipGate?.future;
        return {'text': 'pasted'};
      }
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final (data, _) = await sealedData(passphrase: pass, inner: inner(table: table));
    final (other, _) = await sealedData(passphrase: pass, inner: inner());
    final c = CanvasController(
      pageOf([encryptedRecord('e', data), if (beside) encryptedRecord('f', other, y: 600)]),
      modules,
      onChanged: (_) {},
    );
    await t.pumpWidget(MaterialApp(
      theme: notedThemeData(Brightness.light),
      localizationsDelegates: noteLocalizationsDelegates,
      home: Scaffold(body: PageCanvas(key: key, controller: c)),
    ));
    await t.pumpAndSettle();
    await t.tap(k('enc-unlock').first);
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), pass);
    await t.tap(k('enc-ok'));
    await t.pumpAndSettle();
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true)) + const Offset(150, 8));
    await frames(t);
    expect(find.byType(AppFlowyEditor), findsOneWidget);
    texts = _textsOf(t);
    return c;
  }

  EditorState ed(WidgetTester t) => t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t);
  }

  Future<void> clickLink(WidgetTester t) async {
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
    await t.pump(const Duration(milliseconds: 220));
    await frames(t);
  }

  // What the user did in the unlocked box before the end, with whether the
  // document has a table (its menus and measuring listen to the nodes).
  final scenarios = <String, ({bool table, Future<void> Function(WidgetTester t) run})>{
    'just the caret': (table: false, run: (t) async {}),
    'typing in a table': (
      table: true,
      run: (t) async {
        await ed(t).insertTextAtCurrentSelection('TYPEDSECRET');
        await frames(t);
      },
    ),
    'IME composition in progress': (
      table: false,
      run: (t) async {
        t.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: ' xy',
            selection: TextSelection.collapsed(offset: 3),
            composing: TextRange(start: 2, end: 3),
          ),
        );
        await frames(t);
      },
    ),
    'undo and redo': (
      table: false,
      run: (t) async {
        await ed(t).insertTextAtCurrentSelection('typed');
        await frames(t);
        await ctrl(t, LogicalKeyboardKey.keyZ);
        await ctrl(t, LogicalKeyboardKey.keyY);
      },
    ),
    'secure copy of a selection': (
      table: false,
      run: (t) async {
        ed(t).selection = Selection(start: Position(path: [0]), end: Position(path: [0], offset: 6));
        await frames(t);
        await ctrl(t, LogicalKeyboardKey.keyC);
        expect(access.copies, isNotEmpty);
      },
    ),
    'slash menu open': (
      table: false,
      run: (t) async {
        final slash = t
            .widget<AppFlowyEditor>(find.byType(AppFlowyEditor))
            .characterShortcutEvents
            .singleWhere((e) => e.character == '/');
        await slash.execute(ed(t));
        await frames(t);
        expect(find.byType(SelectionMenuWidget), findsOneWidget);
      },
    ),
    'image menu open (appflowy\'s Image item)': (
      table: false,
      run: (t) async {
        await showImageMenuOf(t);
        expect(find.byType(UploadImageMenu), findsOneWidget);
      },
    ),
    'link dialog open (Ctrl+K)': (
      table: false,
      run: (t) async {
        await ctrl(t, LogicalKeyboardKey.keyK);
        expect(k('link-address'), findsOneWidget);
      },
    ),
    'equation dialog open': (
      table: false,
      run: (t) async {
        await t.tap(find.byType(MathView).first);
        await frames(t);
        expect(k('math-source'), findsOneWidget);
      },
    ),
    'window resized (metrics debounce)': (
      table: false,
      run: (t) async {
        t.view.physicalSize = const Size(1390, 890);
        await t.pump();
      },
    ),
    'paste answered after the lock': (
      table: false,
      run: (t) async {
        clipGate = Completer<void>();
        await ctrl(t, LogicalKeyboardKey.keyV);
      },
    ),
  };

  // How the box ends, each with and without the link menu (a click on the
  // link) open when it does.
  final ends = <String, Future<void> Function(WidgetTester t, CanvasController c)>{
    'lock all': (t, c) async => access.lockAllNow(),
    'the box\'s own Lock': (t, c) async => t.widget<IconButton>(k('enc-lock')).onPressed!(),
    'the box deleted': (t, c) async => c.delete('e'),
    'a page switch': (t, c) async => t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        localizationsDelegates: noteLocalizationsDelegates,
        home: Scaffold(
          body: PageCanvas(
            key: key,
            controller: CanvasController(pageOf([], id: 'q'), modules, onChanged: (_) {}),
          ),
        ),
      ),
    ),
  };

  Future<void> expectReleased(WidgetTester t, WeakReference<EditorState> weak, String name, {required bool held}) async {
    await t.pumpAndSettle();
    clipGate?.complete();
    await frames(t);
    expect(find.byType(AppFlowyEditor), findsNothing);
    expect(find.byType(UploadImageMenu), findsNothing);
    expect(k('link-address'), findsNothing);
    expect(k('math-source'), findsNothing);
    expect(NoteCommandFocus.active.value, isNull);
    expect(AppFlowyClipboard.lastText, isNull);
    // The test binding's own frame records go with a few more frames.
    await t.pump(const Duration(seconds: 2));
    collectGarbage([weak, ...texts]);
    if (!held) expectTextReleased();
    final reachable = weak.target != null;
    if (reachable && !held && const bool.fromEnvironment('paths')) {
      HttpOverrides.global = null;
      final path = await t.runAsync(() => formattedRetainingPath(weak));
      debugPrint('Retaining path [$name]: $path');
    }
    expect(reachable, held, reason: held ? 'the control is pinned by a global' : 'something still holds the editor state');
  }

  testWidgets('control: an editor state pinned by a global is still reachable after the lock', (t) async {
    await open(t);
    final weak = WeakReference<EditorState>(ed(t));
    pinned = ed(t);
    access.lockAllNow();
    await expectReleased(t, weak, 'control', held: true);
  });

  scenarios.forEach((name, scenario) {
    testWidgets('released after lock all: $name', (t) async {
      await open(t, table: scenario.table);
      final weak = WeakReference<EditorState>(ed(t));
      await scenario.run(t);
      access.lockAllNow();
      await expectReleased(t, weak, name, held: false);
    });
  });

  // A clipboard answer that has not come yet must not keep the editor state
  // alive: the editor is collected while the request is pending, and the late
  // answer then pastes nothing.
  Completer<void> gateImages() {
    final gate = Completer<void>();
    FileClipboard.read = () async {
      imageReads++;
      await gate.future;
      return [IncomingFile('SECRET.png', Uint8List.fromList([1, 2, 3]))];
    };
    return gate;
  }

  Future<void> ctrlShiftV(WidgetTester t) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyV);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames(t);
  }

  final pending = <String, ({bool table, Completer<void> Function() gate, Future<void> Function(WidgetTester t) paste})>{
    'text': (table: false, gate: () => clipGate = Completer<void>(), paste: (t) => ctrl(t, LogicalKeyboardKey.keyV)),
    'image': (table: false, gate: gateImages, paste: (t) => ctrl(t, LogicalKeyboardKey.keyV)),
    'plain text (Ctrl+Shift+V)': (table: false, gate: () => clipGate = Completer<void>(), paste: ctrlShiftV),
    'context menu': (
      table: false,
      gate: () => clipGate = Completer<void>(),
      paste: (t) async {
        final editor = ed(t);
        handlePaste(editor);
      },
    ),
    'table formula': (
      table: true,
      gate: () => clipGate = Completer<void>(),
      paste: (t) async {
        // The formula cell (the table is the third block, its first cell the
        // first), copied whole, then pasted over itself.
        ed(t).selection = Selection(start: Position(path: [2, 0, 0]), end: Position(path: [2, 0, 0], offset: 4));
        await frames(t);
        await ctrl(t, LogicalKeyboardKey.keyC);
        await ctrl(t, LogicalKeyboardKey.keyV);
      },
    ),
  };

  pending.forEach((name, how) {
    ends.forEach((endName, end) {
      testWidgets('a pending $name paste does not keep the editor after $endName', (t) async {
        final read = FileClipboard.read;
        addTearDown(() => FileClipboard.read = read);
        final c = await open(t, table: how.table);
        final weak = WeakReference<EditorState>(ed(t));
        final nodes = c.page.nodes.length;
        final gate = how.gate();
        await how.paste(t);
        // The request is really pending when the box ends.
        expect(name == 'image' ? imageReads : clipReads, greaterThanOrEqualTo(1), reason: 'the $name paste never asked the clipboard');
        await end(t, c);
        await t.pumpAndSettle();
        await t.pump(const Duration(seconds: 2));
        collectGarbage([weak, ...texts]);
        expectTextReleased();
        expect(weak.target, isNull, reason: 'the pending $name paste still holds the editor state');
        gate.complete();
        await frames(t);
        expect(t.takeException(), isNull);
        expect(c.page.nodes.length, endName == 'the box deleted' ? nodes - 1 : nodes);
      });
    });
  });

  // The same for a secure copy that has not answered yet, from Cut and from
  // Copy: the waiting frame keeps a weak reference to the editor and no text.
  for (final key in [LogicalKeyboardKey.keyX, LogicalKeyboardKey.keyC]) {
    final what = key == LogicalKeyboardKey.keyX ? 'Cut' : 'Copy';
    ends.forEach((endName, end) {
      testWidgets('a pending secure $what does not keep the editor after $endName', (t) async {
        final c = await open(t);
        final weak = WeakReference<EditorState>(ed(t));
        final nodes = c.page.nodes.length;
        // Plain text after the link: a Cut of a link is refused (R1, task 2 of
        // run 2026-12-18-01), and this test needs a Cut that waits.
        ed(t).selection = Selection(start: Position(path: [0], offset: 11), end: Position(path: [0], offset: 15));
        await frames(t);
        final gate = access.secureCopyGate = Completer<void>();
        await ctrl(t, key);
        expect(access.secureCopyAsks, 1, reason: 'the $what never asked the secure copy');
        await end(t, c);
        await t.pumpAndSettle();
        await t.pump(const Duration(seconds: 2));
        collectGarbage([weak, ...texts]);
        if (weak.target != null && const bool.fromEnvironment('paths')) {
          HttpOverrides.global = null;
          debugPrint('Retaining path [$what, $endName]: ${await t.runAsync(() => formattedRetainingPath(weak))}');
        }
        expectTextReleased();
        expect(weak.target, isNull, reason: 'the pending secure $what still holds the editor state');
        if (!gate.isCompleted) gate.complete();
        await frames(t);
        expect(t.takeException(), isNull);
        expect(c.page.nodes.length, endName == 'the box deleted' ? nodes - 1 : nodes);
      });
    });
  }

  // The post-frame work of a table (its row heights) runs after the editor
  // went in, in the frame that removed it.
  ends.forEach((endName, end) {
    testWidgets('typing in a table, then $endName in the same frame, throws nothing', (t) async {
      final c = await open(t, table: true);
      ed(t).selection = Selection.collapsed(Position(path: [2, 0, 0]));
      await frames(t);
      await ed(t).insertTextAtCurrentSelection('TYPEDSECRET');
      await end(t, c);
      await t.pump();
      await frames(t);
      expect(t.takeException(), isNull);
    });
  });

  // What is open over the editor when the box ends: nothing, or a menu or
  // dialog that holds the editor in its closures.
  final openOver = <String, Future<void> Function(WidgetTester t)?>{
    '': null,
    'the link menu (a click on the link)': (t) async {
      await clickLink(t);
      expect(k('link-address'), findsOneWidget);
    },
    'the link dialog (Ctrl+K)': (t) async {
      await ctrl(t, LogicalKeyboardKey.keyK);
      expect(k('link-address'), findsOneWidget);
    },
    'the equation dialog': (t) async {
      await t.tap(find.byType(MathView).first);
      await frames(t);
      expect(k('math-source'), findsOneWidget);
    },
    'the image menu': (t) async {
      await showImageMenuOf(t);
      expect(find.byType(UploadImageMenu), findsOneWidget);
    },
  };

  openOver.forEach((over, opener) {
    ends.forEach((how, end) {
      testWidgets('released after $how${over.isEmpty ? '' : ', with $over open'}', (t) async {
        final c = await open(t);
        await opener?.call(t);
        final weak = WeakReference<EditorState>(ed(t));
        await end(t, c);
        await expectReleased(t, weak, how, held: false);
      });
    });
  });

  // What could keep the editor after the lock, and what lets it go. Each is found
  // however briefly it holds: nothing can let go before the collection is over. (The
  // tests keep no strong reference of their own.)
  final gate = Completer<void>();
  final notifier = ChangeNotifier();
  Future<void> real(WidgetTester t, int ms) => t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  final holders = <String, (void Function(EditorState editor), Future<void> Function(WidgetTester t))>{
    'nothing': ((_) {}, (t) async {}),
    for (final ms in [50, 300, 5000])
      'a timer of $ms ms on the test\'s clock': (
        (editor) => Timer(Duration(milliseconds: ms), () => editor.hashCode),
        (t) => t.pump(Duration(milliseconds: ms)),
      ),
    for (final ms in [50, 300])
      'a timer of $ms ms on the real clock': (
        (editor) => Zone.root.run(() => Timer(Duration(milliseconds: ms), () => editor.hashCode)),
        (t) => real(t, ms + 50),
      ),
    'a microtask': ((editor) => scheduleMicrotask(() => editor.hashCode), (t) => t.pump()),
    'a post-frame callback': (
      (editor) => WidgetsBinding.instance.addPostFrameCallback((_) => editor.hashCode),
      (t) {
        WidgetsBinding.instance.scheduleFrame();
        return t.pump();
      },
    ),
    'a listener': ((editor) => notifier.addListener(() => editor.hashCode), (t) async => notifier.dispose()),
    'an async function still waiting': (
      (editor) => unawaited(() async {
        await gate.future;
        editor.hashCode;
      }()),
      (t) {
        gate.complete();
        return real(t, 1); // the gate is outside the test's clock
      },
    ),
  };
  holders.forEach((name, holder) {
    testWidgets('control: an editor state held by $name after the lock is found until it lets go', (t) async {
      final (hold, letGo) = holder;
      await open(t);
      final weak = WeakReference<EditorState>(ed(t));
      pinned = ed(t);
      access.lockAllNow();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 2));
      expect(_holdAndCollect(weak, hold), name != 'nothing');
      await letGo(t);
      await frames(t);
      collectGarbage([weak]);
      expect(weak.target, isNull);
    });
  });

  testWidgets('control: a pinned editor state is still reachable after a lock from Focus view', (t) async {
    final c = await open(t);
    expect(c.enterFocusView('e'), isTrue);
    await frames(t);
    final weak = WeakReference<EditorState>(ed(t));
    pinned = ed(t);
    access.lockAllNow();
    await expectReleased(t, weak, 'control', held: true);
    expect(c.focusViewId, isNull);
  });

  // The same from Focus view, after typing in it: the shown box is the only one  // whose widgets are on stage, and nothing of the view may keep its editor.
  ends.forEach((how, end) {
    testWidgets('released after $how from Focus view', (t) async {
      final c = await open(t);
      expect(c.enterFocusView('e'), isTrue);
      await frames(t);
      expect(find.byType(AppFlowyEditor), findsOneWidget, reason: 'still unlocked');
      final weak = WeakReference<EditorState>(ed(t));
      await ed(t).insertTextAtCurrentSelection('TYPEDSECRET');
      await frames(t);
      await end(t, c);
      await expectReleased(t, weak, how, held: false);
      expect(c.focusViewId, how == 'a page switch' ? anything : isNull);
      expect(t.takeException(), isNull);
    });
  });

  // Flutter's last text input connection keeps the field that had the keyboard  // last, so the field itself must be empty.
  for (final (name, over, field) in [
    ('the link dialog', 'the link dialog (Ctrl+K)', 'link-address'),
    ('the equation dialog', 'the equation dialog', 'math-source'),
    ('the image menu', 'the image menu', null),
  ]) {
    ends.forEach((how, end) {
      testWidgets('nothing typed in $name is left in its field after $how', (t) async {
        final c = await open(t);
        await openOver[over]!(t);
        if (field == null) {
          await t.tap(find.text(AppFlowyEditorL10n.current.urlImage));
          await t.pumpAndSettle();
        }
        final text = find.descendant(of: field == null ? find.byType(UploadImageMenu) : k(field), matching: find.byType(EditableText));
        await t.enterText(text, 'https://SECRETFIELD');
        await t.pump();
        final state = t.state<EditableTextState>(text);
        final paint = state.renderEditable;
        expect(state.currentTextEditingValue.text, contains('SECRETFIELD'));
        await end(t, c);
        await t.pumpAndSettle();
        expect(state.mounted, isFalse);
        expect(state.currentTextEditingValue.text, isEmpty);
        expect(state.widget.controller.text, isEmpty);
        expect(paint.attached, isFalse);
      });
    });
  }

  // A hidden window draws only the frames something asks for.
  openOver.forEach((over, opener) {
    if (opener == null) return;
    testWidgets('a lock in a hidden window takes $over away', (t) async {
      await open(t);
      await opener(t);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      access.lockAllNow();
      for (var i = 0; i < 10 && WidgetsBinding.instance.hasScheduledFrame; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(UploadImageMenu), findsNothing);
      expect(find.byType(AppFlowyEditor), findsNothing);
    });
  });

  testWidgets('a file picked after the box locked is dropped', (t) async {
    final picker = _HeldPicker();
    uploadImagePickerForTest = picker;
    addTearDown(() => uploadImagePickerForTest = null);
    await open(t);
    await openOver['the image menu']!(t);
    await t.tap(find.descendant(of: find.byType(UploadImageMenu), matching: find.byType(GestureDetector)).hitTestable().last, warnIfMissed: false);
    if (!picker.asked) {
      for (final g in t.widgetList<GestureDetector>(find.descendant(of: find.byType(UploadImageMenu), matching: find.byType(GestureDetector)))) {
        if (!picker.asked && g.onTap != null && g.child is Container) g.onTap!();
      }
    }
    expect(picker.asked, isTrue);
    access.lockAllNow();
    await t.pumpAndSettle();
    expect(find.byType(UploadImageMenu), findsNothing);
    picker.result.complete(FilePickerResult([PlatformFile(name: 'a.png', size: 1, path: 'SECRET/a.png')]));
    await frames(t);
    expect(t.takeException(), isNull);
  });

  testWidgets('released when the box locks 50 ms after a click on a link', (t) async {
    await open(t);
    final weak = WeakReference<EditorState>(ed(t));
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
    await t.pump(const Duration(milliseconds: 50));
    access.lockAllNow();
    await t.pump(const Duration(milliseconds: 400));
    await expectReleased(t, weak, 'lock during the click wait', held: false);
    expect(k('link-address'), findsNothing);
    expect(t.takeException(), isNull);
  });

  // The clock stays inside the click's 200 ms wait: what is checked is that the
  // end of the box lets go at once, not that the wait has run out.
  Future<void> expectReleasedInWait(WidgetTester t, WeakReference<EditorState> weak, DateTime clicked) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 10));
    }
    expect(find.byType(AppFlowyEditor), findsNothing);
    collectGarbage([weak, ...texts]);
    if (weak.target != null && const bool.fromEnvironment('paths')) {
      HttpOverrides.global = null;
      debugPrint('Retaining path [click wait]: ${await t.runAsync(() => formattedRetainingPath(weak))}');
    }
    expectTextReleased();
    expect(t.binding.clock.now().difference(clicked), lessThan(linkMenuDelay));
    expect(weak.target, isNull, reason: 'something still holds the editor state during the click wait');
  }

  ends.forEach((how, end) {
    testWidgets('released inside the 200 ms wait after a click on a link: $how', (t) async {
      final c = await open(t);
      final weak = WeakReference<EditorState>(ed(t));
      final clicked = t.binding.clock.now();
      await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
      await t.pump(const Duration(milliseconds: 50));
      await end(t, c);
      await expectReleasedInWait(t, weak, clicked);
      await t.pump(const Duration(milliseconds: 400));
      expect(k('link-address'), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  // Focus view on another box ends the editor as a lock does. The box stays in
  // the tree, offstage, and comes back with another editor.
  Future<void> collected(WidgetTester t, WeakReference<EditorState> weak) async {
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
    expect(weak.target, isNull, reason: 'something still holds the editor state');
  }

  scenarios.forEach((name, scenario) {
    testWidgets('released when Focus view shows another box: $name', (t) async {
      final c = await open(t, table: scenario.table, beside: true);
      final weak = WeakReference<EditorState>(ed(t));
      await scenario.run(t);
      expect(c.enterFocusView('f'), isTrue);
      await expectReleased(t, weak, name, held: false);
      expect(t.takeException(), isNull);
    });
  });

  testWidgets('released while a link opened from the box is still opening', (t) async {
    final gate = Completer<void>();
    final before = linkOpener;
    linkOpener = (_) => gate.future;
    addTearDown(() => linkOpener = before);
    await open(t);
    final weak = WeakReference<EditorState>(ed(t));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tapAt(t.getTopLeft(find.textContaining('SECRETLINK', findRichText: true).last) + const Offset(20, 8));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump(const Duration(milliseconds: 50));
    access.lockAllNow();
    await expectReleased(t, weak, 'lock while a link opens', held: false);
    gate.complete();
    await frames(t);
    expect(t.takeException(), isNull);
  });

  openOver.forEach((over, opener) {
    if (opener == null) return;
    testWidgets('released when Focus view shows another box, with $over open', (t) async {
      final c = await open(t, beside: true);
      await opener(t);
      final weak = WeakReference<EditorState>(ed(t));
      expect(c.enterFocusView('f'), isTrue);
      await expectReleased(t, weak, over, held: false);
    });

    testWidgets('Focus view on another box in a hidden window takes $over away', (t) async {
      final c = await open(t, beside: true);
      await opener(t);
      final weak = WeakReference<EditorState>(ed(t));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      expect(c.enterFocusView('f'), isTrue);
      for (var i = 0; i < 10 && WidgetsBinding.instance.hasScheduledFrame; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
      expect(find.byType(UploadImageMenu, skipOffstage: false), findsNothing);
      expect(find.byType(AppFlowyEditor, skipOffstage: false), findsNothing);
      await t.pump(const Duration(seconds: 2));
      await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
      expect(weak.target, isNull, reason: 'something still holds the editor state');
    });
  });

  pending.forEach((name, how) {
    testWidgets('a pending $name paste does not keep the editor when Focus view shows another box', (t) async {
      final read = FileClipboard.read;
      addTearDown(() => FileClipboard.read = read);
      final c = await open(t, table: how.table, beside: true);
      final weak = WeakReference<EditorState>(ed(t));
      final nodes = c.page.nodes.length;
      final gate = how.gate();
      await how.paste(t);
      expect(name == 'image' ? imageReads : clipReads, greaterThanOrEqualTo(1));
      expect(c.enterFocusView('f'), isTrue);
      await collected(t, weak);
      gate.complete();
      await frames(t);
      expect(t.takeException(), isNull);
      expect(c.page.nodes.length, nodes);
    });
  });

  for (final key in [LogicalKeyboardKey.keyX, LogicalKeyboardKey.keyC]) {
    final what = key == LogicalKeyboardKey.keyX ? 'Cut' : 'Copy';
    testWidgets('a pending secure $what does not keep the editor when Focus view shows another box', (t) async {
      final c = await open(t, beside: true);
      final weak = WeakReference<EditorState>(ed(t));
      ed(t).selection = Selection(start: Position(path: [0], offset: 11), end: Position(path: [0], offset: 15));
      await frames(t);
      final gate = access.secureCopyGate = Completer<void>();
      await ctrl(t, key);
      expect(access.secureCopyAsks, 1);
      expect(c.enterFocusView('f'), isTrue);
      await collected(t, weak);
      gate.complete();
      await frames(t);
      expect(access.copies, isEmpty);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('the editor from before Focus view is released once the box is open again', (t) async {
    final c = await open(t, beside: true);
    final weak = WeakReference<EditorState>(ed(t));
    await ed(t).insertTextAtCurrentSelection('TYPEDSECRET');
    c.enterFocusView('f');
    c.leaveFocusView();
    await t.pumpAndSettle();
    expect(find.textContaining('SECRETLINK', findRichText: true), findsOneWidget, reason: 'open again');
    await collected(t, weak);
  });

  testWidgets('control: a pinned editor state is still reachable after Focus view shows another box', (t) async {
    final c = await open(t, beside: true);
    final weak = WeakReference<EditorState>(ed(t));
    pinned = ed(t);
    c.enterFocusView('f');
    await expectReleased(t, weak, 'control', held: true);
  });
}

class _HeldPicker implements FilePickerService {
  final Completer<FilePickerResult?> result = Completer();
  bool asked = false;

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName != #pickFiles) return super.noSuchMethod(i);
    asked = true;
    return result.future;
  }
}
