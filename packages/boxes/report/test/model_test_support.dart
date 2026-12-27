// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_box_report/report_data.dart';
import 'package:noted_box_report/report_model.dart';

/// A box stored as [json], through the text it is saved as.
VisualData visualOf(Object? json) => const VisualCodec().decode(jsonDecode(jsonEncode(json)), 1);

SlicerData slicerOf(Object? json) => const SlicerCodec().decode(jsonDecode(jsonEncode(json)), 1);

/// A Visual with everything the form has, on a sheet.
Map<String, Object?> visualJson() => {
  'v': 1,
  'title': 'Sales',
  'source': {
    'kind': 'sheet',
    'box': 's',
    'sheet': 'id-Main',
    'range': {'top': 0, 'left': 0, 'bottom': 9, 'right': 2},
    'header': true,
  },
  'fields': [
    {'id': 'f1', 'name': 'Region', 'type': 'text'},
    {'id': 'f2', 'name': 'Amount', 'nth': 1, 'type': 'number', 'unit': 'kg'},
  ],
  'chart': {
    'kind': 'bar',
    'mode': 'stacked',
    'dimension': 'f1',
    'bucket': 'month',
    'series': 'f1',
    'measures': [
      {'id': 'm1', 'field': 'f2', 'aggregation': 'sum', 'name': 'Total'},
    ],
    'x': 'f2',
    'y': 'f2',
    'columns': ['f1'],
    'sort': {'by': 'm1', 'direction': 'descending'},
    'top': {'n': 3, 'measure': 'm1'},
    'bins': [0, 1.5],
    'marks': ['line', 'column'],
  },
};

Map<String, Object?> slicerJson() => {
  'v': 1,
  'title': 'Where',
  'source': {
    'kind': 'sheet',
    'box': 's',
    'sheet': 'id-Main',
    'range': {'top': 0, 'left': 0, 'bottom': 9, 'right': 2},
    'header': true,
  },
  'field': {'name': 'Region', 'type': 'text'},
  'pick': {
    'mode': 'values',
    'values': ['North', null],
  },
};

/// A Visual that has just picked the sheet of [box] with columns of [types].
VisualData picked(Map<String, FieldType> types, [VisualData? from, String box = 's']) => VisualCommands.pickSource(
  from ?? VisualData.empty(),
  SheetRef(box: box, sheet: 'id-Main', header: true),
  columnsNamed(types.keys),
  types.values.toList(),
);

/// The id of the field named [name].
String idOf(VisualData data, String name) => data.fields.firstWhere((field) => field.name == name).id;

/// The name of the field with [id].
String? nameOf(VisualData data, String? id) => data.field(id)?.name;
