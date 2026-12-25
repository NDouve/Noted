// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// One way to begin a collection.
typedef StartingPoint = ({String id, String name, String about, IconData icon, VoidCallback onStart});

/// What a new box shows: the ways to begin. The box is still empty then.
class StartingPoints extends StatelessWidget {
  const StartingPoints({super.key, required this.points});

  final List<StartingPoint> points;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    return SingleChildScrollView(
      padding: EdgeInsets.all(metrics.space4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text('New collection', style: type.bodyStrong)),
          SizedBox(height: metrics.space3),
          Wrap(
            spacing: metrics.space3,
            runSpacing: metrics.space3,
            children: [
              for (final point in points)
                SizedBox(
                  width: 240,
                  child: OutlinedButton(
                    key: ValueKey('collection-start-${point.id}'),
                    style: OutlinedButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      padding: EdgeInsets.all(metrics.space3),
                      shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
                      side: BorderSide(color: NotedColors.of(context).outlineControl),
                    ),
                    onPressed: point.onStart,
                    child: Row(
                      children: [
                        Icon(point.icon, size: metrics.icon, color: scheme.primary),
                        SizedBox(width: metrics.space3),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(point.name, style: type.bodyStrong),
                              Text(point.about, style: type.small.copyWith(color: scheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
