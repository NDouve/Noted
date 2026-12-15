// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/alias_world.dart';

// request_writer_code over the real app link, with the server's own toolbox as
// the client (0272): a request from an older server (no alias) and from this one.

void main() {
  late AliasWorld w;
  late NotedToolbox toolbox;
  late String steward;
  late String aiBox;

  setUp(() async {
    w = await AliasWorld.boot();
    final link = (await startAiLink(w.nb, w.data))!;
    addTearDown(link.dispose);
    steward = await w.stewardCode('S');
    final made = await w.nb.handleAiLink(
      AiLinkSteward(
        code: steward,
        session: 's',
        app: 'Test',
        stewardOp: 'create_ai_box',
        args: {'page_id': w.p1},
      ),
    );
    aiBox = (made as AiLinkStewardDone).result['box']! as String;
    toolbox = NotedToolbox(
      w.data,
      session: 'e2e',
      app: 'Test',
      greetingTimeout: const Duration(seconds: 2),
      responseTimeout: const Duration(seconds: 20),
    );
  });

  tearDown(() => w.close());

  Map<String, Object?> args({String? alias}) => {
    'page_id': w.p1,
    'box_id': aiBox,
    'label': 'Research',
    'permission': 'append',
    'closed_writes': false,
    'alias': ?alias,
  };

  test('a request without an alias, as an older server sends it, is refused and nothing is issued', () async {
    final r = await toolbox.steward(
      'request_writer_code',
      code: steward,
      args: args(),
    );
    expect(r.isError, isTrue);
    expect(r.text, contains('needs an "alias"'));
    expect(w.aliasNames(), isEmpty);
  });

  test('a request with an alias answers the alias, never a code, and the alias works', () async {
    final r = await toolbox.steward(
      'request_writer_code',
      code: steward,
      args: args(alias: 'Linked'),
    );
    expect(r.isError, isFalse, reason: r.text);
    expect(r.text, contains('"alias": "Linked"'));
    expect(
      r.text,
      isNot(contains('noted_')),
      reason: 'no code crosses the link',
    );
    final code = await AliasReader(w.aliasDir).resolve('Linked');
    expect(code, isNotNull);
    final written = await toolbox.writeBox(
      boxId: aiBox,
      code: code,
      mode: 'append',
      content: 'hi',
    );
    expect(written.isError, isFalse, reason: written.text);
  });
}
