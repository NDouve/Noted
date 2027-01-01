// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_file_check.dart';
import 'map_loader.dart';

/// The page's folder as the loader reads it. Only a store that tells a length
/// without reading has files for a map (design section 4).
final class PageMapFiles implements MapFileStore {
  PageMapFiles(this.store);

  static PageMapFiles? of(AttachmentStore? store) {
    if (store is! SizedAttachmentStore) return null;
    final AttachmentStore checked = store;
    return checked is VerifyingAttachmentStore ? _CheckedPageFiles(store, checked) : PageMapFiles(store);
  }

  final SizedAttachmentStore store;

  @override
  Future<int?> length(String fileName) => store.length(fileName);

  @override
  Future<Uint8List?> read(String fileName) => store.read(fileName);

  @override
  Listenable get changes => store.changes;
}

/// The folder of a store that checks its files.
final class _CheckedPageFiles extends PageMapFiles implements MapCheckedFiles {
  _CheckedPageFiles(super.store, this._checked);

  final VerifyingAttachmentStore _checked;

  // By store: a map's view, its exports and a second map on the page each read
  // through an object of their own.
  static final Expando<MapFilesFound> _foundIn = Expando();

  @override
  MapFilesFound get found => _foundIn[store] ??= MapFilesFound();

  @override
  bool exists(String fileName) => store.exists(fileName);

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) => _checked.verify(fileName, size: size);

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) =>
      _checked.readVerified(fileName, size: size);

  @override
  void notify(String message) => store.notify(message);
}
