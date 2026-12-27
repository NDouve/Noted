// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;
import 'package:noted_sync/noted_sync.dart';

import 'fake_graph.dart';
import 'harness.dart';

/// What the review of the engine asked for: the journal as untrusted input,
/// address leaks, locks, the identity checks, and item-level errors.
void main() {
  for (final kind in RemoteKind.values) {
    group(kind.label, () => _cases(kind));
  }
}

/// The cases, on one kind of fake remote store. Those that only OneDrive has
/// (delta pages, hashes, Graph's errors) run on it alone; those that need an id
/// to survive a rename don't run on path ids, where a rename is a delete plus a
/// new file.
void _cases(RemoteKind kind) {
  final graph = kind == RemoteKind.graph;
  final renames = kind != RemoteKind.davPath;

  // A rename must keep the id (not on path ids).
  void renameGroup(Object description, void Function() body) {
    if (renames) group(description, body);
  }

  void renameTest(Object description, dynamic Function() body) {
    if (renames) test(description, body);
  }

  // Cases only OneDrive's fake can run (delta pages, hashes, Graph's errors).
  void graphTest(Object description, dynamic Function() body) {
    if (graph) test(description, body);
  }

  void graphGroup(Object description, void Function() body) {
    if (graph) group(description, body);
  }
  late Harness h;
  setUp(() async => h = await Harness.create(kind: kind));
  tearDown(() => h.close());

  void seedMany(int n) {
    for (var i = 0; i < n; i++) {
      h.remote.addFile('Noted/p$i.canvas', Harness.b('page $i'));
    }
  }

  void seedBinder() {
    seedMany(10);
    h.remote.addFile('Noted/B1/noted-binder.json', Harness.b('{"id":"b"}'));
    h.remote.addFile('Noted/B1/p.canvas', Harness.b('P'));
    h.remote.addFile('Noted/B1/q.canvas', Harness.b('Q'));
    h.remote.addFile('Noted/B1/p.assets/a.bin', Harness.b('AAA'));
  }

  File journalFile() => File('${h.state.path}/journal.json');
  Map<String, dynamic> readJournal() =>
      jsonDecode(journalFile().readAsStringSync()) as Map<String, dynamic>;
  void writeJournal(Map<String, dynamic> j) =>
      journalFile().writeAsStringSync(jsonEncode(j));

  Future<void> killed(String step, {int nth = 1}) async {
    h.killAt(step, nth: nth);
    final r = await h.round();
    expect(r.error, isA<Killed>(), reason: 'the seam $step must be reached');
    h.restart();
  }

  group('the journal is untrusted', () {
    File outside() => File('${h.base.path}/outside.canvas');

    test('a file path that leaves the working copy is unreadable, and nothing outside is deleted', () async {
      seedMany(12);
      await h.round();
      outside().writeAsStringSync('keep me');
      final j = readJournal();
      (j['files'] as Map)['p0.canvas']['path'] = '../outside.canvas';
      (j['files'] as Map)['p0.canvas']['bl'] = 'keep me'.length;
      (j['files'] as Map)['p0.canvas']['bs'] = identityOf('keep me').sha256;
      writeJournal(j);
      h.remote.delete('Noted/p0.canvas');
      h.restart();
      await h.roundsWithDelay();
      expect(h.engine.status.state, SyncState.journalUnreadable);
      expect(outside().readAsStringSync(), 'keep me');
    });

    test('a tracked folder that leaves the working copy is unreadable, and nothing is published outside', () async {
      h.remote.addFile('Noted/b/noted-binder.json', Harness.b('{}'));
      await h.round();
      final j = readJournal();
      (j['folders'] as Map)['b'] = '../evil';
      writeJournal(j);
      Directory('${h.base.path}/evil').createSync();
      h.remote.addFile('Noted/b/new.canvas', Harness.b('N'));
      h.restart();
      await h.round();
      expect(h.engine.status.state, SyncState.journalUnreadable);
      expect(Directory('${h.base.path}/evil').listSync(), isEmpty);
    });

    for (final bad in [
      '../x.canvas',
      '/abs.canvas',
      r'a\b.canvas',
      'a//b',
      '',
      'C:evil',
    ]) {
      test('a moving path "$bad" is unreadable', () async {
        seedMany(3);
        await h.round();
        final j = readJournal();
        j['moving'] = {
          'ok': 'p0.canvas',
          'op': bad,
          'nk': 'p1.canvas',
          'np': 'p1.canvas',
          'len': 1,
          'sha': 'ab',
        };
        writeJournal(j);
        h.restart();
        await h.round();
        expect(h.engine.status.state, SyncState.journalUnreadable);
        expect(readJournal()['moving'], isNotNull, reason: 'never overwritten');
      });
    }

    test('wrong-typed values are unreadable, not a crash later', () async {
      seedMany(2);
      await h.round();
      for (final edit in <void Function(Map<String, dynamic>)>[
        (j) => j['kept'] = [1, 2],
        (j) => j['folders'] = {'a': 5},
        (j) => j['firstSeen'] = {'a': 'x'},
        (j) => j['mismatches'] = {'a': 'x'},
        (j) => j['approved'] = [3],
        (j) => j['deltaLink'] = 'not a link',
      ]) {
        final j = readJournal();
        edit(j);
        final text = jsonEncode(j);
        journalFile().writeAsStringSync(text);
        h.restart();
        final r = await h.round();
        expect(r.error, isA<JournalUnreadable>(), reason: text);
        expect('${r.error}', isNot(contains('not a link')));
        expect(journalFile().readAsStringSync(), text);
      }
    });
  });

  graphGroup('addresses are not leaked', () {
    test('a lost download behind a redirect with a signed address shows no address', () async {
      final id = h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      h.fake.redirectTo = '${h.fake.origin}/storage/$id/1?sig=SECRETSIG';
      h.fake.fail('/storage/', lose: true);
      final r = await h.round();
      expect(r.error, isNotNull);
      expect('${r.error}', isNot(contains('SECRETSIG')));
      expect('${h.engine.status}', isNot(contains('SECRETSIG')));
      expect('${h.engine.status}', isNot(contains('127.0.0.1')));
    });

    test('a lost delta page shows no address either', () async {
      seedMany(1);
      h.fake.fail('/delta', lose: true);
      final r = await h.round();
      expect('${r.error}', isNot(contains('127.0.0.1')));
      expect('${h.engine.status}', isNot(contains('delta')));
    });

    test(
      'an unparsable redirect target is a refused link, not a format error',
      () async {
        final id = h.remote.addFile('Noted/a.canvas', Harness.b('A'));
        h.fake.redirectTo = 'http://[bad';
        final r = await h.round();
        expect(r.error, isA<GraphRefusedLink>());
        expect(id, isNotEmpty);
      },
    );
  });

  group('attachments are never deleted by a move', () {
    test(
      'an attachment moved to a non-attachment path keeps its source',
      () async {
        seedMany(3);
        h.remote.addFile('Noted/p.assets/a.bin', Harness.b('AAA'));
        h.remote.addFolder('Noted/templates');
        await h.round();
        h.remote.move('Noted/p.assets/a.bin', 'Noted/templates');
        await h.round();
        expect(h.read('p.assets/a.bin'), 'AAA');
        expect(h.read('templates/a.bin'), 'AAA');
      },
    );
  });

  renameGroup('a re-path across folders takes the two locks in key order (N9)', () {
    // Which locks were taken while another was held, as "held>taken" keys.
    Future<List<String>> nestedAfterMove(String from, String to) async {
      final locks = _NestingLocks();
      h.locks = locks;
      h.restart();
      seedBinder();
      h.remote.addFile('Noted/z.canvas', Harness.b('Z'));
      await h.round();
      locks.nested.clear();
      h.remote.move(from, to);
      await h.round();
      return locks.nested;
    }

    String keyOfRoot() => FolderLocks.keyOf(h.work);
    String keyOfB1() => FolderLocks.keyOf(Directory('${h.work.path}/B1'));

    test('the root then a binder', () async {
      final nested = await nestedAfterMove('Noted/z.canvas', 'Noted/B1');
      expect(h.has('B1/z.canvas'), isTrue);
      final ordered = keyOfRoot().compareTo(keyOfB1()) < 0;
      final want = ordered ? '${keyOfRoot()}>${keyOfB1()}' : '${keyOfB1()}>${keyOfRoot()}';
      expect(nested, contains(want));
      expect(nested, isNot(contains(want.split('>').reversed.join('>'))));
    });

    test('a binder then the root', () async {
      final nested = await nestedAfterMove('Noted/B1/q.canvas', 'Noted');
      expect(h.has('q.canvas'), isTrue);
      final ordered = keyOfRoot().compareTo(keyOfB1()) < 0;
      final want = ordered ? '${keyOfRoot()}>${keyOfB1()}' : '${keyOfB1()}>${keyOfRoot()}';
      expect(nested, contains(want));
      expect(nested, isNot(contains(want.split('>').reversed.join('>'))));
    });
  });

  renameGroup('a binder rename killed part-way', () {
    for (final (step, nth) in [('repathCopied', 2), ('movingWritten', 1)]) {
      test(
        'at $step: the copy the engine made is not "a different file"',
        () async {
          seedBinder();
          await h.round();
          h.remote.rename('Noted/B1', 'B2');
          await killed(step, nth: nth);
          expect(h.has('B1/noted-binder.json'), isTrue);
          await h.round();
          expect(h.has('B2/noted-binder.json'), isTrue);
          expect(h.read('B2/p.canvas'), 'P');
          expect(h.read('B2/q.canvas'), 'Q');
          expect(h.has('B1/p.canvas'), isFalse);
          expect(h.has('B1/noted-binder.json'), isFalse);
          expect(h.engine.issues, isEmpty);
        },
      );
    }

    test('a failed compare-and-delete (the old page edited just before) leaves both, lists the old, and the binder file still moves', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'movingWritten') {
            h.write('B1/p.canvas', 'edited in Files');
          }
        },
      );
      await h.round();
      expect(h.read('B1/p.canvas'), 'edited in Files');
      expect(h.read('B2/p.canvas'), 'P');
      expect(h.has('B2/noted-binder.json'), isTrue);
      expect(h.engine.issues, hasIssue('B1/p.canvas'));
      expect(readJournal()['moving'], isNull);
    });
  });

  group('the identity checks hold', () {
    test(
      'a file edited through Files after the download is not replaced',
      () async {
        seedMany(3);
        await h.round();
        h.remote.replaceFile('Noted/p0.canvas', Harness.b('remote v2'));
        h.engine = h.newEngine(
          onStep: (s) {
            if (s == 'downloaded') h.write('p0.canvas', 'edited meanwhile');
          },
        );
        await h.round();
        expect(h.read('p0.canvas'), 'edited meanwhile');
        expect(h.engine.issues, hasIssue('p0.canvas'));
        expect(h.tree().where((p) => p.contains('.cas-')), isEmpty);
      },
    );

    renameTest(
      'an old page edited after it was copied is not deleted by the re-path',
      () async {
        seedMany(3);
        h.remote.addFile('Noted/a.canvas', Harness.b('A'));
        await h.round();
        h.remote.rename('Noted/a.canvas', 'b.canvas');
        h.engine = h.newEngine(
          onStep: (s) {
            if (s == 'movingWritten') h.write('a.canvas', 'A edited late');
          },
        );
        await h.round();
        expect(h.read('a.canvas'), 'A edited late');
        expect(h.read('b.canvas'), 'A');
        expect(h.engine.issues, hasIssue('a.canvas'));
      },
    );

    test('a replace that throws after the page was set aside gets it back by a sweep', () async {
      seedMany(3);
      await h.round();
      h.remote.replaceFile('Noted/p0.canvas', Harness.b('v2'));
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'replaceBeforePublish' || s == 'replaceBeforeRestore') {
            throw const FileSystemException('injected');
          }
        },
      );
      await h.round();
      expect(h.read('p0.canvas'), 'page 0');
      expect(h.tree().where((p) => p.contains('.cas-')), isEmpty);
      expect(h.engine.issues, hasIssue('p0.canvas'));
    });

    test(
      '13. a version written into the set-aside page is kept and reported',
      () async {
        seedMany(3);
        await h.round();
        h.remote.replaceFile('Noted/p0.canvas', Harness.b('v2'));
        h.engine = h.newEngine(
          onStep: (s) {
            if (s == 'replaceBeforeFinalCheck') {
              final aside = h.tree().singleWhere(
                (p) => p.endsWith('.cas-verified'),
              );
              File(h.path(aside)).writeAsStringSync('written into the aside');
            }
          },
        );
        await h.round();
        expect(h.read('p0.canvas'), 'v2');
        final kept = h.tree().singleWhere((p) => p.contains('-recovered-'));
        expect(h.read(kept), 'written into the aside');
        expect(h.tree().where((p) => p.contains('.cas-')), isEmpty);
        expect(h.engine.issues, hasIssue(kept));
      },
    );

    // Discovery R-8: a publication that can't be confirmed may have landed, so
    // the open page hears of it in that round, and the later adoption is quiet.
    test('R-8: an unconfirmed publication reports the page changed in its own round', () async {
      seedMany(3);
      await h.round();
      h.remote.replaceFile('Noted/p0.canvas', Harness.b('v2'));
      h.engine = h.newEngine(
        onStep: (s) {
          // The publication's identity can't be read during the final check.
          if (s == 'replaceBeforeFinalCheck') stampDoubtForTest = true;
          if (s == 'published') stampDoubtForTest = false;
        },
      );
      final RoundResult first;
      try {
        first = await h.round();
      } finally {
        stampDoubtForTest = false;
      }
      expect(h.read('p0.canvas'), 'v2');
      expect(changedRel(h, first), contains('p0.canvas'), reason: 'the open page hears of it now');
      expect(h.engine.issues, hasIssue('p0.canvas'));
      // The next round recognises the download and adopts it; nothing more.
      h.engine = h.newEngine();
      await h.round();
      expect(h.read('p0.canvas'), 'v2');
      expect(h.engine.issues, isNot(hasIssue('p0.canvas')));
    });

    // Area-data-integrity 2026-12-20, R-2: a file that is not a page.
    test('a binder file replaced by another writer during the cleanup: the version set aside is kept, nothing adopted', () async {
      seedMany(3);
      h.remote.addFile('Noted/B/noted-binder.json', Harness.b('{"id":"b","n":1}'));
      await h.round();
      h.remote.replaceFile('Noted/B/noted-binder.json', Harness.b('{"id":"b","n":2}'));
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'replaceBeforeFinalCheck') File(h.path('B/noted-binder.json')).writeAsStringSync('put back');
        },
      );
      await h.round();
      expect(h.read('B/noted-binder.json'), 'put back');
      expect([for (final p in h.tree().where((p) => p.contains('-conflict-'))) h.read(p)], ['{"id":"b","n":1}']);
      expect(h.engine.issues, hasIssue('B/noted-binder.json'));
      // A later round finds the same and applies nothing over it.
      h.engine = h.newEngine();
      await h.round();
      expect(h.read('B/noted-binder.json'), 'put back');
      expect(h.engine.issues, hasIssue('B/noted-binder.json'));
    });

    test('13. a verified aside that could not be deleted is left to the sweep, not reported as a kept copy', () async {
      seedMany(3);
      await h.round();
      h.remote.replaceFile('Noted/p0.canvas', Harness.b('v2'));
      RandomAccessFile? hold;
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'replaceBeforeFinalCheck') {
            final aside = h.tree().singleWhere((p) => p.endsWith('.cas-verified'));
            hold = File(h.path(aside)).openSync(); // the unlink then fails (Windows)
          }
        },
      );
      await h.round();
      hold?.closeSync();
      expect(h.read('p0.canvas'), 'v2');
      expect(h.engine.issues.where((i) => i.reason.contains('Kept as a copy')), isEmpty);
    }, skip: Platform.isWindows ? false : 'needs a delete that fails (open handle, Windows)');

    test('a delete that throws after the page was set aside gets it back by a sweep', () async {
      seedMany(12);
      await h.round();
      h.remote.delete('Noted/p0.canvas');
      await h.round();
      h.clock.advance(const Duration(seconds: 31));
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'deleteBeforeDelete' || s == 'deleteBeforeRestore') {
            throw const FileSystemException('injected');
          }
        },
      );
      await h.round();
      expect(h.read('p0.canvas'), 'page 0');
      expect(h.tree().where((p) => p.contains('.cas-')), isEmpty);
    });
  });

  group('the binder folder lock', () {
    test(
      'blocks a publish into the binder and into its assets folder',
      () async {
        h.remote.addFile('Noted/B/noted-binder.json', Harness.b('{}'));
        await h.round();
        h.remote.addFile('Noted/B/x.canvas', Harness.b('X'));
        h.remote.addFile('Noted/B/x.assets/a.bin', Harness.b('A'));
        Future<RoundResult>? round;
        var during = <String>[];
        await h.locks.run(Directory(h.path('B')), () async {
          round = h.round();
          await Future<void>.delayed(const Duration(milliseconds: 400));
          during = h.tree();
        });
        expect(during, ['B/noted-binder.json']);
        await round;
        expect(h.tree(), contains('B/x.canvas'));
        expect(h.tree(), contains('B/x.assets/a.bin'));
      },
    );

    renameTest('a file left behind after the binder file moved still uses the binder lock', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      var done = false;
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'repathCopied' && !done) {
            done = true;
            File(h.path('B2/q.canvas')).writeAsStringSync('late arrival');
          }
        },
      );
      await h.round();
      expect(h.has('B2/noted-binder.json'), isTrue);
      expect(h.read('B1/q.canvas'), 'Q');
      expect(h.has('B1/noted-binder.json'), isFalse);
      h.restart();
      h.file('B2/q.canvas').deleteSync();
      Future<RoundResult>? round;
      await h.locks.run(Directory(h.path('B1')), () async {
        round = h.round();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(h.has('B1/q.canvas'), isTrue, reason: 'its delete waits');
      });
      await round;
      expect(h.has('B1/q.canvas'), isFalse);
      expect(h.read('B2/q.canvas'), 'Q');
    });

    renameTest('removing a folder uses the binder lock, and the old page delete waits for it', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      Future<RoundResult>? round;
      await h.locks.run(Directory(h.path('B1')), () async {
        round = h.round();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(h.has('B1/q.canvas'), isTrue, reason: 'its delete waits');
        expect(h.has('B1/noted-binder.json'), isTrue);
      });
      await round;
      expect(h.has('B1/q.canvas'), isFalse);
      expect(h.has('B2/noted-binder.json'), isTrue);
    });
  });

  graphGroup('item-level errors', () {
    test(
      'a permanent 403 on one file lists it and the round goes on',
      () async {
        seedMany(3);
        final bad = h.fake.idOf('Noted/p1.canvas');
        h.fake.fail('/items/$bad/content', status: 403, times: 100);
        final r = await h.round();
        expect(r.error, isNull);
        expect(h.has('p0.canvas'), isTrue);
        expect(h.has('p2.canvas'), isTrue);
        expect(h.has('p1.canvas'), isFalse);
        expect(h.engine.issues, hasIssue('p1.canvas'));
        expect(h.engine.status.state, SyncState.idle);
      },
    );

    test('a 401 ends the round', () async {
      seedMany(2);
      final g = GraphClient(
        origin: h.fake.origin,
        clock: h.clock,
        token: ({bool forceRefresh = false}) async => 'wrong',
      );
      final e = PullEngine(
        workingCopy: h.work,
        stateDir: h.state,
        locks: h.locks,
        driver: GraphDriver(
          graph: g,
          driveId: FakeGraph.driveId,
          rootItemId: h.rootId,
        ),
        clock: h.clock,
      );
      final r = await e.runRound();
      expect(r.error, isNotNull);
      expect(e.status.state, SyncState.signedOut);
    });
  });

  graphGroup('odd items in delta', () {
    test('a live item with no parent keeps its known parent; an unknown one fails the round', () async {
      seedMany(10);
      await h.round();
      final id = h.fake.idOf('Noted/p0.canvas');
      h.fake.noParentRef.add(id);
      h.fake.touch('Noted/p0.canvas');
      await h.roundsWithDelay();
      expect(h.has('p0.canvas'), isTrue);
      final r0 = readJournal();
      expect((r0['map'] as Map)[id]['p'], h.rootId);
      // An unknown one.
      h.fake.noParentRef.add('NOPARENT1');
      h.fake.addFile('Noted/new.canvas', Harness.b('N'), id: 'NOPARENT1');
      final r = await h.round();
      expect(r.error, isA<GraphException>());
      expect(h.has('new.canvas'), isFalse);
    });

    test('shortcuts and packages are listed and never fetched', () async {
      seedMany(2);
      h.fake.addSpecial('Noted/short.canvas', 'remoteItem');
      h.fake.addSpecial('Noted/book.canvas', 'package');
      final r = await h.round();
      expect(r.error, isNull);
      expect(h.has('short.canvas'), isFalse);
      expect(h.has('book.canvas'), isFalse);
      expect(h.engine.issues, hasIssue('short.canvas'));
      expect(h.engine.issues, hasIssue('book.canvas'));
      expect(h.contentRequests(), 2);
    });

    test(
      'business and consumer shapes: no cTag, function-form links, paging',
      () async {
        h.fake
          ..omitCTag = true
          ..functionLinks = true
          ..pageSize = 2;
        seedMany(5);
        final r0 = await h.round();
        expect(r0.error, isNull);
        expect(h.tree(), hasLength(5));
        h.remote.replaceFile('Noted/p0.canvas', Harness.b('v2'));
        h.remote.addFile('Noted/p9.canvas', Harness.b('9'));
        await h.round();
        expect(h.read('p0.canvas'), 'v2');
        expect(h.read('p9.canvas'), '9');
      },
    );

    test(
      'a 404 on the folder delta falls back to the drive-root delta',
      () async {
        seedMany(2);
        h.remote.addFile('Other/x.canvas', Harness.b('not ours'));
        h.fake.folderDeltaNotFound = true;
        final r = await h.round();
        expect(r.error, isNull);
        expect(h.tree(), ['p0.canvas', 'p1.canvas']);
        expect(readJournal()['endpoint'], 'drive');
      },
    );
  });

  group('held and stranded', () {
    renameTest('a swap waits and is listed, and nothing is applied to it', () async {
      seedMany(10);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      h.remote.addFile('Noted/b.canvas', Harness.b('B'));
      await h.round();
      h.remote.rename('Noted/a.canvas', 'tmp.canvas');
      h.remote.rename('Noted/b.canvas', 'a.canvas');
      h.remote.rename('Noted/tmp.canvas', 'b.canvas');
      await h.round();
      expect(h.read('a.canvas'), 'A');
      expect(h.read('b.canvas'), 'B');
      expect(h.engine.issues, isNotEmpty);
    });

    renameTest('a lasting delete under a held binder folder waits', () async {
      seedBinder();
      await h.round();
      h.write('B2/p.canvas', 'in the way');
      h.remote.rename('Noted/B1', 'B2');
      h.remote.delete('Noted/B2/q.canvas');
      await h.roundsWithDelay();
      await h.round();
      expect(h.read('B1/q.canvas'), 'Q');
      expect(h.engine.guardQuestion, isNull);
    });

    test('a re-path never publishes over a path that holds an aside', () async {
      seedMany(3);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      await h.round();
      File('${h.path('b.canvas')}.9-9-9.cas-old').writeAsStringSync('older b');
      h.remote.rename('Noted/a.canvas', 'b.canvas');
      await h.round();
      expect(h.read('a.canvas'), 'A');
      expect(h.has('b.canvas'), isFalse);
      expect(h.engine.issues.any((i) => i.path == 'b.canvas'), isTrue);
    });
  });

  group('ordinary changes are not held', () {
    test('a file renamed to a -PC copy while a new item takes its name applies both', () async {
      seedMany(10);
      h.remote.addFile('Noted/x.canvas', Harness.b('X old'));
      await h.round();
      h.remote.rename('Noted/x.canvas', 'x-PC.canvas');
      h.remote.addFile('Noted/x.canvas', Harness.b('X new'));
      for (var i = 0; i < 3; i++) {
        final r = await h.round();
        expect(r.error, isNull);
        h.clock.advance(const Duration(seconds: 31));
      }
      expect(h.read('x.canvas'), 'X new');
      expect(h.read('x-PC.canvas'), 'X old');
      expect(h.engine.issues, isEmpty);
    });

    test(
      'a deleted name taken over by a rename applies, and the old name goes',
      () async {
        seedMany(10);
        h.remote.addFile('Noted/a.canvas', Harness.b('A'));
        h.remote.addFile('Noted/b.canvas', Harness.b('B'));
        await h.round();
        h.remote.delete('Noted/b.canvas');
        h.remote.rename('Noted/a.canvas', 'b.canvas');
        for (var i = 0; i < 4; i++) {
          await h.round();
          h.clock.advance(const Duration(seconds: 31));
        }
        expect(h.read('b.canvas'), 'A');
        expect(h.has('a.canvas'), isFalse);
        expect(h.engine.issues, isEmpty);
      },
    );

    renameTest('a chain of renames resolves over rounds', () async {
      seedMany(10);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      h.remote.addFile('Noted/b.canvas', Harness.b('B'));
      await h.round();
      h.remote.rename('Noted/b.canvas', 'c.canvas');
      h.remote.rename('Noted/a.canvas', 'b.canvas');
      for (var i = 0; i < 3; i++) {
        await h.round();
      }
      expect(h.read('c.canvas'), 'B');
      expect(h.read('b.canvas'), 'A');
      expect(h.has('a.canvas'), isFalse);
      expect(h.engine.issues, isEmpty);
    });

    renameTest('a pending move is listed in every round', () async {
      seedMany(10);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      h.remote.addFile('Noted/b.canvas', Harness.b('B'));
      await h.round();
      h.remote.rename('Noted/a.canvas', 'tmp.canvas');
      h.remote.rename('Noted/b.canvas', 'a.canvas');
      h.remote.rename('Noted/tmp.canvas', 'b.canvas');
      for (var i = 0; i < 3; i++) {
        await h.round();
        expect(h.engine.issues, hasIssue('a.canvas'));
        expect(h.engine.issues, hasIssue('b.canvas'));
      }
    });
  });

  group('surviving mutants and the identical-files case', () {
    renameTest('identical a and b, b removed here, then b deleted and a renamed to b: a stays and is listed', () async {
      seedMany(10);
      h.remote.addFile('Noted/a.canvas', Harness.b('SAME'));
      h.remote.addFile('Noted/b.canvas', Harness.b('SAME'));
      await h.round();
      h.file('b.canvas').deleteSync();
      h.remote.delete('Noted/b.canvas');
      h.remote.rename('Noted/a.canvas', 'b.canvas');
      for (var i = 0; i < 4; i++) {
        await h.round();
        h.clock.advance(const Duration(seconds: 31));
      }
      expect(h.read('a.canvas'), 'SAME', reason: 'the only copy stays');
      expect(h.has('b.canvas'), isFalse);
      expect(h.engine.issues, hasIssue('a.canvas'));
      expect(h.engine.issues, hasIssue('b.canvas'));
    });

    test('a binder rename goes on when an old page is absent here and its target is taken', () async {
      seedBinder();
      await h.round();
      h.file('B1/q.canvas').deleteSync();
      h.write('B2/q.canvas', 'mine');
      h.remote.rename('Noted/B1', 'B2');
      await h.round();
      expect(h.has('B2/noted-binder.json'), isTrue);
      expect(h.read('B2/q.canvas'), 'mine');
      expect(h.read('B2/p.canvas'), 'P');
    });

    test('a root-level Templates folder (not the exact name) is a binder folder for locks', () async {
      h.remote.addFile('Noted/Templates/noted-binder.json', Harness.b('{}'));
      await h.round();
      h.remote.addFile('Noted/Templates/x.canvas', Harness.b('X'));
      Future<RoundResult>? round;
      var during = <String>[];
      await h.locks.run(Directory(h.path('Templates')), () async {
        round = h.round();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        during = h.tree();
      });
      expect(during, ['Templates/noted-binder.json']);
      await round;
      expect(h.has('Templates/x.canvas'), isTrue);
    });
  });

  renameGroup('a re-path keeps a durable copy until it is settled', () {
    Future<void> setUpEdited() async {
      seedMany(3);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      await h.round();
      h.write('a.canvas', 'A edited in Files');
      h.remote.rename('Noted/a.canvas', 'b.canvas');
    }

    test('the destination replaced just before the delete: the source stays, both are listed, nothing is lost', () async {
      await setUpEdited();
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'movingWritten') h.write('b.canvas', 'someone else');
        },
      );
      final r = await h.round();
      expect(h.read('a.canvas'), 'A edited in Files');
      expect(h.read('b.canvas'), 'someone else');
      expect(changedRel(h, r), isNot(contains('a.canvas')));
      expect(
        h.issueText().join('\n'),
        contains('Changed while it was being moved'),
      );
      expect(readJournal()['moving'], isNull);
      expect(
        (readJournal()['files'] as Map).containsKey('a.canvas'),
        isTrue,
        reason: 'the record is kept',
      );
      expect(h.stateFiles('keep'), isEmpty);
    });

    test('killed between the delete and the record move, with the destination changed: the kept copy returns', () async {
      await setUpEdited();
      await killed('oldDeleted');
      expect(h.has('a.canvas'), isFalse);
      expect(h.stateFiles('keep'), hasLength(1));
      h.write('b.canvas', 'someone else');
      final settled = <String>[];
      h.engine = h.newEngine(onStep: settled.add);
      await h.round();
      expect(h.read('a.canvas'), 'A edited in Files');
      expect(h.read('b.canvas'), 'someone else');
      expect(settled, contains('keepDeleted'), reason: 'the settled keep was deleted');
      expect(h.engine.issues, hasIssue('a.canvas'));
      // The settled entry's keep went (its holder was checked). The page is then
      // re-pathed again onto someone else's file, which leaves a keep that no
      // entry names: it stays (orphans are never deleted).
      expect(h.stateFiles('keep'), hasLength(1));
      expect(readJournal()['moving'], isNull);
    });

    test('killed likewise, with the old path taken by another file: it is put back beside it, never over it', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      h.write('a.canvas', 'squatter');
      final settled = <String>[];
      h.engine = h.newEngine(onStep: settled.add);
      await h.round();
      expect(h.read('a.canvas'), 'squatter');
      final copies = h.tree().where((p) => p.contains('a-recovered-')).toList();
      expect(copies, hasLength(1));
      expect(h.read(copies.single), 'A edited in Files');
      expect(settled, contains('keepDeleted'), reason: 'the settled keep was deleted');
      expect(h.stateFiles('keep'), hasLength(1), reason: 'the orphan of the second re-path stays');
    });

    test(
      'a complete kept copy that no moving entry names survives every round; a partial one is swept',
      () async {
        seedMany(2);
        await h.round();
        Directory('${h.state.path}/keep').createSync(recursive: true);
        final stray = File('${h.state.path}/keep/${'ab' * 32}')
          ..writeAsStringSync('stray');
        final part = File('${h.state.path}/keep/${'cd' * 32}.part-7')
          ..writeAsStringSync('partial');
        for (var i = 0; i < 3; i++) {
          await h.round();
          expect(stray.readAsStringSync(), 'stray');
        }
        expect(part.existsSync(), isFalse);
      },
    );

    test('an unwritable keep folder does not end the round: attachments copy, pages are listed and retried', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      Directory(h.state.path).createSync(recursive: true);
      File('${h.state.path}/keep').writeAsStringSync('a file, not a folder');
      final r = await h.round();
      expect(r.error, isNull);
      expect(h.engine.status.state, SyncState.idle);
      expect(h.read('B2/p.assets/a.bin'), 'AAA');
      expect(h.engine.issues, hasIssue('B1/p.canvas'));
      expect(h.read('B1/p.canvas'), 'P');
      File('${h.state.path}/keep').deleteSync();
      await h.round();
      expect(h.read('B2/p.canvas'), 'P');
      expect(h.has('B2/noted-binder.json'), isTrue);
      expect(h.engine.status.state, SyncState.idle);
    });

    test('an attachment re-path takes no kept copy', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      var seenKeep = false;
      // The first re-path is the attachment (keys sort before p.canvas).
      var first = true;
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'repathCopied' && first) {
            first = false;
            seenKeep =
                Directory('${h.state.path}/keep').existsSync() &&
                Directory('${h.state.path}/keep').listSync().isNotEmpty;
          }
        },
      );
      await h.round();
      expect(seenKeep, isFalse);
    });

    test('the delete waits for the destination folder lock too', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      final release = Completer<void>();
      var held = false;
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'movingWritten' && !held) {
            held = true;
            unawaited(
              h.locks.run(Directory(h.path('B2')), () => release.future),
            );
          }
        },
      );
      final round = h.round();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(h.has('B1/p.canvas'), isTrue, reason: 'the delete is waiting');
      release.complete();
      await round;
      expect(h.has('B1/p.canvas'), isFalse);
      expect(h.read('B2/p.canvas'), 'P');
    });

    test(
      'a restored copy of a binder file or an image keeps its extension',
      () async {
        // Binder file: old path taken, destination changed.
        seedBinder();
        await h.round();
        h.write('B1/noted-binder.json', '{"id":"b","edited":true}');
        h.remote.rename('Noted/B1', 'B2');
        await killed('oldDeleted', nth: 3);
        expect(h.has('B1/noted-binder.json'), isFalse);
        h.write('B2/noted-binder.json', 'someone else');
        h.write('B1/noted-binder.json', 'squatter');
        await h.round();
        final copies = h
            .tree()
            .where((p) => p.contains('-recovered-'))
            .toList();
        expect(copies, hasLength(1));
        expect(
          copies.single,
          matches(RegExp(r'^B1/noted-binder-recovered-[0-9a-f]+\.json$')),
        );
        expect(h.engine.issues, hasIssue(copies.single));
      },
    );

    test(
      'when the old folder is gone the kept copy is put beside the new path',
      () async {
        seedBinder();
        await h.round();
        h.write('B1/q.canvas', 'Q edited in Files');
        h.remote.rename('Noted/B1', 'B2');
        await killed('oldDeleted', nth: 2);
        h.write('B2/q.canvas', 'someone else');
        for (final e in Directory(h.path('B1')).listSync(recursive: true)) {
          if (e is File) e.deleteSync();
        }
        Directory(h.path('B1')).deleteSync(recursive: true);
        await h.round();
        expect(readJournal()['moving'], isNull);
        expect(h.stateFiles('keep'), isEmpty);
        final copies = h
            .tree()
            .where((p) => p.contains('-recovered-'))
            .toList();
        expect(copies, hasLength(1));
        expect(copies.single, startsWith('B2/q-recovered-'));
        expect(h.read(copies.single), 'Q edited in Files');
      },
    );

    test('a put-back listed at the start of a round stays listed when the fetch then fails', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      h.remote.loseNextListing();
      final r = await h.round();
      expect(r.error, isNotNull);
      expect(h.read('a.canvas'), 'A edited in Files');
      expect(h.engine.issues, hasIssue('a.canvas'));
    });

    test('a snapshot that is what OneDrive had is not restored', () async {
      seedMany(3);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      await h.round();
      h.remote.rename('Noted/a.canvas', 'b.canvas');
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      await h.round();
      expect(h.has('a.canvas'), isFalse);
      expect(h.stateFiles('keep'), isEmpty);
    });

    test('an entry that can not be settled keeps its copy through the end of the round, and is settled later', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'restoreCopy') throw const FileSystemException('injected');
        },
      );
      await h.round();
      expect(readJournal()['moving'], isNotNull);
      expect(h.stateFiles('keep'), hasLength(1));
      expect(h.has('a.canvas'), isFalse);
      var deleted = false;
      h.engine = h.newEngine(onStep: (s) {
        if (s == 'keepDeleted') deleted = true;
      });
      await h.round();
      expect(h.read('a.canvas'), 'A edited in Files');
      expect(deleted, isTrue, reason: 'the settled keep was deleted');
      expect(h.stateFiles('keep'), hasLength(1), reason: 'the orphan of the second re-path stays');
      expect(readJournal()['moving'], isNull);
    });

    test(
      'a kept copy a moving entry names survives the sweep until settled',
      () async {
        await setUpEdited();
        await killed('movingWritten');
        final name = (readJournal()['moving'] as Map)['kp'] as String;
        expect(h.stateFiles('keep').single, endsWith(name));
      },
    );

    for (final bad in ['zz', '../x', '', 'A' * 64]) {
      test('a bad kept-copy name "$bad" is unreadable', () async {
        await setUpEdited();
        await killed('movingWritten');
        final j = readJournal();
        (j['moving'] as Map)['kp'] = bad;
        writeJournal(j);
        h.restart();
        final r = await h.round();
        expect(r.error, isA<JournalUnreadable>());
      });
    }

    test('a missing kept-copy name is unreadable', () async {
      await setUpEdited();
      await killed('movingWritten');
      final j = readJournal();
      (j['moving'] as Map).remove('kp');
      writeJournal(j);
      h.restart();
      final r = await h.round();
      expect(r.error, isA<JournalUnreadable>());
    });

    // --- The kept copy goes only while a holder still holds its bytes (B3) ---

    const edited = 'A edited in Files';
    Directory keepDir() => Directory('${h.state.path}/keep');
    String keepName() => (readJournal()['moving'] as Map)['kp'] as String;
    // The snapshot's bytes are in the working copy, whatever the path.
    bool snapshotInTree() => h.tree().any((p) => h.read(p) == edited);
    bool issueHas(String text) => h.issueText().any((s) => s.contains(text));

    test('the holder rewritten inside the keep delete: the keep and the entry stay, and the next confirm restores', () async {
      await setUpEdited();
      await killed('oldDeleted');
      expect(h.read('b.canvas'), edited);
      var fired = false;
      int? keepsAtRestore;
      bool? namedAtRestore;
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'keepBeforeFinalCheck' && !fired) {
            fired = true;
            h.write('b.canvas', 'rewritten behind our back');
          }
          // The restore is the confirm after the refused delete.
          if (s == 'restoreCopy' && fired && keepsAtRestore == null) {
            keepsAtRestore = h.stateFiles('keep').length;
            namedAtRestore = readJournal()['moving'] != null;
          }
        },
      );
      await h.round();
      expect(fired, isTrue);
      expect(keepsAtRestore, 1, reason: 'the refused delete put the keep back');
      expect(namedAtRestore, isTrue, reason: 'the entry still named the move');
      expect(snapshotInTree(), isTrue, reason: 'the snapshot is back');
      expect(h.read('b.canvas'), 'rewritten behind our back');
      expect(readJournal()['moving'], isNull);
      expect(h.tree().where((p) => p.contains('-recovered-')), isEmpty);
    });

    test('a holder that is unreadable (not downloaded) at the keep delete: the keep is retained', () async {
      await setUpEdited();
      await killed('oldDeleted');
      addTearDown(() => debugDatalessPaths = null);
      var marked = false;
      int? keepsAtRestore;
      bool? namedAtRestore;
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'keepBeforeFinalCheck' && !marked) {
            marked = true;
            debugMarkDataless(h.path('b.canvas'));
          }
          if (s == 'restoreCopy' && marked && keepsAtRestore == null) {
            keepsAtRestore = h.stateFiles('keep').length;
            namedAtRestore = readJournal()['moving'] != null;
            debugDatalessPaths = null;
          }
        },
      );
      await h.round();
      expect(marked, isTrue);
      expect(keepsAtRestore, 1, reason: 'the keep was put back, not deleted');
      expect(namedAtRestore, isTrue);
      expect(snapshotInTree(), isTrue);
    });

    test('the keep under its aside name that cannot be put back now, the holder replaced: the entry waits, and restores once it can', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      final keep = File('${keepDir().path}/${keepName()}');
      final aside = File('${keep.path}.77-1-2.cas-verified');
      keep.renameSync(aside.path);
      final coordinator = _RefusingCoordinator();
      final root = keepDir().resolveSymbolicLinksSync();
      registerCoordinator(root, coordinator); // the put-back is refused for now
      addTearDown(() => unregisterCoordinator(root));
      await h.round();
      expect(readJournal()['moving'], isNotNull, reason: 'the entry is not cleared');
      expect(aside.existsSync(), isTrue);
      expect(issueHas('could not be found'), isFalse);
      expect(issueHas("set aside in Noted's sync folder"), isTrue);
      await h.round();
      expect(issueHas("set aside in Noted's sync folder"), isFalse, reason: 'reported once');
      coordinator.refuse = false;
      h.restart();
      await h.round();
      expect(snapshotInTree(), isTrue, reason: 'restored after the obstruction went');
      expect(readJournal()['moving'], isNull);
      h.restart();
      await h.round();
      expect(snapshotInTree(), isTrue);
    });

    test('a keep that cannot be taken (the copy changed meanwhile): listed, the old file stays, nothing moves', () async {
      seedMany(3);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      await h.round();
      h.write('a.canvas', 'A edited in Files');
      h.remote.rename('Noted/a.canvas', 'b.canvas');
      h.engine = h.newEngine(
        onStep: (s) {
          if (s != 'beforeKeepPut') return;
          for (final e in Directory('${h.state.path}/tmp').listSync().whereType<File>()) {
            if (e.path.endsWith('.rp')) e.writeAsStringSync('changed under us');
          }
        },
      );
      await h.round();
      expect(issueHas("Can't keep a copy before moving it"), isTrue);
      expect(h.read('a.canvas'), edited);
      expect(readJournal()['moving'], isNull);
    });

    test('a throwing journal store at the clear: the move stays named, the next start clears it, nothing is lost', () async {
      await setUpEdited();
      await killed('oldDeleted');
      final blocker = Directory('${h.state.path}/journal.json.tmp');
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'keepDeleted') blocker.createSync();
        },
      );
      final r = await h.round();
      expect(r.error, isNotNull);
      expect(readJournal()['moving'], isNotNull, reason: 'the saved journal still names the move');
      blocker.deleteSync();
      h.restart();
      await h.round();
      expect(readJournal()['moving'], isNull);
      expect(h.read('b.canvas'), edited);
      expect(h.issueText().where((s) => s.contains('could not be found')), isEmpty);
    });

    for (final step in ['beforeKeepDelete', 'keepDeleted']) {
      test('killed at $step: the next start settles from the holder, no false "could not be found"', () async {
        await setUpEdited();
        await killed('oldDeleted');
        await killed(step);
        await h.round();
        expect(h.read('b.canvas'), edited);
        expect(readJournal()['moving'], isNull);
        expect(h.stateFiles('keep'), isEmpty);
        expect(issueHas('could not be found'), isFalse);
      });
    }

    test('killed inside the keep delete (the keep under its aside name): it is put back, counted, then deleted', () async {
      await setUpEdited();
      await killed('oldDeleted');
      final keep = File('${keepDir().path}/${keepName()}');
      keep.renameSync('${keep.path}.77-1-2.cas-verified');
      await h.round();
      expect(h.read('b.canvas'), edited);
      expect(readJournal()['moving'], isNull);
      expect(h.stateFiles('keep'), isEmpty);
    });

    test('a keep under its <sha>-recovered- name counts as present and is used for the restore', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      final name = keepName();
      File('${keepDir().path}/$name').renameSync('${keepDir().path}/$name-recovered-0badc0de');
      await h.round();
      expect(h.read('a.canvas'), edited);
      expect(readJournal()['moving'], isNull);
      expect(h.stateFiles('keep').where((n) => n.contains('-recovered-')), isEmpty);
    });

    test('killed after the restore published, before the keep delete: no second -recovered- copy', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      h.write('a.canvas', 'squatter');
      await killed('beforeKeepDelete');
      expect(h.tree().where((p) => p.contains('a-recovered-')), hasLength(1));
      for (var i = 0; i < 3; i++) {
        await h.round();
        h.restart();
        expect(h.tree().where((p) => p.contains('a-recovered-')), hasLength(1));
        expect(snapshotInTree(), isTrue);
      }
      expect(readJournal()['moving'], isNull);
    });

    test('the keep missing and no holder: the move is cleared, an issue is raised, and a later move goes through', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.file('b.canvas').deleteSync();
      File('${keepDir().path}/${keepName()}').deleteSync();
      h.remote.rename('Noted/p1.canvas', 'q1.canvas');
      await h.round();
      expect(readJournal()['moving'], isNull);
      expect(issueHas('could not be found'), isTrue);
      expect(issueHas('earlier move is not settled'), isFalse);
      expect(h.has('q1.canvas'), isTrue);
      expect(h.has('p1.canvas'), isFalse);
    });

    test('the keep changed and no holder: the move is cleared, the changed file is kept, a later move goes through', () async {
      await setUpEdited();
      await killed('oldDeleted');
      h.file('b.canvas').deleteSync();
      final keep = File('${keepDir().path}/${keepName()}')..writeAsStringSync('not the snapshot');
      h.remote.rename('Noted/p1.canvas', 'q1.canvas');
      await h.round();
      expect(readJournal()['moving'], isNull);
      expect(keep.readAsStringSync(), 'not the snapshot');
      expect(issueHas('could not be found'), isTrue);
      expect(h.has('q1.canvas'), isTrue);
    });

    test('a remote base with no copy here and no other holder: the keep stays, one issue, a later move goes through', () async {
      seedMany(3);
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      await h.round();
      h.remote.rename('Noted/a.canvas', 'b.canvas');
      await killed('oldDeleted');
      h.write('b.canvas', 'someone else');
      final j = readJournal();
      ((j['files'] as Map)['a.canvas'] as Map)['blob'] = false;
      writeJournal(j);
      final name = keepName();
      h.restart();
      h.remote.rename('Noted/p1.canvas', 'q1.canvas');
      await h.round();
      expect(readJournal()['moving'], isNull);
      expect(File('${keepDir().path}/$name').readAsStringSync(), 'A');
      expect(h.issueText().where((s) => s.contains("kept in Noted's sync folder")), hasLength(1));
      expect(h.has('a.canvas'), isFalse);
      expect(h.has('q1.canvas'), isTrue);
    });

    for (final (what, damage) in <(String, void Function())>[
      ('truncated', () => File(h.path('b.canvas')).writeAsStringSync('')),
      ('missing', () => File(h.path('b.canvas')).deleteSync()),
      ('a directory', () {
        File(h.path('b.canvas')).deleteSync();
        Directory(h.path('b.canvas')).createSync();
      }),
    ]) {
      test('the holder $what after the kill: the snapshot is restored, never lost', () async {
        await setUpEdited();
        await killed('oldDeleted');
        damage();
        await h.round();
        expect(snapshotInTree(), isTrue);
        expect(readJournal()['moving'], isNull);
      });
    }

    test('a complete keep no entry names survives three rounds, with one entry settled meanwhile', () async {
      await setUpEdited();
      Directory(keepDir().path).createSync(recursive: true);
      final orphan = File('${keepDir().path}/${'ef' * 32}')..writeAsStringSync('orphan');
      for (var i = 0; i < 3; i++) {
        await h.round();
        h.restart();
        expect(orphan.readAsStringSync(), 'orphan');
      }
    });
  });

  group('more checks', () {
    graphTest('a known item with no parent keeps it, without an error', () async {
      seedMany(10);
      await h.round();
      final id = h.fake.idOf('Noted/p0.canvas');
      h.fake.noParentRef.add(id);
      h.remote.replaceFile('Noted/p0.canvas', Harness.b('v2'));
      final r = await h.round();
      expect(r.error, isNull);
      expect(h.read('p0.canvas'), 'v2');
      expect(h.engine.status.state, SyncState.idle);
    });

    test('a 401 on a download ends the round as signed out', () async {
      seedMany(2);
      h.remote.failDownloads(status: 401, times: 100);
      final r = await h.round();
      expect(r.error, isNotNull);
      expect(h.engine.status.state, SyncState.signedOut);
    });

    test('a 429 on a download that does not clear ends the round', () async {
      seedMany(2);
      h.remote.failDownloads(status: 429, retryAfter: '1', times: 100);
      final r = await h.round();
      expect(r.error, isA<RemoteThrottled>());
      expect(h.engine.status.state, SyncState.paused);
    });

    test(
      'the root lock blocks a publish into a root-level assets folder',
      () async {
        seedMany(2);
        await h.round();
        h.remote.addFile('Noted/x.assets/a.bin', Harness.b('A'));
        Future<RoundResult>? round;
        var during = <String>[];
        await h.locks.run(h.work, () async {
          round = h.round();
          await Future<void>.delayed(const Duration(milliseconds: 400));
          during = h.tree();
        });
        expect(during, ['p0.canvas', 'p1.canvas']);
        await round;
        expect(h.has('x.assets/a.bin'), isTrue);
      },
    );

    graphTest(
      'a root deleted between the seed and the folder delta pauses at the root',
      () async {
        seedMany(2);
        h.fake.folderDeltaNotFound = true;
        h.fake.onRequest = (path) {
          if (path.endsWith('/delta')) h.remote.delete('Noted');
        };
        await h.round();
        expect(h.engine.status.state, SyncState.rootGone);
        expect(h.engine.guardQuestion, isNull);
      },
    );

    graphTest('shared-folder shortcuts are left out of the picker', () async {
      h.fake.addSpecial('Share', 'remoteItem');
      h.fake.items[h.fake.idOf('Share')]!.folder = true;
      h.remote.addFolder('Mine');
      final folders = await h.newGraph().listFolders();
      expect(folders.map((f) => f.name), ['Mine', 'Noted']);
    });
  });

  group('bookkeeping', () {
    graphTest('mismatch counts for a path that left the plan are dropped', () async {
      final id = h.remote.addFile('Noted/a.canvas', Harness.b('AAA'));
      h.fake.corruptContent = true;
      for (var i = 0; i < 3; i++) {
        await h.round();
      }
      expect(h.engine.status.state, SyncState.paused);
      h.remote.delete('Noted/a.canvas');
      await h.round();
      expect(h.engine.status.state, SyncState.idle);
      expect(readJournal()['mismatches'], isEmpty);
      expect(id, isNotEmpty);
    });

    test('files under a tracked folder removed through Files are not downloaded each poll', () async {
      h.remote.addFile('Noted/B/noted-binder.json', Harness.b('{}'));
      await h.round();
      Directory(h.path('B')).deleteSync(recursive: true);
      for (var i = 0; i < 3; i++) {
        h.remote.addFile('Noted/B/n$i.canvas', Harness.b('$i'));
      }
      await h.round();
      final before = h.contentRequests();
      await h.round();
      await h.round();
      expect(h.contentRequests(), before);
      expect(h.engine.issues, hasIssue('B/n0.canvas'));
    });

    test(
      'an answer while a round runs is applied once and does not race',
      () async {
        seedMany(6);
        await h.round();
        for (var i = 0; i < 4; i++) {
          h.remote.delete('Noted/p$i.canvas');
        }
        await h.roundsWithDelay();
        final q = h.engine.guardQuestion!;
        final a = h.engine.answerGuard(q, remove: true);
        final r = h.round();
        await Future.wait([a, r]);
        await h.round();
        expect(h.tree(), ['p4.canvas', 'p5.canvas']);
        expect(h.engine.guardQuestion, isNull);
      },
    );
  });
}

/// Folder locks that record each lock taken while another is held.
class _NestingLocks extends FolderLocks {
  final List<String> nested = [];
  final List<String> _held = [];

  @override
  Future<T> run<T>(Directory folder, Future<T> Function() job) {
    final key = FolderLocks.keyOf(folder);
    return super.run(folder, () async {
      if (_held.isNotEmpty) nested.add('${_held.last}>$key');
      _held.add(key);
      try {
        return await job();
      } finally {
        _held.removeLast();
      }
    });
  }
}

/// Refuses every coordinated call on its folder while [refuse] is set.
class _RefusingCoordinator implements StorageCoordinator {
  bool refuse = true;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    if (refuse) throw StorageBusy(StorageBusyReason.coordination, [for (final i in write.intents) i.path]);
    return body();
  }
}
