// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_plan/plan_model.dart' show PlanUnits, parseLength;

import 'photos_text.dart';

/// The unit a box shows its lengths in. Lengths are stored in meters.
enum PhotosUnit {
  mm('mm', 0.001, 1),
  cm('cm', 0.01, 2),
  m('m', 1, 3),
  inch('in', 0.0254, 2),
  ft('ft', 0.3048, 3);

  const PhotosUnit(this.id, this.meters, this.decimals);

  /// The name in the data and after a number.
  final String id;

  /// One of it in meters.
  final double meters;

  /// How many decimals a length is shown with.
  final int decimals;

  static PhotosUnit? tryParse(Object? json) => values.where((unit) => unit.id == json).firstOrNull;

  /// A length without its unit: `12.30`.
  String number(double meters) => fixed(meters / this.meters, decimals);

  /// `12.30 cm`.
  String length(double meters) => '${number(meters)} $id';

  /// A change with its sign: `+1.20 cm`, `-0.30 cm`, `0.00 cm`.
  String change(double meters) {
    final text = length(meters);
    return meters > 0 && double.tryParse(number(meters)) != 0 ? '+$text' : text;
  }

  /// A typed length in meters, or null when it isn't one above 0. It takes
  /// `mm`, `cm`, `m`, `ft`, `in`, `'`, `"`, feet with inches and fractions; a
  /// number without a unit is in this one.
  double? parse(String text) {
    final metric = parseLength(text, PlanUnits.metric);
    if (metric == null || metric == parseLength(text, PlanUnits.imperial)) return metric;
    // Without a unit it was read as meters, then as feet.
    final meters = metric * this.meters;
    return meters > 0 ? meters : null;
  }
}
