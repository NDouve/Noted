// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the check of a layer's folder file found, and what the user is told of
/// it: the words of the image and file boxes.
library;

import 'package:noted_canvas/noted_canvas.dart';

/// What the maps of one page found out about its files, for as long as the page
/// is open.
final class MapFilesFound {
  final Set<({String file, String? keptAs, String? leftAt})> _told = {};
  final Set<String> _misnamed = {};
  final Set<String> _aside = {};

  /// Whether [file] was damaged and set aside, and no good one has come since.
  bool isAside(String file) => _aside.contains(file);

  /// Whether nobody was told yet that [file] is named by another hash than the
  /// map saved; they are now.
  bool isNewMisnamed(String file) => _misnamed.add(file);

  /// Takes what a check of [file], [name] to the user, found, and gives what
  /// there is to tell, once for each damaged copy: a retry finds the same one.
  String? take(String name, String file, VerifiedAttachment found) {
    final VerifiedAttachment(:state, :keptAs, :leftAt) = found;
    final isMet = keptAs != null || leftAt != null;
    switch (state) {
      case AttachmentState.ok:
        _aside.remove(file);
        if (isMet) break;
        // A later one that is damaged is news again.
        _told.removeWhere((told) => told.file == file);
        return null;
      case AttachmentState.damaged:
        if (isMet && leftAt != file) _aside.add(file);
      case AttachmentState.syncing:
        return null;
    }
    return _told.add((file: file, keptAs: keptAs, leftAt: leftAt)) ? _notice(name, file, found) : null;
  }
}

String otherFileNotice(String name) =>
    '"$name" was not shown: the file it points to belongs to different content, so it was not used.';

String _notice(String name, String file, VerifiedAttachment found) {
  final VerifiedAttachment(:state, :keptAs, :leftAt) = found;
  final isOk = state == AttachmentState.ok;
  // The damaged file still has its own name: [keptAs] is the good copy.
  if (isOk && keptAs != null && leftAt == file) {
    return '"$name": the file "$leftAt" does not match its hash, so the good copy "$keptAs" beside it was used. '
        'The damaged file was left where it is.';
  }
  final head = isOk
      ? '"$name": the file in the page\'s folder does not match its hash, so the copy kept for recovery was used.'
      : '"$name" is damaged: the file in the page\'s folder does not match its hash, so it was not used.';
  if (keptAs != null) return '$head The damaged copy was kept as "$keptAs" beside it.';
  if (leftAt != null) return '$head It could not be moved aside; it is at "$leftAt".';
  return '$head It was left where it is.';
}
