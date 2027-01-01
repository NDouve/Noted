// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../../model_model.dart';
import '../model/json_value.dart';

/// A value of the box that an edit replaces as a whole. Values are compared as
/// they are stored, so that one this version can't read counts too.
enum ModelField {
  title,
  link,
  units,
  fileUnit,
  background,
  view;

  /// What [data] holds.
  Object? of(ModelData data) => switch (this) {
    title => data.title.trim(),
    link => data.linkText,
    units => data.json['units'] ?? ModelUnits.mm.code,
    fileUnit => data.json[name] ?? '',
    background || view => data.json[name],
  };

  /// Whether [data] holds [value], as [of] gives it.
  bool isIn(ModelData data, Object? value) => jsonEquals(of(data), value);

  /// [data] with [value], as [of] gave it.
  ModelData put(ModelData data, Object? value) => data.change({name: value == '' ? null : value});
}
