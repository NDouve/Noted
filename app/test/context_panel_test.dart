// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The contextual right panel (UI shell, task 6): its states, and where it is at
// each window width.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/context_panel.dart';
import 'package:noted/src/menu_bar.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

final _panel = find.byKey(const ValueKey('context-panel'));

Future<void> _frames(WidgetTester t, [int n = 3]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _menu(WidgetTester t, String top, String id) async {
  await t.tap(find.byKey(ValueKey('menu-top-$top')));
  // Not pumpAndSettle: a note being edited blinks its caret for ever.
  await _frames(t, 4);
  await t.tap(find.byKey(ValueKey('menu-$id')));

  await _frames(t, 4);
}

void main() {
  group('states', () {
    testWidgets('no selection: Page header, title, background dropdown, Page settings, Fit all', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      expect(_panel, findsOneWidget);
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Page');
      // Top to bottom.
      final ys = [
        for (final k in [
          'panel-page-title',
          'panel-background-dropdown',
          'panel-app.page.settings',
          'panel-canvas.fitAll',
        ])
          t.getTopLeft(find.byKey(ValueKey(k))).dy,
      ];
      expect([...ys]..sort(), ys, reason: 'in order');
      expect(find.byKey(const ValueKey('panel-binder-name')), findsNothing, reason: 'standalone');
      // The rows the spec moved out of the panel.
      for (final id in [
        'canvas.zoomOut',
        'canvas.zoomReset',
        'canvas.zoomIn',
        'canvas.find',
        'canvas.showIssues',
        'app.binder.settings',
        'canvas.pageBackground.dots',
      ]) {
        expect(find.byKey(ValueKey('panel-$id')), findsNothing, reason: id);
      }
      expect(find.byKey(const ValueKey('panel-zoom-readout')), findsNothing);
      expect(find.byKey(const ValueKey('panel-read-only-card')), findsNothing);
      await w.close(t);
    });

    testWidgets('a page in a binder names the binder', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addBinderWithPage(t, 'Work', open: true);
      await w.settle(t);
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-binder-name'))).data, 'Work');
      await w.close(t);
    });

    testWidgets('the header is 48 high with a 36 px Close at the trailing edge', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1100, 800));
      await _menu(t, 'View', 'app.view.panel');
      final header = find
          .ancestor(
            of: find.byKey(const ValueKey('panel-header-title')),
            matching: find.byType(SizedBox),
          )
          .first;
      expect(t.getSize(header).height, 48);
      final close = find.byKey(const ValueKey('context-panel-close'));
      expect(t.getSize(close), const Size(36, 36));
      expect(t.getRect(close).right, t.getRect(_panel).right - 8);
      await w.close(t);
    });

    testWidgets('a focused panel control paints a 2px accent outline, and a press takes no focus', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final accent = Theme.of(t.element(find.byType(Scaffold).first)).colorScheme.primary;
      final fit = find.byKey(const ValueKey('panel-canvas.fitAll'));
      bool outlined() => t
          .widgetList<Material>(find.descendant(of: fit, matching: find.byType(Material)))
          .any((m) {
            final s = m.shape;
            return s is OutlinedBorder && s.side.color == accent && s.side.width == 2;
          });
      expect(outlined(), isFalse);
      // A key press puts the focus highlight in keyboard mode.
      await t.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
      Focus.of(t.element(find.descendant(of: fit, matching: find.byType(Text)))).requestFocus();
      await t.pump();
      expect(outlined(), isTrue);
      // A pointer press on another control moves no focus (the canvas keeps it).
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pump();
      final before = FocusManager.instance.primaryFocus;
      await t.tap(find.byKey(const ValueKey('panel-canvas.fitAll')));
      await _frames(t);
      expect(FocusManager.instance.primaryFocus, same(before));
      await w.close(t);
    });

    testWidgets("the panel's ground is surface-panel", (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final panel = t.widget<DecoratedBox>(find.byKey(const ValueKey('context-panel')));
      expect((panel.decoration as BoxDecoration).color, DesignColors.light.surfacePanel);
      await w.close(t);
    });

    testWidgets('a button with no fill shows its hover, focus and press on the panel', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addNote(t, 'n', 'hello');
      w.nb.current!.select('n');
      await w.settle(t);
      final scheme = Theme.of(t.element(find.byType(Scaffold).first)).colorScheme;
      final close = t.widget<IconButton>(find.byKey(const ValueKey('context-panel-close')));
      final delete = t.widget<TextButton>(find.byKey(const ValueKey('panel-canvas.delete')));
      for (final style in [close.style!, delete.style!]) {
        for (final state in [WidgetState.hovered, WidgetState.focused, WidgetState.pressed]) {
          expect(style.overlayColor!.resolve({state}), scheme.surface, reason: '$state');
        }
        expect(style.overlayColor!.resolve({}), isNull);
      }
      await w.close(t);
    });

    testWidgets('actions are outlined with outline-control', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final colors = NotedColors.of(t.element(find.byType(Scaffold).first));
      final fit = find.byKey(const ValueKey('panel-canvas.fitAll'));
      final outlined = t
          .widgetList<Material>(find.descendant(of: fit, matching: find.byType(Material)))
          .any((m) {
            final s = m.shape;
            return s is OutlinedBorder && s.side.color == colors.outlineControl && s.side.width == 1;
          });
      expect(outlined, isTrue);
      await w.close(t);
    });

    testWidgets(
      'the background dropdown shows the checked choice; picking Graph runs the command once',
      (t) async {
        final w = await ShellWorld.open(t, size: const Size(1400, 800));
        final c = w.nb.current!;
        final current = find.byKey(const ValueKey('panel-background-current'));
        expect(t.widget<Text>(current).data, pageBackgroundLabel(c.page.meta.background));
        c.setBackground(PageBackground.dots);
        await t.pump();
        expect(t.widget<Text>(current).data, pageBackgroundLabel(PageBackground.dots));
        // The four choices are not rows of the panel until it opens.
        expect(find.byKey(const ValueKey('menu-canvas.pageBackground.graph')), findsNothing);
        await t.tap(find.byKey(const ValueKey('panel-background-dropdown')));
        await _frames(t, 4);
        final labels = [
          for (final b in PageBackground.values)
            t
                .widget<NotedMenuItem<String>>(
                  find.byKey(ValueKey('menu-canvas.pageBackground.${b.name}')),
                )
                .label,
        ];
        expect(labels, [for (final b in PageBackground.values) pageBackgroundLabel(b)]);
        expect(PageBackground.values.map((b) => b.name).toList(), ['plain', 'dots', 'graph', 'ruled']);
        await t.tap(find.byKey(const ValueKey('menu-canvas.pageBackground.graph')));
        await _frames(t, 4);
        expect(c.page.meta.background, PageBackground.graph);
        expect(t.widget<Text>(current).data, pageBackgroundLabel(PageBackground.graph));
        await t.pump(const Duration(milliseconds: 500));
        expect(
          find.byKey(const ValueKey('menu-canvas.pageBackground.graph')),
          findsNothing,
          reason: 'closed',
        );
        // One command run: one undo step back to Dots.
        c.undo();
        await t.pump();
        expect(c.page.meta.background, PageBackground.dots);
        await w.close(t);
      },
    );

    testWidgets('one Note: header, the 2x2 Arrange grid in row-major order, a separator, Delete box', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addNote(t, 'a', 'one');
      await w.addNote(t, 'b', 'two', at: const Bounds(100, 300, 300, 40));
      final c = w.nb.current!;
      c.select('a');
      await t.pump();
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Note box');
      Offset at(String id) => t.getTopLeft(find.byKey(ValueKey('panel-$id')));
      final front = at('canvas.bringToFront');
      final forward = at('canvas.bringForward');
      final back = at('canvas.sendToBack');
      final backward = at('canvas.sendBackward');
      expect(forward.dy, front.dy);
      expect(forward.dx, greaterThan(front.dx));
      expect(back.dy, greaterThan(front.dy));
      expect(backward.dy, back.dy);
      expect(backward.dx, forward.dx);
      expect(back.dx, front.dx);
      final sep = t.getTopLeft(find.byKey(const ValueKey('panel-separator'))).dy;
      expect(sep, greaterThan(back.dy));
      expect(at('canvas.delete').dy, greaterThan(sep));
      expect(
        t.widget<TextButton>(find.byKey(const ValueKey('panel-canvas.delete'))).onPressed,
        isNotNull,
      );
      // The page's rows are gone.
      expect(find.byKey(const ValueKey('panel-background-dropdown')), findsNothing);
      expect(find.byKey(const ValueKey('panel-canvas.fitAll')), findsNothing);
      c.select(null);
      await t.pump();
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Page');
      await w.close(t);
    });

    testWidgets('the grid enables each cell from canRestack', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addNote(t, 'a', 'one');
      await w.addNote(t, 'b', 'two', at: const Bounds(150, 110, 300, 40));
      final c = w.nb.current!;
      bool on(String id) => t.widget<OutlinedButton>(find.byKey(ValueKey('panel-$id'))).onPressed != null;
      // 'b' is on top.
      c.select('b');
      await t.pump();
      expect(c.canRestack('b', StackMove.front), isFalse);
      expect(on('canvas.bringToFront'), isFalse);
      expect(on('canvas.bringForward'), isFalse);
      expect(on('canvas.sendToBack'), isTrue);
      expect(on('canvas.sendBackward'), isTrue);
      c.select('a');
      await t.pump();
      expect(on('canvas.bringToFront'), isTrue);
      expect(on('canvas.bringForward'), isTrue);
      expect(on('canvas.sendToBack'), isFalse);
      expect(on('canvas.sendBackward'), isFalse);
      await t.tap(find.byKey(const ValueKey('panel-canvas.bringToFront')));
      await _frames(t);
      expect(c.canRestack('a', StackMove.front), isFalse);
      await w.close(t);
    });

    testWidgets('Arrange cells leave 8 px side padding so Send backward fits at the panel width', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addNote(t, 'a', 'one');
      w.nb.current!.select('a');
      await t.pump();
      for (final id in [
        'canvas.bringToFront',
        'canvas.bringForward',
        'canvas.sendToBack',
        'canvas.sendBackward',
      ]) {
        // The test font (Ahem) has no real glyph widths, so the room the label
        // has is checked: a 124 px cell with 8 px side padding.
        final button = find.byKey(ValueKey('panel-$id'));
        expect(t.getSize(button).width, 124, reason: id);
        final padding = t.widget<OutlinedButton>(button).style!.padding!.resolve({});
        expect(padding, const EdgeInsets.symmetric(horizontal: 8), reason: id);
      }
      await w.close(t);
    });

    testWidgets('the closed dropdown is accent-soft with accent text, and actions are natural width', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final scheme = Theme.of(t.element(find.byType(Scaffold).first)).colorScheme;
      final button = find.descendant(
        of: find.byKey(const ValueKey('panel-background-dropdown')),
        matching: find.byType(OutlinedButton),
      );
      final style = t.widget<OutlinedButton>(button).style!;
      expect(style.backgroundColor!.resolve({}), scheme.primaryContainer);
      expect(style.foregroundColor!.resolve({}), scheme.primary);
      final panelWidth = t.getSize(_panel).width;
      expect(t.getSize(button).width, lessThan(panelWidth / 2));
      expect(t.getSize(find.byKey(const ValueKey('panel-canvas.fitAll'))).width, lessThan(panelWidth / 2));
      await w.close(t);
    });

    testWidgets('the panel State outliving a controller and registry swap: picking Graph runs nothing', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final runs = <String>[];
      CanvasController make(String id) => CanvasController(
        NotedPage.create(PageMeta.create(id: id, title: id, order: 0)),
        w.nb.current!.modules,
      );
      CommandRegistry registry(String tag) => CommandRegistry()
        ..registerAll([
          for (final b in PageBackground.values)
            Command(
              id: CanvasCommands.pageBackgroundOf(b),
              label: b.name,
              icon: Icons.grid_on,
              invoke: () => runs.add('$tag ${b.name}'),
            ),
        ]);
      final a = make('a');
      final b = make('b');
      final ra = registry('a');
      final rb = registry('b');
      addTearDown(() {
        a.dispose();
        b.dispose();
        ra.dispose();
        rb.dispose();
      });
      late StateSetter swap;
      var second = false;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                swap = setState;
                // One key: the panel's State lives across the swap.
                return ContextPanel(
                  key: const ValueKey('swap-panel'),
                  notebook: w.nb,
                  controller: second ? b : a,
                  registry: second ? rb : ra,
                );
              },
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('panel-background-dropdown')));
      await _frames(t, 4);
      swap(() => second = true);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('menu-canvas.pageBackground.graph')));
      await _frames(t, 4);
      expect(runs, isEmpty, reason: 'neither registry ran the command');
      // Control: without a swap the pick does run, once.
      await t.tap(find.byKey(const ValueKey('panel-background-dropdown')));
      await _frames(t, 4);
      await t.tap(find.byKey(const ValueKey('menu-canvas.pageBackground.graph')));
      await _frames(t, 4);
      expect(runs, ['b graph']);
      await t.pumpWidget(const SizedBox());
      await w.close(t);
    });

    testWidgets('an AI box says AI box, not AI box box', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final c = w.nb.current!;
      c.insertBox(
        BoxRecord.create(
          id: 'a',
          typeId: aiBoxTypeId,
          dataVersion: 1,
          bounds: const Bounds(100, 100, 200, 100),
          data: RawJson.parse('{}'),
          snapshotText: '',
          rev: 'r',
        ),
      );
      c.select('a');
      await t.pump();
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'AI box');
      await w.close(t);
    });
    testWidgets('an encrypted box says Encrypted box, not Encrypted box box', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final c = w.nb.current!;
      c.insertBox(
        BoxRecord.create(
          id: 'e',
          typeId: 'noted.encrypted',
          dataVersion: 1,
          bounds: const Bounds(100, 100, 200, 100),
          data: RawJson.parse('{}'),
          snapshotText: '',
          rev: 'r',
        ),
      );
      c.select('e');
      await t.pump();
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Encrypted box');
      await w.close(t);
    });

    testWidgets('a Drawing says Drawing box and has the same Arrange grid', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final c = w.nb.current!;
      c.insertBox(
        BoxRecord.create(
          id: 'd',
          typeId: 'noted.drawing',
          dataVersion: 1,
          bounds: const Bounds(100, 100, 200, 100),
          data: RawJson.parse('{}'),
          snapshotText: '',
          rev: 'r',
        ),
      );
      c.select('d');
      await t.pump();
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Drawing box');
      expect(find.byKey(const ValueKey('panel-canvas.sendToBack')), findsOneWidget);
      await w.close(t);
    });

    testWidgets('several boxes: count, types in selection order, Clear selection', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final c = w.nb.current!;
      await w.addNote(t, 'a', 'hello');
      await w.addNote(t, 'n', 'again', at: const Bounds(100, 300, 300, 40));
      c.insertBox(
        BoxRecord.create(
          id: 'd',
          typeId: 'noted.drawing',
          dataVersion: 1,
          bounds: const Bounds(500, 100, 200, 100),
          data: RawJson.parse('{}'),
          snapshotText: '',
          rev: 'r',
        ),
      );
      c.select('a');
      c.toggleMulti('d');
      c.toggleMulti('n');
      await t.pump();
      String title() => t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data!;
      expect(c.multiSelection, ['a', 'd', 'n']);
      expect(title(), '3 boxes selected');
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-several-types'))).data, 'Note · Drawing');
      // Nothing that changes a box is offered; the page's own rows are gone.
      expect(find.byKey(const ValueKey('panel-canvas.sendToBack')), findsNothing);
      expect(find.byKey(const ValueKey('panel-canvas.delete')), findsNothing);
      expect(find.byKey(const ValueKey('panel-background-dropdown')), findsNothing);
      // Drawing first: its label leads.
      c.clearMulti();
      c.select('d');
      c.toggleMulti('a');
      await t.pump();
      expect(title(), '2 boxes selected');
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-several-types'))).data, 'Drawing · Note');
      final before = c.page;
      await t.tap(find.byKey(const ValueKey('panel-app.clearSelection')));
      await t.pump();
      expect(c.multiSelection, isEmpty);
      expect(c.selectedId, isNull);
      expect(title(), 'Page');
      expect(identical(c.page, before), isTrue);
      await w.close(t);
    });

    testWidgets('a disallowed box: header Box, Delete box only, no type data', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final b = await w.addBinderWithPage(t, 'Work', open: true);
      final c = w.nb.current!;
      // A drawing box whose type the binder then disallows (its data is never
      // decoded once it is off).
      c.insertBox(
        BoxRecord.create(
          id: 'd',
          typeId: 'noted.drawing',
          dataVersion: 1,
          bounds: const Bounds(100, 100, 200, 100),
          data: RawJson.parse('{}'),
          snapshotText: '',
          rev: 'r',
        ),
      );
      await t.runAsync(() async {
        await w.nb.setBinderBoxType(b.path, 'noted.drawing', false);
        for (
          var i = 0;
          i < 100 && w.nb.boxTypeAvailabilityFor(w.nb.currentId!, 'noted.drawing').allowed;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await w.settle(t);
      c.select('d');
      await t.pump();
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Box');
      expect(
        t.widget<TextButton>(find.byKey(const ValueKey('panel-canvas.delete'))).onPressed,
        isNotNull,
      );
      for (final id in [
        'canvas.bringToFront',
        'canvas.bringForward',
        'canvas.sendBackward',
        'canvas.sendToBack',
      ]) {
        expect(find.byKey(ValueKey('panel-$id')), findsNothing, reason: id);
      }
      expect(find.byKey(const ValueKey('panel-not-allowed')), findsNothing);
      expect(find.text('Drawing'), findsNothing, reason: 'no type data');
      await w.close(t);
    });

    testWidgets('while a note is being edited, Arrange and Delete are disabled and the caret is kept', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addNote(t, 'a', 'hello brave new world');
      await w.addNote(t, 'b', 'other', at: const Bounds(100, 300, 300, 40));
      await w.editNote(t, 'a');
      final c = w.nb.current!;
      expect(c.editingId, 'a');
      await _frames(t);
      final before = noteSelection(t);
      expect(before, isNotNull);
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Note box');
      for (final id in [
        'canvas.bringToFront',
        'canvas.bringForward',
        'canvas.sendToBack',
        'canvas.sendBackward',
      ]) {
        expect(
          t.widget<OutlinedButton>(find.byKey(ValueKey('panel-$id'))).onPressed,
          isNull,
          reason: id,
        );
      }
      expect(
        t.widget<TextButton>(find.byKey(const ValueKey('panel-canvas.delete'))).onPressed,
        isNull,
      );
      await t.tap(find.byKey(const ValueKey('panel-canvas.bringToFront')), warnIfMissed: false);
      await _frames(t, 5);
      expect(c.editingId, 'a');
      expect(noteSelection(t), before, reason: 'the caret stayed');
      await w.close(t);
    });

    testWidgets('a read-only page: the card, Find on page and Fit all, and no mutating widget', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addNote(t, 'a', 'one');
      final c = w.nb.current!;
      c.select('a');
      await t.pump();
      c.readOnly = true;
      await t.pump();
      // Page, whatever was selected.
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-header-title'))).data, 'Page');
      expect(find.byKey(const ValueKey('panel-page-title')), findsOneWidget);
      final card = find.byKey(const ValueKey('panel-read-only-card'));
      expect(card, findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Read-only')), findsOneWidget);
      final fill = t.widget<DecoratedBox>(card).decoration as BoxDecoration;
      expect(fill.color, NotedColors.of(t.element(card)).conflictSoft);
      expect(fill.borderRadius, NotedMetrics.of(t.element(card)).borderMd);
      final findAt = t.getTopLeft(find.byKey(const ValueKey('panel-canvas.find')));
      final fitAt = t.getTopLeft(find.byKey(const ValueKey('panel-canvas.fitAll')));
      expect(findAt.dy, lessThan(fitAt.dy));
      expect(t.getTopLeft(card).dy, lessThan(findAt.dy));
      expect(
        t.widget<OutlinedButton>(find.byKey(const ValueKey('panel-canvas.find'))).onPressed,
        isNotNull,
      );
      expect(
        t.widget<OutlinedButton>(find.byKey(const ValueKey('panel-canvas.fitAll'))).onPressed,
        isNotNull,
      );
      // No mutating row at all, not merely disabled.
      for (final id in [
        'canvas.bringToFront',
        'canvas.bringForward',
        'canvas.sendToBack',
        'canvas.sendBackward',
        'canvas.delete',
        'app.page.settings',
        'canvas.pageBackground.dots',
      ]) {
        expect(find.byKey(ValueKey('panel-$id')), findsNothing, reason: id);
      }
      expect(find.byKey(const ValueKey('panel-background-dropdown')), findsNothing);
      await w.close(t);
    });

    testWidgets('the read-only card carries the same reason as the banner', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final id = w.nb.currentId!;
      final file = '${w.nb.folderOfPage(id)}/$id.canvas';
      await t.runAsync(() async {
        // The open page's file turns unreadable: the notebook blocks the page.
        File(file).writeAsStringSync('not a page');
        await w.nb.checkFile(file);
      });
      await w.settle(t);
      final reason = w.nb.readOnlyReason;
      expect(reason, isNotNull);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('panel-read-only-reason'))).data,
        reason,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('read-only-banner')),
          matching: find.text(reason!),
        ),
        findsOneWidget,
      );
      await w.close(t);
    });

    testWidgets('a page change shows the new page', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-page-title'))).data, 'Alpha');
      await w.openPage(t, w.second);
      await w.settle(t);
      expect(t.widget<Text>(find.byKey(const ValueKey('panel-page-title'))).data, 'Beta');
      await w.close(t);
    });

    testWidgets('the cover has no panel', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final b = await w.addBinderWithPage(t, 'Work');
      w.nb.showCover(b.path);
      await w.settle(t);
      expect(_panel, findsNothing);
      await w.close(t);
    });
  });

  group('width', () {
    testWidgets('at 1400 px the panel is inline, right of the canvas, below the toolbar', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final panel = t.getRect(_panel);
      expect(panel.width, 288);
      expect(panel.right, 1400);
      expect(
        t.getRect(find.byType(CommandToolbar)).right,
        1400,
        reason: 'the toolbar keeps its full width',
      );
      expect(panel.top, greaterThanOrEqualTo(t.getRect(find.byType(CommandToolbar)).bottom));
      await w.close(t);
    });

    testWidgets('the docked panel has a Close x that closes it and returns the focus', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await w.addNote(t, 'a', 'hello');
      await w.editNote(t, 'a');
      final focused = FocusManager.instance.primaryFocus;
      expect(focused, isNotNull);
      await t.tap(find.byKey(const ValueKey('context-panel-close')));
      await _frames(t, 4);
      expect(_panel, findsNothing);
      expect(FocusManager.instance.primaryFocus, same(focused), reason: 'focus returned to the editor');
      await _menu(t, 'View', 'app.view.panel');
      expect(_panel, findsOneWidget, reason: 'it opens again');
      await w.close(t);
    });

    testWidgets('the docked Close x works from the keyboard and the canvas gets the focus', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      bool onClose() =>
          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<IconButton>()?.key ==
          const ValueKey('context-panel-close');

      for (var i = 0; i < 80 && !onClose(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(onClose(), isTrue, reason: 'Tab reaches the x');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(t, 4);
      expect(_panel, findsNothing);
      final f = FocusManager.instance.primaryFocus;
      expect(f?.context?.findAncestorWidgetOfExactType<PageCanvas>(), isNotNull, reason: 'the canvas has it');
      await w.close(t);
    });

    testWidgets('a page change while the background dropdown is open: picking Graph changes neither page', (
      t,
    ) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      final first = w.nb.current!;
      final before = first.page.meta.background;
      await t.tap(find.byKey(const ValueKey('panel-background-dropdown')));
      await _frames(t, 4);
      await w.openPage(t, w.second);
      await w.settle(t);
      final second = w.nb.current!;
      expect(identical(first, second), isFalse);
      final secondBefore = second.page.meta.background;
      final graph = find.byKey(const ValueKey('menu-canvas.pageBackground.graph'));
      expect(graph, findsOneWidget);
      await t.tap(graph);
      await _frames(t, 4);
      expect(second.page.meta.background, secondBefore);
      expect(first.page.meta.background, before);
      await w.close(t);
    });

    testWidgets('View > Details hides and shows the inline panel', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1400, 800));
      await _menu(t, 'View', 'app.view.panel');
      expect(_panel, findsNothing);
      await _menu(t, 'View', 'app.view.panel');
      expect(_panel, findsOneWidget);
      await w.close(t);
    });

    testWidgets('the overlay is 288 px wide over a 16% scrim, and 1120 px docks it', (t) async {
      var w = await ShellWorld.open(t, size: const Size(1100, 800));
      await _menu(t, 'View', 'app.view.panel');
      expect(t.getSize(_panel).width, 288);
      final scrim = t.widget<ColoredBox>(
        find.descendant(
          of: find.byKey(const ValueKey('context-panel-scrim')),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(scrim.color, const Color(0x29000000));
      await w.close(t);
      w = await ShellWorld.open(t, size: const Size(1120, 800));
      expect(_panel, findsOneWidget, reason: 'docked from the breakpoint');
      await w.close(t);
    });

    for (final width in [1100.0, 900.0]) {
      testWidgets(
        'at ${width.toInt()} px it is hidden; the overlay opens from View, Escape and the scrim close it, and focus returns',
        (t) async {
          final w = await ShellWorld.open(t, size: Size(width, 800));
          expect(_panel, findsNothing);
          await w.addNote(t, 'a', 'hello');
          await w.editNote(t, 'a');
          final focused = FocusManager.instance.primaryFocus;
          await _menu(t, 'View', 'app.view.panel');
          expect(_panel, findsOneWidget);
          expect(find.byKey(const ValueKey('context-panel-scrim')), findsOneWidget);
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
          await _frames(t, 4);
          expect(_panel, findsNothing);
          expect(
            FocusManager.instance.primaryFocus,
            same(focused),
            reason: 'focus returned to the editor',
          );
          await _menu(t, 'View', 'app.view.panel');
          expect(_panel, findsOneWidget);
          await t.tapAt(const Offset(500, 400));
          await _frames(t, 4);
          expect(_panel, findsNothing);
          await _menu(t, 'View', 'app.view.panel');
          await t.tap(find.byKey(const ValueKey('context-panel-close')));
          await _frames(t, 4);
          expect(_panel, findsNothing);
          expect(FocusManager.instance.primaryFocus, same(focused), reason: 'Close returns focus');
          await w.close(t);
        },
      );
    }
  });

  // The overlay of 720 to 1119 px (0178): in the content band, above the status
  // strip; Close focused first, Tab inside, Escape in order, the scrim opaque.
  group('overlay', () {
    final strip = find.byKey(const ValueKey('status-strip'));
    final scrim = find.byKey(const ValueKey('context-panel-scrim'));
    final toggle = find.byKey(const ValueKey('details-toggle'));
    final toolbar = find.byType(CommandToolbar);

    Future<void> openOverlay(WidgetTester t, ShellWorld w) async {
      await t.tap(toggle);
      await w.settle(t);
      expect(_panel, findsOneWidget);
    }

    bool inside(FocusNode? n) {
      if (n == null) return false;
      var found = false;
      n.context?.visitAncestorElements((e) {
        if (e.widget.key == const ValueKey('context-panel-overlay')) found = true;
        return !found;
      });
      return found;
    }

    testWidgets('is 288 wide between the toolbar and the status strip, and the strip stays visible', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      await openOverlay(t, w);
      final p = t.getRect(_panel);
      expect(p.width, 288);
      expect(p.right, 900);
      expect(p.top, t.getRect(toolbar).bottom);
      expect(p.bottom, t.getRect(strip).top);
      final s = t.getRect(scrim);
      expect(s.bottom, t.getRect(strip).top, reason: 'the scrim stops at the strip');
      expect(s.left, t.getRect(toolbar).left);
      expect(t.getRect(strip).bottom, 900);
      await w.close(t);
    });

    testWidgets('Close has the focus first and Tab and Shift+Tab stay inside the overlay', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      await openOverlay(t, w);
      expect(FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<IconButton>()?.key, const ValueKey('context-panel-close'));
      for (var i = 0; i < 12; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        expect(inside(FocusManager.instance.primaryFocus), isTrue, reason: 'Tab $i stays in the overlay');
      }
      for (var i = 0; i < 12; i++) {
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.pump();
        expect(inside(FocusManager.instance.primaryFocus), isTrue, reason: 'Shift+Tab $i stays in the overlay');
      }
      await w.close(t);
    });

    testWidgets('Escape closes the open menu first, then Details, and focus returns to where it was', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      // The toggle does not take the focus from a click, so it stays where it was.
      final before = FocusManager.instance.primaryFocus;
      expect(before, isNotNull);
      await openOverlay(t, w);
      await t.tap(find.byKey(const ValueKey('panel-background-dropdown')));
      await _frames(t, 4);
      expect(find.byKey(const ValueKey('menu-canvas.pageBackground.graph')), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(t, 8);
      expect(find.byKey(const ValueKey('menu-canvas.pageBackground.graph')), findsNothing);
      expect(_panel, findsOneWidget, reason: 'the first Escape closed only the menu');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(t, 4);
      expect(_panel, findsNothing);
      expect(FocusManager.instance.primaryFocus, same(before));
      await w.close(t);
    });
    testWidgets('a click on the scrim closes it and reaches nothing under it', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      await w.addNote(t, 'a', 'one', at: const Bounds(40, 40, 200, 40));
      await w.addNote(t, 'b', 'two', at: const Bounds(40, 200, 200, 40));
      w.nb.current!.select('a');
      await t.pump();
      await openOverlay(t, w);
      final at = w.canvasOrigin(t) + const Offset(100, 215);
      await t.tapAt(at);
      await w.settle(t);
      expect(_panel, findsNothing);
      expect(w.nb.current!.selectedId, 'a', reason: 'the tap did not select the box under the scrim');
      expect(w.nb.current!.editingId, isNull);
      expect(w.nb.current!.page.nodes.length, 2);
      await w.close(t);
    });

    testWidgets('a page switch closes it', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      await openOverlay(t, w);
      await w.openPage(t, w.second);
      await w.settle(t);
      expect(_panel, findsNothing);
      await t.tap(toggle);
      await w.settle(t);
      expect(_panel, findsOneWidget, reason: 'it opens again on the new page');
      await w.close(t);
    });

    testWidgets('crossing 1120 closes it, keeps the docked choice, and the way back stays closed', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      await openOverlay(t, w);
      t.view.physicalSize = const Size(1200, 900);
      await w.settle(t);
      expect(find.byKey(const ValueKey('context-panel-inline')), findsOneWidget, reason: 'docked, open by default');
      expect(scrim, findsNothing);
      t.view.physicalSize = const Size(900, 900);
      await w.settle(t);
      expect(_panel, findsNothing, reason: 'the overlay did not come back');
      // The docked choice is remembered: hidden at 1200, still hidden after an overlay.
      t.view.physicalSize = const Size(1200, 900);
      await w.settle(t);
      await t.tap(toggle);
      await w.settle(t);
      expect(_panel, findsNothing);
      t.view.physicalSize = const Size(900, 900);
      await w.settle(t);
      await openOverlay(t, w);
      t.view.physicalSize = const Size(1200, 900);
      await w.settle(t);
      expect(_panel, findsNothing, reason: 'the remembered wide state was hidden');
      await w.close(t);
    });

    testWidgets('a binder cover closes it, and the toggle does not look open over the cover', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      final binder = await w.addBinderWithPage(t, 'Work');
      await openOverlay(t, w);
      Color? face() => t.widget<Material>(find.descendant(of: toggle, matching: find.byType(Material)).first).color;
      final scheme = Theme.of(t.element(toggle)).colorScheme;
      expect(face(), scheme.primaryContainer);
      w.nb.showCover(binder.path);
      await w.settle(t);
      expect(_panel, findsNothing);
      expect(face(), scheme.surface, reason: 'not open over a cover');
      await w.openPage(t, w.first);
      await w.settle(t);
      expect(_panel, findsNothing, reason: 'back on a page it stays closed');
      expect(face(), scheme.surface);
      await w.close(t);
    });

    testWidgets('crossing 1120 gives the focus back to where it was', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      await w.addNote(t, 'a', 'hello');
      await w.editNote(t, 'a');
      final focused = FocusManager.instance.primaryFocus;
      await openOverlay(t, w);
      expect(FocusManager.instance.primaryFocus, isNot(same(focused)));
      t.view.physicalSize = const Size(1200, 900);
      await w.settle(t);
      expect(scrim, findsNothing);
      expect(FocusManager.instance.primaryFocus, same(focused));
      await w.close(t);
    });

    testWidgets('opened from the keyboard on the toggle, Escape puts the focus back on the toggle', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      bool onToggle() =>
          FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextButton>()?.key ==
          const ValueKey('details-toggle');
      // F10 enters the menu bar; Tab walks along it to the toggle.
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await _frames(t, 4);
      for (var i = 0; i < 12 && !onToggle(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(onToggle(), isTrue, reason: 'Tab reaches the toggle from the bar');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(t, 6);
      expect(_panel, findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(t, 8);
      expect(_panel, findsNothing);
      expect(onToggle(), isTrue, reason: 'focus is back on the toggle (0178)');
      // Then the bar takes no focus again once the focus has moved on.
      ExcludeFocus barExclude() => t.widget<ExcludeFocus>(find.descendant(of: find.byType(AppMenuBar), matching: find.byType(ExcludeFocus)).first);
      expect(barExclude().excluding, isFalse, reason: 'kept open for the toggle meanwhile');
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await _frames(t, 4);
      expect(onToggle(), isFalse);
      expect(barExclude().excluding, isTrue);
      await w.close(t);
    });

    // The bar's focus exclusion, and the keyboard entry to the Details toggle.
    ExcludeFocus barExclude(WidgetTester t) =>
        t.widget<ExcludeFocus>(find.descendant(of: find.byType(AppMenuBar), matching: find.byType(ExcludeFocus)).first);

    bool onToggleNow() =>
        FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextButton>()?.key ==
        const ValueKey('details-toggle');

    Future<void> keyboardToToggle(WidgetTester t) async {
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await _frames(t, 4);
      for (var i = 0; i < 12 && !onToggleNow(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(onToggleNow(), isTrue);
    }

    testWidgets('docked: F10, Tab to Details, Enter, Escape leaves the whole bar out of the focus again', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1440, 900));
      await keyboardToToggle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(t, 6);
      expect(_panel, findsNothing, reason: 'the docked panel was toggled');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(t, 8);
      expect(barExclude(t).excluding, isTrue);
      await w.close(t);
    });

    for (final how in ['a page switch', 'crossing 1120', 'a binder cover']) {
      testWidgets('the toggle hold is released when $how closes the overlay', (t) async {
        final w = await ShellWorld.open(t, size: const Size(900, 900));
        final binder = how == 'a binder cover' ? await w.addBinderWithPage(t, 'Work') : null;
        await keyboardToToggle(t);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await _frames(t, 6);
        expect(_panel, findsOneWidget);
        if (how == 'a page switch') {
          await w.openPage(t, w.second);
        } else if (how == 'crossing 1120') {
          t.view.physicalSize = const Size(1200, 900);
        } else {
          w.nb.showCover(binder!.path);
        }
        await w.settle(t);
        await _frames(t, 4);
        expect(find.byKey(const ValueKey('context-panel-overlay')), findsNothing);
        // The focus may have gone back to the toggle; once it moves on, the bar
        // is out of the focus again.
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await _frames(t, 4);
        expect(barExclude(t).excluding, isTrue);
        await w.close(t);
      });
    }

    testWidgets('docked keyboard toggle then Escape: a click on File then Escape gives the focus to the canvas', (t) async {
      final w = await ShellWorld.open(t, size: const Size(1440, 900));
      await keyboardToToggle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(t, 6);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(t, 8);
      await t.tap(find.byKey(const ValueKey('menu-top-File')));
      await _frames(t, 6);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(t, 8);
      expect(
        FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<PageCanvas>(),
        isNotNull,
        reason: 'a pointer-opened menu never moved the focus into the bar',
      );
      expect(barExclude(t).excluding, isTrue);
      await w.close(t);
    });

    testWidgets('the toggle going away (a narrow window) while it is held releases the hold', (t) async {
      final w = await ShellWorld.open(t, size: const Size(900, 900));
      await keyboardToToggle(t);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(t, 6);
      expect(_panel, findsOneWidget);
      t.view.physicalSize = const Size(500, 900);
      await w.settle(t);
      await _frames(t, 4);
      expect(toggle, findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(t, 8);
      t.view.physicalSize = const Size(900, 900);
      await w.settle(t);
      await t.tapAt(const Offset(500, 500));
      await _frames(t, 4);
      expect(barExclude(t).excluding, isTrue);
      await w.close(t);
    });
  });
}