// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

/// A clock that stands still, except while a hung folder is waited for: then
/// the timers due in the next few seconds end, in order. Short timers are real,
/// and so are the waits before a file in use is tried again (up to 800 ms, on
/// Windows): [forward] waits for that file work, so it can't be the one to end them.
class TestClock {
  Duration now = Duration.zero;

  /// Set: it stands still then as well.
  bool held = false;
  Duration _until = Duration.zero;
  bool _running = false;
  final List<TestClockTimer> _timers = [];

  T run<T>(T Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, d, f) {
        if (d <= const Duration(milliseconds: 100)) return parent.createTimer(zone, d, f);
        if (_isRetryWait(d)) {
          _retrying++;
          return parent.createTimer(zone, d, () {
            _retrying--;
            f();
          });
        }
        final t = TestClockTimer(this, now + d, f);
        _timers.add(t);
        return t;
      },
    ),
  );

  // How many of the waits for a file in use run now. They are never cancelled.
  int _retrying = 0;

  // Whether the timer of [d] being made now is noted_core's wait for a file in use.
  static bool _isRetryWait(Duration d) =>
      d <= const Duration(milliseconds: 800) &&
      StackTrace.current.toString().contains(RegExp(r'storage/(replace_if_unchanged|drop_verified)\.dart'));

  /// Lets [d] pass from now.
  void pass(Duration d) {
    if (held) return;
    if (now + d > _until) _until = now + d;
    if (_running) return;
    _running = true;
    _step();
  }

  /// How long [forward] waits, in real time, for the work that a timer started
  /// before the next timer may end.
  static const Duration _stuck = Duration(seconds: 2);

  /// Lets [d] pass, a timer at a time; [settled] waits for what one started.
  /// Work that itself waits for a timer (a file in use is tried again after a
  /// while) would never end: then time passes meanwhile, also beyond [d].
  Future<void> forward(Duration d, Future<void> Function() settled) async {
    // The limits of the work that waits go by this clock: they don't run ahead of it.
    while (_retrying > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final end = now + d;
    while (true) {
      final due = _timers.where((t) => t.at <= end).toList()..sort((a, b) => a.at.compareTo(b.at));
      if (due.isEmpty) break;
      if (due.first.at > now) now = due.first.at;
      _timers.remove(due.first);
      due.first.end();
      var over = false;
      final work = settled().whenComplete(() => over = true);
      while (true) {
        final wake = Completer<void>();
        final timer = Zone.root.createTimer(_stuck, wake.complete);
        try {
          await Future.any([work, wake.future]);
        } finally {
          timer.cancel();
        }
        if (over) break;
        if (_timers.isEmpty) continue;
        final next = _timers.reduce((a, b) => b.at < a.at ? b : a);
        if (next.at > now) now = next.at;
        _timers.remove(next);
        next.end();
      }
    }
    if (now < end) now = end;
  }

  void _step() => Zone.root.createTimer(const Duration(milliseconds: 5), () {
    final due = _timers.where((t) => t.at <= _until).toList()..sort((a, b) => a.at.compareTo(b.at));
    if (due.isEmpty) {
      _running = false;
      return;
    }
    if (due.first.at > now) now = due.first.at;
    _timers.remove(due.first);
    due.first.end();
    _step();
  });
}

class TestClockTimer implements Timer {
  TestClockTimer(this._clock, this.at, this.end);
  final TestClock _clock;
  final Duration at;
  final void Function() end;

  @override
  void cancel() => _clock._timers.remove(this);

  @override
  bool get isActive => _clock._timers.contains(this);

  @override
  int get tick => 0;
}
