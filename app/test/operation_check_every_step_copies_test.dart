// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Design lane-folder-access, test 4: the root is released before and after
// every coordinated step of each operation, forwards and in its rollback. What
// was on disk then stays, nothing more is published, and once the root is
// registered again pages and attachments are together. `every_step_world.dart`
// has the rules and what they let pass.
// Templates, copies and landings; the moves, delete and Undo are in
// `operation_check_every_step_test.dart`.

@Timeout(Duration(minutes: 10)) // one run of the whole operation per release point
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/every_step_world.dart';

const _keep = keepId;
const _parent = parentId;
const _child = childId;
const _notNow = notNow;

void main() {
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
    // Named as the binder: its folder follows the title, with a move of its own.
    Future<NotedTemplate> saveBinder(World w) =>
        w.nb.saveBinderAsTemplate(source(w).path, name: 'src');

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

    for (final fails in [false, true]) {
      final name =
          'a binder from a template in the default folder${fails ? ', rolled back' : ''}';
      test(
        name,
        () => everyStep(
          Operation(
            name,
            setUp: (w) async {
              await binder(w);
              w.given = await saveBinder(w);
            },
            run: (w) {
              if (fails) failAtAttachment(3);
              return attempt(
                w,
                () => w.nb.createBinderFromTemplateInDefault(
                  w.given! as NotedTemplate,
                ),
              );
            },
            shown: (w) async {
              for (final b in w.nb.binders) {
                binderWhole(w, b.path);
              }
            },
            worked: (w) async {
              final made = Directory('${w.nb.defaultBinderFolderPath}/src');
              expect(made.existsSync(), !fails);
              expect(
                w.error,
                fails ? isA<NotebookException>() : isNull,
              );
            },
            next: (w) async {
              final b = await w.nb.createBinderFromTemplateInDefault(
                w.given! as NotedTemplate,
              );
              binderWhole(w, b.path);
            },
          ),
        ),
      );
    }
  });

  test(
    'a new binder in the default folder',
    () => everyStep(
      Operation(
        'a new binder in the default folder',
        setUp: tree,
        run: (w) => attempt(w, () => w.nb.createBinder(name: 'New')),
        // A binder is listed only once its file is there.
        shown: (w) async {
          for (final b in w.nb.binders) {
            if (!b.available) w.failed('${w.rel(b.path)} is listed: ${b.reason}');
          }
          if (w.error case final NotebookException e
              when !e.message.contains('the folder is busy. Try again.')) {
            w.failed('the error says: ${e.message}');
          }
        },
        worked: (w) async {
          expect(w.error, isNull);
          expect(w.nb.binders, hasLength(1));
        },
        next: (w) async {
          final b = await w.nb.createBinder(name: 'New');
          if (!b.available) w.failed('registered again: no new binder');
        },
      ),
    ),
  );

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

    // The copies published beside a file that is there.
    List<String> copiesBeside(World w) => [
      for (final f in Listing.of(w.pages).files.keys)
        if (f.contains('-undo-')) f,
    ];

    test(
      'the copy of a kept edit beside a spoilt page',
      () => everyStep(
        Operation(
          'recovery copy beside a file',
          setUp: (w) async {
            w.givePage(_keep, 'Keep');
            // No page of the start: its file is spoilt below, so [shown] and
            // [next] look for the kept edit instead.
            final text = w.textOf(StartPage(_parent, 'Parent', {}), order: 1);
            File('${w.pages.path}/$_parent.canvas').writeAsStringSync(text);
            await RecoveryStore(
              await Directory('${w.real}/app/recovery').create(recursive: true),
            ).write(
              folder: w.pages.path,
              page: readPage(text).insertNode(World.box('mine', 'kept edit')),
              baseText: text,
              time: DateTime.now(),
            );
          },
          // The page is spoilt as soon as the edit is in it, so the edit is
          // published beside it. After a release nothing else writes.
          run: (w) => attempt(
            w,
            () => w.open(
              hook: (point, path) async {
                if (point == 'recover-published' && !w.released) {
                  File('${w.pages.path}/$_parent.canvas')
                      .writeAsStringSync('another file');
                }
              },
            ),
          ),
          shown: (w) async {
            if (!Listing.of(w.root).files.values.any(
              (b) => String.fromCharCodes(b).contains('kept edit'),
            )) {
              w.failed('the kept edit is nowhere');
            }
          },
          worked: (w) async => expect(copiesBeside(w), hasLength(1)),
          // Once for the copy, and once for the copy to be listed.
          next: (w) async {
            await w.startAgain();
            await w.startAgain();
            final folder = w.nb.folderOfPage(_parent);
            if (folder == null ||
                !Directory(folder).listSync().whereType<File>().any(
                  (f) => f.readAsStringSync().contains('kept edit'),
                )) {
              w.failed('registered again: the kept edit is in no listed page');
            }
          },
        ),
      ),
    );

    test(
      'the exit copy of a held page beside a file',
      () => everyStep(
        Operation(
          'exit copy beside a file',
          // Kept in recovery when the copy could not be made; the file there is no page.
          mayWait: const {_parent},
          setUp: (w) async {
            await tree(w);
            final deleted = await w.nb.delete(_parent);
            File('${w.pages.path}/$_parent.canvas')
                .writeAsStringSync('another file');
            w.nb.syncHook = (point, path) async {
              if (point == 'undo-copy-before-publish') throw _notNow;
            };
            await attempt(w, () => w.nb.undoDelete(deleted));
            w.clearHooks();
            expect(w.nb.isHeldDelete(deleted), isTrue);
            expect(copiesBeside(w), isEmpty);
            w.given = deleted;
          },
          // The user stays when the copy could not be made.
          run: (w) async {
            w.nb.questioner = (question, title) async => false;
            w.result = await w.nb.prepareToExit();
          },
          worked: (w) async {
            expect(w.result, isTrue);
            expect(copiesBeside(w), hasLength(1));
          },
          next: (w) async {
            await tryTo(() => w.nb.undoDelete(w.given! as DeletedPages));
            await w.startAgain();
          },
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
