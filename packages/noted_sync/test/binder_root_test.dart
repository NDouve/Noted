// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_sync/noted_sync.dart';

import 'fake_graph.dart';
import 'harness.dart';

/// `binderRoot`: the root of the pull is one binder's own folder.
void main() {
  late Harness h;

  setUp(() async {
    h = await Harness.create(rootName: 'Trips');
    h.engine = h.newEngine(binderRoot: true);
  });
  tearDown(() => h.close());

  List<int> b(String s) => Harness.b(s);

  /// What the copy holds: each file's text, null for one that isn't held.
  Future<Map<String, String?>?> copy() async {
    final c = h.engine.binderCopy;
    if (c == null) return null;
    final out = <String, String?>{};
    for (final f in c.files) {
      if (f.path == null) {
        out[f.name] = null;
        continue;
      }
      final bytes = await File(f.path!).readAsBytes();
      expect(ContentIdentity.ofBytes(bytes), f.identity);
      out[f.name] = utf8.decode(bytes);
    }
    return out;
  }

  test('the binder file, its pages and their copies are mirrored; the inbox, '
      'assets, templates and other folders are not', () async {
    for (final n in [
      'noted-binder.json',
      'noted-binder-PC.json',
      'a.canvas',
      'a-PC.canvas',
      'a-remote-0123abcd.canvas',
      'Inbox.md',
      'notes.txt',
      'a.assets/photo.png',
      'templates/t.canvas',
      'Other/noted-binder.json',
      'Other/b.canvas',
    ]) {
      h.fake.addFile('Trips/$n', b(n));
    }
    final r = await h.round();
    expect(r.error, isNull);
    final mirrored = [
      'a-PC.canvas',
      'a-remote-0123abcd.canvas',
      'a.canvas',
      'noted-binder-PC.json',
      'noted-binder.json',
    ];
    expect(h.tree(), mirrored);
    expect(await copy(), {for (final n in mirrored) n: n});
    expect(h.contentRequests(), mirrored.length);
  });

  test('a file that isn\'t here is awaited, unless the remote refuses it, gives '
      'no checksum or keeps sending something else', () async {
    Future<(bool, bool)> state() async {
      final f = h.engine.binderCopy!.files.single;
      return (f.path != null, f.isAwaited);
    }

    h.fake.addFile('Trips/a.canvas', b('one'));
    h.fake.corruptContent = true;
    for (final awaited in [true, true, false]) {
      await h.round();
      expect(await state(), (false, awaited));
    }
    h.fake.corruptContent = false;
    await h.round();
    expect(await state(), (true, false));

    h.fake.replaceFile('Trips/a.canvas', b('two'));
    h.fake.failDownloads(status: 403, times: 1000);
    await h.round();
    expect(await state(), (false, false));

    h.fake
      ..includeHashes = false
      ..replaceFile('Trips/a.canvas', b('three'));
    await h.round();
    expect(await state(), (false, false));
  });

  test('a refused version is kept while it is listed, and with a binder root '
      'only', () async {
    h.fake
      ..addFile('Trips/a.canvas', b('one'))
      ..addFile('Trips/b.canvas', b('one'))
      ..failDownloads(status: 403, times: 1000);
    await h.round();
    expect(h.engine.refusedForTest, 2);
    for (final text in ['two', 'three']) {
      h.fake.replaceFile('Trips/a.canvas', b(text));
      await h.round();
      expect(h.engine.refusedForTest, 2, reason: text);
    }
    h.fake.delete('Trips/b.canvas');
    await h.round();
    expect(h.engine.refusedForTest, 1);

    final whole = await Harness.create();
    addTearDown(whole.close);
    whole.fake
      ..addFile('Noted/B/noted-binder.json', b('{}'))
      ..addFile('Noted/B/a.canvas', b('one'))
      ..failDownloads(status: 403, times: 1000);
    await whole.round();
    expect('${whole.issueText()}', contains('refused this file'));
    expect(whole.engine.refusedForTest, 0);
  });

  test('a file whose version moved is not held until that version is, even '
      'with the same hash', () async {
    h.fake.addFile('Trips/a.canvas', b('one'));
    await h.round();
    expect(await copy(), {'a.canvas': 'one'});
    h.fake.lookup('Trips/a.canvas')!.ver++;
    h.fake.touch('Trips/a.canvas');
    h.fake.failDownloads(status: 403);
    await h.round();
    expect(await copy(), {'a.canvas': null});
    await h.round();
    expect(await copy(), {'a.canvas': 'one'});
  });

  test('names that can not be used, names that differ in case only and '
      'shortcuts are listed as not held', () async {
    h.fake
      ..addFile('Trips/noted-binder.json', b('{}'))
      ..addFile('Trips/a:b.canvas', b('x'))
      ..addSpecial('Trips/link.canvas', 'remoteItem')
      ..addFile('Trips/p.canvas', b('p'))
      ..addFile('Trips/q.canvas', b('q'))
      ..addFolder('Trips/dir.canvas');
    h.fake.lookup('Trips/q.canvas')!.name = 'P.canvas';
    await h.round();
    expect(await copy(), {
      'noted-binder.json': '{}',
      'a:b.canvas': null,
      'dir.canvas': null,
      'link.canvas': null,
      'p.canvas': null,
      'P.canvas': null,
    });
    expect(h.tree(), ['noted-binder.json']);
  });

  test('partialRound: a listing that was not applied whole gives no copy, also '
      'after a restart, until a round finishes', () async {
    h.fake
      ..addFile('Trips/a.canvas', b('a1'))
      ..addFile('Trips/b.canvas', b('b1'));
    await h.round();
    h.fake
      ..replaceFile('Trips/a.canvas', b('a2'))
      ..replaceFile('Trips/b.canvas', b('b2'));
    for (final step in ['mapSaved', 'published', 'journalSaved']) {
      var hit = false;
      h.engine = h.newEngine(
        binderRoot: true,
        onStep: (s) {
          if (s == step && !hit) {
            hit = true;
            throw Killed(step);
          }
        },
      );
      expect((await h.round()).error, isA<Killed>());
      expect(h.engine.binderCopy, isNull, reason: step);
      h.engine = h.newEngine(binderRoot: true);
      h.fake.loseNextListing();
      expect((await h.round()).error, isNotNull);
      expect(h.engine.binderCopy, isNull, reason: 'after a restart, $step');
      await h.round();
      expect(await copy(), {'a.canvas': 'a2', 'b.canvas': 'b2'});
      h.fake
        ..replaceFile('Trips/a.canvas', b('a1'))
        ..replaceFile('Trips/b.canvas', b('b1'));
      await h.round();
      h.fake
        ..replaceFile('Trips/a.canvas', b('a2'))
        ..replaceFile('Trips/b.canvas', b('b2'));
    }
  });

  test('a round that never reached OneDrive leaves the copy with its own age, '
      'also after a restart', () async {
    h.fake.addFile('Trips/a.canvas', b('a1'));
    await h.round();
    final at = h.engine.binderCopy!.listedAt;
    h.clock.advance(const Duration(hours: 5));
    h.fake.replaceFile('Trips/a.canvas', b('a2'));
    h.engine = h.newEngine(binderRoot: true);
    h.fake.loseNextListing();
    expect((await h.round()).error, isNotNull);
    expect(h.engine.binderCopy!.listedAt, at);
    expect(await copy(), {'a.canvas': 'a1'});
    await h.round();
    expect(h.engine.binderCopy!.listedAt.isAfter(at), isTrue);
  });

  test('a copy says since when it is known to be so: not from one listing, but '
      'from a second one with nothing new', () async {
    h.fake.addFile('Trips/a.canvas', b('a1'));
    // Each listing takes a second.
    h.fake.onAnyRequest = () => h.clock.advance(const Duration(seconds: 1));
    Future<bool> known() async {
      expect((await h.round()).error, isNull);
      final c = h.engine.binderCopy!;
      return !c.since.isAfter(c.listedAt);
    }

    expect(await known(), isFalse);
    expect(await known(), isTrue);
    final since = h.engine.binderCopy!.since;
    h.engine = h.newEngine(binderRoot: true);
    expect(await known(), isTrue);
    expect(h.engine.binderCopy!.since, since, reason: 'kept over a restart');
    h.fake.replaceFile('Trips/a.canvas', b('a2'));
    expect(await known(), isFalse);
    expect(await known(), isTrue);
    expect(h.engine.binderCopy!.since.isAfter(since), isTrue);
    h.fake.rename('Trips', 'Journeys');
    expect(await known(), isFalse);
    // The clock is set back: what is known starts anew, not in the future.
    h.clock.advance(const Duration(days: -1));
    await known();
    expect(await known(), isTrue);
    h.clock.advance(const Duration(days: -1));
    expect(await known(), isTrue);
  });

  for (final (what, pass) in <(String, void Function(FakeGraph g))>[
    (
      'a page that came and went',
      (g) => g
        ..addFile('Trips/b.canvas', b('b'))
        ..delete('Trips/b.canvas'),
    ),
    (
      'the deletion of an item nobody knows',
      (g) => g.logRaw({'id': 'unknown', 'deleted': <String, dynamic>{}}),
    ),
    ('a page that was only touched', (g) => g.touch('Trips/a.canvas')),
  ]) {
    test('$what between two equal listings: what is known starts anew', () async {
      h.fake.addFile('Trips/a.canvas', b('a1'));
      h.fake.onAnyRequest = () => h.clock.advance(const Duration(seconds: 1));
      await h.round();
      await h.round();
      final before = h.engine.binderCopy!;
      expect(before.since.isAfter(before.listedAt), isFalse);
      pass(h.fake);
      await h.round();
      final after = h.engine.binderCopy!;
      expect(await copy(), {'a.canvas': 'a1'});
      expect(after.since.isAfter(before.listedAt), isTrue);
      expect(after.since.isAfter(after.listedAt), isTrue);
      await h.round();
      expect(h.engine.binderCopy!.since, after.since);
      expect(
        h.engine.binderCopy!.since.isAfter(h.engine.binderCopy!.listedAt),
        isFalse,
      );
    });
  }

  test('a removed page leaves the copy at once, and its file when the guard '
      'question is answered', () async {
    h.fake
      ..addFile('Trips/a.canvas', b('a'))
      ..addFile('Trips/b.canvas', b('b'));
    await h.round();
    h.fake.delete('Trips/b.canvas');
    await h.round();
    expect(await copy(), {'a.canvas': 'a'});
    expect(h.has('b.canvas'), isTrue);
    h.clock.advance(const Duration(seconds: 31));
    await h.round();
    final q = h.engine.guardQuestion!;
    expect(h.engine.binderCopy, isNull);
    await h.engine.answerGuard(q, remove: true);
    expect(await copy(), {'a.canvas': 'a'});
    expect(h.has('b.canvas'), isFalse);
  });

  test('the folder keeps its name after a rename on OneDrive', () async {
    h.fake.addFile('Trips/a.canvas', b('a'));
    await h.round();
    expect(h.engine.binderCopy!.name, 'Trips');
    h.fake.rename('Trips', 'Journeys');
    await h.round();
    expect(h.engine.binderCopy!.name, 'Journeys');
  });

  for (final name in ['tmp', 'base', 'keep']) {
    for (final hasRun in [false, true]) {
      test('nothing is written or deleted behind a link at $name '
          '${hasRun ? 'between two rounds' : 'at the start'}', () async {
        final elsewhere = Directory('${h.base.path}/elsewhere')..createSync();
        File('${elsewhere.path}/mine.txt').writeAsStringSync('mine');
        h.fake.addFile('Trips/a.canvas', b('a'));
        final at = Directory('${h.state.path}/$name');
        if (hasRun) {
          await h.round();
          if (at.existsSync()) at.deleteSync(recursive: true);
          h.fake.replaceFile('Trips/a.canvas', b('two'));
        }
        h.state.createSync(recursive: true);
        if (Platform.isWindows) {
          String windows(String path) => path.replaceAll('/', r'\');
          final made = Process.runSync('cmd', [
            '/c',
            'mklink',
            '/J',
            windows(at.path),
            windows(elsewhere.path),
          ]);
          expect(made.exitCode, 0, reason: '${made.stderr}');
        } else {
          Link(at.path).createSync(elsewhere.path);
        }
        addTearDown(() => Link(at.path).deleteSync());
        final asked = h.fake.requestCount;
        await h.round();
        expect(h.engine.status.state, SyncState.journalUnreadable);
        expect(h.fake.requestCount, asked);
        expect(elsewhere.listSync().single.path, endsWith('mine.txt'));
      });
    }
  }

  test('without the option the journal has none of its fields, and there is no '
      'copy to ask for', () async {
    h.engine = h.newEngine();
    h.fake.addFile('Trips/a.canvas', b('a'));
    await h.round();
    final journal =
        jsonDecode(File('${h.state.path}/journal.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(journal.keys, isNot(contains('applying')));
    expect(journal.keys, isNot(contains('listedAt')));
    expect(journal.keys, isNot(contains('since')));
    expect((journal['map'] as Map)[h.rootId]['n'], '');
    expect(
      (journal['map'] as Map)[h.fake.idOf('Trips/a.canvas')]['c'],
      startsWith('c'),
    );
    expect(h.engine.binderCopy, isNull);
  });
}
