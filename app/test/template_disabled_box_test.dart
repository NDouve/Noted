// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A template saved from a page keeps no owner and no steward level of any box,
// also of a type the page disallows (run-diff-7 R-2): enabling the type on a
// page made from the template gives the steward no access.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/page_files.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'support/counting_io.dart';
import 'support/notebook_folder.dart';
import 'support/same_path.dart';
import 'support/spy_modules.dart';

void main() {
  const codec = FlowCodec();
  late Directory root;
  late Notebook nb;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_template_disabled');
    nb = Notebook(
      PageStore(await Directory('${root.path}/pages').create()),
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

  test('a page of several files, one of them unread, has none to read', () {
    final paths = PagePaths((_) {})
      ..['/a/p'] = 'p'
      ..['/b/p'] = 'p'
      ..['/a/q'] = 'q';
    bool unread(String key) => key.startsWith('/b/');
    expect(paths.keysOf('p'), {'/a/p', '/b/p'});
    expect(paths.keysOf('p', unread: unread), isEmpty);
    expect(paths.keysOf('q', unread: unread), {'/a/q'});
  });

  // 0316: the folder of a page above may be on a drive that went silent since.
  test('the page above is in another folder, whose drive is silent: no call that blocks there, and the box counts as off', () async {
    final page = nb.currentId!;
    final other = Directory('${root.path}/other')..createSync();
    final loc = await nb.addStandaloneFolder(other.path);
    final above = await nb.createPage(folderPath: loc);
    await nb.open(page);
    nb.current!.insertBox(commitBox(createBox(codec, const Bounds(40, 40, 600, 300)), codec, (stewardNewFlowData([
      {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
    ], code: 'CODE1') as FlowOpsApplied).data.withTop({flowReviewKey: {'of': 'May'}})));
    await nb.flush();
    final f = File('${root.path}/pages/$page.canvas');
    final p = readPage(f.readAsStringSync());
    f.writeAsStringSync(writePage(p.withMeta(p.meta.withParent(above))));
    await nb.checkFile(f.path);
    Object? review(NotedTemplate t) => (jsonDecode(t.page.nodes.whereType<BoxRecord>().single.data!.text) as Map)[flowReviewKey];
    expect(review(await nb.savePageAsTemplate(page, name: 'A')), isNull, reason: 'decoded: a template has no review');

    nb.driveGateForTest
      ..limit = const Duration(milliseconds: 60)
      ..question = (d) => samePath(d, other.path) ? Completer<Object?>().future : Future.value();
    expect(await nb.driveGateForTest.answers(other.path, hold: false), isFalse);
    final io = IoLog();
    final made = await countingIo(io, () => nb.savePageAsTemplate(page, name: 'B'));
    expect(io.blockingIn(other.path), isEmpty);
    expect(review(made), isNotNull, reason: 'not decoded');
  });
  test('a template made with the flow type disallowed carries no owner and no level, and keeps the content', () async {
    final owned = (stewardNewFlowData([
      {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
    ], code: 'CODE1') as FlowOpsApplied).data;
    final data = owned.withTop({
      flowSettingsKey: boxSettingsWithStewardLevel(
        owned.top[flowSettingsKey],
        'CODE2',
        StewardLevel.organize,
      ),
    });
    final c = nb.current!;
    final box = commitBox(
      createBox(codec, const Bounds(40, 40, 600, 300)),
      codec,
      data,
    );
    c.insertBox(box);
    final pageId = nb.currentId!;
    await nb.setBoxType(pageId, flowTypeId, false);
    expect(nb.disallowedBoxTypesFor(pageId), contains(flowTypeId));
    await nb.flush();
    final before =
        jsonDecode((c.page.node(box.id)! as BoxRecord).data!.text)!
            as Map<String, Object?>;

    final template = await nb.savePageAsTemplate(pageId, name: 'T');
    final made = template.instantiatePage(order: 0);
    for (final page in [template.page, made]) {
      final b = page.nodes.whereType<BoxRecord>().single;
      expect(b.typeId, flowTypeId);
      final json = jsonDecode(b.data!.text)! as Map<String, Object?>;
      // Enabling the type: no owner, and no level for either code.
      final s = BoxSettings.read(json[flowSettingsKey]);
      expect(s?.ownerCode, isNull);
      expect(stewardLevelFor(flowTypeId, s?.json, 'CODE1'), StewardLevel.read);
      expect(stewardLevelFor(flowTypeId, s?.json, 'CODE2'), StewardLevel.read);
      expect(b.data!.text, isNot(contains('CODE')));
      // The content is the source's, member for member.
      expect(
        {...json}..remove(flowSettingsKey),
        {...before}..remove(flowSettingsKey),
      );
    }
    // The source box is untouched.
    expect(BoxSettings.read(before[flowSettingsKey])!.ownerCode, 'CODE1');
  });

  // Area invariants R-3: a sync brought the restriction and the notebook hasn't
  // taken it in; or the notebook knows it and the page's own header doesn't say so.
  group('a type that is off is not decoded for a template', () {
    late Notebook spied;
    late String binder;
    late String parent;
    late String page;
    late Map<String, String> data;

    File fileOf(String id) => File('$binder/$id.canvas');
    void headerOff(String id) {
      final p = readPage(fileOf(id).readAsStringSync());
      fileOf(id).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(spyAi, false))));
    }

    setUp(() async {
      spied = Notebook(
        PageStore(await Directory('${root.path}/spied').create()),
        spyModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/spied-app/binders.json'),
      );
      await spied.load();
      binder = (await spied.addBinder((await Directory('${root.path}/Work').create()).path)).path;
      parent = await spied.createPage(binderPath: binder);
      page = await spied.createPage(binderPath: binder, parentId: parent);
      final other = await spied.createPage(binderPath: binder);
      final codec = spied.modules.codecs.codecFor(spyAi)!;
      data = {};
      for (final id in [parent, page]) {
        await spied.open(id);
        final b = commitBox(createBox(codec, const Bounds(40, 40, 300, 200)), codec, codec.create());
        spied.current!.insertBox(b);
        data[id] = b.data!.text;
      }
      await spied.open(other);
      await spied.flush();
      SpyCalls.reset();
    });
    tearDown(() async {
      await spied.flush();
      spied.dispose();
    });

    final ways = <String, (Future<void> Function(), bool ofParent)>{
      'its own header, as just read': (() async => headerOff(page), false),
      'a page above': (() => spied.setBoxType(parent, spyAi, false), true),
      'the binder': (() => spied.setBinderBoxType(binder, spyAi, false), true),
    };
    for (final MapEntry(key: way, value: (off, ofParent)) in ways.entries) {
      test('$way: a page\'s template', () async {
        await off();
        await spied.flush();
        SpyCalls.reset();
        final before = fileOf(page).readAsBytesSync();
        final made = await spied.savePageAsTemplate(page, name: 'T');
        expect(SpyCalls.total(spyAi), 0);
        expect(made.page.nodes.whereType<BoxRecord>().single.data!.text, data[page]);
        expect(fileOf(page).readAsBytesSync(), before);
      });

      test('$way: a binder\'s template', () async {
        await off();
        await spied.flush();
        SpyCalls.reset();
        final before = [for (final id in [parent, page]) fileOf(id).readAsBytesSync()];
        await spied.saveBinderAsTemplate(binder, name: 'T');
        // The parent's own box is of an allowed type when only the page below is off.
        expect(SpyCalls.of(spyAi, 'decode'), ofParent ? 0 : 1);
        expect([for (final id in [parent, page]) fileOf(id).readAsBytesSync()], before);
      });
    }

    // R-2: what only the files say: the list and the binder in memory don't know it yet.
    void moveOnDisk(String to) {
      final p = readPage(fileOf(page).readAsStringSync());
      fileOf(page).writeAsStringSync(writePage(p.withMeta(p.meta.withParent(to))));
    }

    final onDisk = <String, Future<void> Function(String type)>{
      'moved under a page that turns it off': (type) async {
        final strict = await spied.createPage(binderPath: binder);
        await spied.setBoxType(strict, type, false);
        await spied.flush();
        moveOnDisk(strict);
      },
      'moved under a page not listed yet': (type) async => moveOnDisk(newId()),
      'turned off by a page above': (type) async {
        final p = readPage(fileOf(parent).readAsStringSync());
        fileOf(parent).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(type, false))));
      },
      'moved under a page that is turned off there too': (type) async {
        final strict = await spied.createPage(binderPath: binder);
        await spied.flush();
        final p = readPage(fileOf(strict).readAsStringSync());
        fileOf(strict).writeAsStringSync(writePage(p.withMeta(p.meta.withBoxType(type, false))));
        moveOnDisk(strict);
      },
      'the page above can\'t be read': (type) async => fileOf(parent).writeAsStringSync('{"nodes":'),
      'the page above is gone': (type) async => fileOf(parent).deleteSync(),
      'turned off by the binder file': (type) async {
        final f = File('$binder/$binderFileName');
        f.writeAsStringSync(Binder.parse(f.readAsStringSync()).withBoxType(type, false).write());
      },
      'the binder file can\'t be read': (type) async => File('$binder/$binderFileName').writeAsStringSync('{'),
    };
    for (final MapEntry(key: way, value: change) in onDisk.entries) {
      test('on disk only, $way: a page\'s template doesn\'t decode the box', () async {
        await change(spyAi);
        final before = fileOf(page).readAsBytesSync();
        SpyCalls.reset();
        final made = await spied.savePageAsTemplate(page, name: 'T');
        expect(SpyCalls.total(spyAi), 0);
        expect(made.page.nodes.whereType<BoxRecord>().single.data!.text, data[page]);
        expect(fileOf(page).readAsBytesSync(), before);
      });

      test('on disk only, $way: a tracker stays as it is in a page\'s template, without its codes', () async {
        // A decoded tracker loses its review in a template; one that is off keeps it.
        final tracker = (stewardNewFlowData([
          {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
        ], code: 'CODE1') as FlowOpsApplied).data.withTop({flowReviewKey: {'of': 'May'}});
        final p = readPage(fileOf(page).readAsStringSync());
        final box = commitBox(createBox(codec, const Bounds(40, 300, 600, 300)), codec, tracker);
        fileOf(page).writeAsStringSync(writePage(p.insertNode(box)));
        await change(flowTypeId);
        final made = await spied.savePageAsTemplate(page, name: 'T');
        final b = made.page.nodes.whereType<BoxRecord>().singleWhere((b) => b.typeId == flowTypeId);
        final was = jsonDecode(box.data!.text) as Map<String, Object?>, now = jsonDecode(b.data!.text) as Map<String, Object?>;
        expect(was[flowReviewKey], isNotNull);
        expect({...now}..remove(flowSettingsKey), {...was}..remove(flowSettingsKey));
        expect(box.data!.text, contains('CODE1'));
        expect(b.data!.text, isNot(contains('CODE1')));
      });
    }

    // The binder in memory doesn't say it yet.
    for (final way in ['turned off by the binder file', 'the binder file can\'t be read']) {
      test('on disk only, $way: a binder\'s template doesn\'t decode a box', () async {
        await onDisk[way]!(spyAi);
        final before = [for (final id in [parent, page]) fileOf(id).readAsBytesSync()];
        SpyCalls.reset();
        final made = await spied.saveBinderAsTemplate(binder, name: 'T');
        expect(SpyCalls.total(spyAi), 0);
        expect({for (final p in made.pages) for (final b in p.nodes.whereType<BoxRecord>()) b.data!.text}, data.values.toSet());
        expect([for (final id in [parent, page]) fileOf(id).readAsBytesSync()], before);
      });
    }

    test('moved on disk under a page not listed yet: a binder\'s template doesn\'t decode its box', () async {
      final to = newId();
      fileOf(to).writeAsStringSync(writePage(NotedPage.create(PageMeta.create(id: to, title: '', order: 9).withBoxType(spyAi, false))));
      moveOnDisk(to);
      await spied.saveBinderAsTemplate(binder, name: 'T');
      expect(SpyCalls.of(spyAi, 'decode'), 1, reason: 'only the parent\'s own box');
    });

    test('a page above, as just read with the binder: its pages are not decoded either', () async {
      headerOff(parent);
      await spied.saveBinderAsTemplate(binder, name: 'T');
      expect(SpyCalls.total(spyAi), 0);
    });
  });
}
