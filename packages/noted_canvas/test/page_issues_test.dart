// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

int _decodes = 0;

class _Codec extends BoxCodec<String> {
  const _Codec([this.typeId = 'test.text']);
  @override
  final String typeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) {
    _decodes++;
    return json! as String;
  }
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  const _Module([this.typeId = 'test.text']);
  final String typeId;
  @override
  BoxCodec<String> get codec => _Codec(typeId);
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

class _FakeMerge implements PageAiMerge {
  bool isAvailable = true;
  Completer<AiMergeProposal>? pending;
  final List<String> asked = [];
  final List<String> cancelled = [];

  @override
  bool available(String pageId, String boxId) => isAvailable;

  @override
  Future<AiMergeProposal> ask(String pageId, String boxId) {
    asked.add(boxId);
    return (pending = Completer<AiMergeProposal>()).future;
  }

  @override
  void cancel(String pageId, String boxId) => cancelled.add(boxId);
}

BoxRecord _box(String id, String text, {double y = 100, double x = 100, String type = 'test.text'}) =>
    BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: 1,
      bounds: Bounds(x, y, 200, 60),
      data: RawJson.encode(text),
      snapshotText: text,
      rev: 'r-$id-$text',
    );

BoxRecord _conflicted(String id, String mine, String theirs, {double y = 100, String type = 'test.text'}) =>
    _box(id, mine, y: y, type: type).withConflict(
      BoxConflict.other(node: _box(id, theirs, y: y, type: type).toRaw(), at: 5, device: 'Laptop'),
    );

