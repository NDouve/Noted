// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'ai_test.dart' show FakeNoted;
import 'closed_test.dart' show token;
import 'fixture.dart';

// The steward's AI box tools while Noted runs (run 2026-12-07-02): create_box
// with type ai and request_writer_code go to the app over the link, and the
// codes the app issues are in the tool result of the call that asked for
// them, and nowhere else.

const _id = '3400000000000001';

// A Writer code as the app would hand it back.
const _issued = 'noted_3400000000000009_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ';

void main() {
  late Directory root;
  late Directory data;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_steward_ai');
    data = writeFixture(root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  NotedToolbox toolbox() => NotedToolbox(
    data,
    session: 's',
    app: 'Test App',
    greetingTimeout: const Duration(milliseconds: 500),
    responseTimeout: const Duration(seconds: 5),
  );

  Future<FakeNoted> fake() async {
    final f = await FakeNoted.start(data, features: const [aiLinkFeatureAlias]);
    addTearDown(f.close);
    return f;
  }

  Future<ToolOutput> call(String op, Map<String, Object?> args) => toolbox().steward(op, code: token(_id), args: args);

  const one = {
    'page_id': Ids.binderPriv,
    'box_id': 'ai1',
    'alias': 'Research bot',
    'label': 'Research',
    'permission': 'edit',
    'closed_writes': true,
  };

  Map<String, List<int>> snapshot() => {
    // (The running lock is held by the fake app, so it can't be read.)
    for (final e in root.listSync(recursive: true).whereType<File>())
      if (!e.path.endsWith('.lock')) e.path: e.readAsBytesSync(),
  };

  test('create_box type ai goes to the app as its own op, so an older app refuses it instead of making a note box', () async {
    final f = await fake();
    f.answer = (_) => AiLinkStewardDone({'page': Ids.binderPriv, 'box': 'ai1'}).encode();
    final out = await call('create_box', {'page_id': Ids.binderPriv, 'type': 'ai', 'x': 10});
    expect(out.isError, isFalse, reason: out.text);
    expect(jsonDecode(out.text), {'page': Ids.binderPriv, 'box': 'ai1'});
    final sent = f.requests.single as AiLinkSteward;
    expect(sent.stewardOp, 'create_ai_box');
    expect(sent.args['type'], 'ai');
  });

  test('an AI box takes no content, ops or view: refused here, the app is never asked', () async {
    final f = await fake();
    for (final extra in <Map<String, Object?>>[
      {'content': 'x'},
      {'ops': <Object?>[]},
      {'view': 'roadmap'},
    ]) {
      final out = await call('create_box', {'page_id': Ids.binderPriv, 'type': 'ai', ...extra});
      expect(out.isError, isTrue);
      expect(out.text, stewardAiStartsEmptyText);
    }
    expect(f.lines, isEmpty);
  });

  test('any other type is refused, and says which are known', () async {
    final out = await call('create_box', {'page_id': Ids.binderPriv, 'type': 'drawing'});
    expect(out.isError, isTrue);
    expect(out.text, 'type must be "note", "flow" or "ai".');
  });

  test('request_writer_code goes to the app as that op with its arguments, and the answer names the alias, never a code', () async {
    final f = await fake();
    f.answer = (_) => AiLinkStewardDone({
      'codes': [
        {'page': Ids.binderPriv, 'box': 'ai1', 'alias': 'Research bot'},
      ],
    }).encode();
    final before = snapshot();
    final out = await call('request_writer_code', one);
    expect(out.isError, isFalse, reason: out.text);
    expect(jsonDecode(out.text), {
      'codes': [
        {'page': Ids.binderPriv, 'box': 'ai1', 'alias': 'Research bot'},
      ],
    });
    final sent = f.requests.single as AiLinkSteward;
    expect(sent.stewardOp, 'request_writer_code');
    expect(sent.args, one);
    // The server wrote nothing: no file changed, none was added, and no byte
    // of any file holds the code.
    final after = snapshot();
    expect(after.keys.toSet(), before.keys.toSet());
    for (final e in after.entries) {
      expect(e.value, before[e.key], reason: e.key);
      expect(utf8.decode(e.value, allowMalformed: true), isNot(contains(_issued)), reason: e.key);
    }
  });

  test('a batch goes as one request', () async {
    final f = await fake();
    f.answer = (_) => AiLinkStewardDone({'codes': <Object?>[]}).encode();
    final args = {
      'boxes': [one, {...one, 'box_id': 'ai2'}],
    };
    expect((await call('request_writer_code', args)).isError, isFalse);
    expect(f.lines, hasLength(1));
    expect((f.requests.single as AiLinkSteward).args, args);
  });

  test('the user refused: the tool says so, and nothing else', () async {
    final f = await fake();
    f.answer = (_) => AiLinkResponse.error(AiLinkCode.notApproved, stewardCodesRefusedText).encode();
    final out = await call('request_writer_code', one);
    expect(out.isError, isTrue);
    expect(out.text, stewardCodesRefusedText);
  });

  test('the app\'s own refusals show their message, with the index of the box', () async {
    final f = await fake();
    f.answer = (_) => AiLinkResponse.error(AiLinkCode.notPermitted, 'boxes[1]: $stewardCodesNotOrganizeText').encode();
    final out = await call('request_writer_code', one);
    expect(out.text, 'boxes[1]: $stewardCodesNotOrganizeText');
  });

  test('an older app: its unknown-op answer gets the dedicated message, for both ops', () async {
    final f = await fake();
    f.answer = (_) => AiLinkResponse.error(AiLinkCode.badRequest, aiLinkStewardOpUnknownText).encode();
    expect((await call('request_writer_code', one)).text, stewardCodesOlderText);
    expect(stewardCodesOlderText, "Noted is older and can't issue codes at a steward's request. Update Noted.");
    final ai = await call('create_box', {'page_id': Ids.binderPriv, 'type': 'ai'});
    expect(ai.text, contains('older than its AI server'));
    expect(ai.text, contains('AI boxes'));
  });

  test('an older app: rollover_box gets its own message', () async {
    final f = await fake();
    f.answer = (_) => AiLinkResponse.error(AiLinkCode.badRequest, aiLinkStewardOpUnknownText).encode();
    final out = await call('rollover_box', {'page_id': Ids.binderPriv, 'box_id': 'b', 'reason': 'r', 'archive_page': Ids.binderPage});
    expect(out.isError, isTrue);
    expect(out.text, "Noted is older than its AI server and can't roll over boxes. Update Noted.");
  });

  test('the code never reaches an error text or the log when the app refuses', () async {
    final f = await fake();
    f.answer = (_) => AiLinkResponse.error(AiLinkCode.busy).encode();
    final out = await call('request_writer_code', one);
    expect(out.isError, isTrue);
    expect(out.text, isNot(contains(token(_id))));
  });
}
