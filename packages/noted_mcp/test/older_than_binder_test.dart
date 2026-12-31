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
import 'closed_test.dart' show token;
import 'fixture.dart';

// An AI client whose code is genuine, but kept in a record this build can't
// use because of something newer, or that reaches an older app, is told to
// update Noted. Anyone without the key of such a record is answered as before.

const _older = 'This Noted is older than the binder. Update Noted.';
const _expired = "The code has expired. Ask the user to extend it or issue a new one in Noted. Don't ask for a code in the chat.";
const _key = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ';
const _id = '3300000000000001';
const _unknownId = '3300000000000009';
final _wrongKey = 'noted_${_id}_${'z' * 43}';

void main() {
  late Directory root;
  late Directory data;
  late String trips;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_older');
    data = writeFixture(root);
    trips = '${root.path}/Trips';
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox() => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
  );

  // An entry of ai-access.json.
  Map<String, Object?> entry({String role = 'reader', Object? target, String? expires, String? revoked}) => {
    'id': _id,
    'target': target ?? {'kind': 'page', 'id': Ids.public},
    'role': role,
    'label': 'L',
    'hash': aiKeyHash(_key),
    'created': '2026-01-01T00:00:00Z',
    'approved': '2026-01-02T00:00:00Z',
    'expires': ?expires,
    'revoked': ?revoked,
  };

  void store([List<Map<String, Object?>> codes = const []]) =>
      File('${data.path}/ai-access.json').writeAsStringSync(jsonEncode({'format': 1, 'codes': codes}));

  String aiPage() => '$trips/../${Ids.aiOpen}.canvas';

  // The page file holding box aiA, wherever the fixture put it.
  File aiFile() => root
      .listSync(recursive: true)
      .whereType<File>()
      .firstWhere((f) => f.path.endsWith('${Ids.aiOpen}.canvas'), orElse: () => File(aiPage()));

  // A code in the settings of the AI box aiA.
  void boxCode({String role = 'reader', List<String> revoked = const [], String? expires, bool encrypted = false, int dataVersion = 1}) {
    store();
    final file = aiFile();
    final text = file.readAsStringSync();
    final box = readPage(text).node('aiA')! as BoxRecord;
    final d = (box.data!.decode()! as Map).cast<String, Object?>();
    d['settings'] = {
      'v': 1,
      'access': {
        'codes': [
          {
            'id': _id,
            'role': role,
            'label': 'L',
            'hash': aiKeyHash(_key),
            'created': '2026-01-01T00:00:00Z',
            'expires': ?expires,
            'box': 'aiA',
            'page': Ids.aiOpen,
          },
        ],
        'revoked': revoked,
      },
    };
    var out = spliceBoxContent(text, 'aiA', data: RawJson.encode(d), dataVersion: dataVersion, snapshotText: '', newRev: 'r-new', device: null, at: null)!;
    if (encrypted) {
      final page = readPage(out);
      final b = page.node('aiA')! as BoxRecord;
      final fields = b.fields.set('noted', b.noted.set('encrypted', const RawJson.trusted('true')).toRaw());
      out = writePage(page.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!));
    }
    file.writeAsStringSync(out);
  }

  String binderId() => Binder.parse(File('$trips/$binderFileName').readAsStringSync()).id;

  // A `steward` member of a newer shape: no `rules` this build reads.
  void newerSteward({List<String> revoked = const [], String? expires}) {
    store();
    final file = File('$trips/$binderFileName');
    final json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    json['steward'] = {
      'id': 'stw',
      'rulesV2': <Object?>[],
      'codes': [
        {
          ...StewardCode.entry(id: _id, label: 'S', hash: aiKeyHash(_key), created: DateTime.utc(2026), binder: binderId(), box: 'stw'),
          'expires': ?expires,
        },
      ],
      'revoked': revoked,
      'closedWrites': false,
    };
    file.writeAsStringSync(jsonEncode(json));
  }

  // A steward box whose entry has a newer shape: no `box` or `binder`.
  void newerStewardBox({List<String> revoked = const [], String? expires}) {
    store();
    final file = File('$trips/${Ids.binderPage}.canvas');
    var page = readPage(file.readAsStringSync());
    final old = page.node('stw');
    final box = BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: stewardBoxVersion,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode({
        ...StewardBoxData.empty().json,
        'codes': [
          {'id': _id, 'hash': aiKeyHash(_key), 'expires': ?expires},
        ],
        'revoked': revoked,
      }),
      snapshotText: '',
      rev: 'r-stw',
    );
    page = old == null ? page.insertNode(box) : page.replaceNode(box);
    file.writeAsStringSync(writePage(page));
  }

  // The calls a code holder can make, by the tool.
  Future<List<String>> answers(String code) async {
    final t = toolbox();
    return [
      (await t.listPages(code: code)).text,
      (await t.readBox('aiA', code: code)).text,
      (await t.writeBox(boxId: 'aiA', code: code, mode: 'append', content: 'x')).text,
      (await t.steward('steward_info', code: code)).text,
    ];
  }

  // The newer records: each is told to update on every call with its key.
  final newer = <String, void Function({String? revoked, String? expires})>{
    'an unknown role': ({revoked, expires}) => store([entry(role: 'curator', revoked: revoked, expires: expires)]),
    'an unknown target kind': ({revoked, expires}) => store([entry(target: {'kind': 'shelf', 'id': 'x'}, revoked: revoked, expires: expires)]),
    'a target of an unknown shape': ({revoked, expires}) => store([entry(target: {'shelves': <Object?>[]}, revoked: revoked, expires: expires)]),
    'an unknown role in a box': ({revoked, expires}) =>
        boxCode(role: 'curator', revoked: [if (revoked != null) _id], expires: expires),
    'a newer steward in the binder file': ({revoked, expires}) =>
        newerSteward(revoked: [if (revoked != null) _id], expires: expires),
    'a newer code in a steward box': ({revoked, expires}) =>
        newerStewardBox(revoked: [if (revoked != null) _id], expires: expires),
  };

  for (final MapEntry(key: name, value: install) in newer.entries) {
    test('$name: the key holder is told to update Noted', () async {
      install();
      for (final text in await answers(token(_id))) {
        expect(text, _older);
      }
    });

    test('$name: a wrong key and an unknown id are answered as before', () async {
      install();
      for (final code in [_wrongKey, token(_unknownId)]) {
        expect(await answers(code), everyElement(badCodeText), reason: code);
      }
    });

    test('$name: a revoked code is not told to update', () async {
      install(revoked: '2026-02-01T00:00:00Z');
      expect(await answers(token(_id)), everyElement(badCodeText));
    });

    test('$name: an expired code is not told to update', () async {
      install(expires: '2026-01-02T00:00:00Z');
      expect(await answers(token(_id)), everyElement(isNot(_older)));
      expect(await answers(token(_id)), everyElement(anyOf(badCodeText, _expired)));
    });

    test('$name: the alias path says the same, and no more for an expired code', () async {
      Future<List<String>> viaAlias(String code) => runZoned(() => answers(code), zoneValues: {viaAliasKey: true});
      install();
      expect(await viaAlias(token(_id)), everyElement(_older));
      expect(await viaAlias(_wrongKey), everyElement(badCodeText));
      install(expires: '2026-01-02T00:00:00Z');
      expect(await viaAlias(token(_id)), everyElement(badCodeText));
    });
  }

  test('an encrypted box is never decoded, so its code is answered as before', () async {
    boxCode(role: 'curator', encrypted: true);
    expect(await answers(token(_id)), everyElement(badCodeText));
  });

  test('a box of a newer data version is never decoded, so its code is answered as before', () async {
    boxCode(role: 'curator', dataVersion: 2);
    expect(await answers(token(_id)), everyElement(badCodeText));
  });

  test('a code revoked in a copy of the binder file is not told to update', () async {
    newerSteward();
    final file = File('$trips/$binderFileName');
    final copy = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    copy['steward'] = {...(copy['steward']! as Map), 'revoked': [_id]};
    File('$trips/noted-binder (1).json').writeAsStringSync(jsonEncode(copy));
    expect(await answers(token(_id)), everyElement(badCodeText));
  });

  test('an older entry tombstoned in its box is not told to update', () async {
    boxCode(role: 'curator', revoked: [_id]);
    store([entry(role: 'curator', target: {'kind': 'box', 'id': 'aiA', 'page': Ids.aiOpen})]);
    expect(await answers(token(_id)), everyElement(badCodeText));
  });

  test('an older entry whose box cannot be decoded is not told to update', () async {
    boxCode(revoked: [_id], encrypted: true);
    store([entry(role: 'curator', target: {'kind': 'box', 'id': 'aiA', 'page': Ids.aiOpen})]);
    for (final text in await answers(token(_id))) {
      expect(text, isNot(_older));
    }
  });

  test('an unparseable expiry counts as expired', () async {
    store([entry(role: 'curator', expires: 'soon')]);
    expect(await answers(token(_id)), everyElement(isNot(_older)));
  });

  test('a code this build reads keeps its answers', () async {
    store([entry()]);
    final t = toolbox();
    expect((await t.writeBox(boxId: 'aiA', code: token(_id), mode: 'append', content: 'x')).text, contains('does not allow that'));
  });

  group('a call with code_alias over the server', () {
    test('is told to update Noted, and a wrong key saved under an alias is not', () async {
      store([entry(role: 'curator')]);
      final aliases = Directory('${root.path}/aliases')..createSync();
      File('${aliases.path}/$aiAliasFileName').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'aliases': {
            'Mine': {'code': token(_id), 'created': '2026-01-01T00:00:00Z'},
            'Wrong': {'code': _wrongKey, 'created': '2026-01-01T00:00:00Z'},
          },
        }),
      );
      final toServer = StreamController<List<int>>();
      final toClient = StreamController<List<int>>();
      NotedMcpServer(stdioChannel(input: toServer.stream, output: toClient.sink), dataDir: data, aliasDir: aliases, session: 's');
      final client = MCPClient(Implementation(name: 'test client', version: '0.0.1'));
      final server = client.connectServer(stdioChannel(input: toClient.stream, output: toServer.sink));
      await server.initialize(
        InitializeRequest(protocolVersion: ProtocolVersion.latestSupported, capabilities: client.capabilities, clientInfo: client.implementation),
      );
      server.notifyInitialized();
      addTearDown(() async {
        await toServer.close();
        await toClient.close();
      });
      Future<String> read(String alias) async {
        final r = await server.callTool(CallToolRequest(name: 'list_pages', arguments: {'code_alias': alias}));
        return r.content.whereType<TextContent>().map((c) => c.text).join('\n');
      }

      expect(await read('Mine'), _older);
      expect(await read('Wrong'), badCodeText);
      expect(await read('Nobody'), badCodeText);
    });
  });

  group('while Noted runs', () {
    Future<void> fake(AiLinkCode answer, {List<String> features = aiLinkFeatures}) async {
      final f = await FakeNoted.start(data, features: features);
      f.answer = (_) => AiLinkResponse.error(answer).encode();
      addTearDown(() async {
        await f.close();
        final file = File('${data.path}/$aiLinkFileName');
        if (file.existsSync()) file.deleteSync();
      });
    }

    test('a newer record the app refuses: the key holder is told to update, others are not', () async {
      newerSteward();
      await fake(AiLinkCode.badCode);
      expect(await answers(token(_id)), everyElement(_older));
      expect((await toolbox().describeCode(token(_id))).text, _older);
      expect((await toolbox().mergeRequests(token(_id))).text, _older);
      expect((await toolbox().proposeMerge(code: token(_id), requestId: 'r', content: 'x')).text, _older);
      expect(await answers(_wrongKey), everyElement(badCodeText));
    });

    test('an app that asks the user about a newer role and is refused: told to update', () async {
      store([entry(role: 'curator')]);
      await fake(AiLinkCode.notApproved);
      expect((await toolbox().listPages(code: token(_id))).text, _older);
      expect((await toolbox().listPages(code: _wrongKey)).text, isNot(_older));
    });

    test('an older app refuses a code this server reads: told to update', () async {
      store([entry()]);
      await fake(AiLinkCode.badCode, features: const [aiLinkFeatureRevision]);
      final t = toolbox();
      expect((await t.listPages(code: token(_id))).text, _older);
      expect((await t.describeCode(token(_id))).text, _older);
      expect((await t.listPages(code: _wrongKey)).text, badCodeText);
      expect((await t.listPages(code: token(_unknownId))).text, badCodeText);
    });

    test('an older app refuses a revoked or expired code: the bad-code answer', () async {
      await fake(AiLinkCode.badCode, features: const []);
      store([entry(revoked: '2026-02-01T00:00:00Z')]);
      expect((await toolbox().listPages(code: token(_id))).text, badCodeText);
      store([entry(expires: '2026-01-02T00:00:00Z')]);
      expect((await toolbox().listPages(code: token(_id))).text, badCodeText);
    });

    test('an app of this version refuses a code this server reads: the bad-code answer', () async {
      store([entry()]);
      await fake(AiLinkCode.badCode);
      expect((await toolbox().listPages(code: token(_id))).text, badCodeText);
    });
  });
}
