// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart' show NotedToolbox;

import 'ai_test.dart' show FakeNoted, codeR;
import 'closed_test.dart' show codeOf, idWriter, token, writeStore;
import 'fixture.dart';

// The executable itself, over stdio, as Claude Code starts it.
void main() {
  // `dart run` compiles the server at each start, so it is compiled once here.
  late Directory out;
  late String server;
  setUpAll(() async {
    out = Directory.systemTemp.createTempSync('noted_mcp_server');
    server = '${out.path}${Platform.pathSeparator}noted_mcp.dill';
    final r = await Process.run('dart', ['compile', 'kernel', 'bin/noted_mcp.dart', '-o', server], runInShell: true);
    if (r.exitCode != 0) throw StateError('could not compile the server: ${r.stderr}');
  });
  tearDownAll(() {
    try {
      out.deleteSync(recursive: true);
    } on FileSystemException {
      // On Windows a server that is still ending can hold the file.
    }
  });

  Future<ServerConnection> connect(Directory data, {Map<String, String>? environment}) async {
    final process = await Process.start(
      'dart',
      [server, '--data-dir', data.path, '--alias-dir', '${data.path}${Platform.pathSeparator}no-aliases'],
      runInShell: true,
      environment: environment,
    );
    addTearDown(process.kill);
    final client = MCPClient(Implementation(name: 'test client', version: '0.0.1'));
    final connection = client.connectServer(stdioChannel(input: process.stdout, output: process.stdin));
    final init = await connection
        .initialize(
          InitializeRequest(
            protocolVersion: ProtocolVersion.latestSupported,
            capabilities: client.capabilities,
            clientInfo: client.implementation,
          ),
        )
        .timeout(const Duration(seconds: 90));
    expect(init.serverInfo.name, 'noted');
    expect(init.serverInfo.version, '0.19.0');
    expect(init.capabilities.tools, isNotNull);
    connection.notifyInitialized();
    return connection;
  }

  String textOf(CallToolResult r) => (r.content.single as TextContent).text;

  test('a client initializes, lists the eight tools, the steward tools and file_to_inbox, and reads an Open page', () async {
    final root = Directory.systemTemp.createTempSync('noted_mcp_stdio');
    addTearDown(() => root.deleteSync(recursive: true));
    final server = await connect(writeFixture(root));

    final tools = await server.listTools(ListToolsRequest());
    expect(tools.tools.map((t) => t.name).toSet(), {
      'list_pages',
      'read_page',
      'read_box',
      'search',
      'write_box',
      'describe_code',
      'merge_requests',
      'propose_merge',
      'file_to_inbox',
      // The flow and AI box creation ops and the label op are link ops behind
      // create_box and edit_box.
      ...aiLinkStewardOps.where((o) => o != 'create_flow_box' && o != 'edit_flow_box' && o != 'create_ai_box' && o != 'set_box_label'),
    });

    final read = await server.callTool(CallToolRequest(name: 'read_page', arguments: {'page_id': Ids.publicChild}));
    expect(read.isError, isNot(true));
    expect(textOf(read), contains('zebra socks'));

    final off = await server.callTool(CallToolRequest(name: 'read_page', arguments: {'page_id': Ids.hidden}));
    expect(off.isError, isTrue);
    expect(textOf(off), isNot(contains('Hidden')));

    final noCode = await server.callTool(
      CallToolRequest(name: 'write_box', arguments: {'box_id': 'aiA', 'content': 'x', 'mode': 'append'}),
    );
    expect(noCode.isError, isTrue, reason: 'write_box needs a code');

    await server.shutdown();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('read_box gives the range it is asked for', () async {
    final root = Directory.systemTemp.createTempSync('noted_mcp_stdio_range');
    addTearDown(() => root.deleteSync(recursive: true));
    final data = writeFixture(root);
    const id = 'f0000000000000f1';
    final sheet = BoxRecord.create(
      id: 'sheet',
      typeId: 'noted.sheet',
      dataVersion: 1,
      bounds: const Bounds(0, 0, 100, 40),
      data: RawJson.encode({
        'v': 1,
        'sheets': [
          {
            'id': 's',
            'name': 'Budget',
            'rows': [
              ['Rent', 1200],
              ['Food', 300],
            ],
          },
        ],
      }),
      snapshotText: '',
      rev: 'r',
    );
    File('${data.path}/pages/$id.canvas').writeAsStringSync(writePage(page(id, 'Costs', ai: 'open', nodes: [sheet])));
    final server = await connect(data);

    Future<String> read([String? range]) async {
      final r = await server.callTool(CallToolRequest(name: 'read_box', arguments: {'box_id': 'sheet', 'range': ?range}));
      expect(r.isError, isNot(true), reason: textOf(r));
      return textOf(r);
    }

    expect(await read(), contains('\nBudget!A1:B2\n\tA\tB\n1\tRent\t1200\n2\tFood\t300\n'));
    expect(await read('B2'), allOf(contains('\nBudget!B2\n\tB\n2\t300\n'), isNot(contains('Rent'))));
    await server.shutdown();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('NOTED_TOKEN is ignored, and a code call without Noted running says so', () async {
    final root = Directory.systemTemp.createTempSync('noted_mcp_stdio_nolink');
    addTearDown(() => root.deleteSync(recursive: true));
    final server = await connect(writeFixture(root), environment: {'NOTED_TOKEN': codeR});
    final out = await server.callTool(CallToolRequest(name: 'describe_code', arguments: {'code': codeR}));
    expect(out.isError, isTrue);
    expect(textOf(out), startsWith('This needs Noted running'));
    expect(textOf(out), isNot(contains(codeR)));
    await server.shutdown();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('the process sends its own session id and the client name and version to the app', () async {
    final root = Directory.systemTemp.createTempSync('noted_mcp_stdio_link');
    addTearDown(() => root.deleteSync(recursive: true));
    final data = writeFixture(root);
    final fake = await FakeNoted.start(data);
    addTearDown(fake.close);
    fake.answer = (_) => const AiLinkResponse.described(kind: 'box', id: 'aiA', role: 'writer').encode();
    final server = await connect(data);
    final a = await server.callTool(CallToolRequest(name: 'describe_code', arguments: {'code': codeR}));
    expect(a.isError, isNot(true));
    await server.callTool(CallToolRequest(name: 'describe_code', arguments: {'code': codeR}));
    expect(fake.requests, hasLength(2));
    for (final r in fake.requests) {
      expect(r.app, 'test client 0.0.1');
      expect(r.session.length, greaterThanOrEqualTo(43), reason: '32 random bytes in base64url');
    }
    expect(fake.requests[0].session, fake.requests[1].session, reason: 'one session per process');
    await server.shutdown();
  }, timeout: const Timeout(Duration(minutes: 3)));

  // Regression guard (it passes without the server's own check too: the tool's
  // input schema already makes the library refuse a non-string): an
  // expect_revision that is not a string is refused for every mode, and the
  // write does not land.
  test('an expect_revision that is not a string is refused, not dropped: the write does not land', () async {
    final root = Directory.systemTemp.createTempSync('noted_mcp_stdio_expect');
    addTearDown(() => root.deleteSync(recursive: true));
    final data = writeFixture(root);
    writeStore(
      data,
      [codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer')],
      {
        'aiA': {'closedWrites': true, 'writerPermission': 'full'},
      },
    );
    final file = File('${data.path}/pages/${Ids.aiOpen}.canvas');
    final before = file.readAsStringSync();
    final server = await connect(data);
    for (final mode in ['replace', 'append']) {
      for (final bad in <Object>[
        7,
        1234567890123456, // reads as 16 hex characters once turned to text
        true,
        {'a': 1},
        ['0123456789abcdef'],
      ]) {
        final out = await server.callTool(
          CallToolRequest(
            name: 'write_box',
            arguments: {'box_id': 'aiA', 'code': token(idWriter), 'mode': mode, 'content': 'x', 'expect_revision': bad},
          ),
        );
        expect(out.isError, isTrue, reason: '$mode $bad');
        expect(textOf(out), contains('expect_revision'));
      }
    }
    expect(file.readAsStringSync(), before, reason: 'nothing was written');
    await server.shutdown();
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('two server processes with the same entry: one copy, and a retry in a third is a duplicate', () async {
    final root = Directory.systemTemp.createTempSync('noted_mcp_stdio_entry');
    addTearDown(() => root.deleteSync(recursive: true));
    final data = writeFixture(root);
    writeStore(
      data,
      [codeOf(idWriter, const AiCodeTarget.box('aiA', page: Ids.aiOpen), role: 'writer')],
      {
        'aiA': {'closedWrites': true},
      },
    );
    const entry = 'wombat entry';
    Future<CallToolResult> appendBy(ServerConnection server) => server.callTool(
      CallToolRequest(
        name: 'write_box',
        arguments: {'box_id': 'aiA', 'code': token(idWriter), 'mode': 'append', 'content': entry, 'entry_id': 'e1'},
      ),
    );
    final a = await connect(data);
    // This process is the second server: it has read both logs, with nothing in
    // them, when the other one lands.
    String? byA;
    final out = await NotedToolbox(
      data,
      session: 's',
      beforeClosedReplace: (attempt) async {
        if (attempt == 0) byA = textOf(await appendBy(a));
      },
    ).writeBox(boxId: 'aiA', code: token(idWriter), mode: 'append', content: entry, entryId: 'e1');
    expect(byA, startsWith('Written to box aiA.'));
    expect(out.text, startsWith('Already written.'), reason: 'its swap failed and its second try read the other one\'s rows');
    final rows = parseAiEntryRows(File('${data.path}/$aiMcpLogFileName').readAsStringSync());
    expect([for (final r in rows) r.state], [AiEntryState.started, AiEntryState.started, AiEntryState.landed, AiEntryState.voided]);
    expect(rows.last.attempt, rows.first.attempt, reason: 'it cancelled its own try only');
    await a.shutdown();
    final b = await connect(data);
    expect(textOf(await appendBy(b)), startsWith('Already written.'));
    await b.shutdown();
    final box = readPage(File('${data.path}/pages/${Ids.aiOpen}.canvas').readAsStringSync()).node('aiA')! as BoxRecord;
    expect(entry.allMatches(box.snapshotText), hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 4)));
}
