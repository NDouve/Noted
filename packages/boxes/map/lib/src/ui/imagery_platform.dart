// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// `createTileClient` and `imageryUnavailable` for the platform built for.
library;

export 'imagery_client_stub.dart' if (dart.library.io) 'imagery_client_io.dart';
