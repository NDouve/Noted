// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless, debugUnmarkDataless;
import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';

void main() {
  late Directory root;
  late Directory pages;
  late Notebook nb;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_ai');
    pages = await Directory('${root.path}/pages').create();
    nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders.json'),
    );
    await nb.load();
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  });

  test('Guarded by default; a top-level page may choose any value; lower pages only tighten', () async {
    final a = nb.currentId!;
    final sub = await nb.createPage(parentId: a);
    final subsub = await nb.createPage(parentId: sub);
    expect(nb.aiAccessFor(a), const EffectiveAiAccess(AiAccess.guarded, ConfigSource.appDefault));
    expect(nb.allowedOwnAiAccessFor(a), AiAccess.values, reason: 'the top of its own chain');

    await nb.setAiAccess(a, AiAccess.open);
    expect(nb.aiAccessFor(a), const EffectiveAiAccess(AiAccess.open, ConfigSource.own));
    expect(nb.aiAccessFor(sub), EffectiveAiAccess(AiAccess.open, ConfigSource.page(a)));
    expect(nb.aiAccessFor(subsub).value, AiAccess.open);
    expect(nb.ownAiAccess(sub), isNull);
    expect(nb.inheritedAiAccessFor(sub).value, AiAccess.open);
    expect(nb.allowedOwnAiAccessFor(sub), AiAccess.values);

    await nb.setAiAccess(sub, AiAccess.privileged);
    expect(nb.aiAccessFor(sub), const EffectiveAiAccess(AiAccess.privileged, ConfigSource.own));
    expect(nb.aiAccessFor(subsub), EffectiveAiAccess(AiAccess.privileged, ConfigSource.page(sub)));
    expect(nb.allowedOwnAiAccessFor(subsub), [AiAccess.privileged, AiAccess.guarded]);

    // A looser own value than the parent's is ignored.
    await nb.setAiAccess(subsub, AiAccess.open);
    expect(nb.aiAccessFor(subsub).value, AiAccess.privileged);
    await nb.setAiAccess(subsub, AiAccess.guarded);
    expect(nb.aiAccessFor(subsub).value, AiAccess.guarded);
    await nb.setAiAccess(sub, null);
    expect(nb.aiAccessFor(sub).value, AiAccess.open);
    await nb.flush();

    expect(File('${pages.path}/$a.canvas').readAsStringSync(), contains('"ai":"open"'));
    expect(readPage(File('${pages.path}/$a.canvas').readAsStringSync()).meta.aiAccess, AiAccess.open);
    expect(readPage(File('${pages.path}/$sub.canvas').readAsStringSync()).meta.rawAiAccess, isNull);
  });

  test('a binder sets it for its pages, which may only tighten', () async {
    final binder = await nb.addBinder((await Directory('${root.path}/B').create()).path);
    final p = await nb.createPage(binderPath: binder.path);
    expect(nb.aiAccessFor(p), const EffectiveAiAccess(AiAccess.guarded, ConfigSource.appDefault));
    expect(nb.allowedOwnAiAccessFor(p), [AiAccess.guarded]);
    await nb.setBinderAiAccess(binder.path, AiAccess.privileged);
    expect(nb.aiAccessFor(p), const EffectiveAiAccess(AiAccess.privileged, ConfigSource.binder));
    expect(nb.allowedOwnAiAccessFor(p), [AiAccess.privileged, AiAccess.guarded]);
    await nb.setAiAccess(p, AiAccess.open);
    expect(nb.aiAccessFor(p).value, AiAccess.privileged, reason: 'a page cannot loosen its binder');
    expect(File('${root.path}/B/$binderFileName').readAsStringSync(), contains('"ai":"privileged"'));
    await nb.setBinderAiAccess(binder.path, null);
    expect(nb.aiAccessFor(p).value, AiAccess.guarded);
    expect(File('${root.path}/B/$binderFileName').readAsStringSync(), isNot(contains('"ai"')));
  });

  test('legacy and unknown stored values read as before and are kept as written', () async {
    final a = nb.currentId!;
    await nb.flush();
    final f = File('${pages.path}/$a.canvas');
    final plain = f.readAsStringSync();
    Future<Notebook> reopen(String value) async {
      f.writeAsStringSync(plain.replaceFirst('"pageId"', '"ai":"$value","pageId"'));
      final n = Notebook(PageStore(pages), buildModules(), saveDelay: Duration.zero);
      await n.load();
      return n;
    }

    for (final (stored, expected) in [
      ('page', AiAccess.open),
      ('off', AiAccess.guarded),
      ('box', AiAccess.guarded),
      ('everything', AiAccess.guarded),
    ]) {
      final n = await reopen(stored);
      expect(n.aiAccessFor(a).value, expected, reason: stored);
      await n.rename(a, 'Renamed $stored');
      await n.flush();
      n.dispose();
      expect(f.readAsStringSync(), contains('"ai":"$stored"'), reason: 'kept as written');
    }
  });

  test('the allowed own values and what is inherited', () async {
    final a = nb.currentId!;
    final sub = await nb.createPage(parentId: a);
    await nb.setAiAccess(a, AiAccess.privileged);
    expect(nb.inheritedAiAccessFor(sub).value, AiAccess.privileged);
    expect(nb.ownAiAccess(sub), isNull);
    expect(nb.allowedOwnAiAccessFor(sub), [AiAccess.privileged, AiAccess.guarded], reason: 'looser: not offered');
    await nb.setAiAccess(sub, AiAccess.guarded);
    expect(nb.ownAiAccess(sub), AiAccess.guarded);
    expect(nb.inheritedAiAccessFor(a).value, AiAccess.guarded, reason: 'nothing above a top-level page');
    expect(nb.allowedOwnAiAccessFor(a), AiAccess.values, reason: 'a top-level page may choose any');

    final binder = await nb.addBinder((await Directory('${root.path}/C').create()).path);
    expect(nb.binderAiAccess(binder.path), isNull, reason: 'the app default, Guarded');
    await nb.setBinderAiAccess(binder.path, AiAccess.open);
    expect(nb.binders.single.binder!.aiAccess, AiAccess.open);
  });

  // Run 2026-12-22-01, task 1: a page refused for a field that is there twice
  // still holds the pages under it.
  group('under a page with a field twice', () {
    // Open binder > [parent] (Guarded, images off) > child (Open) > grandchild.
    late String binder;
    late String parent;
    late String child;
    late String grandchild;
    late File file;

    setUp(() async {
      final b = await nb.addBinder((await Directory('${root.path}/B').create()).path);
      binder = b.path;
      await nb.setBinderAiAccess(binder, AiAccess.open);
      parent = await nb.createPage(binderPath: binder);
      child = await nb.createPage(parentId: parent);
      grandchild = await nb.createPage(parentId: child);
      await nb.setBoxType(parent, 'noted.image', false);
      await nb.setAiAccess(parent, AiAccess.guarded);
      await nb.setAiAccess(child, AiAccess.open);
      await nb.open(grandchild);
      await nb.flush();
      file = Directory(binder).listSync(recursive: true).whereType<File>().singleWhere((f) => f.path.endsWith('$parent.canvas'));
    });

    void expectHeld({bool types = true}) {
      for (final id in [child, grandchild]) {
        expect(nb.aiAccessFor(id).value, AiAccess.guarded, reason: id);
        expect(nb.shownAiAccessFor(id).value, AiAccess.guarded, reason: id);
        if (types) expect(nb.disallowedBoxTypesFor(id), contains('noted.image'), reason: id);
      }
    }

    Future<void> reload() async {
      nb.dispose();
      nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
      );
      await nb.load();
    }

    test('changed while listed, and after a restart', () async {
      expectHeld();
      addPageField(file, '"nodes":[]');
      await nb.checkFile(file.path);
      expectHeld();
      await reload();
      expectHeld();
    });

    test('open when its file changes', () async {
      await nb.open(parent);
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      expect(nb.aiAccessFor(child).value, AiAccess.open);
      addPageField(file, '"nodes":[]');
      await nb.checkFile(file.path);
      expectHeld();
    });

    test('a loose second header does not loosen: the strictest reading counts', () async {
      addPageField(file, '"noted":{"format":1,"pageId":"$parent","title":"P","order":0,"ai":"open"}');
      await reload();
      expectHeld();
    });

    test('no header reads: Guarded, the box types as under any unreadable page', () async {
      file.writeAsStringSync('{"nodes":[],"edges":[],"noted":{"format":1},"noted":{"format":1}}');
      await reload();
      expectHeld(types: false);
      expect(nb.disallowedBoxTypesFor(child), isNot(contains('noted.image')));
    });

    test('an open parent turns Guarded, and is itself again when the file reads', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      final text = file.readAsStringSync();
      expect(nb.aiAccessFor(child).value, AiAccess.open);
      addPageField(file, '"nodes":[]');
      await nb.checkFile(file.path);
      expectHeld();
      file.writeAsStringSync(text);
      await nb.checkFile(file.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
      expect(nb.aiAccessFor(grandchild).value, AiAccess.open);
    });

    // Discovery 2026-12-22, R-6: only the page's own file lets go.
    test('another file with the open parent\'s id: still held, until the parent\'s own file reads', () async {
      await nb.open(parent);
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      final text = file.readAsStringSync();
      addPageField(file, '"nodes":[]');
      await nb.checkFile(file.path);
      expectHeld();
      final other = File('${file.parent.path}/other.canvas')..writeAsStringSync(text);
      await nb.checkFile(other.path);
      expectHeld();
      await nb.open(grandchild);
      await nb.checkFile(other.path);
      expectHeld();
      other.deleteSync();
      await nb.checkFile(other.path);
      expectHeld();
      file.writeAsStringSync(text);
      await nb.checkFile(file.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
    });

    test('its file is then damaged another way: still held, listed or open', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      final text = file.readAsStringSync();
      for (final open in [false, true]) {
        file.writeAsStringSync(text);
        await nb.checkFile(file.path);
        if (open) await nb.open(parent);
        expect(nb.aiAccessFor(child).value, AiAccess.open);
        addPageField(file, '"nodes":[]');
        await nb.checkFile(file.path);
        expectHeld();
        file.writeAsStringSync('not a page');
        await nb.checkFile(file.path);
        expectHeld();
      }
      file.writeAsStringSync(text);
      await nb.checkFile(file.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
    });

    test('its file goes and another file holds the page: the page is that file', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      final text = file.readAsStringSync();
      addPageField(file, '"nodes":[]');
      await nb.checkFile(file.path);
      expectHeld();
      file.deleteSync();
      await nb.checkFile(file.path);
      final other = File('${file.parent.path}/other.canvas')..writeAsStringSync(text);
      await nb.checkFile(other.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
    });

    // Discovery 2026-12-22, R-11: a page above that can't be read, whatever the reason.
    test('a parent that is not a page: Guarded, listed, open and after a restart', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      final text = file.readAsStringSync();
      expect(nb.aiAccessFor(child).value, AiAccess.open);
      file.writeAsStringSync('not a page');
      await nb.checkFile(file.path);
      expectHeld(types: false);
      expect(nb.inheritedAiAccessFor(child), const EffectiveAiAccess(AiAccess.guarded, ConfigSource.appDefault));
      expect(nb.allowedOwnAiAccessFor(child), [AiAccess.guarded]);
      await reload();
      expectHeld(types: false);
      file.writeAsStringSync(text);
      await nb.checkFile(file.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
      await nb.open(parent);
      file.writeAsStringSync('not a page');
      await nb.checkFile(file.path);
      expectHeld(types: false);
      expect(nb.aiAccessFor(parent).value, AiAccess.open, reason: 'the page itself keeps its header');
      await nb.open(grandchild);
      expectHeld(types: false);
      file.writeAsStringSync(text);
      await nb.checkFolders();
      await nb.checkFile(file.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
    });

    test('a parent whose file is gone: Guarded, now and after a restart', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      file.deleteSync();
      await nb.checkFile(file.path);
      expectHeld(types: false);
      await reload();
      expectHeld(types: false);
    });

    test('a parent above itself: Guarded', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      final p = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(p.withMeta(p.meta.withParent(grandchild))));
      await reload();
      expectHeld(types: false);
    });

    for (final isOpen in [false, true]) {
      test('a parent that is not downloaded, ${isOpen ? 'open' : 'listed'}: Guarded until it is', () async {
        await nb.setAiAccess(parent, AiAccess.open);
        await nb.flush();
        if (isOpen) await nb.open(parent);
        addTearDown(() => debugDatalessPaths = null);
        debugMarkDataless(file.path);
        await nb.checkFile(file.path);
        expectHeld(types: false);
        expect(nb.aiAccessFor(parent).value, AiAccess.open);
        await nb.checkFolders();
        expectHeld(types: false);
        debugUnmarkDataless(file.path);
        await nb.checkFile(file.path);
        expect(nb.aiAccessFor(child).value, AiAccess.open);
        expect(nb.aiAccessFor(grandchild).value, AiAccess.open);
      });
    }

    for (final (what, error) in <(String, Object)>[
      ('a file error', const FileSystemException('held')),
      ('another error', StateError('held')),
    ]) {
      test('a listed parent whose read fails with $what: Guarded, and the folder check reads it again', () async {
        await nb.setAiAccess(parent, AiAccess.open);
        await nb.flush();
        file.writeAsStringSync('${file.readAsStringSync()}\n');
        nb.syncHook = (point, path) async {
          if (point == 'check-read' && path.endsWith('$parent.canvas')) throw error;
        };
        try {
          await nb.checkFile(file.path);
        } on StateError {
          // Passed on, as before.
        }
        expectHeld(types: false);
        nb.syncHook = null;
        await nb.checkFolders();
        expect(nb.aiAccessFor(child).value, AiAccess.open);
      });
    }

    test('a listed parent whose file is not text: Guarded until it reads', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      final text = file.readAsStringSync();
      file.writeAsBytesSync([0xC3, 0x28, 0xFF]);
      await nb.checkFile(file.path);
      expectHeld(types: false);
      file.writeAsStringSync(text);
      await nb.checkFile(file.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
    });

    // Codex discovery of T1, R-1 and R-2: a parent that can't be read holds its
    // children until its new header is taken in, and at no notify before that.
    group('held until the new header is taken in', () {
      late String text;
      // What a listener saw of the child since [watch].
      late List<AiAccess> seen;

      setUp(() async {
        await nb.setAiAccess(parent, AiAccess.open);
        await nb.flush();
        text = file.readAsStringSync();
        expect(nb.aiAccessFor(child).value, AiAccess.open);
        seen = [];
      });

      void watch() => nb.addListener(() => seen.add(nb.aiAccessFor(child).value));

      // The page file with its AI access Guarded.
      String guarded() {
        final p = readPage(text);
        return writePage(p.withMeta(p.meta.withAiAccess(AiAccess.guarded)));
      }

      test('open, its file gone: Guarded, told to the listeners, until it is saved again', () async {
        await nb.open(parent);
        watch();
        file.deleteSync();
        await nb.checkFile(file.path);
        expectHeld(types: false);
        expect(seen, [AiAccess.guarded]);
        expect(nb.aiAccessFor(parent).value, AiAccess.open, reason: 'the page itself keeps its header');
        await nb.checkFolders();
        expectHeld(types: false);
        await nb.rename(parent, 'Again');
        await nb.flush();
        expect(file.existsSync(), isTrue);
        expect(nb.aiAccessFor(child).value, AiAccess.open);
      });

      test('open, its file gone and back', () async {
        await nb.open(parent);
        file.deleteSync();
        await nb.checkFile(file.path);
        expectHeld(types: false);
        file.writeAsStringSync(text);
        await nb.checkFile(file.path);
        expect(nb.aiAccessFor(child).value, AiAccess.open);
      });

      // Its file is the page's again: gone once more after the page is closed, it holds the child.
      Future<void> goneAgainWhenClosed() async {
        expect(nb.aiAccessFor(child).value, AiAccess.open);
        expect(nb.registeredPathForTest(parent), endsWith('$parent.canvas'));
        await nb.open(grandchild);
        expect(nb.aiAccessFor(child).value, AiAccess.open);
        file.deleteSync();
        await nb.checkFile(file.path);
        expectHeld(types: false);
      }

      for (final (what, back) in <(String, Future<void> Function())>[
        ('and back', () async {
          file.writeAsStringSync(text);
          await nb.checkFile(file.path);
        }),
        ('then not a page, then back', () async {
          file.writeAsStringSync('not a page');
          await nb.checkFile(file.path);
          expect(nb.current!.readOnly, isTrue);
          file.writeAsStringSync(text);
          await nb.checkFile(file.path);
        }),
        ('then back when a save looks at it', () async {
          file.writeAsStringSync(text);
          await nb.rename(parent, 'Again');
          await nb.flush();
        }),
        ('then closed, back and opened before its event', () async {
          await nb.open(grandchild);
          file.writeAsStringSync(text);
          await nb.open(parent);
        }),
        ('then back with a conflict copy, merged before its event', () async {
          file.writeAsStringSync(text);
          final copy = File('${file.parent.path}/$parent-conflict-0123abcd.canvas')..writeAsStringSync(text);
          await nb.checkFile(copy.path);
          await nb.checkFile(file.path);
          expect(copy.existsSync(), isFalse, reason: 'merged');
        }),
      ]) {
        test('open, its file gone, $what: gone again once closed, it holds', () async {
          await nb.open(parent);
          file.deleteSync();
          await nb.checkFile(file.path);
          expectHeld(types: false);
          await back();
          await goneAgainWhenClosed();
        });
      }

      test('open, its file gone, then another file holds the page: held until its own is back', () async {
        await nb.open(parent);
        file.deleteSync();
        await nb.checkFile(file.path);
        watch();
        final other = File('${file.parent.path}/other.canvas')..writeAsStringSync(text);
        await nb.checkFile(other.path);
        expectHeld(types: false);
        await nb.open(grandchild);
        other.deleteSync();
        await nb.checkFile(other.path);
        expectHeld(types: false);
        expect(seen, everyElement(AiAccess.guarded));
        file.writeAsStringSync(text);
        await nb.checkFile(file.path);
        expect(nb.aiAccessFor(child).value, AiAccess.open);
      });

      test('open, its file gone, then another page is opened: still held', () async {
        await nb.open(parent);
        file.deleteSync();
        await nb.checkFile(file.path);
        await nb.open(grandchild);
        expect(nb.currentId, grandchild);
        expectHeld(types: false);
        await nb.checkFolders();
        expectHeld(types: false);
      });

      test('open, its file gone, then there and not a page, then closed: still held', () async {
        await nb.open(parent);
        file.deleteSync();
        await nb.checkFile(file.path);
        file.writeAsStringSync('not a page');
        await nb.checkFile(file.path);
        expect(nb.current!.readOnly, isTrue);
        await nb.open(grandchild);
        expectHeld(types: false);
      });

      test('open and blocked, then its file gone: held at every notify until it is saved again', () async {
        await nb.open(parent);
        file.writeAsStringSync('not a page');
        await nb.checkFile(file.path);
        expectHeld(types: false);
        watch();
        nb.syncHook = (point, path) async => seen.add(nb.aiAccessFor(child).value);
        file.deleteSync();
        await nb.checkFile(file.path);
        expect(nb.current!.readOnly, isFalse, reason: 'the page can be edited again, as before');
        final before = seen.toList();
        nb.syncHook = null;
        await nb.flush();
        expect(before, isNotEmpty);
        expect(before, everyElement(AiAccess.guarded));
        expect(file.existsSync(), isTrue, reason: 'its next save writes the file');
        expect(nb.aiAccessFor(child).value, AiAccess.open);
      });

      for (final (what, isOpen, unreadable) in <(String, bool, Future<void> Function())>[
        ('listed, not downloaded', false, () async => debugMarkDataless(file.path)),
        ('open, not downloaded', true, () async => debugMarkDataless(file.path)),
        ('listed, not text', false, () async => file.writeAsBytesSync([0xC3, 0x28, 0xFF])),
        ('open, not a page', true, () async => file.writeAsStringSync('not a page')),
        ('open, a field twice', true, () async => addPageField(file, '"nodes":[]')),
        ('open, gone', true, () async => file.deleteSync()),
      ]) {
        test('$what, then a Guarded version: no notify sees Open', () async {
          addTearDown(() => debugDatalessPaths = null);
          if (isOpen) await nb.open(parent);
          await unreadable();
          await nb.checkFile(file.path);
          expectHeld(types: false);
          watch();
          debugUnmarkDataless(file.path);
          file.writeAsStringSync(guarded());
          await nb.checkFile(file.path);
          expect(nb.ownAiAccess(parent), AiAccess.guarded);
          expect(seen, isNotEmpty);
          expect(seen, everyElement(AiAccess.guarded));
        });
      }

      for (final (what, unreadable) in <(String, void Function())>[
        ('not downloaded', () => debugMarkDataless(file.path)),
        ('not a page', () => file.writeAsStringSync('not a page')),
        ('gone', () => file.deleteSync()),
      ]) {
        test('open, $what, then a version that can\'t be merged: held until one is', () async {
          addTearDown(() => debugDatalessPaths = null);
          await nb.open(parent);
          unreadable();
          await nb.checkFile(file.path);
          watch();
          debugUnmarkDataless(file.path);
          file.writeAsStringSync(guarded());
          nb.mergeOpenFailsForTest = () => true;
          await nb.checkFile(file.path);
          expect(nb.ownAiAccess(parent), AiAccess.open, reason: 'nothing was taken in');
          expectHeld(types: false);
          await nb.checkFolders();
          expectHeld(types: false);
          nb.mergeOpenFailsForTest = null;
          await nb.checkFolders();
          expect(nb.ownAiAccess(parent), AiAccess.guarded);
          expect(seen, everyElement(AiAccess.guarded));
          file.writeAsStringSync(text);
          await nb.checkFile(file.path);
          expect(nb.aiAccessFor(child).value, AiAccess.open);
        });
      }

      // The two ways a listed page holds its children: its file can't be read, or
      // was gone while the page was open.
      Future<void> unread() async {
        addTearDown(() => debugDatalessPaths = null);
        debugMarkDataless(file.path);
        await nb.checkFile(file.path);
        debugUnmarkDataless(file.path);
      }

      Future<void> goneOpen() async {
        await nb.open(parent);
        file.deleteSync();
        await nb.checkFile(file.path);
        await nb.open(grandchild);
      }

      for (final (start, hold) in [('unread', unread), ('gone while it was open', goneOpen)]) {
        test('listed and $start, then rewritten by a rename: no moment sees Open', () async {
          await hold();
          expectHeld(types: false);
          file.writeAsStringSync(guarded());
          watch();
          final content = nb.onPageContent;
          nb.onPageContent = (loc, page) {
            if (page.id == parent) seen.add(nb.aiAccessFor(child).value);
            content?.call(loc, page);
          };
          await nb.rename(parent, 'New name');
          expect(nb.ownAiAccess(parent), AiAccess.guarded);
          expect(seen, isNotEmpty);
          expect(seen, everyElement(AiAccess.guarded));
        });

        test('listed and $start, then a conflict copy is merged into it: no moment sees Open', () async {
          await hold();
          expectHeld(types: false);
          if (!file.existsSync()) file.writeAsStringSync(text);
          final copy = File('${file.parent.path}/$parent-conflict-0123abcd.canvas')..writeAsStringSync(guarded());
          watch();
          final content = nb.onPageContent;
          nb.onPageContent = (loc, page) {
            if (page.id == parent) seen.add(nb.aiAccessFor(child).value);
            content?.call(loc, page);
          };
          await nb.checkFile(copy.path);
          expect(copy.existsSync(), isFalse, reason: 'merged');
          await nb.checkFile(file.path);
          expect(nb.ownAiAccess(parent), AiAccess.guarded);
          expect(seen, isNotEmpty);
          expect(seen, everyElement(AiAccess.guarded));
        });
      }

      test('listed and unread, then moved with the page above it: still held', () async {
        final top = await nb.createPage(binderPath: binder);
        await nb.setAiAccess(top, AiAccess.open);
        await nb.move(parent, parentId: top);
        await nb.flush();
        text = file.readAsStringSync();
        final other = await nb.addBinder((await Directory('${root.path}/C').create()).path);
        await nb.setBinderAiAccess(other.path, AiAccess.open);
        file.writeAsStringSync('$text\n');
        nb.syncHook = (point, path) async {
          if (point == 'check-read' && path.endsWith('$parent.canvas')) throw const FileSystemException('held');
        };
        await nb.checkFile(file.path);
        expectHeld(types: false);
        watch();
        await nb.moveToLocation(top, binderPath: other.path);
        expect(seen, isNotEmpty);
        expect(seen, everyElement(AiAccess.guarded));
        expect(nb.binderOfPage(child), other.path);
        expectHeld(types: false);
        nb.syncHook = null;
        await nb.checkFolders();
        expect(nb.aiAccessFor(child).value, AiAccess.open);
      });

      for (final (what, there) in [('without its file', false), ('with its file not a page', true)]) {
        test('its folder goes and comes back $what: held at every notify', () async {
          final extra = await Directory('${root.path}/Extra').create();
          await nb.addStandaloneFolder(extra.path);
          final top = await nb.createPage(folderPath: extra.path);
          await nb.setAiAccess(top, AiAccess.open);
          child = await nb.createPage(parentId: top);
          grandchild = await nb.createPage(parentId: child);
          await nb.open(top);
          await nb.flush();
          final topText = File('${extra.path}/$top.canvas').readAsStringSync();
          expect(nb.aiAccessFor(grandchild).value, AiAccess.open);
          final away = Directory('${root.path}/Elsewhere-away');
          await extra.rename(away.path);
          await nb.checkFolders();
          expect(nb.current!.readOnly, isTrue);
          final f = File('${away.path}/$top.canvas');
          there ? f.writeAsStringSync('not a page') : f.deleteSync();
          watch();
          await away.rename(extra.path);
          await nb.checkFolders();
          expect(nb.currentId, top);
          expect(nb.current!.readOnly, there);
          expectHeld(types: false);
          expect(seen, everyElement(AiAccess.guarded));
          final back = File('${extra.path}/$top.canvas')..writeAsStringSync(topText);
          await nb.checkFile(back.path);
          expect(nb.aiAccessFor(child).value, AiAccess.open);
          expect(nb.registeredPathForTest(top), endsWith('$top.canvas'));
          await nb.open(grandchild);
          back.deleteSync();
          await nb.checkFile(back.path);
          expectHeld(types: false);
        });
      }
    });
  });
}
