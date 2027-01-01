// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'journal.dart';
import 'remote_tree.dart';
import 'types.dart';

/// A binder folder the journal got in this round, which can turn out not to be
/// the binder's: then its records go again, so a later round, also of a later
/// engine, has to recognise or claim it.
sealed class RoundFolder {
  /// The binder's own folder.
  MadeFolder get folder;

  /// Folder records (as in [Journal.folders]) with no verified file yet, the
  /// binder's own first.
  Map<String, String> get pending;

  /// What [Journal.unsettled] keeps of it until the round's end.
  String get mark;

  /// The files a re-path brought in, by key: the old key, the record as it was
  /// there, and the bytes that moved.
  final Map<String, (String, FileRecord, ContentIdentity)> movedIn = {};
}

/// A binder folder a round made, with what the round put in it. Its folder
/// records reach the journal only with its first verified file.
class RoundMade extends RoundFolder {
  RoundMade(this.claim, String name, this.folder) {
    folders[name] = folder;
    pending[foldKey(name)] = name;
  }

  final BinderFolderClaim claim;

  @override
  final MadeFolder folder;

  /// The folders the round made, the binder's own first, by relative path.
  final Map<String, MadeFolder> folders = {};

  @override
  final Map<String, String> pending = {};

  @override
  String get mark => _markOf(folder);

  /// The files published here and saved in the journal, by relative path.
  final Set<String> files = {};

  /// The journal has the binder folder: its first verified file was saved.
  bool get recorded => files.isNotEmpty;
}

/// A folder found to be a binder's by its binder file: the folder, and that
/// file's path and bytes. As with [RoundMade], its folder records reach the
/// journal only with its first verified file.
class RoundRecognised extends RoundFolder {
  RoundRecognised(String name, this.folder, this.file, this.identity) : pending = {foldKey(name): name};

  @override
  final MadeFolder folder;
  final String file;
  final ContentIdentity identity;

  @override
  final Map<String, String> pending;

  @override
  String get mark => '';
}

String _markOf(MadeFolder f) => f.hasIdentity ? '${f.volume}:${f.fileId}' : '';

extension UnsettledFolders on Journal {
  /// For a journal just loaded: takes out the records of every [unsettled]
  /// folder that isn't the one the round made, by its identity and one recorded
  /// file still [present], so this round recognises or claims it afresh. [abs]
  /// gives the full path of a relative one.
  void dropUnproven(String Function(String rel) abs, bool Function(String rel) present) {
    for (final MapEntry(key: k, value: mark) in unsettled.entries) {
      bool under(String key, Object _) => key == k || key.startsWith('$k/');
      final name = folders[k];
      if (mark.isNotEmpty &&
          name != null &&
          _markOf(madeFolder(abs(name))) == mark &&
          files.entries.any((f) => under(f.key, f) && present(f.value.path))) {
        continue;
      }
      folders.removeWhere(under);
      files.removeWhere(under);
    }
    unsettled.clear();
  }
}
