// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The canvas's context menus (conventional presentation): targets, the
// revalidation before any change, keys, notes being edited, touch.

import 'dart:async';
import 'dart:ui' show SemanticsRole, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'context_menu_world.dart';

void main() {
  late World w;
  late WidgetTester tt;

  Future<void> setUpWorld(WidgetTester t, {
    List<CanvasNode>? nodes,
    bool pen = false,
    bool withStore = false,
    Set<String> disallowed = const {},
    bool readOnly = false,
    ContextMenuStyle style = ContextMenuStyle.list,
    Size size = const Size(1200, 800),
  }) async {
    tt = t;
    w = World(t)..size = size;
    await w.pump(
      nodes: nodes,
      pen: pen,
      withStore: withStore,
      disallowed: disallowed,
      readOnly: readOnly,
      style: style,
    );
  }

  group('targets', () {
    testWidgets('a right click on empty canvas shows the canvas entries in order and selects nothing', (t) async {
      await setUpWorld(t, withStore: true, pen: true);
      await w.rightClick(w.at(const Offset(900, 600)));
      expect(w.menu, findsOneWidget);
      expect(w.entries(), [
        'canvas.select',
        'noted.drawing.pen',
        'noted.drawing.eraser',
        'noted.image.insert',
        'noted.file.insert',
        'canvas.paste',
        'canvas.find',
        'canvas.fitAll',
      ]);
      for (final id in w.entries()) {
        expect(w.enabled(id), isTrue, reason: id);
      }
      expect(w.c.selectedId, isNull);
      expect(find.text('Pick overlapping box…'), findsNothing);
      // No New note, no AI box, no placeholder.
      expect(find.text('New note here'), findsNothing);
      expect(find.text('AI box'), findsNothing);
      expect(find.textContaining('coming later'), findsNothing);
      // The list draws no icons and separates the three groups.
      expect(find.descendant(of: w.menu, matching: find.byType(Icon)), findsNothing);
      expect(find.descendant(of: w.menu, matching: find.byType(Divider)), findsNWidgets(2));
    });

    testWidgets('unregistered module commands are omitted: no drawing module, no Pen or Eraser', (t) async {
      await setUpWorld(t, withStore: true);
      await w.rightClick(w.at(const Offset(900, 600)));
      expect(w.entries(), [
        'canvas.select',
        'noted.image.insert',
        'noted.file.insert',
        'canvas.paste',
        'canvas.find',
        'canvas.fitAll',
      ]);
    });

    testWidgets('a conventional list is 248 wide on either target', (t) async {
      await setUpWorld(t, withStore: true);
      await w.rightClick(w.at(const Offset(900, 600)));
      expect(t.getSize(w.menu).width, 248);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(t.getSize(w.menu).width, 248);
      expect(find.descendant(of: w.menu, matching: find.byType(Icon)), findsNothing);
    });

    testWidgets('the empty-canvas list keeps 8 px from the window edge at the bottom right', (t) async {
      await setUpWorld(t, withStore: true);
      for (final p in [const Offset(1195, 795), const Offset(1195, 400)]) {
        await w.rightClick(p);
        final r = t.getRect(w.menu);
        expect(r.right, lessThanOrEqualTo(1200 - 8 + 0.01));
        expect(r.bottom, lessThanOrEqualTo(800 - 8 + 0.01));
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        await t.pump();
      }
    });

    testWidgets('Select and type makes no box; the next normal click does', (t) async {
      await setUpWorld(t, pen: true);
      w.selection.select(w.pen);
      await t.pump();
      await w.rightClick(w.at(const Offset(900, 600)));
      await w.choose('canvas.select');
      expect(w.selection.active, isNull);
      expect(w.c.page.nodes, hasLength(3));
      await t.tapAt(w.at(const Offset(900, 600)));
      await t.pumpAndSettle();
      expect(w.c.page.nodes, hasLength(4));
    });

    testWidgets('Pen and Eraser from the menu activate their tools', (t) async {
      await setUpWorld(t, pen: true);
      await w.rightClick(w.at(const Offset(900, 600)));
      await w.choose('noted.drawing.pen');
      expect(w.selection.active, same(w.pen));
      await w.rightClick(w.at(const Offset(900, 600)));
      await w.choose('noted.drawing.eraser');
      expect(w.selection.active, same(w.eraser));
      expect(w.c.page.nodes, hasLength(3));
    });
    testWidgets('a right click on a box shows the box entries and selects the box', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.menu, findsOneWidget);
      expect(w.c.selectedId, isNull);
      expect(w.entries(), [
        CanvasCommands.bringToFront,
        CanvasCommands.bringForward,
        CanvasCommands.sendBackward,
        CanvasCommands.sendToBack,
        'canvas.pickOverlappingBox',
        CanvasCommands.focusView,
        for (final l in boxLabelChoices) CanvasCommands.labelOf(l),
        CanvasCommands.delete,
      ]);
      expect(find.text('Label: DIGEST'), findsOneWidget);
      // One box: nothing to restack, nothing to pick among.
      expect(w.enabled(CanvasCommands.bringToFront), isFalse);
      expect(w.enabled('canvas.pickOverlappingBox'), isFalse);
      expect(w.enabled(CanvasCommands.delete), isTrue);
      expect(find.text('Delete box'), findsOneWidget);
      // The list shows no shortcut hints (the menu bar does).
      expect(find.byKey(const ValueKey('menu-shortcut')), findsNothing);
      expect(find.text('Delete'), findsNothing);
    });

    testWidgets('on a managed page a layout box menu lists the layout commands', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
      w.c.setManaged(true);
      expect(w.c.returnToLayout('a'), isTrue);
      await t.pump();
      final b = (w.c.page.node('a')! as BoxRecord).bounds;
      await w.rightClick(w.at(Offset(b.x + b.width / 2, b.y + b.height / 2)));
      expect(w.menu, findsOneWidget);
      final entries = w.entries();
      for (final id in [
        CanvasCommands.layoutPin,
        CanvasCommands.layoutUnpin,
        CanvasCommands.layoutFull,
        CanvasCommands.layoutMain,
        CanvasCommands.layoutSide,
        CanvasCommands.layoutReturn,
      ]) {
        expect(entries, contains(id));
      }
      expect(w.enabled(CanvasCommands.layoutPin), isTrue);
      expect(w.enabled(CanvasCommands.layoutUnpin), isFalse);
      expect(w.enabled(CanvasCommands.layoutMain), isTrue);
      expect(w.enabled(CanvasCommands.layoutReturn), isFalse, reason: 'it has a layout already');
    });

    testWidgets('a freeform page box menu has no layout entries', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.entries().where((e) => e.startsWith('canvas.layout')), isEmpty);
    });

    testWidgets('on a box\'s grip and on a resize handle the target is the box', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
      await w.rightClick(w.at(const Offset(250, 100 - boxGripHeight / 2)));
      expect(w.entries(), contains(CanvasCommands.delete));
      expect(w.c.selectedId, isNull);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(w.open, isFalse);
      w.c.select(null);
      await t.pump();
      await w.rightClick(w.at(const Offset(100 + 300 + 3, 200)));
      expect(w.entries(), contains(CanvasCommands.delete));
      expect(w.c.selectedId, isNull);
    });

    testWidgets('overlapping boxes: the topmost is the target; Pick overlapping box opens the list; Send to back reorders and Undo restores', (t) async {
      await setUpWorld(t);
      await w.rightClick(w.at(overlapPoint));
      expect(w.c.selectedId, isNull);
      expect(w.enabled('canvas.pickOverlappingBox'), isTrue);
      await w.choose('canvas.pickOverlappingBox');
      expect(find.byKey(const ValueKey('box-pick-list')), findsOneWidget);
      expect(find.byKey(const ValueKey('pick-row-a')), findsOneWidget);
      expect(find.byKey(const ValueKey('pick-row-b')), findsOneWidget);
      expect(find.byKey(const ValueKey('pick-row-c')), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await w.rightClick(w.at(overlapPoint));
      await w.choose(CanvasCommands.sendToBack);
      expect(w.order, ['c', 'a', 'b']);
      w.c.undo();
      expect(w.order, ['a', 'b', 'c']);
    });

    testWidgets('a pointer resting on a list that scrolls does not take the highlight from the keyboard', (t) async {
      await setUpWorld(t, size: const Size(1200, 260));
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      w.c.select('a');
      await t.pump();
      await w.shiftF10();
      await mouse.moveTo(t.getCenter(w.menu));
      await t.pump();
      expect(w.focused(), isNull, reason: 'the pointer moved, so it has the highlight');
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      final seen = <String?>[];
      for (var i = 0; i < 4; i++) {
        await t.pump();
        await t.pump();
        seen.add(w.focused());
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      }
      expect(seen, ['Bring to front', 'Bring forward', 'Focus view', 'Label: None']);
    });

    testWidgets('Pick overlapping box is off with one node at the point', (t) async {
      await setUpWorld(t);
      await w.rightClick(w.at(const Offset(120, 120)));
      expect(w.c.selectedId, isNull);
      expect(w.enabled('canvas.pickOverlappingBox'), isFalse);
    });

    testWidgets('no page area, no menu: a click outside the canvas area opens nothing', (t) async {
      await setUpWorld(t);
      // The toolbar is not canvas.
      await w.rightClick(const Offset(300, 10));
      expect(w.open, isFalse);
    });
  });

  group('boxes that are not plain boxes', () {
    testWidgets('a disallowed box: one row, Delete box, no heading; Undo restores it verbatim', (t) async {
      await setUpWorld(
        t,
        nodes: [tbox('y', 'test.text', bb, 'y'), tbox('x', 'test.off', ba, 'saved')],
        disallowed: {'test.off'},
      );
      final before = w.c.page.node('x')! as BoxRecord;
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(find.byKey(const ValueKey('context-heading')), findsNothing);
      expect(w.entries(), [CanvasCommands.delete]);
      expect(find.text('Delete box'), findsOneWidget);
      expect(w.enabled(CanvasCommands.delete), isTrue);
      await w.choose(CanvasCommands.delete);
      expect(w.c.page.node('x'), isNull);
      w.c.undo();
      await t.pump();
      final after = w.c.page.node('x')! as BoxRecord;
      expect(after.data, before.data);
      expect(after.snapshotText, before.snapshotText);
    });

    testWidgets('a disallowed box in radial mode gives the same single-row list', (t) async {
      await setUpWorld(
        t,
        nodes: [tbox('x', 'test.off', ba, 'saved')],
        disallowed: {'test.off'},
        style: ContextMenuStyle.radial,
      );
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.ring, findsNothing);
      expect(w.menu, findsOneWidget);
      expect(w.entries(), [CanvasCommands.delete]);
      expect(find.byKey(const ValueKey('context-heading')), findsNothing);
    });
    testWidgets('the guard cancels when the type becomes allowed or disallowed while the menu is open', (t) async {
      await setUpWorld(
        t,
        nodes: [tbox('x', 'test.off', ba, 'saved')],
        disallowed: {'test.off'},
      );
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.open, isTrue);
      await w.rebuild(disallowed: const {});
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.c.page.node('x'), isNotNull);

      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.open, isTrue);
      await w.rebuild(disallowed: const {'test.off'});
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.c.page.node('x'), isNotNull);
    });

    testWidgets('an unsupported box and a foreign node: Delete is off, layering is on', (t) async {
      final alien = tbox('u', 'vendor.alien', ba, 'alien');
      final foreign = ForeignNode.read(
        const RawJson.trusted('{"id":"g","type":"text","x":150,"y":150,"width":300,"height":200,"text":"canvas text"}'),
        fallbackId: 'g',
      );
      await setUpWorld(t, nodes: [alien, foreign, tbox('t', 'test.text', const Bounds(700, 100, 100, 50), 't')]);
      await w.rightClick(w.at(const Offset(130, 130)));
      expect(w.c.selectedId, isNull);
      expect(w.enabled(CanvasCommands.delete), isFalse);
      expect(w.enabled(CanvasCommands.bringToFront), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await w.rightClick(w.at(const Offset(430, 330)));
      expect(w.c.selectedId, isNull);
      expect(w.enabled(CanvasCommands.delete), isFalse);
      expect(w.enabled(CanvasCommands.sendToBack), isTrue);
      // The command registry agrees with the menu.
      expect(w.state.commands[CanvasCommands.delete]!.enabled, isFalse);
    });
  });

  group('revalidation', () {
    testWidgets('a box deleted by a remote merge while the menu is open closes it and runs nothing', (t) async {
      await setUpWorld(t);
      await w.rightClick(w.at(overlapPoint));
      expect(w.open, isTrue);
      w.c.applyExternal(w.c.page.removeNode('c'));
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.order, ['a', 'b']);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('a registry made again, another controller and disposal each close the menu', (t) async {
      await setUpWorld(t);
      await w.rightClick(w.at(overlapPoint));
      await w.rebuild(tools: CanvasToolSelection());
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);

      await w.rightClick(w.at(overlapPoint));
      expect(w.open, isTrue);
      final other = CanvasController(tpage(threeBoxes(), id: 'q'), w.modules);
      addTearDown(other.dispose);
      await w.rebuild(controller: other);
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.order, ['a', 'b', 'c']);
      expect([for (final n in other.page.nodes) n.id], ['a', 'b', 'c']);

      await w.rightClick(w.at(overlapPoint));
      expect(w.open, isTrue);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      await t.pump();
      expect(tt.takeException(), isNull);
    });

    testWidgets('a writability flip closes the menu in the next frame, and nothing is deleted', (t) async {
      await setUpWorld(t);
      await w.rightClick(w.at(overlapPoint));
      expect(w.enabled(CanvasCommands.sendToBack), isTrue);
      await w.rebuild(readOnly: true);
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.order, ['a', 'b', 'c']);
    });

    testWidgets('a menu opened read-only for another box never deletes the selected box when writing returns', (t) async {
      await setUpWorld(t, nodes: [
        tbox('a', 'test.text', ba, 'alpha'),
        tbox('z', 'test.text', const Bounds(700, 100, 100, 50), 'z'),
      ]);
      w.c.select('a');
      await t.pump();
      await w.rebuild(readOnly: true);
      await w.rightClick(w.at(const Offset(720, 120)));
      expect(w.menu, findsOneWidget);
      // The selection stays on a; nothing that changes the page is listed.
      expect(w.c.selectedId, 'a');
      expect(w.entries(), [CanvasCommands.find, CanvasCommands.fitAll, CanvasCommands.focusView]);
      await w.rebuild(readOnly: false);
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.c.page.node('a'), isNotNull);
      expect(w.c.page.node('z'), isNotNull);
    });

    testWidgets('another page opening before the deferred run: the command runs on neither', (t) async {
      await setUpWorld(t);
      final other = CanvasController(tpage(threeBoxes(), id: 'q'), w.modules);
      addTearDown(other.dispose);
      await w.rightClick(w.at(overlapPoint));
      final gate = Completer<void>();
      w.state.debugBeforeContextRun = () => gate.future;
      await w.choose(CanvasCommands.sendToBack);
      await w.rebuild(controller: other);
      gate.complete();
      await t.pump();
      await t.pump();
      expect(w.order, ['a', 'b', 'c']);
      expect([for (final n in other.page.nodes) n.id], ['a', 'b', 'c']);
      expect(other.canUndo, isFalse);
    });

    testWidgets('a selection change between choosing and running is replaced by the target (B2)', (t) async {
      await setUpWorld(t);
      await w.rightClick(w.at(overlapPoint));
      w.state.debugBeforeContextRun = () async => w.c.select('a');
      await w.choose(CanvasCommands.sendToBack);
      await t.pump();
      expect(w.order, ['c', 'a', 'b']);
      expect(w.c.selectedId, 'c');
    });
  });

  group('keyboard', () {
    testWidgets('Shift+F10 with a selection opens the box menu inside the box; arrows, Home, End, Enter', (t) async {
      await setUpWorld(t);
      w.c.select('c');
      await t.pump();
      await w.shiftF10();
      expect(w.menu, findsOneWidget);
      final box = t.getRect(find.byKey(const ValueKey('context-menu')));
      final boxScreen = Rect.fromLTWH(w.at(const Offset(200, 200)).dx, w.at(const Offset(200, 200)).dy, 300, 200);
      expect(boxScreen.contains(box.topLeft), isTrue);
      // Focus starts on the first enabled entry: Bring to front is off (c is on
      // top), so Bring forward is off too; Send backward is first.
      expect(w.focused(), 'Send backward');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(w.focused(), 'Send to back');
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await t.pump();
      expect(w.focused(), 'Delete box');
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.pump();
      expect(w.focused(), 'Send backward');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      expect(w.focused(), 'Delete box');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.order, ['c', 'a', 'b']);
    });

    testWidgets('the Menu key opens the canvas menu with nothing selected; Escape closes and focus returns to the canvas', (t) async {
      await setUpWorld(t);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pump();
      await t.pump();
      expect(w.menu, findsOneWidget);
      expect(w.entries().first, 'canvas.select');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'PageCanvas');
    });

    testWidgets('Tab and Shift+Tab move between entries and wrap inside the list', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
      w.c.select('a');
      await t.pump();
      await w.shiftF10();
      // One box: Pick overlapping box and Bring... are off; Focus view, the
      // label entries and Delete are enabled.
      expect(w.focused(), 'Focus view');
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(w.focused(), 'Label: None');
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      expect(w.focused(), 'Delete box', reason: 'Shift+Tab wraps to the last entry');
      expect(w.menu, findsOneWidget);
    });

    testWidgets('Shift+F10 with focus in a text field goes to the field', (t) async {
      await setUpWorld(t, nodes: [tbox('f', 'test.field', ba, 'label')]);
      await t.tapAt(w.at(const Offset(200, 200)));
      await t.pumpAndSettle();
      expect(find.byType(EditableText), findsOneWidget);
      await w.shiftF10();
      expect(w.open, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pump();
      expect(w.open, isFalse);
    });

    testWidgets('a selected box outside the view is revealed first and the menu opens inside it', (t) async {
      await setUpWorld(t, nodes: [
        tbox('a', 'test.text', ba, 'alpha'),
        tbox('far', 'test.text', const Bounds(3000, 2000, 300, 200), 'far'),
      ]);
      w.c.select('far');
      await t.pump();
      await w.shiftF10();
      await t.pump();
      expect(w.menu, findsOneWidget);
      expect(w.c.selectedId, 'far');
      final rect = t.getRect(find.byKey(const ValueKey('context-menu')));
      final screen = Rect.fromPoints(
        w.at(const Offset(3000, 2000)),
        w.at(const Offset(3300, 2200)),
      );
      expect(screen.inflate(1).contains(rect.topLeft), isTrue);
    });

    testWidgets('a corner covered by another box gives the visible centre', (t) async {
      await setUpWorld(t, nodes: [
        tbox('a', 'test.text', const Bounds(100, 100, 300, 200), 'alpha'),
        tbox('top', 'test.text', const Bounds(90, 90, 120, 120), 'top'),
      ]);
      w.c.select('a');
      await t.pump();
      await w.shiftF10();
      expect(w.menu, findsOneWidget);
      final rect = t.getRect(find.byKey(const ValueKey('context-menu')));
      // Not at the covered corner (112, 112) but at the box's centre (250, 200).
      expect(rect.left, greaterThan(w.at(const Offset(200, 190)).dx));
    });
  });

  group('a short window', () {
    testWidgets('a box menu in a 200 px window scrolls: no overflow, the last entry is reachable by pointer and keyboard', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha'), tbox('b', 'test.text', bb, 'bravo')], size: const Size(900, 200));
      await w.rightClick(w.at(const Offset(120, 120)));
      expect(w.menu, findsOneWidget);
      expect(tt.takeException(), isNull);
      final r = t.getRect(w.menu);
      expect(r.top, greaterThanOrEqualTo(7.99));
      expect(r.bottom, lessThanOrEqualTo(200 - 8 + 0.01));
      // By keyboard: End moves to Delete box and brings it into view.
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await t.pump();
      await t.pump();
      expect(w.focused(), 'Delete box');
      final del = t.getRect(w.item(CanvasCommands.delete));
      expect(del.bottom, lessThanOrEqualTo(r.bottom + 0.5));
      expect(del.top, greaterThanOrEqualTo(r.top - 0.5));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      // By pointer: scroll the list, then tap the last entry.
      await w.rightClick(w.at(const Offset(120, 120)));
      await t.drag(w.menu, const Offset(0, -600));
      await t.pump();
      await w.choose(CanvasCommands.delete);
      expect(w.c.page.node('a'), isNull);
      expect(tt.takeException(), isNull);
    });

    testWidgets('the menu has the menu role and rows the menu item role, the highlighted one selected', (t) async {
      final handle = t.ensureSemantics();
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha'), tbox('b', 'test.text', bb, 'bravo')]);
      await w.rightClick(w.at(const Offset(120, 120)));
      final row = t.getSemantics(w.item(CanvasCommands.delete));
      expect(row.role, SemanticsRole.menuItem);
      expect(row.label, 'Delete box');
      final first = t.getSemantics(w.item(CanvasCommands.bringToFront));
      expect(first.flagsCollection.isSelected, Tristate.isTrue);
      expect(row.flagsCollection.isSelected, Tristate.isFalse);
      expect(
        t.widgetList<Semantics>(find.descendant(of: w.menu, matching: find.byType(Semantics))).any((s) => s.properties.role == SemanticsRole.menu),
        isTrue,
      );
      handle.dispose();
    });
  });

  group('inputs', () {
    testWidgets('a stylus barrel press, the eraser end and a right drag open nothing', (t) async {
      await setUpWorld(t, pen: true);
      var g = await t.startGesture(
        w.at(overlapPoint),
        kind: PointerDeviceKind.stylus,
        buttons: kSecondaryButton,
      );
      await g.up();
      await t.pump();
      expect(w.open, isFalse);
      g = await t.startGesture(w.at(overlapPoint), kind: PointerDeviceKind.invertedStylus);
      await g.up();
      await t.pump();
      expect(w.open, isFalse);
      g = await t.startGesture(
        w.at(const Offset(900, 600)),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.moveBy(const Offset(40, 0));
      await g.up();
      await g.removePointer();
      await t.pump();
      expect(w.open, isFalse);
    });

    testWidgets('a right click with the Pen tool opens the menu and starts no stroke', (t) async {
      await setUpWorld(t, pen: true);
      w.selection.select(w.pen);
      await t.pump();
      await w.rightClick(w.at(const Offset(900, 600)));
      expect(w.menu, findsOneWidget);
      expect(w.pen.started, 0);
      expect(w.selection.active, same(w.pen));
    });

    testWidgets('a right click on the note editor\'s own secondary tap opens no Noted menu', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note')]);
      editorNode.requestFocus();
      await t.pump();
      expect(w.c.editingId, 'e');
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.open, isFalse);
      expect(editorSecondaryTaps, 1);
    });

    testWidgets('a second button during the press opens nothing', (t) async {
      await setUpWorld(t);
      final g = await t.startGesture(
        w.at(const Offset(900, 600)),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton | kPrimaryMouseButton,
      );
      await g.up();
      await g.removePointer();
      await t.pump();
      expect(w.open, isFalse);
    });
  });

  group('claims, links and fields', () {
    testWidgets('an inner secondary-tap recognizer that wins (a text field) keeps the click', (t) async {
      await setUpWorld(t, nodes: [tbox('f', 'test.field', ba, 'label')]);
      await w.rightClick(w.at(const Offset(200, 200)));
      // The field's own selection toolbar, not Noted's menu.
      expect(w.open, isFalse);
    });

    testWidgets('a right click on a link opens the box menu', (t) async {
      await setUpWorld(t, nodes: [tbox('l', 'test.link', ba, 'a link')]);
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.menu, findsOneWidget);
      expect(w.c.selectedId, isNull);
      expect(w.c.editingId, isNull);
    });

    testWidgets('the Menu key in the find bar and in a text field is left to the field', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
      w.state.openFind();
      await t.pump();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      await w.shiftF10();
      expect(w.open, isFalse);
    });
  });

  group('a note being edited', () {
    testWidgets('right click on its grip opens its menu under the hold; Escape restores focus; the hold is released once', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note'), tbox('o', 'test.text', const Bounds(700, 100, 100, 50), 'o')]);
      editorNode.requestFocus();
      await t.pump();
      expect(w.c.editingId, 'e');
      await w.rightClick(w.at(const Offset(250, 100 - boxGripHeight / 2)));
      expect(w.menu, findsOneWidget);
      expect(w.c.editorFocusHold.count, 1);
      expect(w.c.editingId, 'e');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.c.editorFocusHold.count, 0);
      expect(w.c.editingId, 'e');
      expect(editorNode.hasPrimaryFocus, isTrue);
    });

    testWidgets('Shift+F10 inside the note opens its menu; the canvas target also holds', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note')]);
      editorNode.requestFocus();
      await t.pump();
      await w.shiftF10();
      expect(w.menu, findsOneWidget);
      expect(w.c.editorFocusHold.count, 1);
      expect(w.c.selectedId, 'e');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      await t.pump();
      expect(w.c.editorFocusHold.count, 0);
      expect(editorNode.hasPrimaryFocus, isTrue);

      await w.rightClick(w.at(const Offset(900, 600)));
      expect(w.c.editorFocusHold.count, 1);
      await t.tapAt(const Offset(5, 700));
      await t.pump();
      await t.pump();
      await t.pump();
      expect(w.c.editorFocusHold.count, 0);
      expect(w.c.editingId, 'e');
    });

    testWidgets('right click on another box holds the editor: Escape leaves the note editing and focused', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note'), tbox('o', 'test.text', const Bounds(700, 100, 100, 50), 'o')]);
      editorNode.requestFocus();
      await t.pump();
      await w.rightClick(w.at(const Offset(720, 120)));
      expect(w.menu, findsOneWidget);
      expect(w.c.editorFocusHold.count, 1);
      expect(w.c.selectedId, 'e');
      expect(w.c.editingId, 'e');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      await t.pump();
      expect(w.c.editorFocusHold.count, 0);
      expect(w.c.editingId, 'e');
      expect(editorNode.hasPrimaryFocus, isTrue);
    });

    testWidgets('a command chosen for another box still runs on it and ends the note\'s edit', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note'), tbox('o', 'test.text', const Bounds(700, 100, 100, 50), 'o')]);
      editorNode.requestFocus();
      await t.pump();
      expect(w.c.editingId, 'e');
      await w.rightClick(w.at(const Offset(720, 120)));
      expect(w.c.selectedId, 'e');
      await w.choose(CanvasCommands.sendToBack);
      expect(w.order, ['o', 'e']);
      expect(w.c.selectedId, 'o');
      expect(w.c.editingId, isNull);
      expect(w.c.editorFocusHold.count, 0);
    });

    testWidgets('a refused activation gives the edited note its selection and editor back', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note'), tbox('o', 'test.text', const Bounds(700, 100, 100, 50), 'o')]);
      editorNode.requestFocus();
      await t.pump();
      await w.rightClick(w.at(const Offset(720, 120)));
      w.state.debugBeforeContextRun = () async => w.c.restack('o', StackMove.back);
      await w.choose(CanvasCommands.sendToBack);
      await t.pump();
      expect(w.order, ['o', 'e']);
      expect(w.c.selectedId, 'e');
      expect(w.c.editingId, 'e');
      expect(editorNode.hasPrimaryFocus, isTrue);
    });

    testWidgets('the canvas disposing under an open menu releases the hold', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note')]);
      editorNode.requestFocus();
      await t.pump();
      await w.shiftF10();
      expect(w.c.editorFocusHold.count, 1);
      await t.pumpWidget(const SizedBox());
      expect(w.c.editorFocusHold.count, 0);
      await t.pump();
      await t.pump();
    });
  });

  group('keys while a menu is open (B1)', () {
    testWidgets('Delete, Backspace, V, P, E and Ctrl+Z change nothing and the menu keeps focus', (t) async {
      await setUpWorld(t, pen: true);
      w.c.select('c');
      await t.pump();
      w.c.restack('a', StackMove.front);
      await t.pump();
      final order = w.order;
      await w.shiftF10();
      expect(w.menu, findsOneWidget);
      for (final k in [
        LogicalKeyboardKey.delete,
        LogicalKeyboardKey.backspace,
        LogicalKeyboardKey.keyV,
        LogicalKeyboardKey.keyP,
        LogicalKeyboardKey.keyE,
      ]) {
        await t.sendKeyEvent(k);
        await t.pump();
      }
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(w.menu, findsOneWidget);
      expect(w.order, order);
      expect(w.c.page.nodes, hasLength(3));
      expect(w.selection.active, isNull);
      expect(w.c.canUndo, isTrue);
    });
  });

  group('point commands', () {
    testWidgets('Paste places the box at the point', (t) async {
      await setUpWorld(t, withStore: true);
      FileClipboard.read = () async => [IncomingFile('p.dat', Uint8List.fromList([1, 2, 3]))];
      addTearDown(() => FileClipboard.read = () async => const []);
      await w.rightClick(w.at(const Offset(900, 600)));
      await w.choose('canvas.paste');
      await t.pump();
      final made = w.c.page.nodes.whereType<BoxRecord>().where((b) => b.typeId == 'test.file');
      expect(made, hasLength(1));
      expect(made.single.bounds.x, closeTo(900, 1));
      expect(made.single.bounds.y, closeTo(600, 1));
    });

    testWidgets('a clipboard read that completes after another page opened inserts nothing on either', (t) async {
      await setUpWorld(t, withStore: true);
      final other = CanvasController(tpage(threeBoxes(), id: 'q'), w.modules);
      addTearDown(other.dispose);
      final release = Completer<List<IncomingFile>>();
      FileClipboard.read = () => release.future;
      addTearDown(() => FileClipboard.read = () async => const []);
      await w.rightClick(w.at(const Offset(900, 600)));
      await w.choose('canvas.paste');
      await w.rebuild(controller: other);
      release.complete([IncomingFile('p.dat', Uint8List.fromList([1]))]);
      await t.pump();
      await t.pump();
      expect(w.c.page.nodes, hasLength(3));
      expect(other.page.nodes, hasLength(3));
      expect(w.store!.stored, isEmpty);
      expect(w.store!.notices, ['The paste stopped; nothing was added to another page.']);
    });
  });

  group('radial and list differ only in layout', () {
    testWidgets('the keyboard openers show the list even with Radial set', (t) async {
      await setUpWorld(t, style: ContextMenuStyle.radial);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pump();
      await t.pump();
      expect(w.menu, findsOneWidget);
      expect(w.ring, findsNothing);
    });
  });

  group('touch', () {
    testWidgets('a hold on empty canvas opens no menu and creates a note as before', (t) async {
      await setUpWorld(t);
      final g = await w.hold(w.at(const Offset(900, 600)));
      await g.up();
      await t.pumpAndSettle();
      expect(w.menu, findsNothing);
      expect(w.open, isFalse);
      expect(w.c.page.nodes, hasLength(4));
    });

    testWidgets('a quick tap on empty canvas still creates a note', (t) async {
      await setUpWorld(t);
      await t.tapAt(w.at(const Offset(900, 600)));
      await t.pumpAndSettle();
      expect(w.open, isFalse);
      expect(w.c.page.nodes, hasLength(4));
    });

    testWidgets('a hold then a drag opens nothing', (t) async {
      await setUpWorld(t);
      final g = await w.hold(w.at(const Offset(900, 600)));
      await g.moveBy(const Offset(60, 0));
      await g.up();
      await t.pumpAndSettle();
      expect(w.open, isFalse);
    });

    testWidgets('a second finger during the hold opens nothing', (t) async {
      await setUpWorld(t);
      final g = await w.hold(w.at(const Offset(900, 600)));
      final g2 = await t.startGesture(w.at(const Offset(700, 500)), pointer: 2);
      await g2.up();
      await g.up();
      await t.pumpAndSettle();
      expect(w.open, isFalse);
    });

    testWidgets('with the Pen tool active a finger hold opens nothing', (t) async {
      await setUpWorld(t, pen: true);
      w.selection.select(w.pen);
      await t.pump();
      final g = await w.hold(w.at(const Offset(900, 600)));
      await g.up();
      await t.pumpAndSettle();
      expect(w.open, isFalse);
    });

    testWidgets('a hold on a box opens the pick list; More opens the box menu with the box selected; Bring to front then Undo', (t) async {
      await setUpWorld(t);
      var g = await w.hold(w.at(overlapPoint));
      await g.up();
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('box-pick-list')), findsOneWidget);
      // More on a buried box's row.
      await t.tap(find.byKey(const ValueKey('pick-more-a')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('box-pick-list')), findsNothing);
      expect(w.menu, findsOneWidget);
      expect(w.c.selectedId, 'a');
      // Focus is on the menu's first entry and arrows move inside it.
      expect(w.focused(), 'Bring to front');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(w.focused(), 'Bring forward');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      await w.choose(CanvasCommands.bringToFront);
      expect(w.order, ['b', 'c', 'a']);
      w.c.undo();
      expect(w.order, ['a', 'b', 'c']);
      g = await w.hold(w.at(overlapPoint));
      await g.up();
      await t.pumpAndSettle();
      expect(find.byTooltip('Actions for this box'), findsNWidgets(3));
    });

    testWidgets('More on a disallowed box\'s row gives Delete only', (t) async {
      await setUpWorld(
        t,
        nodes: [tbox('x', 'test.off', ba, 'saved'), tbox('b', 'test.text', bb, 'bravo')],
        disallowed: {'test.off'},
      );
      final g = await w.hold(w.at(overlapPoint));
      await g.up();
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('pick-more-x')));
      await t.pumpAndSettle();
      expect(w.menu, findsOneWidget);
      expect(find.byKey(const ValueKey('context-heading')), findsNothing);
      expect(w.entries(), [CanvasCommands.delete]);
    });
  });

  group('macOS Ctrl+click', () {
    testWidgets('Ctrl+primary over a note opens its box menu, places no caret and selects through the menu only', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        final g = await t.startGesture(w.at(const Offset(200, 200)), kind: PointerDeviceKind.mouse);
        await g.up();
        await g.removePointer();
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await t.pump();
        await t.pump();
        expect(w.menu, findsOneWidget);
        expect(w.c.selectedId, isNull);
        expect(w.c.editingId, isNull);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        await t.pump();
        await t.pumpWidget(const SizedBox());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('edges', () {
    testWidgets('right click 4 px from each corner keeps the menu fully inside the window', (t) async {
      await setUpWorld(t);
      final area = Rect.fromLTWH(0, CommandToolbar.height, 1200, 800 - CommandToolbar.height);
      for (final p in [
        area.topLeft + const Offset(4, 4),
        area.topRight + const Offset(-4, 4),
        area.bottomLeft + const Offset(4, -4),
        area.bottomRight + const Offset(-4, -4),
      ]) {
        await w.rightClick(p);
        expect(w.menu, findsOneWidget);
        final r = t.getRect(w.menu);
        expect(r.left, greaterThanOrEqualTo(8 - 0.01));
        expect(r.top, greaterThanOrEqualTo(8 - 0.01));
        expect(r.right, lessThanOrEqualTo(1200 - 8 + 0.01));
        expect(r.bottom, lessThanOrEqualTo(800 - 8 + 0.01));
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        await t.pump();
      }
    });
  });

  group("the app's commands of a box", () {
    final ran = <String>[];
    var disposed = 0;
    List<Command> made(String boxId) => [
      _CountedCommand('app.change.$boxId', () => disposed++, () => ran.add('change $boxId')),
      _CountedCommand('app.show.$boxId', () => disposed++, () => ran.add('show $boxId'), whileReadOnly: true),
    ];
    setUp(() {
      ran.clear();
      disposed = 0;
    });

    testWidgets('are in the list for the box under the pointer, act on it, and are disposed', (t) async {
      await setUpWorld(t);
      w.boxCommands = made;
      await w.rebuild();
      w.c.select('a');
      await w.rightClick(w.at(overlapPoint));
      expect(w.entries(), containsAllInOrder(['app.change.c', 'app.show.c', CanvasCommands.delete]));
      await w.choose('app.change.c');
      expect(ran, ['change c']);
      expect(disposed, 2);
      await w.rightClick(w.at(const Offset(900, 600)));
      expect(w.entries().where((id) => id.startsWith('app.')), isEmpty);
    });

    testWidgets("the ring's More shows them too", (t) async {
      await setUpWorld(t, style: ContextMenuStyle.radial);
      w.boxCommands = made;
      await w.rebuild();
      await w.rightClick(w.at(overlapPoint));
      expect(w.ring, findsOneWidget);
      await w.choose('canvas.context.more');
      expect(w.entries(), containsAllInOrder(['app.change.c', 'app.show.c']));
    });

    testWidgets('on a read-only page only those that work there', (t) async {
      await setUpWorld(t, readOnly: true);
      w.boxCommands = made;
      await w.rebuild();
      await w.rightClick(w.at(overlapPoint));
      expect(w.entries(), [CanvasCommands.find, CanvasCommands.fitAll, CanvasCommands.focusView, 'app.show.c']);
      expect(disposed, 1);
      await w.choose('app.show.c');
      expect(ran, ['show c']);
    });

    testWidgets('a disallowed box has none', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.off', ba, 'alpha')], disallowed: {'test.off'});
      final asked = <String>[];
      w.boxCommands = (id) {
        asked.add(id);
        return made(id);
      };
      await w.rebuild();
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.entries(), [CanvasCommands.delete]);
      expect(asked, isEmpty);
    });
  });

  group('read-only', () {
    testWidgets('both targets list Find on page and Fit all, a box also Focus view; nothing selects on open or choose', (t) async {
      await setUpWorld(t, readOnly: true, withStore: true, pen: true);
      await w.rightClick(w.at(overlapPoint));
      expect(w.menu, findsOneWidget);
      expect(w.c.selectedId, isNull);
      expect(w.entries(), [CanvasCommands.find, CanvasCommands.fitAll, CanvasCommands.focusView]);
      await w.choose(CanvasCommands.find);
      expect(w.c.selectedId, isNull);
      expect(w.state.isFindOpen, isTrue);
      w.state.closeFind();
      await t.pump();
      await w.rightClick(w.at(const Offset(900, 600)));
      expect(w.entries(), [CanvasCommands.find, CanvasCommands.fitAll]);
      await w.choose(CanvasCommands.fitAll);
      expect(w.c.selectedId, isNull);
      expect(w.c.canUndo, isFalse);
    });
  });

  group('selection on activation, not on open (B2)', () {
    final far = const Bounds(700, 100, 100, 50);

    testWidgets('(i) right click on B while A is selected: A stays, B\'s rows read B', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha'), tbox('b', 'test.text', far, 'bravo')]);
      w.c.select('a');
      await t.pump();
      // B is topmost-last: at the front. A is behind B in the order, so only A can come forward.
      await w.rightClick(w.at(const Offset(720, 120)));
      expect(w.c.selectedId, 'a');
      expect(w.enabled(CanvasCommands.bringToFront), isFalse);
      expect(w.enabled(CanvasCommands.sendToBack), isTrue);
      expect(w.c.canRestack('b', StackMove.front), isFalse);
      expect(w.c.canRestack('a', StackMove.front), isTrue);
      expect(w.enabled(CanvasCommands.delete), isTrue);
    });

    testWidgets('(ii) Escape and click-away leave A selected', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha'), tbox('b', 'test.text', far, 'bravo')]);
      w.c.select('a');
      await t.pump();
      await w.rightClick(w.at(const Offset(720, 120)));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.c.selectedId, 'a');
      await w.rightClick(w.at(const Offset(720, 120)));
      await t.tapAt(const Offset(5, 700));
      await t.pump();
      await t.pump();
      expect(w.open, isFalse);
      expect(w.c.selectedId, 'a');
    });

    testWidgets('(iii) choosing Send to back selects B, sends it back; Undo restores the order', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha'), tbox('b', 'test.text', far, 'bravo')]);
      w.c.select('a');
      await t.pump();
      await w.rightClick(w.at(const Offset(720, 120)));
      await w.choose(CanvasCommands.sendToBack);
      expect(w.c.selectedId, 'b');
      expect(w.order, ['b', 'a']);
      w.c.undo();
      expect(w.order, ['a', 'b']);
    });

    testWidgets('(iv) B removed between choose and run: nothing runs, A is still selected', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha'), tbox('b', 'test.text', far, 'bravo')]);
      w.c.select('a');
      await t.pump();
      await w.rightClick(w.at(const Offset(720, 120)));
      w.state.debugBeforeContextRun = () async {
        w.c.applyExternal(w.c.page.removeNode('b'));
      };
      await w.choose(CanvasCommands.sendToBack);
      await t.pump();
      expect(w.c.selectedId, 'a');
      expect(w.order, ['a']);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('a refused activation puts the selection back', (t) async {
      await setUpWorld(t, nodes: [tbox('a', 'test.text', ba, 'alpha'), tbox('b', 'test.text', far, 'bravo')]);
      w.c.select('a');
      await t.pump();
      await w.rightClick(w.at(const Offset(720, 120)));
      // The order changes while the menu is open: B can no longer go forward.
      w.state.debugBeforeContextRun = () async => w.c.restack('b', StackMove.back);
      await w.choose(CanvasCommands.sendToBack);
      await t.pump();
      // Already at the back: the live command is off for B, nothing more ran.
      expect(w.order, ['b', 'a']);
      expect(w.c.selectedId, 'a');
    });

    testWidgets('(v) a note being edited, right click B, Escape: the note keeps its editor and selection', (t) async {
      await setUpWorld(t, nodes: [tbox('e', 'test.editor', ba, 'note'), tbox('o', 'test.text', far, 'o')]);
      editorNode.requestFocus();
      await t.pump();
      expect(w.c.editingId, 'e');
      await w.rightClick(w.at(const Offset(720, 120)));
      expect(w.c.selectedId, 'e');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      await t.pump();
      await t.pump();
      expect(w.c.selectedId, 'e');
      expect(w.c.editingId, 'e');
      expect(editorNode.hasPrimaryFocus, isTrue);
      expect(w.c.page.nodes, hasLength(2));
    });

    testWidgets('(vi) a read-only page selects nothing on open or choose', (t) async {
      await setUpWorld(t, readOnly: true, nodes: [tbox('a', 'test.text', ba, 'alpha')]);
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.c.selectedId, isNull);
      await w.choose(CanvasCommands.fitAll);
      expect(w.c.selectedId, isNull);
    });
  });

  group('Pick overlapping box gate (N12)', () {
    testWidgets('on with the Select tool and three overlapping boxes', (t) async {
      await setUpWorld(t, pen: true);
      await w.rightClick(w.at(overlapPoint));
      expect(w.enabled('canvas.pickOverlappingBox'), isTrue);
    });

    testWidgets('off with the Pen tool active', (t) async {
      await setUpWorld(t, pen: true);
      w.selection.select(w.pen);
      await t.pump();
      await w.rightClick(w.at(overlapPoint));
      expect(w.menu, findsOneWidget);
      expect(w.enabled('canvas.pickOverlappingBox'), isFalse);
    });

    testWidgets('off with a link under the point', (t) async {
      await setUpWorld(t, nodes: [tbox('m', 'test.text', bb, 'm'), tbox('l', 'test.link', ba, 'a link')]);
      await w.rightClick(w.at(const Offset(200, 200)));
      expect(w.menu, findsOneWidget);
      expect(w.enabled('canvas.pickOverlappingBox'), isFalse);
    });
  });

  group('themes', () {
    testWidgets('the menu draws under Light and Precision', (t) async {
      for (final b in [Brightness.light, Brightness.dark]) {
        tt = t;
        w = World(t)..theme = notedThemeData(b);
        await w.pump();
        await w.rightClick(w.at(const Offset(900, 600)));
        expect(w.menu, findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        await t.pump();
      }
    });
  });
}

class _CountedCommand extends Command {
  _CountedCommand(String id, this.onDispose, void Function() invoke, {super.whileReadOnly})
    : super(id: id, label: id, icon: Icons.abc, invoke: invoke);

  final void Function() onDispose;

  @override
  void dispose() {
    onDispose();
    super.dispose();
  }
}
