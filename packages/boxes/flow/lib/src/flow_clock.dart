// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

/// Where the flow box gets the current time, for the today line. Injected so
/// tests can fix it.
abstract interface class FlowClock {
  DateTime now();
}

/// The device's local time.
final class SystemFlowClock implements FlowClock {
  const SystemFlowClock();

  @override
  DateTime now() => DateTime.now();
}

/// A clock fixed at [time] (tests).
final class FixedFlowClock implements FlowClock {
  FixedFlowClock(this.time);

  DateTime time;

  @override
  DateTime now() => time;
}

/// Today's day number by [clock].
int flowToday(FlowClock clock) => flowDayOf(clock.now());

/// How long until the next local midnight by [clock], when the today line
/// moves.
Duration untilMidnight(FlowClock clock) {
  final now = clock.now();
  final next = DateTime(now.year, now.month, now.day + 1);
  final d = next.difference(now);
  return d.isNegative || d == Duration.zero ? const Duration(minutes: 1) : d + const Duration(seconds: 1);
}
