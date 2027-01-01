// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/exclusive_move.dart' show debugCreateFolderErrno, debugNoFolderIdentity;
import 'package:noted_sync/noted_sync.dart';

import 'harness.dart';

/// Who owns a binder's folder (`PullEngine.claimBinderFolder`): asked once per
/// round, before the first row that touches the folder.
void main() {
  for (final kind in RemoteKind.values) {
    group(kind.label, () => _cases(kind));
  }
}

/// A host's claims: what was asked for, and what is held now.
class ClaimHost {
  final List<String> asked = [];
  final List<String> held = [];

  /// Whether another holder has every name.
  bool taken = false;
  bool valid = true;
  void Function(String path)? onClaim;
  bool Function()? onValid;

  Future<BinderFolderClaim?> claim(String path) async {
    asked.add(path);
    onClaim?.call(path);
    if (taken) return null;
    held.add(path);
    return (valid: () => valid && (onValid?.call() ?? true) && held.contains(path), release: () => held.remove(path));
  }

  List<String> get askedNames => [for (final p in asked) p.split(RegExp(r'[\\/]')).last];
}

const String _refusal = 'is already on this device; move or rename it to sync this binder';

void _cases(RemoteKind kind) {
  // A rename must keep the id (not on path ids).
  void renameTest(Object description, dynamic Function() body) {
    if (kind != RemoteKind.davPath) test(description, body);
  }

  late Harness h;
  late ClaimHost host;

  /// A new engine (a restart) with the host's claims.
  void engine([void Function(String step)? onStep]) =>
      h.engine = h.newEngine(onStep: onStep, claimBinderFolder: host.claim);

  /// The same, running [action] the first time [step] is reached.
  void at(String step, void Function() action) {
    var done = false;
    engine((s) {
      if (s != step || done) return;
      done = true;
      action();
    });
  }

  /// The same, throwing at [step], as a kill there.
  void killAt(String step) => at(step, () => throw Killed(step));

  setUp(() async {
    h = await Harness.create(kind: kind);
    host = ClaimHost();
    engine();
  });
  tearDown(() async {
    debugNoFolderIdentity = false;
    debugCreateFolderErrno = null;
    expect(host.held, isEmpty, reason: 'every claim is released when its round ends');
    await h.close();
  });

  void seedBinder([String name = 'B1']) {
    h.remote.addFile('Noted/$name/noted-binder.json', Harness.b('{}'));
    h.remote.addFile('Noted/$name/b.canvas', Harness.b('B'));
  }

  Map<String, dynamic> journal() =>
      jsonDecode(syncJournalFile(h.state).readAsStringSync()) as Map<String, dynamic>;

  /// The journal's folders and files under the top folder [k].
  List<String> owned(String k) => [
    for (final part in ['folders', 'files'])
      for (final p in (journal()[part] as Map).keys)
        if (p == k || '$p'.startsWith('$k/')) '$p',
  ];

  Directory dir(String rel) => Directory(h.path(rel));

  /// Puts another, empty folder in the place of [rel].
  void exchange(String rel) {
    dir(rel).renameSync('${h.base.path}/moved-${rel.replaceAll('/', '_')}');
    dir(rel).createSync();
  }

  Matcher refuses(String name) => contains('A folder named "$name" $_refusal');
  String issues() => h.issueText().join('\n');

  group('findings of verification 3', () {
    test('R-2. a folder that arrives during an earlier file\'s download is never adopted, and a later remote change does not replace its page', () async {
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      seedBinder();
      at('downloaded', () => h.write('B1/b.canvas', 'B'));
      await h.round();
      expect(owned('b1'), isEmpty);
      h.remote.replaceFile('Noted/B1/b.canvas', Harness.b('B v2'));
      await h.round();
      expect(h.read('B1/b.canvas'), 'B');
      expect(h.tree(), ['B1/b.canvas', 'a.canvas']);
      expect(issues(), refuses('B1'));
    });

    for (final restart in [false, true]) {
      test('R-3. a folder exchanged before the first publication stays refused in later rounds${restart ? ', after a restart' : ''}', () async {
        seedBinder();
        at('blobWritten', () {
          exchange('B1');
          h.write('B1/theirs.txt', 'theirs');
        });
        await h.round();
        expect(h.tree(), ['B1/theirs.txt']);
        expect(owned('b1'), isEmpty);
        if (restart) engine();
        await h.round();
        expect(h.tree(), ['B1/theirs.txt']);
        expect(owned('b1'), isEmpty);
        expect(issues(), refuses('B1'));
      });
    }

    for (final name in ['Templates', 'Plans.assets', 'B1']) {
      test('R-4. the startup sweep leaves an untracked folder named $name alone', () async {
        seedBinder(name);
        h.write('$name/p.canvas.77-1-2.cas-old', 'old');
        await h.round();
        expect(h.tree(), ['$name/p.canvas.77-1-2.cas-old']);
        expect(issues(), refuses(name));
      });
    }
  });

  group('findings of discovery 3', () {
    test('R-1. an untracked folder holding a matching page is refused as a whole, with no claim taken: not adopted, not replaced', () async {
      seedBinder();
      h.write('B1/b.canvas', 'B');
      await h.round();
      expect(h.tree(), ['B1/b.canvas']);
      expect(owned('b1'), isEmpty);
      expect(issues(), refuses('B1'));
      h.remote.replaceFile('Noted/B1/b.canvas', Harness.b('B v2'));
      await h.round();
      expect(h.read('B1/b.canvas'), 'B');
      expect(host.asked, isEmpty);
    });

    test('R-1. a refused folder is one issue; the pages in it are not listed', () async {
      seedBinder('plans');
      h.write('plans/mine.canvas', 'mine');
      await h.round();
      expect(h.issueText(), [refuses('plans')]);
    });

    for (final (how, change) in [
      ('exchanged for another empty folder', exchangeB1),
      ('given a file', fileInB1),
      ('removed', removeB1),
    ]) {
      test('R-2. the made folder $how during the first download: nothing is published, and the claim was held meanwhile', () async {
        seedBinder();
        List<String>? heldThen;
        at('blobWritten', () {
          heldThen = List.of(host.held);
          change(h);
        });
        await h.round();
        expect(heldThen, hasLength(1));
        expect(h.tree(), how == 'given a file' ? ['B1/theirs.txt'] : isEmpty);
        expect(owned('b1'), isEmpty);
        expect(host.askedNames, ['B1'], reason: 'one answer a round');
      });
    }

    test('R-2. exchanged between the first publication and its save for a folder with the same file: not recorded, and that file is left', () async {
      seedBinder();
      at('published', () {
        exchangeB1(h);
        h.write('B1/b.canvas', 'B');
      });
      await h.round();
      expect(owned('b1'), isEmpty);
      expect(h.tree(), ['B1/b.canvas']);
      await h.round();
      expect(owned('b1'), isEmpty);
      expect(issues(), refuses('B1'));
    });

    for (final restart in [false, true]) {
      test('R-3. a journal save that fails on the first file leaves nothing recorded and the folder empty; the next round ${restart ? 'after a restart ' : ''}makes it again', () async {
        seedBinder();
        h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
        at('published', () => blockJournal(h));
        final r = await h.round();
        expect(r.error, isA<FileSystemException>());
        expect(host.held, isEmpty);
        expect(owned('b1'), isEmpty);
        expect(dir('B1').listSync(recursive: true), isEmpty);
        unblockJournal(h);
        if (restart) engine();
        expect((await h.round()).error, isNull);
        expect(h.tree(), ['B1/b.assets/x.bin', 'B1/b.canvas', 'B1/noted-binder.json']);
        expect(h.engine.issues, isEmpty);
      });

      test('R-3. files put in the folder after that failed save: refused${restart ? ' after a restart' : ''}', () async {
        seedBinder();
        at('published', () => blockJournal(h));
        await h.round();
        unblockJournal(h);
        if (restart) engine();
        h.write('B1/mine.txt', 'mine');
        await h.round();
        expect(h.tree(), ['B1/mine.txt']);
        expect(issues(), refuses('B1'));
      });
    }

    test('R-4. the startup sweep still puts back what an owned folder has set aside, a binder\'s, the templates\' and a page\'s attachments', () async {
      seedBinder();
      h.remote.addFile('Noted/a.canvas', Harness.b('A'));
      h.remote.addFile('Noted/a.assets/i.png', Harness.b('I'));
      h.remote.addFile('Noted/templates/t.canvas', Harness.b('T'));
      await h.round();
      final before = h.tree();
      const files = ['B1/b.canvas', 'a.assets/i.png', 'templates/t.canvas'];
      for (final f in files) {
        h.file(f).renameSync('${h.path(f)}.77-1-2.cas-old');
      }
      engine();
      await h.round();
      expect(h.tree(), before);
    });
  });

  group('making the folder', () {
    test('a missing binder folder is made under one claim, held through its downloads', () async {
      seedBinder();
      final during = <int>[];
      h.remote.onAnyRequest = () => during.add(host.held.length);
      final r = await h.round();
      expect(r.error, isNull);
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json']);
      expect(host.askedNames, ['B1']);
      expect(during.last, 1);
      expect(owned('b1'), ['b1', 'b1/noted-binder.json', 'b1/b.canvas']);
      await h.round();
      expect(host.askedNames, ['B1'], reason: 'the journal owns it now');
    });

    test('no folder lock is held during a request or a claim', () async {
      seedBinder();
      seedBinder('B2');
      var violations = 0;
      void look() {
        if (h.locks.busyCount != 0) violations++;
      }

      h.remote.onAnyRequest = look;
      host.onClaim = (_) => look();
      await h.round();
      expect(host.asked, hasLength(2));
      expect(violations, 0);
    });

    test('a name the host holds waits and makes nothing, then is made', () async {
      seedBinder();
      host.taken = true;
      await h.round();
      expect(dir('B1').existsSync(), isFalse);
      expect(host.askedNames, ['B1'], reason: 'one answer for both files');
      expect(issues(), allOf(contains('The name "B1" is taken on this device'), contains('rename the binder')));
      host.taken = false;
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json']);
    });

    test('a claim that throws is an issue with its message, and is not asked again in the round', () async {
      seedBinder();
      host.onClaim = (_) => throw const FileSystemException('denied', 'x');
      await h.round();
      expect(issues(), allOf(contains('Can\'t make the folder: denied'), isNot(contains('FileSystemException'))));
      expect(host.asked, hasLength(1));
      expect(h.tree(), isEmpty);
    });

    test('a claim that lapses makes nothing; one that lapses during the download publishes nothing, and a later round completes', () async {
      seedBinder();
      host.valid = false;
      await h.round();
      expect(dir('B1').existsSync(), isFalse);
      expect(issues(), contains('it is tried again at the next check'));
      host.valid = true;
      at('blobWritten', () => host.valid = false);
      await h.round();
      expect(h.tree(), isEmpty);
      expect(owned('b1'), isEmpty);
      host.valid = true;
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json']);
    });

    test('a folder that arrives as the claim is given is refused', () async {
      seedBinder();
      host.onClaim = (_) => h.write('B1/theirs.txt', 'theirs');
      await h.round();
      expect(h.tree(), ['B1/theirs.txt']);
      expect(issues(), refuses('B1'));
    });

    test('every claim is let go when the round dies, one that throws on release included', () async {
      seedBinder();
      seedBinder('B2');
      killAt('mapSaved');
      await h.round();
      final released = <String>[];
      var saves = 0;
      h.engine = h.newEngine(
        onStep: (s) {
          if (s == 'journalSaved' && ++saves == 3) throw Killed(s);
        },
        claimBinderFolder: (path) async => (
          valid: () => true,
          release: () {
            released.add(path);
            throw StateError('release');
          },
        ),
      );
      expect((await h.round()).error, isA<Killed>());
      expect(released, hasLength(2));
    });

    test('without the callback an existing folder is adopted and swept, as before', () async {
      seedBinder();
      h.write('B1/mine.txt', 'mine');
      h.write('B1/b.canvas.77-1-2.cas-old', 'B');
      h.engine = h.newEngine();
      final r = await h.round();
      expect(r.error, isNull);
      expect(h.tree(), ['B1/b.canvas', 'B1/mine.txt', 'B1/noted-binder.json']);
    });
  });

  group('an interrupted first pull', () {
    for (final identity in [true, false]) {
      test('leaves an empty folder that is taken over${identity ? '' : ' on a volume that gives no identity'}', () async {
        debugNoFolderIdentity = !identity;
        seedBinder();
        h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
        List<FileSystemEntity>? there;
        at('downloaded', () {
          there = dir('B1').listSync();
          throw Killed('downloaded');
        });
        expect((await h.round()).error, isA<Killed>());
        expect(owned('b1'), isEmpty);
        expect(there, isEmpty, reason: 'made, with nothing in it, not even a folder');
        engine();
        await h.round();
        expect(h.tree(), ['B1/b.assets/x.bin', 'B1/b.canvas', 'B1/noted-binder.json']);
        expect(h.engine.issues, isEmpty);
      });

      test('a publication that fails after the binder file is recorded: the next round finishes${identity ? '' : ' (no identity)'}', () async {
        debugNoFolderIdentity = !identity;
        h.remote.addFile('Noted/B1/noted-binder.json', Harness.b('{}'));
        h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
        var lapsed = false;
        at('downloaded', () => host.onValid = () {
          // Lapses once, when the folder below is made.
          if (dir('B1/b.assets').existsSync() && !lapsed) {
            lapsed = true;
            return false;
          }
          return true;
        });
        await h.round();
        expect(lapsed, isTrue);
        expect(owned('b1'), ['b1', 'b1/noted-binder.json']);
        // Without identity the empty folder can't be told from another, and stays.
        expect(dir('B1/b.assets').existsSync(), !identity);
        await h.round();
        expect(h.tree(), ['B1/b.assets/x.bin', 'B1/noted-binder.json']);
      });
    }

    test('a set-aside file someone put in the made folder before its first file: refused, and not swept in the next round', () async {
      seedBinder();
      at('blobWritten', () => h.write('B1/p.canvas.77-1-2.cas-old', 'old'));
      await h.round();
      await h.round();
      expect(h.tree(), ['B1/p.canvas.77-1-2.cas-old']);
      expect(issues(), refuses('B1'));
    });

    test('a folder with anything in it is refused: an empty folder, a hidden file, or a link in its place', () async {
      seedBinder();
      dir('B1/sub').createSync(recursive: true);
      await h.round();
      expect(issues(), refuses('B1'));
      dir('B1/sub').deleteSync();
      h.write('B1/.hidden', '');
      await h.round();
      expect(issues(), refuses('B1'));
      expect(h.tree(), ['B1/.hidden']);
      dir('B1').deleteSync(recursive: true);
      final target = Directory('${h.base.path}/target')..createSync();
      try {
        Link(h.path('B1')).createSync(target.path);
      } on FileSystemException {
        markTestSkipped('links can not be made here');
        return;
      }
      await h.round();
      expect(issues(), refuses('B1'));
      expect(target.listSync(), isEmpty);
      expect(host.asked, isEmpty);
    });

    test('an empty folder that can\'t be made again waits, and is made in a later round', () async {
      seedBinder();
      dir('B1').createSync();
      debugCreateFolderErrno = Platform.isWindows ? 32 : 11;
      await h.round();
      expect(issues(), contains('busy'));
      expect(owned('b1'), isEmpty);
      debugCreateFolderErrno = null;
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json']);
    });

    test('known limit: killed between the first publication and its save, and the remote\'s binder file changed before the restart: refused until it is moved', () async {
      seedBinder();
      killAt('published');
      await h.round();
      expect(h.tree(), ['B1/noted-binder.json']);
      expect(owned('b1'), isEmpty);
      h.remote.replaceFile('Noted/B1/noted-binder.json', Harness.b('{"v":2}'));
      engine();
      await h.round();
      expect(h.tree(), ['B1/noted-binder.json']);
      expect(issues(), refuses('B1'));
      dir('B1').renameSync('${h.base.path}/moved');
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json']);
    });
  });

  group('a folder no record names that holds this binder\'s own file', () {
    /// As after the state folder was lost: the working copy stays.
    void loseJournal() {
      h.state.deleteSync(recursive: true);
      engine();
      host.asked.clear();
    }

    Future<void> pulledThenLost() async {
      seedBinder();
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
      await h.round();
      loseJournal();
    }

    test('is this binder: matching files are recorded, missing ones arrive, no claim is asked, and later changes apply', () async {
      await pulledThenLost();
      h.file('B1/c.canvas').deleteSync();
      final r = await h.round();
      expect(r.error, isNull);
      expect(h.engine.issues, isEmpty);
      expect(h.tree(), ['B1/b.assets/x.bin', 'B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json']);
      expect(host.asked, isEmpty);
      h.remote.replaceFile('Noted/B1/b.canvas', Harness.b('B v2'));
      await h.round();
      expect(h.read('B1/b.canvas'), 'B v2');
    });

    test('a page changed here is left as it is and listed, whatever the remote does, and the others are pulled', () async {
      await pulledThenLost();
      h.write('B1/b.canvas', 'B edited here');
      h.remote.replaceFile('Noted/B1/noted-binder.json', Harness.b('{}'));
      for (var i = 0; i < 2; i++) {
        await h.round();
        expect(h.read('B1/b.canvas'), 'B edited here');
        expect(h.engine.issues, hasIssue('B1/b.canvas'));
        expect(issues(), contains('A different file is already here; left alone'));
        expect(owned('b1'), isNot(contains('b1/b.canvas')));
        h.remote.replaceFile('Noted/B1/b.canvas', Harness.b('B v2'));
        h.remote.replaceFile('Noted/B1/c.canvas', Harness.b('C v2'));
      }
      expect(h.read('B1/c.canvas'), 'C v2');
      expect(h.tree().where((p) => p.contains('-conflict-') || p.contains('-recovered-')), isEmpty);
    });

    for (final (how, change) in <(String, void Function(Harness))>[
      ('gone', (h) => h.file('B1/noted-binder.json').deleteSync()),
      ('different', (h) => h.write('B1/noted-binder.json', '[]')),
      ('empty', (h) => h.write('B1/noted-binder.json', '')),
      ('a folder', (h) {
        h.file('B1/noted-binder.json').deleteSync();
        Directory(h.path('B1/noted-binder.json')).createSync();
      }),
      ('a stub', (h) {
        h.file('B1/noted-binder.json').deleteSync();
        h.write('B1/.noted-binder.json.icloud', '');
      }),
      ('a link', (h) {
        h.file('B1/noted-binder.json').renameSync('${h.base.path}/binder');
        Link(h.path('B1/noted-binder.json')).createSync('${h.base.path}/binder');
      }),
    ]) {
      test('stays refused when that file is $how', () async {
        await pulledThenLost();
        try {
          change(h);
        } on FileSystemException {
          markTestSkipped('links can not be made here');
          return;
        }
        h.file('B1/c.canvas').deleteSync();
        final before = h.tree();
        await h.round();
        expect(h.tree(), before);
        expect(owned('b1'), isEmpty);
        expect(issues(), refuses('B1'));
      });
    }

    test('stays refused when that file is empty on both sides: it names no binder', () async {
      await pulledThenLost();
      h.write('B1/noted-binder.json', '');
      h.remote.replaceFile('Noted/B1/noted-binder.json', const []);
      await h.round();
      expect(owned('b1'), isEmpty);
      expect(issues(), refuses('B1'));
    });

    for (final restart in [false, true]) {
      final again = restart ? 'after a restart' : 'on the same engine';

      /// Two more rounds: the folder stays as [tree], unowned and refused.
      Future<void> staysRefused(List<String> tree) async {
        for (var i = 0; i < 2; i++) {
          if (restart) engine();
          expect((await h.round()).error, isNull);
          expect(h.tree(), tree);
          expect(owned('b1'), isEmpty);
          expect(issues(), refuses('B1'));
        }
      }

      // The first row and a later one: what is missing here is downloaded.
      for (final page in ['b.canvas', 'c.canvas']) {
        test('its file changed while $page is downloaded: nothing is published there, then or later $again', () async {
          await pulledThenLost();
          h.file('B1/$page').deleteSync();
          at('blobWritten', () => h.write('B1/noted-binder.json', '[]'));
          final before = h.tree();
          await h.round();
          expect(h.tree(), before);
          expect(owned('b1'), isEmpty);
          await staysRefused(before);
        });

        test('the folder exchanged for an unrelated one while $page is downloaded: nothing is published there, then or later $again', () async {
          await pulledThenLost();
          h.file('B1/$page').deleteSync();
          at('blobWritten', () {
            exchange('B1');
            h.write('B1/mine.txt', 'mine');
          });
          await h.round();
          expect(h.tree(), ['B1/mine.txt']);
          await staysRefused(['B1/mine.txt']);
        });
      }

      test('the folder exchanged for another with the same file while a page is downloaded: nothing is published that round; $again it is this binder too', () async {
        await pulledThenLost();
        h.file('B1/c.canvas').deleteSync();
        at('blobWritten', () {
          exchange('B1');
          h.write('B1/noted-binder.json', '{}');
        });
        await h.round();
        expect(h.tree(), ['B1/noted-binder.json']);
        expect(owned('b1'), isEmpty);
        if (restart) engine();
        await h.round();
        expect(h.tree(), ['B1/b.assets/x.bin', 'B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json']);
      });

      test('the first save fails and the folder is then exchanged: nothing is written into the other one $again', () async {
        await pulledThenLost();
        h.file('B1/b.canvas').deleteSync();
        // A page before the folder's rows, so the folder's first save is what fails.
        h.remote.addFile('Noted/a.canvas', Harness.b('A'));
        at('journalSaved', () => blockJournal(h));
        expect((await h.round()).error, isA<FileSystemException>());
        expect(owned('b1'), isEmpty);
        exchange('B1');
        h.write('B1/mine.txt', 'mine');
        unblockJournal(h);
        await staysRefused(['B1/mine.txt', 'a.canvas']);
      });

      test('the save of a downloaded page fails and the folder is then exchanged: its binder file is not written into the other one $again', () async {
        await pulledThenLost();
        h.file('B1/b.canvas').deleteSync();
        at('published', () => blockJournal(h));
        expect((await h.round()).error, isA<FileSystemException>());
        exchange('B1');
        h.write('B1/mine.txt', 'mine');
        unblockJournal(h);
        if (!restart) {
          await staysRefused(['B1/mine.txt']);
          return;
        }
        // Known limit: the binder file's record was saved, and the journal owns
        // a name, not a folder.
        expect(owned('b1'), allOf(contains('b1/noted-binder.json'), isNot(contains('b1/b.canvas'))));
        engine();
        await h.round();
        expect(h.has('B1/noted-binder.json'), isFalse);
      });

      test('the save of a downloaded page fails: the next round $again records it', () async {
        await pulledThenLost();
        h.file('B1/b.canvas').deleteSync();
        at('published', () => blockJournal(h));
        expect((await h.round()).error, isA<FileSystemException>());
        unblockJournal(h);
        if (restart) engine();
        await h.round();
        expect(h.engine.issues, isEmpty);
        expect(owned('b1'), containsAll(['b1/b.canvas', 'b1/c.canvas', 'b1/noted-binder.json']));
      });
    }

    test('its file is recorded with the folder in one save, before anything else there', () async {
      await pulledThenLost();
      h.file('B1/b.canvas').deleteSync();
      dir('B1/b.assets').deleteSync(recursive: true);
      List<String>? then;
      at('downloaded', () => then = owned('b1'));
      await h.round();
      expect(then, ['b1', 'b1/noted-binder.json']);
    });

    test('its file changed before a folder is made in it: none is made', () async {
      await pulledThenLost();
      dir('B1/b.assets').deleteSync(recursive: true);
      engine((s) {
        if (s == 'journalSaved') h.write('B1/noted-binder.json', '[]');
      });
      h.file('B1/b.canvas').deleteSync();
      h.file('B1/c.canvas').deleteSync();
      h.remote.addFile('Noted/B1/a.canvas', Harness.b('A'));
      for (var i = 0; i < 3; i++) {
        if (i == 2) engine();
        await h.round();
        expect(h.tree(), ['B1/a.canvas', 'B1/noted-binder.json']);
        expect(dir('B1/b.assets').existsSync(), isFalse);
        expect(owned('b1'), isEmpty);
      }
    });

    test('a file an interrupted replace set aside there is put back in the next round', () async {
      await pulledThenLost();
      h.file('B1/b.canvas').renameSync('${h.path('B1/b.canvas')}.77-1-2.cas-old');
      await h.round();
      await h.round();
      expect(h.tree(), ['B1/b.assets/x.bin', 'B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json']);
      expect(h.engine.issues, isEmpty);
    });

    test('a compare the remote refuses holds it for the round, and the next round answers', () async {
      await pulledThenLost();
      h.file('B1/c.canvas').deleteSync();
      h.remote.failDownloads(status: 403);
      expect((await h.round()).error, isNull);
      if (!h.engine.driver.caps.serverHash) {
        expect(owned('b1'), isEmpty);
        expect(h.has('B1/c.canvas'), isFalse);
        expect(issues(), allOf(contains('Can\'t tell yet'), isNot(refuses('B1'))));
      }
      await h.round();
      expect(h.has('B1/c.canvas'), isTrue);
      expect(h.engine.issues, isEmpty);
    });

    test('no folder lock is held while its file is compared', () async {
      await pulledThenLost();
      var violations = 0;
      h.remote.onAnyRequest = () {
        if (h.locks.busyCount != 0) violations++;
      };
      await h.round();
      expect(h.engine.issues, isEmpty);
      expect(violations, 0);
    });
  });

  group('a kill at each step of a first pull', () {
    const all = ['B1/b.assets/x.bin', 'B1/b.canvas', 'B1/noted-binder.json'];
    for (final step in ['downloaded', 'blobWritten', 'published', 'journalSaved']) {
      for (var nth = 1; nth <= (step == 'blobWritten' ? 2 : 3); nth++) {
        test('$step, time $nth: a restarted engine finishes', () async {
          seedBinder();
          h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
          var seen = 0;
          engine((s) {
            if (s == step && ++seen == nth) throw Killed(s);
          });
          expect((await h.round()).error, isA<Killed>());
          engine();
          expect((await h.round()).error, isNull);
          expect(h.tree(), all);
          expect(h.engine.issues, isEmpty);
        });
      }
    }

    test('a binder file the remote refuses holds the whole binder, on one download, until it is given', () async {
      seedBinder();
      h.remote.failDownloads(status: 403);
      final before = h.remote.downloadCount;
      expect((await h.round()).error, isNull);
      expect(h.remote.downloadCount - before, lessThanOrEqualTo(1));
      expect(dir('B1').listSync(), isEmpty);
      expect(h.engine.issues, hasIssue('B1/noted-binder.json'));
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json']);
      expect(h.engine.issues, isEmpty);
    });

    test('nothing is published before the binder file', () async {
      seedBinder();
      h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
      final order = <List<String>>[];
      engine((s) {
        if (s == 'published') order.add(h.tree());
      });
      await h.round();
      expect(order.first, ['B1/noted-binder.json']);
      expect(order, hasLength(3));
    });
  });

  group('later in the round that made it', () {
    void seedMore() {
      seedBinder();
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      h.remote.addFile('Noted/B1/p.assets/x.bin', Harness.b('X'));
    }

    test('a matching file someone put there is not adopted, and holds the rest of the folder', () async {
      seedMore();
      at('journalSaved', () => h.write('B1/c.canvas', 'C'));
      expect((await h.round()).error, isNull);
      expect(h.tree(), ['B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json']);
      expect(owned('b1'), ['b1', 'b1/noted-binder.json', 'b1/b.canvas']);
      expect(h.engine.issues, hasIssue('B1/c.canvas'));
    });

    test('a folder someone put below it holds the rest of the folder', () async {
      seedMore();
      at('journalSaved', () => dir('B1/p.assets').createSync());
      expect((await h.round()).error, isNull);
      expect(h.tree(), ['B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json']);
      expect(owned('b1'), isNot(contains('b1/p.assets')));
      expect(h.engine.issues, hasIssue('B1/p.assets'));
    });

    test('exchanged after its first file: nothing more is published', () async {
      seedMore();
      at('journalSaved', () {
        exchange('B1');
        h.write('B1/b.canvas', 'B');
      });
      expect((await h.round()).error, isNull);
      expect(h.tree(), ['B1/b.canvas']);
    });

    test('its files gone, under the same identity: nothing more is published', () async {
      seedMore();
      at('journalSaved', () => h.file('B1/noted-binder.json').deleteSync());
      expect((await h.round()).error, isNull);
      expect(h.tree(), isEmpty);
    });

    // The journal owns a name, so a folder found to be another one must not stay
    // owned: the next round, and the next engine, has to recognise or claim it.
    for (final restart in [false, true]) {
      final again = restart ? ', after a restart' : '';
      const whole = ['B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json', 'B1/p.assets/x.bin'];

      /// [times] reached [step] in this engine: [action] runs the last time.
      void atNth(String step, int times, void Function() action) {
        var n = 0;
        engine((s) {
          if (s == step && ++n == times) action();
        });
      }

      Future<void> next() async {
        if (restart) engine();
        expect((await h.round()).error, isNull);
      }

      for (final (point, nth) in [('after its first file', 1), ('after its last file', 4)]) {
        test('exchanged $point: the other folder is refused and left alone in later rounds, and the binder is made once it is gone$again', () async {
          seedMore();
          atNth('journalSaved', nth, () {
            exchange('B1');
            h.write('B1/b.canvas', 'B');
          });
          expect((await h.round()).error, isNull);
          for (var i = 0; i < 2; i++) {
            await next();
            expect(h.tree(), ['B1/b.canvas']);
            expect(owned('b1'), isEmpty);
            expect(issues(), refuses('B1'));
          }
          h.remote.replaceFile('Noted/B1/b.canvas', Harness.b('B v2'));
          await next();
          h.remote.delete('Noted/B1/b.canvas');
          if (restart) engine();
          await h.roundsWithDelay();
          expect(h.read('B1/b.canvas'), 'B');
          expect(h.tree(), ['B1/b.canvas']);
          dir('B1').renameSync('${h.base.path}/theirs');
          host.asked.clear();
          await next();
          expect(host.askedNames, ['B1']);
          expect(h.tree(), ['B1/c.canvas', 'B1/noted-binder.json', 'B1/p.assets/x.bin']);
          expect(h.engine.issues, isEmpty);
        });
      }

      test('exchanged, and its own folder is back: it is recognised and completed$again', () async {
        seedMore();
        atNth('journalSaved', 1, () => exchange('B1'));
        expect((await h.round()).error, isNull);
        dir('B1').deleteSync();
        Directory('${h.base.path}/moved-B1').renameSync(h.path('B1'));
        host.asked.clear();
        await next();
        expect(host.asked, isEmpty);
        expect(h.tree(), whole);
        expect(h.engine.issues, isEmpty);
      });

      test('its files gone, under the same identity: it is made again under a fresh claim$again', () async {
        seedMore();
        atNth('journalSaved', 1, () => h.file('B1/noted-binder.json').deleteSync());
        expect((await h.round()).error, isNull);
        expect(owned('b1'), isEmpty);
        host.asked.clear();
        await next();
        expect(host.askedNames, ['B1']);
        expect(h.tree(), whole);
        expect(h.engine.issues, isEmpty);
      });

      for (final (point, step, old) in [
        ('while a page is moved into it from the binder\'s old folder', 'movingWritten', ['B1/b.assets/x.bin', 'B1/b.canvas', 'B1/noted-binder.json']),
        ('after a page was moved into it from the binder\'s old folder', 'keepDeleted', ['B1/b.assets/x.bin', 'B1/noted-binder.json']),
      ]) {
        renameTest('exchanged $point: what is still in that stays there and recorded$again', () async {
          seedBinder();
          h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
          await h.round();
          h.write('B1/b.canvas', 'B edited here');
          h.remote.rename('Noted/B1', 'B2');
          at(step, () {
            exchange('B2');
            h.write('B2/mine.txt', 'mine');
          });
          expect((await h.round()).error, isNull);
          await next();
          expect(h.tree(), [...old, 'B2/mine.txt']);
          expect(owned('b2'), isEmpty);
          expect(owned('b1'), containsAll([for (final p in old) p.toLowerCase()]));
          expect((journal()['files'] as Map)['b1/b.assets/x.bin']['ret'], isFalse);
          expect(issues(), refuses('B2'));
          final moved = File('${h.base.path}/moved-B2/b.canvas');
          expect(moved.readAsStringSync(), 'B edited here');
        });
      }

      test('its claim lapsed while the folder stayed the same: it stays owned$again', () async {
        seedMore();
        atNth('journalSaved', 1, () => host.valid = false);
        expect((await h.round()).error, isNull);
        expect(owned('b1'), ['b1', 'b1/noted-binder.json']);
        host.valid = true;
        await next();
        expect(h.tree(), whole);
        expect(h.engine.issues, isEmpty);
      });
    }

    // What the journal on disk holds when the round's end can't be saved, or a
    // kill comes before it.
    for (final (end, kill) in [('the journal can\'t be saved at its end', false), ('a kill comes before its end', true)]) {
      for (final (point, nth) in [('its first file', 1), ('its last file', 4)]) {
        test('exchanged after $point, and $end: after a restart the other folder is refused and left alone', () async {
          seedMore();
          var saves = 0;
          engine((s) {
            if (s != 'journalSaved' || ++saves != nth) return;
            exchange('B1');
            h.write('B1/b.canvas', 'B');
            blockJournal(h);
            if (kill) throw Killed(s);
          });
          await h.round();
          unblockJournal(h);
          expect(owned('b1'), contains('b1/noted-binder.json'), reason: 'the journal on disk is the old one');
          engine();
          for (var i = 0; i < 2; i++) {
            expect((await h.round()).error, isNull);
            expect(h.tree(), ['B1/b.canvas']);
            expect(owned('b1'), isEmpty);
            expect(issues(), refuses('B1'));
          }
        });
      }
    }

    test('the same folder after a kill before the round\'s end: it stays owned, also with its binder renamed meanwhile, and a restart completes it', () async {
      seedMore();
      at('journalSaved', () {
        blockJournal(h);
        throw Killed('journalSaved');
      });
      expect((await h.round()).error, isA<Killed>());
      unblockJournal(h);
      h.write('B1/noted-binder.json', '{"title":"Renamed here"}');
      host.asked.clear();
      engine();
      expect((await h.round()).error, isNull);
      expect(host.asked, isEmpty);
      expect(h.tree(), ['B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json', 'B1/p.assets/x.bin']);
      expect(h.read('B1/noted-binder.json'), '{"title":"Renamed here"}');
      expect(journal()['unsettled'], isNull);
    });

    test('a folder recognised in a round whose end can\'t be saved is recognised afresh after a restart', () async {
      seedMore();
      h.write('B1/noted-binder.json', '{}');
      at('journalSaved', () {
        h.write('B1/noted-binder.json', '{"id":"another"}');
        blockJournal(h);
      });
      await h.round();
      unblockJournal(h);
      final before = h.tree();
      engine();
      expect((await h.round()).error, isNull);
      expect(h.tree(), before);
      expect(owned('b1'), isEmpty);
      expect(issues(), refuses('B1'));
    });

    test('the folder below exchanged between its files: nothing is published into the other one', () async {
      h.remote.addFile('Noted/B1/noted-binder.json', Harness.b('{}'));
      h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
      h.remote.addFile('Noted/B1/b.assets/y.bin', Harness.b('Y'));
      h.remote.addFile('Noted/B1/a.canvas', Harness.b('A'));
      var saves = 0;
      engine((s) {
        if (s == 'journalSaved' && ++saves == 3) exchange('B1/b.assets');
      });
      expect((await h.round()).error, isNull);
      expect(h.tree(), ['B1/a.canvas', 'B1/noted-binder.json']);
    });

    test('a save that fails on a later file: the binder stays owned, and the next round on this engine completes it', () async {
      seedMore();
      var saves = 0;
      engine((s) {
        if (s == 'published' && ++saves == 2) blockJournal(h);
      });
      expect((await h.round()).error, isA<FileSystemException>());
      unblockJournal(h);
      expect(owned('b1'), ['b1', 'b1/noted-binder.json']);
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json', 'B1/p.assets/x.bin']);
      expect(h.engine.issues, isEmpty);
    });
  });

  group('a folder the journal owns', () {
    // As a journal from before folders were claimed: files adopted, no folder.
    void forgetFolders() {
      final j = journal();
      j['folders'] = <String, dynamic>{};
      syncJournalFile(h.state).writeAsStringSync(jsonEncode(j));
    }

    test('by its files alone: new files still arrive, with no claim', () async {
      seedBinder();
      await h.round();
      forgetFolders();
      engine();
      host.asked.clear();
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json']);
      expect(host.asked, isEmpty);
    });

    test('by its files alone, and gone: not made again', () async {
      seedBinder();
      await h.round();
      forgetFolders();
      engine();
      dir('B1').deleteSync(recursive: true);
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      await h.round();
      expect(dir('B1').existsSync(), isFalse);
      expect(issues(), contains('not recreated'));
    });
  });

  group('a binder renamed on the remote', () {
    Future<void> pulled() async {
      seedBinder();
      await h.round();
      h.write('B1/b.canvas', 'B edited here');
      h.remote.rename('Noted/B1', 'B2');
      host.asked.clear();
    }

    const moved = ['B2/b.canvas', 'B2/noted-binder.json'];

    renameTest('to a folder that is already here: nothing moves out or in, and nothing is deleted meanwhile; it completes once that is gone', () async {
      for (var i = 0; i < 12; i++) {
        h.remote.addFile('Noted/p$i.canvas', Harness.b('$i'));
      }
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      await pulled();
      h.remote.delete('Noted/B2/c.canvas');
      h.write('B2/b.canvas', 'B');
      await h.roundsWithDelay();
      expect(h.tree().where((p) => p.startsWith('B')), [
        'B1/b.canvas',
        'B1/c.canvas',
        'B1/noted-binder.json',
        'B2/b.canvas',
      ]);
      expect(h.read('B2/b.canvas'), 'B');
      expect(owned('b2'), isEmpty);
      expect(issues(), allOf(refuses('B2'), isNot(contains('can\'t be moved here'))));
      dir('B2').deleteSync(recursive: true);
      await h.round();
      expect(h.tree().where((p) => p.startsWith('B')), moved);
      expect(h.read('B2/b.canvas'), 'B edited here');
    });

    renameTest('while the host holds the new name: the old folder stays as it is, a page deleted on the remote and a new binder of the old name included', () async {
      for (var i = 0; i < 12; i++) {
        h.remote.addFile('Noted/p$i.canvas', Harness.b('$i'));
      }
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      await pulled();
      h.remote.delete('Noted/B2/c.canvas');
      h.remote.addFile('Noted/B1/noted-binder.json', Harness.b('{"new":1}'));
      h.remote.addFile('Noted/B1/n.canvas', Harness.b('N'));
      host.taken = true;
      await h.roundsWithDelay();
      expect(h.tree().where((p) => p.startsWith('B')), ['B1/b.canvas', 'B1/c.canvas', 'B1/noted-binder.json']);
      expect(h.read('B1/noted-binder.json'), '{}');
    });

    renameTest('a page with the same bytes put in the new folder after the first move is not taken for the copy: the old page stays', () async {
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      await pulled();
      at('oldDeleted', () => h.write('B2/c.canvas', 'C'));
      await h.round();
      expect(h.tree(), ['B1/c.canvas', 'B1/noted-binder.json', 'B2/b.canvas', 'B2/c.canvas']);
      expect(owned('b2'), ['b2', 'b2/b.canvas']);
    });

    for (final restart in [false, true]) {
      final again = restart ? 'after a restart' : 'on the same engine';
      for (final step in ['movingWritten', 'oldDeleted']) {
        renameTest('killed at $step: the next round $again finishes it with no new claim', () async {
          await pulled();
          killAt(step);
          expect((await h.round()).error, isA<Killed>());
          expect(host.askedNames, ['B2']);
          expect(host.held, isEmpty);
          if (restart) engine();
          expect((await h.round()).error, isNull);
          expect(host.askedNames, ['B2']);
          expect(h.tree(), moved);
          expect(h.read('B2/b.canvas'), 'B edited here');
        });
      }

      renameTest('known limit: killed after the first copy, before its save: the old copy stays, the new folder is refused $again until it is moved', () async {
        await pulled();
        killAt('repathCopied');
        expect((await h.round()).error, isA<Killed>());
        if (restart) engine();
        await h.round();
        expect(h.read('B1/b.canvas'), 'B edited here');
        expect(owned('b2'), isEmpty);
        expect(issues(), refuses('B2'));
        dir('B2').deleteSync(recursive: true);
        await h.round();
        expect(h.tree(), moved);
        expect(h.read('B2/b.canvas'), 'B edited here');
      });

      renameTest('a journal save that fails on the first copy: the copy is taken back, and the next round $again completes', () async {
        await pulled();
        at('repathCopied', () => blockJournal(h));
        expect((await h.round()).error, isA<FileSystemException>());
        expect(owned('b2'), isEmpty);
        expect(dir('B2').listSync(), isEmpty);
        expect(h.read('B1/b.canvas'), 'B edited here');
        unblockJournal(h);
        if (restart) engine();
        await h.round();
        expect(h.tree(), moved);
        expect(h.read('B2/b.canvas'), 'B edited here');
        expect(journal()['moving'], isNull);
      });
    }

    renameTest('the new folder exchanged before the first copy: nothing goes into it, and it stays refused', () async {
      await pulled();
      at('beforeKeepPut', () {
        exchange('B2');
        h.write('B2/theirs.txt', 'theirs');
      });
      await h.round();
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json', 'B2/theirs.txt']);
      expect(owned('b2'), isEmpty);
      expect(issues(), refuses('B2'));
    });

    renameTest('the first copy is an attachment whose save fails: taken back, its record as it was, and the next round completes', () async {
      h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
      await pulled();
      at('repathCopied', () => blockJournal(h));
      await h.round();
      expect(dir('B2').listSync(), isEmpty);
      unblockJournal(h);
      await h.round();
      expect(h.tree(), ['B1/b.assets/x.bin', 'B2/b.assets/x.bin', ...moved]);
    });

    renameTest('the new folder exchanged for one with the same bytes before the old file goes: the old file stays', () async {
      await pulled();
      at('movingWritten', () {
        exchange('B2');
        h.write('B2/b.canvas', 'B edited here');
      });
      await h.round();
      expect(h.read('B1/b.canvas'), 'B edited here');
    });

    renameTest('the claim lapses with a page set aside by a replace: the next round on this engine puts it back and applies the change', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      h.remote.replaceFile('Noted/B2/b.canvas', Harness.b('B v2'));
      at('replaceBeforePublish', () => host.valid = false);
      await h.round();
      expect(h.has('B2/b.canvas'), isFalse, reason: 'set aside, and nothing published');
      host.valid = true;
      await h.round();
      expect(h.tree(), moved);
      expect(h.read('B2/b.canvas'), 'B v2');
      expect(h.engine.issues, isEmpty);
    });

    renameTest('the claim lapses on the first copy: it is taken back all the same, and a later round completes', () async {
      await pulled();
      at('repathCopied', () => host.valid = false);
      await h.round();
      expect(dir('B2').listSync(), isEmpty);
      expect(owned('b2'), isEmpty);
      host.valid = true;
      await h.round();
      expect(h.tree(), moved);
      expect(h.read('B2/b.canvas'), 'B edited here');
    });

    renameTest('the claim lapses and the new folder is exchanged for one with the same bytes: that file is not taken back', () async {
      await pulled();
      at('repathCopied', () {
        host.valid = false;
        exchange('B2');
        h.write('B2/b.canvas', 'B edited here');
      });
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json', 'B2/b.canvas']);
      host.valid = true;
    });

    for (final restart in [false, true]) {
      renameTest('into a folder already here with its binder file, exchanged during the first copy: nothing is owned or written there, then or ${restart ? 'after a restart' : 'on the same engine'}', () async {
        await pulled();
        h.write('B2/noted-binder.json', '{}');
        at('beforeKeepPut', () {
          exchange('B2');
          h.write('B2/mine.txt', 'mine');
        });
        for (var i = 0; i < 3; i++) {
          if (restart && i > 0) engine();
          await h.round();
          expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json', 'B2/mine.txt']);
          expect(owned('b2'), isEmpty);
        }
        expect(issues(), refuses('B2'));
      });
    }

    renameTest('into a folder already here with its binder file, the old page a hard link to the one there: no record is taken over for it', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      h.write('B2/noted-binder.json', '{}');
      h.write('B2/b.canvas', 'B');
      h.file('B1/b.canvas').deleteSync();
      if (Platform.isWindows || Process.runSync('ln', [h.path('B2/b.canvas'), h.path('B1/b.canvas')]).exitCode != 0) {
        markTestSkipped('hard links can not be made here');
        return;
      }
      await h.round();
      expect(owned('b2'), contains('b2/b.canvas'));
      for (final e in (journal()['files'] as Map).entries) {
        expect('${(e.value as Map)['path']}'.toLowerCase(), e.key);
      }
      expect(h.read('B2/b.canvas'), 'B');
    });

    for (final restart in [false, true]) {
      final again = restart ? 'after a restart' : 'on the same engine';

      /// Moves [what] on the remote from B1 into B2, which is here with its own
      /// binder file only, and runs [change] during a later download into it.
      Future<void> movedThen(String what, void Function() change) async {
        h.remote.addFile('Noted/B2/noted-binder.json', Harness.b('{"id":2}'));
        h.remote.addFile('Noted/B2/z.canvas', Harness.b('Z'));
        h.write('B2/noted-binder.json', '{"id":2}');
        h.remote.move('Noted/B1/$what', 'Noted/B2');
        at('blobWritten', change);
        expect((await h.round()).error, isNull);
        expect(h.has('B2/z.canvas'), isFalse);
        if (restart) engine();
      }

      renameTest('an edited page moved into a recognised folder whose binder file then changes keeps its record $again', () async {
        seedBinder();
        await h.round();
        h.write('B1/b.canvas', 'B edited here');
        await movedThen('b.canvas', () => h.write('B2/noted-binder.json', '[]'));
        expect(owned('b2'), ['b2', 'b2/b.canvas']);
        await h.round();
        expect(h.read('B2/b.canvas'), 'B edited here');
        expect(h.engine.issues, hasIssue('B2/b.canvas'));
        expect(issues(), contains('Changed on this device'));
        h.write('B2/b.canvas', 'B');
        h.remote.replaceFile('Noted/B2/b.canvas', Harness.b('B v2'));
        await h.round();
        expect(h.read('B2/b.canvas'), 'B v2');
      });

      renameTest('a page moved into a recognised folder that is then exchanged: the other folder is not owned $again', () async {
        seedBinder();
        await h.round();
        await movedThen('b.canvas', () {
          exchange('B2');
          h.write('B2/mine.txt', 'mine');
        });
        expect(owned('b2'), isEmpty);
        await h.round();
        expect(h.tree(), ['B1/noted-binder.json', 'B2/mine.txt']);
        expect(issues(), refuses('B2'));
      });

      renameTest('an attachment moved into a recognised folder whose binder file then changes has its old record back $again', () async {
        seedBinder();
        h.remote.addFile('Noted/B1/b.assets/x.bin', Harness.b('X'));
        await h.round();
        final before = (journal()['files'] as Map)['b1/b.assets/x.bin'];
        await movedThen('b.assets', () => h.write('B2/noted-binder.json', '[]'));
        expect((journal()['files'] as Map)['b1/b.assets/x.bin'], before);
        expect(owned('b2'), isEmpty);
        await h.round();
        expect(h.read('B1/b.assets/x.bin'), 'X');
        expect(issues(), refuses('B2'));
      });
    }

    renameTest('a page moved into a new binder: that binder\'s own file goes first', () async {
      seedBinder();
      h.remote.addFile('Noted/B1/c.canvas', Harness.b('C'));
      await h.round();
      h.remote.addFile('Noted/B3/noted-binder.json', Harness.b('{"id":3}'));
      h.remote.move('Noted/B1/c.canvas', 'Noted/B3');
      killAt('repathCopied');
      await h.round();
      engine();
      await h.round();
      expect(h.tree(), ['B1/b.canvas', 'B1/noted-binder.json', 'B3/c.canvas', 'B3/noted-binder.json']);
    });

    renameTest('the new folder exchanged and the old one gone after the move is written: the kept copy is not put back into the other folder, and stays kept', () async {
      await pulled();
      at('movingWritten', () {
        exchange('B2');
        dir('B1').deleteSync(recursive: true);
      });
      await h.round();
      expect(h.tree(), isEmpty);
      expect(h.stateFiles('keep'), hasLength(1));
      expect(journal()['moving'], isNotNull);
    });

    renameTest('exchanged during a later download: the file there is not replaced, nor its leftovers swept', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      h.remote.replaceFile('Noted/B2/b.canvas', Harness.b('B v2'));
      at('downloaded', () {
        exchange('B2');
        h.write('B2/b.canvas', 'B');
        h.write('B2/q.canvas.77-1-2.cas-old', 'q');
      });
      await h.round();
      expect(h.read('B2/b.canvas'), 'B');
      expect(h.tree(), ['B2/b.canvas', 'B2/q.canvas.77-1-2.cas-old']);
      await h.round();
      expect(h.tree(), contains('B2/q.canvas.77-1-2.cas-old'), reason: 'not swept in the next round either');
    });

    renameTest('a new attachment while the old files are being replaced: no folder is made below the new one before its download', () async {
      seedBinder();
      await h.round();
      h.remote.rename('Noted/B1', 'B2');
      h.remote.addFile('Noted/B2/b.assets/x.bin', Harness.b('X'));
      List<FileSystemEntity>? there;
      engine((s) {
        if (s == 'mapSaved') {
          for (final f in ['b.canvas', 'noted-binder.json']) {
            h.file('B1/$f').renameSync('${h.path('B1/$f')}.77-1-2.cas-old');
          }
        }
        if (s == 'downloaded') {
          there = dir('B2').listSync();
          throw Killed(s);
        }
      });
      expect((await h.round()).error, isA<Killed>());
      expect(there, isEmpty);
      engine();
      await h.round();
      expect(h.tree(), ['B2/b.assets/x.bin', ...moved]);
    });
  });
}

void exchangeB1(Harness h) {
  Directory(h.path('B1')).renameSync('${h.base.path}/moved');
  Directory(h.path('B1')).createSync();
}

void fileInB1(Harness h) => h.write('B1/theirs.txt', 'theirs');

void removeB1(Harness h) => Directory(h.path('B1')).deleteSync();

/// Makes every journal save fail, until [unblockJournal].
void blockJournal(Harness h) => Directory('${syncJournalFile(h.state).path}.tmp').createSync();

void unblockJournal(Harness h) => Directory('${syncJournalFile(h.state).path}.tmp').deleteSync();
