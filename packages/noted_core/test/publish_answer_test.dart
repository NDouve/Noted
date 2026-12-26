// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A publish or a move whose answer was lost, at every core site that publishes:
// (a) the file landed; (b) it landed and a newer version replaced it before
// anything looked; (c) it did not land. Each ends applied once, or told as
// unknown and not written again; only (c) is a plain "no".

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/exclusive_move.dart' show debugMoveAnswer;
import 'package:noted_core/src/storage/exclusive_publish.dart'
    show debugFileIdError, debugPublishAsAndroid, nonLinkPublisher, publishExclusiveIf;

enum Lost { landed, replaced, notLanded }

/// Puts [text] at [path] as a sync client does: another file, moved over it.
void theirs(String path, String text) {
  final f = File('$path.theirs')..writeAsStringSync(text);
  f.renameSync(path);
}

/// The first publish onto a path that ends in [name] ends as [how]; then it
/// throws a lost network answer, or says that the name is taken. Every publish
/// is counted in the returned list.
List<String> lose(String name, Lost how, {required bool throws, String Function(String mine)? newer}) {
  final sent = <String>[];
  var done = false;
  debugPublishAsAndroid = true;
  nonLinkPublisher = (from, to, hook, {bool retainLink = false}) {
    hook?.call();
    if (FileSystemEntity.typeSync(to) != FileSystemEntityType.notFound) return false;
    if (to.endsWith(name)) sent.add(to);
    if (!done && to.endsWith(name)) {
      done = true;
      if (how != Lost.notLanded) {
        final mine = File(from).readAsStringSync();
        File(from).renameSync(to);
        if (how == Lost.replaced) theirs(to, newer?.call(mine) ?? 'theirs');
      }
      if (throws || how == Lost.notLanded) throw FileSystemException('lost', to, const OSError('lost', 64));
      return false;
    }
    File(from).renameSync(to);
    return true;
  };
  return sent;
}

/// What a call came to, by name: its result, or the type it threw.
Future<String> end(Future<Object?> Function() call) async {
  try {
    final r = await call();
    return switch (r) {
      ReplaceResult() => '${r.outcome.name}${r.mayBeInstalled ? ', may be installed' : ''}',
      BinderRefused() => r.kind.name,
      BinderUpdated() => 'updated',
      File() => 'saved',
      Enum() => r.name,
      _ => '$r',
    };
  } on Object catch (e) {
    return '${e.runtimeType}';
  }
}

