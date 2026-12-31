// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Design lane-folder-access, test 4: the root is released before and after
// every coordinated step of each operation, forwards and in its rollback. What
// was on disk then stays, nothing more is published, and once the root is
// registered again pages and attachments are together. `every_step_world.dart`
// has the rules and what they let pass.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/every_step_world.dart';

const _keep = 'aaaa000000000000';
const _parent = 'bbbb000000000000';
const _child = 'cccc000000000000';
const _last = 'dddd000000000000';

const _notNow = FileSystemException('not now');

void main() {
  // An open page that no operation touches, and a page with subpages, each with
  // attachments.
  Future<void> tree(World w, {bool two = false}) async {
    w.givePage(_keep, 'Keep', files: 1);
    w.givePage(_parent, 'Parent', files: 2, order: 1);
    w.givePage(_child, 'Child', files: 1, parent: _parent);
    if (two) w.givePage(_last, 'Last', files: 1, order: 1, parent: _parent);
    final nb = await w.open();
    await nb.addStandaloneFolder(w.extra.path);
    expect(nb.currentId, _keep);
  }

  void expectAt(World w, Directory folder, Iterable<String> ids) {
    for (final p in w.pagesAtStart.where((p) => ids.contains(p.id))) {
      expect(w.placeOf(p.id), w.rel(folder.path), reason: p.title);
      expect(
        w.missingIn(Directory('${folder.path}/${p.id}.assets'), p),
        isEmpty,
        reason: p.title,
      );
    }
  }

  // Throws at the [n]th attachment about to be published.
  void failAtAttachment(int n, [Exception error = _notNow]) {
    var seen = 0;
    attachmentBeforePublishHook = (target) async {
      if (++seen == n) throw error;
    };
  }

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

    for (final (name, page, gone) in [
      ('expiry of an in-place set-aside', _child, {_child}),
      (
        'expiry of the in-place set-asides of a page and its subpage',
        _parent,
        {_parent, _child},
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
              Notebook.forceCopyMoveForTest = true;
              await w.nb.delete(page);
              Notebook.forceCopyMoveForTest = false;
            },
            run: (w) => attempt(w, w.nb.discardPendingDelete),
            worked: (w) async => expect(
              Listing.of(w.pages).folders.where((f) => f.contains('.deleted-')),
              isEmpty,
            ),
            next: (w) async {
              for (var i = 0; i < 2; i++) {
                await w.nb.checkFile('${w.pages.path}/$_keep.canvas');
                await w.checkFolders();
              }
              for (final id in gone) {
                for (final f in w.filesNamed(w.pages, id)) {
                  w.failed('registered again: $f was not expired');
                }
              }
            },
          ),
        ),
      );
    }
  });

  group('templates', () {
    // A listed template has the attachments of each of its pages.
    Future<void> listedWhole(World w) async {
      for (final kind in TemplateKind.values) {
        for (final item in (await w.nb.listTemplates(kind)).items) {
          final t = item.template;
          for (final page in [
            if (kind == TemplateKind.page) t.page else ...t.pages,
          ]) {
            final p = w.pagesAtStart.singleWhere((p) => p.id == page.id);
            for (final f in w.missingIn(
              Directory('${w.templates.path}/${t.id}.assets/${p.id}'),
              p,
            )) {
              w.failed(
                'the template ${t.name} is listed without $f of ${p.title}',
              );
            }
          }
        }
      }
    }

    Directory source(World w) => Directory('${w.real}/src');

    // A binder of two pages with attachments.
    Future<void> binder(World w) async {
      w.givePage(_keep, 'Keep');
      w.givePage(_parent, 'Parent', files: 2, folder: source(w));
      w.givePage(_child, 'Child', files: 1, folder: source(w), parent: _parent);
      final nb = await w.open();
      await nb.addBinder(source(w).path);
    }

    Future<NotedTemplate> savePage(World w) =>
        w.nb.savePageAsTemplate(_parent, name: 'Saved');
    Future<NotedTemplate> saveBinder(World w) =>
        w.nb.saveBinderAsTemplate(source(w).path, name: 'Saved');

    test(
      'delete a template',
      () => everyStep(
        Operation(
          'delete a template',
          setUp: (w) async {
            await tree(w);
            await savePage(w);
            w.given = (await w.nb.listTemplates(TemplateKind.page))
                .items
                .single;
          },
          run: (w) =>
              attempt(w, () => w.nb.deleteTemplate(w.given! as TemplateItem)),
          shown: listedWhole,
          worked: (w) async => expect(Listing.of(w.templates).files, isEmpty),
          next: (w) async {
            final listed = (await w.nb.listTemplates(TemplateKind.page)).items;
            if (listed.isEmpty) {
              return; // its files, if any were kept, stay (said in a notice)
            }
            await w.nb.deleteTemplate(listed.single);
            for (final path in Listing.of(w.templates).files.keys) {
              w.failed('registered again, deleted again: $path stays');
            }
          },
        ),
      ),
    );

    for (final (what, setUp, save) in [
      ('a page', tree, savePage),
      ('a binder', binder, saveBinder),
    ]) {
      for (final fails in [false, true]) {
        final name = 'save $what as a template${fails ? ', rolled back' : ''}';
        test(
          name,
          () => everyStep(
            Operation(
              name,
              setUp: setUp,
              run: (w) {
                if (fails) {
                  w.nb.templatePublishedHook = (path) async => throw _notNow;
                }
                return attempt(w, () => save(w));
              },
              shown: listedWhole,
              worked: (w) async {
                if (!fails) return expect(w.error, isNull);
                expect(w.error, isA<NotebookException>());
                expect(Listing.of(w.templates).files, isEmpty);
              },
              next: (w) async {
                await save(w);
                await listedWhole(w);
              },
            ),
          ),
        );
      }
    }

    // The binder at [path] has each page with its attachments.
    void binderWhole(World w, String path) {
      for (final p in w.pagesAtStart.where((p) => p.id != _keep)) {
        final file = w.fileOf(p, Directory(path));
        if (file == null) {
          w.failed('the binder ${w.rel(path)} is without ${p.title}');
          continue;
        }
        final assets = Directory(
          file.path.replaceFirst(RegExp(r'\.canvas$'), '.assets'),
        );
        for (final f in w.missingIn(assets, p)) {
          w.failed('the binder ${w.rel(path)} has ${p.title} without $f');
        }
      }
    }

    for (final fails in [false, true]) {
      final name = 'a binder from a template${fails ? ', rolled back' : ''}';
      test(
        name,
        () => everyStep(
          Operation(
            name,
            setUp: (w) async {
              await binder(w);
              w.given = await saveBinder(w);
              await Directory('${w.real}/made').create();
            },
            run: (w) {
              if (fails) failAtAttachment(3);
              return attempt(
                w,
                () => w.nb.createBinderFromTemplate(
                  w.given! as NotedTemplate,
                  '${w.real}/made',
                  openCover: false,
                ),
              );
            },
            shown: (w) async {
              for (final b in w.nb.binders) {
                binderWhole(w, b.path);
              }
            },
            worked: (w) async {
              if (!fails) return expect(w.error, isNull);
              expect(w.error, isA<NotebookException>());
              expect(Directory('${w.real}/made').listSync(), isEmpty);
            },
            next: (w) async {
              final again = await Directory('${w.real}/again').create();
              await w.nb.createBinderFromTemplate(
                w.given! as NotedTemplate,
                again.path,
                openCover: false,
              );
              binderWhole(w, again.path);
            },
          ),
        ),
      );
    }
  });

  group('copies and landings', () {
    for (final fails in [false, true]) {
      final name = 'Save a copy${fails ? ', rolled back' : ''}';

      // A page in the picked folder has its attachments.
      void copyWhole(World w, Directory folder, {bool must = false}) {
        final p = w.pagesAtStart.singleWhere((p) => p.id == _parent);
        final file = w.fileOf(p, folder);
        if (file == null) {
          if (must) w.failed('no copy in ${w.rel(folder.path)}');
          return;
        }
        for (final f in w.missingIn(
          Directory(file.path.replaceFirst(RegExp(r'\.canvas$'), '.assets')),
          p,
        )) {
          w.failed('the copy in ${w.rel(folder.path)} is without $f');
        }
      }

      test(
        name,
        () => everyStep(
          Operation(
            name,
            setUp: (w) async {
              w.givePage(_parent, 'Parent', files: 2);
              w.given = await Directory('${w.real}/dest').create();
              await w.open(pick: () async => (w.given! as Directory).path);
            },
            run: (w) {
              if (fails) {
                failAtAttachment(
                  2,
                  StorageBusy(StorageBusyReason.coordination, const []),
                );
              }
              return attempt(w, w.nb.saveCopyElsewhere);
            },
            shown: (w) async => copyWhole(w, Directory('${w.real}/dest')),
            worked: (w) async {
              if (!fails) {
                return copyWhole(w, Directory('${w.real}/dest'), must: true);
              }
              expect(w.error, isA<NotebookException>());
              expect(Listing.of(w.given! as Directory).files, isEmpty);
            },
            next: (w) async {
              w.given = await Directory('${w.real}/dest again').create();
              await w.nb.saveCopyElsewhere();
              copyWhole(w, w.given! as Directory, must: true);
            },
          ),
        ),
      );
    }

    test(
      'kept attachments land',
      () => everyStep(
        Operation(
          'landing kept attachments',
          setUp: (w) async {
            w.givePage(_keep, 'Keep');
            w.givePage(
              _parent,
              'Parent',
              files: 2,
              named: true,
              order: 1,
              assets: Directory('${w.real}/app/recovery/$_parent.assets'),
            );
          },
          run: (w) => attempt(w, w.open),
          worked: (w) async {
            expectAt(w, w.pages, [_parent]);
            expect(
              Directory('${w.real}/app/recovery/$_parent.assets').existsSync(),
              isFalse,
            );
          },
          next: (w) => w.checkFolders(),
        ),
      ),
    );

    test(
      'a conflict copy is merged',
      () => everyStep(
        Operation(
          'conflict-copy merge',
          setUp: (w) async {
            await tree(w);
            final page = readPage(
              File('${w.pages.path}/$_parent.canvas').readAsStringSync(),
            );
            w.given = File('${w.pages.path}/$_parent-DESKTOP-1.canvas')
              ..writeAsStringSync(
                writePage(
                  page.insertNode(World.box('late', 'words of the copy')),
                ),
              );
          },
          run: (w) => attempt(w, () => w.nb.checkFile((w.given! as File).path)),
          shown: (w) async {
            if (!Listing.of(w.root).files.values.any(
              (b) => String.fromCharCodes(b).contains('words of the copy'),
            )) {
              w.failed("the copy's box is nowhere");
            }
          },
          worked: (w) async => expect((w.given! as File).existsSync(), isFalse),
          next: (w) async {
            await w.nb.checkFile((w.given! as File).path);
            await w.checkFolders();
            if ((w.given! as File).existsSync()) {
              w.failed('registered again: the copy was not merged');
            }
            if (!File('${w.pages.path}/$_parent.canvas')
                .readAsStringSync()
                .contains('words of the copy')) {
              w.failed("registered again: the copy's box is not in the page");
            }
          },
        ),
      ),
    );
  });
}
