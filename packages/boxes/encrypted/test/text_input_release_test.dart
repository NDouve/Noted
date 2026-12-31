// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Invariant 3: Flutter's TextInput keeps its last connection, and so the
// connection's client, after the connection closes. The editor's input service
// holds the editor state (text, undo history), so it must not be that client:
// the vendored service attaches a forwarder that it empties on close
// (PATCHES.md, 5). While attached the service works as before.

import 'dart:convert';

import 'package:appflowy_editor/appflowy_editor.dart' show AppFlowyEditor, EditorState, Position, Selection;
import 'package:appflowy_editor/src/editor/editor_component/service/ime/non_delta_input_service.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/ime/text_input_service.dart';
import 'package:appflowy_editor/src/editor/editor_component/service/keyboard_service_widget.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker/leak_tracker.dart' show forceGC;
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

Object? _pinned; // the positive control of the Focus view cases

// What a service was told, in order.
final List<String> _told = [];

// A service in the shape the editor builds, and nothing else that points to it.
NonDeltaTextInputService _service() => NonDeltaTextInputService(
  onInsert: (d) async {
    _told.add('insert ${d.textInserted}');
    return true;
  },
  onDelete: (d) async {
    _told.add('delete ${d.textDeleted}');
    return true;
  },
  onReplace: (d) async {
    _told.add('replace ${d.replacementText}');
    return true;
  },
  onNonTextUpdate: (d) async => true,
  onPerformAction: (a) async => _told.add('action $a'),
  onFloatingCursor: (p) async => _told.add('floating ${p.state}'),
);

const _config = TextInputConfiguration(
  inputType: TextInputType.multiline,
  inputAction: TextInputAction.newline,
  enableIMEPersonalizedLearning: false,
  enableSuggestions: false,
  autocorrect: false,
);

// The text the editor hands over: one leading space, as the service adds.
const _start = TextEditingValue(text: 'abc', selection: TextSelection.collapsed(offset: 3));

WeakReference<NonDeltaTextInputService> _attachedThenClosed({required bool close}) {
  final s = _service();
  s.attach(_start, _config);
  if (close) s.close();
  return WeakReference(s);
}

// Typed text that waits for the debounce, held by nothing else.
WeakReference<TextEditingValue> _typeInto(NonDeltaTextInputService s, String text) {
  final value = TextEditingValue(text: ' $text', selection: TextSelection.collapsed(offset: text.length + 1));
  s.updateEditingValue(value);
  return WeakReference(value);
}

