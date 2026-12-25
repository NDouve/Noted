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
      ['run', 'test/support/closed_write_child.dart', data.path, 'aibox', code, 'append', 'from the AI', 'pause-replace'],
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

  Future<void> finish() async {
    // It stops once per try, before the replace.
    while (true) {
      final said = await line('');
      if (said == 'at-replace') child.stdin.writeln('go');
      if (!said.startsWith('result:')) continue;
      final result = jsonDecode(said.substring('result:'.length)) as Map;
      expect(result['error'], isFalse, reason: '${result['text']}');
      return;
    }
  }

  Future<void> bothSurvive() async {
    await nb.checkFile(store.pathFor(pageId));
    await nb.flush();
    final saved = await PageStore(store.directory).load(pageId);
    for (final (page, where) in [(saved, 'the file'), (nb.current!.page, 'the screen')]) {
      expect((page.node(note)! as BoxRecord).snapshotText, 'typed', reason: where);
      expect((page.node('aibox')! as BoxRecord).data!.text, contains('from the AI'), reason: where);
      expect([for (final n in page.nodes.whereType<BoxRecord>()) if (n.isConflicted) n.id], isEmpty, reason: where);
    }
    final kept = [for (final f in store.directory.listSync()) if (f.path.contains('-conflict-') || f.path.contains('NOTED-MCP')) f.path];
    expect(kept, isEmpty);
  }

  test('typing not saved when the write lands', () async {
    await line('at-replace');
    nb.current!.commit(note, typed('typed'));
    child.stdin.writeln('go');
    await finish();
    expect(File(store.pathFor(pageId)).readAsStringSync(), contains('from the AI'));
    await bothSurvive();
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('typing saved between the write\'s read and its replace', () async {
    await line('at-replace');
    nb.current!.commit(note, typed('typed'));
    await nb.flush();
    child.stdin.writeln('go');
    await finish();
    await bothSurvive();
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('typing saved while the write lands', () async {
    await line('at-replace');
    nb.current!.commit(note, typed('typed'));
    child.stdin.writeln('go');
    await Future.wait([nb.flush(), finish()]);
    await bothSurvive();
  }, timeout: const Timeout(Duration(minutes: 4)));
}
