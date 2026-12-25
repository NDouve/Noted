// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/microsoft.dart';
import 'package:noted_sync/noted_sync.dart';

import '../../noted_sync/test/fake_graph.dart';
import '../tool/graph_probe.dart';
import 'support/fake_microsoft.dart';

void main() {
  late FakeMicrosoft microsoft;
  late FakeGraph graph;
  late MicrosoftHttp client;
  setUp(() async {
    microsoft = await FakeMicrosoft.start();
    microsoft.graph.addFolder('Notes/Probe');
    graph = microsoft.graph;
    // The fake only: every connection goes to this computer.
    client = MicrosoftHttp(
      MicrosoftAddresses(graph: graph.origin, authority: graph.origin.resolve('/common')),
      dial: (address, port, host) => Socket.connect('127.0.0.1', graph.origin.port),
    );
    microsoft.beforeToken = (form) async {
      if (form.containsKey('device_code')) microsoft.approve();
    };
  });
  tearDown(() async {
    client.close();
    await microsoft.close();
  });

  Future<(int, List<String>)> probe([List<String> args = const ['Notes/Probe'], String? id = 'app-id']) async {
    final out = StringBuffer();
    final code = await runProbe(args, client, clientId: id, out: out, clock: _NoWait());
    for (final secret in [graph.expectedToken, 'device-secret', 'refresh-', 'tempauth', '/upload/']) {
      expect('$out', isNot(contains(secret)));
    }
    return (code, const LineSplitter().convert('$out'));
  }

  List<String> failed(List<String> lines) => [
    for (final l in lines)
      if (l.startsWith('FAILED')) l,
  ];

  test('every check passes on a OneDrive that does as it is asked', () async {
    final (code, lines) = await probe();
    expect(failed(lines), isEmpty);
    expect(code, 0);
    expect(lines.where((l) => l.startsWith('ok: ')), hasLength(5));
    expect(lines.first, contains('ABCD-1234'));
    expect(graph.foreignWrites, isEmpty);
    expect(graph.lookup('Notes/Probe/Inbox.md'), isNotNull);
  });

  for (final (name, change, fails) in <(String, void Function(FakeGraph g), List<String>)>[
    ('a session that takes a stale version', (g) => g.ignoresCondition.add(WriteStep.session), ['already at the session', 'when the session is made']),
    ('a commit that takes a stale version', (g) => g.ignoresCondition.add(WriteStep.commit), ['conflictBehavior: fail', 'an edit between']),
    (
      'a commit that lands twice',
      (g) => g
        ..ignoresCondition.add(WriteStep.commit)
        ..keepsSessions = true,
      ['conflictBehavior: fail', 'an edit between', 'repeated'],
    ),
    ('bytes that are published before the commit', (g) => g.ignoresDefer = true, ['conflictBehavior: fail', 'a stale If-Match', 'an edit between', 'repeated']),
  ]) {
    test('finds $name', () async {
      change(graph);
      final (code, lines) = await probe();
      expect(code, 1);
      final found = failed(lines);
      expect(found, hasLength(fails.length), reason: found.join('\n'));
      for (final (i, f) in fails.indexed) {
        expect(found[i], contains(f));
      }
    });
  }

  test('writes nothing to a work account, a folder that isn\'t there or one with an inbox', () async {
    graph.addFile('Notes/Mine/Inbox.md', utf8.encode('mine'));
    expect((await probe(['Notes/None'])).$2.last, contains('no such folder'));
    expect((await probe(['Notes/Mine'])).$2.last, contains('Choose another folder'));
    graph.driveType = 'business';
    expect((await probe()).$2.last, contains('isn\'t a personal OneDrive'));
    expect(graph.writes(), isEmpty);
  });

  test('asks nobody without a folder and an app id', () async {
    for (final (args, id) in <(List<String>, String?)>[([], 'id'), (['a', 'b'], 'id'), (['--help'], 'id'), (['a'], null), (['a'], ' ')]) {
      expect((await probe(args, id)).$1, 64);
    }
    expect([microsoft.forms, graph.requests], [isEmpty, isEmpty]);
  });

  test('is not in the container\'s image', () {
    final taken = [
      for (final l in File('Dockerfile.dockerignore').readAsLinesSync())
        if (l.trim().startsWith('!')) l.trim(),
    ];
    expect(taken.where((l) => l.startsWith('!packages/noted_connector')), [
      '!packages/noted_connector/pubspec.yaml', '!packages/noted_connector/lib', '!packages/noted_connector/bin', //
    ]);
    expect(taken.where((l) => l.contains('*') || l.contains('tool')), isEmpty);
  });
}

final class _NoWait implements Clock {
  DateTime _time = DateTime.utc(2026, 12, 24);

  @override
  DateTime now() => _time;

  @override
  Future<void> delay(Duration d) async => _time = _time.add(d);
}
