// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'support/coordination_support.dart';

const String oddData = '{ "z":1.0,"a" :[1e2,  -0.0], "s":"\\u00e9" }';

String pageText(String id, {String? parent, int order = 0, String title = 'T'}) =>
    '{"edges":[{"id":"e1","fromNode":"b1","toNode":"f1"}],'
    '"nodes":[{"id":"b1","type":"text","x":10,"y":20,"width":300,"height":80,'
    '"text":"caf\\u00e9","futureField":[ 1 ],'
    '"noted":{"type":"vendor.future","v":7,"rev":"r1","baseRev":"r0",'
    '"data":$oddData,"conflicts":[{"deleted":true,"at":1}],"later":true}},'
    '{ "id":"f1","type":"file","file":"a.png","x":0,"y":0,"width":5,"height":5 }],'
    '"noted":{"format":1,"pageId":"$id","parentId":${parent == null ? 'null' : '"$parent"'},'
    '"title":"$title","order":$order,"extra":1.50}}';

void main() {
  test('a page template round-trips and keeps box content verbatim', () {
    final t = NotedTemplate.forPage(
      name: 'Notes',
      page: readPage(pageText('p1', parent: 'x', order: 4)),
      id: 'aaaaaaaaaaaaaaaa',
      created: DateTime.utc(2026, 1, 1),
    );
    expect(t.kind, TemplateKind.page);
    expect(t.page.meta.parentId, isNull);
    expect(t.page.meta.order, 0);
    final text = t.write();
    expect(text, contains('"data":$oddData'));
    final back = NotedTemplate.parse(text);
    expect(back.id, 'aaaaaaaaaaaaaaaa');
    expect(back.name, 'Notes');
    expect(back.created, DateTime.utc(2026, 1, 1).millisecondsSinceEpoch);
    expect(back.write(), text);
    expect(writePage(back.page), writePage(t.page));
  });

  test('unknown fields and extensions round-trip byte for byte', () {
    final src =
        '{"format":1,"templateId":"abc","kind":"page","name":"N","created":5,'
        '"extensions":{"rules":[ 1,  2 ],"s":"\\u00e9"},"x-future":{"a": 1.50},'
        '"page":${pageText('p1')}}\n';
    final t = NotedTemplate.parse(src);
    expect(t.write(), src);
    expect(t.extensions!.text, '{"rules":[ 1,  2 ],"s":"\\u00e9"}');
    expect(t.fields.toRaw().text, contains('"x-future":{"a": 1.50}'));
  });

  test('a newer format is refused', () {
    final src = '{"format":2,"templateId":"abc","kind":"page","name":"N","page":${pageText('p1')}}';
    expect(() => NotedTemplate.parse(src), throwsA(isA<UnsupportedTemplateFormatException>()));
    expect(() => NotedTemplate.parse('nope'), throwsA(isA<TemplateFormatException>()));
    expect(
      () => NotedTemplate.parse('{"format":1,"templateId":"a","kind":"zzz"}'),
      throwsA(isA<TemplateFormatException>()),
    );
    expect(
      () => NotedTemplate.parse('{"format":1,"templateId":"a","kind":"page","page":{"noted":{}}}'),
      throwsA(isA<TemplateFormatException>()),
    );
  });

  test('instantiating a page gives new ids and revs, and keeps contents', () {
    final t = NotedTemplate.forPage(name: 'N', page: readPage(pageText('p1', title: 'Title')));
    final a = t.instantiatePage(parentId: 'par', order: 3);
    final b = t.instantiatePage(order: 0, title: 'Other');
    expect(a.id, isNot('p1'));
    expect(a.id, isNot(b.id));
    expect(a.meta.parentId, 'par');
    expect(a.meta.order, 3);
    expect(a.meta.title, 'Title');
    expect(b.meta.title, 'Other');
    expect(a.meta.fields['extra']!.text, '1.50');
    final box = a.nodes[0] as BoxRecord;
    final src = t.page.nodes[0] as BoxRecord;
    expect(box.id, isNot('b1'));
    expect(box.id, isNot((b.nodes[0] as BoxRecord).id));
    expect(box.rev, isNot('r1'));
    expect(box.rev, hasLength(16));
    expect(box.baseRev, isNull);
    expect(box.isConflicted, isFalse);
    expect(box.data!.text, oddData);
    expect(box.noted['later']!.text, 'true');
    expect(box.snapshotText, src.snapshotText);
    expect(box.bounds, src.bounds);
    expect(box.fields['futureField']!.text, '[ 1 ]');
    final foreign = a.nodes[1] as ForeignNode;
    expect(foreign.id, isNot('f1'));
    expect(foreign.nodeType, 'file');
    // The edge follows the new ids.
    final edge = a.top['edges']!.text;
    expect(edge, contains('"fromNode":"${box.id}"'));
    expect(edge, contains('"toNode":"${foreign.id}"'));
    // The result is a valid page file.
    expect(readPage(writePage(a)).nodes, hasLength(2));
  });

  test('a binder template keeps settings and tree, with new ids', () {
    final binder = Binder.create(
      title: 'Work',
      description: 'd',
      owner: 'me',
      color: binderPalette[2],
    );
    final t = NotedTemplate.forBinder(
      name: 'Work',
      binder: binder,
      pages: [
        readPage(pageText('p1', title: 'Root')),
        readPage(pageText('p2', parent: 'p1', order: 1, title: 'Child')),
        readPage(pageText('p3', parent: 'gone', title: 'Orphan')),
      ],
    );
    final back = NotedTemplate.parse(t.write());
    expect(back.kind, TemplateKind.binder);
    expect(back.binderSettings.title, 'Work');
    expect(back.pages.map((p) => p.id), ['p1', 'p2', 'p3']);
    final made = back.instantiateBinder();
    expect(made.binder.id, isNot(binder.id));
    expect(
      [made.binder.title, made.binder.description, made.binder.owner, made.binder.color],
      ['Work', 'd', 'me', binderPalette[2]],
    );
    final ids = made.pages.map((p) => p.id).toSet();
    expect(ids, hasLength(3));
    expect(ids.intersection({'p1', 'p2', 'p3'}), isEmpty);
    expect(made.pages[0].meta.parentId, isNull);
    expect(made.pages[1].meta.parentId, made.pages[0].id);
    expect(made.pages[1].meta.order, 1);
    expect(made.pages[2].meta.parentId, isNull);
    expect(made.pages[1].meta.title, 'Child');
    expect((made.pages[1].nodes[0] as BoxRecord).data!.text, oddData);
  });

  test('the store lists, saves, never overwrites, and lists unreadable files', () async {
    final dir = await Directory.systemTemp.createTemp('noted_tpl');
    addTearDown(() => dir.delete(recursive: true));
    final store = TemplateStore(Directory('${dir.path}/templates'));
    expect(await store.scan(), isEmpty);
    expect(Directory('${dir.path}/templates').existsSync(), isFalse);

    final t = NotedTemplate.forPage(name: 'N', page: readPage(pageText('p1')));
    final file = await store.save(t);
    expect(file.path, endsWith('${t.id}$templateExtension'));
    await expectLater(store.save(t), throwsA(isA<FileSystemException>()));

    final newer = File('${dir.path}/templates/zzz$templateExtension')
      ..writeAsStringSync('{"format":9,"templateId":"zzz","kind":"page"}');
    final entries = await store.scan();
    expect(entries.whereType<ReadableTemplate>().single.template.id, t.id);
    String norm(String p) => p.replaceAll(r'\', '/');
    expect(norm(entries.whereType<UnreadableTemplate>().single.path), norm(newer.path));
    expect(newer.readAsStringSync(), '{"format":9,"templateId":"zzz","kind":"page"}');
    expect(
      Directory('${dir.path}/templates').listSync().where((f) => f.path.endsWith('.tmp')),
      isEmpty,
    );

    final listed = entries.whereType<ReadableTemplate>().single;
    expect((await store.delete(file.path, listed.identity)).deleted, isTrue);
    expect(file.existsSync(), isFalse);
  });

  test('a delete with a stale identity finds the file changed and leaves it byte for byte', () async {
    final dir = await Directory.systemTemp.createTemp('noted_tpl');
    addTearDown(() => dir.delete(recursive: true));
    final store = TemplateStore(Directory('${dir.path}/templates'));
    final t = NotedTemplate.forPage(name: 'N', page: readPage(pageText('p1')));
    final file = await store.save(t);
    final listed = (await store.scan()).whereType<ReadableTemplate>().single;
    final changed = '${file.readAsStringSync()} ';
    file.writeAsStringSync(changed);
    final r = await store.delete(file.path, listed.identity);
    expect(r.outcome, DeleteOutcome.changed);
    expect(file.readAsStringSync(), changed);
    expect(Directory('${dir.path}/templates').listSync(), hasLength(1), reason: 'nothing left aside');
  });

  test('scan(sweep: true) puts the leftover of a delete back; scan() lists it as unreadable', () async {
    final dir = await Directory.systemTemp.createTemp('noted_tpl');
    addTearDown(() => dir.delete(recursive: true));
    final templates = Directory('${dir.path}/templates');
    final store = TemplateStore(templates);
    final t = NotedTemplate.forPage(name: 'N', page: readPage(pageText('p1')));
    final file = await store.save(t);
    final left = File('${file.path}.123-a-b$asideSuffix');
    file.renameSync(left.path);

    final plain = await store.scan();
    expect(plain.single, isA<UnreadableTemplate>());
    expect((plain.single as UnreadableTemplate).reason, contains('left over from a delete'));
    expect(left.existsSync(), isTrue, reason: 'listing without a sweep moves nothing');
    expect(file.existsSync(), isFalse);

    final swept = await store.scan(sweep: true);
    expect(swept.single, isA<ReadableTemplate>());
    expect(file.existsSync(), isTrue);
    expect(left.existsSync(), isFalse);
  });

  group('TemplateStore.save and the folder coordination (N4, C2)', () {
    late Directory dir;
    late Directory templates;
    late NotedTemplate t;
    late RecordingCoordinator c;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('noted_tpl');
      templates = Directory('${dir.path}/templates');
      t = NotedTemplate.forPage(name: 'N', page: readPage(pageText('p1')));
      c = RecordingCoordinator();
    });
    tearDown(() async {
      unregisterCoordinator(dir.resolveSymbolicLinksSync());
      await dir.delete(recursive: true);
    });
    void register() => registerCoordinator(dir.resolveSymbolicLinksSync(), c);

    test('a taken name is refused and the file is left byte for byte', () async {
      final store = TemplateStore(templates);
      templates.createSync();
      final taken = store.fileFor(t.id)..writeAsStringSync('somebody else wrote this');
      await expectLater(store.save(t), throwsA(isA<FileSystemException>()));
      expect(taken.readAsStringSync(), 'somebody else wrote this');
      expect(templates.listSync(), hasLength(1), reason: 'no temporary file left');
    });

    test('a name taken after the check is refused: it is published, never renamed over', () async {
      final store = TemplateStore(templates);
      register();
      c.beforeBody = (w) async {
        // The publish call (it names the source as a move): a sync client
        // lands another file at the name just before it.
        if (w.intents.any((i) => i.kind == CoordinationKind.move)) {
          store.fileFor(t.id).writeAsStringSync('arrived first');
        }
      };
      await expectLater(store.save(t), throwsA(isA<FileSystemException>()));
      expect(store.fileFor(t.id).readAsStringSync(), 'arrived first');
      expect(templates.listSync(), hasLength(1), reason: 'the temporary file is removed');
    });

    test('creates the folder and publishes through the coordinator', () async {
      final store = TemplateStore(templates);
      register();
      final file = await store.save(t);
      expect(file.existsSync(), isTrue);
      expect(
        c.calls.first.intents.single,
        CoordinationIntent(templates.path, CoordinationKind.write),
        reason: 'the create is one write on the folder',
      );
      expect(c.calls.length, 2, reason: 'the create, then the publish');
    });

    test('a refused create is a StorageBusy: nothing is made and nothing is written another way', () async {
      final store = TemplateStore(templates);
      register();
      c.refuse = StorageBusy(StorageBusyReason.coordination, [templates.path]);
      await expectLater(store.save(t), throwsA(isA<StorageBusy>()));
      expect(templates.existsSync(), isFalse);
      expect(dir.listSync(), isEmpty);
    });

    test('a refused publish is a StorageBusy: no template file and no temporary file', () async {
      final store = TemplateStore(templates);
      registerCoordinator(dir.resolveSymbolicLinksSync(), _RefuseMoves());
      await expectLater(store.save(t), throwsA(isA<StorageBusy>()));
      expect(store.fileFor(t.id).existsSync(), isFalse);
      expect(templates.listSync(), isEmpty, reason: 'the temporary file is removed');
    });
  });
  test('a template id that is not one plain name is refused', () {
    final text = NotedTemplate.forPage(name: 'N', page: readPage(pageText('p1'))).write();
    for (final bad in ['../x', 'a/b', r'a\b', '.', '..', 'x.y']) {
      final changed = text.replaceFirst(RegExp(r'"templateId"\s*:\s*"[^"]*"'), '"templateId": "${bad.replaceAll(r'\', r'\')}"');
      expect(() => NotedTemplate.parse(changed), throwsA(isA<TemplateFormatException>()), reason: bad);
    }
    expect(NotedTemplate.parse(text).id, isNotEmpty);
  });

  test('a stub is listed as the template file, still downloading, and its name is taken', () async {
    final dir = await Directory.systemTemp.createTemp('noted_tpl');
    addTearDown(() => dir.delete(recursive: true));
    final store = TemplateStore(Directory('${dir.path}/templates'));
    final t = NotedTemplate.forPage(name: 'N', page: readPage(pageText('p1')));
    Directory('${dir.path}/templates').createSync();
    File('${dir.path}/templates/.${t.id}$templateExtension.icloud').writeAsStringSync('');
    final entries = await store.scan();
    final waiting = entries.whereType<UnreadableTemplate>().single;
    expect(waiting.path, endsWith('${t.id}$templateExtension'));
    expect(waiting.reason, stillDownloading);
    await expectLater(store.save(t), throwsA(isA<FileSystemException>()));
    expect(Directory('${dir.path}/templates').listSync().length, 1);
  });

  group('a copy of a box this build does not decode carries no grants', () {
    // A flow-like box whose type is disallowed (or unknown): its data has odd
    // spacing and a number form a decode would change, and settings with an
    // owner, a steward level and a code.
    const settings =
        '{"v":1,"owner":{"kind":"steward","code":"CODE1"},'
        '"steward":{"access":{"CODE1":"organize"},"text":"rules"},'
        '"access":{"codes":[{"id":"CODE1"}],"revoked":["OLD"]}}';
    String dataText({String tail = ''}) => '{ "items" : [ 1.0,  2e0 ] , "settings" : $settings $tail}';

    NotedPage pageWith(String typeId, String data, {int version = 1}) => readPage(
      '{"nodes":[{"id":"b1","type":"text","x":0,"y":0,"width":9,"height":9,"text":"snap",'
      '"noted":{"type":"$typeId","v":$version,"rev":"r1","device":"D","at":5,"data":$data}}],'
      '"noted":{"format":1,"pageId":"p1","parentId":null,"title":"T","order":0}}',
    );

    BoxRecord boxOf(NotedPage p) => p.node('b1')! as BoxRecord;

    void expectInert(String typeId, Object? json) {
      final s = BoxSettings.read((json! as Map)['settings']);
      expect(s, isNotNull, reason: 'the tombstones stay');
      expect(s!.ownerCode, isNull);
      expect(s.stewardAccess, isEmpty);
      expect(stewardLevelFor(typeId, s.json, 'CODE1'), StewardLevel.read, reason: 'enabling the type gives no Organize');
      expect(s.access?.revoked, ['OLD']);
      expect(jsonEncode(json), isNot(contains('CODE1')));
    }

    test('a disabled type: the settings lose owner and levels, the rest of the data is byte for byte', () {
      final page = pageWith(flowTypeId, dataText());
      final out = withoutCopiedSettings(page, CodecRegistry(), skipTypes: {flowTypeId});
      final box = boxOf(out);
      final text = box.data!.text;
      expectInert(flowTypeId, jsonDecode(text));
      expect(text, startsWith('{ "items" : [ 1.0,  2e0 ] , "settings" : {'));
      expect(text, endsWith('} }'));
      expect(box.snapshotText, 'snap');
      expect(box.device, 'D');
      expect(box.editedAt, 5);
      expect(box.rev, isNot('r1'), reason: 'changed content has a new revision');
      // Through a template and back into a new page.
      final t = NotedTemplate.forPage(name: 'N', page: out);
      final made = t.instantiatePage(order: 0);
      expectInert(flowTypeId, jsonDecode((made.nodes.single as BoxRecord).data!.text));
    });

    test('an unknown type and a newer data version are byte for byte as they were (invariant 2)', () {
      // A vendor box's own `settings` (a v:1 with an owner key, or a v:3) is
      // its module's: never read, rewritten or dropped. So is a flow's at a
      // data version this build doesn't know the layout of.
      for (final (type, v, settings) in [
        ('vendor.chart', 1, '{"v":1,"owner":{"kind":"steward","code":"CODE1"}}'),
        ('vendor.chart', 1, '{"v":3,"owner":{"kind":"steward","code":"CODE1"}}'),
        (flowTypeId, 2, '{"v":1,"owner":{"kind":"steward","code":"CODE1"}}'),
        (flowTypeId, 99, '{"v":2}'),
        ('noted.note', 2, '{"v":1,"steward":{"access":{"CODE1":"organize"}}}'),
      ]) {
        final data = '{ "items" : [ 1.0 ] , "settings" : $settings }';
        for (final skip in [<String>{}, {type}]) {
          final page = pageWith(type, data, version: v);
          final out = withoutCopiedSettings(page, CodecRegistry(), skipTypes: skip);
          expect(identical(out.node('b1'), page.node('b1')), isTrue, reason: '$type v$v');
          expect(boxOf(out).data!.text, data);
        }
      }
    });

    test('note, AI and flow boxes at data version 1 lose owner and levels, whatever the path', () {
      for (final type in ['noted.note', aiBoxTypeId, flowTypeId]) {
        // Not decoded (no codec registered): the settings sit in the top level
        // of the data, beside `document` for a note or AI box.
        final data = type == flowTypeId ? dataText() : '{"document":{"type":"page"},"settings":$settings}';
        final out = withoutCopiedSettings(pageWith(type, data), CodecRegistry());
        expectInert(type, jsonDecode(boxOf(out).data!.text));
        expect(boxOf(out).data!.text, startsWith(type == flowTypeId ? '{ "items"' : '{"document":{"type":"page"},"settings":{'));
      }
    });

    test('settings that are not settings-shaped are a module\'s own and stay', () {
      final data = '{"settings":"mine","a":1}';
      final page = pageWith(flowTypeId, data);
      final out = withoutCopiedSettings(page, CodecRegistry(), skipTypes: {flowTypeId});
      expect(identical(out.node('b1'), page.node('b1')), isTrue);
      expect(boxOf(out).data!.text, data);
    });

    test('a settings object of a version this build does not read is dropped, with its key and one comma', () {
      for (final (data, want) in [
        ('{"a":1,"settings":{"v":2,"owner":{"kind":"steward","code":"X"}},"b":2}', '{"a":1,"b":2}'),
        ('{"a":1, "settings" : {"v":2} }', '{"a":1 }'),
        ('{ "settings":{"v":2} , "b":2}', '{ "b":2}'),
        ('{"settings":{"v":2}}', '{}'),
        ('{"s\\u0065ttings":{"v":2},"b":2}', '{"s\\u0065ttings":null,"b":2}'),
      ]) {
        final out = withoutCopiedSettings(pageWith(flowTypeId, data), CodecRegistry(), skipTypes: {flowTypeId});
        expect(boxOf(out).data!.text, want, reason: data);
        jsonDecode(boxOf(out).data!.text);
      }
    });

    test('a settings key written more than once is made inert at every occurrence', () {
      const owned = '{"v":1,"owner":{"kind":"steward","code":"CODE1"}}';
      for (final data in [
        '{"settings":$owned,"a":1,"settings":$owned}',
        '{"settings":$owned,"settings":{"v":2}}',
        '{"settings":{"v":2},"a":1,"settings":$owned}',
        '{"settings":$owned , "settings":{"v":2} }',
      ]) {
        final out = withoutCopiedSettings(pageWith(flowTypeId, data), CodecRegistry(), skipTypes: {flowTypeId});
        final text = boxOf(out).data!.text;
        expect(text, isNot(contains('CODE1')), reason: data);
        // jsonDecode reads the last occurrence.
        final last = (jsonDecode(text) as Map)['settings'];
        expect(last == null || (last as Map)['owner'] == null, isTrue, reason: data);
        expect(text, isNot(contains('"v":2')), reason: data);
      }
    });

    test('adjacent dropped settings members leave the other members byte for byte and valid JSON', () {
      const doc = '"document":{"type":"page"}';
      for (final data in [
        '{"settings":{"v":2},"settings":{"v":2}}',
        '{$doc,"settings":{"v":2},"settings":{"v":2}}',
        '{"settings":{"v":2} , "settings":{"v":3}}',
        '{"a":1,"settings":{"v":2},"settings":{"v":2},"settings":{"v":4},"b":2}',
        '{$doc,"settings":{"v":2} , "settings":{"v":3},"b":[1, 2] }',
        '{"settings":{"v":2},"a":1,"settings":{"v":2},"settings":{"v":2}}',
      ]) {
        final out = withoutCopiedSettings(pageWith(flowTypeId, data), CodecRegistry(), skipTypes: {flowTypeId});
        final text = boxOf(out).data!.text;
        final decoded = jsonDecode(text) as Map;
        expect(decoded.containsKey('settings'), isFalse, reason: data);
        final others = (jsonDecode(data) as Map)..remove('settings');
        expect(decoded, others, reason: data);
        // The text of every other member is as it was.
        for (final m in [doc, '"a":1', '"b":2', '"b":[1, 2]']) {
          if (data.contains(m)) expect(text, contains(m), reason: data);
        }
      }
    });

    test('kept-and-rewritten and dropped duplicates mixed: one pass, valid JSON, the rest byte for byte', () {
      const data =
          '{"settings":{"v":1,"owner":{"kind":"steward","code":"C1"}},"a" : 1,'
          '"settings":{"v":2},"settings":{"v":1,"steward":{"text":"t"}},"settings":{"v":2}}';
      final out = withoutCopiedSettings(pageWith(flowTypeId, data), CodecRegistry(), skipTypes: {flowTypeId});
      expect(boxOf(out).data!.text, '{"settings":{"v":1},"a" : 1,"settings":{"v":1}}');
    });

    test('a settings number that reads as infinity cannot be written back: the member is dropped', () {
      for (final (data, want) in [
        ('{"a":1,"settings":{"v":1,"owner":1,"x":1e400}}', '{"a":1}'),
        ('{"settings":{"v":1,"x":1e400},"b":2}', '{"b":2}'),
      ]) {
        final out = withoutCopiedSettings(pageWith(flowTypeId, data), CodecRegistry(), skipTypes: {flowTypeId});
        expect(boxOf(out).data!.text, want, reason: data);
      }
    });

    test('data that is not an object, or has no settings, is not touched', () {
      for (final data in ['[1,2]', '"x"', '{"a":1}', '{"a":1,"settings":null}']) {
        final page = pageWith(flowTypeId, data);
        final out = withoutCopiedSettings(page, CodecRegistry(), skipTypes: {flowTypeId});
        expect(identical(out.node('b1'), page.node('b1')), isTrue, reason: data);
      }
    });
  });
}

/// Refuses every call that moves a file, and runs the others.
class _RefuseMoves implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    if (write.intents.any((i) => i.kind == CoordinationKind.move)) {
      throw StorageBusy(StorageBusyReason.coordination, [write.intents.first.path]);
    }
    return body();
  }
}
