// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The narrow writer when the folder it works in is replaced under it, when what
// it moved aside can't be read, and when it keeps a file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError, publishExclusive;
import 'package:noted_mcp/noted_mcp.dart';

import 'running_lock.dart';

final String _sep = Platform.pathSeparator;

void main() {
  late Directory root, data, folder;
  late ClosedWriter w;
  final old = utf8.encode('old'), fresh = utf8.encode('new');

  setUp(() {
    root = Directory(Directory.systemTemp.createTempSync('noted_mcp_writer').resolveSymbolicLinksSync());
    data = Directory('${root.path}${_sep}data')..createSync();
    folder = Directory('${root.path}${_sep}Trips')..createSync();
    w = ClosedWriter(dataDir: data, folders: [folder.path]);
    addTearDown(() => root.deleteSync(recursive: true));
  });

  Map<String, String> holds(String path) => {
    for (final f in Directory(path).listSync().whereType<File>()) f.uri.pathSegments.last: f.readAsStringSync(),
  };

  // The folder replaced by a copy of all it holds now, as a sync does, and what
  // both held at that moment.
  Map<String, String>? atSwap;
  setUp(() => atSwap = null);
  void swap() {
    if (atSwap != null) return;
    final aside = folder.renameSync('${folder.path} old');
    folder.createSync();
    for (final f in aside.listSync().whereType<File>()) {
      f.copySync('${folder.path}$_sep${f.uri.pathSegments.last}');
    }
    atSwap = holds(folder.path);
    expect(atSwap, isNotEmpty);
  }

  void nothingTouched() {
    expect(atSwap, isNotNull, reason: 'the folder was replaced');
    expect(holds(folder.path), atSwap, reason: 'the folder that is there now');
    expect(holds('${folder.path} old'), atSwap, reason: 'the folder that was there');
  }

  Future<bool> Function(File, String) publishing(FutureOr<bool> Function(File tmp, String target) fake) =>
      (tmp, target) async => target.endsWith('.tmp') ? publishExclusive(tmp, target) : fake(tmp, target);

  // The caller's last look takes time: another program may replace the
  // writer's temporary file meanwhile (R-4).
  group('its temporary file replaced while the caller is asked:', () {
    var swaps = 0;
    setUp(() => swaps = 0);
    bool swapStaged() {
      for (final f in folder.listSync().whereType<File>()) {
        if (!f.path.endsWith('.tmp')) continue;
        f.deleteSync();
        File(f.path).writeAsStringSync('theirs');
        swaps++;
      }
      return true;
    }

    for (final at in [1, 2]) {
      test('Inbox.md replaced, asked the ${at == 1 ? 'first' : 'second'} time: the old one is there, and nothing beside it', () async {
        final file = File('${folder.path}$_sep$inboxFileName')..writeAsStringSync('old');
        var asked = 0;
        expect(await w.replaceInbox(folder.path, expected: old, text: fresh, mayCommit: () => ++asked != at || swapStaged()), PageReplace.busy);
        expect(asked, at);
        expect(swaps, isPositive);
        expect(file.readAsStringSync(), 'old');
        expect(holds(folder.path).keys.where((n) => n.endsWith('.md')), [inboxFileName]);
      });
    }

    test('Inbox.md created: it isn\'t', () async {
      expect(await w.createInbox(folder.path, fresh, mayCommit: swapStaged), PageCreate.busy);
      expect(swaps, 1);
      expect(holds(folder.path).keys.where((n) => n.endsWith('.md')), isEmpty);
    });
  });

  for (final kind in ['page', 'inbox']) {
    group('a $kind:', () {
      late File file;
      setUp(() => file = File('${folder.path}$_sep${kind == 'page' ? 'p.canvas' : inboxFileName}')..writeAsStringSync('old'));

      Future<PageReplace> replace({bool Function()? mayCommit}) => kind == 'page'
          ? w.replacePage(file.path, expected: old, text: fresh, mayCommit: mayCommit)
          : w.replaceInbox(folder.path, expected: old, text: fresh, mayCommit: mayCommit ?? () => true);

      // Nothing is at its path then. An inbox entry would count an unsure answer as written.
      final notPutBack = kind == 'page' ? PageReplace.unconfirmed : PageReplace.busy;

      group('its folder replaced', () {
        test('before the $kind is moved aside', () async {
          w.beforeAside = () async => swap();
          expect(await replace(), PageReplace.busy);
          nothingTouched();
          expect(file.readAsStringSync(), 'old');
        });

        test('while another program holds the $kind', () async {
          w
            ..sharingAsWindows = true
            ..sharingRetryDelays = const [Duration.zero];
          var asked = 0;
          final r = await replace(
            mayCommit: () {
              if (++asked > 1) return true;
              swap();
              throw FileSystemException('busy', file.path, const OSError('', 32));
            },
          );
          expect(r, PageReplace.busy);
          nothingTouched();
        });

        test('once the $kind is moved aside and turns out changed', () async {
          w
            ..beforeAside = (() async => file.writeAsStringSync('edited'))
            ..afterAside = (_) async => swap();
          expect(await replace(), notPutBack);
          nothingTouched();
        });

        test('once it is moved aside and can\'t be read', () async {
          w.afterAside = (_) async {
            swap();
            throw const FileSystemException('a lock');
          };
          expect(await replace(), notPutBack);
          nothingTouched();
        });

        test('before publishing', () async {
          w.beforePublish = () async => swap();
          expect(await replace(), notPutBack);
          nothingTouched();
        });

        test('before publishing, and the change is refused', () async {
          w.beforePublish = () async => swap();
          expect(await replace(mayCommit: () => atSwap == null), notPutBack);
          nothingTouched();
        });

        test('while publishing fails', () async {
          w = ClosedWriter(
            dataDir: data,
            folders: [folder.path],
            publish: publishing((tmp, target) {
              if (atSwap != null) return publishExclusive(tmp, target);
              swap();
              throw const FileSystemException('a lock');
            }),
          );
          expect(await replace(), PageReplace.unconfirmed);
          nothingTouched();
        });

        for (final (at, set) in <(String, void Function())>[
          ('before the old text is dropped', () => w.beforeAsideDelete = (_) async => swap()),
          ('before its last check', () => w.beforeFinalCheck = (_) async => swap()),
          ('after its last read', () => w.afterFinalRead = (_) async => swap()),
        ]) {
          test(at, () async {
            set();
            expect(await replace(), PageReplace.unconfirmed);
            nothingTouched();
          });
        }

        test('while a file someone wrote is found there', () async {
          w = ClosedWriter(
            dataDir: data,
            folders: [folder.path],
            publish: publishing((tmp, target) {
              File(target).writeAsStringSync('theirs');
              swap();
              return false;
            }),
          );
          expect(await replace(), PageReplace.busy);
          nothingTouched();
        });

        test('while a new one is made', () async {
          file.deleteSync();
          w.beforeCreate = () async => swap();
          final r = kind == 'page'
              ? await w.createPage(folder.path, '0123456789abcdef', fresh)
              : await w.createInbox(folder.path, fresh, mayCommit: () => true);
          expect(r, PageCreate.busy);
          nothingTouched();
        });

        test('while making a new one fails', () async {
          file.deleteSync();
          w = ClosedWriter(
            dataDir: data,
            folders: [folder.path],
            publish: (_, _) async {
              swap();
              throw const FileSystemException('a lock');
            },
          );
          final r = kind == 'page'
              ? await w.createPage(folder.path, '0123456789abcdef', fresh)
              : await w.createInbox(folder.path, fresh, mayCommit: () => true);
          expect(r, PageCreate.refused);
          nothingTouched();
        });
      });

      Future<PageCreate> create({bool Function()? mayCommit}) => kind == 'page'
          ? w.createPage(folder.path, '0123456789abcdef', fresh, mayCommit: mayCommit)
          : w.createInbox(folder.path, fresh, mayCommit: mayCommit ?? () => true);

      group('its temporary file:', () {
        File staged() => folder.listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.tmp'));

        // Its folder's place taken by one with the same page, or without any.
        void swapBefore() {
          folder.renameSync('${folder.path} old');
          folder.createSync();
          if (File('${folder.path} old$_sep${file.uri.pathSegments.last}').existsSync()) file.writeAsStringSync('old');
        }

        test('the folder replaced during the first read: nothing is made in the new one', () async {
          w.beforeStaging = () async => swapBefore();
          expect(await replace(), PageReplace.busy);
          expect(holds(folder.path), {file.uri.pathSegments.last: 'old'});
          expect(holds('${folder.path} old'), {file.uri.pathSegments.last: 'old'});
        });

        test('the folder replaced before a new one is made: nothing is made in the new one', () async {
          file.deleteSync();
          w.beforeStaging = () async => swapBefore();
          // Never through its name in between.
          final seen = <String>[];
          w.beforeCreate = () async => seen.addAll(holds(folder.path).keys);
          expect(await create(), PageCreate.busy);
          expect(seen, isEmpty);
          expect(holds(folder.path), isEmpty);
        });

        test('the folder replaced once it is written: it isn\'t moved there', () async {
          w.beforeProbe = () async => swap();
          expect(await replace(), PageReplace.busy);
          nothingTouched();
        });

        final others = <String, void Function(File)>{
          'written into': (t) => t.writeAsStringSync('theirs'),
          'replaced': (t) {
            t.deleteSync();
            t.writeAsStringSync('theirs');
          },
          'replaced with the same text': (t) {
            t.renameSync('${t.path}.away');
            t.writeAsStringSync('new');
          },
        };
        for (final MapEntry(key: name, value: change) in others.entries) {
          final left = name.endsWith('text') ? 'new' : 'theirs';
          String? path;
          setUp(() => path = null);
          Future<void> act() async {
            path ??= staged().path;
            change(File(path!));
          }

          test('$name, and the change is refused: it stays', () async {
            w.beforeAside = act;
            expect(await replace(mayCommit: () => false), PageReplace.busy);
            expect(File(path!).readAsStringSync(), left);
            expect(file.readAsStringSync(), 'old');
          });

          test('$name before it is first moved: it stays, and nothing is published', () async {
            w.beforeProbe = act;
            expect(await replace(), PageReplace.busy);
            expect(File(path!).readAsStringSync(), left);
            expect(file.readAsStringSync(), 'old');
          });

          test('$name before publishing: it stays, and the old one is put back', () async {
            w.beforePublish = act;
            expect(await replace(), PageReplace.busy);
            expect(File(path!).readAsStringSync(), left);
            expect(file.readAsStringSync(), 'old');
          });

          test('$name before a new one is published: it stays', () async {
            file.deleteSync();
            w.beforeCreate = act;
            expect(await create(), PageCreate.busy);
            expect(File(path!).readAsStringSync(), left);
            expect(file.existsSync(), isFalse);
          });

          test('$name, and the new one is refused: it stays', () async {
            file.deleteSync();
            w.beforeCreate = act;
            expect(await create(mayCommit: () => false), PageCreate.busy);
            expect(File(path!).readAsStringSync(), left);
          });
        }

        test('the folder isn\'t the one the user chose: nothing is made in it', () async {
          final asked = <String>[];
          var made = false;
          w
            ..isGranted = ((f) {
              asked.add(f);
              return false;
            })
            ..beforeProbe = (() async => made = true)
            ..beforeCreate = () async => made = true;
          expect(await replace(), PageReplace.busy);
          file.deleteSync();
          expect(await create(), PageCreate.busy);
          expect(asked, [folder.path, folder.path]);
          expect(made, isFalse);
        });

        test('replaced after the first look of its delete: it stays under its name', () async {
          String? path;
          w
            ..beforeAside = (() async => path = staged().path)
            ..beforeStagedCheck = (p) async => File(p).writeAsStringSync('theirs');
          expect(await replace(mayCommit: () => false), PageReplace.busy);
          expect(holds(folder.path), {file.uri.pathSegments.last: 'old', File(path!).uri.pathSegments.last: 'theirs'});
        });

        test('its own is deleted when the change is refused', () async {
          expect(await replace(mayCommit: () => false), PageReplace.busy);
          expect(holds(folder.path), {file.uri.pathSegments.last: 'old'});
          file.deleteSync();
          expect(await create(mayCommit: () => false), PageCreate.busy);
          expect(holds(folder.path), isEmpty);
        });
      });

      test('moved aside and not readable: it is put back as it was', () async {
        w.afterAside = (_) async => throw const FileSystemException('a lock');
        expect(await replace(), PageReplace.refused);
        expect(holds(folder.path), {file.uri.pathSegments.last: 'old'});
      });

      test('moved aside, not readable and held for a moment: it is put back after that', () async {
        var held = 2;
        w = ClosedWriter(
          dataDir: data,
          folders: [folder.path],
          publish: publishing((tmp, target) {
            if (held-- > 0) throw FileSystemException('busy', tmp.path, const OSError('', 32));
            return publishExclusive(tmp, target);
          }),
        )
          ..sharingAsWindows = true
          ..sharingRetryDelays = List.filled(4, Duration.zero)
          ..afterAside = (_) async => throw const FileSystemException('a lock');
        expect(await replace(), PageReplace.refused);
        expect(holds(folder.path), {file.uri.pathSegments.last: 'old'});
      });

      for (final (why, set) in <(String, void Function())>[
        ('not readable', () => w.afterAside = (_) async => throw const FileSystemException('a lock')),
        (
          'not downloaded',
          () => w.afterAside = (aside) async {
            debugMarkDataless(aside.path);
            addTearDown(() => debugUnmarkDataless(aside.path));
          },
        ),
        (
          'the new text replaced meanwhile',
          () => w.beforePublish = () async {
            final own = folder.listSync().whereType<File>().firstWhere((f) => f.path.endsWith('.tmp'));
            own
              ..deleteSync()
              ..writeAsStringSync('theirs');
          },
        ),
      ]) {
        test('moved aside, $why and never put back: ${kind == 'page' ? 'the answer leaves it open' : 'busy'}, the bytes stay beside it', () async {
          w = ClosedWriter(
            dataDir: data,
            folders: [folder.path],
            publish: publishing((_, _) => throw const FileSystemException('a lock')),
          );
          set();
          expect(await replace(), notPutBack);
          expect(holds(folder.path).values, contains('old'));
          expect(file.existsSync(), isFalse);
        });

        test('moved aside, $why, and a file someone wrote at its path: busy, both stay', () async {
          w = ClosedWriter(
            dataDir: data,
            folders: [folder.path],
            publish: publishing((_, target) {
              File(target).writeAsStringSync('someone\'s');
              return false;
            }),
          );
          set();
          expect(await replace(), PageReplace.busy);
          expect(holds(folder.path).values, containsAll(['old', 'someone\'s']));
        });
      }

      test('a file someone wrote is found at its path and is gone again: ${kind == 'page' ? 'the answer leaves it open' : 'busy'}', () async {
        w = ClosedWriter(dataDir: data, folders: [folder.path], publish: publishing((_, _) => false));
        expect(await replace(), notPutBack);
        expect(holds(folder.path).values, ['old']);
      });

      test('the folder\'s identity can\'t be had: nothing is begun', () async {
        addTearDown(() => debugFileIdError = null);
        debugFileIdError = 5; // access denied: doubt, not "no file ids here"
        expect(await replace(), PageReplace.busy);
        expect(holds(folder.path), {file.uri.pathSegments.last: 'old'});
      });

      test('on a volume that says it has no file ids the bytes decide', () async {
        addTearDown(() => debugFileIdError = null);
        debugFileIdError = 50;
        expect(await replace(), PageReplace.done);
        expect(holds(folder.path), {file.uri.pathSegments.last: 'new'});
      });
    });
  }

  group('an inbox moved aside', () {
    const aside = 'Inbox-NOTED-MCP-0123456789abcdef.md';

    test('isn\'t put back in a folder that took the place of its own', () async {
      File('${folder.path}$_sep$aside').writeAsStringSync('old');
      final back = await w.restoreInbox(
        folder.path,
        mayCommit: () {
          swap();
          return true;
        },
      );
      expect(back, isFalse);
      nothingTouched();
    });

    test('is put back from the name its last check gave it', () async {
      File('${folder.path}$_sep$aside.4242-0123456789abcdef-0123456789abcdef.cas-verified').writeAsStringSync('old');
      expect(await w.createInbox(folder.path, fresh, mayCommit: () => true), PageCreate.taken);
      expect(await w.restoreInbox(folder.path, mayCommit: () => true), isTrue);
      expect(holds(folder.path), {inboxFileName: 'old'});
    });
  });

  group('text written into the old inbox is kept under a copy\'s name', () {
    late File inbox;
    setUp(() => inbox = File('${folder.path}$_sep$inboxFileName')..writeAsStringSync('old'));
    Future<PageReplace> replace() => w.replaceInbox(folder.path, expected: old, text: fresh, mayCommit: () => true);
    final copyName = RegExp(r'^Inbox-NOTED-MCP-[0-9a-f]{16}\.md$');

    test('before and after its last read', () async {
      for (final set in <void Function()>[
        () => w.beforeAsideDelete = (a) async => a.writeAsStringSync('theirs'),
        () => w.beforeFinalCheck = (p) async => File(p).writeAsStringSync('theirs'),
        () => w.afterFinalRead = (p) async => File(p).writeAsStringSync('theirs, longer'),
      ]) {
        inbox.writeAsStringSync('old');
        w = ClosedWriter(dataDir: data, folders: [folder.path]);
        set();
        expect(await replace(), PageReplace.done);
        final kept = holds(folder.path)..remove(inboxFileName);
        expect(kept.keys.single, matches(copyName));
        expect(kept.values.single, startsWith('theirs'));
        File('${folder.path}$_sep${kept.keys.single}').deleteSync();
      }
    });

    test('and never over a file that took that name', () async {
      late File first;
      w
        ..beforeAsideDelete = ((a) async => first = a)
        ..beforeFinalCheck = (p) async {
          File(p).writeAsStringSync('theirs');
          first.writeAsStringSync('late');
        };
      expect(await replace(), PageReplace.done);
      final kept = holds(folder.path)..remove(inboxFileName);
      expect(kept.keys, everyElement(matches(copyName)));
      expect(kept.values, unorderedEquals(['theirs', 'late']));
    });

    test('also when it can\'t be confirmed', () async {
      w.beforeFinalCheck = (_) async => inbox.writeAsStringSync('theirs');
      expect(await replace(), PageReplace.unconfirmed);
      final kept = holds(folder.path)..remove(inboxFileName);
      expect(kept.keys.single, matches(copyName));
      expect(kept.values.single, 'old');
    });

    test('and dropped where the volume has no file ids', () async {
      w.stampOf = (_) => noStampsHere;
      expect(await replace(), PageReplace.done);
      expect(holds(folder.path).keys, [inboxFileName]);
    });
  });

  group('the log\'s one limit', () {
    test('counts the wait for a user of this process', () async {
      final first = await w.holdLog();
      final took = Stopwatch()..start();
      expect(await w.holdLog(within: const Duration(milliseconds: 300)), isNull);
      expect(took.elapsed, lessThan(const Duration(seconds: 2)));
      // Whoever gave up doesn't let the next one in early, nor keep it out.
      var third = false;
      final next = w.holdLog().then((h) {
        third = true;
        return h;
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(third, isFalse);
      await first!.release();
      await (await next)!.release();
    });

    test('and the one for another process, together', () async {
      final lock = await RunningLock.holdLog(data);
      final first = w.holdLog(within: const Duration(seconds: 1));
      final took = Stopwatch()..start();
      expect(await w.holdLog(within: const Duration(milliseconds: 1500)), isNull);
      expect(took.elapsed, lessThan(const Duration(milliseconds: 2500)));
      expect(await first, isNull);
      await lock.release();
    });
  });
}
