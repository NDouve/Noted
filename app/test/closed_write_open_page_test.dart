// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A closed write of the MCP server, from a process of its own, into a page that
// a Notebook has open with typing not saved yet. (With the running lock held the
// server sends the write to Noted instead; here no lock is held, as when the
// lock can't be told from a free one.) Both edits must survive.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show until;

void main() {
  late Directory root;
  late PageStore store;
  late ModuleRegistry modules;
  late Notebook nb;
  late AiAccessService service;
  late String pageId, code, note;
  late Process child;
  late StreamIterator<String> lines;

  Object? typed(String text) => modules.codecs.codecFor('noted.note')!.decode({
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': text},
            ],
          },
        },
      ],
    },
  }, 1);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_closed_open');
    final data = await Directory('${root.path}/app').create();
    final pages = await Directory('${root.path}/app/pages').create();
    modules = buildModules();
    store = PageStore(pages);
    nb = Notebook(
      store,
      modules,
      saveDelay: const Duration(hours: 1), // saved by flush()
      bindersFile: File('${data.path}/binders.json'),
      recoveryDirectory: Directory('${data.path}/recovery'),
      watchFiles: true,
      watchDebounce: const Duration(milliseconds: 50),
    );
    await nb.load();
    pageId = nb.currentId!;
    const codec = AiCodec();
    nb.current!.insertBox(
      BoxRecord.create(
        id: 'aibox',
        typeId: aiBoxTypeId,
        dataVersion: codec.dataVersion,
        bounds: const Bounds(40, 40, 400, 120),
        data: RawJson.encode(codec.encode(codec.create())),
        snapshotText: '',
        rev: 'r0',
      ),
    );
    note = nb.current!.createBoxAt(const Bounds(10, 300, 0, 0)).id;
    nb.current!.commit(note, typed('saved'));
    await nb.flush();
    File('${data.path}/noted-running.lock').writeAsStringSync('');
    service = AiAccessService(dataFolder: data);
    code = await service.connect('aibox', role: AiCodeRole.writer, label: 'Other process');
    service.store.approveCode(parseAiToken(code)!.id);
    await service.setWriterPermission('aibox', AiWriterPermission.append);
    await service.setClosedWrites('aibox', true);
    child = await Process.start(
      'dart',
      ['run', 'test/support/closed_write_child.dart', data.path, 'aibox', code, 'append', 'from the AI', 'pause-replace', 'pause-published'],
      workingDirectory: '../packages/noted_mcp',
      runInShell: Platform.isWindows,
    );
    unawaited(child.stderr.drain<void>());
    lines = StreamIterator(child.stdout.transform(utf8.decoder).transform(const LineSplitter()));
  });

  tearDown(() async {
    await child.stdin.close();
    if (Platform.isWindows) {
      Process.runSync('taskkill', ['/PID', '${child.pid}', '/T', '/F']);
    } else {
      child.kill();
    }
    service.dispose();
    nb.dispose();
    await deleteTestFolder(root);
  });

  // The child's next line that starts with [prefix].
  Future<String> line(String prefix) async {
    while (await lines.moveNext().timeout(const Duration(seconds: 120))) {
      if (lines.current.startsWith(prefix)) return lines.current;
    }
    fail('the child ended without "$prefix"');
  }

  // Lets the write go on until it has ended: its answer. It stops once per try
  // before the replace, and once after the publish.
  Future<({bool error, String text})> finish() async {
    while (true) {
      final said = await line('');
      if (said == 'at-replace' || said == 'at-published') child.stdin.writeln('go');
      if (!said.startsWith('result:')) continue;
      final result = jsonDecode(said.substring('result:'.length)) as Map;
      return (error: result['error']! as bool, text: result['text']! as String);
    }
  }

  String onDisk() => File(store.pathFor(pageId)).readAsStringSync();

  // Both edits are in the page, once each, with no version conflict; and no
  // conflict copy is left once Noted has looked at the folder. [asideMayStay]:
  // the server couldn't check its publish, so what it moved aside may wait for
  // Noted's sweep, with the page's bytes from before the write.
  Future<void> bothSurvive({String? asideMayStay}) async {
    await nb.checkFile(store.pathFor(pageId));
    await nb.flush();
    List<String> kept() => [
      for (final f in store.directory.listSync())
        if (f.path.contains('-conflict-') || f.path.contains('NOTED-MCP'))
          if (asideMayStay == null || !f.path.endsWith(verifiedSuffix)) f.path,
    ];
    await until(() => kept().isEmpty);
    for (final f in store.directory.listSync().whereType<File>()) {
      if (f.path.endsWith(verifiedSuffix)) expect(f.readAsStringSync(), asideMayStay, reason: f.path);
    }
    await nb.flush();
    final saved = await PageStore(store.directory).load(pageId);
    for (final (page, where) in [(saved, 'the file'), (nb.current!.page, 'the screen')]) {
      expect((page.node(note)! as BoxRecord).snapshotText, 'typed', reason: where);
      expect('from the AI'.allMatches((page.node('aibox')! as BoxRecord).data!.text), hasLength(1), reason: where);
      expect([for (final n in page.nodes.whereType<BoxRecord>()) if (n.isConflicted) n.id], isEmpty, reason: where);
    }
  }

  const limit = Timeout(Duration(minutes: 4));

  test("typing saved before the write's publish", () async {
    await line('at-replace');
    nb.current!.commit(note, typed('typed'));
    await nb.flush();
    expect(onDisk(), allOf(contains('typed'), isNot(contains('from the AI'))));
    child.stdin.writeln('go');
    final r = await finish();
    expect(r.error, isFalse, reason: r.text);
    await bothSurvive();
  }, timeout: limit);

  test("typing saved between the write's publish and its check", () async {
    await line('at-replace');
    nb.current!.commit(note, typed('typed'));
    final before = onDisk();
    expect(before, isNot(contains('from the AI')));
    child.stdin.writeln('go');
    await line('at-published');
    expect(onDisk(), allOf(contains('from the AI'), isNot(contains('typed'))));
    await nb.flush();
    expect(onDisk(), allOf(contains('from the AI'), contains('typed')), reason: 'the save took the write in');
    child.stdin.writeln('go');
    // The page no longer holds the bytes it published.
    expect(await finish(), (error: true, text: aiPublicationUnsureText));
    await bothSurvive(asideMayStay: before);
  }, timeout: limit);

  test("typing saved after the write's check", () async {
    await line('at-replace');
    nb.current!.commit(note, typed('typed'));
    child.stdin.writeln('go');
    final r = await finish();
    expect(r.error, isFalse, reason: r.text);
    expect(onDisk(), allOf(contains('from the AI'), isNot(contains('typed'))));
    await nb.flush();
    expect(onDisk(), allOf(contains('from the AI'), contains('typed')));
    await bothSurvive();
  }, timeout: limit);
}
