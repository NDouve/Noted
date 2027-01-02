// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Ink that starts in an unlocked encrypted box would be stored readable: it is refused,
// whether or not the box was clicked into (0024). Everywhere else a pen draws as before.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
// ignore: implementation_imports
import 'package:noted_box_encrypted/src/encrypted_module.dart' show debugFailSealing;
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/boxes/encrypted/test/support.dart';

const _passphrase = 'correct horse battery';

// Page points: in the encrypted box 'e' (100, 100, 360 wide, as high as its text), and on empty
// page.
const _inside = Offset(250, 140);
const _outside = Offset(700, 400);

/// A drawing of one short stroke.
final dot = DrawingData(
  strokes: [
    Stroke(
      id: 's',
      points: Float64List.fromList([5, 5, 0.5, 0, 9, 9, 0.5, 9]),
      color: 0xff000000,
      size: 4,
      hasPressure: false,
      t0: 0,
    ),
  ],
);

extension on CanvasController {
  bool isPrivate(String id) => privateEditor(id) != null;
}

void main() {
  late FakeEncryptedAccess access;
  late EncryptedModule encrypted;
  late DrawingModule drawing;
  late CanvasController c;
  late List<NotedPage> saved;
  // The box of the page with [text] under the same data key, as another device writes it.
  late BoxRecord Function(String text) withText;

  setUp(() {
    debugAllowWeakKdf = true;
    addTearDown(() => debugAllowWeakKdf = debugFailSealing = false);
  });

  CanvasController controllerOf(NotedPage page) => CanvasController(
    page,
    ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(drawing)
      ..register(encrypted),
    onChanged: (p) => saved.add(p),
  );

  var window = const Size(1400, 900);
  setUp(() => window = const Size(1400, 900));

  Future<void> show(WidgetTester t, Widget body) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: noteLocalizationsDelegates,
        builder: (context, child) => NotedMessenger(child: child!), // as the app
        home: Scaffold(body: body),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder k(String id) => find.byKey(ValueKey(id));
  PageCanvasState canvas(WidgetTester t) => t.state<PageCanvasState>(find.byType(PageCanvas).first);
  Offset at(WidgetTester t, Offset page) =>
      t.getTopLeft(find.byKey(PageCanvas.overlayKey).first) + canvas(t).view!.toScreen(page);
  List<BoxRecord> drawings() => c.page.nodes.whereType<BoxRecord>().where((b) => b.typeId == DrawingCodec.id).toList();
  String bytes() => writePage(c.page);
  Finder notice() => find.text(inkInPrivateBoxNotice);

  Future<void> open(WidgetTester t, {List<BoxRecord> above = const [], bool unlock = true, bool held = false}) async {
    saved = [];
    await t.pumpWidget(const SizedBox());
    access = FakeEncryptedAccess(context: () => find.byType(PageCanvas).evaluate().first);
    encrypted = EncryptedModule(access: access, derive: fakeDerive);
    drawing = DrawingModule();
    final (data, dataKey) = await sealedData(passphrase: _passphrase, inner: noteInner('mine'));
    withText = (text) => encryptedRecord('e', data.withBody(sealBodyFor(dataKey, data, text)), rev: 'theirs');
    // With the key held the box opens by itself: nobody clicked into it.
    if (held) encrypted.session.put(data.scope, data.kdf, await fakeKek(_passphrase, data.kdf));
    c = controllerOf(pageOf([encryptedRecord('e', data), ...above]));
    await show(t, PageCanvas(controller: c));
    if (held) expect((k('enc-lock').evaluate().length, c.editingId), (1, null));
    if (!unlock || held) return;
    await t.tap(k('enc-unlock').first, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), _passphrase);
    await t.tap(k('enc-ok'), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(k('enc-lock'), findsOneWidget);
  }

  Future<void> click(WidgetTester t, Offset page) async {
    await t.tapAt(at(t, page), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
  }

  Future<void> stroke(
    WidgetTester t, {
    Offset from = _inside,
    Offset by = const Offset(40, 10),
    PointerDeviceKind kind = PointerDeviceKind.stylus,
  }) async {
    final g = await t.startGesture(at(t, from), kind: kind);
    await g.moveBy(by / 2);
    await g.moveBy(by / 2);
    await g.up();
    await t.pump();
  }

  Future<void> refuses(WidgetTester t, Future<void> Function() draw) async {
    final before = bytes(), canUndo = c.canUndo, saves = saved.length;
    await draw();
    expect((bytes(), c.canUndo, drawings().length, saved.length), (before, canUndo, 0, saves));
    expect(notice(), findsOneWidget);
    expect(t.takeException(), isNull);
  }

  for (final kind in [PointerDeviceKind.stylus, PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    for (final touched in [true, false]) {
      testWidgets('${kind.name}: a stroke in ${touched ? 'the box clicked into' : 'an unlocked box nobody touched'} draws nothing, and says so once', (t) async {
        await open(t, held: !touched);
        if (touched) await click(t, _inside);
        // A stylus draws with Select picked; the others need the pen.
        if (kind != PointerDeviceKind.stylus) {
          canvas(t).tools.select(drawing.pen);
          await t.pumpAndSettle();
          expect(c.editingId, isNull, reason: 'the pen ends editing');
        }
        await refuses(t, () async {
          await stroke(t, kind: kind);
          await stroke(t, kind: kind);
          await stroke(t, kind: kind, from: const Offset(110, 104)); // its header
          await stroke(t, kind: kind, by: const Offset(500, 250)); // and leaves the box
        });
        await t.pumpAndSettle(); // shown whole: its time starts
        await t.pump(const Duration(seconds: 10));
        await t.pumpAndSettle();
        expect(notice(), findsNothing, reason: 'one notice, not a queue');
        await stroke(t, kind: kind);
        await t.pump();
        expect(notice(), findsOneWidget);
      });
    }
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    for (final (width, size) in const [('phone', Size(400, 800)), ('desktop', Size(1400, 900))]) {
      for (final pen in [false, true]) {
        testWidgets('as the notice says: Lock by ${kind.name}, $width, ${pen ? 'Select picked after the pen' : 'Select picked'}, then ink', (t) async {
          window = size;
          await open(t);
          await click(t, const Offset(130, 140));
          if (pen) canvas(t).tools.select(drawing.pen);
          await t.pumpAndSettle();
          await refuses(t, () => stroke(t, from: const Offset(150, 140)));
          expect(find.textContaining('lock it first'), findsOneWidget);
          // A picked tool takes every press on the page, one on Lock too.
          canvas(t).tools.select(null);
          await t.pumpAndSettle();
          expect((Offset.zero & size).contains(t.getCenter(k('enc-lock'))), isTrue);
          final before = bytes();
          await t.tap(k('enc-lock'), kind: kind);
          await t.pumpAndSettle();
          expect((k('enc-unlock').evaluate().length, bytes()), (1, before));
          await stroke(t, from: const Offset(150, 140));
          expect(drawings(), hasLength(1));
          await t.pumpAndSettle();
        });
      }
    }
  }

  final noticeLock = find.widgetWithText(SnackBarAction, 'Lock');

  // The box clicked into, a refused stroke with the pen picked, and its notice.
  Future<void> refused(WidgetTester t) async {
    await click(t, const Offset(130, 140));
    canvas(t).tools.select(drawing.pen);
    await t.pumpAndSettle();
    await refuses(t, () => stroke(t, from: const Offset(150, 140)));
    await t.pumpAndSettle();
  }

  Future<void> tabTo(WidgetTester t, Finder button) async {
    for (var i = 0; i < 30; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      final at = FocusManager.instance.primaryFocus?.context;
      if (at != null && find.descendant(of: button, matching: find.byWidget(at.widget)).evaluate().isNotEmpty) return;
    }
    fail('Tab never reached Lock');
  }

  final presses = <String, Future<void> Function(WidgetTester)>{
    for (final kind in [PointerDeviceKind.stylus, PointerDeviceKind.touch, PointerDeviceKind.mouse])
      kind.name: (t) => t.tap(noticeLock, kind: kind),
    'the keyboard': (t) async {
      await tabTo(t, noticeLock);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
    },
    'a screen reader': (t) async {
      final semantics = t.ensureSemantics();
      final node = t.getSemantics(find.descendant(of: noticeLock, matching: find.text('Lock')));
      expect(node, isSemantics(label: 'Lock', isButton: true, hasTapAction: true));
      node.owner!.performAction(node.id, SemanticsAction.tap);
      semantics.dispose();
    },
  };
  presses.forEach((name, press) {
    for (final size in const [Size(400, 800), Size(1400, 900)]) {
      testWidgets('Lock in the notice by $name at ${size.width.round()}, the pen still picked: the next stroke draws', (t) async {
        window = size;
        await open(t);
        await refused(t);
        final before = bytes();
        await press(t);
        await t.pumpAndSettle();
        expect((k('enc-unlock').evaluate().length, c.isPrivate('e'), bytes()), (1, false, before));
        expect(canvas(t).tools.active, drawing.pen);
        expect(notice(), findsNothing);
        await stroke(t, from: const Offset(150, 140));
        expect((drawings().length, notice().evaluate().length), (1, 0));
      });
    }
  });

  // Each does the same as the box's own button.
  final buttons = {'the box': k('enc-lock'), 'the notice': noticeLock};
  buttons.forEach((where, button) {
    for (final composing in [false, true]) {
      testWidgets('Lock in $where keeps ${composing ? 'a word being composed' : 'text just typed'}, sealed', (t) async {
        await open(t);
        await click(t, const Offset(130, 140));
        await stroke(t, from: const Offset(150, 140)); // Select stays picked, the caret in the box
        await t.pumpAndSettle();
        expect(c.editingId, 'e');
        final was = storedData(c.page, 'e').body;
        t.testTextInput.updateEditingValue(
          TextEditingValue(
            text: ' $marker',
            selection: const TextSelection.collapsed(offset: marker.length + 1),
            composing: composing ? const TextRange(start: 1, end: marker.length + 1) : TextRange.empty,
          ),
        );
        await t.tap(button, kind: PointerDeviceKind.mouse);
        await t.pumpAndSettle();
        expect(k('enc-unlock'), findsOneWidget);
        expect('${access.clearBoxIds} ${access.clearPageIds}', '[e] [${c.page.id}]');
        expect(storedData(c.page, 'e').body, isNot(was));
        expect(bytes(), isNot(contains(marker)));
        await t.tap(k('enc-unlock'), kind: PointerDeviceKind.mouse);
        await t.pumpAndSettle();
        expect(find.textContaining(marker, findRichText: true), findsOneWidget);
      });
    }
  });

  final gone = <String, Future<void> Function(WidgetTester)>{
    'the box is locked': (t) async => access.pulse.fire(),
    'the box is deleted here': (t) async => c.delete('e'),
    'the box is deleted by a sync': (t) async => c.applyExternal(c.page.removeNode('e'), save: false),
    'the box is replaced by a sync': (t) async {
      final (data, _) = await sealedData(passphrase: 'another phrase', inner: noteInner('theirs'));
      c.applyExternal(c.page.removeNode('e').insertNode(encryptedRecord('e', data)), save: false);
    },
    'the page is switched': (t) => show(t, PageCanvas(controller: controllerOf(pageOf([], id: 'q')))),
    'the binder is closed': (t) async {
      await show(t, const SizedBox.expand());
      c.dispose();
    },
    'the app was in the background': (t) async {
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
      access.pulse.fire(); // as the app does
      for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
    },
  };
  gone.forEach((name, happen) {
    testWidgets('the notice goes after $name, with a screen reader too, and a late Lock does nothing', (t) async {
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
      await open(t);
      await refused(t);
      final lock = t.widget<SnackBarAction>(noticeLock).onPressed;
      await happen(t);
      for (final settled in [false, true]) {
        if (settled) await t.pumpAndSettle();
        final before = bytes(), clears = access.secureCopyClears, saves = saved.length;
        lock();
        // In the frame of a deletion the box is still there: it locks.
        if (settled) expect(access.secureCopyClears, clears);
        expect((bytes(), saved.length, t.takeException()), (before, saves, null));
      }
      expect(notice(), findsNothing);
    });

    testWidgets('text that could not be saved, then $name: told at once, not after the notice of ink', (t) async {
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
      await open(t);
      await click(t, const Offset(130, 140));
      debugFailSealing = true;
      t.testTextInput.enterText('$marker ');
      await t.pump(const Duration(milliseconds: 100));
      expect(t.takeException(), 'Sealing failed: SealException');
      await stroke(t, from: const Offset(150, 140));
      await t.pumpAndSettle();
      expect(notice(), findsOneWidget);
      while (t.takeException() != null) {}
      await happen(t);
      await t.pumpAndSettle();
      expect((notice().evaluate().length, find.text(encryptedTextLostNotice).evaluate().length), (0, 1));
      expect(find.textContaining(marker, findRichText: true), findsNothing);
    });
  });

  testWidgets('a click elsewhere leaves the notice: the box still refuses ink', (t) async {
    await open(t);
    await click(t, const Offset(130, 140));
    await stroke(t, from: const Offset(150, 140));
    await t.pumpAndSettle();
    await click(t, const Offset(900, 600));
    expect(notice(), findsOneWidget);
    await refuses(t, () => stroke(t, from: const Offset(150, 140)));
  });

  testWidgets('a notice still waiting behind another when the box locks never stays, and the other does', (t) async {
    await open(t);
    ScaffoldMessenger.of(t.element(find.byType(PageCanvas))).showSnackBar(const SnackBar(content: Text('other')));
    await click(t, const Offset(130, 140));
    await stroke(t, from: const Offset(150, 140));
    access.pulse.fire();
    await t.pumpAndSettle();
    expect((find.text('other').evaluate().length, notice().evaluate().length), (1, 0));
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect((find.text('other').evaluate().length, notice().evaluate().length), (0, 0));
  });

  testWidgets('a refusal in another box: its notice takes over at once, and locks that box only', (t) async {
    final (data, _) = await sealedData(passphrase: _passphrase, inner: noteInner('second'));
    await open(t, above: [encryptedRecord('f', data, x: 600)]);
    if (k('enc-unlock').evaluate().isNotEmpty) {
      await t.tap(k('enc-unlock').first, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      if (k('enc-passphrase').evaluate().isNotEmpty) {
        await t.enterText(k('enc-passphrase'), _passphrase);
        await t.tap(k('enc-ok'), kind: PointerDeviceKind.mouse);
        await t.pumpAndSettle();
      }
    }
    expect(k('enc-lock'), findsNWidgets(2));
    await click(t, const Offset(130, 140));
    await stroke(t, from: const Offset(150, 140));
    await t.pumpAndSettle();
    final first = t.widget<SnackBarAction>(noticeLock);
    await stroke(t, from: const Offset(650, 140));
    await t.pumpAndSettle();
    expect(noticeLock, findsOneWidget);
    await t.tap(noticeLock, kind: PointerDeviceKind.stylus);
    await t.pumpAndSettle();
    expect(('${access.clearBoxIds}', k('enc-lock').evaluate().length), ('[f]', 1));
    first.onPressed();
    await t.pumpAndSettle();
    expect(('${access.clearBoxIds}', k('enc-lock').evaluate().length), ('[f, e]', 0));
  });

  testWidgets('the notice stays ten seconds, and with a screen reader until it is closed', (t) async {
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    for (final reader in [false, true]) {
      t.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(accessibleNavigation: reader);
      await open(t);
      await refused(t);
      await t.pump(const Duration(seconds: 9));
      expect(noticeLock, findsOneWidget);
      await t.pump(const Duration(seconds: 60));
      await t.pumpAndSettle();
      expect(noticeLock, reader ? findsOneWidget : findsNothing);
    }
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    expect((notice().evaluate().length, k('enc-lock').evaluate().length), (0, 1));
  });

  testWidgets('what was typed is in the box when the pen ends editing, and nothing of it in the notice', (t) async {
    await open(t);
    await click(t, _inside);
    final before = storedData(c.page, 'e').body;
    t.testTextInput.enterText('$marker ');
    await t.pump(const Duration(milliseconds: 100));
    canvas(t).tools.select(drawing.pen);
    await t.pumpAndSettle();
    expect(storedData(c.page, 'e').body, isNot(before));
    expect(find.textContaining(marker, findRichText: true), findsOneWidget);
    await refuses(t, () => stroke(t, kind: PointerDeviceKind.mouse));
    expect(bytes(), isNot(contains(marker)));
  });

  testWidgets('a new encrypted box, where the caret is at once: refused without a click', (t) async {
    await open(t); // the key is held, so it isn't asked for
    await click(t, const Offset(900, 600)); // after Unlock the caret is in that box
    unawaited(canvas(t).commands[EncryptedCommands.insert]!.run());
    await t.pumpAndSettle();
    final box = c.page.nodes.whereType<BoxRecord>().last;
    expect((box.typeId, c.editingId, c.isPrivate(box.id)), (encryptedBoxTypeId, box.id, true));
    await refuses(t, () => stroke(t, from: box.bounds.rect.center));
    await t.pumpAndSettle();
  });

  testWidgets('drawn as before: a crossing stroke, and any stroke over a locked box', (t) async {
    await open(t, unlock: false);
    await click(t, _inside);
    await stroke(t);
    expect(drawings(), hasLength(1), reason: 'locked');

    await open(t);
    await stroke(t, from: const Offset(60, 140), by: const Offset(200, 0));
    expect(drawings(), hasLength(1), reason: 'starts outside');
    expect(notice(), findsNothing);
    await refuses2(t, c, () => stroke(t));
    await t.pumpAndSettle();
  });

  testWidgets('no scroll, eraser, pen or click elsewhere ends it', (t) async {
    await open(t);
    await click(t, _inside);
    final g = await t.startGesture(at(t, _outside));
    await g.moveBy(const Offset(0, 60));
    await g.up();
    await t.pumpAndSettle();
    await refuses2(t, c, () => stroke(t));
    for (final tool in [drawing.eraser, drawing.pen, null]) {
      canvas(t).tools.select(tool);
      await t.pump();
      await t.tapAt(at(t, const Offset(900, 600)), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      if (tool != drawing.eraser) await refuses2(t, c, () => stroke(t));
    }
  });

  testWidgets('wherever a click elsewhere lands, the box still refuses ink', (t) async {
    final (data, _) = await sealedData(passphrase: 'another phrase', inner: noteInner('locked'));
    await open(
      t,
      above: [
        encryptedRecord('locked', data, x: 600),
        commitBox(
          createBox(const NoteCodec(), const Bounds(600, 400, 200, 100)),
          const NoteCodec(),
          NoteData(noteDoc('note')),
        ).withId('note'),
        commitBox(createBox(const DrawingCodec(), const Bounds(300, 90, 80, 40)), const DrawingCodec(), dot).withId('d'),
      ],
    );
    for (final (name, point) in const [
      ('empty page', Offset(1000, 700)),
      ('a locked box', Offset(620, 180)),
      ('a note', Offset(640, 440)),
      ('a note\'s edge', Offset(601, 480)),
      ('a drawing over the box', Offset(340, 125)),
    ]) {
      await click(t, const Offset(130, 140));
      expect(c.editingId, 'e', reason: 'before $name');
      await click(t, point);
      if (name == 'empty page') expect(c.editingId, isNot('e'));
      final before = bytes();
      await stroke(t, from: const Offset(130, 140));
      expect((bytes(), notice().evaluate().length), (before, 1), reason: name);
      await t.pumpAndSettle();
    }
  });

  final locks = <String, Future<void> Function(WidgetTester)>{
    'Lock': (t) => t.tap(k('enc-lock'), kind: PointerDeviceKind.mouse),
    'Lock all': (t) async => canvas(t).commands[EncryptedCommands.lockAll]!.run(),
    'auto-lock': (t) async => access.pulse.fire(),
  };
  locks.forEach((name, lock) {
    testWidgets('$name ends it', (t) async {
      await open(t);
      await click(t, _inside);
      expect(c.isPrivate('e'), isTrue);
      await lock(t);
      await t.pumpAndSettle();
      expect(c.isPrivate('e'), isFalse);
      await stroke(t);
      expect((drawings().length, notice().evaluate().length), (1, 0));
    });
  });

  testWidgets('deleted here or by a sync, and undone: ink where it was, then refused again', (t) async {
    for (final sync in [false, true]) {
      await open(t);
      await click(t, _inside);
      final box = c.page.node('e')!;
      sync ? c.applyExternal(c.page.removeNode('e'), save: false) : c.delete('e');
      await stroke(t);
      expect(drawings(), hasLength(1), reason: 'in the same frame');
      await t.pumpAndSettle();
      expect(c.isPrivate('e'), isFalse);
      c.applyExternal(c.page.insertNode(box), save: false);
      await t.pumpAndSettle();
      expect(c.isPrivate('e'), isTrue, reason: 'it shows its text again, with no lock between');
      c.applyExternal(c.page.removeNode(drawings().single.id), save: false);
      await t.pumpAndSettle();
      await refuses(t, () => stroke(t));
      await t.pumpAndSettle();
    }
  });

  Future<void> unlockAgain(WidgetTester t) async {
    await t.tap(k('enc-unlock').first, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    await t.enterText(k('enc-passphrase'), _passphrase);
    await t.tap(k('enc-ok'), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(k('enc-lock'), findsOneWidget);
  }

  testWidgets('unlocked again, with the caret in it: refused again', (t) async {
    await open(t);
    await t.tap(k('enc-lock'), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(c.isPrivate('e'), isFalse);
    await t.tap(k('enc-unlock').first, kind: PointerDeviceKind.mouse); // the key is held
    await t.pumpAndSettle();
    expect(c.isPrivate('e'), isTrue);
    await refuses(t, () => stroke(t));
    await t.pumpAndSettle();
  });

  for (final gap in [false, true]) {
    testWidgets('the canvas remounted, ${gap ? 'the old one gone first' : 'the new one mounted first'}: a lock before it never ends a later refusal', (t) async {
      await open(t);
      Future<void> remount() async {
        if (gap) await show(t, const SizedBox());
        await show(t, PageCanvas(key: UniqueKey(), controller: c));
      }

      await click(t, _inside);
      await remount();
      await refuses(t, () => stroke(t));
      access.lockAllNow();
      await t.pumpAndSettle();
      await unlockAgain(t);
      await click(t, _inside);
      await remount();
      expect((k('enc-lock').evaluate().length, c.isPrivate('e')), (1, true));
      await refuses(t, () => stroke(t));
      await t.pumpAndSettle();
    });
  }

  testWidgets('another page, and back to the same one: still refused', (t) async {
    await open(t);
    await click(t, _inside);
    final first = c;
    await show(t, PageCanvas(controller: controllerOf(pageOf([], id: 'q'))));
    expect(first.isPrivate('e'), isFalse);
    await show(t, PageCanvas(controller: first));
    expect(k('enc-lock'), findsOneWidget, reason: 'it opens by itself with the key of this run');
    c = first;
    await refuses(t, () => stroke(t));
  });

  testWidgets('deleted, everything locked, undone, Unlock: refused until the next lock', (t) async {
    await open(t);
    c.delete('e');
    await t.pumpAndSettle();
    access.lockAllNow();
    await t.pumpAndSettle();
    c.undo();
    await t.pumpAndSettle();
    expect(c.isPrivate('e'), isFalse);
    await unlockAgain(t);
    await refuses(t, () => stroke(t));
    await t.pumpAndSettle();
    access.lockAllNow();
    await t.pumpAndSettle();
    await stroke(t);
    expect((drawings().length, notice().evaluate().length), (1, 0));
  });

  testWidgets('the same box shown by another page object: only the canvas on screen knows it as private', (t) async {
    await open(t);
    final first = c;
    c = controllerOf(first.page);
    await show(t, PageCanvas(controller: c));
    expect((first.isPrivate('e'), c.isPrivate('e')), (false, true));
    await refuses(t, () => stroke(t));
  });

  testWidgets('two canvases with a box of the same id: each answers for its own', (t) async {
    await open(t);
    final (data, _) = await sealedData(passphrase: 'another phrase', inner: noteInner('other'));
    final other = controllerOf(pageOf([encryptedRecord('e', data)], id: 'q'));
    await show(
      t,
      Row(
        children: [
          Expanded(child: PageCanvas(key: const ValueKey('one'), controller: c)),
          Expanded(child: PageCanvas(key: const ValueKey('two'), controller: other)),
        ],
      ),
    );
    expect((c.isPrivate('e'), other.isPrivate('e')), (true, false), reason: 'the other is locked');
    await refuses(t, () => stroke(t));
    final g = await t.startGesture(at(t, _inside) + const Offset(700, 0), kind: PointerDeviceKind.stylus);
    await g.moveBy(const Offset(20, 5));
    await g.up();
    await t.pump();
    expect(other.page.nodes.length, 2, reason: 'drawn on the other page');
  });

  testWidgets('a drawing over the box is looked through, a note or a locked box over it is not', (t) async {
    BoxRecord over(BoxCodec<Object?> codec, Object? data) =>
        commitBox(createBox(codec, const Bounds(230, 120, 120, 60)), codec, data).withId('over');
    await open(t, held: true, above: [over(const DrawingCodec(), dot)]);
    final before = bytes();
    await stroke(t);
    expect((bytes(), notice().evaluate().length), (before, 1));

    final (data, _) = await sealedData(passphrase: 'another phrase', inner: noteInner('locked'));
    for (final top in [over(const NoteCodec(), NoteData(noteDoc('over'))), encryptedRecord('over', data, x: 230, y: 120)]) {
      await open(t, held: true, above: [top]);
      await stroke(t);
      expect((drawings().length, notice().evaluate().length), (1, 0));
    }
  });

  testWidgets('a click inside its area never ends it, whatever lies over it there', (t) async {
    BoxRecord over(BoxCodec<Object?> codec, Object? data, String id, Bounds at) =>
        commitBox(createBox(codec, at), codec, data).withId(id);
    final (data, _) = await sealedData(passphrase: _passphrase, inner: noteInner('second'));
    await open(
      t,
      above: [
        over(const DrawingCodec(), dot, 'drawing', const Bounds(230, 110, 60, 40)),
        over(const NoteCodec(), NoteData(noteDoc('over')), 'note', const Bounds(310, 60, 60, 60)),
        encryptedRecord('f', data, x: 420),
      ],
    );
    final e = c.page.node('e')!.bounds!.rect;
    for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
      for (final point in [
        const Offset(250, 130), // the drawing
        const Offset(340, 115), // the note
        const Offset(440, 140), // another encrypted box
        e.topCenter - const Offset(0, 6), // the grip
        e.bottomRight, // a resize handle
        e.centerLeft + const Offset(1, 0),
      ]) {
        await click(t, const Offset(130, 140));
        final spare = c.page;
        await t.tapAt(at(t, point), kind: kind);
        await t.pumpAndSettle();
        expect(c.isPrivate('e'), isTrue, reason: '$point ${kind.name}');
        final before = bytes();
        await stroke(t, from: const Offset(130, 140), by: const Offset(20, 5));
        expect(bytes(), before, reason: '$point ${kind.name}');
        await t.pumpAndSettle();
        c.applyExternal(spare, save: false);
        await t.pumpAndSettle();
      }
    }
  });

  testWidgets('a resting palm does nothing during a refused stroke, before or after it lands', (t) async {
    await open(t);
    await click(t, _inside);
    final nodes = c.page.nodes.length;
    final view = canvas(t).view!;
    final palm = await t.startGesture(at(t, _outside), pointer: 20);
    final pen = await t.startGesture(at(t, _inside), pointer: 21, kind: PointerDeviceKind.stylus);
    final side = await t.startGesture(at(t, _outside + const Offset(80, 20)), pointer: 22);
    await side.moveBy(const Offset(4, 4));
    await pen.moveBy(const Offset(30, 0));
    await palm.up();
    await side.up();
    await pen.up();
    await t.pumpAndSettle();
    expect((c.page.nodes.length, canvas(t).view!.offset, canvas(t).view!.scale), (nodes, view.offset, view.scale));
    // With the pen picked, a palm draws nothing while the refused pen is down.
    canvas(t).tools.select(drawing.pen);
    await t.pump();
    final again = await t.startGesture(at(t, _inside), pointer: 23, kind: PointerDeviceKind.stylus);
    final hand = await t.startGesture(at(t, _outside), pointer: 24);
    await hand.moveBy(const Offset(20, 0));
    await hand.up();
    await again.up();
    await t.pump();
    expect(drawings(), isEmpty);
    await stroke(t, from: _outside);
    expect(drawings(), hasLength(1), reason: 'the refusal ended with its pointer');
  });

  testWidgets('the eraser still erases over the box', (t) async {
    await open(t);
    await stroke(t, from: const Offset(60, 140), by: const Offset(200, 0)); // starts outside
    expect(drawings(), hasLength(1));
    await stroke(t, from: _inside - const Offset(30, 20), by: const Offset(0, 50), kind: PointerDeviceKind.invertedStylus);
    expect((drawings().length, notice().evaluate().length), (0, 0));
  });

  testWidgets('a refused finger draws nothing, a pen elsewhere does, a pen in the box doesn\'t, and a second finger still pinches', (t) async {
    for (final cancel in [false, true]) {
      await open(t, held: true);
      canvas(t).tools.select(drawing.pen);
      await t.pump();
      final finger = await t.startGesture(at(t, _inside), pointer: 30);
      final pen = await t.startGesture(at(t, _outside), pointer: 31, kind: PointerDeviceKind.stylus);
      await pen.moveBy(const Offset(30, 0));
      await pen.up();
      await t.pump();
      expect(drawings(), hasLength(1));
      final inked = writePage(c.page);
      await stroke(t);
      // Out of the box: a refusal isn't thought over again.
      await finger.moveBy(const Offset(450, 0));
      await t.pump();
      expect(writePage(c.page), inked);
      expect(notice(), findsOneWidget);
      await (cancel ? finger.cancel() : finger.up());
      await t.pump();
      await stroke(t, from: _outside, kind: PointerDeviceKind.touch);
      expect(writePage(c.page), isNot(inked), reason: 'the refusal ended with its finger');
      await t.pumpAndSettle();
    }

    await open(t, held: true);
    canvas(t).tools.select(drawing.pen);
    await t.pump();
    final scale = canvas(t).view!.scale;
    final one = await t.startGesture(at(t, _inside), pointer: 32);
    final two = await t.startGesture(at(t, _inside + const Offset(120, 0)), pointer: 33);
    await two.moveBy(const Offset(120, 0));
    await t.pump();
    expect(canvas(t).view!.scale, greaterThan(scale));
    await one.up();
    await two.up();
    await t.pumpAndSettle();
    expect(drawings(), isEmpty);
  });

  // Each ends the private text before the next frame: ink is ordinary at once, and the
  // old notice's Lock doesn't reach what comes after.
  Future<BoxRecord> replaced() async {
    final (data, _) = await sealedData(passphrase: 'another phrase', inner: noteInner('theirs'));
    return encryptedRecord('e', data, rev: 'theirs');
  }

  final ends = <String, Future<void> Function(WidgetTester)>{
    'removed here': (t) async => c.delete('e'),
    'removed by a sync': (t) async => c.applyExternal(c.page.removeNode('e'), save: false),
    'given another body by a sync': (t) async =>
        c.applyExternal(c.page.replaceNode(await replaced()), save: false),
    'given another body and sealed by a sync': (t) async => c.applyExternal(
      c.page.replaceNode((await replaced()).withSeal(BoxSeal(rev: 'theirs', at: 1, by: 'steward'))),
      save: false,
    ),
    'of a newer version by a sync': (t) async {
      final box = c.page.node('e')! as BoxRecord;
      c.applyExternal(
        c.page.replaceNode(
          BoxRecord.create(
            id: 'e',
            typeId: box.typeId,
            dataVersion: box.dataVersion + 1,
            bounds: box.bounds,
            data: RawJson.encode(box.data!.decode()), // read from a file: another object
            snapshotText: box.snapshotText,
            rev: 'newer',
          ),
        ),
        save: false,
      );
    },
    'of a type the page disallows': (t) async {
      c.disallowedTypes = {encryptedBoxTypeId};
      expect(c.isPrivate('e'), isFalse, reason: 'before the frame');
      await show(t, PageCanvas(controller: c, disallowedTypes: c.disallowedTypes)); // as the app
    },
    'of a module switched off': (t) async => c.modules.setEnabled(encryptedBoxTypeId, false),
    'locked as the app quits': (t) async => access.lockAllNow(),
  };
  ends.forEach((name, end) {
    testWidgets('$name: no private text from that moment, and the notice goes', (t) async {
      await open(t, held: true);
      await stroke(t);
      await t.pumpAndSettle();
      final late = t.widget<SnackBarAction>(noticeLock).onPressed;
      expect(c.isPrivate('e'), isTrue);
      await end(t);
      expect(c.isPrivate('e'), isFalse);
      await stroke(t);
      expect(drawings(), hasLength(1));
      if (name.contains('module')) await show(t, PageCanvas(controller: c)); // as the app
      await t.pumpAndSettle();
      expect(notice(), findsNothing);
      final before = bytes(), clears = access.secureCopyClears;
      late();
      await t.pumpAndSettle();
      expect((bytes(), access.secureCopyClears, t.takeException()), (before, clears, null));
    });
  });

  testWidgets('sealed by a sync with its text still on the screen: refused until it locks', (t) async {
    await open(t, held: true);
    c.applyExternal(
      c.page.replaceNode((c.page.node('e')! as BoxRecord).withSeal(BoxSeal(rev: 'r-e', at: 1, by: 'steward'))),
      save: false,
    );
    await refuses(t, () => stroke(t));
    await t.pumpAndSettle();
    expect(find.textContaining('mine', findRichText: true), findsOneWidget);
    await refuses(t, () => stroke(t));
    await t.pumpAndSettle();
    access.lockAllNow();
    await t.pumpAndSettle();
    expect(notice(), findsNothing);
    await stroke(t);
    expect(drawings(), hasLength(1));
  });

  testWidgets('a Lock kept from before a lock or a replacement never locks what came after', (t) async {
    for (final replace in [false, true]) {
      await open(t, held: true);
      await stroke(t);
      await t.pumpAndSettle();
      final late = t.widget<SnackBarAction>(noticeLock).onPressed;
      final was = c.privateEditor('e')!.origin;
      if (replace) {
        // The same data key: the box stays unlocked, with another editor.
        c.applyExternal(c.page.replaceNode(withText('theirs')), save: false);
      } else {
        c.privateEditor('e')!.lock();
        await t.pumpAndSettle();
        await t.tap(k('enc-unlock').first, kind: PointerDeviceKind.mouse); // the key is held
      }
      await t.pumpAndSettle();
      expect(c.privateEditor('e')?.origin, allOf(isNotNull, isNot(same(was))), reason: 'replaced: $replace');
      expect(notice(), findsNothing);
      late();
      await t.pumpAndSettle();
      expect((k('enc-lock').evaluate().length, c.isPrivate('e')), (1, true));
      await refuses(t, () => stroke(t));
      await t.pumpAndSettle();
    }
  });
}

/// A stroke that is refused with [c] holding drawings already.
Future<void> refuses2(WidgetTester t, CanvasController c, Future<void> Function() draw) async {
  final before = writePage(c.page);
  await draw();
  expect(writePage(c.page), before);
  expect(find.text(inkInPrivateBoxNotice), findsOneWidget);
}
