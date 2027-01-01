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

  // The data text of every box the server decoded.
  late List<String> decoded;
  setUp(() => decoded = []);

  NotedToolbox toolbox() => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
    boxDecode: (raw) {
      decoded.add(raw.text);
      return raw.decode();
    },
  );

  // Every newer steward box and version here holds `"more"`: none was decoded.
  void expectNewerUnread() => expect(decoded.where((t) => t.contains('"more"')), isEmpty);

  // The pages and binder file of Trips, as stored.
  Map<String, String> binderBytes() => {
    for (final f in Directory(trips).listSync().whereType<File>()) f.path: base64Encode(f.readAsBytesSync()),
  };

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
  // [revokedIn]: the data version of a recorded other version that revokes it.
  void newerStewardBox({List<String> revoked = const [], String? expires, int? revokedIn}) {
    store();
    final file = File('$trips/${Ids.binderPage}.canvas');
    var page = readPage(file.readAsStringSync());
    final old = page.node('stw');
    BoxRecord of(int version, List<String> gone, String rev) => BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: version,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode({
        ...StewardBoxData.empty().json,
        'codes': [
          {'id': _id, 'hash': aiKeyHash(_key), 'expires': ?expires},
        ],
        'revoked': gone,
      }),
      snapshotText: '',
      rev: rev,
    );
    var box = of(stewardBoxVersion, revoked, 'r-stw');
    if (revokedIn != null) box = box.withConflict(BoxConflict.other(node: of(revokedIn, [_id], 'r-other').toRaw(), at: 5));
    page = old == null ? page.insertNode(box) : page.replaceNode(box);
    file.writeAsStringSync(writePage(page));
  }

  // The binder file as the fixture wrote it.
  late String plainBinder;
  setUp(() => plainBinder = File('$trips/$binderFileName').readAsStringSync());

  // A steward code this build reads, in the binder file, not approved here.
  void stewardCode() {
    store();
    final file = File('$trips/$binderFileName');
    final json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    json['steward'] = StewardSettings.fresh('stw')
        .withCode(StewardCode.entry(id: _id, label: 'S', hash: aiKeyHash(_key), created: DateTime.utc(2026), binder: binderId(), box: 'stw'))
        .json;
    file.writeAsStringSync(jsonEncode(json));
  }

  // A steward box of a newer data version on the binder's page, its codes in
  // the shape this build knows unless [shape] says otherwise.
  void newerVersionBox({
    List<String> revoked = const [],
    bool revokedInConflict = false,
    String? expires,
    bool encrypted = false,
    String? binder,
    String shape = 'codes',
  }) {
    store();
    final record = {
      ...StewardCode.entry(id: _id, label: 'S', hash: aiKeyHash(_key), created: DateTime.utc(2026), binder: binder ?? binderId(), box: 'stw'),
      'expires': ?expires,
    };
    BoxRecord of(List<String> gone, String rev) => BoxRecord.create(
      id: 'stw',
      typeId: stewardBoxTypeId,
      dataVersion: stewardBoxVersion + 1,
      bounds: const Bounds(0, 200, 300, 100),
      data: RawJson.encode({shape: [record], 'revoked': gone, 'more': true}),
      snapshotText: '',
      rev: rev,
    );
    var box = of(revoked, 'r-stw');
    if (revokedInConflict) box = box.withConflict(BoxConflict.other(node: of([_id], 'r-other').toRaw(), at: 5));
    if (encrypted) {
      final fields = box.fields.set('noted', box.noted.set('encrypted', const RawJson.trusted('true')).toRaw());
      box = BoxRecord.tryRead(fields, fields.toRaw())!;
    }
    final file = File('$trips/${Ids.binderPage}.canvas');
    final page = readPage(file.readAsStringSync());
    file.writeAsStringSync(writePage(page.node('stw') == null ? page.insertNode(box) : page.replaceNode(box)));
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

    // A second computer with an old build: the code was never approved here.
    final unapproved = <String, void Function()>{
      'a page code': () => store([entry()..remove('approved')]),
      'a steward code in the binder file': () => stewardCode(),
    };
    for (final MapEntry(key: name, value: install) in unapproved.entries) {
      test('an older app refuses $name never approved here: told to update, and nothing is recorded', () async {
        install();
        final saved = File('${data.path}/ai-access.json').readAsStringSync();
        await fake(AiLinkCode.badCode, features: const []);
        expect((await toolbox().listPages(code: token(_id))).text, _older);
        expect((await toolbox().listPages(code: _wrongKey)).text, badCodeText);
        expect(File('${data.path}/ai-access.json').readAsStringSync(), saved);
      });
    }

    test('an older app refuses what a current app refuses too: the bad-code answer', () async {
      stewardCode();
      await fake(AiLinkCode.badCode, features: const []);
      var t = toolbox();
      expect((await t.describeCode(token(_id))).text, badCodeText);
      expect((await t.mergeRequests(token(_id))).text, badCodeText);
      expect((await t.proposeMerge(code: token(_id), requestId: 'r', content: 'x')).text, badCodeText);
      expect((await t.writeBox(boxId: 'aiA', code: token(_id), mode: 'append', content: 'x')).text, badCodeText);
      expect((await t.steward('steward_info', code: token(_id))).text, _older);

      store([entry()]);
      File('$trips/$binderFileName').writeAsStringSync(plainBinder);
      t = toolbox();
      expect((await t.describeCode(token(_id))).text, badCodeText);
      expect((await t.mergeRequests(token(_id))).text, badCodeText);
      expect((await t.steward('steward_info', code: token(_id))).text, badCodeText);
      expect((await t.writeBox(boxId: 'aiA', code: token(_id), mode: 'append', content: 'x')).text, _older);
    });
  });

  group('a steward box of a newer version', () {
    // Every tool that takes a code, with what it needs to reach the check.
    Future<Map<String, String>> everyTool(String code) async {
      final t = toolbox();
      return {
        'list_pages': (await t.listPages(code: code)).text,
        'read_page': (await t.readPage(Ids.binderPage, code: code)).text,
        'read_box': (await t.readBox('aiA', code: code)).text,
        'search': (await t.search('a', code: code)).text,
        'write_box': (await t.writeBox(boxId: 'aiA', code: code, mode: 'append', content: 'x')).text,
        'describe_code': (await t.describeCode(code)).text,
        'merge_requests': (await t.mergeRequests(code)).text,
        'propose_merge': (await t.proposeMerge(code: code, requestId: 'r', content: 'x')).text,
        for (final op in aiLinkStewardOps) op: (await t.steward(op, code: code, args: {'page_id': Ids.binderPage})).text,
      };
    }

    Future<Map<String, String>> viaAlias(String code) => runZoned(() => everyTool(code), zoneValues: {viaAliasKey: true});

    test('its code holder is answered as for a wrong code, by code and by alias', () async {
      store();
      final ordinary = await everyTool(_wrongKey);
      final ordinaryAlias = await viaAlias(_wrongKey);
      newerVersionBox();
      final before = binderBytes();
      expect(await everyTool(token(_id)), ordinary);
      expect(await viaAlias(token(_id)), ordinaryAlias);
      expectNewerUnread();
      expect(binderBytes(), before);
    });

    final others = <String, (void Function(), String)>{
      'a wrong key': (() => newerVersionBox(), _wrongKey),
      'an unknown id': (() => newerVersionBox(), token(_unknownId)),
      'a revoked code': (() => newerVersionBox(revoked: [_id]), token(_id)),
      'a code revoked in a version of its conflicts': (() => newerVersionBox(revokedInConflict: true), token(_id)),
      'an expired code': (() => newerVersionBox(expires: '2026-01-02T00:00:00Z'), token(_id)),
      'an encrypted box': (() => newerVersionBox(encrypted: true), token(_id)),
      'a code bound to another binder': (() => newerVersionBox(binder: 'other'), token(_id)),
      'a record of another shape': (() => newerVersionBox(shape: 'keys'), token(_id)),
    };
    for (final MapEntry(key: name, value: (install, code)) in others.entries) {
      test('$name is answered as if the box were not there', () async {
        store();
        final ordinary = await everyTool(code);
        final ordinaryAlias = await viaAlias(code);
        expect(ordinary['list_pages'], badCodeText);
        expect(ordinary['steward_info'], badCodeText);
        install();
        expect(await everyTool(code), ordinary);
        expect(await viaAlias(code), ordinaryAlias);
      });
    }

    test('while Noted runs: its holder gets the bad-code answer too', () async {
      newerVersionBox();
      final before = binderBytes();
      final f = await FakeNoted.start(data, features: aiLinkFeatures);
      f.answer = (_) => AiLinkResponse.error(AiLinkCode.badCode).encode();
      addTearDown(f.close);
      final holder = await everyTool(token(_id));
      final other = await everyTool(_wrongKey);
      for (final tool in holder.keys) {
        expect(holder[tool], badCodeText, reason: tool);
        expect(other[tool], badCodeText, reason: tool);
      }
      expectNewerUnread();
      expect(binderBytes(), before);
    });
  });

  // Noted is newer than the server: it grants a steward read, which the server
  // then can't build from the saved files.
  group('a steward read a newer Noted granted', () {
    const reads = ['steward_info', 'list_binder', 'read_inbox'];

    Future<void> fake() async {
      final f = await FakeNoted.start(data, features: aiLinkFeatures);
      f.answer = (_) => const AiLinkStewardDone({'granted': true}).encode();
      addTearDown(f.close);
    }

    Future<List<String>> read(String code) async => [for (final op in reads) (await toolbox().steward(op, code: code)).text];

    test('tells the code holder to update Noted and its AI server, by code and by alias', () async {
      newerSteward();
      await fake();
      expect(await read(token(_id)), everyElement(stewardNeedsUpdateText));
      expect(await runZoned(() => read(token(_id)), zoneValues: {viaAliasKey: true}), everyElement(stewardNeedsUpdateText));
    });

    test('answers anyone else with the bad-code answer', () async {
      newerSteward();
      await fake();
      expect(await read(_wrongKey), everyElement(badCodeText));
      expect(await read(token(_unknownId)), everyElement(badCodeText));
      newerSteward(revoked: [_id]);
      expect(await read(token(_id)), everyElement(badCodeText));
    });

    test('answers the holder of a code in a newer steward box with the bad-code answer', () async {
      newerVersionBox();
      final before = binderBytes();
      await fake();
      expect(await read(token(_id)), everyElement(badCodeText));
      expect(await runZoned(() => read(token(_id)), zoneValues: {viaAliasKey: true}), everyElement(badCodeText));
      expectNewerUnread();
      expect(binderBytes(), before);
    });
  });

  // Revoked in the other version of a conflicted box: read at the box's own
  // version, and not proven at a newer one.
  for (final (name, version) in [('its own version', stewardBoxVersion), ('a newer version', stewardBoxVersion + 1)]) {
    test('a newer code revoked in a recorded other version of $name is not told to update', () async {
      newerStewardBox(revokedIn: version);
      expect(await answers(token(_id)), everyElement(badCodeText));
    });

    test('an older app: a steward code revoked in a recorded other version of $name is not told to update', () async {
      store();
      final file = File('$trips/${Ids.binderPage}.canvas');
      BoxRecord of(int v, List<String> gone, String rev) => BoxRecord.create(
        id: 'stw',
        typeId: stewardBoxTypeId,
        dataVersion: v,
        bounds: const Bounds(0, 200, 300, 100),
        data: RawJson.encode(
          StewardBoxData.empty()
              .withCode(StewardCode.entry(id: _id, label: 'S', hash: aiKeyHash(_key), created: DateTime.utc(2026), binder: binderId(), box: 'stw'))
              .withRevoked(gone)
              .json,
        ),
        snapshotText: '',
        rev: rev,
      );
      final box = of(stewardBoxVersion, const [], 'r-stw').withConflict(BoxConflict.other(node: of(version, [_id], 'r-other').toRaw(), at: 5));
      file.writeAsStringSync(writePage(readPage(file.readAsStringSync()).insertNode(box)));
      final f = await FakeNoted.start(data, features: const []);
      f.answer = (_) => AiLinkResponse.error(AiLinkCode.badCode).encode();
      addTearDown(f.close);
      expect((await toolbox().steward('steward_info', code: token(_id))).text, badCodeText);
    });
  }

  group('a steward box or version this build cannot read', () {
    // A steward box [id] on page [pageId] in [folder]. [codes] of it, if any,
    // and [others] recorded in its conflicts.
    BoxRecord stewardBox({
      String id = 'stw2',
      int version = stewardBoxVersion + 1,
      List<String> revoked = const [],
      List<BoxRecord> others = const [],
    }) {
      var box = BoxRecord.create(
        id: id,
        typeId: stewardBoxTypeId,
        dataVersion: version,
        bounds: const Bounds(0, 200, 300, 100),
        data: RawJson.encode({
          ...StewardBoxData.empty().json,
          'revoked': revoked,
          if (version > stewardBoxVersion) 'more': true,
        }),
        snapshotText: '',
        rev: 'r-$id-$version',
      );
      for (final o in others) {
        box = box.withConflict(BoxConflict.other(node: o.toRaw(), at: 5));
      }
      return box;
    }

    BoxRecord encrypted(BoxRecord box) {
      final fields = box.fields.set('noted', box.noted.set('encrypted', const RawJson.trusted('true')).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    void put(BoxRecord box, {String? folder, String pageId = Ids.binderPriv}) {
      final file = File('${folder ?? trips}/$pageId.canvas');
      final page = readPage(file.readAsStringSync());
      file.writeAsStringSync(writePage(page.node(box.id) == null ? page.insertNode(box) : page.replaceNode(box)));
    }

    // Records [others] in the conflicts of the known box `stw`.
    void record(List<BoxRecord> others) {
      var box = readPage(File('$trips/${Ids.binderPage}.canvas').readAsStringSync()).node('stw')! as BoxRecord;
      for (final o in others) {
        box = box.withConflict(BoxConflict.other(node: o.toRaw(), at: 5));
      }
      put(box, pageId: Ids.binderPage);
    }

    // The two records that can prove a steward code, each told to update.
    final records = <String, void Function()>{'the binder file': newerSteward, 'a box': newerStewardBox};

    // What can stand in the binder beside either. `stw` is the known box.
    final unreadable = <String, void Function()>{
      'a newer box beside it': () => put(stewardBox()),
      'an encrypted newer box beside it': () => put(encrypted(stewardBox())),
      'a newer version recorded in another box': () =>
          put(stewardBox(version: stewardBoxVersion, others: [stewardBox()])),
      'a newer version recorded under a known one': () => put(
        stewardBox(version: stewardBoxVersion, others: [stewardBox(version: stewardBoxVersion, others: [stewardBox()])]),
      ),
      'a newer version recorded in an encrypted box': () =>
          put(encrypted(stewardBox(version: stewardBoxVersion, others: [stewardBox()]))),
    };

    for (final MapEntry(key: source, value: install) in records.entries) {
      for (final MapEntry(key: name, value: add) in unreadable.entries) {
        test('a code in $source, $name: not proven, and nothing of it is read', () async {
          install();
          expect(await answers(token(_id)), everyElement(_older));
          add();
          final before = binderBytes();
          decoded = [];
          expect(await answers(token(_id)), everyElement(badCodeText));
          expect(await runZoned(() => answers(token(_id)), zoneValues: {viaAliasKey: true}), everyElement(badCodeText));
          expectNewerUnread();
          expect(binderBytes(), before);
        });
      }
    }

    test('a newer version recorded in the box that holds the code: not proven', () async {
      newerStewardBox();
      record([stewardBox(id: 'stw')]);
      final before = binderBytes();
      expect(await answers(token(_id)), everyElement(badCodeText));
      expectNewerUnread();
      expect(binderBytes(), before);
    });

    for (final MapEntry(key: source, value: install) in records.entries) {
      test('a code in $source: a newer box in another binder changes nothing', () async {
        install();
        final taxes = '${root.path}/Taxes';
        put(stewardBox(), folder: taxes, pageId: Ids.privBinderPage);
        expect(await answers(token(_id)), everyElement(_older));
        expectNewerUnread();
      });
    }

    final aiCodes = <String, void Function()>{
      'in ai-access.json': () => store([entry(role: 'curator')]),
      'in an AI box': () => boxCode(role: 'curator'),
    };
    for (final MapEntry(key: source, value: install) in aiCodes.entries) {
      test('an AI code $source keeps its answer beside a newer steward box', () async {
        install();
        put(stewardBox());
        expect(await answers(token(_id)), everyElement(_older));
        expectNewerUnread();
      });
    }

    // Older versions are read no further than before: they hide nothing.
    test('an older box and an older recorded version change nothing', () async {
      newerStewardBox();
      put(stewardBox(version: 0, revoked: [_id]));
      record([stewardBox(id: 'stw', version: 0)]);
      expect(await answers(token(_id)), everyElement(_older));
    });
  });
}
