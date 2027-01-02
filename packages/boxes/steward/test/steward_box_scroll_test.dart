// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Actions implements StewardActions {
  bool closedWrites = false;
  String? moved;

  final ValueNotifier<String?> unsaved = ValueNotifier(null);

  @override
  String? closedWritesUnsaved(String boxId) => unsaved.value;

  bool saving = false;

  @override
  bool closedWritesSaving(String boxId) => saving;

  @override
  Listenable get changes => unsaved;

  @override
  String? movedToBinderSettings(String boxId) => moved;

  @override
  bool get canInsert => false;
  @override
  Future<void> insert() async {}
  @override
  Future<String> connect(String boxId, String label) async => 'noted_code';
  @override
  Future<void> revoke(String boxId, String codeId) async {}
  @override
  Future<void> setClosedWrites(String boxId, bool value) async => closedWrites = value;
  @override
  Map<String, String> get approvedCodes => const {};
  @override
  Future<void> setStewardLevel(String boxId, String code, StewardLevel level) async {}
  @override
  StewardLevel stewardLevelOf(String boxId, String code) => StewardLevel.read;
  @override
  Set<StewardLevel> stewardLevelsOffered(String boxId, String code) => const {};
  @override
  List<StewardReplaceChoice> replaceChoices(String boxId) => const [];
  @override
  Future<void> chooseReplace(String boxId) async {}
  @override
  bool hasPreviousVersions(String boxId) => false;
  @override
  Future<void> showPreviousVersions(String boxId) async {}
  @override
  String? rolloverModeOf(String boxId) => null;
  @override
  int rolloverLimitKbOf(String boxId) => 256;
  @override
  Future<void> setRolloverMode(String boxId, String mode, {int? limitKb}) async {}
  @override
  bool isStewardOrphan(String boxId) => false;
  @override
  Future<void> assignToSteward(String boxId) async {}
  @override
  Future<void> setEntryStatus(String inboxId, String entryId, String status) async {}
  @override
  ({String what, bool isPage}) describeDeleteRequest(String inboxId, String entryId) => (what: '', isPage: false);
  @override
  Future<void> deleteRequested(String inboxId, String entryId, String source) async {}
}

class _FakeBox implements BoxContext<StewardBoxData> {
  _FakeBox(this.data);

  @override
  final String boxId = 'stw';
  @override
  StewardBoxData data;
  @override
  Rect bounds = const Rect.fromLTWH(0, 0, 360, 200);
  @override
  final bool readOnly = false;
  @override
  final bool autoHeight = false;
  @override
  final bool autofocus = false;
  @override
  final bool offscreen = false;
  @override
  final ValueNotifier<BoxFind?> find = ValueNotifier<BoxFind?>(null);

  @override
  void commit(StewardBoxData data) {}
  @override
  void requestBounds(Rect bounds) {}
  @override
  AttachmentStore? get attachments => null;
  @override
  void insertFilesBeside(List<IncomingFile> files) {}
}

class _InboxBox implements BoxContext<StewardInboxData> {
  _InboxBox(this.data);

  @override
  final String boxId = 'inb';
  @override
  StewardInboxData data;
  @override
  Rect bounds = const Rect.fromLTWH(0, 0, 360, 200);
  @override
  final bool readOnly = false;
  @override
  final bool autoHeight = false;
  @override
  final bool autofocus = false;
  @override
  final bool offscreen = false;
  @override
  final ValueNotifier<BoxFind?> find = ValueNotifier<BoxFind?>(null);

