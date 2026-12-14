// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_test_support.dart';

void main() {
  late FakeFlowBox box;
  late FlowModule module;

  Future<void> pump(WidgetTester t, {bool editable = true, FlowData? data}) async {
    t.view.physicalSize = const Size(1000, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    box = FakeFlowBox(data ?? sampleFlow(), readOnly: !editable);
    module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 900,
              height: 400,
              child: FlowBoxView(module: module, box: box, editable: editable),
            ),
          ),
        ),
      ),
    );
  }

  FlowBoxViewState state(WidgetTester t) => t.state<FlowBoxViewState>(find.byType(FlowBoxView));

  /// The global position of content point [content] on the timeline.
  Offset onTimeline(WidgetTester t, Offset content) {
    final s = state(t);
    final r = t.renderObject<RenderBox>(find.byKey(const ValueKey('flow-timeline')));
    return r.localToGlobal(Offset(content.dx - s.scroll.dx, content.dy - s.scroll.dy + flowAxisHeight));
  }

  Future<void> drag(WidgetTester t, Offset from, Offset by, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    final g = await t.startGesture(from, kind: kind);
    for (var i = 1; i <= 10; i++) {
      await g.moveTo(from + by * (i / 10));
      await t.pump();
    }
    await g.up();
    await t.pump();
  }

  FlowItem itemOf(String id) => box.data.itemsById[id]!;

  group('timeline', () {
    testWidgets('a bar drag moves it by whole days, in one commit', (t) async {
      await pump(t);
      final s = state(t);
      final bar = s.layout.bars['a']!;
      await drag(t, onTimeline(t, bar.center), Offset(s.layout.dayWidth * 3.4, 0));
      expect(box.commits, hasLength(1));
      expect(itemOf('a').start, '2026-12-04');
      expect(itemOf('a').end, '2026-12-08');
      expect(itemOf('a').fields['x-keep'], [1, 2], reason: 'unknown keys survive an edit');
    });

    testWidgets('an edge drag resizes', (t) async {
      await pump(t);
      final s = state(t);
      final bar = s.layout.bars['a']!;
      await drag(t, onTimeline(t, bar.centerRight - const Offset(2, 0)), Offset(s.layout.dayWidth * 2, 0));
      expect(itemOf('a').start, '2026-12-01');
      expect(itemOf('a').end, '2026-12-07');
    });

    testWidgets('a drag from the link handle to another item adds a depends link', (t) async {
      await pump(t);
      final s = state(t);
      await t.tapAt(onTimeline(t, s.layout.bars['b']!.center));
      await t.pump();
      expect(s.selected, {'b'});
      final handle = s.layout.handleOf('b')!;
      final target = s.layout.milestones['c']!;
      await drag(t, onTimeline(t, handle), target - handle);
      expect(box.data.links.where((l) => l.from == 'b' && l.to == 'c' && l.linkKind == 'depends'), hasLength(1));
    });

    testWidgets('touch: one finger on empty space scrolls, on a bar it drags', (t) async {
      await pump(t);
      final s = state(t);
      final before = s.scroll;
      // Below the rows: empty space.
      final empty = onTimeline(t, Offset(s.layout.bars['a']!.center.dx, s.layout.contentHeight + 120));
      await drag(t, empty, const Offset(120, 0), kind: PointerDeviceKind.touch);
      expect(state(t).scroll.dx, lessThan(before.dx));
      expect(box.commits, isEmpty);
      final bar = state(t).layout.bars['a']!;
      await drag(t, onTimeline(t, bar.center), Offset(s.layout.dayWidth * 2, 0), kind: PointerDeviceKind.touch);
      expect(box.commits, hasLength(1));
      expect(itemOf('a').start, '2026-12-03');
    });

    testWidgets('a stylus never reaches the box (the pen inks over it)', (t) async {
      await pump(t);
      final s = state(t);
      await drag(t, onTimeline(t, s.layout.bars['a']!.center), Offset(s.layout.dayWidth * 3, 0), kind: PointerDeviceKind.stylus);
      expect(box.commits, isEmpty);
    });
  });

  group('list and keyboard', () {
    Future<void> focusRow(WidgetTester t, String id) async {
      await t.tap(find.byKey(ValueKey('flow-cell-$id-title')));
      await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    }

    Future<void> ctrl(WidgetTester t, LogicalKeyboardKey key) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.control);
      await t.sendKeyEvent(key);
      await t.sendKeyUpEvent(LogicalKeyboardKey.control);
      await t.pump();
    }

    testWidgets('Ctrl+Enter adds a row below and edits its title; Enter saves', (t) async {
      await pump(t);
      await focusRow(t, 'a');
      await ctrl(t, LogicalKeyboardKey.enter);
      expect(box.data.items, hasLength(4));
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Write tests');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      final added = box.data.items.firstWhere((i) => i.title == 'Write tests');
      final rows = flowTreeRows(box.data).map((r) => r.item.id).toList();
      expect(rows.indexOf(added.id), rows.indexOf('a') + 1, reason: 'below the focused row');
      expect(added.group, 'g');
    });

    testWidgets('arrows, Enter to edit a cell, Tab to the next, Delete with one undo step', (t) async {
      await pump(t);
      await focusRow(t, 'a');
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(state(t).selected, {'b'});
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Build it');
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      expect(itemOf('b').title, 'Build it');
      // Tab went to the status column, which opens no editor.
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
      final commits = box.commits.length;
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pump();
      expect(box.commits.length, commits + 1);
      expect(box.data.itemsById.containsKey('b'), isFalse);
      expect(itemOf('c').fields.containsKey('parent'), isFalse, reason: 'children move to the grandparent');
    });

    testWidgets('quick status: the badge menu and Ctrl+number', (t) async {
      await pump(t);
      await t.tap(find.byKey(const ValueKey('flow-status-b')));
      await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('flow-status-item-done')).last);
      await t.pumpAndSettle();
      expect(itemOf('b').status, 'done');

      await t.tapAt(onTimeline(t, state(t).layout.bars['a']!.center));
      await t.pump();
      await ctrl(t, LogicalKeyboardKey.digit3);
      expect(itemOf('a').status, 'blocked');
    });

    testWidgets('quick status through the command target', (t) async {
      await pump(t);
      await t.tapAt(onTimeline(t, state(t).layout.bars['a']!.center));
      await t.pump();
      expect(module.focused.value, isNotNull);
      expect(module.focused.value!.hasSelection, isTrue);
      module.focused.value!.setStatusAt(3);
      await t.pump();
      expect(itemOf('a').status, 'done');
    });
  });

  group('header', () {
    testWidgets('the summary line counts; tapping a count filters the rows', (t) async {
      await pump(t);
      expect(find.text('3 items:'), findsOneWidget);
      expect(find.text('2 not started'), findsOneWidget);
      // The counts scroll beside the view switch: bring the chip into view.
      await t.ensureVisible(find.byKey(const ValueKey('flow-count-doing')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('flow-count-doing')));
      await t.pump();
      expect(state(t).layout.rows.where((r) => !r.isLane).map((r) => r.item!.id), ['a']);
      expect(box.commits, isEmpty, reason: 'a filter is not saved');
    });

    testWidgets('a zoom change is saved and leaves items, links, statuses and groups as they were', (t) async {
      await pump(t);
      final before = box.data;
      await t.tap(find.byKey(const ValueKey('flow-zoom-month')));
      await t.pump();
      expect(box.data.zoom, FlowZoom.month);
      expect(box.commits, hasLength(1));
      for (final k in FlowKind.values) {
        expect(box.data.records(k), before.records(k));
      }
    });
  });

  testWidgets('the read view takes no input', (t) async {
    await pump(t, editable: false);
    final s = state(t);
    await drag(t, onTimeline(t, s.layout.bars['a']!.center), Offset(s.layout.dayWidth * 3, 0));
    await t.tap(find.byKey(const ValueKey('flow-cell-a-title')), warnIfMissed: false);
    await t.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.tap(find.byKey(const ValueKey('flow-zoom-day')), warnIfMissed: false);
    await t.pump();
    expect(box.commits, isEmpty);
    expect(s.selected, isEmpty);
    expect(find.byKey(const ValueKey('flow-add-row')), findsNothing);
  });

  testWidgets('Find on page marks matching items', (t) async {
    await pump(t);
    box.findValue.value = BoxFind(query: SearchQuery.parse('review'));
    await t.pump();
    final title = t.widget<Text>(find.descendant(of: find.byKey(const ValueKey('flow-cell-c-title')), matching: find.byType(Text)).last);
    expect(title.style?.fontWeight, FontWeight.w600);
  });

  group('an unsubmitted edit', () {
    Future<void> dbl(WidgetTester t, String id) async {
      final at = t.getCenter(find.byKey(ValueKey('flow-cell-$id-title')));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 50));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 400));
    }

    testWidgets('is committed, as one commit, when another cell starts editing', (t) async {
      await pump(t);
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Designed');
      final before = box.commits.length;
      await dbl(t, 'b');
      expect(itemOf('a').title, 'Designed');
      expect(box.commits.length, before + 1);
      expect(t.widget<TextField>(find.byKey(const ValueKey('flow-cell-editor'))).controller!.text, 'Build');
    });

    testWidgets('has the keyboard as soon as it opens, by Enter or a double click', (t) async {
      await pump(t);
      bool inEditor() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
      await dbl(t, 'a');
      expect(inEditor(), isTrue, reason: 'double click');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(inEditor(), isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(inEditor(), isTrue, reason: 'Enter');
    });

    for (final shift in [false, true]) {
      testWidgets('${shift ? 'Shift+Tab' : 'Tab'} from one text cell to the next keeps the next editor open, with the keyboard', (t) async {
        await pump(t);
        final from = shift ? 'end' : 'start';
        await t.tap(find.byKey(ValueKey('flow-cell-a-$from')));
        await t.pump(const Duration(milliseconds: 400));
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shift);
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shift);
        await t.pumpAndSettle();
        final field = find.byKey(const ValueKey('flow-cell-editor'));
        expect(field, findsOneWidget);
        expect(FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>(), isNotNull);
        final items = box.data.items.length;
        await t.sendKeyEvent(LogicalKeyboardKey.backspace);
        await t.pump();
        expect(box.data.items, hasLength(items), reason: 'Backspace edits the cell');
        expect(t.widget<TextField>(field).controller!.text, isEmpty, reason: 'the whole text was selected');
      });
    }

    testWidgets('going to another app keeps the editor and its text', (t) async {
      await pump(t);
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Half');
      final commits = box.commits.length;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      await t.pump();
      expect(t.widget<TextField>(find.byKey(const ValueKey('flow-cell-editor'))).controller!.text, 'Half');
      expect(box.commits.length, commits);
      expect(FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>(), isNotNull);
    }, variant: TargetPlatformVariant.desktop()); // Flutter takes the focus there.

    testWidgets('is committed when focus leaves the editor', (t) async {
      await pump(t);
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Designed');
      await t.tapAt(onTimeline(t, const Offset(40, 400)));
      await t.pump(const Duration(milliseconds: 400));
      expect(itemOf('a').title, 'Designed');
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
    });

    testWidgets('is committed once when focus moves away without a tap', (t) async {
      await pump(t);
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Designed');
      final before = box.commits.length;
      FocusManager.instance.primaryFocus!.unfocus();
      await t.pump();
      await t.pump();
      expect(itemOf('a').title, 'Designed');
      expect(box.commits.length, before + 1);
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
    });

    testWidgets('is committed once when the box is removed', (t) async {
      await pump(t);
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Designed');
      final before = box.commits.length;
      await t.pumpWidget(const MaterialApp(home: SizedBox()));
      await t.pump();
      expect(itemOf('a').title, 'Designed');
      expect(box.commits.length, before + 1);
    });

    testWidgets('is committed once when focus moves to an unrelated text field', (t) async {
      t.view.physicalSize = const Size(1000, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      box = FakeFlowBox(sampleFlow());
      module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
      final other = FocusNode();
      addTearDown(other.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextField(focusNode: other),
                SizedBox(
                  width: 900,
                  height: 400,
                  child: FlowBoxView(module: module, box: box, editable: true),
                ),
              ],
            ),
          ),
        ),
      );
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Designed');
      final before = box.commits.length;
      other.requestFocus();
      await t.pump();
      await t.pump();
      expect(itemOf('a').title, 'Designed');
      expect(box.commits.length, before + 1);
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsNothing);
      expect(other.hasFocus, isTrue, reason: 'focus is left where it went');
    });

    testWidgets('survives the box being reparented, and is still committed once on removal', (t) async {
      t.view.physicalSize = const Size(1000, 600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      box = FakeFlowBox(sampleFlow());
      module = FlowModule(clock: FixedFlowClock(DateTime(2026, 12, 6, 12)), weekStart: DateTime.monday);
      final key = GlobalKey();
      Widget tree({required bool padded}) {
        final view = SizedBox(
          width: 900,
          height: 400,
          child: FlowBoxView(key: key, module: module, box: box, editable: true),
        );
        return MaterialApp(
          home: Scaffold(
            body: Align(alignment: Alignment.topLeft, child: padded ? Padding(padding: const EdgeInsets.all(1), child: view) : view),
          ),
        );
      }

      await t.pumpWidget(tree(padded: false));
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Designed');
      final before = box.commits.length;
      await t.pumpWidget(tree(padded: true));
      await t.pump();
      await t.pump();
      expect(t.takeException(), isNull);
      expect(find.byKey(const ValueKey('flow-cell-editor')), findsOneWidget, reason: 'the editor stays open');
      expect(box.commits.length, before, reason: 'a reparent commits nothing');
      expect(t.widget<TextField>(find.byKey(const ValueKey('flow-cell-editor'))).controller!.text, 'Designed');
      await t.pumpWidget(const MaterialApp(home: SizedBox()));
      await t.pump();
      expect(itemOf('a').title, 'Designed');
      expect(box.commits.length, before + 1, reason: 'a real removal commits once');
    });

    testWidgets('a child row keeps its title indent while its cell is edited', (t) async {
      await pump(t);
      final shown = t.getTopLeft(find.descendant(of: find.byKey(const ValueKey('flow-cell-c-title')), matching: find.byType(Text))).dx;
      await dbl(t, 'c');
      final editing = t.getTopLeft(find.descendant(of: find.byKey(const ValueKey('flow-cell-c-title')), matching: find.byType(EditableText))).dx;
      expect(editing, closeTo(shown, 1.5), reason: "within the focused cell's 1 px border");
    });

    testWidgets('Escape still cancels', (t) async {
      await pump(t);
      await dbl(t, 'a');
      await t.enterText(find.byKey(const ValueKey('flow-cell-editor')), 'Designed');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(itemOf('a').title, 'Design');
      expect(box.commits, isEmpty);
      await t.pumpWidget(const MaterialApp(home: SizedBox()));
      expect(box.commits, isEmpty, reason: 'the cancelled draft is not saved on removal either');
    });
  });
}
