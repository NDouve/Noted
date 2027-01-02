// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// A binder's steward inbox badge (curator stage 1): the open, undeferred
/// entries of its inbox and its missed approvals (task 6), and a warning dot when a connected steward can't see
/// the binder (AI access Guarded). Nothing when there is neither.
class StewardInboxBadge extends StatelessWidget {
  const StewardInboxBadge({
    super.key,
    required this.count,
    required this.warn,
    this.missed = 0,
    this.proposals = 0,
    this.onTap,
  });

  /// Open inbox entries.
  final int count;

  /// Tracker proposals that wait for the user (open or out of date), counted
  /// into the badge with the entries.
  final int proposals;

  /// Missed approvals (device-local), counted into the badge with the entries.
  final int missed;
  final bool warn;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final total = count + missed + proposals;
    if (total == 0 && !warn) return const SizedBox.shrink();
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // One number, and what it is made of in the tip.
    final parts = [
      if (count > 0) count == 1 ? '1 inbox entry' : '$count inbox entries',
      if (proposals > 0) proposals == 1 ? '1 proposal' : '$proposals proposals',
      if (missed > 0) missed == 1 ? '1 missed approval' : '$missed missed approvals',
    ];
    final tip = [
      if (parts.length > 1) '${parts.take(parts.length - 1).join(', ')} and ${parts.last}' else ...parts,
      if (warn) "The steward can't see this binder",
    ].join('. ');
    return NotedTooltip(
      message: tip,
      child: InkWell(
        key: const ValueKey('steward-badge'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(m.radiusSm),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: m.space1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (total > 0)
                Container(
                  key: const ValueKey('steward-badge-count'),
                  padding: EdgeInsets.symmetric(horizontal: m.space1),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(m.radiusSm),
                  ),
                  child: Text(
                    '$total',
                    style: text.labelSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                ),
              if (warn)
                Container(
                  key: const ValueKey('steward-badge-warn'),
                  margin: EdgeInsets.only(left: total > 0 ? m.space1 : 0),
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: scheme.error,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