  @override
  void commit(StewardInboxData data) {}
  @override
  void requestBounds(Rect bounds) {}
  @override
  AttachmentStore? get attachments => null;
  @override
  void insertFilesBeside(List<IncomingFile> files) {}
}
void main() {
  // The default inserted size (360 x 200) with three live codes: the action
  // row is below the box edge unless the box scrolls.
  Future<_Actions> show(WidgetTester t, {String? moved}) async {
    var data = const StewardBoxCodec().create();
    for (var i = 1; i <= 3; i++) {
      data = data.withCode(
        StewardCode.entry(
          id: '00000000000000a$i',
          label: 'Steward $i',
          hash: aiKeyHash('k$i'),
          created: DateTime.utc(2026, 12, 6),
          binder: 'bdr',
          box: 'stw',
        ),
      );
    }
    final actions = _Actions()..moved = moved;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 360,
              height: 200,
              child: Builder(builder: (c) => StewardBoxModule(actions: actions).buildEditor(c, _FakeBox(data))),
            ),
          ),
        ),
      ),
    );
    return actions;
  }

  testWidgets('with three codes the toggle is reachable by the wheel; there is no Connect in the box', (t) async {
    final actions = await show(t);
    expect(find.byKey(const ValueKey('steward-connect')), findsNothing);
    final toggle = find.byKey(const ValueKey('steward-closed-switch'));
    // Scroll the box with the wheel.
    await t.sendEventToBinding(PointerScrollEvent(position: const Offset(100, 100), scrollDelta: const Offset(0, 400)));
    await t.pump();
    await t.tap(toggle);
    await t.pump();
    expect(actions.closedWrites, isTrue);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('text at ${scale}x: the closed-writes switch is marked for as long as it is not saved', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final semantics = t.ensureSemantics();
      final actions = await show(t);
      final mark = find.byKey(const ValueKey('steward-closed-unsaved'));
      expect(mark, findsNothing);
      actions.unsaved.value = 'Not saved yet, so not in force.';
      await t.pump(const Duration(minutes: 5));
      expect(mark, findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('steward-closed-switch')), matching: mark), findsOneWidget);
      expect(t.getSemantics(mark).flagsCollection.isLiveRegion, isTrue);
      expect(t.takeException(), isNull);
      actions.unsaved.value = null;
      await t.pump();
      expect(mark, findsNothing);
      semantics.dispose();
    });
  }

  for (final scale in [1.0, 2.0]) {
    for (final typing in [false, true]) {
      testWidgets('text at ${scale}x, ${typing ? 'typing in the rules' : 'reading'}: what the closed-writes switch says of its save is beside it, and scrolls nothing', (t) async {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final actions = await show(t);
        final toggle = find.byKey(const ValueKey('steward-closed-switch'));
        final rules = find.byKey(const ValueKey('steward-rules'));
        double offset() => t.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
        void say({bool saving = false, String? unsaved}) => actions
          ..saving = saving
          ..unsaved.value = unsaved
          ..unsaved.notifyListeners();
        if (typing) {
          await t.tap(rules);
          await t.enterText(rules, 'Keep');
        } else {
          await t.ensureVisible(toggle);
        }
        await t.pumpAndSettle();
        final at = offset();
        final knob = t.getRect(find.byType(Switch));
        final field = t.getRect(rules);

        void beside(Finder mark) {
          final r = t.getRect(mark);
          expect(r.right, lessThanOrEqualTo(knob.left));
          expect(r.top < knob.center.dy && r.bottom > knob.top, isTrue, reason: '$r beside $knob');
          expect(offset(), at);
          expect(t.getRect(find.byType(Switch)), knob);
          expect(t.getRect(rules), field);
        }

        say(saving: true);
        await t.pumpAndSettle();
        beside(find.descendant(of: toggle, matching: find.text('Saving…')));
        for (final said in ['Not saved yet, so not in force.', 'In force here, not saved yet.']) {
          say(unsaved: said);
          await t.pumpAndSettle();
          beside(find.descendant(of: toggle, matching: find.text(said)));
          expect(find.text('Saving…'), findsNothing);
        }
        if (typing) {
          await t.enterText(rules, 'Keep it');
          await t.pumpAndSettle();
          expect(offset(), at);
        }
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('a box whose settings moved to Binder settings shows only that', (t) async {
    await show(t, moved: 'Moved to Binder settings');
    expect(find.text('Moved to Binder settings'), findsOneWidget);
    expect(find.byKey(const ValueKey('steward-closed-switch')), findsNothing);
    expect(find.byKey(const ValueKey('steward-rules')), findsNothing);
  });

  testWidgets('the inbox on its page shows only "Moved to Binder settings"', (t) async {
    final inbox = StewardInboxData.empty().withEntry({'id': 'e1', 'text': 'raw **markdown**', 'type': 'decision', 'status': 'open'});
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 200,
            child: Builder(builder: (c) => StewardInboxModule(actions: _Actions()).buildEditor(c, _InboxBox(inbox))),
          ),
        ),
      ),
    );
    expect(find.text(stewardMovedText), findsOneWidget);
    expect(find.textContaining('markdown'), findsNothing);
  });
}
