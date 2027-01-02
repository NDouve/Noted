// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/device_storage.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'support/user_move.dart';
import 'support/held_file.dart';
import 'support/lost_publish.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/same_path.dart';

NotedPage _page(String id, String title) =>
    NotedPage.create(PageMeta.create(id: id, title: title, order: 0));

// The name entries had before the layout changed (case folded everywhere).
String _legacyName(String folder, String id) {
  var h = 0xcbf29ce484222325;
  for (final u in utf8.encode('${folder.replaceAll(r'\', '/').toLowerCase()}|$id')) {
    h = ((h ^ u) * 0x100000001b3) & 0x7fffffffffffffff;
  }
  return '$id-${h.toRadixString(16)}';
}

Future<void> Function(String) _failAt(String point) =>
    (p) async {
      if (p == point) throw const FileSystemException('injected');
    };

void main() {
  late Directory root;
  late Directory dir;
  final t = DateTime.utc(2026, 10, 25, 10);
  final later = t.add(const Duration(minutes: 1));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_recovery_store');
    dir = Directory('${root.path}/rec');
  });

  tearDown(() async {
    await deleteTestFolder(root);
  });

  List<String> files(String ext) => dir.existsSync()
      ? [
          for (final f in dir.listSync())
            if (f is File && f.path.endsWith(ext)) f.path,
        ]
      : [];

  RecoveryStore store({Future<void> Function(String)? hook}) => RecoveryStore(dir, windows: false, hook: hook);

  // An entry in the layout used before the single file.
  void legacy(String folder, NotedPage page, {String? base, String? stem, NotedPage? canvas, DateTime? time}) {
    dir.createSync(recursive: true);
    final s = stem ?? _legacyName(folder, page.id);
    File('${dir.path}/$s.canvas').writeAsStringSync(writePage(canvas ?? page));
    File('${dir.path}/$s.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'folder': folder,
        'pageId': page.id,
        'time': (time ?? t).toIso8601String(),
        'base': base,
      }),
    );
  }

  group('looks at page folders', () {
    const s = Duration(seconds: 1);
    late Duration now;
    late List<(Duration, void Function())> timers;
    late FolderLooks looks;

    setUp(() {
      now = Duration.zero;
      timers = [];
      looks = FolderLooks(s * 2, () => now, (d, f) {
        timers.add((d, f));
        return Timer(Duration.zero, () {})..cancel();
      });
    });

    test('one that is given up keeps later transactions from asking its folder until it returns', () async {
      final answer = Completer<bool>();
      final a = looks.soon('/late', s, () => answer.future);
      timers.single.$2();
      expect(await a, isNull);
      final next = FolderLooks(s * 2, () => now, (d, f) => Timer(Duration.zero, () {})..cancel());
      expect((next.mayAsk('/late'), next.mayAsk('/other')), (false, true));
      answer.completeError(const FileSystemException('gone'));
      await pumpEventQueue();
      expect(next.mayAsk('/late'), isTrue);
      expect(await next.soon('/late', s, () async => true), isTrue);
    });

    test('one that is not answered in time closes its folder only', () async {
      final a = looks.soon('/silent', s, () => Completer<bool>().future);
      now = s;
      timers.single.$2();
      expect(await a, isNull);
      var asked = false;
      expect(await looks.soon('/silent', s, () async => asked = true), isNull);
      expect(looks.now('/silent', () => asked = true), isNull);
      expect((asked, looks.mayAsk('/silent')), (false, false));
      expect(await looks.soon('/b', s, () async => true), isTrue);
      expect(looks.now('/b', () => true), isTrue);
    });

    test('they share one budget, also the synchronous ones', () async {
      expect(
        await looks.soon('/a', s * 5, () async {
          now += s;
          return true;
        }),
        isTrue,
      );
      looks.now('/a', () {
        now += s ~/ 2;
        return true;
      });
      final b = looks.soon('/hangs', s, () => Completer<bool>().future);
      expect([for (final (d, _) in timers) d], [s * 2, s ~/ 2], reason: 'what is left of it');
      now += s ~/ 2;
      timers.last.$2();
      expect(await b, isNull);
      expect(looks.mayAsk('/c'), isFalse);
      expect(await looks.soon('/c', s, () async => true), isNull);
    });

    test('ending them ends the one that runs; one that throws is no answer', () async {
      expect(await looks.soon<bool>('/ended', s, () => throw const FileSystemException('gone')), isNull);
      expect(looks.mayAsk('/ended'), isTrue);
      final a = looks.soon('/ended', s, () => Completer<bool>().future);
      looks.end();
      expect(await a, isNull);
      expect(looks.mayAsk('/ended'), isFalse);
    });
  });

  group('a kept copy that is written too slowly', () {
    // [point]: where the write of the copy stops until it is let go on.
    for (final point in ['write', 'tmp-written']) {
      test('stops the next transactions but not new edits, and changes nothing late (at $point)', () async {
        const folder = '/Notes';
        final late = Completer<void>();
        final limits = <void Function()>[];
        var stopped = false;
        final s = store()
          ..timerFactory = (d, f) {
            if (d < const Duration(seconds: 3)) limits.add(f);
            return Timer(Duration.zero, () {})..cancel();
          };
        final first = await s.write(folder: folder, page: _page('p1', 'first'), baseText: null, time: t);
        s.hook = (p) async {
          if (p != point || stopped) return;
          stopped = true;
          scheduleMicrotask(() => limits.last());
          await late.future;
        };
        final copy = writePage(_page('p1', 'copy'));
        await s.transaction(edits: true, (tx) async {
          await expectLater(
            tx.copying((wanted) => tx.write(folder: folder, page: readPage(copy), baseText: copy, time: t, freshSlot: true, stillWanted: wanted)),
            throwsA(isA<FileSystemException>()),
          );
          await tx.write(folder: folder, page: _page('p1', 'edits'), baseText: null, time: later, replaceable: {first.gen});
        });
        expect(stopped, isTrue, reason: 'set-up');
        expect(s.hasAbandonedJob, isTrue);
        await expectLater(s.list(), throwsA(isA<RecoveryTimeout>()));
        await s.transaction(edits: true, (tx) async {
          await tx.write(folder: folder, page: _page('p2', 'more edits'), baseText: null, time: later);
          var tried = false;
          await expectLater(tx.copying((_) async => tried = true), throwsA(isA<FileSystemException>()));
          expect(tried, isFalse, reason: 'no other copy while one is still being written');
        });

        legacy(folder, _page('p1', 'old'), base: writePage(_page('p1', 'base')));
        Map<String, String> now() => {
          for (final f in dir.listSync().whereType<File>())
            if (!f.path.endsWith('.tmp')) f.path: f.readAsStringSync(),
        };
        final was = now();
        late.complete();
        await realIoUntil(() => !s.hasAbandonedJob, 'the copy to end');
        expect(now(), was);
        expect(files('.tmp'), isEmpty);
        expect((await s.list()).entries.map((e) => e.page.meta.title), containsAll(['edits', 'more edits']));
      });
    }
  });

  group('R-5 location identity', () {
    test('case-distinct locations are separate entries when case matters', () async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', 'upper'), baseText: null, time: t);
      await s.write(folder: '/notes', page: _page('p1', 'lower'), baseText: null, time: t);
      final l = await s.list();
      expect(l.problems, isEmpty);
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'upper', 'lower'});
    });

    test('on Windows they are one location', () async {
      final s = RecoveryStore(dir, windows: true);
      await s.write(folder: r'D:\Notes', page: _page('p1', 'one'), baseText: null, time: t);
      await s.write(folder: 'd:/notes', page: _page('p1', 'two'), baseText: null, time: t);
      final l = await s.list();
      expect(l.entries, hasLength(1));
      expect(l.entries.single.page.meta.title, 'two');
    });

    test('an old entry is migrated, nothing lost, and it is idempotent', () async {
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')));
      final s = store();
      final l = await s.list();
      expect(l.problems, isEmpty);
      final e = l.entries.single;
      expect(e.page.meta.title, 'old');
      expect(e.folder, r'D:\Notes');
      expect(e.baseText, writePage(_page('p1', 'base')));
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
      expect(files('.entry'), hasLength(1));
      final again = await s.list();
      expect(again.entries, hasLength(1));
      expect(again.problems, isEmpty);
    });

    test('an old entry whose base only it holds goes only with the guard\'s yes, asked again at the unlink', () async {
      final base = writePage(_page('p1', 'base'));
      const folder = '/Notes';
      await store().write(folder: folder, page: _page('p1', 'newer'), baseText: null, time: later);
      legacy(folder, _page('p1', 'old'), base: base);
      final asked = <(HeldPage, List<String?>)>[];
      var yes = 0;
      final s = store()
        ..mayGo = (going, by, others, looks) async {
          asked.add((going, [for (final o in others()) o.base]));
          return () => yes-- > 0;
        };
      Future<void> kept() async {
        final l = await s.list();
        expect(l.problems, isEmpty);
        expect((files('.canvas').length, files('.json').length), (1, 1));
      }

      await kept();
      expect((asked.first.$1.pageId, asked.first.$1.page, asked.first.$1.base), ('p1', writePage(_page('p1', 'old')), base));
      expect(asked.first.$2, isNot(contains(base)), reason: 'no entry holds the base');
      yes = 1; // yes when asked, no at the unlink
      final l = await s.list();
      expect((files('.canvas').length, files('.json').length), (1, 1), reason: '${l.problems}');
      yes = 1000;
      await s.list();
      expect([...files('.canvas'), ...files('.json')], isEmpty);
      expect(files('.entry'), hasLength(2));
    });

    test('a write asks the guard with no look at a page folder; a listing asks with one', () async {
      const folder = '/Notes';
      final held = writePage(_page('p1', 'only the old pair holds this'));
      await store().write(folder: folder, page: _page('p1', 'first'), baseText: null, time: t);
      legacy(folder, _page('p1', 'old'), base: held);
      final looks = <FolderLooks?>[];
      final s = store()
        ..mayGo = (going, by, others, l) async {
          looks.add(l);
          return () => false; // only a look could tell
        };
      await s.write(folder: folder, page: _page('p1', 'typed'), baseText: null, time: later);
      expect(looks, isNotEmpty);
      expect(looks, everyElement(isNull));
      final texts = [for (final f in files('.entry')) File(f).readAsStringSync()];
      expect(texts.where((x) => x.contains('typed')), hasLength(1));
      expect(texts.where((x) => x.contains('first')), hasLength(1), reason: 'the write went beside it');
      looks.clear();
      await s.list();
      expect(looks, isNotEmpty);
      expect(looks, everyElement(isNotNull));
      looks.clear();
      await s.transaction((tx) => tx.list(beforeEdits: true));
      expect(looks, isNotEmpty);
      expect(looks, everyElement(isNull));
    });

    test('the entries of the page in another folder are not counted for the guard', () async {
      final a = await store().write(folder: '/A', page: _page('p1', 'old'), baseText: null, time: t);
      final tmp = File('${a.file.path}.1-1.tmp');
      await store().write(folder: '/A', page: _page('p1', 'newer'), baseText: null, time: later);
      a.file.renameSync(tmp.path); // a newer write that did not finish, beside an older entry
      await store().write(folder: '/A', page: _page('p1', 'old'), baseText: null, time: t);
      await store().write(folder: '/A', page: _page('p1', 'a copy'), baseText: writePage(_page('p1', 'a copy')), time: t, freshSlot: true);
      await store().write(folder: '/B', page: _page('p1', 'elsewhere'), baseText: null, time: t);
      final seen = <String>[];
      var asked = 0;
      final s = store()
        ..mayGo = (going, by, others, looks) async {
          asked++;
          expect(going.folder, '/A');
          seen.addAll([for (final o in others()) readPage(o.page).meta.title]);
          return () => false;
        };
      await s.list(); // settles the leftover, with no index yet
      expect(asked, greaterThan(0), reason: 'set-up');
      expect(seen, contains('a copy'));
      expect(seen, isNot(contains('elsewhere')));
      seen.clear();
      await s.write(folder: '/A', page: _page('p1', 'typed'), baseText: null, time: later.add(const Duration(minutes: 1)));
      expect(seen, contains('a copy'));
      expect(seen, isNot(contains('elsewhere')));
    });

    test('a superseded leftover that only a look could let go waits for a listing that looks', () async {
      const folder = '/Notes';
      await store().write(folder: folder, page: _page('p1', 'old'), baseText: null, time: t);
      final old = File(files('.entry').single);
      final tmp = old.renameSync('${old.path}.1-1.tmp');
      await store().write(folder: folder, page: _page('p1', 'new'), baseText: null, time: later);
      final s = store()..mayGo = (going, by, others, looks) async => () => looks != null;
      expect((await s.transaction((tx) => tx.list(beforeEdits: true))).entries, hasLength(1));
      expect(tmp.existsSync(), isTrue, reason: 'not listed as waiting edits, and not deleted');
      expect((await s.list()).entries.single.page.meta.title, 'new');
      expect(tmp.existsSync(), isFalse);
    });

    test('an old entry newer than the existing one of its page is kept beside it', () async {
      const rel = 'relative_notes_folder';
      final abs = File(rel).absolute.path;
      await store().write(folder: rel, page: _page('p1', 'existing'), baseText: null, time: t);
      legacy(abs, _page('p1', 'old'), time: later);
      expect(_legacyName(rel, 'p1') == _legacyName(abs, 'p1'), isFalse);
      final s = store();
      final l = await s.list();
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'old'});
      expect(l.problems, isEmpty);
      expect(l.damaged, isEmpty);
      expect(files('.entry'), hasLength(2));
      expect(files('.canvas'), isEmpty);
      final again = await s.list();
      expect(again.entries, hasLength(2));
      expect(again.problems, isEmpty);
    });

    test('an old entry with the same time but other content is kept beside the existing one', () async {
      const rel = 'relative_notes_folder';
      final abs = File(rel).absolute.path;
      await store().write(folder: rel, page: _page('p1', 'existing'), baseText: null, time: t);
      legacy(abs, _page('p1', 'old'), time: t);
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'old'});
      expect(l.problems, isEmpty);
      expect(files('.entry'), hasLength(2));
      expect(files('.canvas'), isEmpty);
    });

    test('an old entry identical to the existing one, or older than it, is superseded', () async {
      const rel = 'relative_notes_folder';
      final abs = File(rel).absolute.path;
      await store().write(folder: rel, page: _page('p1', 'existing'), baseText: null, time: t);
      legacy(abs, _page('p1', 'existing'), time: later); // same page and base, a later time
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'existing');
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);

      legacy(abs, _page('p1', 'other'), time: t.subtract(const Duration(hours: 1)));
      // Older than the entry, but its page text is not held: it comes back as an
      // entry with no base, never dropped.
      final l2 = await store().list();
      expect(l2.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'other'});
      expect(l2.entries.singleWhere((e) => e.page.meta.title == 'other').baseText, isNull);
      expect(l2.problems, isEmpty);
      expect(files('.entry'), hasLength(2));
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });

    test('an old entry whose time can\'t be read is never superseded: kept and reported', () async {
      const rel = 'relative_notes_folder';
      final abs = File(rel).absolute.path;
      await store().write(folder: rel, page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(abs, _page('p1', 'old'), time: t);
      final j = File('${dir.path}/${_legacyName(abs, 'p1')}.json');
      j.writeAsStringSync(j.readAsStringSync().replaceFirst(t.toIso8601String(), 'not a time'));
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'existing');
      expect(l.problems, hasLength(1));
      expect(files('.canvas'), hasLength(1));
      expect(files('.json'), hasLength(1));
    });

    test('an old entry superseded by a later one and stopped between the deletes leaves nothing to report', () async {
      const rel = 'relative_notes_folder';
      final abs = File(rel).absolute.path;
      await store().write(folder: rel, page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(abs, _page('p1', 'old'), time: t);
      File('${dir.path}/${_legacyName(abs, 'p1')}.canvas').deleteSync(); // stopped after the first delete
      expect(files('.json'), hasLength(1));
      final l = await store().list();
      expect(l.problems, isEmpty);
      expect(files('.json'), isEmpty);
      expect(l.entries.single.page.meta.title, 'existing');
    });

    test('a transient failure of the first delete of a superseded pair keeps both files; the next start removes both', () async {
      const rel = 'relative_notes_folder';
      final abs = File(rel).absolute.path;
      await store().write(folder: rel, page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(abs, _page('p1', 'old'), time: t);
      var failed = false;
      // A write migrates once, so the one injected failure is not retried within the call.
      await store(
        hook: (p) async {
          if (p == 'legacy-compare' && !failed) {
            failed = true;
            throw const FileSystemException('injected');
          }
        },
      ).write(folder: rel, page: _page('p2', 'other'), baseText: null, time: later);
      expect(failed, isTrue);
      expect(files('.canvas'), hasLength(1));
      expect(files('.json'), hasLength(1));
      final l2 = await store().list();
      expect(l2.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
      expect(l2.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'old', 'other'});
    });

    test('a first file left set aside by a failed put-back keeps the partner; the next start restores and removes both', () async {
      const rel = 'relative_notes_folder';
      final abs = File(rel).absolute.path;
      await store().write(folder: rel, page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(abs, _page('p1', 'old'), time: t);
      final canvas = '${dir.path}/${_legacyName(abs, 'p1')}.canvas';
      var failed = false;
      await store(
        hook: (p) async {
          if (p == 'legacy-compare' && !failed) {
            failed = true;
            // The put-back can't happen: something occupies the old name.
            Directory(canvas).createSync();
            throw const FileSystemException('injected');
          }
        },
      ).write(folder: rel, page: _page('p2', 'other'), baseText: null, time: later);
      expect(failed, isTrue);
      expect(File(canvas).existsSync(), isFalse);
      expect(files('.json'), hasLength(1)); // the partner is not removed
      expect(dir.listSync().where((f) => f.path.contains('.cas-')), hasLength(1));
      Directory(canvas).deleteSync();
      final l = await store().list();
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
      expect(dir.listSync().where((f) => f.path.contains('.cas-')), isEmpty);
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'old', 'other'});
    });

    test('a write before any listing puts a crash-left set-aside file back first, so the pair is not split', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.canvas').renameSync('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.canvas.1-2-3.cas-old');
      await store().write(folder: r'D:\Notes', page: _page('p1', 'new'), baseText: null, time: later);
      expect(dir.listSync().where((f) => f.path.contains('.cas-')), isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
      final l = await store().list();
      expect(l.problems, isEmpty);
    });

    test('a migration stopped after publishing is finished later without a duplicate', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final first = await store(hook: _failAt('envelope-published')).list();
      expect(first.entries.length, lessThanOrEqualTo(1));
      expect(files('.entry'), hasLength(1));
      expect(files('.canvas'), hasLength(1)); // the old files are still there
      final l = await store().list();
      expect(l.entries, hasLength(1));
      expect(l.problems, isEmpty);
      expect(files('.entry'), hasLength(1));
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });

    // Replaces the file every time the point is reached, each time with other
    // bytes (a listing runs the migration twice).
    Future<void> Function(String) replaceAt(String point, String ext, String content) {
      var n = 0;
      return (p) async {
        if (p != point) return;
        File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}$ext').writeAsStringSync('$content${' ' * n++}');
      };
    }

    test('an old page file replaced after it was converted is kept and reported on every start, never duplicated',() async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final b = writePage(_page('p1', 'replacement'));
      final first = await store(hook: replaceAt('envelope-published', '.canvas', b)).list();
      expect(first.problems, hasLength(1));
      expect(File(files('.canvas').single).readAsStringSync(), startsWith(b));
      expect(files('.entry'), hasLength(1));
      // The metadata went first, so the kept page is now a lone file: it stays
      // and is reported on every start, with no duplicate envelope.
      for (var i = 0; i < 2; i++) {
        final l = await store().list();
        expect(l.problems, hasLength(1));
        expect(l.entries, hasLength(1));
        expect(File(files('.canvas').single).readAsStringSync(), startsWith(b));
        expect(files('.entry'), hasLength(1));
      }
    });

    String stem() => _legacyName(r'D:\Notes', 'p1');

    test('an old file left under a set-aside name by a crash is put back and migrated', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      File('${dir.path}/${stem()}.canvas').renameSync('${dir.path}/${stem()}.canvas.1-2-3.cas-old');
      final l = await store().list();
      expect(l.problems, isEmpty);
      expect(l.entries, hasLength(1));
      expect(dir.listSync().where((f) => f.path.contains('.cas-old')), isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });

    test('an old file left under a set-aside name beside a newer one is kept and reported', () async {
      legacy(r'D:\Notes', _page('p1', 'replacement'));
      final a = writePage(_page('p1', 'old'));
      File('${dir.path}/${stem()}.canvas.1-2-3.cas-old').writeAsStringSync(a);
      final l = await store().list();
      expect(l.problems, hasLength(1));
      expect(dir.listSync().where((f) => f.path.contains('.cas-old')), isEmpty);
      final left = files('.canvas');
      expect(left, hasLength(1));
      expect(left.single, contains('-recovered-'));
      expect(File(left.single).readAsStringSync(), a);
    });

    test('a file that appears while the compared one is set aside survives', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final b = writePage(_page('p1', 'replacement'));
      var n = 0;
      final l = await store(
        hook: (p) async {
          if (p == 'legacy-compare' && ++n == 2) File('${dir.path}/${stem()}.canvas').writeAsStringSync(b);
        },
      ).list();
      expect(l.problems, isNotEmpty); // the lone replacement is reported
      expect(files('.canvas'), hasLength(1));
      expect(File(files('.canvas').single).readAsStringSync(), startsWith(b));
      expect(dir.listSync().where((f) => f.path.contains('.cas-')), isEmpty);
    });

    test('an old file that changes under the final check is kept under another name and reported', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final c = File('${dir.path}/${stem()}.json');
      final original = c.readAsStringSync();
      var calls = 0;
      final l = await store(
        hook: (p) async {
          if (p != 'legacy-final-check') return;
          calls++;
          for (final f in dir.listSync()) {
            if (f is File && f.path.contains('.json.') && f.path.contains('.cas-')) f.writeAsStringSync('$original${' ' * calls}');
          }
        },
      ).list();
      expect(calls, greaterThan(0));
      expect(l.problems, isNotEmpty);
      final kept = [for (final f in files('.json')) File(f).readAsStringSync()];
      expect(kept.any((s) => s.startsWith(original) && s.length > original.length), isTrue);
      expect(dir.listSync().where((f) => f.path.contains('.cas-')), isEmpty);
    });

    test('a failure of the checked delete keeps both old files and is reported', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final l = await store(hook: _failAt('legacy-compare')).list();
      expect(l.problems, hasLength(1));
      expect(files('.canvas'), hasLength(1));
      expect(files('.json'), hasLength(1));
      expect(files('.entry'), hasLength(1));
    });

    // Replaces the file once, the first time the point is reached.
    Future<void> Function(String) replaceOnce(String point, String ext, String content) {
      var done = false;
      return (p) async {
        if (p != point || done) return;
        done = true;
        File('${dir.path}/${stem()}$ext').writeAsStringSync(content);
      };
    }

    test('an old metadata file replaced after it was converted is kept and reported, never paired again', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final other = jsonEncode({
        'format': 1,
        'folder': r'D:\Notes',
        'pageId': 'p1',
        'time': later.toIso8601String(),
        'base': writePage(_page('p1', 'b')),
      });
      final first = await store(hook: replaceOnce('envelope-published', '.json', other)).list();
      expect(first.problems, hasLength(1));
      for (var i = 0; i < 2; i++) {
        final l = i == 0 ? first : await store().list();
        expect(l.problems, hasLength(1));
        expect(l.entries, hasLength(1));
        expect(files('.entry'), hasLength(1));
        expect(files('.canvas'), isEmpty); // the converted page went, the entry holds it
        expect(File(files('.json').single).readAsStringSync(), other);
        if (i == 1) expect(l.entries.single.page.meta.title, 'old');
      }
    });

    test('an old metadata file replaced with the same content and a space is removed without a report', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final meta = File('${dir.path}/${stem()}.json').readAsStringSync();
      final first = await store(hook: replaceOnce('envelope-published', '.json', '$meta ')).list();
      expect(first.problems, isEmpty);
      final l = await store().list();
      expect(l.problems, isEmpty);
      expect(l.entries, hasLength(1));
      expect(files('.json'), isEmpty);
      expect(files('.canvas'), isEmpty);
    });

    test('an old file whose checked delete fails after a replacement appeared is kept, its partner is removed', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final other = jsonEncode({
        'format': 1,
        'folder': r'D:\Notes',
        'pageId': 'p1',
        'time': later.toIso8601String(),
        'base': writePage(_page('p1', 'b')),
      });
      var done = false;
      final first = await store(
        hook: (p) async {
          if (p != 'legacy-compare' || done) return;
          done = true;
          File('${dir.path}/${stem()}.json').writeAsStringSync(other);
          throw const FileSystemException('injected');
        },
      ).list();
      for (var i = 0; i < 2; i++) {
        final l = i == 0 ? first : await store().list();
        expect(l.problems, isNotEmpty);
        expect(files('.canvas'), isEmpty);
        expect(files('.json').any((f) => File(f).readAsStringSync() == other), isTrue);
        // A set-aside copy that couldn't be put back waits for the next start's sweep.
        if (i == 1) expect(dir.listSync().where((f) => f.path.contains('.cas-')), isEmpty);
      }
    });

    test('an old page file replaced once while a later entry stands is published as an entry, never deleted (R-1)', () async {
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')), time: t); // superseded by the later entry
      final b = writePage(_page('p1', 'replacement'));
      var compares = 0;
      var replaced = false;
      Future<void> hook(String p) async {
        if (p == 'envelope-published' && !replaced) {
          replaced = true;
          File('${dir.path}/${stem()}.canvas').writeAsStringSync(b);
        }
        // The first pass's .canvas delete is refused (replaced) without this;
        // the second pass's is the one that fails.
        if (p == 'legacy-compare' && ++compares == 1) throw const FileSystemException('injected');
      }

      final first = await store(hook: hook).list();
      expect(first.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'old', 'replacement'});
      expect(first.entries.where((e) => e.page.meta.title != 'existing').every((e) => e.baseText == null), isTrue);
      expect(first.problems, isNotEmpty);
      expect(files('.canvas'), hasLength(1)); // the pair is still there and reported
      expect(files('.json'), hasLength(1));
      // A restart: the same three entries, no old files, nothing reported.
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'old', 'replacement'});
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
      expect((await store().list()).entries, hasLength(3));
      expect(files('.entry'), hasLength(3));
    });

    // A page with one more node: a box added to [p].
    NotedPage withX(NotedPage p) => p.insertNode(
      ForeignNode.read(
        const RawJson.trusted('{"id":"x","type":"group","x":10,"y":10,"width":50,"height":50,"label":"x"}'),
        fallbackId: 'x',
      ),
    );

    test('an old page file replaced before the first read, while a later entry stands, comes back as an entry with no base (0219 limit 1)', () async {
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(
        r'D:\Notes',
        _page('p1', 'old'),
        base: writePage(_page('p1', 'base')),
        canvas: _page('p1', 'replacement'),
        time: t,
      );
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'replacement'});
      expect(l.entries.singleWhere((e) => e.page.meta.title == 'replacement').baseText, isNull);
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });

    test('a crash after the publish of a superseded pair: one entry, the old files go', () async {
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')), time: t);
      await store(hook: _failAt('envelope-published')).list();
      await store().list();
      final l = await store().list();
      expect(l.entries.where((e) => e.page.meta.title == 'old'), hasLength(1));
      expect(l.entries, hasLength(2));
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });

    test('a .canvas that can never be removed: the entry is published once, retired as done, and never again', () async {
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')), time: t);
      final s = store(hook: _failAt('legacy-compare'));
      var l = await s.list();
      expect(l.entries, hasLength(2));
      expect(l.problems, isNotEmpty);
      final dup = l.entries.singleWhere((e) => e.page.meta.title == 'old');
      expect(dup.baseText, isNull);
      // Replay landed it and retires it: it stays, marked done.
      await s.delete(dup);
      expect(s.isLanded(dup.gen), isTrue);
      expect(files('.entry'), hasLength(2));
      for (var i = 0; i < 3; i++) {
        l = await store(hook: _failAt('legacy-compare')).list();
        expect(l.entries, hasLength(2));
        expect(l.problems, isNotEmpty); // the pair is reported
        final again = l.entries.singleWhere((e) => e.page.meta.title == 'old');
        expect(again.isDone, isTrue);
        expect(files('.canvas'), hasLength(1));
      }
    });

    test('a done entry goes once no legacy .canvas holds its text', () async {
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')), time: t);
      var s = store(hook: _failAt('legacy-compare'));
      final dup = (await s.list()).entries.singleWhere((e) => e.page.meta.title == 'old');
      await s.delete(dup);
      File(files('.canvas').single).deleteSync(); // the obstruction is gone
      File(files('.json').single).deleteSync();
      s = store();
      final l = await s.list();
      final done = l.entries.singleWhere((e) => e.page.meta.title == 'old');
      expect(done.isDone, isTrue);
      await s.delete(done);
      expect((await store().list()).entries.map((e) => e.page.meta.title), ['existing']);
    });

    test('a .json that can never be removed: the .canvas goes, one entry, the lone .json reported each time, no second entry', () async {
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')), time: t);
      // Throws at every compare of the .json: the .canvas, set aside while it
      // is compared, is the one that goes.
      Future<void> hook(String p) async {
        if (p != 'legacy-compare') return;
        if (dir.listSync().any((f) => f.path.contains('.canvas.') && f.path.contains('.cas-'))) return;
        throw const FileSystemException('injected');
      }

      for (var i = 0; i < 3; i++) {
        final l = await store(hook: hook).list();
        expect(l.entries, hasLength(2));
        expect(l.problems, isNotEmpty);
        expect(files('.canvas'), isEmpty);
        expect(files('.json'), hasLength(1));
      }
    });

    test('an entry holding the pair\'s text with another base does not hold it (Codex R-1): the pair is converted with its base', () async {
      final withX0 = withX(_page('p1', 'same'));
      // E at t: box X unchanged from its base. The pair, later, holds E's text but its base lacks X.
      await store().write(folder: r'D:\Notes', page: withX0, baseText: writePage(withX0), time: t);
      legacy(r'D:\Notes', withX0, base: writePage(_page('p1', 'same')), time: later);
      final l = await store().list();
      expect(l.entries, hasLength(2));
      expect(l.entries.map((e) => e.baseText).toSet(), {writePage(withX0), writePage(_page('p1', 'same'))});
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
    });

    // Revision 4, test 11 (Codex deletion case): X is in the page and in the
    // .json's base but missing from the replacement .canvas, which can never be
    // removed. After E retires, no entry is published with that base.
    test('a base-less entry holding the pair\'s text holds it after the later entry retires (rule H without T)', () async {
      final baseWithX = writePage(withX(_page('p1', 'base')));
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: baseWithX, time: t);
      final s = store(hook: _failAt('legacy-compare'));
      var l = await s.list();
      final dup = l.entries.singleWhere((e) => e.page.meta.title == 'old');
      expect(dup.baseText, isNull);
      await s.delete(dup); // replay landed it: done
      await s.delete(l.entries.singleWhere((e) => e.page.meta.title == 'existing')); // E retires
      for (var i = 0; i < 2; i++) {
        l = await store(hook: _failAt('legacy-compare')).list();
        expect(l.entries.map((e) => e.page.meta.title), ['old'], reason: 'restart $i');
        expect(l.entries.single.baseText, isNull, reason: 'no entry with the .json\'s base');
        expect(l.entries.single.isDone, isTrue);
        expect(files('.entry'), hasLength(1));
      }
    });

    // Test 13: E retires while the dup's own replay was refused; the dup is
    // still pending and holds the pair all the same.
    test('a pending base-less entry holding the pair\'s text holds it after the later entry retires; it replays then', () async {
      final baseWithX = writePage(withX(_page('p1', 'base')));
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: baseWithX, time: t);
      var l = await store(hook: _failAt('legacy-compare')).list();
      await store().delete(l.entries.singleWhere((e) => e.page.meta.title == 'existing'));
      final s = store(hook: _failAt('legacy-compare'));
      l = await s.list();
      expect(l.entries.map((e) => e.page.meta.title), ['old']);
      final dup = l.entries.single;
      expect(dup.baseText, isNull);
      expect(dup.isDone, isFalse, reason: 'still pending');
      expect(files('.entry'), hasLength(1));
      await s.delete(dup); // it replays now: done
      l = await store(hook: _failAt('legacy-compare')).list();
      expect(l.entries.single.baseText, isNull);
      expect(l.entries.single.isDone, isTrue);
    });

    // Test 14 (Codex R-1 of the design round): the holder is read again right
    // before the .canvas is unlinked.
    for (final gone in [false, true]) {
      test('the holder of the pair\'s text is replaced ${gone ? '(removed) ' : ''}while the .canvas is set aside: the .canvas is kept and the page survives', () async {
        final base = writePage(_page('p1', 'base'));
        await store().write(folder: r'D:\Notes', page: _page('p1', 'old'), baseText: base, time: t);
        legacy(r'D:\Notes', _page('p1', 'old'), base: base, time: t);
        final holder = File(files('.entry').single);
        // A valid entry of the same slot with other text, from another folder.
        final scratch = Directory('${root.path}/scratch');
        final copy = await RecoveryStore(scratch, windows: false).write(
          folder: r'D:\Notes',
          page: _page('p1', 'other'),
          baseText: null,
          time: later,
        );
        var replaced = false;
        Future<void> hook(String p) async {
          if (p != 'legacy-compare' || replaced) return;
          replaced = true;
          if (gone) {
            holder.deleteSync();
          } else {
            holder.writeAsStringSync(copy.file.readAsStringSync());
          }
        }

        final first = await store(hook: hook).list();
        expect(replaced, isTrue);
        final second = await store().list();
        for (final l in [first, second]) {
          expect(l.entries.any((e) => e.page.meta.title == 'old'), isTrue, reason: 'the page text is still held by an entry');
        }
        expect(files('.canvas'), isEmpty);
        expect((await store().list()).entries.where((e) => e.page.meta.title == 'old'), hasLength(1));
      });
    }

    // Codex's note on design-review R-1: the entry this pass just published is
    // the holder; it is read again right before the .canvas goes.
    for (final converted in [false, true]) {
      for (final gone in [false, true]) {
        test('the entry just published (${converted ? 'converted' : 'time-superseded'}) is ${gone ? 'removed' : 'replaced'} while the .canvas is set aside: the .canvas stays, nothing is lost', () async {
          final base = writePage(_page('p1', 'base'));
          if (!converted) await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
          final before = files('.entry').toSet();
          legacy(r'D:\Notes', _page('p1', 'old'), base: base, time: t);
          final scratch = Directory('${root.path}/scratch');
          final rs = RecoveryStore(scratch, windows: false);
          await rs.write(folder: r'D:\Notes', page: _page('p1', 'first'), baseText: null, time: later);
          final other = await rs.write(folder: r'D:\Notes', page: _page('p1', 'other'), baseText: null, time: later, freshSlot: true);
          var compares = 0;
          var acted = false;
          Future<void> hook(String p) async {
            if (p != 'legacy-compare') return;
            // The converted path deletes the .json first, the .canvas second.
            if (++compares != (converted ? 2 : 1) || acted) return;
            acted = true;
            final fresh = files('.entry').where((f) => !before.contains(f)).single;
            if (gone) {
              File(fresh).deleteSync();
            } else {
              // A valid entry of the same name, with other text.
              File(fresh).writeAsStringSync(other.file.readAsStringSync());
            }
          }

          await store(hook: hook).list();
          expect(acted, isTrue);
          final l = await store().list();
          final all = [...l.entries.map((e) => e.page.meta.title), ...files('.canvas').map((f) => 'canvas:${readPage(File(f).readAsStringSync()).meta.title}')];
          expect(all.any((s) => s == 'old' || s == 'canvas:old'), isTrue, reason: 'the page text is still held: $all');
        });
      }
    }

    // Codex premerge-3 R-1: a legacy .canvas left under a set-aside name by an
    // interrupted checked delete still holds the entry's text.
    test('a .canvas left set aside (not restored yet) still holds the entry: it is marked done, not deleted; once restored no based entry is published', () async {
      final baseWithX = writePage(withX(_page('p1', 'base')));
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: baseWithX, time: t);
      final s = store(hook: _failAt('legacy-compare'));
      var l = await s.list();
      final dup = l.entries.singleWhere((e) => e.page.meta.title == 'old');
      final canvas = files('.canvas').single;
      File(canvas).renameSync('$canvas.1-2-3.cas-old'); // set aside by an interrupted delete, not restored
      await s.delete(l.entries.singleWhere((e) => e.page.meta.title == 'existing')); // E retired
      await s.delete(dup); // replay landed it
      expect(files('.entry'), hasLength(1), reason: 'kept: a set-aside canvas holds its text');
      expect(File(files('.entry').single).readAsStringSync(), contains('"done":true'));
      File('$canvas.1-2-3.cas-old').renameSync(canvas); // restored
      l = await store(hook: _failAt('legacy-compare')).list();
      expect(l.entries.where((e) => e.baseText != null), isEmpty, reason: 'no entry with the .json base');
      expect(l.entries.map((e) => e.page.meta.title), ['old']);
    });

    // Codex design-review R-1 at the lone .canvas: the holder is read again.
    for (final gone in [false, true]) {
      test('a lone .canvas whose holder is ${gone ? 'removed' : 'replaced'} while it is set aside stays', () async {
        await store().write(folder: r'D:\Notes', page: _page('p1', 'old'), baseText: null, time: t);
        dir.createSync(recursive: true);
        File('${dir.path}/orphan-1.canvas').writeAsStringSync(writePage(_page('p1', 'old')));
        final holder = File(files('.entry').single);
        final scratch = Directory('${root.path}/scratch');
        final other = await RecoveryStore(scratch, windows: false).write(
          folder: r'D:\Notes',
          page: _page('p1', 'other'),
          baseText: null,
          time: later,
        );
        var acted = false;
        Future<void> hook(String p) async {
          if (p != 'legacy-compare' || acted) return;
          acted = true;
          if (gone) {
            await userDelete(holder); // refused as busy: tried again, as Noted does
          } else {
            holder.writeAsStringSync(other.file.readAsStringSync());
          }
        }

        await store(hook: hook).list();
        expect(acted, isTrue);
        expect(files('.canvas'), hasLength(1));
        expect(File(files('.canvas').single).readAsStringSync(), startsWith(writePage(_page('p1', 'old'))));
      });
    }

    // Revision 5, reviewer 4: `_jsonHeld` by location key.
    test('a lone .json is removed when a later entry of the same location exists in another form (mobile)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        resetDeviceStorage();
      });
      resetDeviceStorage();
      final docs = Directory('${root.path}/Documents')..createSync(recursive: true);
      await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
      final folder = '${docs.path}/Noted/pages';
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await store().write(folder: folder, page: _page('p1', 'existing'), baseText: null, time: t);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      // The entry is re-keyed to @documents/ by the first listing.
      final first = await store().list();
      expect(File(files('.entry').single).readAsStringSync(), contains('@documents/'));
      expect(first.entries, hasLength(1));
      // A lone .json (the .canvas is gone, its delete failed once) of an older time, in the absolute form.
      dir.createSync(recursive: true);
      File('${dir.path}/${_legacyName(folder, 'p1')}.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'folder': folder,
          'pageId': 'p1',
          'time': t.subtract(const Duration(hours: 1)).toIso8601String(),
          'base': writePage(_page('p1', 'base')),
        }),
      );
      final l = await store().list();
      expect(l.problems, isEmpty);
      expect(files('.json'), isEmpty);
    });

    // Test 12 (rewritten, revision 5): on mobile E and the dup move to
    // @documents/ between two starts; the second start still finds T.
    test('mobile: after the re-key moved E and the dup, a replaced .canvas is published base-less, never with the .json base', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        resetDeviceStorage();
      });
      resetDeviceStorage();
      final docs = Directory('${root.path}/Documents')..createSync(recursive: true);
      await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
      final folder = '${docs.path}/Noted/pages';
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await store().write(folder: folder, page: _page('p1', 'existing'), baseText: null, time: later);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      legacy(folder, _page('p1', 'old'), base: writePage(withX(_page('p1', 'base'))), time: t);
      var n = 0;
      // The first start: D is published; the .canvas delete fails once.
      final first = await store(
        hook: (p) async {
          if (p == 'legacy-compare' && n++ < 2) throw const FileSystemException('injected'); // both passes of the listing
        },
      ).list();
      expect(first.problems, isNotEmpty);
      expect(files('.canvas'), hasLength(1));
      expect(files('.entry'), hasLength(2));
      for (final f in files('.entry')) {
        expect(File(f).readAsStringSync(), contains('@documents/'), reason: 're-keyed');
      }
      // The .canvas is replaced before the next start.
      File(files('.canvas').single).writeAsStringSync(writePage(_page('p1', 'replacement')));
      final second = await store().list();
      expect(second.entries.map((e) => e.page.meta.title).toSet(), {'existing', 'old', 'replacement'});
      expect(second.entries.where((e) => e.baseText != null), isEmpty, reason: 'no entry with the .json base');
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });

    test('a legacy .canvas that can not be read keeps the entry (done, never unlinked); once it reads, the usual path applies', () async {
      final s = store();
      await s.write(folder: r'D:\Notes', page: _page('p1', 'one'), baseText: null, time: t);
      final entry = (await s.list()).entries.single;
      dir.createSync(recursive: true);
      final canvas = File('${dir.path}/orphan-1.canvas')..writeAsStringSync(writePage(_page('p1', 'one')));
      final lock = canvas.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
      try {
        await s.delete(entry);
      } finally {
        lock.unlockSync();
        lock.closeSync();
      }
      expect(files('.entry'), hasLength(1), reason: 'not unlinked: the .canvas could not be read');
      expect(File(files('.entry').single).readAsStringSync(), contains('"done":true'));
      // Readable now: the listing removes the .canvas (an entry holds its text), and
      // with no .canvas left the done entry goes.
      final listed = (await s.list()).entries.single;
      expect(canvas.existsSync(), isFalse);
      await s.delete(listed);
      expect(files('.entry'), isEmpty);
    }, skip: Platform.isWindows ? null : 'needs a mandatory file lock (Windows)');

    test('two pairs of one page with the same text, superseded by a later entry: one entry is published, even when the first publish is cut short', () async {
      await store().write(folder: r'D:\Notes', page: _page('p1', 'existing'), baseText: null, time: later);
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')), time: t);
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'base')), time: t, stem: '${_legacyName(r'D:\Notes', 'p1')}_dup2');
      var n = 0;
      await store(
        hook: (p) async {
          if (p == 'envelope-published' && n++ == 0) throw const FileSystemException('injected');
        },
      ).list();
      final l = await store().list();
      expect(l.entries.where((e) => e.page.meta.title == 'old'), hasLength(1));
      expect(files('.canvas'), isEmpty);
    });

    test('a lone old page file replaced before it is removed is kept and reported', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      await store().list();
      legacy(r'D:\Notes', _page('p1', 'old'));
      File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.json').deleteSync();
      final b = writePage(_page('p1', 'replacement'));
      final l = await store(hook: replaceAt('legacy-half-read', '.canvas', b)).list();
      expect(l.problems, hasLength(1));
      expect(File(files('.canvas').single).readAsStringSync(), startsWith(b));
    });

    test('a lone old metadata file replaced before it is removed is kept and reported', () async {
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'b')));
      await store().list();
      final meta = jsonEncode({
        'format': 1,
        'folder': r'D:\Notes',
        'pageId': 'p1',
        'time': t.toIso8601String(),
        'base': writePage(_page('p1', 'b')),
      });
      final j = File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.json')..writeAsStringSync(meta);
      final other = '$meta '; // different bytes, still the same entry
      final l = await store(hook: replaceAt('legacy-half-read', '.json', other)).list();
      expect(l.problems, hasLength(1));
      expect(j.readAsStringSync(), startsWith(other));
    });

    test('a migration stopped between the two deletes leaves nothing to report', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      await store().list();
      legacy(r'D:\Notes', _page('p1', 'old')); // stopped after the first delete: only the page is left
      File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.json').deleteSync();
      expect(files('.canvas'), hasLength(1));
      final l = await store().list();
      expect(l.entries, hasLength(1));
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.entry'), hasLength(1));
    });

    test('a listing stopped between the two deletes finishes the migration before returning', () async {
      legacy(r'D:\Notes', _page('p1', 'old'));
      final l = await store(hook: _failAt('legacy-first-deleted')).list();
      expect(l.entries, hasLength(1));
      expect(l.problems, isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });

    test('a lone old metadata file that an entry already holds is removed, not reported', () async {
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'b')));
      await store().list();
      final meta = jsonEncode({
        'format': 1,
        'folder': r'D:\Notes',
        'pageId': 'p1',
        'time': t.toIso8601String(),
        'base': writePage(_page('p1', 'b')),
      });
      File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.json').writeAsStringSync(meta);
      final l = await store().list();
      expect(l.problems, isEmpty);
      expect(files('.json'), isEmpty);
      expect(l.entries, hasLength(1));
    });

    test('a lone old file that no entry holds is kept and reported', () async {
      dir.createSync(recursive: true);
      File('${dir.path}/orphan-1.canvas').writeAsStringSync(writePage(_page('p1', 'x')));
      final l = await store().list();
      expect(l.entries, isEmpty);
      expect(l.problems, hasLength(1));
      expect(File('${dir.path}/orphan-1.canvas').existsSync(), isTrue);
    });

    test('a lone old metadata file with another base and an equal time is kept and reported', () async {
      legacy(r'D:\Notes', _page('p1', 'old'), base: writePage(_page('p1', 'b')));
      await store().list();
      File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'folder': r'D:\Notes',
          'pageId': 'p1',
          'time': t.toIso8601String(),
          'base': writePage(_page('p1', 'another base')),
        }),
      );
      final l = await store().list();
      expect(l.problems, hasLength(1));
      expect(files('.json'), hasLength(1));
      expect(l.entries, hasLength(1));
    });

    test('a lone old metadata file that only a promoted tmp holds is removed in the same listing', () async {
      await expectLater(
        store(hook: _failAt('tmp-written')).write(
          folder: r'D:\Notes',
          page: _page('p1', 'new'),
          baseText: null,
          time: later,
        ),
        throwsA(isA<FileSystemException>()),
      );
      File('${dir.path}/${_legacyName(r'D:\Notes', 'p1')}.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'folder': r'D:\Notes',
          'pageId': 'p1',
          'time': t.toIso8601String(),
          'base': null,
        }),
      );
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'new');
      expect(l.problems, isEmpty);
      expect(files('.json'), isEmpty);
    });
  });

  group('R-10 one generation', () {
    test('a crash before publishing: a newer complete generation is promoted', () async {
      final base1 = writePage(_page('p1', 'base-one'));
      final base2 = writePage(_page('p1', 'base-two'));
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: base1, time: t);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'two'), baseText: base2, time: later),
        throwsA(isA<FileSystemException>()),
      );
      expect(files('.tmp'), hasLength(1));
      final l = await store().list();
      final e = l.entries.single;
      // The page and the base are of the same generation.
      expect(e.page.meta.title, 'two');
      expect(e.baseText, base2);
      expect(l.problems, isEmpty);
      expect(files('.tmp'), isEmpty);
    });

    test('a crash before publishing: a leftover that is older, or identical, is deleted as superseded', () async {
      final base1 = writePage(_page('p1', 'base-one'));
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: base1, time: t);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(
          folder: '/n',
          page: _page('p1', 'two'),
          baseText: null,
          time: t.subtract(const Duration(minutes: 1)),
        ),
        throwsA(isA<FileSystemException>()),
      );
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: base1, time: t),
        throwsA(isA<FileSystemException>()),
      );
      expect(files('.tmp'), hasLength(2));
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'one');
      expect(l.entries.single.baseText, base1);
      expect(l.problems, isEmpty);
      expect(files('.tmp'), isEmpty);
    });

    test('a leftover with the same time but other content is kept as a second entry', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'two'), baseText: null, time: t),
        throwsA(isA<FileSystemException>()),
      );
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'one', 'two'});
      expect(l.problems, isEmpty);
      expect(files('.tmp'), isEmpty);
      expect(files('.entry'), hasLength(2));
    });

    test('a leftover of a fresh slot goes to a free slot, never over the entry in slot 1', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final slot1 = File(files('.entry').single);
      final before = slot1.readAsStringSync();
      await expectLater(
        store(hook: _failAt('tmp-written')).write(
          folder: '/n',
          page: _page('p1', 'two'),
          baseText: null,
          time: later,
          freshSlot: true,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(files('.tmp').single, contains('_dup2.entry.'));
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title).toSet(), {'one', 'two'});
      expect(l.problems, isEmpty);
      expect(slot1.readAsStringSync(), before, reason: 'the entry in slot 1 is untouched');
      expect(files('.tmp'), isEmpty);
    });

    test('a leftover whose time can\'t be read is never superseded: kept and reported', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: later);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'two'), baseText: null, time: t),
        throwsA(isA<FileSystemException>()),
      );
      final tmp = File(files('.tmp').single);
      tmp.writeAsStringSync(tmp.readAsStringSync().replaceFirst(t.toIso8601String(), 'not a time'));
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'one');
      expect(l.problems, hasLength(1));
      expect(files('.tmp'), hasLength(1));
    });

    test('a crash on the first write: the complete leftover becomes the entry', () async {
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t),
        throwsA(isA<FileSystemException>()),
      );
      expect(files('.entry'), isEmpty);
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'one');
      expect(l.problems, isEmpty);
      expect(files('.tmp'), isEmpty);
    });

    test('a leftover that is cut short or inconsistent is kept and reported', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final entry = File(files('.entry').single);
      final text = entry.readAsStringSync();
      File('${entry.path}.1-1.tmp').writeAsStringSync(text.substring(0, text.length ~/ 2));
      final m = jsonDecode(text) as Map<String, dynamic>;
      m['pageId'] = 'other';
      File('${entry.path}.2-2.tmp').writeAsStringSync(jsonEncode(m));
      final l = await store().list();
      expect(l.entries, hasLength(1));
      expect(l.entries.single.page.meta.title, 'one');
      expect(l.problems, hasLength(2));
      expect(l.damaged, hasLength(2));
      expect(files('.tmp'), hasLength(2));
    });

    test('a leftover that another slot already holds is deleted, not renamed over an older slot', () async {
      await store().write(folder: '/n', page: _page('p1', 'old'), baseText: null, time: t);
      final slot1 = File(files('.entry').single);
      final oldText = slot1.readAsStringSync();
      await store().write(folder: '/n', page: _page('p1', 'new'), baseText: null, time: later);
      final newText = slot1.readAsStringSync();
      slot1.writeAsStringSync(oldText);
      File(slot1.path.replaceFirst('.entry', '_dup2.entry')).writeAsStringSync(newText);
      File('${slot1.path}.9-9.tmp').writeAsStringSync(newText);
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title).toList()..sort(), ['new', 'old']);
      expect(files('.tmp'), isEmpty);
      expect(files('.entry'), hasLength(2));
    });

    test('an unfinished write of the old layout is removed if an entry holds it, else reported', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      File('${dir.path}/a-1.canvas.tmp').writeAsStringSync(writePage(_page('p1', 'one')));
      File('${dir.path}/b-1.canvas.tmp').writeAsStringSync(writePage(_page('p1', 'not held')));
      final l = await store().list();
      expect(l.problems, hasLength(1));
      expect(files('.tmp').map((p) => p.split(RegExp(r'[\\/]')).last), ['b-1.canvas.tmp']);
    });

    test('a rename that fails keeps the complete tmp file, which the next listing promotes', () async {
      final s = store();
      await s.write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final entry = File(files('.entry').single);
      entry.deleteSync();
      Directory(entry.path).createSync(); // the rename can't replace a folder
      await expectLater(
        s.write(folder: '/n', page: _page('p1', 'two'), baseText: null, time: later),
        throwsA(isA<FileSystemException>()),
      );
      expect(files('.tmp'), hasLength(1));
      Directory(entry.path).deleteSync();
      final l = await s.list();
      expect(l.entries.single.page.meta.title, 'two');
      expect(l.problems, isEmpty);
      expect(files('.tmp'), isEmpty);
    });

    test('a write with a mark: the file carries it, and a failed rename leaves a marked tmp that the listing promotes marked', () async {
      final s = store();
      const mark = RecoveryLanded.settle(out: 'out text', copyName: 'c');
      final w = await s.write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, landed: mark);
      expect(w.landed, mark);
      expect(File(files('.entry').single).readAsStringSync(), contains('"landed"'));
      final entry = File(files('.entry').single);
      entry.deleteSync();
      Directory(entry.path).createSync();
      await expectLater(
        s.write(folder: '/n', page: _page('p1', 'two'), baseText: null, time: later, landed: mark),
        throwsA(isA<FileSystemException>()),
      );
      expect(files('.tmp'), hasLength(1));
      expect(File(files('.tmp').single).readAsStringSync(), contains('"landed"'), reason: 'never an unmarked tmp');
      Directory(entry.path).deleteSync();
      final l = await s.list();
      expect(l.entries.single.page.meta.title, 'two');
      expect(l.entries.single.landed, mark, reason: 'promoted marked');
      expect(files('.tmp'), isEmpty);
    });
    test('deleting a listed entry keeps a generation written after the listing', () async {
      final s = store();
      await s.write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final listed = (await s.list()).entries.single;
      await s.write(folder: '/n', page: _page('p1', 'newer'), baseText: null, time: later);
      await s.delete(listed);
      expect((await s.list()).entries.single.page.meta.title, 'newer');
      // The generation that was listed is deleted.
      await s.delete((await s.list()).entries.single);
      expect(files('.entry'), isEmpty);
    });

    test('an entry of another location or page under the same name is not overwritten', () async {
      // Entry for /a stored under the name that /b would use.
      final scratch = Directory('${root.path}/scratch');
      await RecoveryStore(scratch, windows: false).write(folder: '/b', page: _page('p1', 'b'), baseText: null, time: t);
      final nameOfB = scratch.listSync().single.path.split(RegExp(r'[\\/]')).last;
      await store().write(folder: '/a', page: _page('p1', 'a'), baseText: null, time: t);
      final entry = File(files('.entry').single);
      final aText = entry.readAsStringSync();
      final stolen = File('${dir.path}/$nameOfB');
      entry.renameSync(stolen.path);
      await store().write(folder: '/b', page: _page('p1', 'b'), baseText: null, time: later);
      expect(stolen.readAsStringSync(), aText);
      expect(files('.entry'), hasLength(2));
      expect(files('.entry').where((p) => p.contains('_dup2')), hasLength(1));
    });

    test('a listing waits for a write in progress', () async {
      final reached = Completer<void>();
      final gate = Completer<void>();
      final s = store(
        hook: (p) async {
          if (p != 'tmp-written') return;
          reached.complete();
          await gate.future;
        },
      );
      final w = s.write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      await reached.future;
      var listed = false;
      final listing = store().list().then((v) {
        listed = true;
        return v;
      });
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(listed, isFalse);
      gate.complete();
      await w;
      final l = await listing;
      expect(l.entries, hasLength(1));
      expect(l.problems, isEmpty);
      expect(files('.tmp'), isEmpty);
    });

    test('another spelling of the folder shares the sequence (Windows)', () async {
      final reached = Completer<void>();
      final gate = Completer<void>();
      final w = RecoveryStore(
        dir,
        hook: (p) async {
          if (p != 'tmp-written') return;
          reached.complete();
          await gate.future;
        },
      ).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      await reached.future;
      var listed = false;
      final other = RecoveryStore(Directory(dir.path.toUpperCase())).list().then((v) {
        listed = true;
        return v;
      });
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(listed, isFalse);
      gate.complete();
      await w;
      expect((await other).entries, hasLength(1));
    }, skip: !Platform.isWindows);

    test('an entry is one file', () async {
      await RecoveryStore(dir).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      expect(dir.listSync().whereType<File>(), hasLength(1));
      expect(files('.entry'), hasLength(1));
    });
  });

  group('R-6 identities must agree', () {
    Future<File> valid({String? base}) async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: base, time: t);
      return File(files('.entry').single);
    }

    Future<void> expectRejected(String path) async {
      final l = await store().list();
      expect(l.entries, isEmpty);
      expect(l.problems, hasLength(1));
      expect(l.damaged, hasLength(1));
      expect(File(path).existsSync(), isTrue);
    }

    test('the metadata page id differs from the page', () async {
      final f = await valid();
      final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      m['pageId'] = 'other';
      f.writeAsStringSync(jsonEncode(m));
      await expectRejected(f.path);
    });

    test('the page is another page', () async {
      final f = await valid();
      final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      m['page'] = writePage(_page('p2', 'two'));
      f.writeAsStringSync(jsonEncode(m));
      await expectRejected(f.path);
    });

    test('the base is another page', () async {
      final f = await valid(base: writePage(_page('p1', 'base')));
      final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      m['base'] = writePage(_page('p2', 'base'));
      f.writeAsStringSync(jsonEncode(m));
      await expectRejected(f.path);
    });

    test('the file name belongs to another entry', () async {
      final f = await valid();
      final moved = File('${dir.path}/p9-123.entry');
      f.renameSync(moved.path);
      await expectRejected(moved.path);
    });

    test('an old entry whose canvas is another page is not converted', () async {
      legacy('/n', _page('p1', 'one'), canvas: _page('p2', 'two'));
      final l = await store().list();
      expect(l.entries, isEmpty);
      expect(l.problems, hasLength(1));
      expect(files('.canvas'), hasLength(1));
      expect(files('.json'), hasLength(1));
      expect(files('.entry'), isEmpty);
    });
  });

  group('R-1 an invalid envelope is never replaced or trusted', () {
    // Rewrites the single entry so its metadata still matches but [change]
    // alters the fields; returns the new text.
    String corrupt(void Function(Map<String, dynamic> m) change) {
      final entry = File(files('.entry').single);
      final m = jsonDecode(entry.readAsStringSync()) as Map<String, dynamic>;
      change(m);
      final text = jsonEncode(m);
      entry.writeAsStringSync(text);
      return text;
    }

    for (final (name, change) in <(String, void Function(Map<String, dynamic>))>[
      ('the embedded page is another page', (m) => m['page'] = writePage(_page('other', 'x'))),
      ('the embedded page is unreadable', (m) => m['page'] = 'not a page'),
    ]) {
      test('a write over a slot whose $name keeps it and writes _dup2', () async {
        await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
        final slot1 = File(files('.entry').single);
        final bad = corrupt(change);
        await store().write(folder: '/n', page: _page('p1', 'two'), baseText: null, time: later);
        expect(slot1.readAsStringSync(), bad);
        final dup = files('.entry').where((p) => p.endsWith('_dup2.entry')).toList();
        expect(dup, hasLength(1));
        expect(jsonDecode(File(dup.single).readAsStringSync())['time'], later.toIso8601String());
        final l = await store().list();
        expect(l.entries.single.page.meta.title, 'two');
        // Only the invalid entry: a readable _dup slot is an entry like any other.
        expect(l.problems, hasLength(1));
      });
    }

    test('a valid tmp is not deleted against an invalid later envelope', () async {
      await store().write(folder: '/n', page: _page('p1', 'tmp'), baseText: null, time: later);
      final slot1 = File(files('.entry').single);
      File('${slot1.path}.9-9.tmp').writeAsStringSync(slot1.readAsStringSync());
      corrupt((m) {
        m['page'] = writePage(_page('other', 'x'));
        m['time'] = later.add(const Duration(hours: 1)).toIso8601String();
      });
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title), ['tmp']);
      expect(files('.tmp'), isEmpty);
      expect(files('.entry').where((p) => p.endsWith('_dup2.entry')), hasLength(1));
    });

    test('a lone old .canvas survives beside an invalid envelope with the same page text', () async {
      await store().write(folder: '/n', page: _page('p1', 'x'), baseText: null, time: t);
      final other = writePage(_page('other', 'x'));
      corrupt((m) => m['page'] = other);
      File('${dir.path}/a-1.canvas').writeAsStringSync(other);
      await store().list();
      expect(files('.canvas'), hasLength(1));
    });

    test('a tmp survives beside an envelope with the wrong file name and the same content', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final slot1 = File(files('.entry').single);
      final text = slot1.readAsStringSync();
      slot1.renameSync('${dir.path}/wrong-name.entry');
      File('${slot1.path}.9-9.tmp').writeAsStringSync(text);
      await store().list();
      expect(files('.tmp'), isEmpty);
      expect(slot1.existsSync(), isTrue);
      expect(slot1.readAsStringSync(), text);
    });

    test('migration does not delete an old copy because of an invalid envelope', () async {
      await store().write(folder: '/n', page: _page('p1', 'x'), baseText: null, time: t);
      corrupt((m) {
        m['page'] = writePage(_page('other', 'x'));
        m['time'] = later.add(const Duration(hours: 1)).toIso8601String();
      });
      legacy('/n', _page('p1', 'old'));
      final l = await store().list();
      expect(l.entries.map((e) => e.page.meta.title), ['old']);
      expect(files('.canvas'), isEmpty);
      expect(files('.json'), isEmpty);
    });
  });

  group('P5 a delete the page justifies (guardRetire, takeRetire)', () {
    Future<(RecoveryStore, RecoveryEntry)> one() async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', 'kept'), baseText: null, time: t);
      return (s, (await s.list()).entries.single);
    }

    test('a guard that holds: deleted', () async {
      final (s, e) = await one();
      s.guardRetire(e.key, () => true);
      await s.delete(e);
      expect(s.takeRetire(e.key), RetireOutcome.deleted);
      expect(files('.entry'), isEmpty);
    });

    test('a guard that refuses: the file stays, kept; and the guard outlives a delete', () async {
      final (s, e) = await one();
      s.guardRetire(e.key, () => false);
      await s.delete(e);
      await s.delete(e); // the delete only reads the guard: it is still there
      expect(files('.entry'), hasLength(1));
      expect(s.takeRetire(e.key), RetireOutcome.kept);
      expect(s.takeRetire(e.key), isNull, reason: 'taking ends the outcome and the guards');
      await s.delete(e);
      expect(files('.entry'), isEmpty, reason: 'an unguarded delete after the take');
    });

    test('a second guard composes with the first: both must pass', () async {
      final (s, e) = await one();
      var second = false;
      s.guardRetire(e.key, () => true);
      s.guardRetire(e.key, () => second);
      await s.delete(e);
      expect(s.takeRetire(e.key), RetireOutcome.kept);
      s.guardRetire(e.key, () => true);
      s.guardRetire(e.key, () => second = true);
      await s.delete(e);
      expect(s.takeRetire(e.key), RetireOutcome.deleted);
    });

    test('a guard that throws refuses; the delete itself is not tried', () async {
      final (s, e) = await one();
      s.guardRetire(e.key, () => throw const FileSystemException('read failed'));
      await s.delete(e);
      expect(s.takeRetire(e.key), RetireOutcome.kept);
      expect(files('.entry'), hasLength(1));
    });

    test('the guard runs after the delete hook, with nothing awaited before the unlink', () async {
      final calls = <String>[];
      final s = store(hook: (p) async => calls.add('hook:$p'));
      await s.write(folder: '/Notes', page: _page('p1', 'kept'), baseText: null, time: t);
      final e = (await s.list()).entries.single;
      s.guardRetire(e.key, () {
        calls.add('guard');
        return true;
      });
      await s.delete(e);
      expect(calls.indexOf('guard'), greaterThan(calls.indexOf('hook:delete')));
      s.takeRetire(e.key);
    });

    test('an entry file that can not be read is kept, not gone', () async {
      final (s, e) = await one();
      File(files('.entry').single).writeAsStringSync('{ not an entry');
      s.guardRetire(e.key, () => true);
      await s.delete(e, guarded: true);
      expect(s.takeRetire(e.key), RetireOutcome.kept);
      expect(files('.entry'), hasLength(1));
    });

    test('an unguarded delete of an entry file that can not be read fails, and the file stays (R-5 of 2026-12-23)', () async {
      final (s, e) = await one();
      File(files('.entry').single).writeAsStringSync('{ not an entry');
      await expectLater(s.delete(e), throwsA(isA<FileSystemException>()));
      expect(File(files('.entry').single).readAsStringSync(), '{ not an entry');
    });

    test('an unguarded delete leaves no outcome, and a new guard drops an old one', () async {
      final (s, e) = await one();
      await s.delete(e);
      expect(s.takeRetire(e.key), isNull);
      final (s2, e2) = await one();
      s2.guardRetire(e2.gen, () => false);
      await s2.delete(e2);
      s2.guardRetire(e2.gen, () => true); // an outcome of the earlier round is gone
      expect(s2.takeRetire(e2.gen), isNull);
    });

    test('no file: gone', () async {
      final (s, e) = await one();
      File(files('.entry').single).deleteSync();
      s.guardRetire(e.key, () => true);
      await s.delete(e);
      expect(s.takeRetire(e.key), RetireOutcome.gone);
    });

    test('a newer generation in the slot stays (regression)', () async {
      final (s, e) = await one();
      await s.write(folder: '/Notes', page: _page('p1', 'newer'), baseText: null, time: later);
      s.guardRetire(e.key, () => true);
      await s.delete(e);
      expect(s.takeRetire(e.key), RetireOutcome.newer);
      expect((await s.list()).entries.single.page.meta.title, 'newer');
    });
  });

  group('the landed mark (format key, step A, F)', () {
    const done = RecoveryLanded.done();
    const settle = RecoveryLanded.settle(out: 'OUT', theirs: 'THEIRS', copyName: 'copy.canvas', superseded: true);

    Future<(RecoveryStore, RecoveryEntry)> one([String title = 'kept']) async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', title), baseText: null, time: t);
      return (s, (await s.list()).entries.single);
    }

    Map<String, Object?> meta() => jsonDecode(File(files('.entry').single).readAsStringSync()) as Map<String, Object?>;

    test('no key: the file is byte for byte what it was, and clearing an unmarked entry writes nothing (regression)', () async {
      final (s, e) = await one();
      final bytes = File(files('.entry').single).readAsBytesSync();
      expect(meta().keys, ['format', 'folder', 'pageId', 'time', 'base', 'page']);
      expect(await s.writeLandedMark(e, null), LandedMarkOutcome.published);
      expect(File(files('.entry').single).readAsBytesSync(), bytes);
      expect(files('.tmp'), isEmpty);
      expect(e.landed, isNull);
    });

    test('a malformed landed key is listed, unmarked, and never a format error', () async {
      final (_, e) = await one();
      for (final bad in <Object?>['done', 3, [], {'done': false}, {'out': 1}, {'out': 'x', 'theirs': 4}, {'out': 'x', 'superseded': 'y'}, {}]) {
        final m = meta()..['landed'] = bad;
        File(e.file.path).writeAsStringSync(jsonEncode(m));
        final l = await store().list();
        expect(l.problems, isEmpty, reason: '$bad');
        expect(l.entries.single.landed, isNull, reason: '$bad');
        expect(l.entries.single.gen, e.gen);
      }
    });

    test('a mark is read back, a copy that is not a bare name is ignored, and the generation and verify do not see it', () async {
      final (s, e) = await one();
      expect(await s.writeLandedMark(e, settle), LandedMarkOutcome.published);
      final l = (await store().list()).entries.single;
      expect(l.landed, settle);
      expect(l.gen, e.gen);
      expect(await s.transaction((tx) => tx.verify(l)), isTrue);
      expect(await s.verify(e), isTrue);
      for (final copy in ['../x', 'a/b', r'a\b', '.', '..', '']) {
        File(e.file.path).writeAsStringSync(jsonEncode(meta()..['landed'] = {'out': 'o', 'theirs': null, 'copy': copy, 'superseded': false}));
        expect((await store().list()).entries.single.landed?.copyName, isNull, reason: 'copy "$copy" is ignored');
      }
    });

    test('a new generation drops the mark', () async {
      final (s, e) = await one();
      await s.writeLandedMark(e, done);
      expect(meta().containsKey('landed'), isTrue);
      await s.write(folder: '/Notes', page: _page('p1', 'newer'), baseText: null, time: later, replaceable: {e.gen});
      expect(meta().containsKey('landed'), isFalse);
    });

    test('a done entry is never deleted by migration or tmp settling', () async {
      final (s, e) = await one();
      await s.writeLandedMark(e, done);
      // An old-layout pair of the same entry, and a tmp holding it.
      legacy('/Notes', e.page, time: t);
      File('${e.file.path}.1-1.tmp').writeAsStringSync(File(e.file.path).readAsStringSync());
      final l = await store().list();
      expect(files('.json'), isEmpty);
      expect(files('.canvas'), isEmpty);
      expect(files('.tmp'), isEmpty);
      expect(files('.entry'), hasLength(1));
      expect(l.entries.single.isDone, isTrue);
    });

    test('A: another generation in the slot, or no file, is reported and nothing is written', () async {
      final (s, e) = await one();
      await s.write(folder: '/Notes', page: _page('p1', 'newer'), baseText: null, time: later, replaceable: {e.gen});
      final bytes = File(files('.entry').single).readAsBytesSync();
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.newer);
      expect(File(files('.entry').single).readAsBytesSync(), bytes);
      expect(files('.tmp'), isEmpty);
      File(files('.entry').single).deleteSync();
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.gone);
    });

    test('A: bytes changing after the read are read again; the same generation is tried once more', () async {
      final (s0, e) = await one();
      var touched = 0;
      final s = store(hook: (p) async {
        // Another writer touches the file after it was read, once.
        if (p == 'mark-read' && touched++ == 0) {
          File(e.file.path).writeAsStringSync('${File(e.file.path).readAsStringSync()} ');
        }
      });
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.published);
      expect(touched, 2, reason: 'the second attempt read it again');
      expect((await s0.list()).entries.single.isDone, isTrue);
      expect(files('.tmp'), isEmpty);
    });

    test('A: bytes that keep changing are not published, and leave no tmp', () async {
      final (s0, e) = await one();
      final s = store(hook: (p) async {
        if (p == 'mark-read') File(e.file.path).writeAsStringSync('${File(e.file.path).readAsStringSync()} ');
      });
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.failed);
      expect((await s0.list()).entries.single.landed, isNull);
      expect(files('.tmp'), isEmpty);
    });

    test('A: another generation arriving after the read is reported newer, and is not touched', () async {
      final (s0, e) = await one();
      final s = store(hook: (p) async {
        if (p == 'mark-read') {
          // Another writer's generation takes the slot (a later time).
          File(e.file.path).writeAsStringSync(jsonEncode(meta()..['time'] = later.toIso8601String()));
        }
      });
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.newer);
      final l = (await s0.list()).entries.single;
      expect(l.time, later);
      expect(l.landed, isNull);
      expect(files('.tmp'), isEmpty);
    });

    test('A: stillAllowed no and an abandoned transaction refuse; nothing is written', () async {
      final (s, e) = await one();
      final bytes = File(e.file.path).readAsBytesSync();
      expect(await s.transaction((tx) => tx.mark(e, done, stillAllowed: () => false)), LandedMarkOutcome.refused);
      expect(File(e.file.path).readAsBytesSync(), bytes);
      expect(files('.tmp'), isEmpty);
      final r = await s.transaction((tx) {
        tx.abandoned = true;
        return tx.mark(e, done);
      });
      expect(r, LandedMarkOutcome.refused);
      expect(File(e.file.path).readAsBytesSync(), bytes);
      expect(files('.tmp'), isEmpty);
      // The same mark already there is published without a write, but still asks.
      await s.writeLandedMark(e, done);
      expect(await s.transaction((tx) => tx.mark(e, done, stillAllowed: () => false)), LandedMarkOutcome.refused);
      expect(await s.transaction((tx) => tx.mark(e, done)), LandedMarkOutcome.published);
    });

    test('A: StorageBusy is not published and leaves no tmp', () async {
      final (s, e) = await one();
      final bytes = File(e.file.path).readAsBytesSync();
      final busy = _Busy();
      registerCoordinator(root.path, busy);
      addTearDown(() => unregisterCoordinator(root.path));
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.failed);
      expect(busy.calls, isNotEmpty);
      expect(File(e.file.path).readAsBytesSync(), bytes);
      expect(files('.tmp'), isEmpty);
    });

    test('both forms: inside a transaction and from a listing, it completes under the limit (no deadlock)', () async {
      final (s, e) = await one();
      final r = await s.transaction((tx) async {
        final out = await tx.mark(e, done);
        final l = await tx.list();
        return (out, l.entries.single.isDone);
      }, limit: const Duration(seconds: 5));
      expect(r, (LandedMarkOutcome.published, true));
      s.guardRetire(e.key, () => true);
      await s.transaction((tx) => tx.delete(e), limit: const Duration(seconds: 5));
      expect(s.takeRetire(e.key), RetireOutcome.deleted);
      expect(files('.entry'), isEmpty);
    });

    test('F: the copy a replace could not drop is removed at once; a listing after a crash removes it too, the mark stays', () async {
      final (_, e) = await one();
      final crashing = store(hook: (p) async {
        if (p == 'mark-aside-delete') throw const FileSystemException('injected');
      });
      // The mark is published; the set-aside copy of the earlier bytes can't be dropped.
      expect(await crashing.writeLandedMark(e, done), LandedMarkOutcome.published);
      List<String> strays() => [for (final f in dir.listSync().whereType<File>()) if (f.path.contains('cas-old') || f.path.contains('cas-verified') || f.path.contains('-conflict-') || f.path.contains('-recovered-')) f.path];
      expect(strays(), isEmpty, reason: 'the copy the replace kept is removed at once (F)');
      final l = await store().list();
      expect(l.entries.single.isDone, isTrue);
      expect(files('.entry'), hasLength(1), reason: 'a same-content leftover is removed');
      expect(strays(), isEmpty);
    });

    // Area-data-integrity 2026-12-20, R-2.
    test('a slot replaced by another version while a mark\'s cleanup runs: not marked, and the entry\'s text is kept', () async {
      final (_, e) = await one();
      final other = jsonEncode(meta()..['page'] = writePage(_page('p1', 'different')));
      final s = store(
        hook: (p) async {
          if (p == 'mark-final-check') File(e.file.path).writeAsStringSync(other);
        },
      );
      expect(await s.writeLandedMark(e, done), isNot(LandedMarkOutcome.published));
      expect(File(e.file.path).readAsStringSync(), other);
      expect(
        [for (final f in dir.listSync().whereType<File>()) f.readAsStringSync()].where((t) => t.contains('kept')),
        hasLength(1),
        reason: 'the entry\'s own text',
      );
      final l = await store().list();
      expect(l.entries.where((x) => x.isDone), isEmpty);
      expect(l.problems, isNotEmpty, reason: 'the kept file is reported');
    });

    test('a newer mark set right after a mark\'s publish is not written over', () async {
      final (_, e) = await one();
      final s = store();
      expect(await s.writeLandedMark(e, settle), LandedMarkOutcome.published);
      final text = e.file.readAsStringSync();
      expect(await s.writeLandedMark(e, null), LandedMarkOutcome.published);
      var publishes = 0;
      final other = store(
        hook: (p) async {
          if (p == 'mark-final-check' && publishes++ == 0) e.file.writeAsStringSync(text);
        },
      );
      expect(await other.writeLandedMark(e, done), LandedMarkOutcome.failed);
      expect(publishes, 1);
      expect(e.file.readAsStringSync(), text);
    });

    test('nor is one that came after a mark whose publish landed and said that the name was taken', () async {
      final (_, e) = await one();
      final s = store();
      expect(await s.writeLandedMark(e, settle), LandedMarkOutcome.published);
      final text = e.file.readAsStringSync();
      expect(await s.writeLandedMark(e, null), LandedMarkOutcome.published);
      final sent = loseNextPublish(isAt(e.file.path), Lost.replaced, saysTaken: true, newer: (_) => text);
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.failed);
      expect(sent, hasLength(1));
      expect(e.file.readAsStringSync(), text);
    });

    for (final (lost, saysTaken) in [(Lost.landed, false), (Lost.landed, true), (Lost.notLanded, false)]) {
      test('a mark whose publish ${lost.name}, ${saysTaken ? 'says taken' : 'throws'}: there once', () async {
        final (_, e) = await one();
        final sent = loseNextPublish(isAt(e.file.path), lost, saysTaken: saysTaken);
        expect(await store().writeLandedMark(e, settle), LandedMarkOutcome.published);
        expect(sent, hasLength(lost == Lost.landed ? 1 : 2));
        final l = await store().list();
        expect(l.entries.single.landed, isNotNull);
        expect(l.problems, isEmpty);
      });
    }

    test('nor is one that came after a mark whose publish landed and failed', () async {
      final (_, e) = await one();
      final s = store();
      expect(await s.writeLandedMark(e, settle), LandedMarkOutcome.published);
      final text = e.file.readAsStringSync();
      expect(await s.writeLandedMark(e, null), LandedMarkOutcome.published);
      addTearDown(() => debugPublishAsAndroid = nonLinkPublisher = null);
      debugPublishAsAndroid = true;
      var publishes = 0;
      nonLinkPublisher = (from, to, hook, {retainLink = false}) {
        hook?.call();
        final file = samePath(to, e.file.path) && !from.contains('.cas-');
        if (file) publishes++;
        if (File(to).existsSync()) return false;
        File(from).renameSync(to);
        if (!file || publishes > 1) return true;
        File(to).writeAsStringSync(text);
        throw const FileSystemException('lost', null, OSError('', 64));
      };
      expect(await s.writeLandedMark(e, done), LandedMarkOutcome.failed);
      expect(publishes, 1, reason: 'never tried over the newer one');
      expect(e.file.readAsStringSync(), text);
    });

    for (final (what, times) in [('for a moment', 1), ('for longer', 5)]) {
      test('a marked file held $what right after its publish: marked once, no copy left', () async {
        final (_, e) = await one();
        var left = 0;
        final s = store(
          hook: (p) async {
            if (p == 'mark-final-check') left = times;
          },
        );
        final r = await withHeldFile(e.file.path, () => left > 0 && left-- > 0, () => s.writeLandedMark(e, done));
        expect(r, LandedMarkOutcome.published);
        expect(meta()['landed'], {'done': true});
        expect(dir.listSync(), hasLength(1));
      });
    }

    // Another program puts another version of the entry in its place, once, at
    // each step of a write, a mark and a delete.
    group('an entry replaced once:', () {
      final other = _page('p1', 'theirs');

      // Runs [op] with the replacement at [step]; returns what the files hold.
      Future<List<String>> at(String step, Future<void> Function(RecoveryStore s, RecoveryEntry e) op) async {
        final (_, e) = await one();
        final theirs = jsonEncode(meta()..['page'] = writePage(other));
        var times = 0;
        void replace(String now) {
          if (now == step && times++ == 0) e.file.writeAsStringSync(theirs);
        }

        addTearDown(() => debugBeforeCompare = debugAfterMoveAside = null);
        debugBeforeCompare = (t) => samePath(t, e.file.path) ? replace('compared') : null;
        debugAfterMoveAside = (t) async => samePath(t, e.file.path) ? replace('moved') : null;
        // As the notebook's guard: what holds edits nothing else has stays.
        final s = store(hook: (p) async => replace(p))
          ..mayGo = (going, by, others, looks) async => () => !going.page.contains('theirs');
        await op(s, e);
        debugBeforeCompare = debugAfterMoveAside = null;
        expect(times, greaterThan(0), reason: 'the step was reached');
        final texts = [for (final f in dir.listSync().whereType<File>()) f.readAsStringSync()];
        expect(texts, contains(theirs), reason: 'their version, as they wrote it');
        return texts;
      }

      for (final step in ['mark-landed', 'mark-read', 'compared', 'moved', 'mark-aside-delete', 'mark-final-check']) {
        test('a mark, at $step', () async {
          final texts = await at(step, (s, e) async {
            expect(await s.writeLandedMark(e, done), LandedMarkOutcome.newer);
          });
          // Once it is moved aside only this store holds the entry.
          final ours = step == 'moved' || step == 'mark-aside-delete' || step == 'mark-final-check';
          expect(texts.where((t) => t.contains('kept')), hasLength(ours ? 1 : 0));
        });
      }

      for (final step in ['write', 'tmp-written']) {
        test('new edits, at $step', () async {
          var refused = false;
          final texts = await at(step, (s, e) async {
            try {
              await s.write(folder: '/Notes', page: _page('p1', 'edited'), baseText: null, time: later);
            } on RecoveryRefused {
              refused = true;
              await s.write(folder: '/Notes', page: _page('p1', 'edited'), baseText: null, time: later);
            }
          });
          expect(refused, step == 'tmp-written');
          expect(texts.where((t) => t.contains('edited')), hasLength(1));
        });
      }

      for (final step in ['delete', 'compared']) {
        test('a delete, at $step', () async {
          await at(step, (s, e) async {
            s.guardRetire(e.gen, () => true);
            await s.delete(e, guarded: true);
            expect(s.takeRetire(e.gen), RetireOutcome.newer);
          });
        });
      }
    });

    test('F: a leftover whose slot changes before the delete is kept', () async {
      final (_, e) = await one();
      final stem = e.file.path.split(RegExp(r'[\\/]')).last.replaceFirst('.entry', '');
      final left = File('${dir.path}/$stem-recovered-0a1b2c3d.entry')..writeAsBytesSync(e.file.readAsBytesSync());
      final s = store(
        hook: (p) async {
          if (p == 'leftover-delete') e.file.writeAsStringSync(jsonEncode(meta()..['page'] = writePage(_page('p1', 'different'))));
        },
      );
      await s.list();
      final text = writePage(e.page);
      expect(
        [for (final f in dir.listSync().whereType<File>()) if ((jsonDecode(f.readAsStringSync()) as Map)['page'] == text) f.path],
        hasLength(1),
        reason: 'the only file that holds it (${left.path})',
      );
    });

    test('F: a leftover with other content is kept and reported, never deleted', () async {
      final (s, e) = await one();
      final other = File('${dir.path}/${e.file.path.split(RegExp(r'[\\/]')).last.replaceFirst('.entry', '')}-conflict-0a1b2c3d.entry');
      other.writeAsStringSync(jsonEncode(meta()..['page'] = writePage(_page('p1', 'different'))));
      final l = await s.list();
      expect(other.existsSync(), isTrue);
      expect(l.problems, isNotEmpty);
    });

    test('F: a leftover that carries a mark the slot lacks hands it over first', () async {
      final (s, e) = await one();
      final stem = e.file.path.split(RegExp(r'[\\/]')).last.replaceFirst('.entry', '');
      final left = File('${dir.path}/$stem-recovered-0a1b2c3d.entry');
      left.writeAsStringSync(jsonEncode(meta()..['landed'] = done.toJson()));
      final l = await s.list();
      expect(left.existsSync(), isFalse);
      expect(l.entries.single.isDone, isTrue);
    });

    test('a leftover marker tmp is deleted by tmp settling, the entry unchanged', () async {
      final (s, e) = await one();
      final bytes = File(e.file.path).readAsBytesSync();
      File('${e.file.path}.1-1.tmp').writeAsStringSync(jsonEncode(meta()..['landed'] = done.toJson()));
      await s.list();
      expect(files('.tmp'), isEmpty);
      expect(File(e.file.path).readAsBytesSync(), bytes);
    });

    test('source check: the MCP server never reads or writes the mark or the recovery folder', () {
      final lib = Directory('../packages/noted_mcp/lib');
      expect(lib.existsSync(), isTrue);
      for (final f in lib.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final text = f.readAsStringSync();
        // The mark's key and its accessors; the entry log's own `AiEntryState.landed` is another thing.
        expect(RegExp(r'''['"]landed['"]|isLanded|markLanded|RecoveryLanded|RecoveryEntry''').hasMatch(text), isFalse, reason: f.path);
        expect(text.contains('RecoveryStore') || RegExp(r'''\.entry['"]''').hasMatch(text), isFalse, reason: f.path);
      }
    });

    test('a crash after the read, before anything is written: no mark, nothing left', () async {
      final (s, e) = await one();
      final bytes = File(e.file.path).readAsBytesSync();
      final crash = store(hook: (p) async {
        if (p == 'mark-read') throw const FileSystemException('injected');
      });
      expect(await crash.writeLandedMark(e, done), LandedMarkOutcome.failed);
      expect(File(e.file.path).readAsBytesSync(), bytes);
      expect(files('.tmp'), isEmpty);
      expect((await s.list()).entries.single.landed, isNull);
    });
  });

  // Run 2026-12-05-02, task 3: the `ai` key of an AI write kept in recovery.
  group('the ai key', () {
    const origin = RecoveryAiOrigin(code: 'c1', hash: 'h1', box: 'b1', mode: 'replace');

    test('is written with the entry, listed back, and is not part of the generation', () async {
      final s = store();
      final w = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, ai: origin);
      final e = (await s.list()).entries.single;
      expect(e.ai, origin);
      expect(e.gen, w.gen);
      expect(jsonDecode(File(e.file.path).readAsStringSync())['ai'], {'code': 'c1', 'hash': 'h1', 'box': 'b1', 'mode': 'replace'});
      expect(e.gen, s.generationFor('/Notes', t, null, writePage(_page('p1', 'a'))));
    });

    test('a missing key is no origin', () async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t);
      expect((await s.list()).entries.single.ai, isNull);
      expect(s.damagedAiWrites, isEmpty);
    });

    // 2026-12-30 verification R-8: two entries of one generation, one of them an AI write.
    Future<({RecoveryEntry ai, RecoveryEntry ordinary})> twins(RecoveryStore s) async {
      final ai = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, ai: origin);
      final ordinary = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t);
      expect(ordinary.gen, ai.gen);
      expect(ordinary.file.path, isNot(ai.file.path));
      return (ai: ai, ordinary: ordinary);
    }

    void giveTo(File f, RecoveryAiOrigin? ai) {
      final json = (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)..remove('ai');
      f.writeAsStringSync(jsonEncode({...json, if (ai != null) 'ai': ai.toJson()}));
    }

    test('an entry whose file holds another authority since does not verify', () async {
      final s = store();
      final w = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, ai: origin);
      expect(await s.verify(w), isTrue);
      giveTo(w.file, const RecoveryAiOrigin(code: 'c2', hash: 'h2', box: 'b1', mode: 'replace'));
      expect(await s.verify(w), isFalse);
      giveTo(w.file, null);
      expect(await s.verify(w), isFalse);
    });

    test('whether an entry still holds is asked of its own file, not of one of the same generation', () async {
      final s = store();
      final e = await twins(s);
      e.ordinary.file.deleteSync();
      expect(s.holdsNow(e.ordinary.key), isFalse);
      expect(s.holdsNow(e.ai.key), isTrue);
    });

    test('a page check for the delete of one entry does not hold for one of the same generation', () async {
      final s = store();
      final e = await twins(s);
      s.guardRetire(e.ordinary.key, () => false);
      await s.delete(e.ai);
      expect(e.ai.file.existsSync(), isFalse);
      await s.delete(e.ordinary, guarded: true);
      expect(s.takeRetire(e.ordinary.key), RetireOutcome.kept);
      expect(e.ordinary.file.existsSync(), isTrue);
    });

    test('a slot that turned into an AI write of the same generation while its entry was replaced: it is left alone', () async {
      File? slot;
      final s = store(
        hook: (p) async {
          if (p == 'tmp-written' && slot != null) giveTo(slot, origin);
        },
      );
      final w = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t);
      slot = w.file;
      await expectLater(
        s.write(folder: '/Notes', page: _page('p1', 'b'), baseText: null, time: later, replaceable: {w.key}),
        throwsA(isA<RecoveryRefused>()),
      );
      expect(jsonDecode(w.file.readAsStringSync())['ai'], origin.toJson());
      expect(files('.entry'), hasLength(1));
    });

    test('a write passes over an AI write by its own name and replaces the ordinary entry of the same generation', () async {
      final s = store();
      final e = await twins(s);
      final bytes = e.ai.file.readAsBytesSync();
      final w = await s.write(
        folder: '/Notes',
        page: _page('p1', 'b'),
        baseText: null,
        time: later,
        replaceable: {e.ordinary.key},
        passOver: {e.ai.key},
      );
      expect(w.file.path, e.ordinary.file.path);
      expect(e.ai.file.readAsBytesSync(), bytes);
      expect(files('.entry'), hasLength(2));
    });

    test('a write that is not an AI write never replaces the slot of one', () async {
      final s = store();
      final ai = await s.write(folder: '/Notes', page: _page('p1', 'ai'), baseText: null, time: t, freshSlot: true, ai: origin);
      await s.write(folder: '/Notes', page: _page('p1', 'mine'), baseText: null, time: later);
      final l = (await s.list()).entries;
      expect(l, hasLength(2));
      expect(l.firstWhere((e) => e.gen == ai.gen).ai, origin);
      expect(l.firstWhere((e) => e.gen != ai.gen).ai, isNull);
    });

    test('a mark keeps the key', () async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, ai: origin);
      final e = (await s.list()).entries.single;
      expect(await s.writeLandedMark(e, const RecoveryLanded.done()), LandedMarkOutcome.published);
      expect((await s.list()).entries.single.ai, origin);
    });

    test('_listOnce: the same content with and without an origin lists as two entries', () async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, ai: origin);
      await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true);
      expect((await s.list()).entries.map((e) => e.ai == null).toSet(), {true, false});
      expect(files('.entry'), hasLength(2));
    });

    test('a leftover that is identical but for its origin is kept, not deleted as superseded; promotion keeps the origin', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, ai: origin),
        throwsA(isA<FileSystemException>()),
      );
      expect(files('.tmp'), hasLength(1));
      final l = await store().list();
      expect(l.entries, hasLength(2));
      expect(l.entries.where((e) => e.ai == origin), hasLength(1));
      expect(files('.tmp'), isEmpty);
      expect(files('.entry'), hasLength(2));
    });

    test('a leftover with the same origin as the entry is deleted as identical', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, ai: origin);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, ai: origin),
        throwsA(isA<FileSystemException>()),
      );
      final l = await store().list();
      expect(l.entries, hasLength(1));
      expect(files('.tmp'), isEmpty);
    });

    // 2026-12-23 run-diff R-3: the authority is part of what a delete was asked for.
    for (final (what, had, now) in [
      ('another authority', origin, const {'code': 'c2', 'hash': 'h2', 'box': 'b1', 'mode': 'replace'}),
      ('no authority', origin, null),
      ('an authority where there was none', null, const {'code': 'c1', 'hash': 'h1', 'box': 'b1', 'mode': 'replace'}),
    ]) {
      for (final marks in [false, true]) {
        test('a delete of an entry whose file now holds $what${marks ? ', put there before the done mark' : ''}: the file stays as it is', () async {
          late String path;
          late List<int> bytes;
          void swap() {
            final j = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>..remove('ai');
            File(path).writeAsStringSync(jsonEncode({...j, 'ai': ?now}));
            bytes = File(path).readAsBytesSync();
          }

          final s = store(hook: (p) async {
            if (marks && p == 'mark-landed') swap();
          });
          final e = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, ai: had);
          path = e.file.path;
          // A legacy page with the same text: the delete writes the done mark instead.
          if (marks) File('${dir.path}/old.canvas').writeAsStringSync(e.pageText);
          if (!marks) swap();

          s.guardRetire(e.key, () => true);
          await s.delete(e, guarded: true);

          expect(s.takeRetire(e.key), RetireOutcome.newer);
          expect(File(path).readAsBytesSync(), bytes);
        });
      }
    }
    test('mobile: the re-key keeps the origin, and an entry identical but for its origin is not taken for the same generation', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        resetDeviceStorage();
      });
      resetDeviceStorage();
      final docs = Directory('${root.path}/Documents')..createSync(recursive: true);
      await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
      final folder = '${docs.path}/Noted/pages';
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await store().write(folder: folder, page: _page('p1', 'same'), baseText: null, time: t, freshSlot: true, ai: origin);
      await store().write(folder: folder, page: _page('p1', 'same'), baseText: null, time: t, freshSlot: true);
      expect(files('.entry'), hasLength(2));
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      final l = await store().list();

      expect(l.problems, isEmpty);
      expect(l.entries, hasLength(2), reason: 'not merged into one');
      expect(l.entries.where((e) => e.ai == origin), hasLength(1), reason: 'the re-keyed copy keeps its origin');
      expect(l.entries.where((e) => e.ai == null), hasLength(1));
      for (final f in files('.entry')) {
        expect(File(f).readAsStringSync(), contains('@documents/'), reason: 're-keyed');
      }
    });
  });

  // Area 3, R-6: a key that is there but can't be read is an AI write whose
  // authority nobody can check: held, never an ordinary entry.
  group('a damaged ai key', () {
    const origin = RecoveryAiOrigin(code: 'c1', hash: 'h1', box: 'b1', mode: 'replace');
    const noBox = {'code': 'c1', 'hash': 'h1', 'mode': 'replace'};

    // Sets the `ai` key of the entry file at [path]; its bytes then.
    List<int> damage(String path, [Object? value = noBox, Map<String, Object?> more = const {}]) {
      final j = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      File(path).writeAsStringSync(jsonEncode({...j, 'ai': value, ...more}));
      return File(path).readAsBytesSync();
    }

    // One AI entry of page p1 in /n, damaged.
    Future<({String path, List<int> bytes})> one({String title = 'ai', Map<String, Object?> more = const {}}) async {
      await store().write(folder: '/n', page: _page('p1', title), baseText: null, time: t, freshSlot: true, ai: origin);
      final path = files('.entry').single;
      return (path: path, bytes: damage(path, noBox, more));
    }

    for (final (name, bad) in <(String, Object?)>[
      ('text', 'x'),
      ('a number', 3),
      ('null', null),
      ('a list', ['c1']),
      ('an empty object', <String, Object?>{}),
      ('no code', {'hash': 'h', 'box': 'b', 'mode': 'append'}),
      ('no hash', {'code': 'c', 'box': 'b', 'mode': 'append'}),
      ('no box', {'code': 'c', 'hash': 'h', 'mode': 'append'}),
      ('no mode', {'code': 'c', 'hash': 'h', 'box': 'b'}),
      ('a code that is no text', {'code': 1, 'hash': 'h', 'box': 'b', 'mode': 'append'}),
      ('an empty code', {'code': '', 'hash': 'h', 'box': 'b', 'mode': 'append'}),
      ('an empty hash', {'code': 'c', 'hash': '', 'box': 'b', 'mode': 'append'}),
      ('an empty box', {'code': 'c', 'hash': 'h', 'box': '', 'mode': 'append'}),
      ('an unknown mode', {'code': 'c', 'hash': 'h', 'box': 'b', 'mode': 'm'}),
    ]) {
      test('$name: held, not an entry and not a problem; the file stays as it is, also after a restart', () async {
        await store().write(folder: '/n', page: _page('p1', 'ai'), baseText: null, time: t, freshSlot: true, ai: origin);
        final path = files('.entry').single;
        final bytes = damage(path, bad);
        for (var start = 0; start < 2; start++) {
          final s = store();
          final l = await s.list();
          expect(l.entries, isEmpty);
          expect(s.indexEntries, isEmpty);
          expect(l.problems, isEmpty);
          expect(l.damaged, isEmpty);
          final d = s.damagedAiWrites.single;
          expect((d.pageId, d.title), ('p1', 'ai'));
          expect(s.damagedAiOfPage('p1'), [d]);
          expect(s.damagedAiOfPage('p2'), isEmpty);
          expect(File(path).readAsBytesSync(), bytes);
        }
        final reader = store();
        await reader.indexReadOnly();
        expect(reader.indexEntries, isEmpty);
        expect(reader.damagedAiWrites, hasLength(1), reason: 'a process that only reads knows it too');
      });
    }

    test('the modes of an AI write are read as before', () async {
      for (final mode in ['append', 'replaceAi', 'replace']) {
        expect(RecoveryAiOrigin.fromJson({'code': 'c', 'hash': 'h', 'box': 'b', 'mode': mode})?.mode, mode);
      }
    });

    test('one whose name does not fit its content is reported as any other', () async {
      final o = await one();
      File(o.path).renameSync('${dir.path}/other-1.entry');
      final s = store();
      final l = await s.list();
      expect(l.problems, hasLength(1));
      expect(s.damagedAiWrites, isEmpty);
      expect(File('${dir.path}/other-1.entry').readAsBytesSync(), o.bytes);
    });

    test('with a `done` mark it is not landed: it is neither offered for deletion nor removed', () async {
      final o = await one(more: {'landed': const RecoveryLanded.done().toJson()});
      final s = store();
      await s.list();
      expect(s.landedEntries, isEmpty);
      expect(s.damagedAiWrites, hasLength(1));
      expect(File(o.path).readAsBytesSync(), o.bytes);
    });

    test('a later write of the page takes another slot and supersedes nothing', () async {
      final o = await one();
      final s = store();
      await s.list();
      await s.write(folder: '/n', page: _page('p1', 'mine'), baseText: null, time: later);
      await s.write(folder: '/n', page: _page('p1', 'mine again'), baseText: null, time: later.add(const Duration(minutes: 1)));
      final l = await s.list();
      expect(l.entries.map((e) => e.page.meta.title), ['mine again']);
      expect(File(o.path).readAsBytesSync(), o.bytes);
      expect(s.damagedAiWrites, hasLength(1));
    });

    test('an unfinished write with one is not promoted: it is kept and reported', () async {
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'ai'), baseText: null, time: t, freshSlot: true, ai: origin),
        throwsA(isA<FileSystemException>()),
      );
      final tmp = files('.tmp').single;
      final bytes = damage(tmp);
      final s = store();
      final l = await s.list();
      expect(l.entries, isEmpty);
      expect(files('.entry'), isEmpty);
      expect(File(tmp).readAsBytesSync(), bytes);
      expect(l.problems.single, contains("its AI write details can't be read"));
    });

    test('it holds nothing for others: an unfinished write with the same page is promoted, not dropped', () async {
      final o = await one(title: 'same');
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'same'), baseText: null, time: t, freshSlot: true),
        throwsA(isA<FileSystemException>()),
      );
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'same');
      expect(l.entries.single.ai, isNull);
      expect(files('.entry'), hasLength(2), reason: 'the unfinished write has a file of its own');
      expect(File(o.path).readAsBytesSync(), o.bytes);
    });

    test('an old pair with the same page is converted, not dropped as held', () async {
      final o = await one(title: 'same');
      legacy('/n', _page('p1', 'same'));
      final l = await store().list();
      expect(l.entries.single.page.meta.title, 'same');
      expect(files('.json'), isEmpty);
      expect(files('.entry'), hasLength(2), reason: 'the old pair has a file of its own');
      expect(File(o.path).readAsBytesSync(), o.bytes);
    });

    test('a kept copy (-conflict-) with one is never cleaned up', () async {
      await store().write(folder: '/n', page: _page('p1', 'mine'), baseText: null, time: t);
      final entry = files('.entry').single;
      final copy = '${entry.substring(0, entry.length - '.entry'.length)}-conflict-0a1b2c3d.entry';
      File(entry).copySync(copy);
      final bytes = damage(copy);
      final l = await store().list();
      expect(l.entries, hasLength(1));
      expect(File(copy).readAsBytesSync(), bytes);
      expect(l.problems, hasLength(1));
    });

    test('mobile: an old-form file with one is not re-keyed, and a landed entry of its page is not deleted meanwhile', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        resetDeviceStorage();
      });
      resetDeviceStorage();
      final docs = Directory('${root.path}/Documents')..createSync(recursive: true);
      await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
      final folder = '${docs.path}/Noted/pages';
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await store().write(folder: folder, page: _page('p1', 'same'), baseText: null, time: t, freshSlot: true, ai: origin);
      final old = files('.entry').single;
      final bytes = damage(old);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final twin = await store().write(folder: folder, page: _page('p1', 'same'), baseText: null, time: t, freshSlot: true, ai: origin);
      expect(await store().writeLandedMark(twin, const RecoveryLanded.done()), LandedMarkOutcome.published);

      final s = store();
      final l = await s.list();
      expect(l.entries, hasLength(1));
      expect(s.damagedAiOfPage('p1'), hasLength(1));
      await expectLater(s.transaction((tx) => tx.delete(l.entries.single)), throwsA(isA<FileSystemException>()));

      expect(l.entries.single.file.existsSync(), isTrue);
      expect(File(old).readAsBytesSync(), bytes);
    });

    test('deleteDamagedAi removes exactly the listed file; one that changed is kept; one that is gone counts as deleted', () async {
      final o = await one();
      final s = store();
      await s.list();
      final first = s.damagedAiWrites.single;
      final changed = damage(o.path, 'other');
      expect(await s.transaction((tx) => tx.deleteDamagedAi(first)), isFalse);
      expect(File(o.path).readAsBytesSync(), changed);
      await s.list();
      final second = s.damagedAiWrites.single;
      expect(second.key, isNot(first.key));
      expect(await s.transaction((tx) => tx.deleteDamagedAi(second)), isTrue);
      expect(dir.listSync(), isEmpty);
      expect(s.damagedAiWrites, isEmpty);
      expect(await s.transaction((tx) => tx.deleteDamagedAi(second)), isTrue);
    });

    test('the recovery folder gone: nothing is listed as held any more', () async {
      await one();
      final s = store();
      await s.list();
      expect(s.damagedAiWrites, hasLength(1));
      dir.deleteSync(recursive: true);
      await s.list();
      expect(s.damagedAiWrites, isEmpty);
    });

    group('a delete of an entry removes only the bytes it read:', () {
      Future<(RecoveryStore, RecoveryEntry)> entry(void Function(String path) meanwhile) async {
        await store().write(folder: '/n', page: _page('p1', 'ai'), baseText: null, time: t, freshSlot: true, ai: origin);
        final path = files('.entry').single;
        final s = store(hook: (p) async {
          if (p == 'delete') meanwhile(path);
        });
        return (s, (await s.list()).entries.single);
      }

      test('a damaged marker put there meanwhile: kept, and the delete fails', () async {
        late List<int> bytes;
        final (s, e) = await entry((p) => bytes = damage(p));
        await expectLater(s.transaction((tx) => tx.delete(e)), throwsA(isA<FileSystemException>()));
        expect(e.file.readAsBytesSync(), bytes);
        await s.list();
        expect(s.damagedAiWrites, hasLength(1));
      });

      test('a newer generation put there meanwhile: it stays', () async {
        late List<int> bytes;
        final (s, e) = await entry((p) {
          final j = jsonDecode(File(p).readAsStringSync()) as Map<String, dynamic>;
          File(p).writeAsStringSync(jsonEncode({...j, 'page': writePage(_page('p1', 'newer')), 'time': later.toIso8601String()}));
          bytes = File(p).readAsBytesSync();
        });
        s.guardRetire(e.key, () => true);
        await s.transaction((tx) => tx.delete(e, guarded: true));
        expect(s.takeRetire(e.key), RetireOutcome.newer);
        expect(e.file.readAsBytesSync(), bytes);
      });

      test('the page check fails right before the unlink: kept, with the file as it was', () async {
        final (s, e) = await entry((_) {});
        final bytes = e.file.readAsBytesSync();
        var asked = 0;
        s.guardRetire(e.key, () => ++asked < 2);
        await s.transaction((tx) => tx.delete(e, guarded: true));
        expect(s.takeRetire(e.key), RetireOutcome.kept);
        expect(asked, 2);
        expect(e.file.readAsBytesSync(), bytes);
        expect(s.indexEntries, hasLength(1));
      });

      test('the page check fails at the last look before the aside goes: kept, with the file as it was (R-7 of 2026-12-23)', () async {
        final (s, e) = await entry((_) {});
        final bytes = e.file.readAsBytesSync();
        var asked = 0;
        s.guardRetire(e.key, () => ++asked < 3);
        await s.transaction((tx) => tx.delete(e, guarded: true));
        expect(s.takeRetire(e.key), RetireOutcome.kept);
        expect(asked, 3);
        expect(e.file.readAsBytesSync(), bytes);
        expect(s.indexEntries, hasLength(1));
      });
    });
  });

  group('the consumed key (the merged-copy mark)', () {
    final theirs = RawJson.encode({'id': 'n1', 'type': 'noted.note'});
    final conflict = BoxConflict.other(node: theirs, at: 5).raw.text;
    final mark = RecoveryConsumed(
      copyTime: 1234,
      deleted: {'n2', 'n1'},
      hasAiAccess: true,
      aiAccess: '"guarded"',
      resolved: {'b1': {conflict}},
      dismissed: {'b2'},
    );

    test('round-trips through the entry, the listing and the index', () async {
      final s = store();
      final w = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, consumed: mark);
      expect(w.consumed, mark);
      expect(s.indexEntries.single.consumed, mark);
      final e = (await s.list()).entries.single;
      expect(e.consumed, mark);
      expect(s.indexEntries.single.consumed, mark);
      final j = jsonDecode(File(e.file.path).readAsStringSync())['consumed'] as Map;
      expect(j['copyTime'], 1234);
      expect((j['own'] as Map)['deleted'], ['n1', 'n2']);
      expect((j['own'] as Map)['ai'], {'value': '"guarded"'});
      expect((j['own'] as Map)['resolved'], {'b1': [conflict]});
      expect((j['own'] as Map)['dismissed'], ['b2']);
      // The AI field removed is a null value, not no key.
      final removed = RecoveryConsumed(copyTime: 1, hasAiAccess: true);
      expect(RecoveryConsumed.fromJson(removed.toJson())!.hasAiAccess, isTrue);
      expect(RecoveryConsumed.fromJson(removed.toJson())!.aiAccess, isNull);
      expect(RecoveryConsumed.fromJson(RecoveryConsumed(copyTime: 1).toJson())!.hasAiAccess, isFalse);
    });

    test('is not part of the generation, and a key that cannot be read is no mark', () async {
      final s = store();
      final w = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, consumed: mark);
      expect(w.gen, s.generationFor('/Notes', t, null, writePage(_page('p1', 'a'))));
      final f = files('.entry').single;
      for (final bad in <Object?>[
        'x',
        3,
        {'copyTime': 'x', 'own': {}},
        {'copyTime': 1},
        {'copyTime': 1, 'own': {'deleted': 'n1'}},
        {'copyTime': 1, 'own': {'ai': {'value': '{not json'}}},
        {'copyTime': 1, 'own': {'resolved': {'b1': ['{"a":1}']}}},
        {'copyTime': 1, 'own': {'resolved': {'b1': ['{bad']}}},
      ]) {
        final j = jsonDecode(File(f).readAsStringSync()) as Map<String, dynamic>;
        File(f).writeAsStringSync(jsonEncode({...j, 'consumed': bad}));
        final e = (await s.list()).entries.single;
        expect(e.consumed, isNull, reason: '$bad');
        expect(e.gen, w.gen, reason: 'the same generation');
      }
    });

    group('writeConsumedMark', () {
      Future<(RecoveryStore, RecoveryEntry)> plain() async {
        final s = store();
        await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, consumed: RecoveryConsumed(copyTime: 1));
        return (s, (await s.list()).entries.single);
      }

      test('writes the mark over the same generation and keeps the other keys', () async {
        final (s, e) = await plain();
        expect(await s.writeConsumedMark(e, mark), LandedMarkOutcome.published);
        expect((await s.list()).entries.single.consumed, mark);
        expect(s.indexEntries.single.consumed, mark);
        expect((await s.list()).entries.single.gen, e.gen);
        expect(files('.tmp'), isEmpty);
      });

      test('refuses when the bytes changed after the read, and for another generation', () async {
        final (s0, e) = await plain();
        final s = store(hook: (p) async {
          if (p == 'mark-read') File(e.file.path).writeAsStringSync('${File(e.file.path).readAsStringSync()} ');
        });
        expect(await s.writeConsumedMark(e, mark), LandedMarkOutcome.failed, reason: 'bytes that keep changing');
        expect((await s0.list()).entries.single.consumed, RecoveryConsumed(copyTime: 1));
        final j = jsonDecode(File(e.file.path).readAsStringSync()) as Map<String, dynamic>;
        File(e.file.path).writeAsStringSync(jsonEncode({...j, 'time': later.toIso8601String()}));
        expect(await s0.writeConsumedMark(e, mark), LandedMarkOutcome.newer);
        expect((await s0.list()).entries.single.consumed, RecoveryConsumed(copyTime: 1));
      });

      test('refuses when there is a landed mark', () async {
        final (s, e) = await plain();
        expect(await s.writeLandedMark(e, RecoveryLanded.settle(out: writePage(_page('p1', 'a')))), LandedMarkOutcome.published);
        final bytes = File(e.file.path).readAsBytesSync();
        expect(await s.writeConsumedMark((await s.list()).entries.single, mark), LandedMarkOutcome.refused);
        expect(File(e.file.path).readAsBytesSync(), bytes);
      });
    });

    test('a landed write keeps the key, in the bytes and in the index entry', () async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, consumed: mark);
      final e = (await s.list()).entries.single;
      expect(await s.writeLandedMark(e, const RecoveryLanded.done()), LandedMarkOutcome.published);
      expect(s.indexEntries.single.consumed, mark, reason: 'the index entry');
      expect(jsonDecode(File(e.file.path).readAsStringSync())['consumed'], isNotNull, reason: 'the bytes');
      expect((await s.list()).entries.single.consumed, mark);
    });

    test('a write without the key passes over a marked slot, and the marked one is replaced only by a marked write', () async {
      final s = store();
      final m = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, consumed: mark);
      await s.write(folder: '/Notes', page: _page('p1', 'mine'), baseText: null, time: later);
      final l = (await s.list()).entries;
      expect(l, hasLength(2));
      expect(l.firstWhere((e) => e.gen == m.gen).consumed, mark);
      expect(l.firstWhere((e) => e.gen != m.gen).consumed, isNull);
      expect(l.firstWhere((e) => e.gen != m.gen).page.meta.title, 'mine');
      expect(files('.entry'), hasLength(2));
    });

    test('_listOnce: the same content with and without the key lists as two entries', () async {
      final s = store();
      await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, consumed: mark);
      await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true);
      expect((await s.list()).entries.map((e) => e.consumed == null).toSet(), {true, false});
      expect(files('.entry'), hasLength(2));
    });

    test('a crashed mark write: its tmp is the slot\'s mark write, not a second slot of one generation', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, consumed: mark),
        throwsA(isA<FileSystemException>()),
      );
      final l = await store().list();
      expect(l.entries, hasLength(1), reason: 'one generation, one entry');
      expect(l.entries.single.consumed, mark);
      expect(files('.entry'), hasLength(1));
      expect(files('.tmp'), isEmpty);
    });

    test('a crashed mark write from one mark to another: its tmp replaces the marked slot', () async {
      final newer = RecoveryConsumed(copyTime: mark.copyTime, deleted: {'n1'});
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, consumed: mark);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, consumed: newer),
        throwsA(isA<FileSystemException>()),
      );
      final l = await store().list();
      expect(l.entries, hasLength(1), reason: 'one generation, one entry');
      expect(l.entries.single.consumed, newer);
      expect(files('.entry'), hasLength(1));
      expect(files('.tmp'), isEmpty);
    });

    test('a crashed mark write settles into the slot of its generation, not a free slot 1', () async {
      final newer = RecoveryConsumed(copyTime: mark.copyTime, deleted: {'n1'});
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, consumed: mark);
      final all = files('.entry')..sort();
      final dup = all.firstWhere((f) => f.contains('_dup'));
      for (final f in all) {
        if (f != dup) File(f).deleteSync(); // slot 1's entry is retired
      }
      expect(files('.entry'), [dup]);
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, consumed: newer),
        throwsA(isA<FileSystemException>()),
      );
      final l = await store().list();
      expect(l.entries, hasLength(1), reason: 'one generation, one entry');
      expect(l.entries.single.consumed, newer);
      expect(files('.entry'), [dup], reason: 'in the slot that held the generation');
      expect(files('.tmp'), isEmpty);
    });

    test('a marked tmp is carried to an unmarked slot whatever its time', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final slot = files('.entry').single;
      final j = jsonDecode(File(slot).readAsStringSync()) as Map<String, dynamic>;
      File('$slot.1-1.tmp').writeAsStringSync(jsonEncode({...j, 'consumed': mark.toJson()}));
      final l = await store().list();
      expect(l.entries.single.consumed, mark, reason: 'the only mark there is is kept');
      expect(files('.entry'), hasLength(1));
      expect(files('.tmp'), isEmpty);
    });

    test('a tmp older than its slot\'s last write never replaces it', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, consumed: mark);
      final slot = files('.entry').single;
      final j = jsonDecode(File(slot).readAsStringSync()) as Map<String, dynamic>;
      File('$slot.1-1.tmp').writeAsStringSync(jsonEncode({...j, 'consumed': RecoveryConsumed(copyTime: mark.copyTime, deleted: {'old'}).toJson()}));
      final l = await store().list();
      expect(l.entries.single.consumed, mark);
      expect(files('.entry'), hasLength(1));
      expect(files('.tmp'), isEmpty);
    });

    // Two merged copies with the same text, base and location, and a new mark for
    // both: the first entry has it, the second one's write stopped at its tmp (R-2).
    Future<({RecoveryEntry a, RecoveryEntry b, RecoveryConsumed newer})> secondMarkInterrupted() async {
      final newer = RecoveryConsumed(copyTime: mark.copyTime, deleted: {'n1'});
      final a = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true, consumed: mark);
      final b = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: later, freshSlot: true, consumed: mark);
      expect(await store().writeConsumedMark(a, newer), LandedMarkOutcome.published);
      final j = jsonDecode(b.file.readAsStringSync()) as Map<String, dynamic>;
      final micros = DateTime.now().add(const Duration(seconds: 5)).microsecondsSinceEpoch;
      File('${b.file.path}.$micros-1.tmp').writeAsStringSync(jsonEncode({...j, 'consumed': newer.toJson()}));
      return (a: a, b: b, newer: newer);
    }

    test('two entries of one text, the second mark write interrupted: after a restart both have the new mark', () async {
      final (:a, :b, :newer) = await secondMarkInterrupted();
      final l = await store().list();
      expect({for (final e in l.entries) e.gen: e.consumed}, {a.gen: newer, b.gen: newer}, reason: 'the tmp goes to its own generation');
      expect(files('.tmp'), isEmpty);
      expect(l.problems, isEmpty);
    });

    test('two entries of one text, the interrupted write is the first one\'s: it goes to its own generation too', () async {
      final newer = RecoveryConsumed(copyTime: mark.copyTime, deleted: {'n1'});
      final a = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, freshSlot: true);
      final b = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: later, freshSlot: true, consumed: newer);
      final j = jsonDecode(a.file.readAsStringSync()) as Map<String, dynamic>;
      File('${a.file.path}.1-1.tmp').writeAsStringSync(jsonEncode({...j, 'consumed': newer.toJson()}));
      final l = await store().list();
      expect({for (final e in l.entries) e.gen: e.consumed}, {a.gen: newer, b.gen: newer});
      expect(files('.tmp'), isEmpty);
    });

    test('a tmp whose own generation has the mark already is still dropped', () async {
      final (:a, :b, :newer) = await secondMarkInterrupted();
      expect(await store().writeConsumedMark(b, newer), LandedMarkOutcome.published);
      final l = await store().list();
      expect({for (final e in l.entries) e.gen}, {a.gen, b.gen});
      expect(files('.entry'), hasLength(2));
      expect(files('.tmp'), isEmpty);
    });

    test('a tmp kept later than a done entry of the same text is offered, not dropped with it', () async {
      final a = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, landed: const RecoveryLanded.done());
      await expectLater(
        store(hook: _failAt('tmp-written')).write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: later, freshSlot: true),
        throwsA(isA<FileSystemException>()),
      );
      final l = await store().list();
      expect({for (final e in l.entries) e.gen: e.isDone}, hasLength(2), reason: 'the done mark says nothing of the later edit');
      expect(l.entries.where((e) => !e.isDone).single.time, later);
      expect(a.file.existsSync(), isTrue);
    });

    // A copy a mark write left beside its slot, as `replaceIfUnchanged` names it.
    File leftover(RecoveryEntry of, String hash, {Map<String, Object?> change = const {}}) {
      final j = jsonDecode(of.file.readAsStringSync()) as Map<String, dynamic>;
      return File(of.file.path.replaceFirst(RegExp(r'\.entry$'), '-conflict-$hash.entry'))..writeAsStringSync(jsonEncode({...j, ...change}));
    }

    test('a leftover copy goes only while its slot still holds the text', () async {
      final e = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final first = leftover(e, '00000001', change: {'landed': const RecoveryLanded.done().toJson()});
      final second = leftover(e, '00000002');
      var replaced = false;
      final s = store(hook: (p) async {
        if (p != 'mark-read' || replaced) return;
        replaced = true;
        // The slot is replaced while the first copy's mark is carried to it.
        final j = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>;
        e.file.writeAsStringSync(jsonEncode({...j, 'page': writePage(_page('p1', 'other'))}));
      });
      await s.list();
      expect(replaced, isTrue);
      expect([first, second].where((f) => f.existsSync()), isNotEmpty, reason: 'the copies are the only ones with the text');
      expect(second.readAsStringSync(), contains('one'));
    });

    test('a leftover copy of one binder neither marks nor goes for the same edit of another', () async {
      final e = await (store()..binderOf = (_) => 'theirs').write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final f = leftover(e, '00000001', change: {'binder': 'its', 'landed': const RecoveryLanded.done().toJson()});
      final before = e.file.readAsStringSync(), left = f.readAsStringSync();
      await store().list();
      expect(e.file.readAsStringSync(), before);
      expect(f.readAsStringSync(), left);
    });

    test('a leftover copy of one binder stays when its slot holds the same edit of another by then', () async {
      final e = await (store()..binderOf = (_) => 'its').write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final f = leftover(e, '00000001', change: {'consumed': mark.toJson()}), left = f.readAsStringSync();
      final s = store(hook: (p) async {
        if (p != 'leftover-carried') return;
        e.file.writeAsStringSync(jsonEncode({...jsonDecode(e.file.readAsStringSync()) as Map, 'binder': 'theirs'}));
      });
      await s.list();
      expect(f.existsSync(), isTrue);
      expect(f.readAsStringSync(), left);
    });

    test('a leftover copy that names no binder marks the slot it was left beside, not the same edit of another binder', () async {
      final e = await (store()..binderOf = (_) => 'theirs').write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final beside = <File>[];
      for (final k in [2, 3]) {
        beside.add(File(e.file.path.replaceFirst('.entry', '_dup$k.entry'))..writeAsStringSync(jsonEncode({...jsonDecode(e.file.readAsStringSync()) as Map, 'binder': 'its$k'})));
      }
      final all = [e.file, ...beside], before = [for (final f in all) f.readAsStringSync()];
      for (final (i, f) in all.indexed) {
        final j = jsonDecode(before[i]) as Map<String, dynamic>..remove('binder');
        final left = File(f.path.replaceFirst('.entry', '-conflict-0000000$i.entry'))..writeAsStringSync(jsonEncode({...j, 'landed': const RecoveryLanded.done().toJson()}));
        await store().list();
        expect([for (final (k, x) in all.indexed) if (x.readAsStringSync() != before[k]) k], [i]);
        expect(left.existsSync(), isFalse);
        f.writeAsStringSync(before[i]);
      }
    });

    // The slot is replaced by the same text once the copy's mark was carried to
    // it, without what the copy still has.
    for (final (name, carried, change) in [
      ('without the merged-copy mark', {'consumed': mark.toJson()}, {'consumed': null}),
      ('without the landed mark', {'landed': const RecoveryLanded.done().toJson()}, {'landed': null}),
      ('of another time', {'consumed': mark.toJson()}, {'time': later.toIso8601String()}),
    ]) {
      test('a leftover copy stays while its slot is one $name', () async {
        final e = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
        final f = leftover(e, '00000001', change: carried);
        final before = f.readAsStringSync();
        var ran = 0;
        final s = store(hook: (p) async {
          if (p != 'leftover-carried') return;
          ran++;
          final j = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>;
          expect(j[carried.keys.single], isNotNull, reason: 'the mark was carried');
          e.file.writeAsStringSync(jsonEncode({...j, ...change}));
        });
        await s.list();
        expect(ran, 1);
        expect(f.existsSync(), isTrue);
        expect(f.readAsStringSync(), before);
        await store().list();
        expect(f.existsSync(), isFalse, reason: 'the next listing carries the mark again');
        final l = await store().list();
        expect(l.entries.single.consumed?.toJson(), carried['consumed']);
        expect(l.entries.single.landed?.toJson(), carried['landed']);
      });
    }

    test('a leftover copy kept later than a done entry of the same text stays', () async {
      await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, landed: const RecoveryLanded.done());
      final slot = files('.entry').single;
      final j = jsonDecode(File(slot).readAsStringSync()) as Map<String, dynamic>;
      final f = File(slot.replaceFirst(RegExp(r'\.entry$'), '-conflict-00000001.entry'))
        ..writeAsStringSync(jsonEncode({...j..remove('landed'), 'time': later.toIso8601String()}));
      await store().list();
      expect(f.existsSync(), isTrue, reason: 'its edit is newer than what landed');
    });

    test('a leftover copy\'s mark goes to its own generation, not to another entry of the same text', () async {
      final a = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final b = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: later, freshSlot: true);
      final f = leftover(b, '00000001', change: {'consumed': mark.toJson()});
      final l = await store().list();
      expect({for (final e in l.entries) e.gen: e.consumed}, {a.gen: null, b.gen: mark});
      expect(f.existsSync(), isFalse);
    });

    // Every place a leftover `.tmp` is removed, or put over an entry, because of
    // what that entry holds: [setUp] leaves the tmp and returns the entry's file.
    final settled = <String, Future<(File, File)> Function()>{
      'a mark write put over its entry': () async {
        final e = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
        final j = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>;
        return (File('${e.file.path}.1-1.tmp')..writeAsStringSync(jsonEncode({...j, 'consumed': mark.toJson()})), e.file);
      },
      'a write without the mark its entry has': () async {
        final e = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, consumed: mark);
        final j = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>;
        return (File('${e.file.path}.1-1.tmp')..writeAsStringSync(jsonEncode(j..remove('consumed'))), e.file);
      },
      'an entry that already holds the same': () async {
        final e = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
        return (File('${e.file.path}.1-1.tmp')..writeAsStringSync(e.file.readAsStringSync()), e.file);
      },
      'an entry that is strictly later': () async {
        final e = await store().write(folder: '/n', page: _page('p1', 'two'), baseText: null, time: later);
        final j = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>;
        final old = {...j, 'page': writePage(_page('p1', 'one')), 'time': t.toIso8601String()};
        return (File('${e.file.path}.1-1.tmp')..writeAsStringSync(jsonEncode(old)), e.file);
      },
      'a later write put over its entry': () async {
        final e = await store().write(folder: '/n', page: _page('p1', 'two'), baseText: null, time: t);
        final j = jsonDecode(e.file.readAsStringSync()) as Map<String, dynamic>;
        final newer = {...j, 'page': writePage(_page('p1', 'one')), 'time': later.toIso8601String()};
        return (File('${e.file.path}.1-1.tmp')..writeAsStringSync(jsonEncode(newer)), e.file);
      },
      'an unfinished page file of the old layout': () async {
        final e = await store().write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
        return (File('${dir.path}/old.canvas.tmp')..writeAsStringSync(writePage(_page('p1', 'one'))), e.file);
      },
    };
    for (final MapEntry(key: name, value: setUp) in settled.entries) {
      test('a leftover tmp, $name: the entry is replaced at the last check, both files stay', () async {
        final (tmp, entry) = await setUp();
        final left = tmp.readAsStringSync();
        final j = jsonDecode(entry.readAsStringSync()) as Map<String, dynamic>;
        final other = jsonEncode({...j, 'page': writePage(_page('p1', 'other'))});
        var ran = false;
        await store(
          hook: (p) async {
            if (p != 'tmp-settle' || ran) return;
            ran = true;
            entry.writeAsStringSync(other);
          },
        ).list();
        expect(ran, isTrue);
        expect(entry.readAsStringSync(), other, reason: 'written meanwhile, never replaced');
        expect(tmp.existsSync() ? tmp.readAsStringSync() : null, left, reason: 'nothing else holds it');
      });

      test('a leftover tmp, $name: the tmp is replaced at the last check, both files stay', () async {
        final (tmp, entry) = await setUp();
        final before = entry.readAsStringSync();
        final page = writePage(_page('p1', 'other'));
        final left = tmp.readAsStringSync();
        final other = left.startsWith('{"format"') ? jsonEncode({...jsonDecode(left) as Map<String, dynamic>, 'page': page}) : page;
        var ran = false;
        await store(
          hook: (p) async {
            if (p != 'tmp-settle' || ran) return;
            ran = true;
            tmp.writeAsStringSync(other);
          },
        ).list();
        expect(ran, isTrue);
        expect(entry.readAsStringSync(), before);
        expect(tmp.existsSync() ? tmp.readAsStringSync() : null, other, reason: 'nothing else holds it');
      });
    }

    for (final name in ['an entry that is strictly later', 'a later write put over its entry']) {
      test('a leftover tmp, $name: what goes holds a file the page lost at the last check, both stay', () async {
        final (tmp, entry) = await settled[name]!();
        final left = tmp.readAsStringSync(), before = entry.readAsStringSync();
        var held = true, ran = false;
        final s = store(
          hook: (p) async {
            if (p != 'tmp-settle') return;
            ran = true;
            held = false;
          },
        );
        s.mayGo = (going, by, others, looks) async => () => held;
        await s.list();
        expect(ran, isTrue);
        expect(entry.readAsStringSync(), before);
        expect(tmp.existsSync() ? tmp.readAsStringSync() : null, left);
      });
    }

    test('a tmp without the mark the slot has is dropped', () async {
      final s = store();
      await s.write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t, consumed: mark);
      final slot = files('.entry').single;
      final bytes = File(slot).readAsBytesSync();
      final j = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>..remove('consumed');
      File('$slot.1-1.tmp').writeAsStringSync(jsonEncode(j));
      final l = await store().list();
      expect(l.entries.single.consumed, mark);
      expect(files('.tmp'), isEmpty);
      expect(File(slot).readAsBytesSync(), bytes);
    });

    test('a leftover copy of the slot that differs only in the key is removed, the mark carried first', () async {
      final s = store();
      await s.write(folder: '/n', page: _page('p1', 'one'), baseText: null, time: t);
      final slot = files('.entry').single;
      final j = jsonDecode(File(slot).readAsStringSync()) as Map<String, dynamic>;
      final left = File(slot.replaceFirst('.entry', '-recovered-0a1b2c3d.entry'));
      left.writeAsStringSync(jsonEncode({...j, 'consumed': mark.toJson()}));
      final l = await store().list();
      expect(left.existsSync(), isFalse, reason: 'the leftover is removed');
      expect(l.entries.single.consumed, mark, reason: 'its mark went to the slot');
      expect(files('.entry'), hasLength(1));
    });

    test('verify with a mark requires the key in the file', () async {
      final s = store();
      final w = await s.write(folder: '/Notes', page: _page('p1', 'a'), baseText: null, time: t, freshSlot: true, consumed: mark);
      expect(await s.verify(w, consumed: mark), isTrue);
      expect(await s.verify(w, consumed: RecoveryConsumed(copyTime: 9)), isFalse);
      final f = files('.entry').single;
      final j = jsonDecode(File(f).readAsStringSync()) as Map<String, dynamic>..remove('consumed');
      File(f).writeAsStringSync(jsonEncode(j));
      expect(await s.verify(w, consumed: mark), isFalse, reason: 'the key is gone');
      expect(await s.verify(w), isTrue, reason: 'the generation is the same');
    });

    test('mobile: the re-key keeps the key', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        resetDeviceStorage();
      });
      resetDeviceStorage();
      final docs = Directory('${root.path}/Documents')..createSync(recursive: true);
      await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
      final folder = '${docs.path}/Noted/pages';
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await store().write(folder: folder, page: _page('p1', 'same'), baseText: null, time: t, freshSlot: true, consumed: mark);
      expect(files('.entry'), hasLength(1));
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      final s = store();
      final l = await s.list();

      expect(l.problems, isEmpty);
      expect(l.entries.single.consumed, mark, reason: 'the re-keyed entry');
      expect(s.indexEntries.single.consumed, mark, reason: 'the index entry');
      expect(File(files('.entry').single).readAsStringSync(), allOf(contains('@documents/'), contains('"consumed"')), reason: 're-keyed, key kept in the bytes');
    });
  });

  // Folder-claim split (i), verification-3 R-1 and R-6 (D-8): what the
  // recovery files reserve for New binder on mobile, read without changing
  // anything. A read failure makes it unknown (refuse, retry); malformed bytes,
  // invalid UTF-8 included, reserve nothing and are left as they are.
  group('folderReservations (mobile)', () {
    late Directory docs;
    late String oldWork; // the folder under an old app container, as stored
    late String newWork; // the same folder in the current container
    final sep = Platform.pathSeparator;

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      resetDeviceStorage();
      docs = Directory('${root.path}${sep}Containers${sep}NEW${sep}Documents')..createSync(recursive: true);
      await initDeviceStorage(documents: () async => docs, cache: () async => docs, support: () async => docs);
      oldWork = '${root.path}${sep}Containers${sep}OLD${sep}Documents${sep}Noted${sep}binders${sep}Work';
      newWork = '${docs.path}${sep}Noted${sep}binders${sep}Work';
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      resetDeviceStorage();
      storedReadObserver = null;
    });

    String other() => '${docs.path}${sep}Noted${sep}binders${sep}Other';

    Future<FolderReservations> scan([RecoveryStore? s]) => (s ?? store()).transaction((tx) => tx.folderReservations());

    // An entry for [folder] as the old app wrote it (an absolute path).
    Future<File> kept({String? folder, String id = 'p1'}) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final e = await store().write(folder: folder ?? oldWork, page: _page(id, 'kept'), baseText: null, time: t, freshSlot: true);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      return e.file;
    }

    String stemOf(File f) => f.path.split(RegExp(r'[\\/]')).last.split('.').first;

    // Every name and the bytes of every file under the recovery folder.
    Map<String, String> snapshot() => {
      for (final e in dir.listSync(recursive: true, followLinks: false))
        e.path: e is File ? contentHash(e.readAsBytesSync()) : '${e.runtimeType}',
    };

    // The same JSON with a byte that is not UTF-8 inside a string.
    List<int> invalidUtf8(List<int> bytes) {
      final text = utf8.decode(bytes);
      final at = text.indexOf('kept');
      return [...utf8.encode(text.substring(0, at)), 0xff, ...utf8.encode(text.substring(at))];
    }

    // The file kinds that hold a whole entry, named from the entry's stem.
    final kinds = <String, String Function(String stem)>{
      'entry': (s) => '$s.entry',
      '_dupN entry': (s) => '${s}_dup2.entry',
      'unfinished write (.entry.<micros>-<n>.tmp)': (s) => '$s.entry.123-1.tmp',
      're-key temp (.rekey.<micros>-<n>.tmp)': (s) => '$s.rekey.123-1.tmp',
      'kept conflict copy': (s) => '$s-conflict-abcdef12.entry',
      'kept recovered copy': (s) => '$s-recovered-0badf00d.entry',
      'aside (.cas-old)': (s) => '$s.entry.12-ab-cd.cas-old',
      'aside (.cas-verified)': (s) => '$s.entry.12-ab-cd.cas-verified',
      'aside of a kept copy': (s) => '$s-conflict-abcdef12.entry.12-ab-cd.cas-old',
    };

    for (final k in kinds.entries) {
      group(k.key, () {
        Future<File> make() async {
          final e = await kept();
          return e.renameSync('${dir.path}$sep${k.value(stemOf(e))}');
        }

        test('valid: reserves its folder as a replay resolves it, and the folders above it', () async {
          final f = await make();
          final before = snapshot();
          final r = await scan();
          expect(r.unknown, isFalse);
          expect(r.reserves(newWork), isTrue);
          expect(r.reserves(newWork.toUpperCase()), isTrue, reason: 'a name that differs only in case');
          expect(r.reserves('${docs.path}${sep}Noted${sep}binders'), isTrue);
          expect(r.reserves(other()), isFalse);
          expect(r.reserves('${newWork}2'), isFalse, reason: 'separator-bounded');
          expect(r.hashes.keys, [f.path]);
          expect(snapshot(), before, reason: 'nothing is moved, swept or settled');
        });

        test('malformed JSON: reserves nothing and is left as it is', () async {
          (await make()).writeAsStringSync('{ not an entry');
          final before = snapshot();
          final r = await scan();
          expect(r.unknown, isFalse);
          expect(r.folders, isEmpty);
          expect(snapshot(), before);
        });

        test('invalid UTF-8 (R-6): malformed, not unavailable; reserves nothing and is left as it is', () async {
          final f = await make();
          f.writeAsBytesSync(invalidUtf8(f.readAsBytesSync()));
          final before = snapshot();
          final r = await scan();
          expect(r.unavailable, isEmpty);
          expect(r.unknown, isFalse);
          expect(r.folders, isEmpty);
          expect(snapshot(), before);
        });

        test('not downloaded: unknown; once it reads, it reserves its folder', () async {
          final f = await make();
          debugMarkDataless(f.path);
          try {
            final r = await scan();
            expect(r.unknown, isTrue);
            expect(r.unavailable, {f.path});
          } finally {
            debugUnmarkDataless(f.path);
          }
          final again = await scan();
          expect((again.unknown, again.reserves(newWork)), (false, true));
        });

        test('a read error (held): unknown; once it reads, it reserves its folder', () async {
          final f = await make();
          final raf = f.openSync(mode: FileMode.append)..lockSync(FileLock.exclusive);
          try {
            final r = await scan();
            expect(r.unavailable, {f.path});
          } finally {
            raf.unlockSync();
            raf.closeSync();
          }
          expect((await scan()).reserves(newWork), isTrue);
        }, skip: Platform.isWindows ? null : 'needs a mandatory file lock (Windows)');

        test('it vanishes while the folder is read: unknown', () async {
          final f = await make();
          storedReadObserver = (p) {
            if (samePath(p, f.path) && f.existsSync()) f.deleteSync();
          };
          final r = await scan();
          expect(r.unknown, isTrue);
        });

        test('another file appears while it is read: unknown', () async {
          final f = await make();
          storedReadObserver = (p) {
            if (samePath(p, f.path)) File('${dir.path}${sep}late.entry').writeAsStringSync('{}');
          };
          final r = await scan();
          expect(r.unavailable, contains(dir.path));
        });
      });
    }

    group('old two-file entries (format 1)', () {
      String folder() => newWork;
      String stem() => _legacyName(folder(), 'p1');
      File json() => File('${dir.path}$sep${stem()}.json');
      File canvas() => File('${dir.path}$sep${stem()}.canvas');

      test('a pair reserves its folder; with a malformed or non-UTF-8 half it reserves nothing and is left', () async {
        legacy(folder(), _page('p1', 'kept'));
        expect((await scan()).reserves(newWork), isTrue);
        canvas().writeAsBytesSync([0x7b, 0xff]);
        final before = snapshot();
        final r = await scan();
        expect(r.unknown, isFalse);
        expect(r.folders, isEmpty);
        expect(snapshot(), before);
      });

      test('a lone metadata file and an unfinished one (.json.tmp) reserve the metadata\'s folder', () async {
        legacy(folder(), _page('p1', 'kept'));
        canvas().deleteSync();
        expect((await scan()).reserves(newWork), isTrue, reason: 'lone .json');
        json().renameSync('${json().path}.tmp');
        expect((await scan()).reserves(newWork), isTrue, reason: '.json.tmp');
        File('${dir.path}$sep${stem()}.json.tmp').writeAsStringSync('{ torn');
        expect((await scan()).folders, isEmpty, reason: 'malformed');
      });

      test('a page alone (.canvas, .canvas.tmp or its aside) reserves nothing', () async {
        legacy(folder(), _page('p1', 'kept'));
        json().deleteSync();
        var r = await scan();
        expect(r.unknown, isFalse);
        expect(r.folders, isEmpty);
        canvas().renameSync('${canvas().path}.tmp');
        r = await scan();
        expect(r.unknown, isFalse);
        expect(r.folders, isEmpty);
        File('${canvas().path}.tmp').renameSync('${canvas().path}.12-ab-cd.cas-old');
        r = await scan();
        expect(r.unknown, isFalse);
        expect(r.folders, isEmpty);
      });

      test('either half not downloaded, or held: unknown', () async {
        legacy(folder(), _page('p1', 'kept'));
        for (final f in [json(), canvas()]) {
          debugMarkDataless(f.path);
          try {
            expect((await scan()).unavailable, {f.path});
          } finally {
            debugUnmarkDataless(f.path);
          }
        }
        expect((await scan()).reserves(newWork), isTrue);
      });
    });

    test('an entry of a newer format, or one whose folder can\'t be resolved, makes it unknown', () async {
      final f = await kept();
      final good = f.readAsStringSync();
      f.writeAsStringSync(good.replaceFirst('"format":2', '"format":3'));
      expect((await scan()).unknown, isTrue, reason: 'a newer format');
      f.deleteSync();
      // An `@documents/` folder with `..` resolves to nothing.
      const bad = '@documents/../Work';
      var h = 0xcbf29ce484222325;
      for (final u in utf8.encode('$bad|p1')) { // the store under test folds no case
        h = ((h ^ u) * 0x100000001b3) & 0x7fffffffffffffff;
      }
      final j = jsonDecode(good) as Map<String, dynamic>..['folder'] = bad;
      File('${dir.path}${sep}p1-${h.toRadixString(16)}.entry').writeAsStringSync(jsonEncode(j));
      final r = await scan();
      expect(r.unavailable, isEmpty);
      expect(r.unknown, isTrue);
    });

    test('a stub, a folder or a link under a recovery file\'s name makes it unknown; unrelated ones are ignored', () async {
      dir.createSync(recursive: true);
      File('${dir.path}$sep.notes.txt.icloud').writeAsStringSync('');
      Directory('${dir.path}${sep}p1.assets').createSync();
      File('${dir.path}${sep}readme.txt').writeAsStringSync('x');
      expect((await scan()).unknown, isFalse);
      final stub = File('${dir.path}$sep.p1-1.entry.icloud')..writeAsStringSync('');
      expect((await scan()).unavailable, {stub.path});
      stub.deleteSync();
      final folder = Directory('${dir.path}${sep}p1-1.entry')..createSync();
      expect((await scan()).unavailable, {folder.path});
      folder.deleteSync();
      final link = Link('${dir.path}${sep}p1-2.entry');
      try {
        link.createSync(root.path);
      } on FileSystemException {
        markTestSkipped('this system makes no links');
        return;
      }
      expect((await scan()).unavailable, {link.path});
    });

    test('a recovery folder that is not there reserves nothing; one that can\'t be listed is unknown', () async {
      final r = await scan();
      expect(r.unknown, isFalse);
      expect(r.folders, isEmpty);
      expect(r.stillHolds(), isTrue);
      dir.createSync(recursive: true);
      expect(r.stillHolds(), isFalse, reason: 'it appeared');
      dir.deleteSync();
      File(dir.path).writeAsStringSync('not a folder');
      expect((await scan()).unavailable, {dir.path});
    });

    test('stillHolds: false after any transaction (one that fails too), a changed or new file, or a lost one', () async {
      final f = await kept();
      final s = store();
      var r = await scan(s);
      expect(r.stillHolds(), isTrue);
      final rev = s.revision;
      await expectLater(s.transaction<void>((tx) async => throw const FileSystemException('x')), throwsA(isA<FileSystemException>()));
      expect(s.revision, rev + 1);
      expect(r.stillHolds(), isFalse, reason: 'a transaction started');
      r = await scan(s);
      final bytes = f.readAsBytesSync();
      f.writeAsBytesSync([...bytes, 0x20]);
      expect(r.stillHolds(), isFalse, reason: 'same name, other bytes');
      f.writeAsBytesSync(bytes);
      expect(r.stillHolds(), isTrue);
      final extra = File('${dir.path}${sep}x.txt')..writeAsStringSync('');
      expect(r.stillHolds(), isFalse, reason: 'a new name');
      extra.deleteSync();
      debugMarkDataless(f.path);
      try {
        expect(r.stillHolds(), isFalse, reason: 'not downloaded any more');
      } finally {
        debugUnmarkDataless(f.path);
      }
      expect(r.stillHolds(), isTrue);
    });

    test('D-6. the result can\'t be changed: a change throws, and what it reserves and checks stays', () async {
      final f = await kept();
      Directory('${dir.path}${sep}odd.entry').createSync();
      final r = await scan();
      expect(r.reserves(newWork), isTrue);
      expect(r.unavailable, isNotEmpty);
      expect(r.hashes, isNotEmpty);
      expect(() => r.folders.clear(), throwsUnsupportedError);
      expect(() => r.unavailable.clear(), throwsUnsupportedError);
      expect(() => r.hashes.clear(), throwsUnsupportedError);
      expect(r.reserves(newWork), isTrue);
      expect(r.unknown, isTrue);
      expect(r.stillHolds(), isTrue);
      f.writeAsBytesSync([...f.readAsBytesSync(), 0x20]);
      expect(r.stillHolds(), isFalse, reason: 'the hash it checks is still there');
    });

    test('a transaction that timed out and still runs: no reservations, and none taken before holds', () async {
      final s = store();
      final r = await scan(s);
      final release = Completer<void>();
      await expectLater(s.transaction((tx) => release.future, limit: const Duration(milliseconds: 1)), throwsA(isA<RecoveryTimeout>()));
      expect(r.stillHolds(), isFalse);
      await expectLater(scan(s), throwsA(isA<RecoveryTimeout>()));
      release.complete();
      await Future<void>.delayed(Duration.zero);
      expect((await scan(s)).unknown, isFalse);
    });
  });
}

class _Busy implements StorageCoordinator {
  final List<CoordinatedWrite> calls = [];

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) {
    calls.add(write);
    throw StorageBusy(StorageBusyReason.coordination, const []);
  }
}
