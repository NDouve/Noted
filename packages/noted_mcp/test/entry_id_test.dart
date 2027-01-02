// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show DeniedFile, codeOf, idWriter, readLog, token, writeStore;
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

  // The page file's text with the user's line added to the box.
  String editedText() {
    final p = readPage(page().readAsStringSync());
    final b = p.node('aiA')! as BoxRecord;
    final d = (b.data!.decode()! as Map).cast<String, Object?>();
    final next = applyAiWrite(d, const AiWrite(connectionId: 'x', content: 'a user line', mode: AiWriteMode.append));
    return writePage(
      p.replaceNode(
        b.withContent(data: RawJson.encode(next), dataVersion: 1, snapshotText: '${b.snapshotText}\na user line', newRev: 'user'),
      ),
    );
  }

  void userEdits() => page().writeAsStringSync(editedText());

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
      expect(first.text, contains('may have been saved'));
      expect([for (final r in rows()) r.state], [AiEntryState.started]);
      debugPublishAsAndroid = nonLinkPublisher = null;
      // Noted's sweep takes the kept aside away.
      for (final f in page().parent.listSync()) {
        if (f is File && f.path.contains('-NOTED-MCP-')) f.deleteSync();
      }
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

  // The same row as if the try had been for page [page]; null: as an older
  // server wrote it.
  void onPage(String? page) {
    final lines = [
      for (final line in serverLog().readAsLinesSync())
        if (parseAiEntryRow(line) == null)
          line
        else
          jsonEncode({...(jsonDecode(line) as Map).cast<String, Object?>()..remove('page'), 'page': ?page}),
    ];
    serverLog().writeAsStringSync('${lines.join('\n')}\n');
  }

  test('the rows of a try name its page', () async {
    await append();
    expect([for (final r in rows()) r.page], [Ids.aiOpen, Ids.aiOpen]);
  });

  test('a crash after the publish, and the page has another title since: still a duplicate', () async {
    await append();
    dropLanded();
    final p = readPage(page().readAsStringSync());
    page().writeAsStringSync(writePage(p.withMeta(p.meta.withTitle('Another title'))));
    expect((await append()).text, startsWith('Already written.'));
    expect(copies(), 1);
  });

  for (final published in [true, false]) {
    test('a crash ${published ? 'after' : 'before'} the publish of a try for another page: it cannot be told, nothing is written', () async {
      if (published) {
        await append();
        dropLanded();
      } else {
        await expectLater(append(beforeReplace: (_) => throw StateError('crash')), throwsStateError);
      }
      onPage('another');
      final before = page().readAsStringSync();
      expect((await append()).text, aiEntryUnsureText);
      expect(page().readAsStringSync(), before);
    });

    test('a crash ${published ? 'after' : 'before'} the publish, its row without a page: settled by the box, as before', () async {
      if (published) {
        await append();
        dropLanded();
      } else {
        await expectLater(append(beforeReplace: (_) => throw StateError('crash')), throwsStateError);
      }
      onPage(null);
      expect((await append()).text, startsWith(published ? 'Already written.' : 'Written to box aiA.'));
      expect(copies(), 1);
    });
  }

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
    expect(rows().first.toJson().keys, {'t', 'code', 'box', 'entry', 'content', 'attempt', 'state', 'before', 'after', 'page'});
    expect([for (final e in readLog(data)) e.op], ['write_entry', 'write_entry', 'write_box']);
  });

  // 0264, run 2026-12-17-01, task 7b (B2, design-2 R-12): a try that failed
  // before the commit (the page was not touched) is voided, so a retry of the
  // same entry after an independent edit writes; one that failed after it stays
  // `started`, and the retry is unsure.
  group('the try of an entry that fails before or after the commit (rule 7)', () {
    Future<ToolOutput> appendWith({
      Future<void> Function(ClosedWriter w)? onWriter,
      Future<void> Function(int attempt)? beforeReplace,
      Duration? limit,
      DateTime Function()? clock,
      String? entryId = 'e1',
    }) => NotedToolbox(
      data,
      session: 's',
      app: 'Test App',
      greetingTimeout: const Duration(milliseconds: 500),
      responseTimeout: const Duration(seconds: 5),
      beforeClosedReplace: beforeReplace,
      closedClock: clock,
      closedHoldLimit: limit,
      closedRolloverSeam: onWriter == null ? null : (step, w) async => step == 'write-writer' ? await onWriter(w) : null,
    ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: content, entryId: entryId);

    List<AiEntryState> states() => [for (final r in rows()) r.state];

    // The first try fails with [fault]; the box is then edited independently
    // and the same entry sent again: it lands.
    Future<void> failsThenLands(
      Future<ToolOutput> Function() first, {
      Future<void> Function()? repair,
    }) async {
      final out = await first();
      expect(out.isError, isTrue, reason: out.text);
      expect(states(), [AiEntryState.started, AiEntryState.voided], reason: 'the page was never touched: the try is void');
      await repair?.call();
      expect(copies(), 0);
      userEdits();
      final retry = await append();
      expect(retry.isError, isFalse, reason: retry.text);
      expect(retry.text, startsWith('Written to box aiA.'));
      expect(copies(), 1);
    }

    test('busy before the commit: the hold expires while the temporary file is written', () async {
      await failsThenLands(
        () => appendWith(
          limit: const Duration(milliseconds: 600),
          onWriter: (w) async => w.beforeAside = () => Future<void>.delayed(const Duration(milliseconds: 1000)),
        ),
      );
    });

    test('busy before the commit: a page that is not downloaded', () async {
      final path = page().path;
      await failsThenLands(
        () => appendWith(beforeReplace: (_) async => debugMarkDataless(path)),
        repair: () async => debugUnmarkDataless(path),
      );
    });

    test('refused before the commit: the page file is not a plain file', () async {
      final away = File('${page().path}.away');
      await failsThenLands(
        () => appendWith(
          beforeReplace: (_) async {
            page().renameSync(away.path);
            Directory(page().path).createSync();
          },
        ),
        repair: () async {
          Directory(page().path).deleteSync();
          away.renameSync(page().path);
        },
      );
    });

    // Codex 2026-12-17 R-1: the page changed between the first comparison and
    // the move aside, and the writer put the changed file back: nothing was
    // published, so the try is void and the retry lands.
    test('changed after the commit, the changed file put back: the try is void, and the automatic retry lands once', () async {
      final synced = editedText();
      var fired = false;
      final out = await appendWith(
        onWriter: (w) async => w.beforeAside = () async {
          if (fired) return;
          fired = true;
          page().writeAsStringSync(synced);
        },
      );
      expect(fired, isTrue);
      expect(out.isError, isFalse, reason: out.text);
      expect(
        states(),
        [AiEntryState.started, AiEntryState.voided, AiEntryState.started, AiEntryState.landed],
        reason: 'the first try published nothing: it is void, and not a try that cannot be told',
      );
      expect(copies(), 1);
    });

    test('a sharing violation, the commit taken back, then busy: the try is void', () async {
      final holder = <RandomAccessFile>[];
      addTearDown(() {
        for (final h in holder) {
          h.closeSync();
        }
      });
      await failsThenLands(
        () => appendWith(
          limit: const Duration(milliseconds: 250),
          // The page is held open: the move aside fails with a sharing
          // violation until the limit has passed.
          beforeReplace: (_) async => holder.add(page().openSync()),
        ),
        repair: () async => holder.removeLast().closeSync(),
      );
    }, skip: !Platform.isWindows ? 'a held file blocks a rename only on Windows' : false);

    // The system refused the publish and the page was put back: nothing was
    // published. An error that doesn't say so leaves the try `started`.
    for (final (code, certain) in [(32, true), (64, false)]) {
      test('the publish fails with the system error $code and the page is put back: the try is ${certain ? 'void' : 'started'}, and the retry lands once', () async {
        void restore() {
          debugPublishAsAndroid = null;
          nonLinkPublisher = null;
        }

        addTearDown(restore);
        final before = page().readAsStringSync();
        final out = await appendWith(
          onWriter: (w) async {
            w.sharingAsWindows = true;
            debugPublishAsAndroid = true;
            nonLinkPublisher = (from, to, hook, {retainLink = false}) {
              hook?.call();
              if (to.endsWith('${Ids.aiOpen}.canvas') && File(from).readAsStringSync().contains(content)) {
                throw FileSystemException('held', to, OSError('', code));
              }
              if (File(to).existsSync()) return false;
              File(from).renameSync(to);
              return true;
            };
          },
        );
        restore();
        expect(out.isError, isTrue, reason: out.text);
        expect(out.text, certain ? contains('Nothing was changed') : aiPublicationUnsureText);
        expect(page().readAsStringSync(), before);
        expect(states(), [AiEntryState.started, if (certain) AiEntryState.voided]);
        if (certain) userEdits(); // a void try is not settled from the box
        final retry = await append();
        expect(retry.isError, isFalse, reason: retry.text);
        expect(copies(), 1);
      });
    }

    // The system refuses the move aside (access denied) and the page never moved:
    // nothing was changed, and the answer says so.
    test('the move aside is refused by the system: nothing was changed, the try is void, and the retry lands once', () async {
      final before = page().readAsStringSync();
      // By name: Windows may spell the folder's path in another way.
      bool isPage(String p) => p.split(RegExp(r'[\\/]')).last == '${Ids.aiOpen}.canvas';
      var armed = false;
      DeniedFile.renames = 0;
      final out = await IOOverrides.runZoned(
        () => appendWith(
          onWriter: (w) async => w.sharingAsWindows = true,
          beforeReplace: (_) async => armed = true,
        ),
        createFile: (p) {
          final real = Zone.root.run(() => File(p));
          return armed && isPage(p) ? DeniedFile(real, 5) : real;
        },
      );
      expect(DeniedFile.renames, 1, reason: 'the move aside was tried');
      expect(out.isError, isTrue, reason: out.text);
      expect(out.text, contains('Nothing was changed'));
      expect(page().readAsStringSync(), before);
      expect(states(), [AiEntryState.started, AiEntryState.voided]);
      expect((await append()).isError, isFalse);
      expect(copies(), 1);
    });

    // The publish installed the page and reported an error all the same: the
    // answer never says that nothing was changed, whatever the error.
    for (final code in [32, 64]) {
      for (final id in ['e1', null]) {
        test('the publish installs the page, then fails with the system error $code (${id == null ? 'no entry_id' : 'an entry_id'}): it may have been saved', () async {
          void restore() {
            debugPublishAsAndroid = null;
            nonLinkPublisher = null;
          }

          addTearDown(restore);
          final out = await appendWith(
            entryId: id,
            onWriter: (w) async {
              w.sharingAsWindows = true;
              debugPublishAsAndroid = true;
              nonLinkPublisher = (from, to, hook, {retainLink = false}) {
                hook?.call();
                if (File(to).existsSync()) return false;
                final ours = to.endsWith('${Ids.aiOpen}.canvas') && File(from).readAsStringSync().contains(content);
                File(from).renameSync(to);
                if (ours) throw FileSystemException('late', to, OSError('', code));
                return true;
              };
            },
          );
          restore();
          expect(out.isError, isTrue, reason: out.text);
          expect(out.text, aiPublicationUnsureText);
          expect(copies(), 1, reason: 'it was installed');
          expect(states(), [if (id != null) AiEntryState.started]);
          if (id != null) {
            // Noted's sweep takes the kept aside away.
            for (final f in page().parent.listSync()) {
              if (f is File && f.path.contains('-NOTED-MCP-')) f.deleteSync();
            }
            expect((await append()).text, startsWith('Already written.'));
            expect(copies(), 1);
          }
        });
      }
    }

    // The control: after the page was moved aside the try stays `started`.
    test('a failure after the aside moved leaves the try started, and the retry cannot tell (guard)', () async {
      final synced = editedText();
      final out = await appendWith(
        onWriter: (w) async => w.beforePublish = () async {
          // A sync client's file is at the page's path: the publish is refused.
          page().writeAsStringSync(synced);
        },
      );
      expect(out.isError, isTrue, reason: out.text);
      expect(out.text, aiPublicationUnsureText);
      expect(states(), [AiEntryState.started]);
      // Noted's sweep takes the kept aside (a conflict copy) away.
      for (final f in page().parent.listSync()) {
        if (f is File && f.path.contains('-NOTED-MCP-')) f.deleteSync();
      }
      final retry = await append();
      expect(retry.isError, isTrue);
      expect(retry.text, aiEntryUnsureText);
      expect(copies(), 0);
    });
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
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.busy, aiPageAboveUnreadableText).encode();
      expect((await append()).text, aiPageAboveUnreadableText);
      // The app's ask-before-each-write check answers an undecided retry `busy`.
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.busy, aiEntryUnsureText).encode();
      expect((await append()).text, aiEntryUnsureText);
      // A box that began to ask before each write after the app decided not to.
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.busy, aiAskChangedText).encode();
      expect((await append()).text, aiAskChangedText);
      f.answer = (r) => AiLinkResponse.error(AiLinkCode.saveFailed, 'made up').encode();
      expect((await append()).text, contains('Nothing was changed'));
    });
  });

  test('the write_box text: an omitted revision skips the check, and an append that names one needs revision2 (R-5)', () {
    final tool = NotedMcpServer.writeBoxTool.description!;
    expect(tool, isNot(contains('always lands')));
    expect(tool, contains('skips the revision check'));
    expect(tool, contains(aiLinkFeatureRevisionAppend));
    expect(jsonEncode(NotedMcpServer.writeBoxTool.inputSchema.properties!['expect_revision']), contains(aiLinkFeatureRevisionAppend));
  });

  test('the write_box text separates the failures of a conditional write (R-3)', () {
    final tool = NotedMcpServer.writeBoxTool.description!;
    expect(tool, contains('never kept'));
    expect(tool, contains('busy'));
    expect(tool, contains("can't tell whether it was written"));
    expect(tool, contains('may have been saved'));
  });

  test('the write_box tool lists entry_id', () {
    expect(jsonEncode(NotedMcpServer.writeBoxTool.inputSchema.properties), contains('entry_id'));
    expect(NotedMcpServer.writeBoxTool.inputSchema.required, isNot(contains('entry_id')));
    expect(NotedMcpServer.writeBoxTool.description, contains('entry_id'));
  });
}

// The stored text of box aiA.
String _snapshot(File f) => (readPage(f.readAsStringSync()).node('aiA')! as BoxRecord).snapshotText;
