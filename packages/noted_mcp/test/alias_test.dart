// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart'
    show codeOf, idReader, idWriter, readLog, token, writeStore;
import 'fixture.dart';
import 'running_lock.dart';

// Code aliases (0272, server 0.14.0): an AI passes a name, the server resolves
// it from the alias store (read only), and no code is in any answer, frame or
// log. Every store here is a scratch folder passed explicitly: the server
// library has no default.
void main() {
  late Directory root;
  late Directory data;
  late Directory aliasDir;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_alias');
    data = writeFixture(root);
    aliasDir = Directory('${root.path}/aliases')..createSync();
  });
  tearDown(() => root.deleteSync(recursive: true));

  const idRevoked = '3000000000000011';
  const idExpired = '3000000000000012';

  void writeAliases(Map<String, String> aliases, {Directory? into}) {
    File('${(into ?? aliasDir).path}/$aiAliasFileName').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'aliases': {
          for (final e in aliases.entries)
            e.key: {'code': e.value, 'created': '2026-01-01T00:00:00Z'},
        },
      }),
    );
  }

  late InitializeResult lastInit;

  Future<ServerConnection> connect({
    Directory? aliases,
    bool noStore = false,
  }) async {
    final toServer = StreamController<List<int>>();
    final toClient = StreamController<List<int>>();
    NotedMcpServer(
      stdioChannel(input: toServer.stream, output: toClient.sink),
      dataDir: data,
      aliasDir: noStore ? null : (aliases ?? aliasDir),
      session: 's',
      greetingTimeout: const Duration(milliseconds: 500),
      responseTimeout: const Duration(seconds: 5),
    );
    final client = MCPClient(
      Implementation(name: 'test client', version: '0.0.1'),
    );
    final server = client.connectServer(
      stdioChannel(input: toClient.stream, output: toServer.sink),
    );
    lastInit = await server.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: client.capabilities,
        clientInfo: client.implementation,
      ),
    );
    server.notifyInitialized();
    addTearDown(() async {
      await toServer.close();
      await toClient.close();
    });
    return server;
  }

  Future<({String text, bool error})> call(
    ServerConnection s,
    String tool,
    Map<String, Object?> args,
  ) async {
    final r = await s.callTool(CallToolRequest(name: tool, arguments: args));
    return (
      text: r.content.whereType<TextContent>().map((c) => c.text).join('\n'),
      error: r.isError == true,
    );
  }

  Future<FakeNoted> fake({
    FutureOr<String?> Function(AiLinkRequest)? answer,
  }) async {
    final f = await FakeNoted.start(data, features: const [aiLinkFeatureAlias]);
    if (answer != null) f.answer = answer;
    addTearDown(() async {
      await f.close();
      final file = File('${data.path}/$aiLinkFileName');
      if (file.existsSync()) file.deleteSync();
    });
    return f;
  }

  final codeWriter = token(idWriter);
  final codeReader = token(idReader);

  group('a call with code_alias', () {
    test('writes while Noted runs: the alias never crosses the link, the code is in no answer', () async {
      writeAliases({'Feedback chat': codeWriter});
      final f = await fake(
        answer: (_) => const AiLinkResponse.written(box: 'aiA').encode(),
      );
      final s = await connect();
      final r = await call(s, 'write_box', {
        'box_id': 'aiA',
        'code_alias': 'Feedback chat',
        'content': 'hi',
        'mode': 'append',
      });
      expect(r.error, isFalse, reason: r.text);
      expect(r.text, 'Written to box aiA.');
      final req = f.requests.single as AiLinkWriteBox;
      expect(req.code, codeWriter, reason: 'the app checks the real code');
      final wire = utf8.decode(f.received);
      expect(wire, isNot(contains('code_alias')));
      expect(wire, isNot(contains('Feedback chat')));
      expect(r.text, isNot(contains(codeWriter)));
    });

    test('reads while Noted is closed, and the access log has the code id, never the key', () async {
      writeStore(data, [
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.public)),
      ]);
      writeAliases({'Reader one': codeReader});
      final s = await connect();
      final r = await call(s, 'read_box', {
        'box_id': 'aiA',
        'code_alias': 'Reader one',
      });
      expect(r.error, isFalse, reason: r.text);
      expect(r.text, contains('okapi from A'));
      final log = readLog(data);
      expect(log.single.code, idReader);
      final raw = File('${data.path}/$aiMcpLogFileName').readAsStringSync();
      expect(raw, isNot(contains('abcdefghijklmnopqrstuvwxyz')));
      expect(raw, isNot(contains('Reader one')));
    });

    test('a name is trimmed and compared exactly', () async {
      writeStore(data, [
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.public)),
      ]);
      writeAliases({'Reader one': codeReader});
      final s = await connect();
      expect(
        (await call(s, 'read_box', {
          'box_id': 'aiA',
          'code_alias': '  Reader one ',
        })).error,
        isFalse,
      );
      expect(
        (await call(s, 'read_box', {
          'box_id': 'aiA',
          'code_alias': 'reader one',
        })).error,
        isTrue,
      );
    });

    test(
      'a save or a revoke is seen on the next call: the store is read afresh',
      () async {
        writeStore(data, [
          codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.public)),
        ]);
        final s = await connect();
        expect(
          (await call(s, 'read_box', {
            'box_id': 'aiA',
            'code_alias': 'Late',
          })).error,
          isTrue,
        );
        writeAliases({'Late': codeReader});
        expect(
          (await call(s, 'read_box', {
            'box_id': 'aiA',
            'code_alias': 'Late',
          })).error,
          isFalse,
        );
        writeAliases({});
        expect(
          (await call(s, 'read_box', {
            'box_id': 'aiA',
            'code_alias': 'Late',
          })).error,
          isTrue,
        );
      },
    );

    test('every tool takes it, and the key is nowhere in any answer or the access log', () async {
      writeStore(data, [
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.public)),
      ]);
      writeAliases({'Reader one': codeReader});
      final s = await connect();
      final tools = (await s.listTools(ListToolsRequest())).tools;
      final texts = <String>[];
      for (final t in tools) {
        final props = t.inputSchema.properties ?? const {};
        // file_to_inbox takes no code: it goes by the user's grants alone.
        expect(props.keys, t.name == 'file_to_inbox' ? isNot(contains('code_alias')) : contains('code_alias'), reason: t.name);
        texts.add(
          (await call(s, t.name, {
            'code_alias': 'Reader one',
            'box_id': 'aiA',
            'page_id': Ids.public,
            'query': 'okapi',
            'content': 'x',
            'mode': 'append',
            'request_id': 'r',
            'title': 't',
            'reason': 'r',
          })).text,
        );
      }
      final all = texts.join('\n');
      expect(all, isNot(contains('abcdefghijklmnopqrstuvwxyz')));
      final logFile = File('${data.path}/$aiMcpLogFileName');
      if (logFile.existsSync()) {
        expect(
          logFile.readAsStringSync(),
          isNot(contains('abcdefghijklmnopqrstuvwxyz')),
        );
      }
    });
  });

  group('an alias that does not resolve', () {
    // The same bytes whatever the reason, for every tool.
    final calls = <(String, Map<String, Object?>)>[
      ('read_box', {'box_id': 'aiA'}),
      ('list_pages', {}),
      ('read_page', {'page_id': Ids.priv}),
      ('search', {'query': 'okapi'}),
      ('write_box', {'box_id': 'aiA', 'content': 'x', 'mode': 'append'}),
      ('describe_code', {}),
      ('merge_requests', {}),
      ('propose_merge', {'request_id': 'r', 'content': 'x'}),
      ('steward_info', {}),
      ('create_box', {'page_id': Ids.binderPriv, 'content': 'x'}),
    ];

    void seed() {
      writeStore(data, [
        codeOf(idReader, const AiCodeTarget.box('aiA', page: Ids.public)),
        codeOf(
          idRevoked,
          const AiCodeTarget.box('aiA', page: Ids.public),
          revoked: DateTime.utc(2026, 2, 1),
        ),
        codeOf(
          idExpired,
          const AiCodeTarget.box('aiA', page: Ids.public),
          expires: DateTime.utc(2026, 1, 3),
        ),
      ]);
      writeAliases({
        'Good': codeReader,
        'Revoked': token(idRevoked),
        'Expired': token(idExpired),
        'Broken': 'noted_not_a_code',
      });
    }

    Future<List<String>> outputs(ServerConnection s, String alias) async {
      final out = <String>[];
      for (final (tool, args) in calls) {
        final r = await call(s, tool, {...args, 'code_alias': alias});
        out.add('$tool: ${r.error} ${r.text}');
      }
      return out;
    }

    Future<void> expectAlike(ServerConnection s, List<String> aliases) async {
      final base = await outputs(s, 'Nobody');
      for (final a in aliases) {
        expect(await outputs(s, a), base, reason: a);
      }
      // Never the app's own word for the cause.
      expect(base.join('\n'), isNot(contains('has expired')));
    }

    // One test per name, so each stays well inside the time limit.
    for (final (i, alias) in ['Revoked', 'Expired', 'Broken', 'bad name!!', '', codeReader, token(idWriter)].indexed) {
      test('alias #$i (revoked, expired, broken, a bad name, empty, or a code given as the alias) reads like an unknown one: Noted closed', () async {
        seed();
        final s = await connect();
        await expectAlike(s, [alias]);
      });
    }

    // One test per name here too: each runs every tool twice.
    for (final alias in ['Revoked', 'Expired', 'Broken', 'bad name!!']) {
      test('the same while Noted runs, whatever the app says of the code: $alias', () async {
        seed();
        final f = await fake(
          answer: (r) => AiLinkResponse.error(
            r.code == token(idExpired) ? AiLinkCode.expired : AiLinkCode.badCode,
          ).encode(),
        );
        final s = await connect();
        await expectAlike(s, [alias]);
        expect(f.lines, isNotEmpty);
        expect(utf8.decode(f.received), isNot(contains('code_alias')));
      });

      test('the same while Noted holds its lock and its link is down: $alias', () async {
        seed();
        final lock = await RunningLock.hold(data);
        addTearDown(lock.release);
        final s = await connect();
        await expectAlike(s, [alias]);
      });
    }

    test(
      'a missing, unreadable or newer store reads like an unknown alias',
      () async {
        seed();
        final missing = Directory('${root.path}/none');
        final garbage = Directory('${root.path}/garbage')..createSync();
        File('${garbage.path}/$aiAliasFileName').writeAsStringSync('{not json');
        final newer = Directory('${root.path}/newer')..createSync();
        File('${newer.path}/$aiAliasFileName').writeAsStringSync(
          jsonEncode({
            'format': 2,
            'aliases': {
              'Good': {'code': codeReader},
            },
          }),
        );
        final base = await outputs(await connect(), 'Nobody');
        for (final d in [missing, garbage, newer]) {
          expect(
            await outputs(await connect(aliases: d), 'Good'),
            base,
            reason: d.path,
          );
        }
        expect(await outputs(await connect(noStore: true), 'Good'), base);
      },
    );

    test('the alias of a code is not asked of the app as a name: the app sees a code only', () async {
      seed();
      final f = await fake(
        answer: (_) => AiLinkResponse.error(AiLinkCode.badCode).encode(),
      );
      final s = await connect();
      await call(s, 'read_box', {'box_id': 'aiA', 'code_alias': 'Nobody'});
      final req = f.requests.single as AiLinkAccess;
      expect(
        parseAiToken(req.code),
        isNotNull,
        reason: 'a well-formed code that was never issued',
      );
      expect(req.code, isNot(codeReader));
    });
  });

  group('arguments', () {
    test(
      'both code and code_alias is bad_request, and neither is echoed',
      () async {
        writeAliases({'Reader one': codeReader});
        final s = await connect();
        final r = await call(s, 'read_box', {
          'box_id': 'aiA',
          'code': codeReader,
          'code_alias': 'Reader one',
        });
        expect(r.error, isTrue);
        expect(r.text, 'Give either code_alias or code, not both.');
        expect(r.text, isNot(contains(codeReader)));
        expect(r.text, isNot(contains('Reader one')));
      },
    );

    test(
      'a code passed as code_alias is never echoed, logged or sent',
      () async {
        final f = await fake(
          answer: (_) => AiLinkResponse.error(AiLinkCode.badCode).encode(),
        );
        final s = await connect();
        final r = await call(s, 'read_box', {
          'box_id': 'aiA',
          'code_alias': codeWriter,
        });
        expect(r.error, isTrue);
        expect(r.text, isNot(contains(codeWriter)));
        expect(
          utf8.decode(f.received),
          isNot(contains('abcdefghijklmnopqrstuvwxyz')),
        );
      },
    );

    test('a value of the wrong type, nested ones too, is refused with a fixed text and never echoed', () async {
      final s = await connect();
      for (final args in <Map<String, Object?>>[
        {'box_id': 'aiA', 'code_alias': 5},
        {
          'box_id': 'aiA',
          'code_alias': ['LEAK-ONE'],
        },
        {
          'box_id': 'aiA',
          'code': {'x': 'LEAK-ONE'},
        },
        {'box_id': 'aiA', 'code_alias': null},
      ]) {
        final r = await call(s, 'read_box', args);
        expect(r.error, isTrue);
        expect(r.text, 'code, code_alias and alias must be text.');
      }
      final nested = await call(s, 'request_writer_code', {
        'code_alias': 'Steward',
        'boxes': [
          {
            'page_id': 'p',
            'box_id': 'b',
            'alias': {'k': 'LEAK-TWO'},
            'label': 'l',
            'permission': 'append',
            'closed_writes': false,
          },
        ],
      });
      expect(nested.error, isTrue);
      expect(nested.text, 'code, code_alias and alias must be text.');
      expect(nested.text, isNot(contains('LEAK')));
    });

    test('code still works as given, and a call with neither says to use code_alias', () async {
      final f = await fake(
        answer: (_) => const AiLinkResponse.written(box: 'aiA').encode(),
      );
      final s = await connect();
      expect(
        (await call(s, 'write_box', {
          'box_id': 'aiA',
          'code': codeWriter,
          'content': 'x',
          'mode': 'append',
        })).error,
        isFalse,
      );
      expect((f.requests.single as AiLinkWriteBox).code, codeWriter);
      final none = await call(s, 'write_box', {
        'box_id': 'aiA',
        'content': 'x',
        'mode': 'append',
      });
      expect(none.error, isTrue);
      expect(none.text, contains('code_alias'));
    });
  });

  group('texts', () {
    // A sentence that asks for a code in a chat. "Don't ask for a code" and
    // "Never ask the user for a code" are the opposite and allowed.
    bool asksForCode(String text) {
      final cleaned = text.replaceAll(
        RegExp(
          r'(Don.t|Never|do not) ask( the user)? for a code( in the chat)?',
          caseSensitive: false,
        ),
        '',
      );
      return RegExp(
        r'\b(ask|request)( the user| you)? for (the |a |its |their |your )?((writer|reader|steward|box|page|binder) )?code\b|\b(paste|give|send|provide)( me| the AI)? (the |a |your )?code\b',
        caseSensitive: false,
      ).hasMatch(cleaned);
    }

    test('the instructions, every tool and property description and every error text name code_alias and ask for no code', () async {
      final s = await connect();
      final init = lastInit;
      final texts = <String>[init.instructions ?? ''];
      final tools = (await s.listTools(ListToolsRequest())).tools;
      for (final t in tools) {
        texts.add(t.description ?? '');
        for (final p in (t.inputSchema.properties ?? const {}).values) {
          texts.add((p as Map)['description'] as String? ?? '');
        }
      }
      texts.addAll([
        badCodeText,
        noCodeText('write_box'),
        linkErrorOutput(AiLinkError(AiLinkCode.expired)).text,
        linkErrorOutput(AiLinkError(AiLinkCode.badCode)).text,
        linkErrorOutput(AiLinkError(AiLinkCode.notApproved)).text,
        approveInNotedFirst,
      ]);
      expect(init.instructions, contains('code_alias'));
      for (final t in texts) {
        expect(asksForCode(t), isFalse, reason: t);
      }
      expect(badCodeText, contains('code or alias is not valid'));
    });

    test('an answer for an alias never says expired, and a code given directly keeps its expired answer', () async {
      expect(
        linkErrorOutput(AiLinkError(AiLinkCode.expired)).text,
        contains('expired'),
      );
      final viaAlias = await runZoned(
        () async => linkErrorOutput(AiLinkError(AiLinkCode.expired)).text,
        zoneValues: {viaAliasKey: true},
      );
      expect(viaAlias, badCodeText);
    });
  });

  group('the app answers expired', () {
    final expired = AiLinkResponse.error(AiLinkCode.expired, 'Your code expired yesterday.');

    test('through an alias it reads as a bad code, with the app\'s own words dropped; through a code it stays', () async {
      writeAliases({'Chat': codeWriter});
      await fake(answer: (_) => expired.encode());
      final s = await connect();
      final viaAlias = await call(s, 'steward_info', {'code_alias': 'Chat'});
      expect(viaAlias.error, isTrue);
      expect(viaAlias.text, badCodeText);
      final direct = await call(s, 'steward_info', {'code': codeWriter});
      expect(direct.text, 'Your code expired yesterday.');
    });

    test('a read and describe_code hide it too', () async {
      writeAliases({'Chat': codeWriter});
      await fake(answer: (_) => expired.encode());
      final s = await connect();
      for (final (name, args) in [('describe_code', <String, Object?>{}), ('read_page', <String, Object?>{'page_id': Ids.binderPriv})]) {
        final viaAlias = await call(s, name, {...args, 'code_alias': 'Chat'});
        expect((viaAlias.error, viaAlias.text), (true, badCodeText), reason: name);
        final direct = await call(s, name, {...args, 'code': codeWriter});
        expect(direct.text, contains('has expired'), reason: name);
      }
    });

    test('the label call after a write is unexpired too', () async {
      writeAliases({'Chat': codeWriter});
      await fake(
        answer: (req) => req is AiLinkSteward && req.stewardOp == 'set_box_label'
            ? expired.encode()
            : AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'b1'}).encode(),
      );
      final s = await connect();
      final r = await call(s, 'create_box', {'code_alias': 'Chat', 'page_id': Ids.binderPriv, 'type': 'note', 'label': 'digest'});
      expect(r.text, contains(badCodeText));
      expect(r.text, isNot(contains('yesterday')));
    });
  });

  group('refused arguments', () {
    test('a schema error says the kind and the path, never the value', () async {
      final s = await connect();
      final r = await call(s, 'read_box', {'box_id': 'aiA', 'page_id': 987654321});
      expect(r.error, isTrue);
      expect(r.text, contains('page_id'));
      expect(r.text, isNot(contains('987654321')));
    });
  });

  test('the instructions and the descriptions say what a call without a code reads, choose_alias and project_key', () async {
    final s = await connect();
    final instructions = lastInit.instructions!;
    expect(instructions, contains('binders the user chose in Noted'));
    expect(instructions, contains('never Guarded ones'));
    expect(instructions, contains('choose_alias'));
    expect(instructions, contains('"project_key"'));
    final tools = {for (final t in (await s.listTools(ListToolsRequest())).tools) t.name: t};
    for (final name in ['list_pages', 'read_page', 'read_box', 'search', 'list_binder']) {
      expect(tools[name]!.description, contains('the user chose in Noted'), reason: name);
      expect(tools[name]!.description, contains('Guarded'), reason: name);
    }
    expect(tools['write_box']!.description, contains('choose_alias'));
    for (final t in tools.values) {
      final properties = t.inputSchema.properties!;
      expect((properties['project_key']! as Map)['description'], contains('a binder the user bound to that project'));
      if (t.name == 'file_to_inbox') continue; // it takes no code
      expect((properties['code_alias']! as Map)['description'], contains('choose_alias'));
    }
    expect(tools['file_to_inbox']!.description, allOf(contains('no code'), contains('add_inbox_entry'), contains('the user chose in Noted')));
  });

  test('what is said of the writes is what they are: the 90 days, the guide and the package', () async {
    final s = await connect();
    final tools = (await s.listTools(ListToolsRequest())).tools;
    final filing = tools.singleWhere((t) => t.name == 'file_to_inbox').description!;
    expect(filing, contains('for ${inboxReceiptKept.inDays} days'));
    expect(filing, isNot(contains('never adds')));
    // The guide names the tools that take no code_alias.
    final takeNone = [
      for (final t in tools)
        if (!(t.inputSchema.properties ?? const {}).containsKey('code_alias')) t.name,
    ];
    final guide = File('../../docs/mcp.md').readAsLinesSync();
    final line = guide.singleWhere((l) => l.contains('takes an optional `code_alias`'));
    expect(line, startsWith('Every tool except ${takeNone.map((n) => '`$n`').join(', ')} takes'));
    final package = File('pubspec.yaml').readAsLinesSync().singleWhere((l) => l.startsWith('description:'));
    expect(package, allOf(contains('access log'), contains('AI box'), contains('steward'), contains('Inbox.md')));
  });

  test('the version the app offers is the one this package has', () {
    expect(File('pubspec.yaml').readAsLinesSync(), contains('version: $notedServerVersion'));
  });

  test('the server is 0.20.0', () async {
    await connect();
    final init = lastInit;
    expect(init.serverInfo.version, '0.20.0');
  });

  test('the link client sends a request for Writer codes only to an app that lists alias1', () async {
    final f = await FakeNoted.start(data);
    addTearDown(() async {
      await f.close();
      final file = File('${data.path}/$aiLinkFileName');
      if (file.existsSync()) file.deleteSync();
    });
    writeAliases({'Steward': token(idWriter)});
    final s = await connect();
    final r = await call(s, 'request_writer_code', {
      'code_alias': 'Steward',
      'page_id': Ids.aiOpen,
      'box_id': 'aiA',
      'alias': 'Box A',
      'label': 'l',
      'permission': 'append',
      'closed_writes': false,
    });
    expect(r.error, isTrue);
    expect(r.text, contains('Update Noted'));
    expect(f.lines, isEmpty, reason: 'nothing was sent');
  });
}
