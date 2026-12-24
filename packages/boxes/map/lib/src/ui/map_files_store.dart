// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_loader.dart';

/// The page's folder as the loader reads it. Only a store that tells a length
/// without reading has files for a map (design section 4).
final class PageMapFiles implements MapFileStore {
  PageMapFiles(this.store);

  static PageMapFiles? of(AttachmentStore? store) => store is SizedAttachmentStore ? PageMapFiles(store) : null;

  final SizedAttachmentStore store;

  @override
  Future<int?> length(String fileName) => store.length(fileName);

  @override
  Future<Uint8List?> read(String fileName) => store.read(fileName);

  @override
  Listenable get changes => store.changes;
}
