// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:noted_box_map/noted_box_map.dart' show ImageryPermission;

import 'app_settings.dart';

/// The Map box's imagery permission, kept in this device's settings file.
final class SettingsImageryPermission implements ImageryPermission {
  SettingsImageryPermission(this.settings);

  final AppSettings settings;

  @override
  bool isAllowed(String boxId) => settings.isImageryAllowed(boxId);

  @override
  void allow(String boxId) => settings.allowImagery(boxId);

  @override
  void addListener(VoidCallback listener) => settings.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => settings.removeListener(listener);
}
