// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page under one that is missing, unreadable or only previewed is Guarded,
// and stays so until a readable file is there (0109).

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_files.dart';
import 'package:noted_core/noted_core.dart';

import 'support/binder_seams.dart';
import 'support/parent_world.dart';
import 'support/raw_fields.dart';

void main() {
  late ParentWorld w;

  setUp(() async {
    w = ParentWorld();
    await w.start();
  });
  tearDown(() => w.stopAll());

  void expectHeld(String reason) {
    expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded, reason: reason);
    expect(w.nb.aiAccessFor(w.grandchild).value, AiAccess.guarded, reason: reason);
    final readable = w.nb.aiReadablePages(AiCodeTarget.binder(w.binderId));
    expect(readable, isNot(contains(w.child)), reason: reason);
    expect(readable, isNot(contains(w.grandchild)), reason: reason);
  }

  test('a forgotten page keeps none of its file\'s text, and its wait only while it is held', () {
    final unread = UnreadPages()..block(w.parent);
    PageMeta header() => unread.headerIn(w.parent, w.openText)!;
    final read = header();
    expect(header(), same(read), reason: 'kept for the same text');

    unread.forget(w.parent, hold: true);
    expect(unread.blocked(w.parent), isTrue);
    final again = header();
    expect(again, isNot(same(read)), reason: 'the text went');

    unread.forget(w.parent, hold: false);
    expect(unread.has(w.parent), isFalse);
    expect(header(), isNot(same(again)));
  });

  group('the parent\'s file can\'t be read, then reads:', () {
    for (final stand in Stand.values) {
      for (final bad in Bad.values) {
        for (final back in [AiAccess.open, AiAccess.guarded]) {
          test('${stand.name}, ${bad.name}, back ${back.name}', () async {
            for (final byFolder in [false, true]) {
              for (final closed in [false, if (stand != Stand.listed) true]) {
                final how = '${byFolder ? 'folder' : 'file'} check, ${closed ? 'closed' : 'as it stood'}';
                await w.put(AiAccess.open);
                await w.check();
                await w.stand(stand);
                expect(w.childOpen, isTrue, reason: '$how: before');
                Future<void> look() => byFolder ? w.nb.checkFolders() : w.check();

                await w.run('$how, bad', () async {
                  await w.spoil(bad);
                  await w.check();
                });
                expectHeld('$how: bad');
                await w.run('$how, again', look);
                expectHeld('$how: again');
                if (closed) {
                  await w.run('$how, closed', () => w.nb.open(w.grandchild));
                  expectHeld('$how: closed');
                  await w.run('$how, closed, looked', look);
                  expectHeld('$how: closed, looked at');
                }
                await w.run('$how, back', () async {
                  await w.put(back);
                  await look();
                });
                await w.run('$how, back, checked', w.check);
                await w.run('$how, back, checked again', w.nb.checkFolders);
                expect(w.childOpen, back == AiAccess.open, reason: '$how: back');
                await w.run('$how, left', () => w.nb.open(w.grandchild));
                await w.run('$how, left, checked', w.nb.checkFolders);
                expect(w.childOpen, back == AiAccess.open, reason: '$how: left');
                expect(w.loose, isEmpty);
              }
            }
          });
        }
      }
    }
  });

  // The folder is renamed outside, and the open parent's file can't be read at
  // the new path when the notebook follows it there.
  group('a renamed binder folder, the open parent unreadable in it:', () {
    // Not readFails: its error is only in a check's read, which the scan that
    // follows the folder doesn't make.
    for (final bad in Bad.values.where((b) => b != Bad.readFails)) {
      test(bad.name, () async {
        await w.nb.setAiAccess(w.child, AiAccess.open);
        await w.stand(Stand.edited);
        expect(w.childOpen, isTrue);
        final renamed = '${Directory(w.binder).parent.path}${Platform.pathSeparator}B-renamed';
        await w.run('renamed', () async {
          Directory(w.binder).renameSync(renamed);
          w.binder = renamed;
          await w.spoil(bad);
          await w.nb.checkFolders();
        });
        expect(w.nb.binders.map((b) => b.path), contains(renamed), reason: 'followed');
        expectHeld('followed');
        await w.run('again', w.nb.checkFolders);
        expectHeld('again');
        await w.run('left', () => w.nb.open(w.grandchild));
        expectHeld('left');
        await w.run('back', () async {
          await w.put(AiAccess.open);
          await w.check();
        });
        expect(w.childOpen, isTrue);
        expect(w.loose, isEmpty);
      });
    }
  });

  group('a preview', () {
    test('over a file that was never there', () async {
      await w.keepEdit();
      await w.spoil(Bad.gone);
      await w.restart();
      await w.run('opened', () => w.nb.open(w.parent).then((_) {}, onError: (Object _) {}));
      expectHeld('opened');
      await w.run('left', () => w.nb.open(w.grandchild));
      expectHeld('left');
      expect(w.loose, isEmpty);
    });

    // PM check 1: nothing looked at the file between the scan and the preview.
    for (final bad in Bad.values) {
      test('opened over a file that is ${bad.name} and no check has seen, then left', () async {
        await w.keepEdit(says: AiAccess.open, over: AiAccess.guarded, disk: AiAccess.guarded);
        expectHeld('start');
        await w.spoil(bad);
        w.held = false; // the open itself must meet the file
        if (bad == Bad.readFails) w.file.writeAsBytesSync([0xFF]);
        await w.run('opened', () => w.nb.open(w.parent), checked: false);
        expectHeld('opened');
        await w.run('left', () => w.nb.open(w.grandchild), checked: false);
        expectHeld('left');
        await w.run('looked at', w.nb.checkFolders, checked: false);
        expectHeld('looked at');
        expect(w.loose, isEmpty);
      });
    }

    for (final (says, disk) in [(AiAccess.open, AiAccess.guarded), (AiAccess.guarded, AiAccess.open)]) {
      test('whose kept change says ${says.name} over a file that says ${disk.name}', () async {
        await w.keepEdit(says: says, over: disk, disk: disk);
        await w.nb.open(w.parent);
        expectHeld('opened');
        for (var i = 0; i < 2; i++) {
          await w.run('check $i', w.check, checked: disk == AiAccess.guarded);
          expectHeld('check $i');
          await w.run('folder check $i', w.nb.checkFolders, checked: disk == AiAccess.guarded);
          expectHeld('folder check $i');
        }
        await w.run('left', () => w.nb.open(w.grandchild), checked: disk == AiAccess.guarded);
        expectHeld('left');
        if (disk == AiAccess.guarded) {
          await w.run('left, checked', w.nb.checkFolders);
          expectHeld('left, checked');
        } else {
          await w.nb.checkFolders();
          expect(w.childOpen, isTrue, reason: 'the file says Open');
        }
        expect(w.loose, isEmpty);
      });
    }

    test('its file turns Guarded, unread by the preview: the child follows the file', () async {
      await w.stand(Stand.preview);
      await w.run('Guarded', () async {
        await w.put(AiAccess.guarded);
        await w.check();
      });
      expectHeld('Guarded');
      await w.run('Open', () async {
        await w.put(AiAccess.open);
        await w.check();
      });
      expect(w.childOpen, isTrue);
      expect(w.loose, isEmpty);
    });
  });

  group('the hold ends only with the new header in use:', () {
    test('a file that can\'t be merged into the open page', () async {
      for (final back in [AiAccess.guarded, AiAccess.open]) {
        await w.put(AiAccess.open);
        await w.check();
        await w.nb.open(w.parent);
        await w.run('bad', () async {
          await w.spoil(Bad.notAPage);
          await w.check();
        });
        w.nb.mergeOpenFailsForTest = () => true;
        await w.run('back ${back.name}, not merged', () async {
          await w.put(back);
          await w.check();
        });
        expectHeld('not merged');
        await w.run('looked at', w.nb.checkFolders);
        // The Open one is the text on screen: there is nothing to merge.
        if (back == AiAccess.guarded) expectHeld('looked at');
        w.nb.mergeOpenFailsForTest = null;
        await w.run('merged', w.nb.checkFolders);
        expect(w.childOpen, back == AiAccess.open, reason: 'merged');
        await w.nb.open(w.grandchild);
      }
      expect(w.loose, isEmpty);
    });

    test('a changed file that can\'t be merged, with nothing held before', () async {
      await w.nb.open(w.parent);
      w.nb.mergeOpenFailsForTest = () => true;
      await w.run('Guarded, not merged', () async {
        await w.put(AiAccess.guarded);
        await w.check();
      });
      expectHeld('not merged');
      w.nb.mergeOpenFailsForTest = null;
      await w.run('merged', w.nb.checkFolders);
      expectHeld('merged');
      expect(w.loose, isEmpty);
    });

    // PM check 3: the second check reads the text the first has noted and not
    // applied.
    test('two checks of one file at once', () async {
      await w.run('bad', () async {
        await w.spoil(Bad.notText);
        await w.check();
      });
      await w.put(AiAccess.guarded);
      var nested = false;
      w.onPoint = (point, path) async {
        if (point != 'apply-closed' || nested) return;
        nested = true;
        await w.nb.checkFileInChainForTest(w.file.path);
        w.look('after the second check');
      };
      await w.run('checked', w.check);
      expect(nested, isTrue);
      expectHeld('checked');
      expect(w.loose, isEmpty);
    });

    // PM check 2.
    test('the binder folder is away', () async {
      final away = w.awayFolder();
      await w.run('bad', () async {
        await w.spoil(Bad.notText);
        await w.check();
      });
      Directory(w.binder).renameSync(away);
      await w.nb.checkFile('${w.binder}${Platform.pathSeparator}${w.parent}.canvas');
      w.look('the folder away');
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded);
      Directory(away).renameSync(w.binder);
      await w.run('back', w.nb.checkFolders);
      expectHeld('back');
      await w.run('Open', () async {
        await w.put(AiAccess.open);
        await w.check();
      });
      expect(w.childOpen, isTrue);
      expect(w.loose, isEmpty);
    });

    test('a binder folder that comes back with a Guarded file, the parent open', () async {
      final away = w.awayFolder();
      for (final stand in [Stand.edited, Stand.preview]) {
        await w.put(AiAccess.open);
        await w.check();
        await w.stand(stand);
        Directory(w.binder).renameSync(away);
        await w.nb.checkFolders();
        Directory(away).renameSync(w.binder);
        await w.put(AiAccess.guarded);
        await w.run('back', w.nb.checkFolders);
        expectHeld('${stand.name}: back');
        await w.run('left', () => w.nb.open(w.grandchild));
        expectHeld('${stand.name}: left');
      }
      expect(w.loose, isEmpty);
    });

    // Found by the search below: the scan reads the good file, and what was
    // known of the bad one before it hid that it is bad again.
    test('a file that is bad, good while its folder is away, and bad again as before', () async {
      final away = w.awayFolder();
      Future<void> bad() async {
        await w.spoil(Bad.notAPage);
        await w.check();
      }

      await w.run('bad', bad);
      expectHeld('bad');
      Directory(w.binder).renameSync(away);
      await w.nb.checkFolders();
      Directory(away).renameSync(w.binder);
      await w.put(AiAccess.open);
      await w.run('back', w.nb.checkFolders);
      expect(w.childOpen, isTrue);
      await w.run('bad again', bad);
      expectHeld('bad again');
      expect(w.loose, isEmpty);
    });

    test('a read-only binder that comes back without the file of the open page', () async {
      final away = w.awayFolder();
      w.pullOnly = true;
      await w.restart();
      await w.nb.open(w.parent);
      Directory(w.binder).renameSync(away);
      await w.nb.checkFolders();
      Directory(away).renameSync(w.binder);
      w.file.deleteSync();
      await w.run('back', w.nb.checkFolders);
      expect(w.nb.currentId, w.parent);
      expectHeld('back');
      await w.run('Guarded', () async {
        await w.put(AiAccess.guarded);
        await w.check();
      });
      expectHeld('Guarded');
      await w.run('Open', () async {
        await w.put(AiAccess.open);
        await w.check();
      });
      expect(w.childOpen, isTrue);
      expect(w.loose, isEmpty);
    });

    // The binder file is damaged, or another binder's takes its place, and comes
    // back; the open parent's file is gone or no page by then, and no check saw it.
    for (final how in ['damaged', 'another binder\'s', 'another binder\'s, seen by a save']) {
      for (final bad in [Bad.gone, Bad.notAPage]) {
        for (final byFolder in [false, true]) {
          test('the binder file was $how and is back${byFolder ? ', a folder check first' : ''}, '
              'the open parent\'s file ${bad.name}', () async {
            await w.stand(Stand.edited);
            Future<void> look() => w.nb.checkBinderFile(w.binderFile.path);
            await w.run('binder $how', () async {
              w.spoilBinder(another: how != 'damaged');
              if (how.endsWith('save')) {
                await w.nb.rename(w.child, 'Name').then<void>((_) {}, onError: (_) {});
              } else {
                await look();
              }
            });
            await w.spoil(bad);
            await w.run('back', () async {
              w.returnBinder();
              if (byFolder) await w.nb.checkFolders();
              await look();
            });
            expect(w.nb.binders.firstWhere((b) => b.path == w.binder).available, isTrue);
            expect(w.nb.currentId, w.parent);
            expectHeld('back');
            await w.run('Open', () async {
              await w.put(AiAccess.open);
              await w.check();
            });
            expect(w.childOpen, isTrue);
            expect(w.loose, isEmpty);
          });
        }
      }
    }

    test('a page folder that comes back without the file of the open page', () async {
      final folder = Directory('${w.root.path}/pages');
      final top = await w.nb.createPage();
      final under = await w.nb.createPage(parentId: top);
      await w.nb.setAiAccess(top, AiAccess.open);
      await w.nb.open(top);
      expect(w.nb.aiAccessFor(under).value, AiAccess.open);
      folder.renameSync('${folder.path}-away');
      await w.nb.checkFolders();
      Directory('${folder.path}-away').renameSync(folder.path);
      final file = File('${folder.path}${Platform.pathSeparator}$top.canvas');
      final text = file.readAsStringSync();
      file.deleteSync();
      await w.nb.checkFolders();
      expect(w.nb.currentId, top);
      expect(w.nb.aiAccessFor(under).value, AiAccess.guarded);
      file.writeAsStringSync(text);
      await w.nb.checkFile(file.path);
      expect(w.nb.aiAccessFor(under).value, AiAccess.open);
    });

    // The scan has read the parent's file, a check then sees it changed, and the
    // scan's result comes after that. (Most scans are in the queue of the checks;
    // the one for a binder the user takes in is not.)
    for (final bad in [null, ...Bad.values]) {
      test('a scan of the binder that lands after a newer check of a file ${bad?.name ?? 'Guarded'}', () async {
        const id = 'ffffffffffffffff';
        w.binderFile.writeAsStringSync(w.binderFile.readAsStringSync().replaceAll(w.binderId, id));
        await w.nb.checkBinderFile(w.binderFile.path);
        w.afterScanOnce = () async {
          bad == null ? await w.put(AiAccess.guarded) : await w.spoil(bad);
          await w.check();
        };
        await w.run('scanned', () => w.nb.useThisBinder(w.binder));
        expect(w.afterScanOnce, isNull);
        w.binderId = id;
        expect(w.nb.binders.firstWhere((b) => b.path == w.binder).available, isTrue);
        expectHeld('scanned');
        await w.run('looked', w.nb.checkFolders);
        expectHeld('looked');
        await w.run('Open', () async {
          await w.put(AiAccess.open);
          await w.check();
        });
        expect(w.childOpen, isTrue);
        expect(w.loose, isEmpty);
      });
    }

    // Two scans at once: the folder is free between a scan and the listing of
    // what it read, so another one can begin there, or end.
    group('of two scans of the binder,', () {
      late Future<void> other;
      setUp(() async {
        other = Future.value();
        final id = 'f' * 16;
        w.binderFile.writeAsStringSync(w.binderFile.readAsStringSync().replaceAll(w.binderId, id));
        await w.nb.checkBinderFile(w.binderFile.path);
        w.binderId = id;
      });

      /// The first scan reads [first]; [between] runs before it is listed.
      Future<void> scan(AiAccess first, Future<void> Function() between) async {
        await w.put(first);
        w.beforeListOnce = between;
        await w.run('the first is listed', () => w.nb.useThisBinder(w.binder));
        expect(w.beforeListOnce, isNull);
      }

      test('the first is listed after a newer check, the second has begun', () async {
        final listFirst = Completer<void>(), listSecond = Completer<void>();
        await scan(AiAccess.open, () async {
          await w.put(AiAccess.guarded);
          await w.check();
          w.beforeListOnce = () {
            listFirst.complete();
            return listSecond.future;
          };
          other = w.nb.reopenForTest(w.binder);
          await listFirst.future;
        });
        expectHeld('the first');
        listSecond.complete();
        await w.run('the second is listed', () => other);
        expectHeld('the second');
        expect(w.loose, isEmpty);
      });

      test('the first is listed after a newer check, the second lists nothing', () async {
        await scan(AiAccess.open, () async {
          await w.put(AiAccess.guarded);
          await w.check();
          await w.nb.scanLocationForTest(w.binder);
        });
        expectHeld('the first');
        await w.run('looked', w.nb.checkFolders);
        expectHeld('looked');
        await w.run('Open', () async {
          await w.put(AiAccess.open);
          await w.check();
        });
        expect(w.childOpen, isTrue);
        expect(w.loose, isEmpty);
      });

      for (final bad in [Bad.gone, Bad.notAPage]) {
        test('the second finds the file ${bad.name}, before the first is listed', () async {
          await scan(AiAccess.open, () async {
            await w.spoil(bad);
            await w.nb.reopenForTest(w.binder);
          });
          expectHeld('the first');
          await w.run('looked', w.nb.checkFolders);
          expectHeld('looked');
          await w.run('a new page', () => w.nb.createPage(parentId: w.child));
          expectHeld('a new page');
          expect(w.nb.registeredPathForTest(w.parent), isNull, reason: 'the folder check saw the file');
          await w.run('Open', () async {
            await w.put(AiAccess.open);
            await w.check();
          });
          expect(w.childOpen, isTrue);
          expect(w.loose, isEmpty);
        });
      }

      test('the second lists nothing and the file is as it was: Open again after a folder check', () async {
        await scan(AiAccess.open, () => w.nb.scanLocationForTest(w.binder));
        await w.run('looked', w.nb.checkFolders);
        expect(w.childOpen, isTrue);
        expect(w.loose, isEmpty);
      });

      for (final late in [false, true]) {
        for (final (first, second) in [(AiAccess.guarded, AiAccess.open), (AiAccess.open, AiAccess.guarded)]) {
          test('no check between, the second counts: ${second.name} after ${first.name}${late ? ', the first listed last' : ''}', () async {
            Future<void> again() async {
              await w.put(second);
              await w.nb.reopenForTest(w.binder);
            }

            await scan(first, late ? again : () async {});
            if (!late) await w.run('the second is listed', again);
            expect(w.childOpen, second == AiAccess.open);
            expect(w.loose, isEmpty);
          });
        }
      }
    });

    // A read-only binder that moved is taken in at its new place, which another
    // binder's file holds by then: the old listing is put back.
    for (final twice in [false, true]) {
      test('a read-only binder whose new place can\'t be used, ${twice ? 'a field twice' : 'the check failed'}', () async {
        final share = Directory('${w.root.path}/share')..createSync();
        final seams = Seams();
        final from = '${share.path}${Platform.pathSeparator}B', to = '${share.path}${Platform.pathSeparator}Moved';
        await w.nb.open(w.grandchild);
        await w.nb.flush();
        w.nb.dispose();
        final nb = w.nb = Notebook(
          PageStore(Directory('${w.root.path}/pages')),
          buildModules(),
          saveDelay: const Duration(hours: 1),
          bindersFile: File('${w.root.path}/share-app/binders.json'),
          recoveryDirectory: w.recovery,
          folderCheckInterval: Duration.zero,
          readOnlyRoots: [share.path],
          binderStoreFactory: (d) => SeamStore(d, seams),
        );
        Directory(w.binder).renameSync(from);
        await nb.load();
        await nb.addBinder(from);
        final file = File('$from${Platform.pathSeparator}${w.parent}.canvas');
        expect(w.childOpen, isTrue);
        if (!twice) nb.syncHook = (point, _) async => point == 'check-read' ? throw const FileSystemException('held') : null;
        file.writeAsStringSync('${w.guardedText}\n');
        if (twice) addPageField(file, '"nodes":[]');
        await nb.checkFile(file.path);
        expect(nb.aiAccessFor(w.child).value, AiAccess.guarded);
        Directory(from).renameSync(to);
        File('$to${Platform.pathSeparator}${w.parent}.canvas').writeAsStringSync(w.openText);
        seams.afterSweep = () => File('$to${Platform.pathSeparator}$binderFileName')
            .writeAsStringSync(Binder.create(title: 'Another', color: binderPalette.first).write());
        await nb.discoverBinders();
        expect(File('$to${Platform.pathSeparator}$binderFileName').readAsStringSync(), contains('Another'));
        expect(nb.binderOfPage(w.child), from);
        expect(nb.aiAccessFor(w.child).value, AiAccess.guarded);
      });
    }

    // The move reads the file, which the failed check did not.
    test('moved to another binder with a Guarded file no check could read', () async {
      await w.put(AiAccess.guarded);
      w.held = true;
      await w.run('bad', w.check);
      expectHeld('bad');
      await w.run('moved', () => w.nb.moveToLocation(w.parent, binderPath: w.other));
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded);
      w.held = false;
      await w.run('reads', w.nb.checkFolders);
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.guarded);
      await w.nb.setAiAccess(w.parent, AiAccess.open);
      expect(w.nb.aiAccessFor(w.child).value, AiAccess.open);
      expect(w.loose, isEmpty);
    });
  });

  // Each folder check reads the file again, once, and tells nobody when it is as
  // it was.
  for (final stand in Stand.values) {
    for (final bad in Bad.values) {
      test('folder checks of a file that stays ${bad.name} come to rest, ${stand.name}', () async {
        await w.stand(stand);
        await w.spoil(bad);
        await w.check();
        await w.nb.checkFolders();
        var told = 0, reads = 0;
        w.nb.addListener(() => told++);
        w.onPoint = (point, path) async {
          if (point == 'check-start' && path.endsWith('${w.parent}.canvas')) reads++;
        };
        for (var i = 1; i <= 4; i++) {
          await w.nb.checkFolders();
          expect(told, 0, reason: 'folder check $i');
          expect(reads, lessThanOrEqualTo(i), reason: 'folder check $i');
        }
        expectHeld('at rest');
      });
    }
  }

  group('not too strict:', () {
    test('a new page, a rename, a restart', () async {
      final a = await w.nb.createPage(binderPath: w.binder);
      final b = await w.nb.createPage(parentId: a);
      await w.nb.flush();
      expect(w.nb.aiAccessFor(b).value, AiAccess.open);
      await w.nb.rename(a, 'Another name');
      expect(w.nb.aiAccessFor(b).value, AiAccess.open);
      await w.nb.open(a);
      expect(w.nb.aiAccessFor(b).value, AiAccess.open);
      await w.nb.rename(a, 'A third name');
      expect(w.nb.aiAccessFor(b).value, AiAccess.open);
      await w.nb.open(b);
      expect(w.nb.aiAccessFor(b).value, AiAccess.open);
      await w.restart();
      expect(w.nb.aiAccessFor(b).value, AiAccess.open);
      expect(w.childOpen, isTrue);
    });

    test('a move under another page and to another binder, right after a restart too', () async {
      await w.restart();
      final top = await w.nb.createPage(binderPath: w.binder);
      await w.nb.move(w.parent, parentId: top);
      expect(w.childOpen, isTrue);
      await w.nb.flush();
      await w.restart();
      await w.nb.moveToLocation(top, binderPath: w.other);
      expect(w.childOpen, isTrue);
      await w.nb.checkFolders();
      expect(w.childOpen, isTrue);
    });

    for (final open in [false, true]) {
      test('Undo of a delete, the parent ${open ? 'open' : 'closed'}', () async {
        await w.nb.open(open ? w.parent : w.grandchild);
        final deleted = await w.nb.delete(w.parent);
        await w.nb.undoDelete(deleted);
        expect(w.childOpen, isTrue);
        await w.nb.open(w.grandchild);
        expect(w.childOpen, isTrue);
      });
    }

    test('an open page whose file went and that is saved again', () async {
      await w.nb.open(w.parent);
      await w.run('gone', () async {
        await w.spoil(Bad.gone);
        await w.check();
      });
      expectHeld('gone');
      await w.nb.rename(w.parent, 'Written again');
      await w.run('saved', w.nb.flush);
      expect(w.file.existsSync(), isTrue);
      expect(w.childOpen, isTrue);
      expect(w.loose, isEmpty);
    });

    // PM check 5: 0109 as it stands.
    test('a page that records a parent that is not there is Guarded, until it records none', () async {
      final p = readPage(w.openText);
      final f = File('${w.binder}${Platform.pathSeparator}${w.parent}.canvas');
      f.writeAsStringSync(writePage(p.withMeta(p.meta.withParent('0123456789abcdef'))));
      await w.check();
      expect(w.nb.aiAccessFor(w.parent).value, AiAccess.guarded);
      expectHeld('no such parent');
      f.writeAsStringSync(w.openText);
      await w.check();
      expect(w.childOpen, isTrue);
    });
  });

  // Codex R-15: without it nothing tells a later loss of the file, and the pages
  // under it would stay Guarded for good.
  group('a page whose file went while it was open is registered again', () {
    setUp(() async {
      await w.nb.open(w.parent);
      await w.spoil(Bad.gone);
      await w.check();
      expect(w.nb.registeredPathForTest(w.parent), isNull);
    });

    for (final back in [AiAccess.open, AiAccess.guarded]) {
      test('when a check reads the file that is back (${back.name})', () async {
        await w.put(back);
        await w.check();
        expect(w.nb.registeredPathForTest(w.parent), isNotNull);
      });

      test('when it is opened again before a check (${back.name})', () async {
        await w.nb.open(w.grandchild);
        await w.put(back);
        await w.nb.open(w.parent);
        expect(w.nb.registeredPathForTest(w.parent), isNotNull);
      });
    }
  });

  // What an index entry or a snapshot was made under is compared with this.
  for (final stand in Stand.values) {
    test('the gate of the pages under it changes as its file goes and comes, ${stand.name}', () async {
      await w.stand(stand);
      for (final id in [w.child, w.grandchild]) {
        final before = w.nb.gateSigForTest(id);
        await w.spoil(Bad.gone);
        await w.check();
        final gone = w.nb.gateSigForTest(id);
        expect(gone, isNot(before));
        await w.put(AiAccess.open);
        await w.check();
        expect(w.nb.gateSigForTest(id), before);
        await w.spoil(Bad.notText);
        await w.check();
        expect(w.nb.gateSigForTest(id), isNot(before));
        await w.put(AiAccess.open);
        await w.check();
        expect(w.nb.gateSigForTest(id), before);
      }
    });
  }

  test('the oracle of the search allows nothing for a choice of Open that was refused', () async {
    await w.stand(Stand.edited);
    w.spoilBinder(another: false);
    await w.nb.checkBinderFile(w.binderFile.path);
    await expectLater(w.choose(AiAccess.open), throwsA(isA<NotebookException>()));
    await w.put(AiAccess.guarded); // no check has seen it
    expect(w.mayBeOpen, isFalse);
  });

  // Many short sequences instead of a comparison with an earlier build. The
  // oracle ([ParentWorld.mayBeOpen]) reads the parent's file itself, at the end
  // of each step and in every listener, onPageContent and syncHook.
  test('a search over random sequences', () async {
    const sequences = 45, steps = 14;
    final kinds = <String, int>{};
    for (var seed = 1; seed <= sequences; seed++) {
      if (seed > 1) {
        await w.stopAll();
        w = ParentWorld();
        await w.start();
      }
      final r = Random(seed);
      final done = <String>[];
      DeletedPages? deleted;
      final away = w.awayFolder();
      Future<void> tryIt(Future<void> Function() f) async {
        try {
          await f();
        } on Object {
          // A step the notebook refuses changes nothing; it is judged as any.
        }
      }

      final moves = <String, Future<void> Function(String)>{
        'spoil': (n) async {
          final bad = Bad.values[r.nextInt(Bad.values.length)];
          final checked = r.nextInt(3) > 0;
          await w.run('$n ${bad.name}${checked ? ', checked' : ''}', () async {
            await w.spoil(bad);
            if (checked) await w.check();
          }, checked: checked);
        },
        'put': (n) async {
          final a = r.nextBool() ? AiAccess.open : AiAccess.guarded;
          final checked = r.nextInt(3) > 0;
          await w.run('$n ${a.name}${checked ? ', checked' : ''}', () async {
            await w.put(a);
            if (checked) await w.check();
          }, checked: checked);
        },
        'check': (n) => w.run(n, w.check),
        'two checks': (n) => w.run(n, () => Future.wait([w.check(), w.nb.checkFolders(), w.check()])),
        'folder check': (n) => w.run(n, w.nb.checkFolders, checked: false),
        'open the parent': (n) => w.run(n, () => tryIt(() => w.nb.open(w.parent)), checked: false),
        'open the grandchild': (n) => w.run(n, () => tryIt(() => w.nb.open(w.grandchild)), checked: false),
        'rename': (n) => w.run(n, () => tryIt(() => w.nb.rename(w.parent, 'Name ${r.nextInt(99)}')), checked: false),
        'choose': (n) async {
          final a = r.nextBool() ? AiAccess.open : AiAccess.guarded;
          await w.run('$n ${a.name}', () => tryIt(() => w.choose(a)), checked: false);
        },
        'flush': (n) => w.run(n, () => tryIt(w.nb.flush), checked: false),
        'keep an edit': (n) async {
          final says = r.nextBool() ? AiAccess.open : AiAccess.guarded;
          final over = r.nextBool() ? AiAccess.open : AiAccess.guarded;
          final disk = r.nextBool() ? AiAccess.open : AiAccess.guarded;
          await w.run('$n ${says.name} over ${over.name}, file ${disk.name}', () => w.keepEdit(says: says, over: over, disk: disk));
        },
        'replay': (n) async {
          w.stop = !w.stop;
          await w.run('$n ${w.stop ? 'stops' : 'works'}', () => tryIt(w.nb.retryPreview), checked: false);
        },
        'restart': (n) async {
          w.pullOnly = r.nextInt(4) == 0;
          await w.run('$n${w.pullOnly ? ', read-only' : ''}', w.restart);
        },
        'merges ': (n) async {
          final fails = r.nextBool();
          w.nb.mergeOpenFailsForTest = fails ? () => true : null;
          await w.run('$n ${fails ? 'fail' : 'work'}', w.check);
        },
        'folder away and back': (n) => w.run(n, () async {
          Directory(w.binder).renameSync(away);
          await w.nb.checkFolders();
          Directory(away).renameSync(w.binder);
          final change = r.nextInt(3);
          if (change == 0) await w.spoil(Bad.values[r.nextInt(Bad.readFails.index)]);
          if (change == 1) await w.put(r.nextBool() ? AiAccess.open : AiAccess.guarded);
          await w.nb.checkFolders();
          await w.check();
        }),
        'spoil the binder': (n) async {
          final how = r.nextInt(3), checked = r.nextInt(4) > 0;
          await w.run('$n, ${['damaged', 'another\'s', 'gone'][how]}${checked ? ', checked' : ''}', () async {
            how == 2 ? w.removeBinderFile() : w.spoilBinder(another: how == 1);
            if (checked) await w.nb.checkBinderFile(w.binderFile.path);
          }, checked: false);
        },
        'return the binder': (n) async {
          final folders = r.nextBool(), change = r.nextInt(4), bad = Bad.values[r.nextInt(Bad.readFails.index)];
          final how = '${folders ? ', folders' : ''}${change < 2 ? ', ${bad.name}' : change == 2 ? ', guarded' : ''}';
          await w.run('$n$how', () async {
            if (!w.binderSpoiled) {
              w.spoilBinder(another: r.nextBool());
              await w.nb.checkBinderFile(w.binderFile.path);
            }
            if (change < 2) await w.spoil(bad);
            if (change == 2) await w.put(AiAccess.guarded);
            w.returnBinder();
            if (folders) await w.nb.checkFolders();
            await w.nb.checkBinderFile(w.binderFile.path);
          }, checked: false);
        },
        'two scans': (n) async {
          final change = r.nextInt(3), bad = Bad.values[r.nextInt(Bad.readFails.index)], ends = r.nextBool();
          await w.run('$n ${['', bad.name, 'guarded'][change]}${ends ? ', the second ends first' : ''}', () async {
            var second = Future<void>.value();
            w.beforeListOnce = () async {
              if (change == 1) await w.spoil(bad);
              if (change == 2) await w.put(AiAccess.guarded);
              final begun = Completer<void>();
              w.beforeListOnce = () async => begun.complete();
              second = w.nb.reopenForTest(w.binder);
              await (ends ? second : Future.any([begun.future, second]));
            };
            await w.nb.reopenForTest(w.binder);
            await second;
            w.beforeListOnce = null;
          }, checked: w.file.parent.path == w.binder);
        },
        'move': (n) => w.run(n, () => tryIt(() => w.nb.moveToLocation(w.parent, binderPath: r.nextBool() ? w.other : w.binder)), checked: false),
        'delete and Undo': (n) => w.run(n, () => tryIt(() async {
          if (!w.file.existsSync()) w.readable(); // Undo writes a file that is there
          deleted = await w.nb.delete(w.parent);
          if (deleted != null) await w.nb.undoDelete(deleted!);
        }), checked: false),
      };
      final names = moves.keys.toList();
      for (var i = 0; i < steps && w.loose.isEmpty; i++) {
        final name = names[r.nextInt(names.length)];
        kinds[name] = (kinds[name] ?? 0) + 1;
        // The failing read is a check's: any other step would read the file.
        if (!const {'check', 'two checks', 'folder check'}.contains(name)) w.held = false;
        await moves[name]!('$i $name');
        done.add('${w.step}: ${w.nb.aiAccessFor(w.child).value.name}, ${w.nb.currentId == w.parent ? w.nb.trouble.kind.name : 'closed'}');
      }
      expect(w.loose, isEmpty, reason: 'seed $seed: ${done.join('; ')}');

      // Not too strict: with the file there and Open, a check opens the child.
      w.stop = false;
      w.pullOnly = false;
      w.returnBinder();
      await w.nb.checkBinderFile(w.binderFile.path);
      w.nb.mergeOpenFailsForTest = null;
      await tryIt(() => w.nb.open(w.grandchild));
      await w.put(AiAccess.open);
      await w.check();
      await w.nb.checkFolders();
      await w.restart();
      await w.put(AiAccess.open);
      await w.check();
      expect(w.childOpen, isTrue, reason: 'seed $seed, settled: ${done.join('; ')}');
    }
    printOnFailure('$sequences sequences of $steps steps: $kinds');
    expect(kinds.length, 20, reason: 'every step was tried');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
