// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Design lane-folder-access, test 4: the root is released before and after
// every coordinated step of each operation, forwards and in its rollback. What
// was on disk then stays, nothing more is published, and once the root is
// registered again pages and attachments are together. `every_step_world.dart`
// has the rules and what they let pass.
// The moves, delete and Undo; the templates, copies and landings are in
// `operation_check_every_step_copies_test.dart`.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/every_step_world.dart';

const _keep = keepId;
const _parent = parentId;
const _child = childId;
const _last = lastId;
const _notNow = notNow;

void main() {
  group('moves', () {
    Future<void> move(World w) =>
        attempt(w, () => w.nb.moveToFolder(_parent, w.extra.path));

    test(
      'by rename',
      () => everyStep(
        Operation(
          'move by rename',
          setUp: tree,
          run: move,
          places: true,
          worked: (w) async => expectAt(w, w.extra, [_parent, _child]),
          next: (w) => w.checkFolders(),
        ),
      ),
    );

    test(
      'by rename, the last page fails',
      () => everyStep(
        Operation(
          'move by rename, rolled back',
          setUp: (w) => tree(w, two: true),
          run: (w) {
            var seen = 0;
            w.nb.syncHook = (point, path) async {
              if (point == 'move-before-rename' && ++seen == 3) throw _notNow;
            };
            return move(w);
          },
          places: true,
          worked: (w) async {
            expect(w.error, isA<NotebookException>());
            expectAt(w, w.pages, [_parent, _child, _last]);
          },
          next: (w) => w.checkFolders(),
        ),
      ),
    );

    Future<void> copyMove(World w) {
      Notebook.forceCopyMoveForTest = true;
      return move(w);
    }

    test(
      'by copy',
      () => everyStep(
        Operation(
          'move by copy',
          setUp: tree,
          run: copyMove,
          places: true,
          worked: (w) async {
            expect(w.error, isA<OriginalsKeptException>());
            expectAt(w, w.extra, [_parent, _child]);
          },
          next: (w) => w.checkFolders(),
        ),
      ),
    );

    test(
      'by copy, the last attachment fails',
      () => everyStep(
        Operation(
          'move by copy, rolled back',
          setUp: tree,
          run: (w) {
            failAtAttachment(3);
            return copyMove(w);
          },
          places: true,
          worked: (w) async {
            expect(w.error, isA<NotebookException>());
            expectAt(w, w.pages, [_parent, _child]);
            expect(w.extra.listSync(), isEmpty);
          },
          next: (w) => w.checkFolders(),
        ),
      ),
    );

    test(
      'Delete the original',
      () => everyStep(
        Operation(
          'Delete the original',
          setUp: (w) async {
            await tree(w);
            await copyMove(w);
            Notebook.forceCopyMoveForTest = false;
            w.given = (w.error! as OriginalsKeptException).move;
            w.error = null;
          },
          run: (w) =>
              attempt(w, () => w.nb.deleteOriginals(w.given! as CopiedMove)),
          // An original that stays keeps its attachments.
          shown: (w) async {
            for (final p in w.pagesAtStart) {
              if (!File('${w.pages.path}/${p.id}.canvas').existsSync()) {
                continue;
              }
              for (final f in w.missingIn(
                Directory('${w.pages.path}/${p.id}.assets'),
                p,
              )) {
                w.failed('the original of ${p.title} is without $f');
              }
            }
          },
          worked: (w) async => expect(w.error, isNull),
          next: (w) async {
            await tryTo(() => w.nb.deleteOriginals(w.given! as CopiedMove));
            await w.checkFolders();
            for (final id in [_parent, _child]) {
              for (final f in w.filesNamed(w.pages, id)) {
                w.failed(
                  'registered again, Delete the original chosen again: $f stays',
                );
              }
            }
          },
        ),
      ),
    );
  });

  group('delete and Undo', () {
    Future<void> delete(World w) => attempt(w, () => w.nb.delete(_parent));

    // Undo of what was deleted or is held, then the folder checks.
    Future<void> undoIt(World w) async {
      final deleted = switch ((w.error, w.result, w.given)) {
        (final PagesNotRestoredException e, _, _) => e.deleted,
        (_, final DeletedPages d, _) => d,
        (_, _, final DeletedPages d) => d,
        _ => null,
      };
      if (deleted != null) await tryTo(() => w.nb.undoDelete(deleted));
      await w.checkFolders();
    }

    for (final inPlace in [false, true]) {
      final where = inPlace
          ? 'set aside in place'
          : "set aside in the app's folder";

      test(
        'delete, $where',
        () => everyStep(
          Operation(
            'delete, $where',
            setUp: tree,
            run: (w) {
              Notebook.forceCopyMoveForTest = inPlace;
              return delete(w);
            },
            worked: (w) async {
              expect(w.result, isA<DeletedPages>());
              expect(w.nb.folderOfPage(_parent), isNull);
            },
            next: undoIt,
          ),
        ),
      );

      test(
        'delete, $where, the last page fails',
        () => everyStep(
          Operation(
            'delete rolled back, $where',
            setUp: tree,
            run: (w) {
              Notebook.forceCopyMoveForTest = inPlace;
              var seen = 0;
              w.nb.syncHook = (point, path) async {
                if (point == 'delete-before-unlink' && ++seen == 2) {
                  throw _notNow;
                }
              };
              return delete(w);
            },
            worked: (w) async {
              expect(w.error, isA<FileSystemException>());
              expectAt(w, w.pages, [_parent, _child]);
            },
            next: undoIt,
          ),
        ),
      );

      Future<void> deleted(World w) async {
        await tree(w);
        Notebook.forceCopyMoveForTest = inPlace;
        w.given = await w.nb.delete(_parent);
        Notebook.forceCopyMoveForTest = false;
      }

      Future<void> undo(World w) =>
          attempt(w, () => w.nb.undoDelete(w.given! as DeletedPages));

      test(
        'Undo, $where',
        () => everyStep(
          Operation(
            'Undo, $where',
            setUp: deleted,
            run: undo,
            worked: (w) async {
              expect(w.error, isNull);
              expectAt(w, w.pages, [_parent, _child]);
            },
            next: undoIt,
          ),
        ),
      );

      test(
        'Undo beside another file, $where',
        () => everyStep(
          Operation(
            'Undo beside another file, $where',
            setUp: (w) async {
              await deleted(w);
              File('${w.pages.path}/$_parent.canvas')
                  .writeAsStringSync('another file');
            },
            run: undo,
            worked: (w) async => expect(
              File('${w.pages.path}/$_parent.canvas').readAsStringSync(),
              'another file',
            ),
            // Beside a file that is no page, the version is listed at the next start.
            next: (w) async {
              await undoIt(w);
              await w.startAgain();
            },
          ),
        ),
      );
    }

    // A folder of deleted attachments that no delete of this session owns: its
    // page is listed, so the scan puts it back. Each page's put-back, here and in
    // the retry, is an operation of its own.
    test(
      'put back by the scan',
      () => everyStep(
        Operation(
          'put-back by the scan',
          setUp: (w) async {
            await tree(w);
            final trash = Directory(
              '${w.real}/app/deleted-attachments/aaaabbbbccccdddd',
            )..createSync(recursive: true);
            Directory('${w.pages.path}/$_parent.assets')
                .renameSync('${trash.path}/$_parent.assets');
          },
          run: (w) => attempt(w, w.nb.checkFolders),
          worked: (w) async {
            expectAt(w, w.pages, [_parent]);
            expect(
              Directory('${w.real}/app/deleted-attachments').listSync(),
              isEmpty,
            );
          },
          next: (w) => w.checkFolders(),
        ),
      ),
    );

    for (final inPlace in [false, true]) {
      final where = inPlace ? 'in place' : "in the app's folder";
      test(
        'put back by the retry, set aside $where',
        () => everyStep(
          Operation(
            'put-back by the retry, $where',
            // A refused delete, and its rollback with it.
            setUp: (w) async {
              await tree(w);
              Notebook.forceCopyMoveForTest = inPlace;
              w.nb.syncHook = (point, path) async {
                if (point == 'delete-before-unlink') {
                  unregisterCoordinator(w.real);
                }
              };
              await tryTo(() => w.nb.delete(_child));
              w.clearHooks();
              w.registerAgain();
              expect(w.nb.assetsOwedAtExit, hasLength(1));
            },
            run: (w) => attempt(w, w.nb.checkFolders),
            worked: (w) async {
              expect(w.nb.assetsOwedAtExit, isEmpty);
              expectAt(w, w.pages, [_child]);
            },
            next: (w) => w.checkFolders(),
          ),
        ),
      );
    }

    for (final (name, page, gone, inPlace) in [
      ('expiry of an in-place set-aside', _child, {_child}, true),
      (
        'expiry of the in-place set-asides of a page and its subpage',
        _parent,
        {_parent, _child},
        true,
      ),
      (
        'expiry of set-asides in deleted-attachments',
        _parent,
        {_parent, _child},
        false,
      ),
    ]) {
      test(
        name,
        () => everyStep(
          Operation(
            name,
            letGo: gone,
            setUp: (w) async {
              await tree(w);
              Notebook.forceCopyMoveForTest = inPlace;
              await w.nb.delete(page);
              Notebook.forceCopyMoveForTest = false;
            },
            run: (w) => attempt(w, w.nb.discardPendingDelete),
            worked: (w) async => expect(
              Listing.of(w.root).folders.where(
                (f) =>
                    f.contains('.deleted-') ||
                    f.startsWith('app/deleted-attachments/'),
              ),
              isEmpty,
            ),
            next: (w) async {
              for (var i = 0; i < 2; i++) {
                await w.nb.checkFile('${w.pages.path}/$_keep.canvas');
                await w.checkFolders();
              }
              for (final id in gone) {
                for (final f in w.filesNamed(w.root, id)) {
                  w.failed('registered again: $f was not expired');
                }
              }
            },
          ),
        ),
      );
    }
  });
}
