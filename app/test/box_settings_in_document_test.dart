// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

// Box codes and Writer settings in the AI box's own record (0239; design
// 2026-11-09-settings-in-document, revision 2): issuing, revoking and changing
// a setting commit to the box outside undo; approval stays per machine; codes
// an older build kept locally move into the box on open.

const _codec = AiCodec();

class _Machine {
  _Machine(this.data, this.pages);

  final Directory data;
  final Directory pages;
  late final AiAccessService service = AiAccessService(dataFolder: data);
  late final Notebook nb = Notebook(
    PageStore(pages),
    buildModules(aiAccess: service),
    saveDelay: Duration.zero,
    bindersFile: File('${data.path}/binders.json'),
    aiAccess: service,
  );
  final List<String> asked = [];

  Future<void> start({bool allow = true}) async {
    nb.aiApprover = (r) async {
      asked.add(r.message);
      return allow;
    };
    await nb.load();
  }

  Future<void> stop() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
  }

  Object? settings(String pageId) {
    final page = readPage(File('${pages.path}/$pageId.canvas').readAsStringSync());
    final box = page.node('aibox')! as BoxRecord;
    return _codec.boxSettings(_codec.decode(box.data!.decode(), 1));
  }

  Future<AiLinkResponse> write(String code, {AiLinkMode mode = AiLinkMode.append, String content = 'hello'}) =>
      nb.handleAiLink(AiLinkWriteBox(code: code, session: 's', app: 'Test', box: 'aibox', mode: mode, content: content));
}

BoxRecord _aiBox({Object? settings}) {
  final data = _codec.create();
  final d = settings == null ? data : _codec.withBoxSettings(data, settings)!;
  return BoxRecord.create(
    id: 'aibox',
    typeId: aiBoxTypeId,
    dataVersion: _codec.dataVersion,
    bounds: const Bounds(40, 40, 400, 120),
    data: RawJson.encode(_codec.encode(d)),
    snapshotText: '',
    rev: 'r0',
  );
}

