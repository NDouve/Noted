// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show codeOf, idWriter, readLog, token, writeStore;
import 'fixture.dart';
import 'support/unreadable_file.dart';

/// Whether this runs as root (a container), whom read-only files don't stop.
final bool _root = !Platform.isWindows && '${Process.runSync('id', ['-u']).stdout}'.trim() == '0';

// A retried append with an `entry_id` lands once (run 2026-12-13-02, task 1):
// the closed server, and what it sends to the app. Two server processes are in
// stdio_test.dart.
void main() {
  late Directory root;
  late Directory data;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_entry');
    data = writeFixture(root);
    writeStore(
      data,
      [codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer')],
      {
        'aiA': {'closedWrites': true, 'writerPermission': 'full'},
      },
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  File page() => File('${data.path}/pages/${Ids.aiOpen}.canvas');
  File serverLog() => File('${data.path}/$aiMcpLogFileName');
  File appLog() => File('${data.path}/$aiEntriesFileName');

  const content = 'wombat entry';
  int copies() => content.allMatches(_snapshot(page())).length;

  Future<ToolOutput> append({
    String id = 'e1',
    String text = content,
    String mode = 'append',
    Future<void> Function(int attempt)? beforeReplace,
    DateTime Function()? clock,
  }) => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    beforeClosedReplace: beforeReplace,
    closedClock: clock,
  ).writeBox(boxId: 'aiA', code: token(idWriter), mode: mode, content: text, entryId: id);

  List<AiEntryRow> rows() => serverLog().existsSync() ? parseAiEntryRows(serverLog().readAsStringSync()) : const [];

  // The log without its `landed` rows: the server stopped between the publish
  // and the row.
  void dropLanded() {
    final kept = [
      for (final line in serverLog().readAsLinesSync())
        if (parseAiEntryRow(line)?.state != AiEntryState.landed) line,
    ];
    serverLog().writeAsStringSync('${kept.join('\n')}\n');
  }

  // A row the app left for the same entry.
  void appRow(AiEntryState state, {String? before, String? after}) => appLog().writeAsStringSync(
    '${jsonEncode(AiEntryRow(time: DateTime.now(), code: idWriter, box: 'aiA', entry: 'e1', content: aiEntryContentHash(content), attempt: 'app1', state: state, before: before, after: after).toJson())}\n',
  );

  void userEdits() {
    final p = readPage(page().readAsStringSync());
    final b = p.node('aiA')! as BoxRecord;
    final d = (b.data!.decode()! as Map).cast<String, Object?>();
    final next = applyAiWrite(d, const AiWrite(connectionId: 'x', content: 'a user line', mode: AiWriteMode.append));
    page().writeAsStringSync(
      writePage(
        p.replaceNode(
          b.withContent(data: RawJson.encode(next), dataVersion: 1, snapshotText: '${b.snapshotText}\na user line', newRev: 'user'),
        ),
      ),
    );
  }

  test('a retried append lands once and answers with the revision it landed at, not the box\'s current one', () async {
    final first = await append();
    expect(first.isError, isFalse, reason: first.text);
    final landedAt = RegExp(r'revision: ([0-9a-f]{16})').firstMatch(first.text)![1];
    expect((await append()).text, 'Already written. revision: $landedAt');
    userEdits();
    final before = page().readAsStringSync();
    final again = await append();
    expect(again.isError, isFalse);
    expect(again.text, 'Already written. revision: $landedAt');
    expect(page().readAsStringSync(), before);
    expect(copies(), 1);
    expect((await append(id: 'e2')).text, startsWith('Written to box aiA.'), reason: 'another id is another entry');
    expect(copies(), 2);
  });

  test('a crash between the started row and the publish: the retry lands', () async {
    await expectLater(append(beforeReplace: (_) => throw StateError('crash')), throwsStateError);
    expect([for (final r in rows()) r.state], [AiEntryState.started]);
    expect(copies(), 0);
    expect((await append()).text, startsWith('Written to box aiA.'));
    expect(copies(), 1);
  });

  // The publish of the page lands and loses its answer (a network folder).
  for (final readable in [true, false]) {
    test('an append whose publish lands and then fails, the page ${readable ? 'readable' : 'held'}: written once, its row kept', () async {
      addTearDown(() {
        debugPublishAsAndroid = null;
        nonLinkPublisher = null;
      });
      var landed = false;
      debugPublishAsAndroid = true;
      nonLinkPublisher = (from, to, hook, {bool retainLink = false}) {
        hook?.call();
        if (FileSystemEntity.typeSync(to) != FileSystemEntityType.notFound) return false;
        File(from).renameSync(to);
        if (!to.endsWith('${Ids.aiOpen}.canvas')) return true;
        landed = true;
        throw const FileSystemException('lost', null, OSError('', 64));
      };
      final first = await IOOverrides.runZoned(
        append,
        createFile: (p) {
          final real = Zone.root.run(() => File(p));
          return !readable && landed && p.endsWith('${Ids.aiOpen}.canvas') ? UnreadableFile(real) : real;
        },
      );
      expect(landed, isTrue);
      if (readable) {
        expect(first.text, startsWith('Written to box aiA.'));
      } else {
        expect(first.text, contains('may have been saved'));
      }
      expect([for (final r in rows()) r.state], [AiEntryState.started, if (readable) AiEntryState.landed]);
      debugPublishAsAndroid = nonLinkPublisher = null;
      expect((await append()).text, startsWith('Already written.'));
      expect(copies(), 1);
    });
  }

  test('a crash between the publish and the landed row: the retry is a duplicate, and the row is added', () async {
    await append();
    dropLanded();
    expect((await append()).text, startsWith('Already written.'));
    expect(copies(), 1);
    expect(rows().last.state, AiEntryState.landed);
  });

  test('a crash, then a user edit: the server cannot tell, says so and writes nothing', () async {
    await append();
    dropLanded();
    userEdits();
    final before = page().readAsStringSync();
    final out = await append();
    expect(out.isError, isTrue);
    expect(out.text, aiEntryUnsureText);
    expect(page().readAsStringSync(), before);
  });

  test('other content under the same id, a bad id and a replace with an id are refused', () async {
    await append();
    final before = page().readAsStringSync();
    expect((await append(text: 'something else')).text, aiEntryOtherContentText);
    expect((await append(id: 'no spaces')).text, aiEntryIdText);
    expect((await append(id: 'a' * 65)).text, aiEntryIdText);
    expect((await append(id: 'e9', mode: 'replace')).text, aiEntryAppendOnlyText);
    expect(page().readAsStringSync(), before);
  });

  test('after 24 hours the id counts as new (regression guard)', () async {
    await append();
    final later = await append(clock: () => DateTime.now().add(const Duration(hours: 24, minutes: 1)));
    expect(later.text, startsWith('Written to box aiA.'));
    expect(copies(), 2);
  });

  test('a withdrawn code is refused with no word about the entry', () async {
    await append();
    writeStore(data, [
      codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer', revoked: DateTime.utc(2026, 2, 1)),
    ]);
    final out = await append();
    expect(out.isError, isTrue);
    expect(out.text, contains('The code or alias is not valid'));
    expect(out.text, isNot(contains('written')));
  });

  test('a started row that cannot be written: busy, and the page file is unchanged', () async {
    await append(id: 'e0', text: 'first');
    final before = page().readAsStringSync();
    Future<void> writable(bool yes) async => Platform.isWindows
        ? await Process.run('attrib', [yes ? '-R' : '+R', serverLog().path.replaceAll('/', r'\')])
        : await Process.run('chmod', [yes ? '644' : '444', serverLog().path]);
    await writable(false);
    try {
      final out = await append();
      expect(out.isError, isTrue);
      expect(out.text, aiEntryLogText);
      expect(page().readAsStringSync(), before);
    } finally {
      await writable(true);
    }
    expect((await append()).text, startsWith('Written to box aiA.'));
  }, skip: _root ? 'root writes read-only files' : false);

  test('a log that is there but cannot be read is never taken as empty: busy', () async {
    Directory(appLog().path).createSync();
    final before = page().readAsStringSync();
    expect((await append()).text, aiEntryLogText);
    expect(page().readAsStringSync(), before);
  });

  test('an entry the app landed is a duplicate here; one it started or kept needs Noted open', () async {
    appRow(AiEntryState.landed, after: '00000000000000aa');
    expect((await append()).text, 'Already written. revision: 00000000000000aa');
    for (final state in [AiEntryState.started, AiEntryState.kept]) {
      appRow(state);
      final out = await append();
      expect(out.isError, isTrue, reason: state.wire);
      expect(out.text, aiEntryOpenNotedText);
    }
    expect(copies(), 0);
    appRow(AiEntryState.voided);
    expect((await append()).text, startsWith('Written to box aiA.'));
  });

  test('no content is in the log', () async {
    await append();
    final text = serverLog().readAsStringSync();
    expect(text, isNot(contains('wombat')));
    expect(rows().first.toJson().keys, {'t', 'code', 'box', 'entry', 'content', 'attempt', 'state', 'before', 'after'});
    expect([for (final e in readLog(data)) e.op], ['write_entry', 'write_entry', 'write_box']);
  });

  group('over the link', () {
    Future<FakeNoted> app(List<String> features) async {
      final f = await FakeNoted.start(data, features: features);
      addTearDown(() async {
        await f.close();
        final file = File('${data.path}/$aiLinkFileName');
        if (file.existsSync()) file.deleteSync();
      });
      return f;
    }

    test('an app that does not list entry1 is sent nothing', () async {
      final f = await app([aiLinkFeatureRevision]);
      final out = await append();
      expect(out.isError, isTrue);
      expect(out.text, aiEntryNotSupportedText);
      expect(f.lines, isEmpty);
    });

    test('an app that lists it gets the entry_id, and its answers are told as they are', () async {
      final f = await app(aiLinkFeatures);
      f.answer = (r) => const AiLinkWritten(box: 'aiA', revision: 'abcdef0123456789', duplicate: true).encode();
      expect((await append()).text, 'Already written. revision: abcdef0123456789');
      expect((f.requests.single as AiLinkWriteBox).entryId, 'e1');
      for (final text in [aiKeptText, aiEntryUnsureText, aiReplaceUnsureText]) {
        f.answer = (r) => AiLinkResponse.error(AiLinkCode.saveFailed, text).encode();
        expect((await append()).text, text);
      }
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.saveFailed, 'made up').encode();
      expect((await append()).text, contains('Nothing was changed'));
    });
  });

  test('the write_box tool lists entry_id', () {
    expect(jsonEncode(NotedMcpServer.writeBoxTool.inputSchema.properties), contains('entry_id'));
    expect(NotedMcpServer.writeBoxTool.inputSchema.required, isNot(contains('entry_id')));
    expect(NotedMcpServer.writeBoxTool.description, contains('entry_id'));
  });
}

// The stored text of box aiA.
String _snapshot(File f) => (readPage(f.readAsStringSync()).node('aiA')! as BoxRecord).snapshotText;
