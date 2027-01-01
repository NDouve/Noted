// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';

/// A [Tooltip] in a semantics node of its own ([TooltipAnchor]). The app uses
/// it in place of [Tooltip] everywhere (`tooltip_source_test`).
class NotedTooltip extends StatelessWidget {
  const NotedTooltip({
    super.key,
    required this.message,
    this.excludeFromSemantics,
    this.waitDuration,
    this.preferBelow,
    this.positionDelegate,
    this.ownNode = true,
    required this.child,
  });

  final String message;
  final bool? excludeFromSemantics;
  final Duration? waitDuration;
  final bool? preferBelow;
  final TooltipPositionDelegate? positionDelegate;

  /// False for the one tooltip of a node that is already its control's own: under
  /// a [MergeSemantics] (one more node there would be merged away), inside a
  /// button, or on a row that has a node. A second such tooltip on one node is
  /// refused. Under an [ExcludeSemantics] no tooltip works.
  final bool ownNode;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tooltip = Tooltip(
      message: message,
      excludeFromSemantics: excludeFromSemantics,
      waitDuration: waitDuration,
      preferBelow: preferBelow,
      positionDelegate: positionDelegate,
      child: child,
    );
    return ownNode ? TooltipAnchor(child: tooltip) : tooltip;
  }
}

/// The semantics node a control with a tooltip needs around it, unless the
/// control is an [IconButton] (which makes its own).
///
/// A shown tooltip is a child of its control's semantics node. Without a node
/// of its own the control passes that on to the node around it, which keeps
/// one such mark: the tooltips of its other controls are then children of
/// nothing (flutter/flutter#197194). The Windows engine refuses an update with
/// such a tooltip and keeps an old accessibility tree, and a screen reader
/// that reads that tree crashes the app.
class TooltipAnchor extends StatelessWidget {
  const TooltipAnchor({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(container: true, child: child);
}
