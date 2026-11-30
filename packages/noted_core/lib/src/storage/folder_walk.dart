// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// Web spike: the native file needs dart:ffi, which the browser lacks.
export 'folder_walk_web.dart' if (dart.library.ffi) 'folder_walk_native.dart';

