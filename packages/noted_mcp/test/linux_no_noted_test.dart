// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The compiled server on a Linux computer that has no Noted app: over stdio, with
// a HOME of the test's own, as an AI client there starts it.
@TestOn('linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart' show aiRunningLockFileName;

import 'closed_test.dart' show codeOf, token;
import 'fixture.dart';
import 'local_bench.dart';

/// Runs the tests of what `docs/mcp.md` says and the server doesn't do yet:
/// `--dart-define=NOTED_LINUX_FAULTS=true`.
const bool faults = bool.fromEnvironment('NOTED_LINUX_FAULTS');

const String approve = 'Approve this code in Noted first. Open Noted: it will ask you.';
const String needsAlias =
    'needs code_alias: the name the user saved a code under in Noted. Ask the user to save it there. Don\'t ask for a code in the chat.';
const String badCode =
    'The code or alias is not valid: it may be mistyped, revoked or expired. Ask the user to check it in Noted. '
    'Don\'t ask for a code in the chat.';
const String needsRunning = 'This needs Noted running: codes are checked by the app. Open Noted and try again.';

void main() {
  late Directory built;
  late String program;
  late Directory home;
  late Process process;

  setUpAll(() async {
    built = Directory.systemTemp.createTempSync('noted_mcp_compiled');
    program = '${built.path}/noted_mcp';
    final made = await Process.run('dart', ['compile', 'exe', 'bin/noted_mcp.dart', '-o', program]);
    expect(made.exitCode, 0, reason: '${made.stdout}\n${made.stderr}');
  });
  tearDownAll(() => built.deleteSync(recursive: true));

  setUp(() => home = Directory.systemTemp.createTempSync('noted_mcp_home'));
  tearDown(() => home.deleteSync(recursive: true));

  Future<ServerConnection> start([List<String> arguments = const []]) async {
    process = await Process.start(program, arguments, environment: {'HOME': home.path, 'XDG_DATA_HOME': '${home.path}/.local/share'});
    addTearDown(process.kill);
    final client = MCPClient(Implementation(name: 'home-server-client', version: '1'));
    final server = client.connectServer(stdioChannel(input: process.stdout, output: process.stdin));
    await server
        .initialize(
          InitializeRequest(
            protocolVersion: ProtocolVersion.latestSupported,
            capabilities: client.capabilities,
            clientInfo: client.implementation,
          ),
        )
        .timeout(const Duration(seconds: 30));
    server.notifyInitialized();
    return server;
  }

  Future<({bool error, String text})> call(ServerConnection server, String tool, [Map<String, Object?> arguments = const {}]) async {
    final r = await server.callTool(CallToolRequest(name: tool, arguments: arguments)).timeout(const Duration(seconds: 30));
    return (error: r.isError == true, text: (r.content.single as TextContent).text);
  }

  List<String> inHome() => [for (final e in home.listSync(recursive: true)) e.path.substring(home.path.length)]..sort();

  test('with no Noted folder at all, every tool answers, says why it can\'t, and makes no file', () async {
    final server = await start();
    const id = 'a000000000000001';
    final code = 'noted_3000000000000001_${'A' * 43}';

    // What each is answered without a code, and with one nothing here knows of.
    // Null: an empty result, which is no error.
    const steward = 'The steward tools $needsAlias';
    final table = <String, (Map<String, Object?>, String?, String)>{
      'list_pages': ({}, null, approve),
      'search': ({'query': 'x'}, null, approve),
      'read_page': ({'page_id': id}, 'No page with id "$id".', approve),
      'read_box': ({'box_id': 'x'}, 'No box with id "x".', approve),
      'write_box': ({'box_id': 'x', 'content': 'x', 'mode': 'append'}, 'write_box $needsAlias', approve),
      'describe_code': ({}, badCode, needsRunning),
      'merge_requests': ({}, badCode, needsRunning),
      'propose_merge': ({'request_id': 'x', 'content': 'x'}, badCode, needsRunning),
      'steward_info': ({}, steward, approve),
      'list_binder': ({}, steward, approve),
      'read_inbox': ({}, steward, approve),
      'add_inbox_entry': ({'text': 'x', 'type': 'x'}, steward, approve),
      'update_inbox_entry': ({'entry_id': 'e1', 'status': 'x'}, steward, approve),
      'request_delete': ({'page_id': id, 'reason': 'x'}, steward, approve),
      'create_page': ({'title': 'x'}, steward, approve),
      'rename_page': ({'page_id': id, 'title': 'x'}, steward, approve),
      'set_page_layout': ({'page_id': id, 'layout': 'managed'}, steward, approve),
      'move_page': ({'page_id': id}, steward, approve),
      'create_box': ({'page_id': id}, steward, approve),
      'edit_box': ({'page_id': id, 'box_id': 'x'}, steward, approve),
      'move_box': ({'page_id': id, 'box_id': 'x'}, steward, approve),
      'rollover_box': ({'page_id': id, 'box_id': 'x', 'reason': 'x', 'archive_page': id}, steward, approve),
      'request_writer_code': ({}, steward, 'This needs Noted running: codes are issued by the app. Open Noted and try again.'),
    };
    final offered = (await server.listTools(ListToolsRequest())).tools.map((t) => t.name).toSet();
    expect(offered, {...table.keys, 'file_to_inbox'}, reason: 'every tool is in the table');

    for (final MapEntry(key: tool, value: (arguments, without, withCode)) in table.entries) {
      final plain = await call(server, tool, arguments);
      if (without == null) {
        expect(plain.error, isFalse, reason: tool);
        expect(jsonDecode(plain.text), tool == 'search' ? {'query': 'x', 'results': <Object?>[]} : {'pages': <Object?>[]});
      } else {
        expect(plain, (error: true, text: without), reason: tool);
      }
      expect(await call(server, tool, {...arguments, 'code': code}), (error: true, text: withCode), reason: '$tool with a code');
    }
    // What it says is the fault below; here only that nothing is filed.
    expect((await call(server, 'file_to_inbox', {'entry_id': 'e1', 'text': 'x'})).error, isTrue);
    await server.shutdown();
    // A file made on the way out counts too.
    expect(await process.exitCode.timeout(const Duration(seconds: 30)), 0);
    expect(inHome(), isEmpty);
  });

  test('a binder folder set up by hand: Open pages are listed, searched and read; nothing can be filed', () async {
    const open = 'a000000000000001', hidden = 'a000000000000002', guarded = 'a000000000000004', loose = 'a000000000000003';
    final data = Directory('${home.path}/.noted')..createSync();
    final trips = Directory('${home.path}/Trips')..createSync();
    Directory('${data.path}/pages').createSync();
    File('${data.path}/binders.json').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'binders': [trips.path],
      }),
    );
    final binder = Binder.create(id: 'b1', title: 'Trips', color: binderPalette.first).withAiAccess(AiAccess.open);
    File('${trips.path}/$binderFileName').writeAsStringSync(binder.write());
    File('${trips.path}/$open.canvas').writeAsStringSync(writePage(page(open, 'Lisbon zebra')));
    File('${trips.path}/$hidden.canvas').writeAsStringSync(writePage(page(hidden, 'Keys zebra', ai: 'privileged')));
    File('${trips.path}/$guarded.canvas').writeAsStringSync(writePage(page(guarded, 'Form zebra', ai: 'guarded')));
    File('${data.path}/pages/$loose.canvas').writeAsStringSync(writePage(page(loose, 'Loose zebra', ai: 'open')));

    final server = await start();
    final listed = jsonDecode((await call(server, 'list_pages')).text) as Map<String, Object?>;
    expect(
      {for (final p in (listed['pages']! as List<Object?>).cast<Map<String, Object?>>()) (p['title'], p['location'])},
      {('Lisbon zebra', 'Trips'), ('Loose zebra', 'Pages')},
    );
    expect((await call(server, 'search', {'query': 'zebra'})).text, allOf(contains('Lisbon'), isNot(contains('Keys')), isNot(contains('Form'))));
    expect((await call(server, 'read_page', {'page_id': open})).text, startsWith('# Lisbon zebra'));
    for (final id in [hidden, guarded]) {
      expect(await call(server, 'read_page', {'page_id': id}), (error: true, text: 'No page with id "$id".'));
    }
    expect(await call(server, 'file_to_inbox', {'entry_id': 'e1', 'text': 'x'}), (error: true, text: '{"status":"no_filing_access"}'));
    expect(await call(server, 'file_to_inbox', {'entry_id': 'e2', 'text': 'x', 'binder': 'Trips'}), (
      error: true,
      text: '{"status":"no_such_binder"}',
    ));
    expect(File('${trips.path}/$inboxFileName').existsSync(), isFalse);
    await server.shutdown();
  });

  test('with the files only Noted writes, put there by hand: a chosen binder\'s Privileged pages are read and '
      'filed to, and every closed write is still refused without the running lock', () async {
    final b = LocalBench();
    b.choose([b.grant('Trips', file: true)]);
    b.codes(
      more: [codeOf(idWriterA, const AiCodeTarget.box('aiT', page: aiPage), role: 'writer')],
      boxes: {
        'aiT': {'closedWrites': true},
      },
    );
    // The fixture has the file the app makes; a computer without the app has none.
    File('${b.data.path}/$aiRunningLockFileName').deleteSync();
    final server = await start(['--data-dir', b.data.path, '--alias-dir', b.aliasDir.path]);
    expect((await call(server, 'read_page', {'page_id': Ids.binderPriv})).error, isFalse);
    expect(await call(server, 'file_to_inbox', {'entry_id': 'e1', 'text': 'Book the tram.'}), (error: false, text: '{"status":"filed"}'));
    expect(File('${b.folder('Trips')}/$inboxFileName').readAsStringSync(), contains('Book the tram.'));
    final page = b.fileOf('Trips', aiPage);
    expect(await call(server, 'write_box', {'box_id': 'aiT', 'code': token(idWriterA), 'mode': 'append', 'content': 'x'}), (
      error: true,
      text: 'Open Noted once, then try again.',
    ));
    expect(b.fileOf('Trips', aiPage), page);
    await server.shutdown();
  });

  // docs/mcp.md, "Chosen binders": without a grants file every tool answers as if
  // there were no grants, and "Filing to an inbox" gives no_such_binder and
  // no_filing_access for that. With no data folder the answer is instead that
  // another app is using the access log, and to call again, which never helps.
  test('with no Noted folder at all, filing says that no binder may be filed to', () async {
    final server = await start();
    expect(await call(server, 'file_to_inbox', {'entry_id': 'e1', 'text': 'x'}), (error: true, text: '{"status":"no_filing_access"}'));
    expect(await call(server, 'file_to_inbox', {'entry_id': 'e1', 'text': 'x', 'binder': 'Trips'}), (
      error: true,
      text: '{"status":"no_such_binder"}',
    ));
    await server.shutdown();
  }, skip: faults ? false : 'a known fault: run with --dart-define=NOTED_LINUX_FAULTS=true');
}
