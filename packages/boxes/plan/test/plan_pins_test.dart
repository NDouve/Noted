// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pins: placing one asks for its page, what ends that, what a pin opens, and
// where the title of its page may be.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_box_plan/src/ui/plan_controls.dart';
import 'package:noted_box_plan/src/ui/plan_detail_controls.dart';
import 'package:noted_box_plan/src/ui/plan_details.dart';
import 'package:noted_box_plan/src/ui/plan_item_list.dart';
import 'package:noted_box_plan/src/ui/plan_pins.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'plan_rig.dart';
import 'plan_test_support.dart';
import 'plan_ui_support.dart' hide PlanPages, garden, quotes;

const String _gardenLink = 'noted:page/00000000000000aa';

/// A room, a table and a pin at (2, 2) that links to `quotes`.
PlanData _pinned({String href = pageLink}) => planOf(
  walls: rectangle(1, 1, 4, 3),
  symbols: [symbol('chair', 'chair', 'furniture', 4, 2.5)],
  pins: [
    {...pin('p', 2, 2), 'href': href, 'later': 7},
  ],
);

String _text(CanvasController canvas, String id) => (canvas.page.node(id)! as BoxRecord).data!.text;

Future<PlanWorld> _open(WidgetTester t, PlanData data, {bool details = false, bool picks = true}) async {
  final w = PlanWorld(t, data, details: details, picks: picks);
  await w.pump(window: const Size(1200, 800));
  await w.enter();
  return w;
}

Command _command(PlanWorld w, String id) => w.canvas.currentState!.commands[id]!;

Future<void> _run(PlanWorld w, String id) async {
  _command(w, id).run();
  await w.settle();
}

