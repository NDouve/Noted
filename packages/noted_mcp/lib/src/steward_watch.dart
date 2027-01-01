// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show isDataless, stubTargetName;
// ignore: implementation_imports
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show publicationStamp;

import 'library.dart';
import 'local_view.dart' show bytesNow;
import 'rollover_plan.dart';

/// The files a closed rollover's permission rests on, as they were before its
/// last check, compared with the disk right before the write (0144, 0241, R-8).
///
/// They are every binder file, and in each folder of the steward's binder the
/// copies of its binder file and its pages: closed writes, the codes and their
/// revocations, the migrated box's restrictions and the box's level are read
/// from those. Any difference counts, also one that has nothing to do with the
/// steward: the caller then checks again, on the files as they are.
final class StewardWatch {
  /// Made before the last check, so that a change during the check counts too.
  StewardWatch(this._data, RolloverPlan plan, this._binderId)
    : _binderFile = NotedLibrary.binderFilePath(plan.live.location.path),
      _folders = _foldersOf(plan.library, _binderId),
      _whole = {
        ?plan.live.path,
        for (final p in plan.library.pages)
          if (p.page.nodes.any((n) => n is BoxRecord && n.typeId == stewardBoxTypeId)) ?p.path,
      } {
    _before = _take();
  }

  final Directory _data;
  final String _binderId;
  final String _binderFile;

  // Every listed binder folder, and whether its pages and copies count.
  final Map<String, bool> _folders;

  // The pages compared by their bytes too: the live page and the steward's.
  final Set<String> _whole;
  late final Map<String, Object>? _before;

  /// Whether [stands] last said no.
  bool changed = false;

  /// Whether the files are as they were and [library], loaded by the last
  /// check, lists the same folders. Nothing is awaited, so it can stand right
  /// before a write. False when it can't be told.
  bool stands(NotedLibrary library) {
    final before = _before;
    final now = before != null && _same(_folders, _foldersOf(library, _binderId)) ? _take() : null;
    return !(changed = now == null || !_same(before!, now));
  }

  static Map<String, bool> _foldersOf(NotedLibrary library, String binderId) => {
    for (final u in library.unusableBinders) u.path: u.binderId == binderId,
    for (final b in library.binders) b.path: b.binder!.id == binderId,
  };

  static bool _same(Map<String, Object> a, Map<String, Object> b) => a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  // Null: the steward's binder file or a folder of its binder can't be read.
  Map<String, Object>? _take() {
    try {
      final sep = Platform.pathSeparator;
      if (bytesNow(_binderFile) == null) return null;
      return {
        for (final name in const ['binders.json', aiAccessFileName]) name: _state('${_data.path}$sep$name'),
        for (final MapEntry(key: folder, value: own) in _folders.entries) ...{
          NotedLibrary.binderFilePath(folder): _state(NotedLibrary.binderFilePath(folder), whole: own),
          if (own)
            for (final e in Directory(folder).listSync(followLinks: false))
              if (e.path.split(RegExp(r'[\\/]')).last case final name when _counts(stubTargetName(name) ?? name))
                e.path: _state(e.path, whole: _whole.contains(e.path)),
        },
      };
    } on FileSystemException {
      return null;
    }
  }

  static bool _counts(String name) => isStewardCopyName(name) || name.endsWith('.canvas');

  // What [path] is now: its publication stamp, a link followed, and its bytes
  // for [whole] or where the volume gives no stamps. Other files are not opened:
  // one may be a link to the running lock, which closing it would let go. A file
  // with no stamp (an old iCloud stub beside it) is told by its metadata (V-7).
  static Object _state(String path, {bool whole = false}) {
    if (isDataless(path)) return 'not downloaded';
    try {
      final target = File(path).resolveSymbolicLinksSync();
      final stamp = publicationStamp(target);
      if (!whole && stamp != noStampsHere) {
        if (stamp != null) return stamp;
        final stat = FileStat.statSync(target);
        return (stat.type, stat.size, stat.modified, stat.changed);
      }
      final bytes = bytesNow(path);
      return bytes == null ? 'unreadable' : (stamp, String.fromCharCodes(bytes));
    } on FileSystemException {
      return 'unreadable';
    }
  }
}
