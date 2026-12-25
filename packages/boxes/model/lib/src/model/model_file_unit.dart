// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The unit of a model file's numbers, as `fileUnit` in the data and `unit` in
/// a 3MF.
enum ModelFileUnit {
  micron('micron', 'micron', 0.001),
  mm('mm', 'millimeter', 1),
  cm('cm', 'centimeter', 10),
  inch('in', 'inch', 25.4),
  foot('ft', 'foot', 304.8),
  meter('m', 'meter', 1000);

  const ModelFileUnit(this.code, this.name3mf, this.millimeters);

  /// As the box's data writes it.
  final String code;

  /// As a 3MF writes it.
  final String name3mf;

  /// How many millimeters one is, exactly.
  final double millimeters;

  static ModelFileUnit? tryParse(Object? code) => _byCode[code];
  static final Map<Object?, ModelFileUnit> _byCode = {for (final unit in values) unit.code: unit};

  static ModelFileUnit? tryParse3mf(String name) => _by3mf[name];
  static final Map<String, ModelFileUnit> _by3mf = {for (final unit in values) unit.name3mf: unit};
}
