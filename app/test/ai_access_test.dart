// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'support/notebook_folder.dart';
import 'support/raw_fields.dart';
import 'support/user_move.dart';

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
      await userDelete(other);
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
      await userDelete(file);
      await nb.checkFile(file.path);
      final other = File('${file.parent.path}/other.canvas')..writeAsStringSync(text);
      await nb.checkFile(other.path);
      expect(nb.aiAccessFor(child).value, AiAccess.open);
    });

    test('a parent unreadable for another reason is as before', () async {
      await nb.setAiAccess(parent, AiAccess.open);
      await nb.flush();
      file.writeAsStringSync('not a page');
      await reload();
      expect(nb.aiAccessFor(child).value, AiAccess.open);
    });
  });
}