void main() {
  setUp(_told.clear);

  Future<void> floating(WidgetTester t, String state) async {
    final id = t.testTextInput.log.lastWhere((c) => c.method == 'TextInput.setClient').arguments[0] as int;
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/textinput',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('TextInputClient.updateFloatingCursor', [
          id,
          state,
          {'X': 1.0, 'Y': 1.0},
        ]),
      ),
      (_) {},
    );
  }

  testWidgets('while attached: typing, an action and the floating cursor reach the service', (t) async {
    final s = _service();
    s.attach(_start, _config);
    expect(s.attached, isTrue);
    expect(t.testTextInput.hasAnyClients, isTrue);
    // Autofill and learning stay as the configuration set them.
    final set = t.testTextInput.log.firstWhere((c) => c.method == 'TextInput.setClient');
    final args = jsonDecode(jsonEncode(set.arguments)) as List<Object?>;
    final config = args[1] as Map<String, Object?>;
    expect(config['enableIMEPersonalizedLearning'], false);
    expect(config['enableSuggestions'], false);
    expect(config['autocorrect'], false);

    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: ' abcd', selection: TextSelection.collapsed(offset: 5)),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told, ['insert d']);
    // A composition: the composing range goes through the same path.
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: ' abcdx',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 5, end: 6),
      ),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told.last, 'insert x');
    expect(s.composingTextRange, const TextRange(start: 4, end: 5));

    await t.testTextInput.receiveAction(TextInputAction.newline);
    expect(_told.last, 'action TextInputAction.newline');
    await floating(t, 'FloatingCursorDragState.start');
    expect(_told.last, 'floating FloatingCursorDragState.Start');
    s.close();
  });

  testWidgets('closed and attached again (a reattach) it works as before', (t) async {
    final s = _service();
    s.attach(_start, _config);
    s.close();
    expect(s.attached, isFalse);
    expect(t.testTextInput.hasAnyClients, isFalse);
    // Closed, nothing reaches it.
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: ' abcz', selection: TextSelection.collapsed(offset: 5)),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told, isEmpty);

    s.attach(_start, _config);
    expect(s.attached, isTrue);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: ' abcd', selection: TextSelection.collapsed(offset: 5)),
    );
    await t.pump(const Duration(milliseconds: 20));
    expect(_told, ['insert d']);
    await t.testTextInput.receiveAction(TextInputAction.newline);
    expect(_told.last, 'action TextInputAction.newline');
    await floating(t, 'FloatingCursorDragState.end');
    expect(_told.last, 'floating FloatingCursorDragState.End');
    s.close();
  });

  // On iOS and Android typed text waits 10 ms before it is applied.
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('waiting text is forgotten when it is dropped, before its timer (${platform.name})', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final s = _service();
        s.attach(_start, _config);
        final waiting = _typeInto(s, 'abcd');
        await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
        expect(waiting.target, isNotNull, reason: 'the control: it waits');
        s.dropWaitingInput();
        await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
        expect(waiting.target, isNull, reason: 'something still holds the waiting text');
        await t.pump(const Duration(milliseconds: 20));
        expect(_told, isEmpty);
        s.close();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('waiting text that is taken is not applied again (${platform.name})', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final s = _service();
        s.attach(_start, _config);
        _typeInto(s, 'abcd');
        final taken = s.takeWaitingInput().single as TextEditingDeltaInsertion;
        expect(taken.textInserted, 'd');
        expect(s.takeWaitingInput(), isEmpty);
        await t.pump(const Duration(milliseconds: 20));
        expect(_told, isEmpty);
        s.close();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('waiting text that is taken back is not applied (${platform.name})', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final s = _service();
        s.attach(_start, _config);
        _typeInto(s, 'abcd');
        _typeInto(s, 'abc');
        expect(s.takeWaitingInput(), isEmpty);
        _typeInto(s, 'abcd');
        _typeInto(s, 'abc');
        await t.pump(const Duration(milliseconds: 20));
        expect(_told, isEmpty);
        _typeInto(s, 'abce');
        await t.pump(const Duration(milliseconds: 20));
        expect(_told, ['insert e']);
        s.close();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('one editor\'s typing doesn\'t cancel another\'s (${platform.name})', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final one = _service();
        final two = _service();
        one.attach(_start, _config);
        _typeInto(one, 'abcd');
        two.attach(_start, _config);
        _typeInto(two, 'abce');
        await t.pump(const Duration(milliseconds: 20));
        expect(_told, ['insert d', 'insert e']);
        one.close();
        two.close();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('a service closed is no longer reachable (Flutter keeps its last connection)', (t) async {
    final weak = _attachedThenClosed(close: true);
    await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
    expect(weak.target, isNull);
  });

  testWidgets('control: a service still attached stays reachable, so the check can fail', (t) async {
    final weak = _attachedThenClosed(close: false);
    await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
    expect(weak.target, isNotNull);
    weak.target!.close();
  });

  // A plain note keeps its editor state (its undo history) as it goes back to
  // the light view; the input service of each visit goes.
  group('a plain note', () {
    Future<void> show(WidgetTester t) async {
      const note = NoteCodec();
      final controller = CanvasController(
        pageOf([
          BoxRecord.create(
            id: 'n',
            typeId: note.typeId,
            dataVersion: note.dataVersion,
            bounds: const Bounds(100, 100, 360, 120),
            data: RawJson.encode(noteDoc('plain')),
            snapshotText: 'plain',
            rev: 'r-n',
          ),
        ]),
        ModuleRegistry()..register(const NoteModule(), alwaysOn: true, isDefault: true),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          localizationsDelegates: noteLocalizationsDelegates,
          home: Scaffold(body: PageCanvas(controller: controller)),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> enter(WidgetTester t) async {
      await t.tapAt(t.getTopLeft(find.textContaining('plain', findRichText: true)) + const Offset(20, 8));
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.byType(AppFlowyEditor), findsOneWidget);
    }

    // No time passes, so a debounce that waits has not run.
    Future<void> leave(WidgetTester t) async {
      FocusManager.instance.primaryFocus?.unfocus();
      for (var i = 0; i < 5; i++) {
        await t.pump();
      }
      expect(find.byType(AppFlowyEditor), findsNothing);
    }

    Future<(WeakReference<TextInputService>, WeakReference<EditorState>)> visit(WidgetTester t) async {
      await enter(t);
      final service = t.state<KeyboardServiceWidgetState>(find.byType(KeyboardServiceWidget)).textInputService;
      final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
      expect(service.attached, isTrue);
      await leave(t);
      return (WeakReference(service), WeakReference(editor));
    }

    testWidgets('entered and left again and again, its input services don\'t add up', (t) async {
      await show(t);
      final visits = [for (var i = 0; i < 4; i++) await visit(t)];
      await t.pump(const Duration(seconds: 2));
      await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
      for (final (_, editor) in visits) {
        expect(editor.target, isNotNull, reason: 'the control: the note keeps its editor state');
        expect(editor.target, same(visits.first.$2.target));
      }
      // Something outside the editor state keeps the last visit's until the next
      // one, so only that they don't add up is checked.
      expect(
        [for (final (i, (service, _)) in visits.take(3).indexed) if (service.target != null) i],
        isEmpty,
        reason: 'the visits whose input service is still held',
      );
    });

    testWidgets('text still waiting as it is left is not typed at the next caret', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await show(t);
        await enter(t);
        final service = t.state<KeyboardServiceWidgetState>(find.byType(KeyboardServiceWidget)).textInputService;
        final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
        _typeInto(service as NonDeltaTextInputService, 'plain!');
        await leave(t);
        // The next visit's caret, before the time is up.
        editor.selection = Selection.collapsed(Position(path: [0]));
        await t.pump(const Duration(milliseconds: 20));
        // It went in where the caret was as the focus left.
        expect(editor.document.root.children.first.delta!.toPlainText(), 'plain!');
        await t.pump(const Duration(seconds: 2));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  // The same for the live editor of an unlocked box in Focus view: what the
  // platform typed into it last must not keep its input service or its state.
  group('from Focus view', () {
    late FakeEncryptedAccess access;
    late CanvasController c;

    Future<void> frames(WidgetTester t) async {
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    // Unlocks a box, shows it in Focus view and types in it through the platform.
    Future<(WeakReference<TextInputService>, WeakReference<EditorState>)> typed(WidgetTester t, {bool pin = false}) async {
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      debugAllowWeakKdf = true;
      _pinned = null;
      final key = GlobalKey<PageCanvasState>();
      access = FakeEncryptedAccess(context: () => key.currentContext);
      final modules = ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(EncryptedModule(access: access, derive: fakeDerive));
      final (data, _) = await sealedData(passphrase: 'first passphrase', inner: noteInner('SECRET'));
      c = CanvasController(pageOf([encryptedRecord('e', data)]), modules);
      await t.pumpWidget(
        MaterialApp(
          theme: notedThemeData(Brightness.light),
          localizationsDelegates: noteLocalizationsDelegates,
          home: Scaffold(body: PageCanvas(key: key, controller: c)),
        ),
      );
      await t.pumpAndSettle();
      expect(c.enterFocusView('e'), isTrue);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('enc-unlock')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('enc-passphrase')), 'first passphrase');
      await t.tap(find.byKey(const ValueKey('enc-ok')));
      await t.pumpAndSettle();
      await t.tapAt(t.getTopLeft(find.textContaining('SECRET', findRichText: true)) + const Offset(20, 8));
      await frames(t);
      expect(c.focusViewId, 'e');
      t.testTextInput.updateEditingValue(
        const TextEditingValue(text: ' SECRETtyped', selection: TextSelection.collapsed(offset: 12)),
      );
      await frames(t);
      final editor = t.widget<AppFlowyEditor>(find.byType(AppFlowyEditor)).editorState;
      expect(editor.document.root.children.first.delta!.toPlainText(), contains('typed'));
      final service = t.state<KeyboardServiceWidgetState>(find.byType(KeyboardServiceWidget)).textInputService;
      expect(service.attached, isTrue);
      if (pin) _pinned = service;
      return (WeakReference(service), WeakReference(editor));
    }

    Future<void> collect(WidgetTester t) async {
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 2));
      expect(find.byType(AppFlowyEditor), findsNothing);
      expect(t.testTextInput.hasAnyClients, isFalse);
      await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
    }

    for (final (how, end) in <(String, void Function(WidgetTester))>[
      ('lock all', (t) => access.lockAllNow()),
      ('the box\'s own Lock', (t) => t.widget<IconButton>(find.byKey(const ValueKey('enc-lock'))).onPressed!()),
      ('the box deleted', (t) => c.delete('e')),
    ]) {
      testWidgets('the input service and the editor typed in are released after $how', (t) async {
        final (service, editor) = await typed(t);
        end(t);
        await collect(t);
        expect(service.target, isNull, reason: 'something still holds the input service');
        expect(editor.target, isNull, reason: 'something still holds the editor state');
      });
    }

    testWidgets('a lock while a phone key waits leaves nothing of the line in the input service', (t) async {
      NonDeltaTextInputService.debugPlatform = TargetPlatform.android;
      addTearDown(() => NonDeltaTextInputService.debugPlatform = null);
      final (_, editor) = await typed(t, pin: true);
      final service = _pinned! as NonDeltaTextInputService;
      final sent = t.testTextInput.editingState!['text'] as String;
      t.testTextInput.updateEditingValue(
        TextEditingValue(text: '${sent}WAITING', selection: TextSelection.collapsed(offset: sent.length + 7)),
      );
      // Its 10 ms are not over: the key is not in the note yet.
      expect(editor.target!.document.root.children.first.delta!.toPlainText(), isNot(contains('WAITING')));
      expect(service.debugHoldsText, isTrue);
      access.lockAllNow();
      await t.pump();
      expect(service.debugHoldsText, isFalse, reason: 'no value, and no timer to apply one');
      expect(service.composingTextRange, isNull);
      expect(service.currentTextEditingValue, isNull);
      await collect(t);
      expect(service.debugHoldsText, isFalse);
      _pinned = null;
    });

    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets('text still waiting is not held once the page is gone (${platform.name})', (t) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          await typed(t);
          final service = t.state<KeyboardServiceWidgetState>(find.byType(KeyboardServiceWidget)).textInputService;
          final waiting = _typeInto(service as NonDeltaTextInputService, 'SECRETtyped more');
          await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
          expect(waiting.target, isNotNull, reason: 'the control: it waits');
          // No time passes, so the timer has not run.
          await t.pumpWidget(const SizedBox());
          await t.pump();
          await t.runAsync(() => forceGC(fullGcCycles: 3).timeout(const Duration(seconds: 60)));
          expect(waiting.target, isNull, reason: 'something still holds the waiting text');
          await t.pump(const Duration(seconds: 2));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    testWidgets('control: a pinned input service stays reachable, so the check can fail', (t) async {
      final (service, _) = await typed(t, pin: true);
      access.lockAllNow();
      await collect(t);
      expect(service.target, isNotNull);
      expect(_pinned, isNotNull);
      _pinned = null;
    });
  });
}
