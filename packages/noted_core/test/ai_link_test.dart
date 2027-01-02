// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  // 32 bytes 0..31 in base64url, without padding.
  final secretBytes = List<int>.generate(32, (i) => i);
  final secretText = aiLinkBase64(secretBytes);
  String file(Object? format, Object? port, Object? secret) =>
      jsonEncode({'format': format, 'port': port, 'pid': 42, 'secret': ?secret});

  String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  test('the link file is format 2 with a 32-byte secret', () {
    expect(aiLinkFileName, 'ai-link.json');
    final link = readAiLink(file(2, 5123, secretText))!;
    expect(link.port, 5123);
    expect(link.secret, secretBytes);
    expect(readAiLink(file(1, 5123, secretText)), isNull, reason: 'format 1');
    expect(readAiLink('{"format":1,"port":5123,"pid":42,"nonce":"abc"}'), isNull);
    expect(readAiLink(file(2, 5123, null)), isNull, reason: 'no secret');
    expect(readAiLink(file(2, 5123, '')), isNull);
    expect(readAiLink(file(2, 5123, 'abc')), isNull, reason: 'too short');
    expect(readAiLink(file(2, 5123, '!!${secretText.substring(2)}')), isNull, reason: 'not base64url');
    expect(readAiLink(file(2, 5123, aiLinkBase64(List.filled(31, 1)))), isNull);
    expect(readAiLink(file(2, 5123, aiLinkBase64(List.filled(33, 1)))), isNull);
    expect(readAiLink(file(2, '5123', secretText)), isNull);
    expect(readAiLink(file(2, 0, secretText)), isNull);
    expect(readAiLink(file(2, 70000, secretText)), isNull);
    expect(readAiLink(file(3, 5123, secretText)), isNull);
    expect(readAiLink('not json'), isNull);
    expect(readAiLink(''), isNull);
    expect(readAiLink('[]'), isNull);
  });

  test('readAiLinkPort reads only the port, from any integer format of 1 or more', () {
    expect(readAiLinkPort('{"format":1,"port":5123,"pid":42,"nonce":"abc"}'), 5123);
    expect(readAiLinkPort(file(2, 5124, secretText)), 5124);
    expect(readAiLinkPort(file(2, 5124, 'bad')), 5124, reason: 'a bad secret still names a port');
    expect(readAiLinkPort('{"format":3,"port":5125}'), 5125);
    expect(readAiLinkPort('{"format":"2","port":5125}'), isNull);
    expect(readAiLinkPort('{"format":0,"port":5125}'), isNull);
    expect(readAiLinkPort('{"port":5125}'), isNull);
    expect(readAiLinkPort('{"format":2,"port":0}'), isNull);
    expect(readAiLinkPort('{"format":2,"port":65536}'), isNull);
    expect(readAiLinkPort('{"format":2,"port":"1"}'), isNull);
    expect(readAiLinkPort('nope'), isNull);
    expect(readAiLinkPort('[]'), isNull);
  });

  test('the greeting is the version only', () {
    expect(aiLinkProtocol, 'ai-link/3');
    final line = aiLinkGreeting();
    expect(line, isNot(contains('\n')));
    expect(line, '{"noted":"ai-link/3"}');
    expect(readAiLinkGreetingVersion('$line\n'), 'ai-link/3');
    expect(readAiLinkGreetingVersion('{"noted":"ai-link/3","nonce":"a"}'), 'ai-link/3');
    expect(readAiLinkGreetingVersion('{"noted":"ai-link/4"}'), 'ai-link/4');
    for (final bad in ['', 'x', '[]', '{}', '{"noted":"other"}', '{"noted":"ai-link/"}', '{"noted":"ai-link/x"}', '{"noted":3}', 'HTTP/1.1 200 OK']) {
      expect(readAiLinkGreetingVersion(bad), isNull, reason: bad);
    }
    expect(aiLinkReadTimeout, const Duration(seconds: 5));
    expect(aiLinkApprovalTimeout, const Duration(seconds: 45));
    expect(aiLinkMaxConnections, 8);
    expect(aiLinkMaxRequestBytes, 1048576);
  });

  test('the hello carries a 43-character challenge', () {
    final c = 'A' * 43;
    final line = aiLinkHello(c);
    expect(line, isNot(contains('\n')));
    expect(readAiLinkHello('$line\n'), c);
    expect(readAiLinkHello(aiLinkHello('A' * 42)), isNull);
    expect(readAiLinkHello(aiLinkHello('A' * 44)), isNull);
    expect(readAiLinkHello(aiLinkHello('${'A' * 42}=')), isNull);
    expect(readAiLinkHello(aiLinkHello('${'A' * 42}+')), isNull, reason: 'not url-safe');
    expect(readAiLinkHello('{"noted":"ai-link/3","op":"write_box","challenge":"$c"}'), isNull);
    expect(readAiLinkHello('{"noted":"ai-link/2","op":"hello","challenge":"$c"}'), isNull);
    expect(readAiLinkHello('{"noted":"ai-link/3","op":"hello"}'), isNull);
    expect(readAiLinkHello('nope'), isNull);
  });

  test('the proof is HMAC-SHA256 over the challenge and the port, pinned to an outside tool', () {
    final c = 'A' * 43;
    // openssl dgst -sha256 -mac HMAC -macopt hexkey:<00..1f> over
    // "noted ai-link/3 proof\n" + c + "\n5123" (and 5124).
    const at5123 = 'bc13b3167045dc35bc2949954f930e6002dd7ff4669de69096fec826f12c2e81';
    const at5124 = '2df7081c238772e6b9ee9226bb70ff9d3ad5c9b903450bd95fd65ef37d0500e5';
    expect(hex(aiLinkProofBytes(secretBytes, c, 5123)), at5123);
    expect(hex(aiLinkProofBytes(secretBytes, c, 5124)), at5124);
    expect(aiLinkProof(secretBytes, c, 5123), isNot(aiLinkProof(secretBytes, c, 5124)));
    expect(aiLinkProof(secretBytes, c, 5123), hasLength(43));
    final read = readAiLinkProof('${aiLinkProofLine(secretBytes, c, 5123)}\n')!;
    expect(hex(read), at5123);
    expect(aiLinkProofMatches(read, aiLinkProofBytes(secretBytes, c, 5123)), isTrue);
    expect(aiLinkProofMatches(read, aiLinkProofBytes(secretBytes, c, 5124)), isFalse);
  });

  test('readAiLinkProof is null for malformed lines and for a length other than 32', () {
    for (final bad in [
      '',
      'x',
      '{"noted":"ai-link/3"}',
      '{"noted":"ai-link/3","proof":3}',
      '{"noted":"ai-link/3","proof":"!!!"}',
      '{"noted":"ai-link/2","proof":"${aiLinkBase64(List.filled(32, 1))}"}',
      jsonEncode({'noted': 'ai-link/3', 'proof': aiLinkBase64(List.filled(31, 1))}),
      jsonEncode({'noted': 'ai-link/3', 'proof': aiLinkBase64(List.filled(33, 1))}),
    ]) {
      expect(readAiLinkProof(bad), isNull, reason: bad);
    }
  });

  test('aiLinkProofMatches is false for one flipped bit and for a length difference', () {
    final a = List<int>.generate(32, (i) => i);
    expect(aiLinkProofMatches(a, List<int>.from(a)), isTrue);
    for (var i = 0; i < 32; i++) {
      final b = List<int>.from(a)..[i] ^= 1;
      expect(aiLinkProofMatches(a, b), isFalse, reason: 'byte $i');
    }
    expect(aiLinkProofMatches(a, a.sublist(0, 31)), isFalse);
    expect(aiLinkProofMatches(a, [...a, 0]), isFalse);
  });

  test('a write_box request round-trips on a single line, with newlines and unicode in the content', () {
    const r = AiLinkWriteBox(
      code: 'noted_x',
      session: 'sess',
      app: 'Claude Code',
      box: 'b1',
      mode: AiLinkMode.append,
      content: 'line 1\nline 2 é 😀',
    );
    final line = r.encode();
    expect(line, isNot(contains('\n')));
    expect(line, contains('"noted":"ai-link/3"'));
    expect(line, contains('"op":"write_box"'));
    final back = AiLinkRequest.parse('$line\n') as AiLinkWriteBox;
    expect(back.code, 'noted_x');
    expect(back.session, 'sess');
    expect(back.app, 'Claude Code');
    expect(back.box, 'b1');
    expect(back.mode, AiLinkMode.append);
    expect(back.content, 'line 1\nline 2 é 😀');
  });

  test('grants goes with the three requests that change something, and is left out when null', () {
    AiLinkRequest again(AiLinkRequest r) => AiLinkRequest.parse(r.encode())!;
    AiLinkRequest write(String? g, [String? f]) =>
        AiLinkWriteBox(code: 'c', session: 's', box: 'b', mode: AiLinkMode.append, content: 'x', grants: g, grantsFolder: f);
    AiLinkRequest steward(String? g, [String? f]) =>
        AiLinkSteward(code: 'c', session: 's', stewardOp: 'create_page', grants: g, grantsFolder: f);
    AiLinkRequest merge(String? g, [String? f]) =>
        AiLinkProposeMerge(code: 'c', session: 's', request: 'r', content: 'x', grants: g, grantsFolder: f);
    for (final make in [write, steward, merge]) {
      expect(again(make('rev1')).grants, 'rev1');
      expect(again(make(null)).grants, isNull);
      expect(make(null).encode(), isNot(contains('grants')));
      final json = jsonDecode(make('rev1').encode()) as Map<String, Object?>;
      for (final bad in [1, '', 'x' * 65, <String>[]]) {
        expect(AiLinkRequest.parse(jsonEncode({...json, 'grants': bad})), isA<AiLinkMalformed>(), reason: '$bad');
        expect(AiLinkRequest.parse(jsonEncode({...json, 'grantsFolder': bad})), isA<AiLinkMalformed>(), reason: 'folder $bad');
      }
      // The chosen folder goes beside the revision, and never alone.
      expect((again(make('rev1', 'id-1')).grants, again(make('rev1', 'id-1')).grantsFolder), ('rev1', 'id-1'));
      expect(again(make('rev1')).grantsFolder, isNull);
      expect(again(make(null, 'id-1')), isA<AiLinkMalformed>());
    }
  });

  test('write_box modes are append, replace_ai and replace on the wire', () {
    expect(AiLinkMode.values.map((m) => m.wire), ['append', 'replace_ai', 'replace']);
    for (final mode in AiLinkMode.values) {
      final r = AiLinkWriteBox(code: 'c', session: 's', box: 'b', mode: mode, content: 'x');
      expect(r.encode(), contains('"mode":"${mode.wire}"'));
      expect((AiLinkRequest.parse(r.encode()) as AiLinkWriteBox).mode, mode);
    }
    final line = jsonEncode({
      'noted': 'ai-link/3', 'op': 'write_box', 'code': 'c', 'session': 's', 'box': 'b', 'content': 'x',
      'mode': 'replaceAi',
    });
    expect(AiLinkRequest.parse(line), isA<AiLinkMalformed>());
  });

  test('not_permitted is an error code with its message', () {
    expect(AiLinkCode.fromWire('not_permitted'), AiLinkCode.notPermitted);
    final e = AiLinkResponse.decode(AiLinkResponse.error(AiLinkCode.notPermitted).encode()) as AiLinkError;
    expect(e.code, AiLinkCode.notPermitted);
    expect(
      e.message,
      "This box's Writer permission doesn't allow that. Ask the user to change it in the box.",
    );
  });

  test('app is optional', () {
    const r = AiLinkDescribeCode(code: 'c', session: 's');
    expect(r.encode(), isNot(contains('"app"')));
    final back = AiLinkRequest.parse(r.encode()) as AiLinkDescribeCode;
    expect(back.app, isNull);
    expect(back.session, 's');
  });

  test('access requests carry an action and an optional target', () {
    for (final action in AiLinkAction.values) {
      final r = AiLinkAccess(code: 'c', session: 's', action: action, target: 'x');
      final back = AiLinkRequest.parse(r.encode()) as AiLinkAccess;
      expect(back.action, action);
      expect(back.target, 'x');
    }
    expect(AiLinkAction.values.map((a) => a.wire), ['read_box', 'read_page', 'list_pages', 'search']);
    final none = AiLinkRequest.parse(const AiLinkAccess(code: 'c', session: 's', action: AiLinkAction.listPages).encode()) as AiLinkAccess;
    expect(none.target, isNull);
    expect(const AiLinkAccess(code: 'c', session: 's', action: AiLinkAction.listPages).encode(), isNot(contains('target')));
  });

  test('describe_code requests round-trip', () {
    final back = AiLinkRequest.parse(const AiLinkDescribeCode(code: 'c', session: 's', app: 'a').encode());
    expect(back, isA<AiLinkDescribeCode>());
    expect(back!.op, 'describe_code');
  });

  test('anything that is not a JSON object with noted=ai-link/3 parses to null', () {
    for (final bad in [
      '',
      'nope',
      '[]',
      '"x"',
      '{"noted":',
      'GET / HTTP/1.1',
      'POST /mcp HTTP/1.1\r\nHost: localhost',
      '{}',
      '{"noted":"ai-link/1","op":"write_box"}',
      '{"noted":"other","op":"describe_code","code":"c","session":"s"}',
      '{"noted":2}',
    ]) {
      expect(AiLinkRequest.parse(bad), isNull, reason: bad);
    }
  });

  test('this protocol with a bad shape is malformed, to be answered bad_request', () {
    Map<String, Object?> ok() => {
      'noted': 'ai-link/3',
      'op': 'write_box',
      'code': 'c',
      'session': 's',
      'box': 'b',
      'mode': 'replace',
      'content': 'x',
    };
    expect(AiLinkRequest.parse(jsonEncode(ok())), isA<AiLinkWriteBox>());
    final changes = <String, Object?>{
      'op': 'delete_box',
      'mode': 'prepend',
      'code': 5,
      'session': '',
      'box': null,
      'content': ['x'],
      'app': 3,
    };
    for (final change in changes.entries) {
      expect(AiLinkRequest.parse(jsonEncode({...ok(), change.key: change.value})), isA<AiLinkMalformed>(), reason: change.key);
    }
    for (final key in ['op', 'code', 'session', 'box', 'mode', 'content']) {
      expect(AiLinkRequest.parse(jsonEncode({...ok()}..remove(key))), isA<AiLinkMalformed>(), reason: 'no $key');
    }
    final badAction = jsonEncode({'noted': 'ai-link/3', 'op': 'access', 'code': 'c', 'session': 's', 'action': 'delete'});
    expect(AiLinkRequest.parse(badAction), isA<AiLinkMalformed>());
    final badTarget = jsonEncode({'noted': 'ai-link/3', 'op': 'access', 'code': 'c', 'session': 's', 'action': 'search', 'target': 1});
    expect(AiLinkRequest.parse(badTarget), isA<AiLinkMalformed>());
    expect((AiLinkRequest.parse('{"noted":"ai-link/3"}') as AiLinkMalformed).message, isNotEmpty);
  });

  test('the error codes', () {
    expect(AiLinkCode.values.map((c) => c.wire), [
      'bad_request',
      'bad_code',
      'expired',
      'not_approved',
      'timeout',
      'wrong_role',
      'no_box',
      'conflict',
      'locked',
      'not_writable',
      'no_request',
      'not_permitted',
      'save_failed',
      'stale',
      'not_supported',
      'busy',
      'not_running',
      'unknown',
    ]);
    expect(AiLinkCode.fromWire('bad_token'), isNull);
    expect(AiLinkCode.fromWire('not_owner'), isNull);
    expect(AiLinkCode.notRunning.defaultMessage, contains('This needs Noted running'));
  });

  test('responses round-trip, with a default message per code', () {
    const written = AiLinkResponse.written(box: 'b');
    expect(written.encode(), '{"ok":true,"box":"b"}');
    final w = AiLinkResponse.decode(written.encode()) as AiLinkWritten;
    expect(w.ok, isTrue);
    expect(w.box, 'b');

    for (final code in AiLinkCode.values) {
      expect(code.defaultMessage, isNotEmpty);
      final line = AiLinkResponse.error(code).encode();
      expect(line, isNot(contains('\n')));
      final back = AiLinkResponse.decode(line) as AiLinkError;
      expect(back.ok, isFalse);
      expect(back.code, code);
      expect(back.message, code.defaultMessage);
    }
    final custom = AiLinkResponse.error(AiLinkCode.locked, 'Read only.');
    expect((AiLinkResponse.decode(custom.encode()) as AiLinkError).message, 'Read only.');
  });

  test('grants round-trip in both shapes', () {
    const box = AiLinkResponse.granted(AiLinkBoxGrant(box: 'b', page: 'p'));
    expect(box.encode(), '{"ok":true,"grant":{"kind":"box","box":"b","page":"p"}}');
    final b = (AiLinkResponse.decode(box.encode()) as AiLinkGranted).grant as AiLinkBoxGrant;
    expect((b.box, b.page), ('b', 'p'));

    const pages = AiLinkResponse.granted(AiLinkPagesGrant(pages: ['p1', 'p2']));
    expect(pages.encode(), '{"ok":true,"grant":{"kind":"pages","pages":["p1","p2"]}}');
    final p = (AiLinkResponse.decode(pages.encode()) as AiLinkGranted).grant as AiLinkPagesGrant;
    expect(p.pages, ['p1', 'p2']);
    const none = AiLinkResponse.granted(AiLinkPagesGrant(pages: []));
    expect(((AiLinkResponse.decode(none.encode()) as AiLinkGranted).grant as AiLinkPagesGrant).pages, isEmpty);
  });

  test('describe_code answers round-trip', () {
    const d = AiLinkResponse.described(kind: 'box', id: 'b', role: 'writer', expires: '2026-12-01T00:00:00.000Z');
    final back = AiLinkResponse.decode(d.encode()) as AiLinkDescribed;
    expect((back.kind, back.id, back.role, back.expires), ('box', 'b', 'writer', '2026-12-01T00:00:00.000Z'));
    const never = AiLinkResponse.described(kind: 'page', id: 'p', role: 'reader');
    expect(never.encode(), contains('"expires":null'));
    expect((AiLinkResponse.decode(never.encode()) as AiLinkDescribed).expires, isNull);
    // A role an older build doesn't know is passed on as it is.
    final organize = AiLinkDescribed.of(
      AiCode(
        id: 'c',
        target: const AiCodeTarget.binder('b'),
        roleName: 'organize',
        label: 'L',
        hash: 'h',
        created: DateTime.utc(2026),
        expires: DateTime.utc(2027),
      ),
    );
    expect(organize.encode(), jsonEncode({'ok': true, 'kind': 'binder', 'id': 'b', 'role': 'organize', 'expires': '2027-01-01T00:00:00.000Z'}));
    expect((AiLinkResponse.decode(organize.encode()) as AiLinkDescribed).role, 'organize');
  });

  test('malformed responses are null', () {
    for (final bad in [
      '',
      'x',
      '[]',
      '{}',
      '{"ok":true}',
      '{"ok":true,"page":"p"}',
      '{"ok":true,"grant":{"kind":"pages","pages":[1]}}',
      '{"ok":true,"grant":{"kind":"box","box":"b"}}',
      '{"ok":true,"grant":{"kind":"cloud"}}',
      '{"ok":true,"kind":"box","id":"b"}',
      '{"ok":false}',
      '{"ok":false,"code":"mystery"}',
      '{"ok":"yes"}',
    ]) {
      expect(AiLinkResponse.decode(bad), isNull, reason: bad);
    }
  });

  test('a code from a newer app keeps its message', () {
    final r = AiLinkResponse.decode('{"ok":false,"code":"mystery","message":"Try later."}') as AiLinkError;
    expect(r.ok, isFalse);
    expect(r.code, AiLinkCode.unknown);
    expect(r.wireCode, 'mystery');
    expect(r.message, 'Try later.');
    expect(r.encode(), '{"ok":false,"code":"mystery","message":"Try later."}');
    expect(AiLinkCode.fromWire('unknown'), isNull);
    expect(AiLinkResponse.decode('{"ok":false,"code":"busy"}') as AiLinkError, isA<AiLinkError>().having((e) => e.wireCode, 'wireCode', 'busy'));
  });

  test('session and app lengths are limited', () {
    String line({String session = 's', Object? app}) =>
        jsonEncode({'noted': 'ai-link/3', 'op': 'describe_code', 'code': 'c', 'session': session, 'app': ?app});
    expect(AiLinkRequest.parse(line(session: 's' * 128, app: 'a' * 200)), isA<AiLinkDescribeCode>());
    expect(AiLinkRequest.parse(line(session: 's' * 129)), isA<AiLinkMalformed>());
    expect(AiLinkRequest.parse(line(app: 'a' * 201)), isA<AiLinkMalformed>());
  });

  test('read_box and read_page need a target; list_pages and search do not', () {
    String line(String action, [Object? target]) =>
        jsonEncode({'noted': 'ai-link/3', 'op': 'access', 'code': 'c', 'session': 's', 'action': action, 'target': ?target});
    for (final a in ['read_box', 'read_page']) {
      expect(AiLinkRequest.parse(line(a)), isA<AiLinkMalformed>(), reason: a);
      expect(AiLinkRequest.parse(line(a, '')), isA<AiLinkMalformed>(), reason: a);
      expect(AiLinkRequest.parse(line(a, 'x')), isA<AiLinkAccess>(), reason: a);
    }
    expect(AiLinkRequest.parse(line('list_pages')), isA<AiLinkAccess>());
    expect(AiLinkRequest.parse(line('search')), isA<AiLinkAccess>());
  });

  group('merge requests', () {
    test('merge_requests and propose_merge round-trip', () {
      const list = AiLinkMergeRequests(code: 'c', session: 's', app: 'a');
      expect(list.op, 'merge_requests');
      final back = AiLinkRequest.parse(list.encode()) as AiLinkMergeRequests;
      expect(back.code, 'c');
      expect(back.app, 'a');

      const propose = AiLinkProposeMerge(code: 'c', session: 's', request: 'r1', content: '# Merged\n\n"text"');
      expect(propose.op, 'propose_merge');
      final p = AiLinkRequest.parse(propose.encode()) as AiLinkProposeMerge;
      expect(p.request, 'r1');
      expect(p.content, '# Merged\n\n"text"');
      expect(propose.encode(), isNot(contains('\n')));
    });

    test('a propose_merge without a request or content is malformed', () {
      String line(Map<String, Object?> extra) =>
          jsonEncode({'noted': 'ai-link/3', 'op': 'propose_merge', 'code': 'c', 'session': 's', ...extra});
      expect(AiLinkRequest.parse(line({'request': 'r', 'content': 'x'})), isA<AiLinkProposeMerge>());
      expect(AiLinkRequest.parse(line({'request': 'r', 'content': ''})), isA<AiLinkProposeMerge>(), reason: 'empty is a valid string');
      expect(AiLinkRequest.parse(line({'content': 'x'})), isA<AiLinkMalformed>());
      expect(AiLinkRequest.parse(line({'request': '', 'content': 'x'})), isA<AiLinkMalformed>());
      expect(AiLinkRequest.parse(line({'request': 'r'})), isA<AiLinkMalformed>());
      expect(AiLinkRequest.parse(line({'request': 'r', 'content': 3})), isA<AiLinkMalformed>());
    });

    test('the answers round-trip', () {
      const item = AiLinkMergeItem(
        id: 'r1',
        page: 'p',
        box: 'b',
        type: 'noted.note',
        mine: AiLinkMergeVersion(at: 5, device: 'PC'),
        theirs: AiLinkMergeVersion(at: 9),
      );
      final line = const AiLinkResponse.merges([item]).encode();
      expect(line, isNot(contains('\n')));
      final back = AiLinkResponse.decode(line) as AiLinkMerges;
      expect(back.items.single.id, 'r1');
      expect(back.items.single.mine.at, 5);
      expect(line, isNot(contains('markdown')));
      expect(back.items.single.mine.device, 'PC');
      expect(back.items.single.theirs.device, isNull);
      expect(back.items.single.theirs.at, 9);
      expect(AiLinkResponse.decode(const AiLinkResponse.merges([]).encode()), isA<AiLinkMerges>());
      expect(AiLinkResponse.decode('{"ok":true,"merges":[{"id":"x"}]}'), isNull);

      final proposed = AiLinkResponse.decode(const AiLinkResponse.proposed(request: 'r1').encode()) as AiLinkProposed;
      expect(proposed.request, 'r1');
      expect(proposed.ok, isTrue);
      expect(AiLinkResponse.decode('{"ok":true,"proposed":3}'), isNull);

      final gone = AiLinkResponse.decode(AiLinkResponse.error(AiLinkCode.noRequest).encode()) as AiLinkError;
      expect(gone.code, AiLinkCode.noRequest);
    });
  });
}
