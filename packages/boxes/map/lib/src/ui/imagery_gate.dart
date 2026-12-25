// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Whether imagery may be fetched: decided here and nowhere else.
library;

import 'package:flutter/foundation.dart';

import '../model/map_data.dart';
import 'imagery_platform.dart';
import 'imagery_text.dart';

/// Which maps this device has allowed to fetch imagery. The app implements it
/// in its own settings, which are never synced, so that opening a page from
/// another device sends nothing.
abstract class ImageryPermission implements Listenable {
  bool isAllowed(String boxId);

  /// Allows box [boxId], after the user said so.
  void allow(String boxId);
}

/// True only when every condition holds. Without a [permission] it never is.
bool imageryMayFetch({
  required MapData data,
  required String boxId,
  required ImageryPermission? permission,
  required bool onScreen,
  required bool foreground,
  required bool offscreen,
  required bool inEncryptedBox,
  ImageryUnavailable? unavailable = imageryUnavailable,
}) =>
    unavailable == null &&
    data.isImageryOn &&
    data.isImageryKnown &&
    (permission?.isAllowed(boxId) ?? false) &&
    onScreen &&
    foreground &&
    !offscreen &&
    !inEncryptedBox;
