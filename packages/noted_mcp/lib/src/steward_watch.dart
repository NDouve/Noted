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
import 'running_probe.dart' show LockGate;

/// The files the permission of a closed steward write rests on, as they were
/// before its last check, compared with the disk right before the write (0144,
/// 0241, R-8, V-5).
///
/// They are every binder file, and in each folder of the steward's binder the
/// copies of its binder file and its pages: closed writes, the codes and their
/// revocations, the migrated box's restrictions, reach, allowed box types and a
/// box's level are read from those. Any difference counts, also one that has
/// nothing to do with the steward: the caller then checks again, on the files as
/// they are.
final class StewardWatch {
  /// For [op] with [args] in the binder [binderId], whose folder is [folder].
  /// [target] is the page file about to be replaced, null for a new page. Made
  /// before the last check, so that a change during the check counts too.
  StewardWatch(
    this._data,
    NotedLibrary library,
    this._binderId, {
    required String folder,
    required String op,
    required Map<String, Object?> args,
    String? target,
  }) : _target = target,
       _folders = _foldersOf(library, _binderId),
       _rests = {NotedLibrary.binderFilePath(folder), ?target, ..._restsOf(library, op, args, target)} {
    _before = _take(null);
  }

  final Directory _data;
  final String _binderId;
  final String? _target;

  // Every listed binder folder, and whether its pages and copies count.
  final Map<String, bool> _folders;

  // The files the operation rests on, wherever they lie: compared by their bytes
  // too, and one that can't be read leaves the permission in doubt.
  final Set<String> _rests;
  late final Map<String, Object>? _before;

  /// Whether [stands] last said no.
  bool changed = false;

  /// Whether the files are as they were and [library], loaded by the last
  /// check, lists the same folders. Nothing is awaited, so it can stand right
  /// before a write. False when it can't be told. [aside]: where the page about
  /// to be replaced was moved, which counts as the page while none is at its path.
  bool stands(NotedLibrary library, {String? aside}) {
    final before = _before;
    final now = before != null && _same(_folders, _foldersOf(library, _binderId)) ? _take(aside) : null;
    return !(changed = now == null || !_same(before!, now));
  }

  static Map<String, bool> _foldersOf(NotedLibrary library, String binderId) => {
    for (final u in library.unusableBinders) u.path: u.binderId == binderId,
    for (final b in library.binders) b.path: b.binder!.id == binderId,
  };

  // The pages with a steward box, [target], the pages [args] name, every page
  // above one of those, for a move every page below the one moved, and the binder
  // file of each.
  static Set<String> _restsOf(NotedLibrary library, String op, Map<String, Object?> args, String? target) {
    final ids = {
      for (final a in args.values)
        if (a is String) a,
      for (final p in library.pages)
        if (p.path == target || p.page.nodes.any((n) => n is BoxRecord && n.typeId == stewardBoxTypeId)) p.id,
    };
    final byId = <String, List<LibraryPage>>{}, below = <String, List<String>>{};
    for (final p in library.pages) {
      (byId[p.id] ??= []).add(p);
      if (p.page.meta.parentId case final above?) (below[above] ??= []).add(p.id);
    }
    void addAll(String id, Iterable<String> Function(String id) next, Set<String> seen) {
      final todo = [id];
      while (todo.isNotEmpty) {
        final at = todo.removeLast();
        if (seen.add(at)) todo.addAll(next(at));
      }
    }

    final all = <String>{};
    for (final id in ids) {
      addAll(id, (id) => [for (final p in byId[id] ?? const <LibraryPage>[]) ?p.page.meta.parentId], all);
    }
    if (op == 'move_page') {
      if (args['page_id'] case final String id) {
        final moved = <String>{};
        addAll(id, (id) => below[id] ?? const [], moved);
        all.addAll(moved);
      }
    }
    return {
      for (final id in all)
        for (final p in byId[id] ?? const <LibraryPage>[]) ...[
          ?p.path,
          if (p.location.binder != null) NotedLibrary.binderFilePath(p.location.path),
        ],
    };
  }

  static bool _same(Map<String, Object> a, Map<String, Object> b) => a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  // Null: a folder of the steward's binder can't be listed, or the access store or
  // a file the operation rests on can't be read.
  Map<String, Object>? _take(String? aside) {
    try {
      final store = File.fromUri(_data.uri.resolve(aiAccessFileName)).path;
      final binders = File.fromUri(_data.uri.resolve('binders.json')).path;
      final found = {store: _state(store), binders: _state(binders)};
      for (final MapEntry(key: folder, value: own) in _folders.entries) {
        final file = NotedLibrary.binderFilePath(folder);
        found[file] = _state(file, whole: own || _rests.contains(file));
        if (!own) continue;
        for (final e in Directory(folder).listSync(followLinks: false)) {
          final name = e.path.split(RegExp(r'[\\/]')).last;
          if (e.path == aside || !_counts(stubTargetName(name) ?? name)) continue;
          found[e.path] = _state(e.path, whole: _rests.contains(e.path));
        }
      }
      // The page moved aside, unless another file came to its path.
      if (aside != null) {
        if (found.containsKey(_target)) return null;
        found[_target!] = _state(aside, whole: true);
      }
      for (final path in _rests) {
        found[path] ??= _state(path, whole: true);
      }
      return [store, ..._rests].any((path) => _doubts.contains(found[path])) ? null : found;
    } on FileSystemException {
      return null;
    }
  }

  static bool _counts(String name) => isStewardCopyName(name) || name.endsWith('.canvas');

  static const _notDownloaded = 'not downloaded', _unreadable = 'unreadable';
  static const _doubts = {_notDownloaded, _unreadable};

  // What [path] is now: its publication stamp, a link followed, and its bytes
  // for [whole] or where the volume gives no stamps. Other files are not opened,
  // and the running lock never is: closing it would let it go. A file with no
  // stamp (an old iCloud stub beside it) is told by its metadata (V-7).
  Object _state(String path, {bool whole = false}) {
    if (isDataless(path)) return _notDownloaded;
    try {
      final target = File(path).resolveSymbolicLinksSync();
      final stamp = publicationStamp(target);
      if (!whole && stamp != noStampsHere) {
        if (stamp != null) return stamp;
        final stat = FileStat.statSync(target);
        return (stat.type, stat.size, stat.modified, stat.changed);
      }
      final bytes = _isLock(target) ? null : bytesNow(target);
      return bytes == null ? _unreadable : (stamp, String.fromCharCodes(bytes));
    } on FileSystemException {
      return _unreadable;
    }
  }

  // Whether [target] is the running-lock file, or a hard link to it (POSIX).
  bool _isLock(String target) {
    if (Platform.isWindows) return false;
    final lock = LockGate.lockPath(_data);
    return FileSystemEntity.typeSync(lock) != FileSystemEntityType.notFound &&
        FileSystemEntity.identicalSync(target, File(lock).resolveSymbolicLinksSync());
  }
}
