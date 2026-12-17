// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// BinderStore.update with stillAllowed (the steward's authorization asked
// again at the binder publish, 0229) and the check that the binder file still
// holds a copy's tracker proposals (design 2026-12-13-02, revision 2).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

TrackerProposal record(String id) => TrackerProposal.filed(
  id: id,
  page: 'pg',
  box: 'bx',
  by: const TrackerProposalBy(steward: 's', code: 'c', label: 'L'),
  at: 1,
  reason: 'r',
  ops: [
    {'op': 'addItem', 'id': 'n$id', 'title': 'T'},
  ],
);

void main() {
  late Directory dir;
  late BinderStore store;
  late Binder original;

  File binderFile() => File('${dir.path}/$binderFileName');
  List<String> names() => [for (final e in dir.listSync()) e.path.split(RegExp(r'[\\/]')).last]..sort();

  BinderDelta title(String t) => BinderDelta(binderId: original.id, kind: BinderDeltaKind.cover, apply: (b) => b.withTitle(t));

  BinderDelta file(TrackerProposal p) => BinderDelta(
    binderId: original.id,
    kind: BinderDeltaKind.setting,
    apply: (b) => b.withTrackerProposals([...?b.trackerProposalEntries, TrackerProposalEntry.of(p)]),
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_binder_denied');
    store = BinderStore(dir, retryDelay: Duration.zero);
    original = Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first);
    expect(await store.create(original), BinderCreated.created);
  });
  tearDown(() async => dir.delete(recursive: true));

  group('stillAllowed', () {
    test('says no at the publish: denied, nothing written, no retry, the file as it was', () async {
      final before = binderFile().readAsBytesSync();
      var asked = 0, tries = 0;
      final r = await store.update(
        title('New'),
        stillAllowed: () {
          asked++;
          return false;
        },
        beforeMoveAside: () => tries++,
      );
      expect(r, isA<BinderRefused>());
      expect((r as BinderRefused).kind, BinderRefusal.denied);
      expect(asked, 1);
      expect(tries, 1, reason: 'not tried again');
      expect(binderFile().readAsBytesSync(), before);
      expect(r.kept, isEmpty);
      expect(names().where((n) => n.contains('.cas-')), isEmpty);
    });

    test('a steward\'s filing whose code is withdrawn while the write waits is denied, and the record is not stored', () async {
      var allowed = true;
      final r = await store.update(
        file(record('p1')),
        stillAllowed: () => allowed,
        beforeMoveAside: () => allowed = false,
      );
      expect((r as BinderRefused).kind, BinderRefusal.denied);
      expect(Binder.parse(binderFile().readAsStringSync()).hasTrackerProposals, isFalse);
    });

    test('says yes: the change lands; without the argument nothing changes', () async {
      final r = await store.update(file(record('p1')), stillAllowed: () => true);
      expect(r, isA<BinderUpdated>());
      expect(Binder.parse(binderFile().readAsStringSync()).trackerProposals.map((p) => p.id), ['p1']);
      expect(await store.update(title('Other')), isA<BinderUpdated>());
    });

    test('removeTemps keeps a temp holding a record the binder file lacks, unless the delta filed it', () async {
      final d = file(record('p1'));
      final r = await store.update(d, stillAllowed: () => false);
      expect((r as BinderRefused).kind, BinderRefusal.denied);
      expect(d.temps, isNotEmpty, reason: 'the temp of the refused change is still there');
      var kept = await store.removeTemps(d);
      expect(kept, isNotEmpty, reason: 'the file lacks p1: the temp stays');
      expect(names().where((n) => n.endsWith('.tmp')), isNotEmpty);
      d.filedProposalIds.add('p1');
      kept = await store.removeTemps(d);
      expect(kept, isEmpty);
      expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
    });

    group('inbox state (design R-2)', () {
      final held = InboxState.read({
        'pending': {'h:d': {'text': 'PENDING TEXT', 'n': 1, 'at': 't'}},
      });
      BinderDelta addPending() => BinderDelta(
        binderId: original.id,
        kind: BinderDeltaKind.setting,
        apply: (b) => b.withInboxState(b.inboxState.merge(held)),
      );

      test('a temp carrying pending text is kept while the binder file lacks it, folded in by a later write, then removed', () async {
        final d = addPending();
        final r = await store.update(d, stillAllowed: () => false);
        expect((r as BinderRefused).kind, BinderRefusal.denied);
        expect(d.temps, isNotEmpty);
        // A same-id version of the binder file without the pending text.
        binderFile().writeAsStringSync(original.write());
        var stayed = await store.removeTemps(d);
        expect(stayed, isNotEmpty, reason: 'the pending text would be lost with the temp');
        expect(names().where((n) => n.endsWith('.tmp')), isNotEmpty);
        // The retry that succeeds folds it in.
        expect(await store.update(addPending()), isA<BinderUpdated>());
        stayed = await store.removeTemps(d);
        expect(stayed, isEmpty);
        expect(names().where((n) => n.endsWith('.tmp')), isEmpty);
      });

      test('a binder copy whose only extra content is a complete pending record is redundant (revision 10, R-5)', () {
        const text = '## 2026-12-15T09:00:00Z · X\n\nhello\n';
        final h = parseInboxEntries(utf8.encode(text))!.single.hash;
        List<int> copyWith(int n) => utf8.encode(
          original.withInboxState(InboxState.read({'pending': {'$h:dev': {'text': text, 'n': n, 'at': 't'}}})).write(),
        );
        final inbox = File('${dir.path}/Inbox.md');
        expect(store.fileHoldsCopyRecordsSync(original.id, copyWith(1), now: 1), isFalse, reason: 'no Inbox.md yet: the record may still be owed');
        inbox.writeAsStringSync('$inboxHeaderLine\n\n$text');
        expect(store.fileHoldsCopyRecordsSync(original.id, copyWith(1), now: 1), isTrue, reason: 'the entry is present at the record\'s count');
        expect(store.fileHoldsCopyRecordsSync(original.id, copyWith(2), now: 1), isFalse, reason: 'two occurrences are owed, one is present');
        // Present only in a copy of Inbox.md counts too.
        inbox.deleteSync();
        File('${dir.path}/Inbox-conflict-0a1b2c3d.md').writeAsStringSync('$inboxHeaderLine\n\n$text');
        expect(store.fileHoldsCopyRecordsSync(original.id, copyWith(1), now: 1), isTrue);
      });

      test('codex R-7: the preservation check never opens an Inbox.md over the size limit', () {
        const text = '## 2026-12-15T09:00:00Z · X\n\nhello\n';
        final h = parseInboxEntries(utf8.encode(text))!.single.hash;
        final copy = utf8.encode(
          original.withInboxState(InboxState.read({'pending': {'$h:dev': {'text': text, 'n': 1, 'at': 't'}}})).write(),
        );
        final big = File('${dir.path}/Inbox.md')..writeAsBytesSync(List.filled(inboxFileMaxBytes + 5, 0x61));
        final opened = <String>[];
        storedReadObserver = (p) => opened.add(p);
        addTearDown(() => storedReadObserver = null);
        expect(store.fileHoldsCopyRecordsSync(original.id, copy, now: 1), isFalse);
        storedReadObserver = null;
        expect(opened.where((p) => p.endsWith('Inbox.md')), isEmpty, reason: big.path);
      });

      test('a binder copy carrying inbox state is redundant only once the binder file holds it', () {
        final copy = utf8.encode(original.withInboxState(held).write());
        bool redundant() => store.fileHoldsCopyRecordsSync(original.id, copy, now: 1);
        expect(redundant(), isFalse);
        binderFile().writeAsStringSync(original.withInboxState(held).write());
        expect(redundant(), isTrue);
        binderFile().writeAsStringSync(
          original.withInboxState(InboxState.read({'pending': {'h:d': {'text': 'PENDING TEXT', 'n': 0}}})).write(),
        );
        expect(redundant(), isFalse, reason: 'an n lower than the copy\'s is not enough');
      });
    });

    test('the filing is reapplied to the list on disk: a record another device added meanwhile is kept', () async {
      final r = await store.update(
        file(record('mine')),
        beforeMoveAside: () {
          final b = Binder.parse(binderFile().readAsStringSync());
          binderFile().writeAsStringSync(b.withTrackerProposals([TrackerProposalEntry.of(record('theirs'))]).write());
        },
      );
      expect(r, isA<BinderUpdated>());
      expect(Binder.parse(binderFile().readAsStringSync()).trackerProposals.map((p) => p.id), ['theirs', 'mine']);
    });
  });

  group('the check before a copy is deleted', () {
    String copyName() => 'noted-binder-conflict-1.json';

    Future<DeleteResult> deleteCopy(List<TrackerProposalEntry> entries, List<int> bytes, {Future<void> Function(String)? beforeFinalCheck}) =>
        deleteFileIfMatches(
          '${dir.path}/${copyName()}',
          bytes: bytes,
          stillRedundant: () => store.fileHoldsTrackerRecordsSync(original.id, entries, now: 1),
          beforeFinalCheck: beforeFinalCheck,
        );

    test('the binder file holds the records: the copy is deleted', () async {
      final p = TrackerProposalEntry.of(record('p1'));
      binderFile().writeAsStringSync(original.withTrackerProposals([p]).write());
      final bytes = utf8.encode(original.withTrackerProposals([p]).withTitle('Copy').write());
      File('${dir.path}/${copyName()}').writeAsBytesSync(bytes);
      expect((await deleteCopy([p], bytes)).outcome, DeleteOutcome.deleted);
      expect(names(), [binderFileName]);
    });

    test('the binder file replaced by a version without the record between the merge and the unlink: the copy survives', () async {
      final p = TrackerProposalEntry.of(record('p1'));
      binderFile().writeAsStringSync(original.withTrackerProposals([p]).write());
      final bytes = utf8.encode(original.withTrackerProposals([p]).withTitle('Copy').write());
      File('${dir.path}/${copyName()}').writeAsBytesSync(bytes);
      final r = await deleteCopy(
        [p],
        bytes,
        beforeFinalCheck: (_) async => binderFile().writeAsStringSync(original.write()),
      );
      expect(r.outcome, isNot(DeleteOutcome.deleted));
      // The copy's bytes are still on disk.
      expect(
        [for (final e in dir.listSync().whereType<File>()) if (!e.path.endsWith(binderFileName)) e.readAsBytesSync().length],
        [bytes.length],
      );
    });

    test('a binder file that is missing, unreadable, another binder\'s or with a member that isn\'t a list holds nothing', () {
      final p = [TrackerProposalEntry.of(record('p1'))];
      binderFile().deleteSync();
      expect(store.fileHoldsTrackerRecordsSync(original.id, p, now: 1), isFalse);
      binderFile().writeAsStringSync('{oops');
      expect(store.fileHoldsTrackerRecordsSync(original.id, p, now: 1), isFalse);
      binderFile().writeAsStringSync(original.withTrackerProposals(p).write());
      expect(store.fileHoldsTrackerRecordsSync(original.id, p, now: 1), isTrue);
      expect(store.fileHoldsTrackerRecordsSync('other', p, now: 1), isFalse);
      binderFile().writeAsStringSync(original.write().replaceFirst('{', '{"trackerProposals":{},'));
      expect(store.fileHoldsTrackerRecordsSync(original.id, p, now: 1), isFalse);
    });
  });
}
