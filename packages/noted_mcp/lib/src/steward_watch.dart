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
///
/// In every other listed folder, a standalone one too, they are the page files
/// that may make a page the operation rests on ambiguous (0150, R-3): one that is
/// new or changed counts when it carries the id of such a page, or may carry any.
///
/// A file's stamp doesn't tell whether it can be read, which decides the ids a page
/// file counts for and leaves the permission in doubt (R-6): page files are
/// compared in that with what the last check's load found, the others by bytes.
///
/// A path is a key, and is compared, as [filePathKey] gives it: a folder may be
/// listed in another spelling than the writer gives the page it moves aside.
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
  }) : _op = op,
       _args = args,
       _target = target,
       _folders = _foldersOf(library, _binderId),
       _rests = {
         for (final path in [NotedLibrary.binderFilePath(folder), ?target, ..._restsOf(library, op, args, target)]) filePathKey(path): path,
       } {
    _elsewhere = _pagesElsewhere();
    _before = _take(null);
  }

  final Directory _data;
  final String _binderId;
  final String _op;
  final Map<String, Object?> _args;
  final String? _target;

  // Every listed folder, and what it is to the steward.
  final Map<String, _Folder> _folders;

  // The files the operation rests on, wherever they lie: compared by their bytes
  // too, and one that can't be read leaves the permission in doubt. By their keys.
  final Map<String, String> _rests;
  late final Map<String, Object>? _before;

  // The page files of the other folders, by their keys; null when one can't be
  // listed.
  late final Map<String, (String path, Object state)>? _elsewhere;

  /// Whether [stands] last said no.
  bool changed = false;

  /// Whether the files are as they were and [library], loaded by the last
  /// check, lists the same folders. Nothing is awaited, so it can stand right
  /// before a write. False when it can't be told. [aside]: where the page about
  /// to be replaced was moved, which counts as the page while none is at its path.
  /// The other folders are not listed then: one that doesn't answer would keep the
  /// page away from its path.
  bool stands(NotedLibrary library, {String? aside}) {
    final before = _before;
    final now = before != null && _same(_byKey(_folders), _byKey(_foldersOf(library, _binderId))) && (aside != null || !_copyCame(library)) && _readAsLoaded(library, aside) ? _take(aside) : null;
    return !(changed = now == null || !_same(before!, now));
  }

  static Map<String, _Folder> _foldersOf(NotedLibrary library, String binderId) => {
    for (final path in library.standalone) path: _Folder.standalone,
    for (final u in library.unusableBinders) u.path: u.binderId == binderId ? _Folder.own : _Folder.binder,
    for (final b in library.binders) b.path: b.binder!.id == binderId ? _Folder.own : _Folder.binder,
  };

  static Map<String, Object> _byKey(Map<String, _Folder> folders) => {
    for (final MapEntry(key: path, value: kind) in folders.entries) filePathKey(NotedLibrary.binderFilePath(path)): kind,
  };

  // Whether a page file outside the steward's binder is new or changed, or can be
  // read where the load of [library] couldn't or the other way round, and is or may
  // be another file of a page the operation rests on there. The ids are told as a
  // load tells them; the running lock is no page.
  bool _copyCame(NotedLibrary library) {
    final was = _elsewhere, now = _pagesElsewhere();
    if (was == null || now == null) return true;
    final ids = _idsOf(library, _op, _args, _target);
    final lock = _lockNow();
    bool counts(FileIds carried) => carried.unknown || carried.ids.any(ids.contains);
    for (final MapEntry(:key, value: (path, state)) in now.entries) {
      // Unchanged and read as at the load: the load counted it. One that was read
      // then is asked only when its name alone would count.
      if (was[key]?.$2 == state) {
        final read = library.pageFilesRead[key];
        if (read == true && !counts(NotedLibrary.idsOf(path, null)) || read == _reads(path, lock)) continue;
      }
      try {
        if (_isLock(File(path).resolveSymbolicLinksSync())) continue;
      } on FileSystemException {
        // Not there: a cloud stub stands for it.
      }
      if (counts(NotedLibrary.idsOf(path, bytesNow(path)))) return true;
    }
    return false;
  }

  // Whether each page file of the steward's binder, but the one moved to [aside],
  // can be read if the load of [library] could, and only then. One the operation
  // rests on is read whole by [_take].
  bool _readAsLoaded(NotedLibrary library, String? aside) {
    try {
      final lock = _lockNow();
      final asideKey = aside == null ? null : filePathKey(aside);
      bool stays(String path) {
        final key = filePathKey(path);
        return key == asideKey || library.pageFilesRead[key] == (_rests.containsKey(key) || _reads(path, lock));
      }

      return [
        for (final MapEntry(key: folder, value: kind) in _folders.entries)
          if (kind == _Folder.own) ...NotedLibrary.pageFilesNow(folder),
      ].every(stays);
    } on FileSystemException {
      return false;
    }
  }

  // Whether the page file [path] can be read now. The running lock is not opened:
  // closing it would let it go. [lock]: [_lockNow].
  bool _reads(String path, String? lock) {
    try {
      if (isDataless(path) || !FileSystemEntity.isFileSync(path)) return false;
      if (lock != null && FileSystemEntity.identicalSync(File(path).resolveSymbolicLinksSync(), lock)) return false;
      return bytesNow(path) != null;
    } on FileSystemException {
      return false;
    }
  }

  Map<String, (String path, Object state)>? _pagesElsewhere() {
    try {
      return {
        for (final MapEntry(key: folder, value: kind) in _folders.entries)
          if (kind != _Folder.own)
            for (final path in NotedLibrary.pageFilesNow(folder)) filePathKey(path): (path, _state(path)),
      };
    } on FileSystemException {
      return null;
    }
  }

  // The pages with a steward box, [target], the pages [args] name, every page
  // above one of those, and for a move every page below the one moved.
  static Set<String> _idsOf(NotedLibrary library, String op, Map<String, Object?> args, String? target) {
    final ids = {
      for (final a in args.values)
        if (a is String) a,
      for (final p in library.pages)
        if (isSameFilePath(p.path, target) || p.page.nodes.any((n) => n is BoxRecord && n.typeId == stewardBoxTypeId)) p.id,
    };
    final byId = _byId(library), below = <String, List<String>>{};
    for (final p in library.pages) {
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
    return all;
  }

  static Map<String, List<LibraryPage>> _byId(NotedLibrary library) {
    final byId = <String, List<LibraryPage>>{};
    for (final p in library.pages) {
      (byId[p.id] ??= []).add(p);
    }
    return byId;
  }

  // The files of the pages of [_idsOf], and the binder file of each.
  static Set<String> _restsOf(NotedLibrary library, String op, Map<String, Object?> args, String? target) {
    final byId = _byId(library);
    return {
      for (final id in _idsOf(library, op, args, target))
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
      // Its default page folder is a listed one.
      final settings = File.fromUri(_data.uri.resolve('settings.json')).path;
      final asideKey = aside == null ? null : filePathKey(aside);
      final found = {for (final path in [store, binders, settings]) filePathKey(path): _state(path, whole: true)};
      for (final MapEntry(key: folder, value: kind) in _folders.entries) {
        if (kind == _Folder.standalone) continue;
        final own = kind == _Folder.own;
        final file = NotedLibrary.binderFilePath(folder);
        found[filePathKey(file)] = _state(file, whole: true);
        if (!own) continue;
        for (final e in Directory(folder).listSync(followLinks: false)) {
          final name = e.path.split(RegExp(r'[\\/]')).last, key = filePathKey(e.path);
          if (key == asideKey || !_counts(stubTargetName(name) ?? name)) continue;
          found[key] = _state(e.path, whole: isStewardCopyName(name) || _rests.containsKey(key));
        }
      }
      // The page moved aside, unless another file came to its path.
      if (aside != null) {
        final target = filePathKey(_target!);
        if (found.containsKey(target)) return null;
        found[target] = _state(aside, whole: true);
      }
      for (final MapEntry(:key, value: path) in _rests.entries) {
        found[key] ??= _state(path, whole: true);
      }
      return [filePathKey(store), ..._rests.keys].any((key) => _doubts.contains(found[key])) ? null : found;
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
    final lock = _lockNow();
    return lock != null && FileSystemEntity.identicalSync(target, lock);
  }

  // The running-lock file, links followed; null when there is none, and on Windows.
  String? _lockNow() {
    if (Platform.isWindows) return null;
    final lock = LockGate.lockPath(_data);
    if (FileSystemEntity.typeSync(lock) == FileSystemEntityType.notFound) return null;
    try {
      return File(lock).resolveSymbolicLinksSync();
    } on FileSystemException {
      return lock; // gone just now: comparing a file with it fails, which is doubt
    }
  }
}

// What a listed folder is to the steward: its binder, another one, or no binder.
enum _Folder { own, binder, standalone }

/// What [ask] says with the live page [path] of [r] moved to [aside]: the page is
/// read there, also as one above the archive page.
bool whileMoved(RolloverPlan r, String path, File aside, bool Function() ask) {
  final library = r.library;
  r.library = library.withPageAt(path, aside.path);
  try {
    return ask();
  } finally {
    r.library = library;
  }
}
