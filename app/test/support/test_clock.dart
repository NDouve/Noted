// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

/// A clock that stands still, except while a hung folder is waited for: then
/// the timers due in the next few seconds end, in order. Short timers are real, and
/// so are the pauses before noted_core tries a file again that another process has
/// open: they are file work, as the tries are, and a test that waits for file work
/// does not move the clock.
class TestClock {
  /// The clock that the caller's timers run on, or null.
  static TestClock? get current => Zone.current[TestClock] as TestClock?;

  // The code that made a timer: the first frame that is not Dart's or this file's.
  static final RegExp _frame = RegExp(r'^#\d+\s+(.*\((?!dart:).*\))', multiLine: true);
  static String _maker(StackTrace from) =>
      _frame.allMatches('$from').map((m) => m.group(1)!).where((f) => !f.contains('test_clock.dart')).firstOrNull ?? 'unknown code';
  static final RegExp _retries = RegExp(r'package:noted_core/src/storage/(drop_verified|replace_if_unchanged)\.dart');

  Duration now = Duration.zero;

  /// Set: it stands still then as well.
  bool held = false;
  Duration _until = Duration.zero;

  /// Called before a timer ends, with the time that it is then: what is not so yet
  /// was not so at any time before.
  void Function(Duration to)? onMove;
  bool _running = false;
  final List<TestClockTimer> _timers = [];

  T run<T>(T Function() body) => runZoned(
    body,
    zoneValues: {TestClock: this},
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, d, f) {
        if (d <= const Duration(milliseconds: 100)) return parent.createTimer(zone, d, f);
        final from = StackTrace.current;
        if (_maker(from).contains(_retries)) return parent.createTimer(zone, d, f);
        final t = TestClockTimer(this, now + d, f, d, from);
        _timers.add(t);
        return t;
      },
    ),
  );

  /// Lets [d] pass from now.
  void pass(Duration d) {
    if (held) return;
    if (now + d > _until) _until = now + d;
    if (_running) return;
    _running = true;
    _step();
  }

  /// Lets [d] pass, a timer at a time; [settled] waits for what one started.
  Future<void> forward(Duration d, Future<void> Function() settled) async {
    final end = now + d;
    while (true) {
      final due = _timers.where((t) => t.at <= end).toList()..sort((a, b) => a.at.compareTo(b.at));
      if (due.isEmpty) break;
      if (due.first.at > now) now = due.first.at;
      _timers.remove(due.first);
      due.first.end();
      await settled();
    }
    if (now < end) now = end;
  }

  /// What waits for this clock to be moved, for the message of a wait that ran out of
  /// time: each timer, how long it is and which code made it.
  String get outstanding => _timers.isEmpty ? 'no timer' : [
    for (final t in _timers) '${t.length.inMilliseconds} ms from ${_maker(t.from)}',
  ].join(', ');

  void _step() => Zone.root.createTimer(const Duration(milliseconds: 5), () {
    final due = _timers.where((t) => t.at <= _until).toList()..sort((a, b) => a.at.compareTo(b.at));
    if (due.isEmpty) {
      _running = false;
      return;
    }
    onMove?.call(due.first.at > now ? due.first.at : now);
    if (due.first.at > now) now = due.first.at;
    _timers.remove(due.first);
    due.first.end();
    _step();
  });
}

class TestClockTimer implements Timer {
  TestClockTimer(this._clock, this.at, this.end, this.length, this.from);
  final TestClock _clock;
  final Duration at;
  final void Function() end;
  final Duration length;
  final StackTrace from;

  @override
  void cancel() => _clock._timers.remove(this);

  @override
  bool get isActive => _clock._timers.contains(this);

  @override
  int get tick => 0;
}
