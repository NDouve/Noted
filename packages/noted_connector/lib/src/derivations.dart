// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart' show deriveProjectKey;
import 'package:noted_mcp/noted_mcp.dart' show DeriveProjectKey;

/// Works out project keys, which takes about a second of a processor each, a few
/// at a time: at most [atOnce] in the process and one for a connection, the
/// connections taking turns. Nothing is refused, counted or slowed down; one
/// connection's phrases only wait for each other.
final class Derivations {
  Derivations([this._derive = _inIsolate]);

  final DeriveProjectKey _derive;

  static const int atOnce = 2;

  // The connections with work waiting; the one whose turn is next comes first.
  final LinkedHashMap<String, Queue<_Job>> _waiting = LinkedHashMap();
  final Set<String> _running = {};
  final Map<(String, String), int> _wanted = {};
  final Set<_Job> _jobs = {};
  bool _closed = false;

  static Future<Uint8List> _inIsolate(String phrase, String salt) => Isolate.run(() => deriveProjectKey(phrase, salt));

  /// How many derivations wait for their turn.
  int get waiting => _waiting.values.fold(0, (n, jobs) => n + jobs.length);

  /// Says that a call of [connectionId] waits for [phrase], until the function it
  /// returns is called: when the call ends, or its client has gone. A derivation
  /// that hasn't started leaves the queue when no call waits for it.
  void Function() want(String connectionId, String phrase) {
    final id = (connectionId, phrase);
    _wanted[id] = (_wanted[id] ?? 0) + 1;
    var released = false;
    return () {
      if (released) return;
      released = true;
      final left = _wanted[id]! - 1;
      if (left > 0) {
        _wanted[id] = left;
        return;
      }
      _wanted.remove(id);
      final jobs = _waiting[connectionId];
      if (jobs == null) return;
      for (final job in [
        for (final j in jobs)
          if (j.phrase == phrase) j,
      ]) {
        jobs.remove(job);
        job.done.completeError(const _NobodyWaits());
      }
      if (jobs.isEmpty) _waiting.remove(connectionId);
    };
  }

  /// The key of [phrase], when it is [connectionId]'s turn. A call waits for it
  /// ([want]), or nothing is worked out.
  Future<Uint8List> derive(String connectionId, String phrase, String salt) {
    if (_closed || !_wanted.containsKey((connectionId, phrase))) return Future.error(const _NobodyWaits());
    final job = _Job(phrase, salt);
    (_waiting[connectionId] ??= Queue()).add(job);
    _start();
    return job.done.future;
  }

  /// Ends every wait. A key that is being worked out is thrown away.
  void close() {
    _closed = true;
    for (final job in [..._jobs, for (final jobs in _waiting.values) ...jobs]) {
      job.done.completeError(const _NobodyWaits());
    }
    _jobs.clear();
    _waiting.clear();
  }

  void _start() {
    while (_running.length < atOnce) {
      final next = _waiting.keys.where((c) => !_running.contains(c)).firstOrNull;
      if (next == null) return;
      final jobs = _waiting[next]!;
      final job = jobs.removeFirst();
      if (jobs.isEmpty) _waiting.remove(next);
      _running.add(next);
      _jobs.add(job);
      unawaited(
        Future.sync(() => _derive(job.phrase, job.salt)).then(
          (key) {
            if (_jobs.remove(job)) job.done.complete(key);
          },
          onError: (Object e, StackTrace s) {
            if (_jobs.remove(job)) job.done.completeError(e, s);
          },
        ).whenComplete(() {
          _running.remove(next);
          // It had its turn: behind the others.
          final left = _waiting.remove(next);
          if (left != null) _waiting[next] = left;
          _start();
        }),
      );
    }
  }
}

final class _Job {
  _Job(this.phrase, this.salt);

  final String phrase;
  final String salt;
  final Completer<Uint8List> done = Completer();
}

final class _NobodyWaits implements Exception {
  const _NobodyWaits();
}