void main() {
  group('the Pin tool', () {
    test('puts a pin down, asks for its page, and adds it in one step', () async {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.pin);
      final before = _text(rig.canvas, rig.id);
      rig
        ..hover(2, 2)
        ..click(2.5, 2);
      expect(rig.pages.pickers, hasLength(1));
      expect(_text(rig.canvas, rig.id), before, reason: 'it isn\'t in the plan before it has a page');
      rig.hover(3, 3);
      expect((rig.input.preview! as PinPreview).at.point, const PlanPoint(2.5, 2), reason: 'it stays where it was put');
      await rig.pages.pick(garden);
      final added = rig.saved.pins.single;
      expect((added.at, added.href), (const PlanPoint(2.5, 2), _gardenLink));
      expect(added.json.keys, ['id', 'at', 'href']);
      expect(rig.plan.selectedPin, added);
      expect(rig.input.isAskingPage, isFalse);
      expect(rig.undoAll(), 1);
      expect(_text(rig.canvas, rig.id), before);
    });

    test('adds nothing without a page', () async {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.pin);
      final before = _text(rig.canvas, rig.id);
      rig.click(2.5, 2);
      await rig.pages.pick(null);
      expect((_text(rig.canvas, rig.id), rig.canvas.canUndo), (before, false));
      expect((rig.input.isAskingPage, rig.plan.notice), (false, null));
      rig.click(3, 2);
      expect(rig.pages.pickers, hasLength(1), reason: 'the tool goes on');
    });

    test('works with a finger, a pen, a drag and the keyboard', () async {
      for (final (name, place) in <(String, void Function(PlanRig rig))>[
        ('finger', (rig) => rig.tap(2, 2)),
        ('pen', (rig) => rig.click(2, 2, kind: PointerDeviceKind.stylus)),
        ('drag', (rig) => rig.drag((3, 3), (2, 2))),
        (
          'keys',
          (rig) {
            rig
              ..key(LogicalKeyboardKey.enter)
              ..key(LogicalKeyboardKey.arrowRight)
              ..key(LogicalKeyboardKey.enter);
          },
        ),
      ]) {
        final rig = PlanRig(furnished)..plan.setTool(PlanTool.pin);
        place(rig);
        expect(rig.pages.pickers, hasLength(1), reason: name);
        await rig.pages.pick(quotes);
        expect(rig.saved.pins.single.at, name == 'keys' ? const PlanPoint(4.1, 3) : const PlanPoint(2, 2), reason: name);
      }
    });

    test('asks once, whatever is pressed while it asks', () async {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.pin);
      rig
        ..click(2, 2)
        ..click(3, 3)
        ..key(LogicalKeyboardKey.enter);
      expect(rig.pages.pickers, hasLength(1));
      await rig.pages.pick(quotes);
      expect(rig.saved.pins.single.at, const PlanPoint(2, 2));
    });

    test('says why a pin can\'t go there before it asks', () {
      final locked = PlanRig(furnished)
        ..plan.setLayer(PlanLayer.structure, locked: true)
        ..plan.setTool(PlanTool.pin)
        ..click(2, 2);
      expect(locked.pages.pickers, isEmpty);
      expect(locked.plan.notice!.actionLabel, 'Unlock');
      final full = PlanRig(planOf(pins: [for (var i = 0; i < PlanLimits.pins; i++) pin('p$i', i % 7, i % 5)]))
        ..plan.setTool(PlanTool.pin)
        ..click(2, 2);
      expect(full.pages.pickers, isEmpty);
      expect(full.plan.notice!.isProblem, isTrue);
    });

    testWidgets('takes a picker that fails for one that was cancelled', (t) async {
      final logs = <String>[], print = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add('$message');
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.pin);
      rig.click(2, 2);
      rig.pages.pickers.single.completeError(StateError('Kitchen quotes'));
      await t.pump();
      debugPrint = print;
      expect(rig.input.isAskingPage, isFalse);
      expect(rig.saved.pins, isEmpty);
      expect(logs.join(), isNot(contains('Kitchen')));
      expect(t.takeException(), isNull);
    });

    testWidgets('is picked with I, and isn\'t there without a page picker', (t) async {
      var w = await _open(t, _pinned(), details: true);
      await w.key(LogicalKeyboardKey.keyI);
      expect((w.plan.tool, w.status.split(' · ').first), (PlanTool.pin, 'Pin'));
      await t.pumpWidget(const SizedBox());

      w = await _open(t, _pinned(), details: true, picks: false);
      await w.key(LogicalKeyboardKey.keyI);
      w.plan.setTool(PlanTool.pin);
      expect(w.plan.tool, PlanTool.select);
      final commands = w.canvas.currentState!.commands;
      expect((commands[PlanCommandIds.tool(PlanTool.pin)], commands[PlanCommandIds.changePage]), (null, null));
      w.plan.select(['p']);
      await w.settle();
      expect(find.byKey(planChangePageKey), findsNothing);
      expect(find.byKey(planOpenLinkKey), findsOneWidget);
      expect(_command(w, PlanCommandIds.openLink).enabled, isTrue);
    });

    testWidgets('is off while the app has no pages', (t) async {
      final w = await _open(t, _pinned());
      expect(_command(w, PlanCommandIds.tool(PlanTool.pin)).enabled, isTrue);
      notedLinkHost = null;
      w.plan.select(['p']);
      expect(_command(w, PlanCommandIds.tool(PlanTool.pin)).enabled, isFalse);
      expect(_command(w, PlanCommandIds.changePage).enabled, isFalse);
      w.plan.setTool(PlanTool.pin);
      expect(w.plan.tool, PlanTool.select);
    });
  });

  group('a page that is picked', () {
    final moved = planOf(walls: rectangle(1, 1, 5, 3), pins: [pin('p', 3, 3)]);
    // The event, and what the page has for the box after it: null for none.
    final events = <(String, void Function(PlanRig rig), PlanData? Function())>[
      ('leaving Focus view', (rig) => rig.canvas.leaveFocusView(), _pinned),
      ('the end of the edit', (rig) => rig.plan.leave(), _pinned),
      ('a page that is read-only', (rig) => rig.canvas.readOnly = true, _pinned),
      ('the type disallowed', (rig) => rig.canvas.disallowedTypes = {PlanCodec.id}, _pinned),
      (
        'the box deleted by sync',
        (rig) => rig.canvas.applyExternal(rig.canvas.page.removeNode(rig.id), save: false),
        () => null,
      ),
      ('Escape', (rig) => rig.key(LogicalKeyboardKey.escape), _pinned),
      ('another tool', (rig) => rig.plan.setTool(PlanTool.wall), _pinned),
      ('undo', (rig) => rig.plan.undo(), _pinned),
    ];
    for (final (name, event, after) in events) {
      for (final isNew in [true, false]) {
        test('after $name goes nowhere, ${isNew ? 'for a new pin' : 'for one that is there'}', () async {
          final rig = PlanRig(_pinned());
          if (isNew) {
            rig
              ..plan.setTool(PlanTool.pin)
              ..click(3, 2);
          } else {
            rig.plan.select(['p']);
            rig.plan.changePage();
          }
          expect(rig.pages.pickers, hasLength(1));
          event(rig);
          final then = rig.canvas.page, canUndo = rig.canvas.canUndo;
          await rig.pages.pick(garden);
          expect(rig.canvas.page, same(then), reason: 'nothing is written');
          expect(rig.canvas.canUndo, canUndo);
          expect(rig.input.isAskingPage, isFalse);
          final box = rig.canvas.page.node(rig.id) as BoxRecord?;
          expect(box == null ? null : encoded(rig.saved), after() == null ? null : encoded(after()!));
        });
      }
    }

    for (final (name, event) in <(String, void Function(PlanWorld w))>[
      ('leaving Focus view', (w) => w.c.leaveFocusView()),
      ('a page that is read-only', (w) => w.c.readOnly = true),
      ('the type disallowed', (w) => w.c.disallowedTypes = {PlanCodec.id}),
      ('the box deleted by sync', (w) => w.c.applyExternal(w.c.page.removeNode(w.id), save: false)),
    ]) {
      testWidgets('after $name goes nowhere in the window', (t) async {
        final w = await _open(t, _pinned());
        w.plan.setTool(PlanTool.pin);
        await w.click(w.place(const PlanPoint(3, 2)));
        final plan = w.plan;
        expect((plan.input.isAskingPage, plan.input.preview is PinPreview), (true, true));
        event(w);
        await w.settle();
        expect((plan.input.isAskingPage, plan.input.preview), (false, null));
        final then = w.c.page;
        await w.pages.pick(garden);
        await w.settle();
        expect(w.c.page, same(then));
        expect(t.takeException(), isNull);
      });
    }

    test('after the page was closed goes nowhere, before the next frame too', () async {
      for (final isNew in [true, false]) {
        final data = _pinned();
        final rig = PlanRig(data);
        // Another page's controller; the one of the rig is disposed with it.
        final other = CanvasController(rig.canvas.page, rig.canvas.modules)..enterFocusView(rig.id);
        final plan = ActivePlan(
          boxId: rig.id,
          codec: const PlanCodec(),
          data: data,
          view: rig.view,
          navigation: rig.navigation,
          canvas: other,
          choosePage: rig.pages.choose,
        )..look = rig.plan.frame.look;
        if (isNew) {
          plan.setTool(PlanTool.pin);
          plan.input
            ..enter()
            ..enter();
        } else {
          plan.select(['p']);
          plan.changePage();
        }
        expect(rig.pages.pickers, hasLength(1));
        final then = other.page;
        other.dispose();
        await rig.pages.pick(garden);
        expect(other.page, same(then));
        plan.dispose();
      }
    });

    test('after the plan is gone is no error', () async {
      final rig = PlanRig(_pinned());
      final plan = ActivePlan(
        boxId: rig.id,
        codec: const PlanCodec(),
        data: rig.data,
        view: rig.view,
        navigation: rig.navigation,
        canvas: rig.canvas,
        choosePage: rig.pages.choose,
      );
      plan.select(['p']);
      plan.changePage();
      plan.dispose();
      final then = rig.canvas.page;
      await rig.pages.pick(garden);
      expect(rig.canvas.page, same(then));
    });

    for (final isSeen in [true, false]) {
      test('is linked after an outside change${isSeen ? '' : ' the view hasn\'t seen'}', () async {
        for (final isNew in [true, false]) {
          final rig = PlanRig(_pinned());
          if (isNew) {
            rig
              ..plan.setTool(PlanTool.pin)
              ..click(3, 2);
          } else {
            rig.plan.select(['p']);
            rig.plan.changePage();
          }
          rig.outside(moved);
          if (isSeen) rig.plan.load(rig.saved);
          await rig.pages.pick(garden);
          expect((rig.saved['p']! as PlanPin).at, const PlanPoint(3, 3), reason: 'the other change is there');
          expect([for (final pin in rig.saved.pins) pin.href], isNew ? [pageLink, _gardenLink] : [_gardenLink]);
          expect(rig.canvas.hasConflicts, isFalse);
        }
      });
    }

    test('is still taken after the app lost the focus', () async {
      final rig = PlanRig(furnished)..plan.setTool(PlanTool.pin);
      rig
        ..click(2, 2)
        ..input.suspend();
      await rig.pages.pick(garden);
      expect(rig.saved.pins.single.href, _gardenLink);
    });

    test('changes the link of a pin in one step, and nothing else of it', () async {
      final rig = PlanRig(_pinned())..plan.select(['p']);
      final before = _text(rig.canvas, rig.id);
      rig.plan.changePage();
      await rig.pages.pick(quotes);
      expect((_text(rig.canvas, rig.id), rig.canvas.canUndo), (before, false), reason: 'the same page');
      rig.plan.changePage();
      await rig.pages.pick(null);
      expect(_text(rig.canvas, rig.id), before);
      rig.plan.changePage();
      await rig.pages.pick(garden);
      expect(encoded(rig.saved), encoded(_pinned(href: _gardenLink)));
      expect(rig.undoAll(), 1);
      expect(_text(rig.canvas, rig.id), before);
    });
  });

  group('opening the page of a pin', () {
    testWidgets('takes Open link: a click, a double click and Enter don\'t', (t) async {
      final w = await _open(t, _pinned());
      final at = w.place(const PlanPoint(2, 2)) - const Offset(0, 10);
      await w.click(at);
      expect((w.plan.selectedPin!.id, w.plan.showsDetails), ('p', false));
      for (final how in ['a double click', 'Enter']) {
        w.plan
          ..showsDetails = false
          ..showDetailsTab(PlanDetailsTab.items);
        await w.settle();
        if (how == 'Enter') {
          await w.key(LogicalKeyboardKey.enter);
        } else {
          final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
          for (final time in const [Duration(seconds: 9), Duration(seconds: 9, milliseconds: 80)]) {
            await mouse.down(at, timeStamp: time);
            await mouse.up(timeStamp: time);
          }
          await w.settle();
        }
        expect((w.plan.showsDetails, w.plan.detailsTab), (true, PlanDetailsTab.selection), reason: how);
        expect(FocusManager.instance.primaryFocus!.debugLabel, 'Plan open link', reason: how);
      }
      expect(w.pages.opened, isEmpty);
      await w.key(LogicalKeyboardKey.enter);
      expect(w.pages.opened, [pageLink]);
    });

    testWidgets('has a button that shows it has the keyboard', (t) async {
      final w = await _open(t, _pinned());
      w.plan.select(['p']);
      await w.settle();
      Future<List<Color>> side(Key key) => leftSideOf(t, find.byKey(key));

      await w.key(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      final scheme = Theme.of(t.element(find.byKey(planOpenLinkKey))).colorScheme;
      expect(await side(planOpenLinkKey), [scheme.primary, scheme.primary]);
      expect(await side(planChangePageKey), isNot(contains(scheme.primary)));
      await w.key(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(await side(planOpenLinkKey), isNot(contains(scheme.primary)));
      expect(await side(planChangePageKey), [scheme.primary, scheme.primary]);
    });

    testWidgets('goes from the panel and by the command, once for two presses', (t) async {
      final w = await _open(t, _pinned(), details: true);
      expect(_command(w, PlanCommandIds.openLink).enabled, isFalse);
      w.plan.select(['p']);
      await w.settle();
      await t.tap(find.byKey(planOpenLinkKey));
      await t.tap(find.byKey(planOpenLinkKey));
      await w.settle();
      expect(w.pages.opened, [pageLink]);
      await _run(w, PlanCommandIds.openLink);
      expect(w.pages.opened, [pageLink, pageLink]);
      expect(planItemTools.expand((group) => group), containsAll([PlanCommandIds.openLink, PlanCommandIds.changePage]));
    });

    testWidgets('says the same, as soon, whatever the reason it doesn\'t open', (t) async {
      final seen = <String, (int, String, bool, String?, List<String>)>{};
      for (final (name, href, answer) in <(String, String, Future<NotedLinkResult> Function()?)>[
        ('gone', pageLink, () async => NotedLinkResult.pageGone),
        ('unavailable', pageLink, () async => NotedLinkResult.pageUnavailable),
        ('denied', pageLink, () async => throw StateError('0123456789abcdef Kitchen quotes is locked')),
        ('no app', pageLink, null),
        ('a box', 'noted:box/0123456789abcdef', () async => NotedLinkResult.opened),
        ('a path', '$pageLink/..', () async => NotedLinkResult.opened),
        ('the web', 'https://example.com/a', () async => NotedLinkResult.opened),
        ('nothing', '', () async => NotedLinkResult.opened),
      ]) {
        final logs = <String>[], print = debugPrint;
        final w = await _open(t, _pinned(href: href));
        if (answer == null) {
          notedLinkHost = null;
        } else {
          w.pages.answer = answer;
        }
        w.plan.select(['p']);
        await w.settle();
        final handle = t.ensureSemantics();
        await w.settle();
        final said = announced(t), before = w.record!.data!.text;
        debugPrint = (message, {wrapWidth}) => logs.add('$message');
        w.plan.openLink();
        var frames = 0;
        while (w.plan.notice == null && frames < 10) {
          await t.pump();
          frames++;
        }
        await w.settle();
        debugPrint = print;
        final notice = w.plan.notice!;
        seen[name] = (frames, notice.text, notice.isProblem, notice.actionLabel, [...said]);
        expect(w.pages.opened, href == pageLink && answer != null ? hasLength(1) : isEmpty, reason: name);
        expect(find.byType(SnackBar), findsNothing, reason: name);
        expect(find.text('This page isn\'t available.'), findsOneWidget, reason: name);
        expect(logs.join(), isNot(anyOf(contains('Kitchen'), contains('0123456789abcdef'))), reason: name);
        expect((w.record!.data!.text, w.c.canUndo, w.c.focusViewId), (before, false, w.id), reason: name);
        handle.dispose();
        await t.pumpWidget(const SizedBox());
      }
      for (final MapEntry(key: name, value: (frames, text, isProblem, action, said)) in seen.entries) {
        final (atFirst, _, _, _, _) = seen['gone']!;
        expect((frames, text, isProblem, action), (atFirst, 'This page isn\'t available.', true, null), reason: name);
        expect(said, ['This page isn\'t available.'], reason: name);
      }
    });

    testWidgets('says nothing when the user stays on the page', (t) async {
      final w = await _open(t, _pinned());
      w.plan.select(['p']);
      w.pages.answer = () async => NotedLinkResult.cancelled;
      await _run(w, PlanCommandIds.openLink);
      expect(w.pages.opened, [pageLink]);
      expect((w.plan.notice, w.c.focusViewId), (null, w.id));
      expect(find.text('This page isn\'t available.'), findsNothing);
    });

    testWidgets('writes an open name first, and ends Focus view for its own page', (t) async {
      final w = await _open(t, planOf(pins: [pin('p', 2, 2)], walls: rectangle(1, 1, 4, 3)));
      w.plan
        ..select(['p'])
        ..nameRoomAt(const PlanPoint(3, 3));
      await w.settle();
      await t.enterText(find.byKey(planTextKey), 'Kitchen');
      final names = <int>[];
      w.pages.answer = () async {
        names.add(w.saved.rooms.length);
        // The app takes the page away.
        w.c.leaveFocusView();
        return NotedLinkResult.opened;
      };
      await _run(w, PlanCommandIds.openLink);
      expect(names, [1]);
      expect((w.saved.rooms.single.name, w.c.focusViewId), ('Kitchen', null));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());

      final here = PlanWorld(t, _pinned(), pageId: '0123456789abcdef');
      await here.pump();
      await here.enter();
      here.plan.select(['p']);
      await _run(here, PlanCommandIds.openLink);
      expect(here.pages.opened, [pageLink]);
      expect(here.c.focusViewId, isNull);
    });

    testWidgets('says nothing to a plan that was left meanwhile', (t) async {
      final w = await _open(t, _pinned());
      w.plan.select(['p']);
      w.pages.answer = () async {
        w.c.leaveFocusView();
        return NotedLinkResult.pageGone;
      };
      final plan = w.plan;
      await _run(w, PlanCommandIds.openLink);
      expect(w.pages.opened, [pageLink]);
      expect(plan.notice, isNull);
      expect(find.text('This page isn\'t available.'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('isn\'t done on the page', (t) async {
      final w = PlanWorld(t, _pinned());
      await w.pump();
      final at = w.place(const PlanPoint(2, 2)) - const Offset(0, 6);
      await w.click(at);
      expect(w.pages.opened, isEmpty);
      expect(w.c.focusViewId, isNull);
      expect(_command(w, PlanCommandIds.openLink).enabled, isFalse);
    });
  });

  group('the title of a page', () {
    testWidgets('shows in the panel and the list, as the app gives it then', (t) async {
      final data = planOf(pins: [pin('p', 2, 2), {...pin('q', 3, 3), 'href': 'noted:page/00000000000000ff'}]);
      final w = await _open(t, data, details: true);
      Finder page(String text) => find.descendant(of: find.byKey(planPinPageKey), matching: find.text(text));
      w.plan.select(['p']);
      await w.settle();
      expect(page('Kitchen quotes'), findsOneWidget);
      w.plan.select(['q']);
      await w.settle();
      expect(page('Page not available'), findsOneWidget);
      // Renamed since.
      w.pages.all = [
        const LinkablePage('0123456789abcdef', ['Pages', 'Offers\nfor \ud83dus']),
      ];
      w.plan.select(['p']);
      await w.settle();
      expect(page('Offers for \ufffdus'), findsOneWidget);
      w.plan.showDetailsTab(PlanDetailsTab.items);
      await w.settle();
      expect(find.text('Pin 1, Offers for \ufffdus'), findsOneWidget);
      expect(find.text('Pin 2, Page not available'), findsOneWidget);
      expect(find.byKey(planItemListKey), findsOneWidget);
    });

    testWidgets('of two pins to one page: they differ by their number, wherever a pin is named', (t) async {
      final handle = t.ensureSemantics();
      final said = announced(t);
      final w = await _open(t, planOf(pins: [pin('p', 2, 2), pin('q', 3, 3)]), details: true);
      w.plan.showDetailsTab(PlanDetailsTab.items);
      await w.settle();
      for (final name in ['Pin 1, Kitchen quotes', 'Pin 2, Kitchen quotes']) {
        expect(find.text(name), findsOneWidget);
        expect(find.bySemanticsLabel(name), findsOneWidget);
      }
      said.clear();
      await w.click(w.place(const PlanPoint(3, 3)) - const Offset(0, 10));
      expect(said, contains('Pin 2, selected'));
      w.plan.showDetailsTab(PlanDetailsTab.selection);
      await w.settle();
      expect(find.text('Pin 2'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('that is long takes three lines at most, and Open link stays in view', (t) async {
      final handle = t.ensureSemantics();
      final title = List.filled(12, 'Quotes for the kitchen').join(' ');
      for (final (width, scale) in [(360.0, 1.0), (360.0, 2.0), (1200.0, 2.0)]) {
        final w = PlanWorld(t, _pinned(), details: true);
        w.pages.all = [
          LinkablePage('0123456789abcdef', ['Pages', title]),
        ];
        await w.pump(window: Size(width, 800), touch: width < 900, textScale: scale);
        await w.enter();
        w.plan
          ..showsDetails = true
          ..select(['p']);
        await w.settle();
        final text = find.descendant(of: find.byKey(planPinPageKey), matching: find.text(title));
        final lines = t.renderObject<RenderParagraph>(
          find.descendant(of: text, matching: find.byType(RichText)),
        );
        expect(lines.didExceedMaxLines, isTrue, reason: '$width $scale');
        expect(find.byTooltip(title), findsOneWidget);
        expect(t.getSemantics(find.byKey(planPinPageKey)).label, 'Page\n$title');
        final button = t.getRect(find.byKey(planOpenLinkKey)), panel = t.getRect(find.byKey(planDetailsKey));
        expect(button.bottom, lessThanOrEqualTo(panel.bottom), reason: '$width $scale');
        // The canvas's Focus bar has no room for larger text on a phone.
        final error = t.takeException();
        if (width >= 900 || scale == 1) expect(error, isNull);
        await t.pumpWidget(const SizedBox());
      }
      handle.dispose();
    });
    testWidgets('is read again for a page that is changed, not for each edit', (t) async {
      final w = await _open(t, _pinned(), details: true);
      w.plan.select(['p']);
      await w.settle();
      final reads = w.pages.reads;
      await t.enterText(find.byKey(planFieldKey('x')), '2');
      await w.settle();
      expect(w.pages.reads, reads);
      await w.key(LogicalKeyboardKey.escape);
      await t.tap(find.byKey(planChangePageKey));
      await w.settle();
      // Renamed since the panel read them.
      w.pages.all = [
        const LinkablePage('00000000000000aa', ['Pages', 'Orchard']),
      ];
      await w.pages.pick(garden);
      await w.settle();
      expect(find.descendant(of: find.byKey(planPinPageKey), matching: find.text('Orchard')), findsOneWidget);
    });

    testWidgets('that the app can\'t give says no more', (t) async {
      final logs = <String>[], print = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add('$message');
      final w = await _open(t, _pinned(), details: true);
      w.pages.failure = StateError('Kitchen quotes');
      w.plan.select(['p']);
      await w.settle();
      debugPrint = print;
      expect(find.descendant(of: find.byKey(planPinPageKey), matching: find.text('Page not available')), findsOneWidget);
      expect(logs.join(), isNot(contains('Kitchen')));
    });

    testWidgets('is in nothing that is kept, searched, sent or announced', (t) async {
      final handle = t.ensureSemantics();
      final w = await _open(t, furnished, details: true);
      final said = announced(t);
      w.plan.setTool(PlanTool.pin);
      await w.click(w.place(const PlanPoint(2, 2)));
      await w.pages.pick(quotes);
      await w.settle();
      expect(find.text('Kitchen quotes'), findsOneWidget, reason: 'the panel');
      final box = w.record!, plan = w.saved;
      final exposed = w.module.codec.aiExposure(plan) as AiText;
      for (final text in [box.data!.text, box.snapshotText, exposed.text, plan.pins.single.json.toString()]) {
        expect(text, isNot(contains('Kitchen')));
      }
      for (final text in [box.snapshotText, exposed.text]) {
        expect(text, isNot(contains('0123456789abcdef')));
      }
      w.plan.undo();
      await w.settle();
      w.plan.redo();
      await w.settle();
      expect(said, isNotEmpty);
      expect(said.join(), isNot(contains('Kitchen')));
      expect(w.plan.scene.summary, isNot(contains('Kitchen')));
      handle.dispose();
    });
  });
}
