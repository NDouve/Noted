// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The browser build, which has no `dart:io`: no tile client, and the reason.
library;

import 'imagery_client.dart';
import 'imagery_text.dart';

/// Why this build has no imagery, or null where it has.
// Nullable as in the other build, so both are read the same way.
// ignore: unnecessary_nullable_for_final_variable_declarations
const ImageryUnavailable? imageryUnavailable = ImageryUnavailable.browser;

TileClient createTileClient() => throw UnsupportedError(ImageryUnavailable.browser.message);
