// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// One rule, over random clicks, picks, keys, locks and strokes: a stroke that
// starts over an opened encrypted box, seen through drawings, makes no page ink
// (0024). The test keeps its own idea of "opened": clicked since the unlock, with no
// click outside its rectangle after it.

import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
// ignore: implementation_imports
import 'package:noted_box_encrypted/src/encrypted_module.dart' show encryptedBoxDebugState;
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/boxes/encrypted/test/support.dart';

const _passphrase = 'correct horse battery';
// About a second each; more with --dart-define=inkSeeds=500, from --dart-define=inkFrom=0.
const _seeds = int.fromEnvironment('inkSeeds', defaultValue: 50);
const _from = int.fromEnvironment('inkFrom');
const _perTest = 25;
const _steps = 18;

void main() {
  setUp(() {
    debugAllowWeakKdf = true;
    addTearDown(() => debugAllowWeakKdf = false);
  });

  var refused = 0, drawn = 0;

  Future<void> run(WidgetTester t, int seed) async {
    final random = Random(seed);
    final access = FakeEncryptedAccess(context: () => find.byType(PageCanvas).evaluate().first);
    final encrypted = EncryptedModule(access: access, derive: fakeDerive);
    final drawing = DrawingModule();
    final (first, _) = await sealedData(passphrase: _passphrase, inner: noteInner('one'));
    final (second, _) = await sealedData(passphrase: _passphrase, inner: noteInner('two'));
    final keys = [(first, await fakeKek(_passphrase, first.kdf)), (second, await fakeKek(_passphrase, second.kdf))];
    void holdKeys() {
      for (final (data, kek) in keys) {
        encrypted.session.put(data.scope, data.kdf, kek.copy());
      }
    }

    holdKeys();
    BoxRecord note(String id, Bounds at) =>
        commitBox(createBox(const NoteCodec(), at), const NoteCodec(), NoteData(noteDoc(id))).withId(id);
    final c = CanvasController(
      pageOf([
        note('under', const Bounds(60, 60, 200, 80)),
        encryptedRecord('e', first),
        encryptedRecord('f', second, x: 380, y: 130),
        note('over', const Bounds(260, 80, 90, 60)),
      ]),
      ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(drawing)
        ..register(encrypted),
    );
    final app = UniqueKey();
    Future<void> show(Widget body) async {
      await t.pumpWidget(
        MaterialApp(
          key: app,
          localizationsDelegates: noteLocalizationsDelegates,
          home: Scaffold(body: body),
        ),
      );
      await t.pumpAndSettle();
    }

    await show(PageCanvas(key: UniqueKey(), controller: c));
    var canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
    final opened = <String>{};
    final did = <String>[];

    Offset at(Offset page) => t.getTopLeft(find.byKey(PageCanvas.overlayKey)) + canvas.view!.toScreen(page);
    bool unlocked(String id) => c.page.node(id) != null && (encryptedBoxDebugState(id)?.dataKey ?? false);
    bool isDrawing(CanvasNode n) => n is BoxRecord && n.typeId == DrawingCodec.id;
    Rect? rectOf(String id) => c.page.node(id)?.bounds?.rect;
    // In one of the encrypted boxes, mostly; its edges and what lies round it, too.
    Offset point({bool inOpened = false}) {
      final r = rectOf(inOpened && opened.isNotEmpty ? opened.first : (random.nextBool() ? 'e' : 'f'));
      if (r == null || random.nextInt(5) == 0) {
        return Offset(40 + random.nextDouble() * 800, 40 + random.nextDouble() * 400);
      }
      return Offset(r.left - 8 + random.nextDouble() * (r.width + 16), r.top - 8 + random.nextDouble() * (r.height + 16));
    }

    bool onScreen(Offset page) => (t.getRect(find.byKey(PageCanvas.overlayKey)).deflate(4)).contains(at(page));

    Future<void> click(PointerDeviceKind kind) async {
      if (canvas.tools.active != null) {
        did.add('Select');
        canvas.tools.select(null);
        await t.pumpAndSettle();
      }
      // The unlocked box that a click at [p] surely goes into.
      String? intoAt(Offset p) {
        final hit = [
          for (final n in c.page.nodes.reversed)
            if (n.bounds!.rect.inflate(30).contains(p)) n.id,
        ].firstOrNull;
        return hit != null && unlocked(hit) && rectOf(hit)!.contains(p) ? hit : null;
      }

      // Inside an opened box, mostly: on what lies over it there, too.
      var p = point(inOpened: random.nextInt(4) > 0);
      // With no box opened, mostly one that opens a box.
      if (opened.isEmpty && random.nextInt(4) > 0) {
        for (var i = 0; i < 40 && (intoAt(p) == null || !onScreen(p)); i++) {
          p = point();
        }
      }
      if (!onScreen(p)) return;
      final into = intoAt(p);
      opened.removeWhere((id) => rectOf(id)?.contains(p) != true);
      did.add('click ${kind.name} $p into $into');
      await t.tapAt(at(p), kind: kind);
      await t.pumpAndSettle();
      if (into != null) opened.add(into);
    }

    Future<void> key(LogicalKeyboardKey key, {bool ctrl = false}) async {
      did.add('key ${ctrl ? 'Ctrl+' : ''}${key.keyLabel}');
      if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(key);
      if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
    }

    Future<void> stroke() async {
      final p = point(inOpened: random.nextInt(3) > 0);
      final active = canvas.tools.active;
      if (!onScreen(p) || active == drawing.eraser) return;
      final kind = active == null
          ? PointerDeviceKind.stylus
          : [PointerDeviceKind.stylus, PointerDeviceKind.mouse, PointerDeviceKind.touch][random.nextInt(3)];
      final top = c.page.nodes.reversed.where((n) => !isDrawing(n) && n.bounds!.rect.contains(p)).firstOrNull?.id;
      did.add('stroke ${kind.name} $p over $top, opened $opened');
      final before = writePage(c.page);
      final g = await t.startGesture(at(p), kind: kind);
      await g.moveBy(const Offset(12, 4));
      await g.moveBy(const Offset(12, 4));
      await g.up();
      await t.pumpAndSettle();
      final inked = writePage(c.page) != before;
      if (opened.contains(top)) {
        expect(inked, isFalse, reason: 'seed $seed:\n${did.join('\n')}');
        refused++;
      } else if (inked) {
        drawn++;
      }
    }

    for (var i = 0; i < _steps; i++) {
      switch (random.nextInt(24)) {
        case < 6:
          await click(random.nextInt(3) == 0 ? PointerDeviceKind.touch : PointerDeviceKind.mouse);
        case < 11:
          await stroke();
        case 11:
          did.add('pick');
          canvas.tools.select([null, null, drawing.pen, drawing.eraser][random.nextInt(4)]);
          await t.pumpAndSettle();
        case 12:
          await key([LogicalKeyboardKey.escape, LogicalKeyboardKey.tab, LogicalKeyboardKey.delete][random.nextInt(3)]);
        case 13:
          await key(random.nextInt(3) == 0 ? LogicalKeyboardKey.keyY : LogicalKeyboardKey.keyZ, ctrl: true);
        case 14:
          did.add('scroll or zoom');
          final zoom = random.nextBool();
          if (zoom) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await t.sendEventToBinding(
            PointerScrollEvent(position: t.getCenter(find.byType(PageCanvas)), scrollDelta: Offset(0, random.nextBool() ? 40 : -40)),
          );
          if (zoom) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await t.pumpAndSettle();
        case 15:
          final p = point();
          if (!onScreen(p)) break;
          did.add('menu $p');
          await t.tapAt(at(p), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
          await t.pumpAndSettle();
          await key(LogicalKeyboardKey.escape);
        case 16:
          // The grip or a handle, dragged.
          final id = random.nextBool() ? 'e' : 'f';
          final r = rectOf(id);
          if (r == null || canvas.tools.active != null) break;
          final from = random.nextBool() ? r.topCenter - const Offset(0, 6) : r.bottomRight;
          if (!onScreen(from)) break;
          did.add('drag $id from $from');
          await t.dragFrom(at(from), const Offset(30, 24), kind: PointerDeviceKind.mouse);
          await t.pumpAndSettle();
        case 17:
          did.add('window away and back');
          for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
            t.binding.handleAppLifecycleStateChanged(s);
            await t.pumpAndSettle();
          }
        case 18:
          final lock = find.byKey(const ValueKey('enc-lock'));
          final notice = find.widgetWithText(SnackBarAction, 'Lock');
          did.add('lock');
          if (notice.evaluate().isNotEmpty) {
            await t.tap(notice);
          } else if (random.nextBool() || lock.evaluate().isEmpty) {
            access.lockAllNow();
          } else {
            t.widget<IconButton>(lock.first).onPressed!();
          }
          await t.pumpAndSettle();
          opened.removeWhere((id) => c.page.node(id) != null && !unlocked(id));
        case 19:
          did.add('unlock');
          holdKeys();
          final button = find.byKey(const ValueKey('enc-unlock'));
          for (final b in button.evaluate().toList()) {
            (b.widget as TextButton).onPressed?.call();
          }
          await t.pumpAndSettle();
        case < 23:
          // The old canvas goes first, or the new one is mounted first.
          final gap = random.nextBool();
          did.add('remount${gap ? ' after a gap' : ''}');
          if (gap) await show(const SizedBox());
          await show(PageCanvas(key: UniqueKey(), controller: c));
          canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
        case 23:
          // Everything locked and unlocked, a click into a box, a new canvas.
          did.add('lock all, unlock, click, remount');
          access.lockAllNow();
          await t.pumpAndSettle();
          opened.removeWhere((id) => c.page.node(id) != null && !unlocked(id));
          holdKeys();
          for (final b in find.byKey(const ValueKey('enc-unlock')).evaluate().toList()) {
            (b.widget as TextButton).onPressed?.call();
          }
          await t.pumpAndSettle();
          await click(PointerDeviceKind.mouse);
          await show(PageCanvas(key: UniqueKey(), controller: c));
          canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
      }
      opened.removeWhere((id) => c.page.node(id) != null && !unlocked(id));
      expect(t.takeException(), isNull, reason: 'seed $seed:\n${did.join('\n')}');
    }
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    c.dispose();
  }

  for (var from = _from; from < _from + _seeds; from += _perTest) {
    testWidgets('no page ink over an opened box, seeds $from to ${from + _perTest - 1}', (t) async {
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final (refusedBefore, drawnBefore) = (refused, drawn);
      for (var seed = from; seed < from + _perTest; seed++) {
        await run(t, seed);
      }
      debugPrint('refused ${refused - refusedBefore}, drawn ${drawn - drawnBefore}');
      // Both answers were seen often.
      expect((refused - refusedBefore > 5, drawn - drawnBefore > 10), (true, true));
    });
  }
}
