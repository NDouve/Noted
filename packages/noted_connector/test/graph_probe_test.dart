// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/microsoft.dart';
import 'package:noted_connector/src/onedrive.dart';
import 'package:noted_sync/noted_sync.dart';

import '../../noted_sync/test/fake_graph.dart';
import '../tool/graph_probe.dart';
import '../tool/store.dart' show readAccount;
import 'support/bench.dart';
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

  const inbox = 'Notes/Probe/Inbox.md';
  final out = StringBuffer();

  // Does what the probe asks for by hand, when it is still the probe's own file.
  void person() {
    if (graph.lookup(inbox) case final f? when utf8.decode(f.bytes).contains('Probe ')) {
      final asked = const LineSplitter().convert('$out').lastWhere((l) => l.contains('Inbox.md'), orElse: () => '');
      if (asked.startsWith('Delete ')) graph.delete(inbox);
      if (asked.startsWith('Rename ')) graph.rename(inbox, 'Old.md');
    }
  }

  Future<(int, List<String>)> probe({
    List<String> args = const ['Notes/Probe'],
    String? id = 'app-id',
    void Function()? onDelay,
    Clock? clock,
    Duration timeout = const Duration(seconds: 60),
    List<String> option = const [],
  }) async {
    out.clear();
    final (rest, acceptAccount) = probeAccount([...option, ...args]);
    final code = await runProbe(
      rest,
      client,
      clientId: id,
      out: out,
      clock: clock ?? _NoWait(onDelay ?? person),
      timeout: timeout,
      acceptAccount: acceptAccount,
    );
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
    expect(lines.where((l) => l.startsWith('ok: ')), hasLength(7));
    expect(lines.first, contains('ABCD-1234'));
    expect(graph.foreignWrites, isEmpty);
    expect(graph.lookup(inbox), isNull);
    expect(lines.last, contains('no Inbox.md'));
  });

  // The fault starts with the session of that number: with the first of its check.
  for (final (name, from, change, fails) in <(String, int, void Function(FakeGraph g), String)>[
    ('a commit that replaces a file that appeared', 1, (g) => g.ignoresCondition.add(WriteStep.commit), 'conflictBehavior: fail'),
    ('bytes that are published before the commit', 1, (g) => g.ignoresDefer = true, 'conflictBehavior: fail'),
    ('a session for a new file where one is', 3, (g) => g.ignoresCondition.add(WriteStep.session), 'already at the session'),
    ('a session that takes a stale version', 5, (g) => g.ignoresCondition.add(WriteStep.session), 'when the session is made'),
    ('a commit that takes a stale version', 6, (g) => g.ignoresCondition.add(WriteStep.commit), 'an edit between'),
    (
      'a commit that lands twice',
      8,
      (g) => g
        ..ignoresCondition.add(WriteStep.commit)
        ..keepsSessions = true,
      'repeated',
    ),
    ('a commit that brings a deleted file back', 10, (g) => g.ignoresCondition.add(WriteStep.commit), 'was deleted'),
    ('a commit that brings a renamed file back', 12, (g) => g.ignoresCondition.add(WriteStep.commit), 'was renamed'),
  ]) {
    test('finds $name, and stops there', () async {
      graph.onWrite = (step, _) async {
        if (graph.writes(WriteStep.session).length == from) change(graph);
      };
      final (code, lines) = await probe();
      expect(code, 1);
      expect(failed(lines).single, contains(fails));
      final at = lines.indexWhere((l) => l.startsWith('FAILED'));
      expect(lines.skip(at).where((l) => l.startsWith('ok: ')), isEmpty);
      expect(lines, contains('Not every check passed: leave --onedrive-filing off.'));
    });
  }

  // Nothing came back, but not because the file had gone: that says nothing.
  for (final (step, from, statuses) in [
    ('was deleted', 10, [401, 403, 409, 500, 507]),
    ('was renamed', 12, [401, 403, 404, 409, 500, 507]),
  ]) {
    for (final status in statuses) {
      test('a commit refused with $status after the file $step doesn\'t pass', () async {
        graph.onWrite = (_, _) async {
          if (graph.writes(WriteStep.session).length == from) graph.refuse[WriteStep.commit] = [(status, 'other')];
        };
        final (code, lines) = await probe();
        expect(code, 1);
        expect(failed(lines).single, allOf(contains(step), contains('HTTP $status')));
      });
    }
  }

  // The inbox stays as it was in all of these, which alone says nothing.
  for (final (which, session) in [('at once', 8), ('after a later edit', 9)]) {
    for (final status in [200, 201, 202, 401, 403, 409, 429, 500, 503]) {
      test('a commit repeated $which that is answered with $status doesn\'t pass', () async {
        graph.onWrite = (_, _) async {
          final [..., before, now] = [null, ...graph.writes().map((w) => w.step)];
          if (graph.writes(WriteStep.session).length != session || before != WriteStep.commit || now != WriteStep.commit) return;
          graph.refuse[WriteStep.commit] = [(status, 'other')];
        };
        final (code, lines) = await probe();
        expect(code, 1);
        expect(failed(lines).single, allOf(contains('repeated'), contains('HTTP $status')));
      });
    }
  }

  test('a commit that finds no file passes after it was deleted', () async {
    graph.onWrite = (_, _) async {
      if (graph.writes(WriteStep.session).length == 10) graph.refuse[WriteStep.commit] = [(404, 'itemNotFound')];
    };
    final (code, lines) = await probe();
    expect(failed(lines), isEmpty);
    expect(code, 0);
    expect(graph.refuse[WriteStep.commit], isEmpty);
  });

  for (final (name, asked, act, fails) in <(String, String, void Function(), String)>[
    ('renames the file instead of deleting it', 'Delete ', () => graph.rename(inbox, 'Old.md'), 'under another name'),
    ('deletes the file instead of renaming it', 'Rename ', () => graph.delete(inbox), 'deleted, not renamed'),
    ('changes the file that was to be renamed', 'Rename ', () {
      graph.replaceFile(inbox, utf8.encode('other'));
      graph.rename(inbox, 'Old.md');
    }, 'isn\'t the one this check wrote'),
    ('moves the file that was to be renamed', 'Rename ', () => graph.move(inbox, 'Notes'), 'no other name'),
  ]) {
    test('a person who $name ends the checks', () async {
      final (code, lines) = await probe(
        onDelay: () {
          if (graph.lookup(inbox) == null) return;
          const LineSplitter().convert('$out').last.startsWith(asked) ? act() : person();
        },
      );
      expect(code, 1);
      expect(failed(lines).single, contains(fails));
    });
  }

  test('a person may take longer than a request may', () async {
    const limit = Duration(seconds: 2);
    var asked = '';
    final since = Stopwatch()..start();
    final (code, lines) = await probe(
      timeout: limit,
      clock: _RealWait(() {
        final last = const LineSplitter().convert('$out').last;
        if (last != asked) {
          asked = last;
          since.reset();
        }
        if (since.elapsed > limit * 1.5) person();
      }),
    );
    expect(failed(lines), isEmpty);
    expect(code, 0);
  });

  test('an inbox that somebody else puts there or changes stays as it is, whenever that is', () async {
    final mine = utf8.encode('# Mine\n');
    await probe();
    final all = graph.requests.length;
    expect(all, greaterThan(50));
    var kept = 0;
    for (var i = 1; i <= all; i++) {
      graph.onRequest = null;
      for (final path in [inbox, 'Notes/Probe/Old.md']) {
        if (graph.lookup(path) != null) graph.delete(path);
      }
      graph.requests.clear();
      var here = 0;
      graph.onRequest = (_) {
        if (graph.requests.length != i) return;
        here++;
        graph.lookup(inbox) == null ? graph.addFile(inbox, mine) : graph.replaceFile(inbox, mine);
      };
      final (code, lines) = await probe();
      if (here == 0) continue;
      kept++;
      expect(utf8.decode(graph.lookup(inbox)?.bytes ?? const []), '# Mine\n', reason: 'request $i\n${lines.join('\n')}');
      expect(lines.last, isNot(startsWith('Delete')), reason: 'request $i');
      if (i < all) expect(code, 1, reason: 'request $i');
    }
    expect(kept, greaterThan(50));
  });

  test('a person who doesn\'t delete the file ends the checks, and is told what is left', () async {
    final (code, lines) = await probe(onDelay: () {});
    expect(code, 1);
    expect(failed(lines).single, contains('was deleted'));
    expect(lines.last, startsWith('Delete the Inbox.md in that folder by hand, if its last line is still "Probe '));
  });

  test('writes nothing to a work account, a folder that isn\'t there or one with an inbox', () async {
    graph.addFile('Notes/Mine/Inbox.md', utf8.encode('mine'));
    expect((await probe(args: ['Notes/None'])).$2.last, contains('no such folder'));
    expect((await probe(args: ['Notes/Mine'])).$2.last, contains('Choose another folder'));
    graph.driveType = 'business';
    expect((await probe()).$2.last, contains('isn\'t a personal OneDrive'));
    expect(graph.writes(), isEmpty);
  });

  test('with a data folder or a mark it goes on only with that account', () async {
    final time = TestClock();
    final bench = await Bench.start(onDrive: (files, store) => driveOn(microsoft, files: files, store: store, clock: time));
    addTearDown(bench.dispose);
    const refusal = 'This isn\'t the account the connector is signed in to. Nothing was written.';
    final ofFolder = ['--data-dir', bench.dataPath];
    expect((await probe(option: ofFolder)).$2.last, refusal, reason: 'it isn\'t signed in');

    final owner = Owner(bench);
    await owner.signIn();
    await owner.act('storage', {'kind': 'onedrive'});
    await owner.act('microsoft-start');
    microsoft.approve();
    await time.poll((bench.used as OneDriveStorage).signIn);
    expect((await probe(option: ofFolder)).$1, 0);
    final ofMark = ['--account', OneDriveStorage.markOf(readAccount(bench.dataPath)!)];
    expect((await probe(option: ofMark)).$1, 0);

    final written = graph.writes().length;
    microsoft.account = 'account-2';
    for (final option in [ofFolder, ofMark, ['--account', '']]) {
      final (code, lines) = await probe(option: option);
      expect(code, 1);
      expect(lines.last, refusal);
      expect(graph.writes(), hasLength(written));
    }

    expect((await probe(option: ['--data-dir', '${bench.temp.path}/none'])).$2.last, 'There is no store in this folder.');
    expect(graph.writes(), hasLength(written));
  });

  test('asks nobody without a folder and an app id', () async {
    for (final (args, id) in <(List<String>, String?)>[([], 'id'), (['a', 'b'], 'id'), (['--help'], 'id'), (['a'], null), (['a'], ' ')]) {
      expect((await probe(args: args, id: id)).$1, 64);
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

// The time that really passes, asked for more often.
final class _RealWait implements Clock {
  _RealWait(this._onDelay);

  final void Function() _onDelay;

  @override
  DateTime now() => DateTime.now();

  @override
  Future<void> delay(Duration d) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    _onDelay();
  }
}

final class _NoWait implements Clock {
  _NoWait(this._onDelay);

  final void Function() _onDelay;
  DateTime _time = DateTime.utc(2026, 12, 24);

  @override
  DateTime now() => _time;

  @override
  Future<void> delay(Duration d) async {
    _onDelay();
    _time = _time.add(d);
  }
}
