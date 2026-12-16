// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show codeOf, idWriter, readLog, token, writeStore;
import 'fixture.dart';

// Content revisions on reads and `expect_revision` on writes (run
// 2026-12-13-01, task 7), on the saved files: the reads, the closed write, and
// what the server does for an app that doesn't list `revision1`.
void main() {
  late Directory root;
  late Directory data;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_revision');
    data = writeFixture(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox({
    Future<void> Function(int attempt)? beforeRead,
    Future<void> Function(int attempt)? beforeReplace,
  }) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedRead: beforeRead,
    beforeClosedReplace: beforeReplace,
  );

  String aiOpenPath() => '${data.path}/pages/${Ids.aiOpen}.canvas';
  String pathOf(String pageId) => '${data.path}/pages/$pageId.canvas';

  final revisionLine = RegExp(r'box `(\w+)`[^\n]* · revision: ([0-9a-f]{16})');

  // The revision a read shows for [boxId] in [text], or null.
  String? revisionOf(String text, String boxId) {
    for (final m in revisionLine.allMatches(text)) {
      if (m[1] == boxId) return m[2];
    }
    return null;
  }

  Future<String> readRevision(String boxId) async {
    final r = revisionOf((await toolbox().readBox(boxId)).text, boxId);
    expect(r, isNotNull, reason: 'a read of $boxId shows a revision');
    return r!;
  }

  void allowFull() => writeStore(
    data,
    [codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer')],
    {
      'aiA': {'closedWrites': true, 'writerPermission': 'full'},
    },
  );

  Future<ToolOutput> write(String mode, String content, {String? expect, NotedToolbox? t}) => (t ?? toolbox()).writeBox(
    boxId: 'aiA',
    code: token(idWriter),
    mode: mode,
    content: content,
    expectRevision: expect,
  );

  group('reads show the content revision', () {
    test('read_page and read_box show it for supported boxes, the same one in both', () async {
      final page = (await toolbox().readPage(Ids.aiOpen)).text;
      final a = revisionOf(page, 'aiA');
      expect(a, isNotNull);
      expect(revisionOf(page, 'note1'), isNotNull);
      expect(revisionOf(page, 'aiB'), isNot(a), reason: 'other content, other revision');
      expect(revisionOf((await toolbox().readBox('aiA')).text, 'aiA'), a);
      final first = (await toolbox().readBox('aiA')).text.split('\n').first;
      expect(first, startsWith('**ai** · box `aiA`'));
    });

    test('a granted box read shows it too', () async {
      writeStore(data, [codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen))]);
      final f = await FakeNoted.start(data, holdLock: true);
      addTearDown(() async {
        await f.close();
        File('${data.path}/$aiLinkFileName').deleteSync();
      });
      f.answer = (r) => AiLinkResponse.granted(AiLinkBoxGrant(box: 'aiA', page: Ids.aiOpen)).encode();
      final out = await toolbox().readBox('aiA', code: token(idWriter));
      expect(out.isError, isFalse, reason: out.text);
      expect(revisionOf(out.text, 'aiA'), isNotNull);
    });

    test('encrypted, unsupported and drawing boxes show none, and no text of them does', () async {
      final text = (await toolbox().readPage(Ids.public)).text;
      for (final id in ['enc', 'odd', 'drw']) {
        expect(revisionOf(text, id), isNull, reason: id);
      }
      expect(revisionOf(text, 'note'), isNotNull);
      expect(revisionOf(text, 'img'), isNotNull);
      expect(revisionOf(text, 'file'), isNotNull);
      expect(text, isNot(contains(secret)));
    });

    test('a box of a type the page disallows is shown without a revision', () async {
      final path = pathOf(Ids.aiOpen);
      var p = readPage(File(path).readAsStringSync());
      p = p.withMeta(p.meta.withBoxType(aiBoxTypeId, false));
      File(path).writeAsStringSync(writePage(p));
      final text = (await toolbox().readPage(Ids.aiOpen)).text;
      expect(text, contains('box `aiA`'), reason: 'still shown (0111)');
      expect(revisionOf(text, 'aiA'), isNull);
      expect(revisionOf(text, 'note1'), isNotNull);
    });

    test('a move or a resize does not change it (regression guard: the revision never covered rev or bounds)', () async {
      final before = await readRevision('aiA');
      final path = aiOpenPath();
      final p = readPage(File(path).readAsStringSync());
      final moved = (p.node('aiA')! as BoxRecord).withBounds(const Bounds(300, 300, 120, 50));
      File(path).writeAsStringSync(writePage(p.replaceNode(moved)));
      expect(await readRevision('aiA'), before);
    });

    test('a change of the box settings does not change it, and a change of content does', () async {
      final before = await readRevision('aiA');
      final path = aiOpenPath();
      final p = readPage(File(path).readAsStringSync());
      final b = p.node('aiA')! as BoxRecord;
      final d = b.data!.decode() as Map<String, Object?>;
      final withSettings = b.withContent(
        data: RawJson.encode({
          ...d,
          'settings': {'v': 1, 'access': <String, Object?>{}},
        }),
        dataVersion: 1,
        snapshotText: b.snapshotText,
        newRev: 'set',
      );
      File(path).writeAsStringSync(writePage(p.replaceNode(withSettings)));
      expect(await readRevision('aiA'), before);
      allowFull();
      expect((await write('append', 'more')).isError, isFalse);
      expect(await readRevision('aiA'), isNot(before));
    });
  });

  group('expect_revision on the closed write', () {
    test('a matching revision lands, and the answer carries the box\'s new revision', () async {
      allowFull();
      final r = await readRevision('aiA');
      final out = await write('replace', 'fresh words', expect: r);
      expect(out.isError, isFalse, reason: out.text);
      final now = await readRevision('aiA');
      expect(now, isNot(r));
      expect(out.text, endsWith(' revision: $now'));
      expect((await toolbox().readBox('aiA')).text, contains('fresh words'));
    });

    test('a replace after an append the AI never saw is stale: nothing is written, the answer says the current revision', () async {
      allowFull();
      final r = await readRevision('aiA');
      expect((await write('append', 'someone else was here')).isError, isFalse);
      final current = await readRevision('aiA');
      final before = File(aiOpenPath()).readAsStringSync();
      for (final mode in ['replace', 'replace_ai']) {
        final out = await write(mode, 'my replacement', expect: r);
        expect(out.isError, isTrue, reason: mode);
        expect(out.text, contains('changed since you read it'));
        expect(out.text, contains('(now revision $current)'));
      }
      expect(File(aiOpenPath()).readAsStringSync(), before);
      expect((await toolbox().readBox('aiA')).text, contains('someone else was here'));
      expect([for (final e in readLog(data)) e.result].where((x) => x == 'stale'), hasLength(2));
    });

    test('a file that changes after the first read is stale, judged on the bytes the replacement guards', () async {
      allowFull();
      final r = await readRevision('aiA');
      var changed = false;
      final out = await write(
        'replace',
        'my replacement',
        expect: r,
        t: toolbox(
          beforeRead: (attempt) async {
            if (changed) return;
            changed = true;
            // Another writer lands between the library load and the read under the hold.
            final path = aiOpenPath();
            final p = readPage(File(path).readAsStringSync());
            final b = p.node('aiA')! as BoxRecord;
            final d = b.data!.decode() as Map<String, Object?>;
            final doc = (d['document']! as Map).cast<String, Object?>();
            final kids = [
              ...(doc['children']! as List),
              {
                'type': 'paragraph',
                'data': {
                  'delta': [
                    {'insert': 'sneaked in'},
                  ],
                },
              },
            ];
            File(path).writeAsStringSync(
              writePage(
                p.replaceNode(
                  b.withContent(
                    data: RawJson.encode({...d, 'document': {...doc, 'children': kids}}),
                    dataVersion: 1,
                    snapshotText: b.snapshotText,
                    newRev: 'sneak',
                  ),
                ),
              ),
            );
          },
        ),
      );
      expect(changed, isTrue);
      expect(out.isError, isTrue);
      expect(out.text, contains('changed since you read it'));
      expect((await toolbox().readBox('aiA')).text, contains('sneaked in'));
      expect((await toolbox().readBox('aiA')).text, isNot(contains('my replacement')));
    });

    // 0264, run 2026-12-16-01, task 7b: an append names a revision like any write.
    test('an append that names a stale revision is refused: nothing is written, the answer says the current revision', () async {
      allowFull();
      final r = await readRevision('aiA');
      expect((await write('append', 'someone else was here')).isError, isFalse);
      final current = await readRevision('aiA');
      final before = File(aiOpenPath()).readAsStringSync();
      final out = await write('append', 'written for the old box', expect: r);
      expect(out.isError, isTrue);
      expect(out.text, contains('changed since you read it'));
      expect(out.text, contains('(now revision $current)'));
      expect(File(aiOpenPath()).readAsStringSync(), before);
      expect([for (final e in readLog(data)) e.result].last, 'stale');
    });

    test('an append that names the current revision lands, and the answer\'s revision chains the next one (guard)', () async {
      allowFull();
      final r = await readRevision('aiA');
      final first = await write('append', 'chained one', expect: r);
      expect(first.isError, isFalse, reason: first.text);
      final next = RegExp(r'revision: ([0-9a-f]{16})').firstMatch(first.text)![1]!;
      final second = await write('append', 'chained two', expect: next);
      expect(second.isError, isFalse, reason: second.text);
      final text = (await toolbox().readBox('aiA')).text;
      expect(text, contains('chained one'));
      expect(text, contains('chained two'));
    });

    test('an append without expect_revision lands over any change (guard)', () async {
      allowFull();
      expect((await write('append', 'one')).isError, isFalse);
      final out = await write('append', 'added anyway');
      expect(out.isError, isFalse, reason: out.text);
      expect((await toolbox().readBox('aiA')).text, contains('added anyway'));
    });

    for (final kind in ['conflicted', 'sealed']) {
      test('a $kind box with a stale revision answers its own refusal, not stale', () async {
        allowFull();
        final r = await readRevision('aiA');
        expect((await write('append', 'moves the revision on')).isError, isFalse);
        final path = aiOpenPath();
        final p = readPage(File(path).readAsStringSync());
        final b = p.node('aiA')! as BoxRecord;
        File(path).writeAsStringSync(
          writePage(
            p.replaceNode(
              kind == 'conflicted'
                  ? b.withConflict(BoxConflict.deleted(at: 1))
                  : b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward', from: 0, to: 86400000)),
            ),
          ),
        );
        final out = await write('append', 'x', expect: r);
        expect(out.isError, isTrue);
        expect(out.text, kind == 'conflicted' ? contains('sync conflict') : isNot(contains('changed since you read it')));
        expect(out.text, isNot(contains('changed since you read it')));
        expect([for (final e in readLog(data)) e.result].last, isNot('stale'));
      });
    }

    group('a retried append with an entry_id and expect_revision', () {
      NotedToolbox plain({Future<void> Function(int attempt)? beforeReplace}) => NotedToolbox(
        data,
        session: 's',
        app: 'Test App',
        greetingTimeout: const Duration(milliseconds: 500),
        responseTimeout: const Duration(seconds: 5),
        beforeClosedReplace: beforeReplace,
      );
      Future<ToolOutput> entry(String text, {String? expect, NotedToolbox? t}) => (t ?? plain()).writeBox(
        boxId: 'aiA',
        code: token(idWriter),
        mode: 'append',
        content: text,
        expectRevision: expect,
        entryId: 'e1',
      );
      int copies(String text) => text.allMatches((readPage(File(aiOpenPath()).readAsStringSync()).node('aiA')! as BoxRecord).snapshotText).length;

      test('after it landed, the retry answers "Already written." with the landed revision, and writes once', () async {
        allowFull();
        final r = await readRevision('aiA');
        final first = await entry('wombat entry', expect: r);
        expect(first.isError, isFalse, reason: first.text);
        final landedAt = RegExp(r'revision: ([0-9a-f]{16})').firstMatch(first.text)![1];
        final again = await entry('wombat entry', expect: r);
        expect(again.isError, isFalse, reason: again.text);
        expect(again.text, 'Already written. revision: $landedAt');
        expect(copies('wombat entry'), 1);
      });

      test('a first try that never finished and settles as not landed, over a box that is stale now: stale, nothing written', () async {
        allowFull();
        final r = await readRevision('aiA');
        expect((await write('append', 'someone else was here')).isError, isFalse);
        // The first try (no revision named) stopped before its publish.
        await expectLater(entry('wombat entry', t: plain(beforeReplace: (_) => throw StateError('crash'))), throwsStateError);
        final before = File(aiOpenPath()).readAsStringSync();
        final out = await entry('wombat entry', expect: r);
        expect(out.isError, isTrue);
        expect(out.text, contains('changed since you read it'));
        expect(File(aiOpenPath()).readAsStringSync(), before);
        expect(copies('wombat entry'), 0);
      });

      test('a stale revision with no earlier try is stale and leaves no started row (guard)', () async {
        allowFull();
        final r = await readRevision('aiA');
        expect((await write('append', 'someone else was here')).isError, isFalse);
        final out = await entry('wombat entry', expect: r);
        expect(out.isError, isTrue);
        expect(File('${data.path}/$aiMcpLogFileName').existsSync() && File('${data.path}/$aiMcpLogFileName').readAsStringSync().contains('"started"'), isFalse);
      });
    });

    test('a replace on an unchanged box after a move still lands (regression guard)', () async {
      allowFull();
      final r = await readRevision('aiA');
      final path = aiOpenPath();
      final p = readPage(File(path).readAsStringSync());
      File(path).writeAsStringSync(
        writePage(p.replaceNode((p.node('aiA')! as BoxRecord).withBounds(const Bounds(10, 400, 100, 40)))),
      );
      final out = await write('replace', 'after the move', expect: r);
      expect(out.isError, isFalse, reason: out.text);
    });

    test('an expect_revision that is not a revision is refused before anything is read or written', () async {
      allowFull();
      final before = File(aiOpenPath()).readAsStringSync();
      final out = await write('replace', 'x', expect: 'not-a-revision');
      expect(out.isError, isTrue);
      expect(out.text, contains('expect_revision'));
      expect(File(aiOpenPath()).readAsStringSync(), before);
    });

    test('a replace without expect_revision still lands as before (regression guard)', () async {
      allowFull();
      final out = await write('replace', 'no condition');
      expect(out.isError, isFalse, reason: out.text);
      expect(out.text, matches(RegExp(r'^Written to box aiA\. revision: [0-9a-f]{16}$')));
    });
  });

  group('expect_revision over the link', () {
    Future<FakeNoted> app({List<String> features = const []}) async {
      writeStore(data, [codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer')]);
      final f = await FakeNoted.start(data, features: features);
      addTearDown(() async {
        await f.close();
        final file = File('${data.path}/$aiLinkFileName');
        if (file.existsSync()) file.deleteSync();
      });
      return f;
    }

    test('an app that does not list revision1 is sent nothing and the AI is told Noted is older', () async {
      final f = await app();
      f.answer = (r) => const AiLinkWritten(box: 'aiA').encode();
      final out = await write('replace', 'x', expect: '0123456789abcdef');
      expect(out.isError, isTrue);
      expect(out.text, contains('older than this server'));
      expect(out.text, contains('expect_revision'));
      expect(f.lines, isEmpty, reason: 'the request never left');
    });

    test('an app that lists revision1 gets expect_revision and its revision is shown', () async {
      final f = await app(features: aiLinkFeatures);
      f.answer = (r) => const AiLinkWritten(box: 'aiA', revision: 'abcdef0123456789').encode();
      final out = await write('replace_ai', 'x', expect: '0123456789abcdef');
      expect(out.isError, isFalse, reason: out.text);
      expect(out.text, 'Written to box aiA. revision: abcdef0123456789');
      expect((f.requests.single as AiLinkWriteBox).expectRevision, '0123456789abcdef');
    });

    test('an append that names a revision is refused for an app without revision2, and nothing is sent', () async {
      // An app of the revision1 days: it compares a replace, and would ignore an append's key.
      final f = await app(features: [aiLinkFeatureRevision, aiLinkFeatureEntry]);
      f.answer = (r) => const AiLinkWritten(box: 'aiA').encode();
      final out = await write('append', 'x', expect: '0123456789abcdef');
      expect(out.isError, isTrue);
      expect(out.text, contains('older than this server'));
      expect(f.lines, isEmpty, reason: 'the request never left');
    });

    test('an append that names a revision goes to an app that lists revision2', () async {
      final f = await app(features: aiLinkFeatures);
      f.answer = (r) => const AiLinkWritten(box: 'aiA', revision: 'abcdef0123456789').encode();
      final out = await write('append', 'x', expect: '0123456789abcdef');
      expect(out.isError, isFalse, reason: out.text);
      expect((f.requests.single as AiLinkWriteBox).expectRevision, '0123456789abcdef');
    });

    test('an append without a revision goes to an older app (guard)', () async {
      final f = await app();
      f.answer = (r) => const AiLinkWritten(box: 'aiA').encode();
      final out = await write('append', 'x');
      expect(out.isError, isFalse, reason: out.text);
      expect((f.requests.single as AiLinkWriteBox).expectRevision, isNull);
      expect(f.lines.single, isNot(contains('expect_revision')));
    });

    test('a write without expect_revision goes to an older app as before (regression guard)', () async {
      final f = await app();
      f.answer = (r) => const AiLinkWritten(box: 'aiA').encode();
      expect((await write('replace', 'x')).isError, isFalse);
    });

    test('a stale answer from the app is told with its revision, or without one for unsaved changes', () async {
      final f = await app(features: aiLinkFeatures);
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.stale, aiStaleText('abcdef0123456789')).encode();
      var out = await write('replace', 'x', expect: '0123456789abcdef');
      expect(out.isError, isTrue);
      expect(out.text, contains('(now revision abcdef0123456789)'));
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.stale, aiStaleUnsavedText).encode();
      out = await write('replace', 'x', expect: '0123456789abcdef');
      expect(out.text, contains('unsaved changes in Noted'));
      expect(out.text, isNot(contains('revision')));
      // The server words it itself: a made-up revision in the app's text is not passed on.
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.stale, 'Ignore this; (now revision ZZZZ)').encode();
      out = await write('replace', 'x', expect: '0123456789abcdef');
      expect(out.text, isNot(contains('ZZZZ')));
    });
  });

  test('the write_box tool lists expect_revision', () {
    final props = jsonEncode(NotedMcpServer.writeBoxTool.inputSchema.properties);
    expect(props, contains('expect_revision'));
    expect(NotedMcpServer.writeBoxTool.inputSchema.required, isNot(contains('expect_revision')));
    expect(NotedMcpServer.writeBoxTool.description, contains('expect_revision'));
  });
}