void main() {
  late Directory root;
  late Directory pages;
  final machines = <_Machine>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_settings_doc');
    pages = await Directory('${root.path}/pages').create();
  });
  tearDown(() async {
    for (final m in machines) {
      await m.stop();
    }
    machines.clear();
    await deleteTestFolder(root);
  });

  Future<_Machine> machine(String name, {bool allow = true}) async {
    final m = _Machine(await Directory('${root.path}/$name').create(), pages);
    machines.add(m);
    await m.start(allow: allow);
    return m;
  }

  // Opens page [id] afresh on [m]: another page first, then [id] read from its
  // file.
  Future<void> reopen(_Machine m, String id) async {
    await m.nb.createPage();
    await m.nb.flush();
    await m.nb.open(id);
  }

  // Machine A with an AI box on its open page. Returns the page id.
  Future<String> withBox(_Machine a) async {
    a.nb.current!.insertBox(_aiBox());
    await a.nb.flush();
    return a.nb.currentId!;
  }

  test('a code is issued into the box record, shown once saved, and survives a reload', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    final s = BoxSettings.read(a.settings(pageId))!;
    final entry = s.access!.code(parseAiToken(code)!.id)!;
    expect(entry.box, 'aibox');
    expect(entry.page, pageId);
    expect(entry.hash, isNot(contains(code)), reason: 'only the hash travels');
    // Nothing in the local store but rows (no hash, no code an older build
    // could use).
    expect(a.service.store.codes(), isEmpty);
    // Undo history holds no settings step.
    expect(a.nb.current!.canUndo, isTrue, reason: 'the insert is undoable');
    a.nb.current!.undo(); // undoes the insert, not the issue
    expect(a.nb.current!.page.node('aibox'), isNull);
    a.nb.current!.redo();
    final back = a.nb.current!.page.node('aibox')! as BoxRecord;
    expect(BoxSettings.read(_codec.boxSettings(_codec.decode(back.data!.decode(), 1)))!.access!.codes, hasLength(1));
  });

  test('reload equivalence: issue, revoke and a settings change read back the same in a fresh notebook', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'W');
    await a.service.setWriterPermission('aibox', AiWriterPermission.edit);
    await a.service.revoke(parseAiToken(code)!.id);
    final live = BoxSettings.read(a.nb.aiOpenBoxSettings('aibox')!.settings)!;
    await a.nb.flush();
    final b = await machine('b');
    await b.nb.open(pageId);
    final fresh = BoxSettings.read(b.nb.aiOpenBoxSettings('aibox')!.settings)!;
    expect(fresh.json, live.json);
    expect(fresh.access!.revoked, {parseAiToken(code)!.id});
    expect(fresh.access!.writerPermission, AiWriterPermission.edit);
  });

  test('undo after a revoke keeps the revocation', () async {
    final a = await machine('a');
    await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'W');
    final id = parseAiToken(code)!.id;
    // An edit of the box, then the revoke, then undo of the edit.
    final c = a.nb.current!;
    final box = c.page.node('aibox')! as BoxRecord;
    final edited = _codec.aiWrite(
      _codec.decode(box.data!.decode(), 1),
      const AiWrite(connectionId: 'x', content: 'typed', mode: AiWriteMode.append),
    )!;
    c.replaceBoxData({'aibox': edited});
    await a.service.revoke(id);
    c.undo();
    final after = c.page.node('aibox')! as BoxRecord;
    final s = BoxSettings.read(_codec.boxSettings(_codec.decode(after.data!.decode(), 1)))!;
    expect(s.access!.revoked, contains(id));
    expect(after.snapshotText, isNot(contains('typed')));
  });

  test('an approval on machine A does not approve the code on machine B', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code)).ok, isTrue);
    expect(a.asked, hasLength(1));
    await a.nb.flush();
    final b = await machine('b', allow: false);
    await b.nb.open(pageId);
    final r = await b.write(code);
    expect(r.ok, isFalse);
    expect(b.asked, hasLength(1), reason: 'asked again on this machine');
    expect((r as AiLinkError).code, AiLinkCode.notApproved);
  });

  test('a loosened setting arriving by sync asks again before the next write', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final code = await a.service.connect('aibox', role: AiCodeRole.writer, label: 'Doc chat');
    expect((await a.write(code)).ok, isTrue);
    expect(a.asked, hasLength(1));
    // Another computer turns on the Full permission: the page file changes.
    await a.nb.flush();
    final b = await machine('b');
    await b.nb.open(pageId);
    await b.service.setWriterPermission('aibox', AiWriterPermission.full);
    await b.nb.flush();
    // A reads the changed file and asks again.
    await reopen(a, pageId);
    expect(BoxSettings.read(a.nb.aiOpenBoxSettings('aibox')?.settings)?.access?.writerPermission, AiWriterPermission.full);
    expect((await a.write(code, mode: AiLinkMode.replace, content: 'x')).ok, isTrue);
    expect(a.asked.last, contains('settings were changed on another computer'));
  });

  test('migration: an older build\'s codes move into the box on open; an approved code needs no new question', () async {
    final a = await machine('a');
    final pageId = await withBox(a);
    final id = pageId;
    // The page is closed while the older entry is written.
    await a.nb.flush();
    final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: id), role: AiCodeRole.writer, label: 'Old');
    a.service.store.approveCode(issued.record.id);
    a.service.store.setWriterPermission('aibox', AiWriterPermission.full);
    await reopen(a, id);
    await until(() => isMovedToDocument(a.service.store.codes().single));
    final s = BoxSettings.read(a.settings(id))!;
    expect(s.access!.code(issued.record.id), isNotNull);
    expect(s.access!.writerPermission, AiWriterPermission.full);
    expect(a.service.store.codes().single.isApproved, isTrue);
    expect((await a.write(issued.code, mode: AiLinkMode.replace, content: 'x')).ok, isTrue);
    expect(a.asked, isEmpty, reason: 'approved before migration: no new question');
  });

  test('migration honours the legacy page hint: a code issued for a box of the same id on another page stays local (N11)', () async {
    final a = await machine('a');
    final idA = await withBox(a);
    await a.nb.createPage();
    final idB = a.nb.currentId!;
    a.nb.current!.insertBox(_aiBox()); // a box of the same id, 'aibox', on another page
    await a.nb.flush();
    final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: idA), role: AiCodeRole.writer, label: 'Old');
    // Page B has a box of that id, but the code was issued for page A's.
    await reopen(a, idB);
    await a.nb.flush();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(BoxSettings.read(a.settings(idB))?.access?.code(issued.record.id), isNull, reason: 'not copied into the other page\'s box');
    expect(isMovedToDocument(a.service.store.codes().single), isFalse, reason: 'still the local entry');
    // Page A's own box takes it.
    await reopen(a, idA);
    await until(() => isMovedToDocument(a.service.store.codes().single));
    expect(BoxSettings.read(a.settings(idA))!.access!.code(issued.record.id), isNotNull);
    expect(BoxSettings.read(a.settings(idB))?.access?.code(issued.record.id), isNull);
  });

  test('migration skips a conflicted box, which keeps working from its local entries', () async {
    final a = await machine('a');
    final id = await withBox(a);
    final c = a.nb.current!;
    final box = c.page.node('aibox')! as BoxRecord;
    c.applyExternal(c.page.replaceNode(box.withConflicts([BoxConflict.other(node: box.toRaw(), at: 1)])));
    await a.nb.flush();
    final issued = a.service.store.issue(target: AiCodeTarget.box('aibox', page: id), role: AiCodeRole.reader, label: 'Old');
    await reopen(a, id);
    await a.nb.flush();
    expect(isMovedToDocument(a.service.store.codes().single), isFalse);
    expect(a.service.connections('aibox').map((c) => c.id), contains(issued.record.id));
  });

  test('an unreadable ai-access.json moves nothing and leaves the page as it was', () async {
    final a = await machine('a');
    final id = await withBox(a);
    await a.nb.flush();
    File('${a.data.path}/$aiAccessFileName').writeAsStringSync('{"format": 99}');
    final before = File('${pages.path}/$id.canvas').readAsStringSync();
    await reopen(a, id);
    await a.nb.flush();
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), before);
  });

  test('a settings object of version 2 grants nothing and is kept as it is', () async {
    final a = await machine('a');
    final code = newAiToken();
    a.nb.current!.insertBox(
      _aiBox(
        settings: {
          'v': 2,
          'access': {
            'codes': [
              BoxSettingsCode.entry(
                id: code.id,
                role: AiCodeRole.writer,
                label: 'x',
                hash: code.hash,
                created: DateTime.now(),
                box: 'aibox',
                page: a.nb.currentId!,
              ),
            ],
          },
        },
      ),
    );
    await a.nb.flush();
    final id = a.nb.currentId!;
    final before = a.settings(id);
    final r = await a.write(code.token);
    expect((r as AiLinkError).code, AiLinkCode.badCode);
    expect(a.settings(id), before);
    expect(a.service.connections('aibox'), isEmpty);
  });

  test('a template saved from the page carries no codes', () async {
    final a = await machine('a');
    final id = await withBox(a);
    await a.service.connect('aibox', role: AiCodeRole.writer, label: 'W');
    final t = await a.nb.savePageAsTemplate(id, name: 'T');
    final page = t.page;
    final box = page.node('aibox')! as BoxRecord;
    final s = BoxSettings.read(_codec.boxSettings(_codec.decode(box.data!.decode(), 1)));
    expect(s?.access?.codes ?? const [], isEmpty);
  });
}

Future<void> until(bool Function() done, {Duration timeout = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
