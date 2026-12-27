// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The width of a scrollbar's track.
const double collectionScrollbarSize = 10;

/// A scrollbar of the table, inside a [Stack]. Nothing when all of the table
/// shows.
class CollectionScrollbar extends StatelessWidget {
  const CollectionScrollbar({
    super.key,
    required this.axis,
    required this.track,
    required this.view,
    required this.extent,
    required this.offset,
    required this.onScroll,
  });

  final Axis axis;
  final Rect track;

  /// How much of [extent] shows, from [offset].
  final double view;
  final double extent;
  final double offset;

  /// The thumb was dragged over this much of the table.
  final ValueChanged<double> onScroll;

  static const double _least = 24;

  @override
  Widget build(BuildContext context) {
    final across = axis == Axis.horizontal;
    final length = across ? track.width : track.height;
    if (view <= 0 || extent <= view || length < 2 * _least) return const SizedBox.shrink();
    final thumb = math.max(_least, length * view / extent);
    // What a unit of the thumb's way is on the table.
    final scale = (extent - view) / (length - thumb);
    final at = offset / scale;
    void drag(DragUpdateDetails details) => onScroll(details.primaryDelta! * scale);
    return Positioned(
      key: ValueKey('collection-scrollbar-${axis.name}'),
      left: across ? track.left + at : track.left,
      top: across ? track.top : track.top + at,
      width: across ? thumb : track.width,
      height: across ? track.height : thumb,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onHorizontalDragUpdate: across ? drag : null,
        onVerticalDragUpdate: across ? null : drag,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
    );
  }
}
