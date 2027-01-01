// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'noted_colors.dart';
import 'noted_theme.dart';

/// Pointer events received during the latest tool session.
@immutable
final class InputStats {
  const InputStats(this.points, this.first, this.last);

  const InputStats.start(Duration t) : this(1, t, t);

  final int points;
  final Duration first;
  final Duration last;

  InputStats add(Duration t) => InputStats(points + 1, first, t);

  @override
  String toString() {
    final seconds = (last - first).inMicroseconds / 1e6;
    final rate = seconds > 0 ? (points - 1) / seconds : 0;
    return 'Input: ${rate.round()} pts/s · $points pts · ${seconds.toStringAsFixed(2)} s';
  }
}

/// Debug builds only: how many pointer events the last stroke received, to
/// check that no input is lost on the device being tested.
class InputReadout extends StatelessWidget {
  const InputReadout({super.key, required this.stats});

  final ValueListenable<InputStats?> stats;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final colors = NotedColors.of(context);
    return ValueListenableBuilder<InputStats?>(
      valueListenable: stats,
      builder: (context, s, _) => s == null
          ? const SizedBox.shrink()
          : DecoratedBox(
              decoration: BoxDecoration(
                color: colors.readoutBackground,
                borderRadius: metrics.borderSm,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: metrics.space2,
                  vertical: metrics.space1,
                ),
                child: Text(
                  s.toString(),
                  style: NotedTypography.of(context).small.copyWith(
                    color: colors.onReadout,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
    );
  }
}
