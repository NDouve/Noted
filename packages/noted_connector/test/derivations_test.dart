// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/derivations.dart';

void main() {
  late List<String> started;
  late Map<String, Completer<Uint8List>> running;
  late Derivations queue;
  setUp(() {
    started = [];
    running = {};
    queue = Derivations((phrase, salt) {
      started.add(phrase);
      return (running[phrase] = Completer()).future;
    });
  });

  Future<Uint8List?> ask(String connection, String phrase) {
    final release = queue.want(connection, phrase);
    return queue.derive(connection, phrase, 'salt').then<Uint8List?>((k) => k, onError: (_) => null).whenComplete(release);
  }

  Future<void> finish(String phrase) async {
    running.remove(phrase)!.complete(Uint8List(32));
    await pumpEventQueue();
  }

  test('a flood of phrases on one connection doesn\'t hold up another\'s', () async {
    for (var i = 0; i < 100; i++) {
      unawaited(ask('flood', 'f$i'));
    }
    expect(started, ['f0'], reason: 'one at a time for a connection');
    unawaited(ask('other', 'o'));
    expect(started, ['f0', 'o'], reason: 'the other connection starts at once');
  });

  test('two at most in the process, and the connections take turns', () async {
    for (final p in ['a1', 'a2', 'a3', 'b1', 'b2', 'c1']) {
      unawaited(ask(p[0], p));
    }
    expect(started, ['a1', 'b1']);
    await finish('a1');
    expect(started, ['a1', 'b1', 'c1'], reason: 'c waited, a just had its turn');
    await finish('b1');
    await finish('c1');
    expect(started.sublist(3).toSet(), {'a2', 'b2'});
    await finish('a2');
    expect(started.last, 'a3');
  });

  test('a failed derivation frees its place', () async {
    final failed = ask('a', 'a1');
    unawaited(ask('a', 'a2'));
    running.remove('a1')!.completeError(StateError('no memory'));
    expect(await failed, isNull);
    await pumpEventQueue();
    expect(started, ['a1', 'a2']);
  });

  test('what no call waits for any more leaves the queue, and only that', () async {
    unawaited(ask('a', 'a1'));
    Future<Uint8List?> derive(String phrase) => queue.derive('a', phrase, 'salt').then<Uint8List?>((k) => k, onError: (_) => null);
    final gone = queue.want('a', 'a2'), other = queue.want('a', 'a3'), alsoOther = queue.want('a', 'a3');
    final dropped = derive('a2');
    unawaited(derive('a3'));
    gone();
    gone();
    other();
    expect(await dropped, isNull);
    await finish('a1');
    expect(started, ['a1', 'a3'], reason: 'one call still waits for a3');
    await finish('a3');
    alsoOther();
    expect(await derive('a4'), isNull, reason: 'its client had gone before it was asked for');
    expect(started, ['a1', 'a3']);
  });
}