void main() {
  late Directory dir;
  String at(String name) => '${dir.path}${Platform.pathSeparator}$name';
  setUp(() => dir = Directory.systemTemp.createTempSync('noted_answer'));
  tearDown(() {
    debugPublishAsAndroid = null;
    nonLinkPublisher = null;
    debugFileIdError = null;
    dir.deleteSync(recursive: true);
  });

  NotedPage page(String title) => NotedPage.create(PageMeta.create(id: 'aaaa1111bbbb2222', title: title, order: 0));

  final template = NotedTemplate.forPage(name: 'n', page: page('Mine'));

  // Each site, with what (a), (b) and (c) give, and what the name holds then.
  final sites = <String, ({String name, Future<Object?> Function() call, String a, String b, String c})>{
    'PageStore.saveNew': (
      name: '.canvas',
      call: () => PageStore(dir).saveNew(page('Mine')),
      a: 'true',
      b: 'PublicationUnconfirmed',
      c: 'FileSystemException',
    ),
    'PageStore.saveNew with a guard': (
      name: '.canvas',
      call: () => PageStore(dir).saveNew(page('Mine'), stillAllowed: () => true),
      a: 'true',
      b: 'PublicationUnconfirmed',
      c: 'FileSystemException',
    ),
    'publishExclusiveIf': (
      name: 'x.txt',
      call: () =>
          publishExclusiveIf(File(at('x.tmp'))..writeAsStringSync('mine'), at('x.txt'), stillAllowed: () => true),
      a: 'published',
      b: 'unknown',
      c: 'FileSystemException',
    ),
    'BinderStore.create': (
      name: binderFileName,
      call: () => BinderStore(dir).create(Binder.create(id: 'aa11', title: 'Mine', color: binderPalette.first)),
      a: 'created',
      b: 'PublicationUnconfirmed',
      c: 'FileSystemException',
    ),
    'TemplateStore.save': (
      name: templateExtension,
      call: () => TemplateStore(dir).save(template),
      a: 'saved',
      b: 'PublicationUnconfirmed',
      c: 'FileSystemException',
    ),
    'replaceIfUnchanged where no file is expected': (
      name: 'x.txt',
      call: () => replaceIfUnchanged(File(at('x.tmp'))..writeAsStringSync('mine'), at('x.txt'), null),
      a: 'replaced',
      b: 'publishedUnconfirmed',
      c: 'FileSystemException',
    ),
  };

  for (final MapEntry(key: site, value: s) in sites.entries) {
    for (final throws in [true, false]) {
      final how = throws ? 'throws' : 'says taken';
      test('$site: lands and then $how: done, once', () async {
        final sent = lose(s.name, Lost.landed, throws: throws);
        expect(await end(s.call), s.a);
        expect(sent, hasLength(1));
        expect(dir.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
      });

      test('$site: lands, is replaced and then $how: unknown, and theirs stays', () async {
        final sent = lose(s.name, Lost.replaced, throws: throws);
        expect(await end(s.call), s.b);
        expect(sent, hasLength(1));
        expect(File(sent.single).readAsStringSync(), 'theirs');
        expect(dir.listSync(), hasLength(1));
      });
    }

    test('$site: did not land: a failure, and nothing is there', () async {
      final sent = lose(s.name, Lost.notLanded, throws: true);
      expect(await end(s.call), s.c);
      expect(File(sent.single).existsSync(), isFalse);
      // It can be made again.
      expect(await end(s.call), s.a);
    });

    test('$site: a file that was there first is still a plain "taken"', () async {
      final sent = lose(s.name, Lost.landed, throws: false);
      await end(s.call);
      theirs(sent.single, 'theirs');
      expect(await end(s.call), isNot(s.b));
      expect(File(sent.single).readAsStringSync(), 'theirs');
    });
  }

  test('a drive without file ids: what landed without an answer is unknown, never "taken"', () async {
    debugFileIdError = 1;
    lose('.canvas', Lost.landed, throws: false);
    expect(await end(() => PageStore(dir).saveNew(page('Mine'))), 'PublicationUnconfirmed');
  });

  group('over a file', () {
    for (final throws in [true, false]) {
      final how = throws ? 'throws' : 'says taken';
      test('replaceIfUnchanged: lands, is replaced and then $how: not a plain "superseded"', () async {
        File(at('x.txt')).writeAsStringSync('old');
        lose('x.txt', Lost.replaced, throws: throws);
        final r = await end(
          () => replaceIfUnchanged(File(at('x.tmp'))..writeAsStringSync('mine'), at('x.txt'), utf8.encode('old')),
        );
        expect(r, 'supersededKept, may be installed');
        expect(File(at('x.txt')).readAsStringSync(), 'theirs');
      });

      test('replaceIfUnchanged: lands and then $how: replaced', () async {
        File(at('x.txt')).writeAsStringSync('old');
        lose('x.txt', Lost.landed, throws: throws);
        final r = await end(
          () => replaceIfUnchanged(File(at('x.tmp'))..writeAsStringSync('mine'), at('x.txt'), utf8.encode('old')),
        );
        expect(r, 'replaced');
        expect([for (final e in dir.listSync()) File(e.path).readAsStringSync()], ['mine']);
      });

      for (final lost in Lost.values) {
        test('BinderStore.update: ${lost.name} and then $how: applied at most once over theirs', () async {
          final store = BinderStore(dir, retryDelay: Duration.zero);
          await store.create(Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first));
          lose(
            binderFileName,
            lost,
            throws: throws,
            newer: (mine) => Binder.parse(mine).withTitle('${Binder.parse(mine).title} theirs').write(),
          );
          final r = await end(
            () => store.update(
              BinderDelta(binderId: 'aa11', kind: BinderDeltaKind.cover, apply: (b) => b.withTitle('${b.title}+')),
            ),
          );
          expect(Binder.parse(store.file.readAsStringSync()).title, switch (lost) {
            Lost.landed || Lost.notLanded => 'Work+',
            Lost.replaced => 'Work+ theirs',
          });
          expect(r, lost == Lost.replaced ? 'unconfirmed' : 'updated');
        });
      }
    }

    test('BinderStore.update: no answer, then refused with another file there: unconfirmed, not "no longer allowed"', () async {
      final store = BinderStore(dir, retryDelay: Duration.zero);
      await store.create(Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first));
      final other = Binder.create(id: 'aa11', title: 'Theirs', color: binderPalette.first).write();
      lose(binderFileName, Lost.notLanded, throws: true);
      var asked = 0;
      final r = await end(
        () => store.update(
          BinderDelta(binderId: 'aa11', kind: BinderDeltaKind.cover, apply: (b) => b.withTitle('Mine')),
          stillAllowed: () {
            if (++asked == 1) return true;
            theirs(store.file.path, other);
            return false;
          },
        ),
      );
      expect(asked, 2);
      expect(r, 'unconfirmed');
      expect(store.file.readAsStringSync(), other);
    });

    test('the original that went back without an answer and was replaced is not named as kept', () async {
      final target = at('x.txt');
      File(target).writeAsStringSync('old');
      lose('x.txt', Lost.replaced, throws: false);
      final r = await replaceIfUnchanged(
        File(at('x.tmp'))..writeAsStringSync('mine'),
        target,
        utf8.encode('old'),
        stillAllowed: () => false,
      );
      // The refused publish asked nothing of the OS: the put-back is the lost one.
      expect(r.refused, isTrue);
      expect(r.keptPath, isNull);
      expect(File(target).readAsStringSync(), 'theirs');
    });
  });

  group('a move', () {
    // The hook makes the move itself, so the OS call right after it fails: the
    // answer of a move that landed and was sent again.
    void Function() moveAndLose(String from, String to, {required bool replaced}) => () {
      if (FileSystemEntity.isDirectorySync(from)) {
        Directory(from).renameSync(to);
        if (replaced) {
          Directory(to).deleteSync(recursive: true);
          Directory(to).createSync();
        }
      } else {
        File(from).renameSync(to);
        if (replaced) theirs(to, 'theirs');
      }
    };

    test('that landed is moved, and replaced since is unknown', () async {
      for (final replaced in [false, true]) {
        final from = at('a$replaced'), to = at('b$replaced');
        File(from).writeAsStringSync('mine');
        final r = await end(() => moveExclusive(from, to, beforeOsCall: moveAndLose(from, to, replaced: replaced)));
        expect(r, replaced ? 'unknown' : 'moved');
        expect(File(to).readAsStringSync(), replaced ? 'theirs' : 'mine');
      }
    });

    test('of a folder that landed is moved', () async {
      Directory(at('a')).createSync();
      final r = await end(
        () => moveExclusive(at('a'), at('b'), beforeOsCall: moveAndLose(at('a'), at('b'), replaced: false)),
      );
      expect(r, 'moved');
    });

    test('of a page: the store goes on with the file at the new place, landed or replaced', () async {
      for (final replaced in [false, true]) {
        final a = PageStore(Directory(at('a$replaced'))..createSync()),
            b = PageStore(Directory(at('b$replaced'))..createSync());
        final p = page('Mine');
        await a.saveNew(p);
        final from = a.pathFor(p.id), to = '${b.directory.path}${Platform.pathSeparator}${p.id}.canvas';
        final r = await end(() => a.moveTo(p.id, b, beforeOsCall: moveAndLose(from, to, replaced: replaced)));
        expect(r, replaced ? 'unknown' : 'moved');
        expect(b.pathFor(p.id), to);
      }
    });

    test('that says "exists" with the source gone is unknown, not taken', () async {
      File(at('a')).writeAsStringSync('mine');
      debugMoveAnswer = (code, from, to) {
        theirs(to, 'theirs');
        return Platform.isWindows ? 183 : 17;
      };
      addTearDown(() => debugMoveAnswer = null);
      expect(await end(() => moveExclusive(at('a'), at('b'))), 'unknown');
    });

    test('onto a file that is there stays "target exists"', () async {
      File(at('a')).writeAsStringSync('mine');
      final r = await end(
        () => moveExclusive(at('a'), at('b'), beforeOsCall: () => File(at('b')).writeAsStringSync('theirs')),
      );
      expect(r, 'targetExists');
      expect(File(at('a')).readAsStringSync(), 'mine');
    });
  });

  test('the POSIX link: a file that was sent and is there is landed, whatever the call said', () async {
    final tmp = File(at('x.tmp'))..writeAsStringSync('mine');
    final r = await end(
      () => publishExclusiveIf(
        tmp,
        at('x.txt'),
        stillAllowed: () {
          tmp.renameSync(at('x.txt'));
          return true;
        },
      ),
    );
    expect(r, 'published');
  }, skip: Platform.isWindows ? 'the platform moves here' : false);
}
