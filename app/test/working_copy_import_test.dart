// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Importing a copy edited in another app, through the file box on a real
// notebook. Whatever happens, the original file and the edited copy survive.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_attachments/src/edited_copies.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/trouble_world.dart';
import 'support/user_move.dart';
import 'support/working_copies.dart';

void main() {
  late Directory root;
  late Directory pages;
  late Directory extra;
  late Directory rec;
  late Notebook nb;
  late List<File> opened;
  late List<String> notices;
  var asked = 0; // questions to the drive that are out

  final good = Uint8List.fromList(List.generate(300, (i) => i % 251));
  final edited = Uint8List.fromList(good)..[10] ^= 0xff;
  final big = Uint8List(embedLimitBytes + 1)..[0] = 7;
  final label = find.byKey(const ValueKey('edited-copies'));

  Notebook make({
    PageStore? store,
    Duration saveDelay = const Duration(hours: 1),
  }) {
    final made = Notebook(
      store ?? PageStore(pages),
      buildModules(),
      saveDelay: saveDelay,
      bindersFile: File('${root.path}/app/binders.json'),
      templatesDirectory: Directory('${root.path}/app/templates'),
      recoveryDirectory: rec,
      folderCheckInterval: Duration.zero,
      cacheDirectory: Directory('${root.path}/cache'),
      attachmentOpener: (f) async => opened.add(f),
      workingCopies: testCopies(root),
    );
    final gate = made.driveGateForTest, ask = gate.question;
    gate.question = (folder) {
      asked++;
      return ask(folder).whenComplete(() => asked--);
    };
    made.attachmentNotices.listen(notices.add);
    return made;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_import');
    pages = Directory('${root.path}/pages')..createSync();
    extra = Directory('${root.path}/extra')..createSync();
    rec = Directory('${root.path}/app/recovery');
    opened = [];
    notices = [];
    asked = 0;
  });

  // A question to the drive that a frame sent is answered in the time of the test, and
  // [run] can share it: it ends first, as no frame comes while [run] does.
  Future<T> real<T>(WidgetTester t, Future<T> Function() run) async {
    for (final clock = Stopwatch()..start(); asked > 0;) {
      if (clock.elapsed > const Duration(seconds: 20) * realIoScale) {
        fail('timed out waiting for the drive to answer');
      }
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await t.pump();
    }
    return (await t.runAsync(run)) as T;
  }

  // Frames and real IO in turn, until [done].
  Future<void> until(WidgetTester t, bool Function() done, String what) async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 20) * realIoScale) {
      await t.pump(const Duration(milliseconds: 50));
      if (done()) return;
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail('timed out waiting for $what; notices: $notices');
  }

  Future<void> show(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PageCanvas(
            controller: nb.current!,
            attachments: nb.attachments,
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<void> finish(WidgetTester t) async {
    attachmentBeforeCreateHook = null;
    await t.pumpWidget(const SizedBox());
    await settleNotebooks(tester: t, under: root);
    nb.dispose();
    // A look at the copies that was still under way holds a file open.
    await until(t, () {
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        return false;
      }
      return true;
    }, 'the files to be let go');
  }

  List<(BoxRecord, FileData)> files() => [
    for (final n in nb.current!.page.nodes)
      if (n is BoxRecord)
        if (nb.current!.modules.codecs.resolve(n) case LiveBox(
          data: final FileData d,
        ))
          (n, d),
  ];

  // A page with one file box, whose file was saved in another app as [edit].
  Future<void> begin(
    WidgetTester t, {
    AttachmentStorage storage = AttachmentStorage.folder,
    Uint8List? edit,
    PageStore? store,
    Directory? folder,
  }) async {
    await real(t, () async {
      // Made here: its queues must run on real time.
      nb = make(store: store);
      await nb.load();
      if (folder != null) {
        await nb.open(await nb.createPage(folderPath: folder.path));
      }
      await nb.setAttachmentStorage(nb.currentId!, storage);
      final (data, size) = (await const FileModule().createFromFile(
        IncomingFile('Notes.txt', good),
        nb.attachments!,
      ))!;
      const codec = FileCodec();
      nb.current!.insertBox(
        commitBox(
          createBox(
            codec,
            Bounds(40, 40, size.width, size.height),
            device: 'test',
          ),
          codec,
          data,
          device: 'test',
        ).withFixedHeight(true),
      );
      await nb.flush();
      final (box, file) = files().single;
      await (nb.attachments! as WorkingCopyStore).openCopy(
        copySourceOf(file.ref, box.id)!,
      );
      opened.single.writeAsBytesSync(edit ?? edited, flush: true);
    });
    await show(t);
    await until(t, () => label.evaluate().isNotEmpty, 'the edited copy');
  }

  Future<void> tapImport(WidgetTester t) async {
    await until(t, () => label.evaluate().isNotEmpty, 'the edited copy');
    await t.tap(label);
    await until(
      t,
      () => find.text('Import as new version').evaluate().isNotEmpty,
      'the list',
    );
    await t.tap(find.text('Import as new version'));
  }

  Future<void> import(WidgetTester t) async {
    await tapImport(t);
    await until(t, () => files().length == 2, 'the new box');
    await until(
      t,
      () => label.evaluate().isEmpty,
      'the imported copy to leave the list',
    );
  }

  // The page as it is after a restart.
  Future<void> restart(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await real(t, () async {
      final id = nb.currentId!;
      await nb.flush();
      nb.dispose();
      nb = make();
      await nb.load();
      await nb.open(id);
    });
    await show(t);
  }

  Future<List<CopyState>> copiesOf(WidgetTester t, (BoxRecord, FileData) f) =>
      real(t, () async {
        final found = await (nb.attachments! as WorkingCopyStore).copies(
          copySourceOf(f.$2.ref, f.$1.id)!,
        );
        return [for (final e in found) e.state];
      });

  Future<Uint8List?> bytesOf(FileData d) async =>
      d.ref.bytes ?? await nb.attachments!.read(d.ref.file!);

  // The first box, its file and the copy in the other app are untouched.
  Future<void> expectBothSurvive(WidgetTester t, [Uint8List? edit]) async {
    final first = files().first.$2;
    expect(first.ref.hash, contentHash(good));
    expect(await real(t, () => bytesOf(first)), good);
    expect(opened.single.readAsBytesSync(), edit ?? edited);
  }

  // The stored file of [d].
  File storedFile(FileData d) => root
      .listSync(recursive: true)
      .whereType<File>()
      .singleWhere((f) => f.path.endsWith(d.ref.file!));

  final says = find.descendant(of: label, matching: find.byTooltip('1 edited copy, not imported'));

  testWidgets(
    'an imported copy whose stored file is gone after a restart, or found damaged on coming back, is shown again',
    (t) async {
      await begin(t);
      await import(t);
      final file = storedFile(files().last.$2);
      file.deleteSync();
      await restart(t);
      await until(t, () => says.evaluate().isNotEmpty, 'the copy to be shown again');

      file.writeAsBytesSync(edited, flush: true);
      Future<void> comeBack() async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pump();
      }

      await comeBack();
      await until(t, () => label.evaluate().isEmpty, 'the whole file to count again');
      file.writeAsBytesSync(Uint8List.fromList(edited)..[20] ^= 0xff, flush: true);
      notices.clear();
      await comeBack();
      await until(t, () => says.evaluate().isNotEmpty, 'the copy to be shown again');
      await until(t, () => notices.isNotEmpty, 'the damage to be told');
      expect(notices.single, contains('is damaged'));
      await expectBothSurvive(t);
      await finish(t);
    },
  );

  for (final kept in [true, false]) {
    testWidgets(
      'opening a box whose file is damaged ${kept ? 'opens the good copy kept beside it' : 'without a good copy opens nothing'}; the user learns where the damaged one is',
      (t) async {
        await begin(t);
        final file = storedFile(files().single.$2);
        final bad = Uint8List.fromList(good)..[20] ^= 0xff;
        file.writeAsBytesSync(bad, flush: true);
        if (kept) File('${file.path}.kept-1').writeAsBytesSync(good, flush: true);
        notices.clear();
        final name = find.byKey(const ValueKey('file-box-name'));
        await t.tap(name);
        await t.pump(const Duration(milliseconds: 100));
        await t.tap(name);
        await until(
          t,
          () => kept ? opened.length == 2 : notices.any((n) => n.contains("can't be opened")),
          'the file to be opened, or refused',
        );
        final aside = '${file.uri.pathSegments.last}.damaged-${contentHash(bad).substring(0, 12)}';
        if (kept) expect(opened.last.readAsBytesSync(), good);
        if (!kept) expect(opened, hasLength(1));
        // The last notice is the one that stays on the screen.
        expect(notices.last, allOf(contains(aside), isNot(contains('Try again'))));
        expect(File('${file.parent.path}/$aside').readAsBytesSync(), bad);
        await finish(t);
      },
    );
  }

  Future<void> doubleTap(WidgetTester t) async {
    final name = find.byKey(const ValueKey('file-box-name'));
    await t.tap(name);
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(name);
  }

  testWidgets('a damaged copy of before is not named once the file was good again', (t) async {
    await begin(t);
    final file = storedFile(files().single.$2);
    Future<void> refused() async {
      notices.clear();
      await doubleTap(t);
      await until(t, () => notices.any((n) => n.contains("can't be opened")), 'the file to be refused');
    }

    file.writeAsBytesSync(Uint8List.fromList(good)..[20] ^= 0xff, flush: true);
    await refused();
    expect(notices.last, contains('.damaged-'));
    file.writeAsBytesSync(good, flush: true);
    await doubleTap(t);
    await until(t, () => opened.length == 2, 'the file to be opened');
    file.deleteSync();
    await refused();
    expect(notices.last, allOf(contains('damaged'), isNot(contains('.damaged-'))));
    await finish(t);
  });

  for (final now in ['moved aside', 'moved aside in the recovery folder', 'kept aside before', 'gone']) {
    testWidgets(
      'an older damaged copy with a later time is not named when the damaged file is $now',
      (t) async {
        await begin(t);
        final file = storedFile(files().single.$2);
        String aside(Uint8List bytes) =>
            '${file.uri.pathSegments.last}.damaged-${contentHash(bytes).substring(0, 12)}';
        final older = Uint8List.fromList(good)..[30] ^= 0xff;
        final bad = Uint8List.fromList(good)..[20] ^= 0xff;
        File('${file.parent.path}/${aside(older)}')
          ..writeAsBytesSync(older, flush: true)
          ..setLastModifiedSync(DateTime.now().add(const Duration(days: 1)));
        if (now == 'kept aside before') File('${file.parent.path}/${aside(bad)}').writeAsBytesSync(bad, flush: true);
        final recovery = now.endsWith('recovery folder');
        now == 'gone' || recovery ? file.deleteSync() : file.writeAsBytesSync(bad, flush: true);
        if (recovery) {
          final dir = nb.attachments!.recoveryFolder!..createSync(recursive: true);
          File('${dir.path}/${file.uri.pathSegments.last}').writeAsBytesSync(bad, flush: true);
        }
        notices.clear();
        await doubleTap(t);
        await until(t, () => notices.any((n) => n.contains("can't be opened")), 'the file to be refused');
        expect(notices.last, isNot(contains(aside(older))));
        expect(
          notices.last,
          now == 'gone'
              ? isNot(contains('.damaged-'))
              : contains('"${aside(bad)}" in the ${recovery ? 'recovery' : "page's"} folder'),
        );
        expect(File('${file.parent.path}/${aside(older)}').readAsBytesSync(), older);
        await finish(t);
      },
    );
  }

  for (final storage in AttachmentStorage.values) {
    testWidgets(
      'import with ${storage.name} storage: a new box, undone and redone in one step, there after a restart',
      (t) async {
        await begin(t, storage: storage);
        await import(t);
        final second = files().last.$2;
        expect(second.ref.isEmbedded, storage == AttachmentStorage.embedded);
        expect(second.ref.hash, contentHash(edited));
        expect(second.ref.name, 'Notes.txt');
        expect(await real(t, () => bytesOf(second)), edited);
        await expectBothSurvive(t);

        // Undone, the copy waits again; it is not lost with the box.
        nb.current!.undo();
        expect(files(), hasLength(1));
        await until(
          t,
          () => label.evaluate().isNotEmpty,
          'the copy to wait again',
        );
        await expectBothSurvive(t);
        nb.current!.redo();
        await until(
          t,
          () => label.evaluate().isEmpty,
          'the copy to be imported again',
        );
        expect(await real(t, () => bytesOf(files().last.$2)), edited);

        await t.pumpWidget(const SizedBox());
        await real(t, () async {
          final id = nb.currentId!;
          await nb.flush();
          nb.dispose();
          nb = make();
          await nb.load();
          await nb.open(id);
        });
        expect(files(), hasLength(2));
        expect(await real(t, () => bytesOf(files().last.$2)), edited);
        await expectBothSurvive(t);
        await show(t);
        for (var i = 0; i < 40; i++) {
          await t.pump(const Duration(milliseconds: 50));
          await t.runAsync(
            // no-fixed-wait: a negative check, the label must stay away.
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(label, findsNothing);
        await finish(t);
      },
    );
  }

  testWidgets(
    'a copy edited before a restart is listed after it and can be imported',
    (t) async {
      await begin(t);
      await t.pumpWidget(const SizedBox());
      await real(t, () async {
        final id = nb.currentId!;
        await nb.flush();
        nb.dispose();
        nb = make();
        await nb.load();
        await nb.open(id);
      });
      await show(t);
      await import(t);
      await expectBothSurvive(t);
      await finish(t);
    },
  );

  testWidgets(
    'an import changes nothing but the page it adds a box to, in one undo step',
    (t) async {
      await begin(t);
      final original = files().single.$1.toRaw().text;
      final stored = File(
        '${pages.path}/${nb.currentId}.assets/${contentHash(good)}.txt',
      );
      final copy = opened.single;
      final time = copy.lastModifiedSync();
      await import(t);
      expect(files().first.$1.toRaw().text, original, reason: 'the original box');
      expect(stored.readAsBytesSync(), good, reason: 'the original file');
      expect(copy.existsSync(), isTrue, reason: 'the working copy stays');
      expect(copy.readAsBytesSync(), edited);
      expect(copy.lastModifiedSync(), time);

      nb.current!.undo();
      expect(
        [for (final (box, _) in files()) box.toRaw().text],
        [original],
        reason: 'one undo step takes the whole import back',
      );
      nb.current!.redo();
      expect(files(), hasLength(2));

      // The other app may save the copy again: a later edit, not lost.
      final later = Uint8List.fromList(edited)..[20] ^= 0xff;
      copy.writeAsBytesSync(later, flush: true);
      await show(t);
      await until(t, () => label.evaluate().isNotEmpty, 'the later edit');
      expect(await real(t, () => bytesOf(files().last.$2)), edited);
      await expectBothSurvive(t, later);
      await finish(t);
    },
  );

  for (final restarted in [false, true]) {
    testWidgets(
      'an edit is listed and imported after the file is renamed${restarted ? ' and Noted restarts' : ''}',
      (t) async {
        await begin(t);
        final (box, file) = files().single;
        final ref = file.ref;
        nb.current!.commit(
          box.id,
          file.copyWith(
            ref: AttachmentRef(
              name: 'Report.txt',
              size: ref.size,
              hash: ref.hash,
              file: ref.file,
            ),
          ),
        );
        if (restarted) {
          await restart(t);
        } else {
          await show(t);
        }
        expect(files().single.$2.ref.name, 'Report.txt');
        await until(t, () => label.evaluate().isNotEmpty, 'the edited copy');
        await t.tap(label);
        await until(
          t,
          () => find.text('Import as new version').evaluate().isNotEmpty,
          'the list',
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('edited-copies-dialog')),
            matching: find.text('Notes.txt'),
          ),
          findsOneWidget,
        );
        await t.tap(find.text('Import as new version'));
        await until(t, () => files().length == 2, 'the new box');
        expect(files().last.$2.ref.name, 'Notes.txt');
        expect(await real(t, () => bytesOf(files().last.$2)), edited);
        await expectBothSurvive(t);
        await finish(t);
      },
    );
  }

  testWidgets(
    'deleting the box keeps the working copy, and undo shows the edit again',
    (t) async {
      await begin(t);
      nb.current!.delete(files().single.$1.id);
      await until(t, () => label.evaluate().isEmpty, 'the box to go');
      await real(t, () => nb.flush());
      expect(opened.single.readAsBytesSync(), edited);
      nb.current!.undo();
      await until(t, () => label.evaluate().isNotEmpty, 'the edited copy');
      await import(t);
      await expectBothSurvive(t);
      await finish(t);
    },
  );

  testWidgets(
    'deleting the page keeps the working copy, and undo shows the edit again',
    (t) async {
      await begin(t);
      final id = nb.currentId!;
      await t.pumpWidget(const SizedBox());
      final deleted = await real(t, () => nb.delete(id));
      expect(nb.currentId, isNot(id));
      expect(opened.single.readAsBytesSync(), edited);
      await real(t, () async {
        await nb.undoDelete(deleted);
        await nb.open(id);
      });
      expect(opened.single.readAsBytesSync(), edited);
      await show(t);
      await import(t);
      await expectBothSurvive(t);
      await finish(t);
    },
  );

  // A copied box, however it was made, with what it takes to show it.
  final copiedBoxes = <String, Future<void> Function(WidgetTester t, BoxRecord box)>{
    'a duplicate of the box': (t, box) async {
      nb.current!.insertBox(
        BoxRecord.unsealedCopy(box, newId: newId())
            .withBounds(const Bounds(40, 300, 280, 64)),
      );
    },
    'a copy of the box on another page': (t, box) async {
      await real(t, () async => nb.open(await nb.createPage()));
      nb.current!.insertBox(BoxRecord.unsealedCopy(box, newId: newId()));
    },
    'a page made from a template': (t, box) async {
      await real(t, () async {
        final made = await nb.savePageAsTemplate(nb.currentId!, name: 'File');
        await nb.createPageFromTemplate(made);
      });
    },
  };
  for (final MapEntry(key: what, value: copy) in copiedBoxes.entries) {
    testWidgets('$what starts with no copies; the edit stays with the original', (t) async {
      // Embedded, so a copied box has its file on any page.
      await begin(t, storage: AttachmentStorage.embedded);
      final id = nb.currentId!;
      final (box, file) = files().single;
      await t.pumpWidget(const SizedBox());
      await copy(t, box);
      final (_, copied) = files().last;
      expect(copied.ref.hash, file.ref.hash);
      expect(await copiesOf(t, files().last), isEmpty);
      final samePage = nb.currentId == id;
      await show(t);
      if (samePage) {
        await until(t, () => label.evaluate().isNotEmpty, 'the edited copy');
      }
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(
          // no-fixed-wait: a negative check, no label may appear.
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(label, samePage ? findsOneWidget : findsNothing);

      await t.pumpWidget(const SizedBox());
      if (!samePage) await real(t, () => nb.open(id));
      expect(files().first.$1.id, box.id);
      expect(await copiesOf(t, files().first), [CopyState.edited]);
      await show(t);
      await until(t, () => label.evaluate().isNotEmpty, 'the edited copy');
      await expectBothSurvive(t);
      await finish(t);
    });
  }
  testWidgets('importing again after an undo reuses the stored file', (
    t,
  ) async {
    await begin(t);
    await import(t);
    nb.current!.undo();
    await import(t);
    final folder = Directory('${pages.path}/${nb.currentId}.assets');
    expect(folder.listSync().map((e) => e.uri.pathSegments.last).toSet(), {
      '${contentHash(good)}.txt',
      '${contentHash(edited)}.txt',
    });
    await expectBothSurvive(t);
    await finish(t);
  });

  testWidgets(
    'an edit too large to embed goes to the folder of an embedding page',
    (t) async {
      await begin(t, storage: AttachmentStorage.embedded, edit: big);
      await import(t);
      final second = files().last.$2;
      expect(second.ref.isEmbedded, isFalse);
      expect(
        File('${pages.path}/${nb.currentId}.assets/${second.ref.file}')
            .readAsBytesSync(),
        big,
      );
      expect(files().first.$2.ref.isEmbedded, isTrue);
      await expectBothSurvive(t, big);
      await finish(t);
    },
  );

  testWidgets(
    'the bytes checked are the bytes stored: a save during the import is a later edit',
    (t) async {
      final later = Uint8List.fromList(edited)..[20] ^= 0xff;
      await begin(t);
      attachmentBeforeCreateHook = (path) {
        if (path.contains('.assets')) {
          opened.single.writeAsBytesSync(later, flush: true);
        }
      };
      await tapImport(t);
      await until(t, () => files().length == 2, 'the new box');
      attachmentBeforeCreateHook = null;
      expect(opened.single.readAsBytesSync(), later, reason: 'the hook ran');
      expect(await real(t, () => bytesOf(files().last.$2)), edited);
      await until(t, () => label.evaluate().isNotEmpty, 'the later edit');
      await expectBothSurvive(t, later);
      await finish(t);
    },
  );

  testWidgets('a copy saved again after it was listed is not imported', (
    t,
  ) async {
    final later = Uint8List.fromList(edited)..[20] ^= 0xff;
    await begin(t);
    await t.tap(label);
    await until(
      t,
      () => find.text('Import as new version').evaluate().isNotEmpty,
      'the list',
    );
    opened.single.writeAsBytesSync(later, flush: true);
    await t.tap(find.text('Import as new version'));
    await until(
      t,
      () => notices.contains(importCopyChangedNotice),
      'the notice',
    );
    expect(files(), hasLength(1));
    await expectBothSurvive(t, later);
    await finish(t);
  });

  testWidgets('a busy page folder: nothing is added, and a later try works', (
    t,
  ) async {
    await begin(t);
    attachmentBeforeCreateHook = (path) {
      if (path.contains('.assets')) {
        throw StorageBusy(StorageBusyReason.coordination, [path]);
      }
    };
    await tapImport(t);
    await until(
      t,
      () => notices.contains(importCopyFailedNotice),
      'the notice',
    );
    expect(files(), hasLength(1));
    expect(nb.current!.page.nodes, hasLength(1));
    await expectBothSurvive(t);
    attachmentBeforeCreateHook = null;
    await import(t);
    await expectBothSurvive(t);
    await finish(t);
  });

  testWidgets(
    'a page folder that is away: the version waits in recovery and lands with the page',
    (t) async {
      await begin(t, folder: extra);
      final id = nb.currentId!;
      final away = Directory('${root.path}/extra-away');
      await real(t, () => userMove(extra, away.path));
      await tapImport(t);
      await until(t, () => files().length == 2, 'the new box');
      final stored = files().last.$2.ref.file!;
      expect(File('${rec.path}/$id.assets/$stored').readAsBytesSync(), edited);
      expect(
        File('${away.path}/$id.assets/${contentHash(good)}.txt')
            .readAsBytesSync(),
        good,
      );
      expect(opened.single.readAsBytesSync(), edited);
      await real(t, () async {
        await nb.checkFolders();
        await userMove(away, extra.path);
        await nb.checkFolders();
      });
      expect(
        File('${extra.path}/$id.assets/$stored').readAsBytesSync(),
        edited,
      );
      await expectBothSurvive(t);
      await finish(t);
    },
  );

  testWidgets('a failed save: the import waits in recovery and lands after a restart', (
    t,
  ) async {
    final store = FailStore(pages);
    await begin(t, store: store);
    store.failWith = accessDenied();
    await import(t);
    await real(t, () => nb.flush().catchError((Object _) {}));
    expect(store.attempts, greaterThan(0));
    expect(files(), hasLength(2));
    await expectBothSurvive(t);
    await t.pumpWidget(const SizedBox());
    await real(t, () async {
      final id = nb.currentId!;
      nb.dispose();
      nb = make();
      await nb.load();
      await nb.open(id);
    });
    expect(files(), hasLength(2));
    expect(await real(t, () => bytesOf(files().last.$2)), edited);
    await expectBothSurvive(t);    final saved = File('${pages.path}/${nb.currentId}.canvas');
    expect(saved.readAsStringSync(), contains(contentHash(edited)));
    expect(saved.readAsStringSync(), contains(contentHash(good)));
    await finish(t);
  });
}