void main() {
  late ModuleRegistry modules;
  late List<NotedPage> saved;

  setUp(() {
    _decodes = 0;
    modules = ModuleRegistry()..register(const _Module(), alwaysOn: true, isDefault: true);
    saved = [];
  });

  CanvasController controllerOf(List<BoxRecord> boxes) {
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final b in boxes) {
      page = page.insertNode(b);
    }
    return CanvasController(page, modules, onChanged: saved.add);
  }

  Future<void> pump(
    WidgetTester t,
    CanvasController c, {
    PageAiMerge? merge,
    IssueSilence? silence,
    bool settle = true,
    ConflictUnlock? unlock,
    Set<String> disallowed = const {},
  }) async {
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: notedThemeData(Brightness.light),
        home: Scaffold(
          body: PageCanvas(controller: c, aiMerge: merge, issueSilence: silence, unlockToKeep: unlock, disallowedTypes: disallowed),
        ),
      ),
    );
    if (settle) {
      await t.pumpAndSettle();
    } else {
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
    }
  }

  final dialog = find.byKey(const ValueKey('issues-dialog'));
  Finder key(String k) => find.byKey(ValueKey(k));
  String count(WidgetTester t) => t.widget<Text>(key('issues-count')).data!;

  BoxRecord landedBox(String id, {double y = 100}) =>
      _box(id, 'landed', y: y).withLanded(BoxLanded(at: 5, device: 'Laptop'));

  group('the sequence', () {
    testWidgets('opens with the page, in reading order, with n of m', (t) async {
      final c = controllerOf([
        _conflicted('c', 'c mine', 'c theirs', y: 500),
        _box('d', 'd').withConflict(BoxConflict.deleted(at: 5)).withBounds(const Bounds(100, 300, 200, 60)),
        landedBox('a', y: 100),
      ]);
      await pump(t, c);
      expect(dialog, findsOneWidget);
      expect(count(t), '1 of 3');
      expect(find.text('A box landed on another box'), findsOneWidget);
      expect(key('issue-explanation'), findsOneWidget);
      expect(
        t.widget<Text>(key('issue-explanation')).data,
        contains('arrived from Laptop while you were away and landed on top of another box'),
      );
      // Previous is off at the start.
      expect(t.widget<TextButton>(key('issues-previous')).onPressed, isNull);
      await t.tap(key('issues-next'));
      await t.pumpAndSettle();
      expect(count(t), '2 of 3');
      expect(find.text('Deleted on the other side'), findsOneWidget);
      await t.tap(key('issues-next'));
      await t.pumpAndSettle();
      expect(count(t), '3 of 3');
      expect(find.text('Conflicting changes'), findsOneWidget);
      expect(t.widget<TextButton>(key('issues-next')).onPressed, isNull);
      await t.tap(key('issues-previous'));
      await t.pumpAndSettle();
      expect(count(t), '2 of 3');
    });

    testWidgets('a settled issue moves on to the next; the last closes it', (t) async {
      final c = controllerOf([landedBox('a', y: 100), _conflicted('b', 'mine', 'theirs', y: 300)]);
      await pump(t, c);
      await t.tap(key('issue-leave'));
      await t.pumpAndSettle();
      expect(count(t), '1 of 1');
      expect(find.text('Conflicting changes'), findsOneWidget);
      await t.tap(key('conflict-keep-mine'));
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(key('issues-icon'), findsNothing);
    });

    testWidgets('Silence folds the issues into a red corner icon that reopens the first', (t) async {
      final c = controllerOf([landedBox('a', y: 100), _conflicted('b', 'mine', 'theirs', y: 300)]);
      await pump(t, c);
      await t.tap(key('issues-next'));
      await t.pumpAndSettle();
      await t.tap(key('issues-silence'));
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(key('issues-icon'), findsOneWidget);
      expect(key('issues-icon-count'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      final fills = t
          .widgetList<DecoratedBox>(find.descendant(of: key('issues-icon'), matching: find.byType(DecoratedBox)))
          .map((d) => (d.decoration as BoxDecoration).color);
      expect(fills, contains(notedThemeData(Brightness.light).colorScheme.error));
      expect(t.getSize(key('issues-icon')), const Size(34, 34));
      await t.tap(key('issues-icon'));
      await t.pumpAndSettle();
      expect(count(t), '1 of 2');
      expect(find.text('A box landed on another box'), findsOneWidget);
    });

    testWidgets('the Silence button\'s node has its label, tooltip and tap', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, controllerOf([landedBox('a'), _conflicted('b', 'mine', 'theirs', y: 300)]));
      expect(
        t.getSemantics(find.text('Silence')),
        isSemantics(label: 'Silence', tooltip: 'Take notes now. The issues stay until you settle them.', hasTapAction: true),
      );
      handle.dispose();
    });

    testWidgets('Esc silences, and silence is kept per page for the run', (t) async {
      final c = controllerOf([_conflicted('b', 'mine', 'theirs')]);
      final silence = IssueSilence();
      await pump(t, c, silence: silence);
      expect(dialog, findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(key('issues-icon'), findsOneWidget);
      expect(key('issues-icon-count'), findsNothing, reason: 'one issue: no count');
      expect(silence.isSilenced('p'), isTrue);
      // The page opened again in the same run doesn't show the sequence.
      await t.pumpWidget(const SizedBox());
      await pump(t, c, silence: silence);
      expect(dialog, findsNothing);
      expect(key('issues-icon'), findsOneWidget);
      // A new run (a new silence record) shows it again.
      await t.pumpWidget(const SizedBox());
      await pump(t, c, silence: IssueSilence());
      expect(dialog, findsOneWidget);
    });

    testWidgets('a warning in the box opens that box’s issue only', (t) async {
      final c = controllerOf([landedBox('a', y: 100), _conflicted('b', 'mine', 'theirs', y: 300)]);
      final silence = IssueSilence()..silence('p');
      await pump(t, c, silence: silence);
      expect(dialog, findsNothing);
      expect(key('issue-chip-a'), findsOneWidget);
      expect(key('issue-chip-b'), findsOneWidget);
      expect(key('landed-frame'), findsOneWidget);
      await t.tap(key('issue-chip-b'));
      await t.pumpAndSettle();
      expect(count(t), '1 of 1');
      expect(find.text('Conflicting changes'), findsOneWidget);
      expect(key('issues-next'), findsNothing);
      await t.tap(key('issues-silence'));
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(c.issues(), hasLength(2));
    });

    testWidgets('a read-only page shows no issues', (t) async {
      final c = controllerOf([_conflicted('b', 'mine', 'theirs')])..readOnly = true;
      await pump(t, c);
      expect(dialog, findsNothing);
      expect(key('issues-icon'), findsNothing);
      expect(key('issue-chip-b'), findsNothing);
    });
  });

  group('landed boxes', () {
    testWidgets('Place it closes the dialog with the box red and selected', (t) async {
      final c = controllerOf([landedBox('a')]);
      await pump(t, c);
      await t.tap(key('issue-place'));
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(c.selectedId, 'a');
      expect(key('landed-frame'), findsOneWidget);
      expect((t.widget<DecoratedBox>(key('landed-frame')).decoration as BoxDecoration).border, isNotNull);
      expect((c.page.node('a')! as BoxRecord).landed, isNotNull, reason: 'still marked until moved');
    });

    testWidgets('the first move clears the marker, as one undo step', (t) async {
      final c = controllerOf([landedBox('a')]);
      await pump(t, c);
      await t.tap(key('issue-place'));
      await t.pumpAndSettle();
      final before = (c.page.node('a')! as BoxRecord).bounds;
      c.beginGesture('a');
      c.updateGesture('a', Bounds(before.x + 300, before.y + 200, before.width, before.height));
      c.endGesture('a');
      await t.pumpAndSettle();
      expect((c.page.node('a')! as BoxRecord).landed, isNull);
      expect(key('landed-frame'), findsNothing);
      expect(key('issues-icon'), findsNothing);
      c.undo();
      final back = c.page.node('a')! as BoxRecord;
      expect(back.landed, isNotNull);
      expect(back.bounds, before);
      c.redo();
      expect((c.page.node('a')! as BoxRecord).landed, isNull);
    });

    testWidgets('Leave it here clears the marker; undo brings it back', (t) async {
      final c = controllerOf([landedBox('a')]);
      await pump(t, c);
      await t.tap(key('issue-leave'));
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect((c.page.node('a')! as BoxRecord).landed, isNull);
      c.undo();
      expect((c.page.node('a')! as BoxRecord).landed, isNotNull);
    });

    test('the marker survives a restart until the box is placed', () {
      final c = controllerOf([landedBox('a')]);
      NotedPage reopen() => readPage(writePage(c.page));
      expect(c.issues(), hasLength(1));
      expect(pageIssues(reopen(), canOpen: (_) => true).single.kind, PageIssueKind.landed);
      c.beginGesture('a');
      c.updateGesture('a', const Bounds(900, 900, 200, 60));
      c.endGesture('a');
      expect(pageIssues(reopen(), canOpen: (_) => true), isEmpty);
    });

    test('a move that changes nothing keeps the marker', () {
      final c = controllerOf([landedBox('a')]);
      c.beginGesture('a');
      c.endGesture('a');
      expect((c.page.node('a')! as BoxRecord).landed, isNotNull);
    });
  });

  group('conflict choices', () {
    Future<void> choose(WidgetTester t, String k) async {
      await t.tap(key(k));
      await t.pumpAndSettle();
    }

    testWidgets('both versions are shown side by side with their labels', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c);
      expect(find.descendant(of: key('conflict-mine'), matching: find.text('mine')), findsOneWidget);
      expect(find.descendant(of: key('conflict-theirs'), matching: find.text('theirs')), findsOneWidget);
      expect(find.textContaining('Laptop · saved'), findsOneWidget);
    });

    BoxConflict otherAt(String text, int at) =>
        BoxConflict.other(node: _box('a', text).toRaw(), at: at, device: 'Laptop');

    testWidgets('a repeated recorded version counts once', (t) async {
      final first = otherAt('theirs', 5);
      // The same entry recorded twice is one version: no "more versions" line.
      final c = controllerOf([_box('a', 'mine').withConflicts([first, first])]);
      await pump(t, c);
      expect(find.textContaining('more version'), findsNothing);
    });

    testWidgets('equal content saved at another time is another version, and stays', (t) async {
      final first = otherAt('theirs', 5);
      final c = controllerOf([
        _box('a', 'mine').withConflicts([first, otherAt('theirs', 9), first]),
      ]);
      await pump(t, c);
      expect(find.textContaining('1 more version recorded'), findsOneWidget);
      expect((c.page.node('a')! as BoxRecord).conflicts, hasLength(3));
    });

    testWidgets('keep this version, and undo', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c);
      await choose(t, 'conflict-keep-mine');
      final n = c.page.node('a')! as BoxRecord;
      expect(n.isConflicted, isFalse);
      expect(n.snapshotText, 'mine');
      expect(saved, isNotEmpty);
      c.undo();
      expect((c.page.node('a')! as BoxRecord).isConflicted, isTrue);
    });

    testWidgets('keep the other version, and undo', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c);
      await choose(t, 'conflict-keep-theirs');
      final n = c.page.node('a')! as BoxRecord;
      expect(n.snapshotText, 'theirs');
      expect(n.isConflicted, isFalse);
      expect(c.page.nodes, hasLength(1));
      c.undo();
      final back = c.page.node('a')! as BoxRecord;
      expect(back.snapshotText, 'mine');
      expect(back.isConflicted, isTrue);
    });

    testWidgets('place both adds the other as a new box beside it, one undo step', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c);
      await choose(t, 'conflict-place-both');
      expect(c.page.nodes, hasLength(2));
      final a = c.page.node('a')! as BoxRecord;
      final other = c.page.nodes.firstWhere((n) => n.id != 'a') as BoxRecord;
      expect(a.snapshotText, 'mine');
      expect(a.isConflicted, isFalse);
      expect(other.snapshotText, 'theirs');
      expect(other.isConflicted, isFalse);
      expect(other.bounds.x, greaterThanOrEqualTo(a.bounds.right));
      c.undo();
      expect(c.page.nodes, hasLength(1));
      expect((c.page.node('a')! as BoxRecord).isConflicted, isTrue);
      c.redo();
      expect(c.page.nodes, hasLength(2));
    });

    testWidgets('an encrypted box: says why, Place both is the primary button, no AI merge', (t) async {
      modules.register(const _Module('test.encrypted'));
      final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
      final merge = _FakeMerge();
      await pump(t, c, merge: merge);
      expect(
        t.widget<Text>(key('issue-explanation')).data,
        'Both versions are encrypted, so they can’t be shown or merged here. '
        'Place both to compare them unlocked, then delete the one you don’t want.',
      );
      expect(key('conflict-ask-ai'), findsNothing);
      expect(t.widget(key('conflict-place-both')), isA<FilledButton>());
      expect(t.widget(key('conflict-keep-mine')), isA<OutlinedButton>());
      expect(key('conflict-keep-theirs'), findsOneWidget);
      await choose(t, 'conflict-place-both');
      expect(c.page.nodes, hasLength(2));
    });

    group('an encrypted box asks to unlock before a version is kept (0020)', () {
      setUp(() => modules.register(const _Module('test.encrypted')));

      ConflictUnlock gate(
        Future<bool> Function(BoxRecord mine, BoxRecord? theirs, {required bool keepTheirs}) unlock, {
        String? blocker,
      }) => ConflictUnlock(
        blocker: (_) => blocker,
        unlock: (mine, theirs, {required keepTheirs}) async => await unlock(mine, theirs, keepTheirs: keepTheirs)
            ? ConflictUnlockResult.unlocked
            : ConflictUnlockResult.refused,
      );

      // A gate whose key opens the kept side, but whose content is damaged.
      ConflictUnlock damagedGate() => ConflictUnlock(
        blocker: (_) => null,
        unlock: (mine, theirs, {required keepTheirs}) async => ConflictUnlockResult.damaged,
      );

      for (final (button, version) in [
        ('conflict-keep-mine', 'This version'),
        ('conflict-keep-theirs', 'The other version'),
      ]) {
        testWidgets('$button of a damaged version settles nothing, says so, and Place both still settles', (t) async {
          final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
          await pump(t, c, unlock: damagedGate());
          final before = c.page;
          await choose(t, button);
          expect(identical(c.page, before), isTrue);
          expect(
            t.widget<Text>(key('conflict-keep-note')).data,
            '$version is damaged. Both versions are kept. Place both to settle this.',
          );
          await choose(t, 'conflict-place-both');
          expect(c.page.nodes, hasLength(2));
          expect(c.hasConflicts, isFalse);
        });
      }

      testWidgets('a damaged version over a node that is not a Noted box: kept, Place both not named', (t) async {
        final other = RawJson.encode({'id': 'a', 'type': 'group', 'x': 0, 'y': 0, 'width': 10, 'height': 10});
        final c = controllerOf([
          _box('a', 'Encrypted box', type: 'test.encrypted').withConflict(BoxConflict.other(node: other, at: 5)),
        ]);
        await pump(t, c, unlock: damagedGate());
        await choose(t, 'conflict-keep-mine');
        expect(c.hasConflicts, isTrue);
        expect(
          t.widget<Text>(key('conflict-keep-note')).data,
          'This version is damaged. Both versions are kept. If you need neither, delete the box from the page.',
        );
        expect(
          t.widget<Text>(key('issue-explanation')).data,
          'This box was changed on both sides. The other version isn’t a Noted box, so it can’t be shown, merged or placed here.',
        );
      });

      for (final (keyboard, text) in [(0.0, 1.0), (0.0, 2.0)]) {
        testWidgets('on a phone the damaged note is in sight without scrolling (keyboard $keyboard, text $text)', (t) async {
          final long = 'a line of the saved preview\n' * 20;
          final c = controllerOf([_conflicted('a', long, long, type: 'test.encrypted')]);
          await pump(t, c, unlock: damagedGate());
          t.view.physicalSize = const Size(390, 844);
          t.view.viewInsets = FakeViewPadding(bottom: keyboard);
          t.platformDispatcher.textScaleFactorTestValue = text;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          await t.pumpAndSettle();
          await t.ensureVisible(key('conflict-keep-mine'));
          await t.pumpAndSettle();
          await choose(t, 'conflict-keep-mine');
          expect(key('conflict-keep-note').hitTestable(at: const Alignment(-0.95, -0.95)), findsOneWidget);
          expect(t.getRect(key('conflict-keep-note')).top, lessThan(t.getRect(key('issues-silence')).top));
          expect(t.takeException(), isNull);
        });
      }

      testWidgets('the damaged note goes when another version replaces the box', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        await pump(t, c, unlock: damagedGate());
        await choose(t, 'conflict-keep-mine');
        expect(key('conflict-keep-note'), findsOneWidget);
        c.applyExternal(c.page.replaceNode(_conflicted('a', 'Encrypted box 2', 'Encrypted box', type: 'test.encrypted')));
        await t.pumpAndSettle();
        expect(c.hasConflicts, isTrue);
        expect(key('conflict-keep-note'), findsNothing);
      });

      testWidgets('Keep the box against a deletion keeps a damaged one: no version is dropped', (t) async {
        final c = controllerOf([
          _box('a', 'Encrypted box', type: 'test.encrypted').withConflict(BoxConflict.deleted(at: 5)),
        ]);
        await pump(t, c, unlock: damagedGate());
        await choose(t, 'conflict-keep-mine');
        expect(c.hasConflicts, isFalse);
        expect(c.page.node('a'), isNotNull);
      });

      testWidgets('a type the page disallows: the gate is never asked (no read), Keep is off with a reason', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        c.disallowedTypes = {'test.encrypted'};
        final asked = <String>[];
        await pump(
          t,
          c,
          disallowed: {'test.encrypted'},
          unlock: ConflictUnlock(
            blocker: (kept) {
              asked.add('blocker');
              return null;
            },
            unlock: (mine, theirs, {required keepTheirs}) async {
              asked.add('unlock');
              return ConflictUnlockResult.unlocked;
            },
          ),
        );
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-mine')).onPressed, isNull);
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-theirs')).onPressed, isNull);
        expect(asked, isEmpty);
        expect(c.hasConflicts, isTrue);
      });

      for (final entry in {'conflict-keep-mine': false, 'conflict-keep-theirs': true}.entries) {
        final button = entry.key;
        testWidgets('$button: unlock asked for that side; cancelled changes nothing; success settles', (t) async {
          final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
          final asked = <String>[];
          var answer = false;
          await pump(
            t,
            c,
            unlock: gate((mine, theirs, {required keepTheirs}) async {
              asked.add('${mine.id}/${theirs?.id}/$keepTheirs');
              return answer;
            }),
          );
          final before = c.page;
          saved.clear();
          await choose(t, button);
          expect(asked, ['a/a/${entry.value}']);
          expect(dialog, findsOneWidget);
          expect(c.hasConflicts, isTrue);
          expect(identical(c.page, before), isTrue);
          expect(saved, isEmpty);
          answer = true;
          await choose(t, button);
          expect(asked, hasLength(2));
          expect(c.hasConflicts, isFalse);
          expect(dialog, findsNothing);
        });
      }

      testWidgets('a throwing unlock settles nothing; Place both asks nothing', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        var asks = 0;
        await pump(
          t,
          c,
          unlock: gate((mine, theirs, {required keepTheirs}) async {
            asks++;
            throw StateError('key destroyed');
          }),
        );
        await choose(t, 'conflict-keep-mine');
        expect(c.hasConflicts, isTrue);
        expect(dialog, findsOneWidget);
        await choose(t, 'conflict-place-both');
        expect(asks, 1);
        expect(c.page.nodes, hasLength(2));
      });

      testWidgets('while the question is open Previous, Next, Place both and Keep are off', (t) async {
        final c = controllerOf([
          _conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted'),
          _conflicted('b', 'Encrypted box', 'Encrypted box', type: 'test.encrypted', y: 400),
        ]);
        final pending = Completer<bool>();
        await pump(t, c, unlock: gate((mine, theirs, {required keepTheirs}) => pending.future));
        await t.tap(key('conflict-keep-mine'));
        await t.pump();
        expect(t.widget<TextButton>(key('issues-next')).onPressed, isNull);
        expect(t.widget<ButtonStyleButton>(key('conflict-place-both')).onPressed, isNull);
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-mine')).onPressed, isNull);
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-theirs')).onPressed, isNull);
        pending.complete(false);
        await t.pumpAndSettle();
        expect(t.widget<TextButton>(key('issues-next')).onPressed, isNotNull);
      });

      testWidgets('the box changing (a new revision) during the question settles nothing and says so', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        final pending = Completer<bool>();
        await pump(t, c, unlock: gate((mine, theirs, {required keepTheirs}) => pending.future));
        await t.tap(key('conflict-keep-mine'));
        await t.pump();
        c.applyExternal(
          c.page.replaceNode(_conflicted('a', 'Encrypted box 2', 'Encrypted box', type: 'test.encrypted')),
        );
        pending.complete(true);
        await t.pumpAndSettle();
        expect(c.hasConflicts, isTrue);
        expect(t.widget<Text>(key('conflict-keep-note')).data, 'The box changed. Choose again.');
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-mine')).onPressed, isNotNull);
      });

      testWidgets('the box replaced under the same revision during the question settles nothing (storage R-2)', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        final pending = Completer<bool>();
        await pump(t, c, unlock: gate((mine, theirs, {required keepTheirs}) => pending.future));
        await t.tap(key('conflict-keep-mine'));
        await t.pump();
        final box = c.page.node('a')! as BoxRecord;
        final replaced = BoxRecord.create(
          id: 'a',
          typeId: 'test.encrypted',
          dataVersion: 1,
          bounds: box.bounds,
          data: RawJson.encode('Encrypted box, replaced'),
          snapshotText: 'Encrypted box',
          rev: box.rev!,
        ).withConflicts(box.conflicts);
        c.applyExternal(c.page.replaceNode(replaced));
        pending.complete(true);
        await t.pumpAndSettle();
        expect(c.hasConflicts, isTrue);
        expect((c.page.node('a')! as BoxRecord).data!.decode(), 'Encrypted box, replaced');
        expect(t.widget<Text>(key('conflict-keep-note')).data, 'The box changed. Choose again.');
      });

      testWidgets('a move during the question doesn\'t stop it settling', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        final pending = Completer<bool>();
        await pump(t, c, unlock: gate((mine, theirs, {required keepTheirs}) => pending.future));
        await t.tap(key('conflict-keep-mine'));
        await t.pump();
        c.requestBounds('a', const Bounds(110, 110, 200, 60));
        pending.complete(true);
        await t.pumpAndSettle();
        expect(c.hasConflicts, isFalse);
      });

      testWidgets('only the kept side is gated: a plain kept side asks nothing', (t) async {
        final plainMine = _box('a', 'plain').withConflict(
          BoxConflict.other(node: _box('a', 'Encrypted box', type: 'test.encrypted').toRaw(), at: 5, device: 'L'),
        );
        var asks = 0;
        final c = controllerOf([plainMine]);
        await pump(
          t,
          c,
          unlock: gate((mine, theirs, {required keepTheirs}) async {
            asks++;
            return false;
          }),
        );
        await choose(t, 'conflict-keep-mine');
        expect(asks, 0);
        expect(c.hasConflicts, isFalse);
        final plainTheirs = _box('b', 'Encrypted box', type: 'test.encrypted').withConflict(
          BoxConflict.other(node: _box('b', 'plain').toRaw(), at: 5, device: 'L'),
        );
        final c2 = controllerOf([plainTheirs]);
        await pump(
          t,
          c2,
          unlock: gate((mine, theirs, {required keepTheirs}) async {
            asks++;
            return false;
          }),
        );
        await choose(t, 'conflict-keep-theirs');
        expect(asks, 0);
        expect(c2.hasConflicts, isFalse);
      });

      testWidgets('a gate that can\'t apply disables both Keep buttons and says why', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        await pump(
          t,
          c,
          unlock: gate((mine, theirs, {required keepTheirs}) async => true, blocker: 'This device can’t open it.'),
        );
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-mine')).onPressed, isNull);
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-theirs')).onPressed, isNull);
        expect(t.widget<Text>(key('conflict-keep-blocked')).data, 'This device can’t open it.');
        expect(t.widget<ButtonStyleButton>(key('conflict-place-both')).onPressed, isNotNull);
      });

      testWidgets('no gate at all: both Keep buttons are off, with a reason; Place both stays', (t) async {
        final c = controllerOf([_conflicted('a', 'Encrypted box', 'Encrypted box', type: 'test.encrypted')]);
        await pump(t, c);
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-mine')).onPressed, isNull);
        expect(t.widget<ButtonStyleButton>(key('conflict-keep-theirs')).onPressed, isNull);
        expect(key('conflict-keep-blocked'), findsOneWidget);
        await choose(t, 'conflict-place-both');
        expect(c.page.nodes, hasLength(2));
      });

      testWidgets('deleted on the other side: Keep the box asks, Delete it does not', (t) async {
        final box = _box('a', 'Encrypted box', type: 'test.encrypted').withConflict(BoxConflict.deleted(at: 5));
        var asks = 0;
        final c = controllerOf([box]);
        await pump(
          t,
          c,
          unlock: gate((mine, theirs, {required keepTheirs}) async {
            asks++;
            return false;
          }),
        );
        await choose(t, 'conflict-keep-mine');
        expect(asks, 1);
        expect(c.hasConflicts, isTrue);
        await choose(t, 'conflict-delete');
        expect(asks, 1);
        expect(c.page.nodes, isEmpty);
      });

      testWidgets('a plain box asks nothing', (t) async {
        final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
        var asks = 0;
        await pump(
          t,
          c,
          unlock: gate((mine, theirs, {required keepTheirs}) async {
            asks++;
            return false;
          }),
        );
        await choose(t, 'conflict-keep-theirs');
        expect(asks, 0);
        expect(c.hasConflicts, isFalse);
      });
    });

    testWidgets('deleted on the other side: keep the box, or delete it, both undoable', (t) async {
      final c = controllerOf([_box('a', 'mine').withConflict(BoxConflict.deleted(at: 5))]);
      await pump(t, c);
      expect(key('conflict-place-both'), findsNothing);
      expect(key('conflict-keep-theirs'), findsNothing);
      expect(find.textContaining('The other side deleted this box'), findsOneWidget);
      await choose(t, 'conflict-keep-mine');
      expect(c.page.nodes, hasLength(1));
      expect(c.hasConflicts, isFalse);
      c.undo();
      expect(c.hasConflicts, isTrue);
      c.resolveDelete('a');
      expect(c.page.nodes, isEmpty);
      c.undo();
      expect(c.hasConflicts, isTrue);
    });

    testWidgets('delete it from the dialog', (t) async {
      final c = controllerOf([_box('a', 'mine').withConflict(BoxConflict.deleted(at: 5))]);
      await pump(t, c);
      await choose(t, 'conflict-delete');
      expect(c.page.nodes, isEmpty);
      c.undo();
      expect(c.page.nodes, hasLength(1));
    });

    VoidCallback pressed(WidgetTester t, String k) => t.widget<ButtonStyleButton>(key(k)).onPressed!;

    testWidgets('a copy merged after Delete it showed: the shown Delete it deletes nothing (storage R-2)', (t) async {
      final deletion = BoxConflict.deleted(at: 5);
      final c = controllerOf([_box('a', 'mine').withConflict(deletion)]);
      await pump(t, c);
      c.select('a');
      final delete = pressed(t, 'conflict-delete');
      // Another device's copy lands: its version is recorded after the deletion.
      final copy = BoxConflict.other(node: _box('a', 'copy').toRaw(), at: 7, device: 'Phone');
      c.applyExternal(c.page.replaceNode(_box('a', 'mine').withConflicts([deletion, copy])));
      final before = c.page;
      final couldUndo = c.canUndo;
      saved.clear();
      delete();
      await t.pumpAndSettle();
      expect(identical(c.page, before), isTrue);
      expect(c.canUndo, couldUndo);
      expect(c.selectedId, 'a');
      expect(saved, isEmpty);
      // The copy's version shows first, with no Delete it.
      expect(find.text('Conflicting changes'), findsOneWidget);
      expect(key('conflict-delete'), findsNothing);
      expect(find.descendant(of: key('conflict-theirs'), matching: find.text('copy')), findsOneWidget);
      await choose(t, 'conflict-keep-theirs');
      expect((c.page.node('a')! as BoxRecord).snapshotText, 'copy');
      // Then the deletion, which Delete it settles.
      expect(find.text('Deleted on the other side'), findsOneWidget);
      await choose(t, 'conflict-delete');
      expect(c.page.nodes, isEmpty);
      c.undo();
      expect((c.page.node('a')! as BoxRecord).conflicts, [deletion]);
    });

    testWidgets('a box replaced under the same revision before a choice settles nothing (storage R-2)', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c);
      final keepMine = pressed(t, 'conflict-keep-mine');
      final replaced = BoxRecord.create(
        id: 'a',
        typeId: 'test.text',
        dataVersion: 1,
        bounds: const Bounds(100, 100, 200, 60),
        data: RawJson.encode('replaced'),
        snapshotText: 'replaced',
        rev: 'r-a-mine',
      ).withConflicts((c.page.node('a')! as BoxRecord).conflicts);
      c.applyExternal(c.page.replaceNode(replaced));
      keepMine();
      await t.pumpAndSettle();
      expect(c.hasConflicts, isTrue);
      expect((c.page.node('a')! as BoxRecord).snapshotText, 'replaced');
      expect(t.widget<Text>(key('conflict-keep-note')).data, 'The box changed. Choose again.');
      await choose(t, 'conflict-keep-mine');
      expect(c.hasConflicts, isFalse);
      expect((c.page.node('a')! as BoxRecord).snapshotText, 'replaced');
    });

    testWidgets('a deletion recorded before a version: the version first; Place both; undo; reopening (storage R-2)', (t) async {
      final deletion = BoxConflict.deleted(at: 5);
      final copy = BoxConflict.other(node: _box('a', 'copy').toRaw(), at: 7, device: 'Phone');
      final c = controllerOf([_box('a', 'mine').withConflicts([deletion, copy])]);
      await pump(t, c);
      expect(find.text('Conflicting changes'), findsOneWidget);
      expect(key('conflict-delete'), findsNothing);
      await choose(t, 'conflict-place-both');
      expect(c.page.nodes, hasLength(2));
      expect((c.page.node('a')! as BoxRecord).conflicts, [deletion]);
      expect(find.text('Deleted on the other side'), findsOneWidget);
      // Reopened from the file, the same deletion shows next.
      final reopened = CanvasController(readPage(writePage(c.page)), modules);
      expect(reopened.issues().single.kind, PageIssueKind.deleteConflict);
      reopened.dispose();
      c.undo();
      expect(c.page.nodes, hasLength(1));
      expect((c.page.node('a')! as BoxRecord).conflicts, [deletion, copy]);
      expect(c.issues().single.conflict, copy);
      // The controller refuses a deletion that would drop the version.
      c.resolveDelete('a');
      c.resolveDelete('a', conflict: deletion);
      expect(c.page.nodes, hasLength(1));
    });

    testWidgets('two deletions: Keep the box settles the first, then Delete it shows (storage R-2)', (t) async {
      final first = BoxConflict.deleted(at: 5);
      final second = BoxConflict.deleted(at: 6);
      final c = controllerOf([_box('a', 'mine').withConflicts([first, second])]);
      await pump(t, c);
      expect(key('conflict-delete'), findsNothing);
      expect(find.textContaining('1 more version recorded'), findsOneWidget);
      await choose(t, 'conflict-keep-mine');
      expect((c.page.node('a')! as BoxRecord).conflicts, [second]);
      await choose(t, 'conflict-delete');
      expect(c.page.nodes, isEmpty);
    });

    testWidgets('a recorded entry this device can’t read: no Delete it, nothing dropped (storage R-2)', (t) async {
      final single = NotedPage.create(
        PageMeta.create(id: 'p', title: '', order: 0),
      ).insertNode(_box('a', 'mine').withConflict(BoxConflict.deleted(at: 5)));
      final text = writePage(single).replaceFirst('[{"deleted":true,"at":5}]', '[{"deleted":true,"at":5},{"future":1}]');
      final c = CanvasController(readPage(text), modules, onChanged: saved.add);
      await pump(t, c);
      expect(find.text('Deleted on the other side'), findsOneWidget);
      expect(key('conflict-delete'), findsNothing);
      expect(key('conflict-settle-blocked'), findsOneWidget);
      c.resolveDelete('a');
      expect(writePage(c.page), text);
    });

    for (final deleted in [true, false]) {
      testWidgets('a recorded entry this device can’t read: every choice is off and changes nothing'
          '${deleted ? ' (deletion)' : ' (version)'} (storage R-2, invariant 2)', (t) async {
        final first = deleted
            ? BoxConflict.deleted(at: 5)
            : BoxConflict.other(node: _box('a', 'theirs').toRaw(), at: 5, device: 'Laptop');
        final single = NotedPage.create(
          PageMeta.create(id: 'p', title: '', order: 0),
        ).insertNode(_box('a', 'mine').withConflict(first));
        final recorded = '[${first.raw.text}]';
        final text = writePage(single).replaceFirst(recorded, '[${first.raw.text},{"future":1}]');
        expect(text, isNot(writePage(single)));
        final c = CanvasController(readPage(text), modules, onChanged: saved.add);
        await pump(t, c);
        for (final k in ['conflict-keep-mine', 'conflict-keep-theirs', 'conflict-place-both', 'conflict-delete']) {
          final button = key(k);
          if (button.evaluate().isEmpty) continue;
          expect(t.widget<ButtonStyleButton>(button).onPressed, isNull, reason: k);
        }
        expect(
          t.widget<Text>(key('conflict-settle-blocked')).data,
          'A recorded version here can’t be read on this device, so it can’t be settled here. '
          'Open it on a device with a newer Noted.',
        );
        saved.clear();
        final couldUndo = c.canUndo;
        final choices = <String, void Function()>{
          'resolveKeepMine': () => c.resolveKeepMine('a'),
          'resolveKeepMine with the record': () => c.resolveKeepMine('a', conflict: first),
          'resolveKeepTheirs': () => c.resolveKeepTheirs('a'),
          'resolveKeepBoth': () => c.resolveKeepBoth('a'),
          'resolveDelete': () => c.resolveDelete('a'),
        };
        for (final MapEntry(key: name, value: choose) in choices.entries) {
          choose();
          expect(writePage(c.page), text, reason: name);
        }
        expect(c.canUndo, couldUndo);
        expect(saved, isEmpty);
      });
    }

    Future<String> explain(WidgetTester t, BoxRecord box, {String Function(String)? edit}) async {
      final page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box);
      final text = edit == null ? writePage(page) : edit(writePage(page));
      if (edit != null) expect(text, contains('"future"'));
      await t.pumpWidget(const SizedBox());
      await pump(t, CanvasController(readPage(text), modules, onChanged: saved.add));
      return t.widget<Text>(key('issue-explanation')).data!;
    }

    String unreadable(String text, BoxConflict first) =>
        text.replaceFirst('[${first.raw.text}]', '[${first.raw.text},{"future":1}]');
    final other = BoxConflict.other(node: _box('a', 'theirs').toRaw(), at: 5, device: 'Laptop');

    testWidgets('two deletion records: the explanation doesn’t offer Delete it (discovery D-5)', (t) async {
      final why = await explain(t, _box('a', 'mine').withConflicts([BoxConflict.deleted(at: 5), BoxConflict.deleted(at: 6)]));
      expect(key('conflict-delete'), findsNothing);
      expect(why, isNot(contains('delete it too')));
      expect(why, contains('Keep'));
    });

    testWidgets('an unreadable entry: the explanation offers nothing (discovery D-5)', (t) async {
      final d1 = BoxConflict.deleted(at: 5);
      var why = await explain(t, _box('a', 'mine').withConflict(d1), edit: (s) => unreadable(s, d1));
      expect(why, isNot(contains('Keep')));
      expect(why, isNot(contains('delete it')));
      why = await explain(t, _box('a', 'mine').withConflict(other), edit: (s) => unreadable(s, other));
      expect(why, isNot(contains('Choose')));
      expect(why, isNot(contains('keep both')));
    });

    testWidgets('a sealed box whose Place both is off doesn’t point to it (discovery D-5)', (t) async {
      final mine = _box('a', 'mine');
      final sealed = mine.withSeal(BoxSeal(rev: mine.rev!, at: 5, by: 'steward')).withConflict(other);
      await explain(t, sealed);
      expect(key('conflict-keep-theirs-sealed'), findsOneWidget);
      await explain(t, sealed, edit: (s) => unreadable(s, other));
      expect(t.widget<ButtonStyleButton>(key('conflict-place-both')).onPressed, isNull);
      expect(key('conflict-keep-theirs-sealed'), findsNothing);
    });

    testWidgets('a deletion record that also carries a version: every choice is off and changes nothing '
        '(discovery D-1)', (t) async {
      final entry = '{"deleted":true,"node":${_box('a', 'unseen').toRaw().text},"at":5}';
      final odd = BoxConflict.tryRead(RawJson.trusted(entry))!;
      final single = NotedPage.create(
        PageMeta.create(id: 'p', title: '', order: 0),
      ).insertNode(_box('a', 'mine').withConflict(odd));
      final text = writePage(single);
      expect(text, contains('[$entry]'));
      final c = CanvasController(readPage(text), modules, onChanged: saved.add);
      await pump(t, c);
      expect(key('conflict-delete'), findsNothing);
      expect(t.widget<ButtonStyleButton>(key('conflict-keep-mine')).onPressed, isNull);
      expect(key('conflict-settle-blocked'), findsOneWidget);
      saved.clear();
      c.resolveKeepMine('a');
      c.resolveKeepMine('a', conflict: odd);
      c.resolveDelete('a');
      expect(writePage(c.page), text);
      expect(saved, isEmpty);
    });

    group('a box this device can’t open', () {
      BoxRecord unknownMine() => _box('u', 'mine', type: 'future.thing');
      BoxRecord unknownTheirs() => _box('u', 'theirs', type: 'future.thing').withBounds(const Bounds(400, 100, 200, 60));
      BoxRecord conflictedUnknown() =>
          unknownMine().withConflict(BoxConflict.other(node: unknownTheirs().toRaw(), at: 5, device: 'Laptop'));

      testWidgets('is settled from snapshots, with no AI option', (t) async {
        final c = controllerOf([conflictedUnknown()]);
        final merge = _FakeMerge();
        await pump(t, c, merge: merge);
        expect(find.text('Conflicting changes in a box this device can’t open'), findsOneWidget);
        expect(key('conflict-ask-ai'), findsNothing);
        expect(find.descendant(of: key('conflict-theirs'), matching: find.text('theirs')), findsOneWidget);
        expect(key('conflict-keep-mine'), findsOneWidget);
        expect(key('conflict-keep-theirs'), findsOneWidget);
        expect(key('conflict-place-both'), findsOneWidget);
      });

      testWidgets('keep this version leaves the box byte for byte', (t) async {
        final c = controllerOf([conflictedUnknown()]);
        await pump(t, c);
        await choose(t, 'conflict-keep-mine');
        expect((c.page.node('u')! as BoxRecord).toRaw(), unknownMine().toRaw());
      });

      testWidgets('keep the other version takes its data byte for byte', (t) async {
        final c = controllerOf([conflictedUnknown()]);
        await pump(t, c);
        await choose(t, 'conflict-keep-theirs');
        final n = c.page.node('u')! as BoxRecord;
        expect(n.data?.text, unknownTheirs().data?.text);
        expect(n.snapshotText, 'theirs');
        expect(n.typeId, 'future.thing');
        c.undo();
        expect((c.page.node('u')! as BoxRecord).isConflicted, isTrue);
      });

      testWidgets('place both copies the other version byte for byte', (t) async {
        final c = controllerOf([conflictedUnknown()]);
        await pump(t, c);
        await choose(t, 'conflict-place-both');
        expect(c.page.nodes, hasLength(2));
        final added = c.page.nodes.firstWhere((n) => n.id != 'u') as BoxRecord;
        expect(added.data?.text, unknownTheirs().data?.text);
        expect(added.typeId, 'future.thing');
        expect((c.page.node('u')! as BoxRecord).data?.text, unknownMine().data?.text);
        c.undo();
        expect(c.page.nodes, hasLength(1));
      });

      group('of a supported type saved at a newer data version', () {
        BoxRecord newer(String text, {double x = 100}) => BoxRecord.create(
          id: 'n',
          typeId: 'test.text',
          dataVersion: 2,
          bounds: Bounds(x, 100, 200, 60),
          data: RawJson.encode(text),
          snapshotText: text,
          rev: 'r-n-$text',
        );
        BoxRecord conflictedNewer() =>
            newer('mine').withConflict(BoxConflict.other(node: newer('theirs', x: 400).toRaw(), at: 5, device: 'Laptop'));

        testWidgets('is settled from snapshots, never decoded, with no AI option', (t) async {
          final c = controllerOf([conflictedNewer()]);
          await pump(t, c, merge: _FakeMerge());
          expect(find.text('Conflicting changes in a box this device can’t open'), findsOneWidget);
          expect(key('conflict-ask-ai'), findsNothing);
          expect(_decodes, 0);
        });

        testWidgets('a recorded other version that is newer is also unreadable, with no AI option', (t) async {
          final box = _box('n', 'mine').withConflict(BoxConflict.other(node: newer('theirs', x: 400).toRaw(), at: 5, device: 'Laptop'));
          final c = controllerOf([box]);
          await pump(t, c, merge: _FakeMerge());
          expect(find.text('Conflicting changes in a box this device can’t open'), findsOneWidget);
          expect(find.textContaining('This box was changed on both sides. The versions below are the saved previews.'), findsOneWidget);
          expect(key('conflict-ask-ai'), findsNothing);
        });

        testWidgets('keep this version leaves the data byte for byte', (t) async {
          final c = controllerOf([conflictedNewer()]);
          await pump(t, c);
          await choose(t, 'conflict-keep-mine');
          expect((c.page.node('n')! as BoxRecord).toRaw(), newer('mine').toRaw());
          expect(_decodes, 0);
        });

        testWidgets('keep the other version takes its data byte for byte', (t) async {
          final c = controllerOf([conflictedNewer()]);
          await pump(t, c);
          await choose(t, 'conflict-keep-theirs');
          final n = c.page.node('n')! as BoxRecord;
          expect(n.data?.text, newer('theirs').data?.text);
          expect(n.dataVersion, 2);
          expect(_decodes, 0);
        });

        testWidgets('place both copies the other version byte for byte', (t) async {
          final c = controllerOf([conflictedNewer()]);
          await pump(t, c);
          await choose(t, 'conflict-place-both');
          expect(c.page.nodes, hasLength(2));
          final added = c.page.nodes.firstWhere((x) => x.id != 'n') as BoxRecord;
          expect(added.data?.text, newer('theirs').data?.text);
          expect(added.dataVersion, 2);
          expect(_decodes, 0);
        });
      });
    });
  });

  group('the page AI', () {
    testWidgets('the option is hidden without a PageAiMerge, or when it is not available', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c);
      expect(key('conflict-ask-ai'), findsNothing);
      final merge = _FakeMerge()..isAvailable = false;
      await t.pumpWidget(const SizedBox());
      await pump(t, controllerOf([_conflicted('a', 'mine', 'theirs')]), merge: merge);
      expect(dialog, findsOneWidget);
      expect(key('conflict-ask-ai'), findsNothing);
    });

    testWidgets('the option is shown when available, and only for a conflict', (t) async {
      final merge = _FakeMerge();
      await pump(t, controllerOf([_conflicted('a', 'mine', 'theirs')]), merge: merge);
      expect(key('conflict-ask-ai'), findsOneWidget);
      expect(find.text('Ask the page AI to merge'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await pump(
        t,
        controllerOf([_box('a', 'mine').withConflict(BoxConflict.deleted(at: 5))]),
        merge: merge,
      );
      expect(key('conflict-ask-ai'), findsNothing);
    });

    testWidgets('waiting shows progress; choosing something else cancels the request', (t) async {
      final merge = _FakeMerge();
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c, merge: merge);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      expect(merge.asked, ['a']);
      expect(key('conflict-ask-ai'), findsNothing);
      expect(key('conflict-ai-waiting'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // Other choices stay available while waiting.
      await t.tap(key('conflict-keep-theirs'));
      await t.pump(const Duration(milliseconds: 400));
      expect(merge.cancelled, ['a']);
      expect((c.page.node('a')! as BoxRecord).snapshotText, 'theirs');
      // A late proposal changes nothing.
      merge.pending!.complete(AiMergeProposal(markdown: 'late', data: 'late', dataVersion: 1, source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs'))));
      await t.pumpAndSettle();
      expect((c.page.node('a')! as BoxRecord).snapshotText, 'theirs');
    });

    testWidgets('a proposal is shown beside both versions and applied only on request, one undo step', (t) async {
      final merge = _FakeMerge();
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c, merge: merge);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      merge.pending!.complete(AiMergeProposal(markdown: 'merged text', data: 'merged', dataVersion: 1, source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs')), by: 'Claude'));
      await t.pumpAndSettle();
      expect(find.descendant(of: key('conflict-ai-proposal'), matching: find.text('merged text')), findsOneWidget);
      expect(key('conflict-mine'), findsOneWidget);
      expect(key('conflict-theirs'), findsOneWidget);
      expect(find.textContaining('Proposed by Claude'), findsOneWidget);
      // Nothing changed yet.
      expect((c.page.node('a')! as BoxRecord).snapshotText, 'mine');
      expect(c.page.node('a')!.toRaw(), _conflicted('a', 'mine', 'theirs').toRaw());
      expect(find.text('Use the AI’s merge'), findsOneWidget);
      await t.tap(key('conflict-use-ai'));
      await t.pumpAndSettle();
      final n = c.page.node('a')! as BoxRecord;
      expect(n.snapshotText, 'merged');
      expect(n.isConflicted, isFalse);
      expect(dialog, findsNothing);
      c.undo();
      final back = c.page.node('a')! as BoxRecord;
      expect(back.snapshotText, 'mine');
      expect(back.isConflicted, isTrue);
      expect(merge.cancelled, isEmpty);
    });

    testWidgets('discarding a proposal changes nothing; an AI error is explained', (t) async {
      final merge = _FakeMerge();
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c, merge: merge);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      merge.pending!.complete(AiMergeProposal(markdown: 'm', data: 'm', dataVersion: 1, source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs'))));
      await t.pumpAndSettle();
      await t.tap(key('conflict-discard-ai'));
      await t.pumpAndSettle();
      expect(key('conflict-ai-proposal'), findsNothing);
      expect(key('conflict-ask-ai'), findsOneWidget);
      expect((c.page.node('a')! as BoxRecord).isConflicted, isTrue);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      merge.pending!.completeError(StateError('declined'));
      await t.pumpAndSettle();
      expect(key('conflict-ai-error'), findsOneWidget);
      expect(key('conflict-ask-ai'), findsOneWidget);
    });

    testWidgets('navigating away or silencing cancels a pending request', (t) async {
      final merge = _FakeMerge();
      final c = controllerOf([_conflicted('a', 'mine', 'theirs'), landedBox('l', y: 400)]);
      await pump(t, c, merge: merge);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      await t.tap(key('issues-silence'));
      await t.pumpAndSettle();
      expect(merge.cancelled, ['a']);
    });

    testWidgets('a proposal for one recorded version is never usable for the next one', (t) async {
      final merge = _FakeMerge();
      final second = BoxConflict.other(node: _box('a', 'third').toRaw(), at: 9, device: 'Phone');
      final c = controllerOf([_conflicted('a', 'mine', 'theirs').withConflict(second)]);
      await pump(t, c, merge: merge);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      merge.pending!.complete(AiMergeProposal(markdown: 'merged', data: 'merged', dataVersion: 1, source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs'))));
      await t.pumpAndSettle();
      await t.tap(key('conflict-use-ai'));
      await t.pumpAndSettle();
      // The first record is settled; the box's second conflict shows next,
      // with no proposal carried over.
      expect(dialog, findsOneWidget);
      expect((c.page.node('a')! as BoxRecord).conflicts, [second]);
      expect(key('conflict-ai-proposal'), findsNothing);
      expect(key('conflict-use-ai'), findsNothing);
      expect(key('conflict-ask-ai'), findsOneWidget);
      expect(find.textContaining('Phone'), findsWidgets);
    });

    group('a proposal is checked again when it is accepted', () {
      const changed = 'This box changed on another device. Choose a version instead.';

      BoxRecord v2(String id, String text) => BoxRecord.create(
        id: id,
        typeId: 'test.text',
        dataVersion: 2,
        bounds: const Bounds(100, 100, 200, 60),
        data: RawJson.encode(text),
        snapshotText: text,
        rev: 'r-$id-$text-v2',
      );

      Future<CanvasController> proposed(WidgetTester t) async {
        final merge = _FakeMerge();
        final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
        await pump(t, c, merge: merge);
        await t.tap(key('conflict-ask-ai'));
        await t.pump();
        merge.pending!.complete(AiMergeProposal(markdown: 'merged', data: 'merged', dataVersion: 1, source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs'))));
        await t.pumpAndSettle();
        return c;
      }

      void expectUntouched(CanvasController c, BoxRecord expected) {
        final n = c.page.node('a')! as BoxRecord;
        expect(n.toRaw(), expected.toRaw());
        expect(n.data!.text, expected.data!.text);
        expect(n.dataVersion, expected.dataVersion);
        expect(n.conflicts, expected.conflicts);
        expect(c.canUndo, isFalse);
        expect(find.text(changed), findsOneWidget);
        expect(key('conflict-use-ai'), findsNothing);
      }

      testWidgets('the box was replaced by a newer data version, same conflict record', (t) async {
        final c = await proposed(t);
        final newer = v2('a', 'newer').withConflicts((c.page.node('a')! as BoxRecord).conflicts);
        c.applyExternal(c.page.replaceNode(newer));
        await t.pumpAndSettle();
        // The box now counts as one this device can't open: the proposal is
        // gone and the dialog says why.
        expect(key('conflict-use-ai'), findsNothing);
        expectUntouched(c, newer);
      });

      testWidgets('accepted before the dialog has rebuilt after the replacement', (t) async {
        final c = await proposed(t);
        final newer = v2('a', 'newer').withConflicts((c.page.node('a')! as BoxRecord).conflicts);
        c.applyExternal(c.page.replaceNode(newer));
        await t.tap(key('conflict-use-ai'));
        await t.pumpAndSettle();
        expectUntouched(c, newer);
      });

      testWidgets('the box got an ordinary edit from another device, same conflict record', (t) async {
        final c = await proposed(t);
        final edited = BoxRecord.create(
          id: 'a',
          typeId: 'test.text',
          dataVersion: 1,
          bounds: const Bounds(100, 100, 200, 60),
          data: RawJson.encode('mine, edited elsewhere'),
          snapshotText: 'mine, edited elsewhere',
          rev: 'r-a-edited',
        ).withConflicts((c.page.node('a')! as BoxRecord).conflicts);
        c.applyExternal(c.page.replaceNode(edited));
        await t.pumpAndSettle();
        // Dropped on the rebuild, before anything can be tapped.
        expectUntouched(c, edited);
      });

      testWidgets('the same edit, accepted before the dialog has rebuilt', (t) async {
        final c = await proposed(t);
        final edited = BoxRecord.create(
          id: 'a',
          typeId: 'test.text',
          dataVersion: 1,
          bounds: const Bounds(100, 100, 200, 60),
          data: RawJson.encode('mine, edited elsewhere'),
          snapshotText: 'mine, edited elsewhere',
          rev: 'r-a-edited',
        ).withConflicts((c.page.node('a')! as BoxRecord).conflicts);
        c.applyExternal(c.page.replaceNode(edited));
        await t.tap(key('conflict-use-ai'));
        await t.pumpAndSettle();
        expectUntouched(c, edited);
      });

      // The box as proposed on, but with [snapshot] and [type] changed and
      // everything else (rev, payload, data version, record) kept.
      BoxRecord sameButFor(CanvasController c, {String snapshot = 'mine', String type = 'test.text'}) => BoxRecord.create(
        id: 'a',
        typeId: type,
        dataVersion: 1,
        bounds: const Bounds(100, 100, 200, 60),
        data: RawJson.encode('mine'),
        snapshotText: snapshot,
        rev: 'r-a-mine',
      ).withConflicts((c.page.node('a')! as BoxRecord).conflicts);

      testWidgets('only the snapshot text changed: refused, bytes unchanged', (t) async {
        final c = await proposed(t);
        final changedSnapshot = sameButFor(c, snapshot: 'mine, snapshot differs');
        c.applyExternal(c.page.replaceNode(changedSnapshot));
        await t.tap(key('conflict-use-ai'));
        await t.pumpAndSettle();
        expectUntouched(c, changedSnapshot);
      });

      testWidgets('the box type changed, everything else kept: refused without a type error', (t) async {
        modules.register(const _Module('test.other'));
        final c = await proposed(t);
        final retyped = sameButFor(c, type: 'test.other');
        c.applyExternal(c.page.replaceNode(retyped));
        await t.tap(key('conflict-use-ai'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expectUntouched(c, retyped);
        expect((c.page.node('a')! as BoxRecord).typeId, 'test.other');
      });

      testWidgets('a proposal on show is dropped, with the changed text, when the box changes under the same issue', (t) async {
        final c = await proposed(t);
        c.applyExternal(c.page.replaceNode(sameButFor(c, snapshot: 'mine, snapshot differs')));
        await t.pumpAndSettle();
        expect(key('conflict-use-ai'), findsNothing);
        expect(find.text(changed), findsOneWidget);
      });

      testWidgets('the recorded version left the box: the stale proposal is refused with the changed text', (t) async {
        final c = await proposed(t);
        final box = c.page.node('a')! as BoxRecord;
        final other = BoxConflict.other(node: _box('a', 'third').toRaw(), at: 9, device: 'Phone');
        final replaced = box.withConflicts([other]);
        c.applyExternal(c.page.replaceNode(replaced));
        await t.tap(key('conflict-use-ai'));
        await t.pumpAndSettle();
        expect(c.page.node('a')!.toRaw(), replaced.toRaw());
        expect(c.canUndo, isFalse);
        expect(find.text(changed), findsOneWidget);
      });

      test('a same-version edit of the recorded version: refused even without naming the record', () {
        final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
        final source = MergeSource.ofConflicted(c.page.node('a')! as BoxRecord);
        final box = c.page.node('a')! as BoxRecord;
        final edited = BoxConflict.other(node: _box('a', 'theirs, edited').toRaw(), at: 5, device: 'Laptop');
        c.applyExternal(c.page.replaceNode(box.withConflicts([edited])));
        final before = c.page.node('a')!.toRaw();
        expect(c.resolveWithData('a', 'merged', source: source), isFalse);
        expect(c.resolveWithData('a', 'merged', source: source, conflict: null), isFalse);
        expect(c.page.node('a')!.toRaw(), before);
        expect(c.canUndo, isFalse);
      });

      testWidgets('the module was switched off: refused with the generic message, not the changed one', (t) async {
        modules = ModuleRegistry()..register(const _Module(), isDefault: true);
        final c = await proposed(t);
        final before = c.page.node('a')!.toRaw();
        modules.setEnabled('test.text', false);
        await t.tap(key('conflict-use-ai'));
        await t.pumpAndSettle();
        expect(c.page.node('a')!.toRaw(), before);
        expect(c.canUndo, isFalse);
        expect(find.text(changed), findsNothing);
        expect(find.text("The AI's merge could not be used. Choose a version instead."), findsOneWidget);
      });

      test('the module was switched off: resolveWithData refuses', () {
        modules = ModuleRegistry()..register(const _Module(), isDefault: true);
        final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
        final source = MergeSource.ofConflicted(c.page.node('a')! as BoxRecord);
        final before = c.page.node('a')!.toRaw();
        modules.setEnabled('test.text', false);
        expect(c.resolveWithData('a', 'merged', source: source), isFalse);
        expect(c.sourceUnchanged('a', source: source), isTrue);
        expect(c.page.node('a')!.toRaw(), before);
        modules.setEnabled('test.text', true);
        expect(c.resolveWithData('a', 'merged', source: source), isTrue);
      });

      test('the recorded other version changed its data version', () {
        final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
        final box = c.page.node('a')! as BoxRecord;
        final first = box.conflicts.first;
        final other = BoxConflict.other(node: v2('a', 'theirs').toRaw(), at: 5, device: 'Laptop');
        c.applyExternal(c.page.replaceNode(box.withConflicts([other])));
        final before = c.page.node('a')!.toRaw();
        expect(c.resolveWithData('a', 'merged', source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs')), conflict: first), isFalse);
        expect(c.resolveWithData('a', 'merged', source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs'))), isFalse);
        expect(c.page.node('a')!.toRaw(), before);
        expect(c.canUndo, isFalse);
      });

      test('the type was switched off or disallowed', () {
        final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
        final before = c.page.node('a')!.toRaw();
        c.disallowedTypes = {'test.text'};
        expect(c.resolveWithData('a', 'merged', source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs'))), isFalse);
        expect(c.page.node('a')!.toRaw(), before);
        expect(c.canUndo, isFalse);
        c.disallowedTypes = const {};
        expect(c.resolveWithData('a', 'merged', source: MergeSource.ofConflicted(_conflicted('a', 'mine', 'theirs'))), isTrue);
      });
    });

    testWidgets('the dialog closes, withdrawing the request, when the page turns read-only', (t) async {
      final merge = _FakeMerge();
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c, merge: merge);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      c.readOnly = true;
      await t.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 2));
      expect(dialog, findsNothing);
      expect(merge.cancelled, ['a']);
      expect(key('issues-icon'), findsNothing);
    });

    testWidgets('the dialog closes, withdrawing the request, when the canvas goes away', (t) async {
      final merge = _FakeMerge();
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c, merge: merge);
      await t.tap(key('conflict-ask-ai'));
      await t.pump();
      await t.pumpWidget(const MaterialApp(home: SizedBox()));
      await t.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 2));
      expect(dialog, findsNothing);
      expect(merge.cancelled, ['a']);
    });
  });

  group('other cases', () {
    testWidgets('an unreadable box the other side deleted: keep or delete from the dialog', (t) async {
      final c = controllerOf([_box('u', 'mine', type: 'future.thing').withConflict(BoxConflict.deleted(at: 5))]);
      await pump(t, c);
      expect(find.text('Deleted on the other side'), findsOneWidget);
      expect(key('conflict-place-both'), findsNothing);
      await t.tap(key('conflict-delete'));
      await t.pumpAndSettle();
      expect(c.page.nodes, isEmpty);
      c.undo();
      final back = c.page.node('u')! as BoxRecord;
      expect(back.toRaw(), _box('u', 'mine', type: 'future.thing').withConflict(BoxConflict.deleted(at: 5)).toRaw());
    });

    testWidgets('a conflict arriving while editing shows the icon and chip, no dialog, and keeps the focus', (t) async {
      final c = controllerOf([_box('a', 'mine')]);
      await pump(t, c);
      c.setEditing('a', true);
      expect(c.editingId, 'a');
      c.applyExternal(c.page.replaceNode(_conflicted('a', 'mine', 'theirs')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(dialog, findsNothing);
      expect(key('issues-icon'), findsOneWidget);
      expect(key('issue-chip-a'), findsOneWidget);
      expect(c.editingId, 'a');
    });

    testWidgets('F8 reopens the sequence after Silence', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.f8);
      await t.pumpAndSettle();
      expect(dialog, findsOneWidget);
    });

    testWidgets('the icon and chips are focusable buttons that Enter activates', (t) async {
      final c = controllerOf([_conflicted('a', 'mine', 'theirs')]);
      await pump(t, c, silence: IssueSilence()..silence('p'));
      final handle = t.ensureSemantics();
      expect(
        t.getSemantics(key('issues-icon')),
        matchesSemantics(
          label: '1 issue on this page. Open it.',
          isButton: true,
          hasTapAction: true,
          isFocusable: true,
        ),
      );
      handle.dispose();
      // The activate action (Enter, Space) opens the sequence.
      Actions.invoke(
        t.element(find.descendant(of: key('issues-icon'), matching: find.byType(GestureDetector))),
        const ActivateIntent(),
      );
      await t.pumpAndSettle();
      expect(dialog, findsOneWidget);
    });

    test('moving a landed box, typing, then undo puts it back and keeps the text', () {
      final c = controllerOf([landedBox('a')]);
      final start = (c.page.node('a')! as BoxRecord).bounds;
      c.beginGesture('a');
      c.updateGesture('a', Bounds(start.x + 300, start.y + 200, start.width, start.height));
      c.endGesture('a');
      expect((c.page.node('a')! as BoxRecord).landed, isNull);
      c.commit('a', 'typed after the move');
      c.undo();
      final back = c.page.node('a')! as BoxRecord;
      expect(back.bounds, start);
      expect(back.landed, isNotNull);
      expect(back.snapshotText, 'typed after the move');
    });

    test('Leave it here, typing, then undo restores the marker and keeps the text', () {
      final c = controllerOf([landedBox('a')]);
      c.leaveLanded('a');
      c.commit('a', 'typed');
      c.undo();
      final back = c.page.node('a')! as BoxRecord;
      expect(back.landed, isNotNull);
      expect(back.snapshotText, 'typed');
    });
  });
}
