// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../model_model.dart';

const Key modelUnitDialogKey = ValueKey('model-unit-dialog');

/// What each unit is called.
String modelUnitName(ModelFileUnit unit) => switch (unit) {
  ModelFileUnit.micron => 'Micrometers',
  ModelFileUnit.mm => 'Millimeters',
  ModelFileUnit.cm => 'Centimeters',
  ModelFileUnit.inch => 'Inches',
  ModelFileUnit.foot => 'Feet',
  ModelFileUnit.meter => 'Meters',
};

/// Asks which unit the numbers of the STL [fileName] are in; millimeters are
/// chosen. Null when the user cancels.
Future<ModelFileUnit?> askModelUnit(BuildContext context, String fileName) {
  var chosen = ModelFileUnit.mm;
  return showDialog<ModelFileUnit>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final metrics = NotedMetrics.of(context);
        return AlertDialog(
          key: modelUnitDialogKey,
          scrollable: true,
          title: const Text('Unit of the file'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: metrics.space2,
            children: [
              Text('$fileName doesn\'t say what its numbers measure.'),
              DropdownButton<ModelFileUnit>(
                value: chosen,
                isExpanded: true,
                onChanged: (unit) => setState(() => chosen = unit!),
                items: [
                  for (final unit in ModelFileUnit.values)
                    DropdownMenuItem(value: unit, child: Text(modelUnitName(unit))),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, chosen), child: const Text('Add')),
          ],
        );
      },
    ),
  );
}
