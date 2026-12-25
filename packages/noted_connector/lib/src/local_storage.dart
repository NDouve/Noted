// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core_read.dart' show AiAccess, Binder, binderFileName, isStewardCopyName;
// Not exported by noted_core_read.dart, as in noted_mcp's library.dart.
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show stubTargetName;
// ignore: implementation_imports
import 'package:noted_core/src/storage/stored_read.dart' show StoredBytes, readStored;
import 'package:noted_mcp/noted_mcp.dart';

import 'storage.dart';

/// Binder folders directly in one folder of this computer. It only reads.
///
/// A binder is found in the folder it was granted in, or by its id where that was
/// renamed to ([folderFor]).
final class LocalStorage implements ConnectorStorage {
  LocalStorage(this.root, {this.afterRead});

  final String root;

  /// Called after each file is read: what another program does meanwhile, in a
  /// test.
  final void Function(String path)? afterRead;

  static const int _tries = 4;

  @override
  String get kind => 'local';

  @override
  bool get canFile => false;

  @override
  InboxStore inbox(bool Function(InboxRequest request) stillGranted) => const NoInboxStore();

  @override
  Future<FoundBinders> discover() async {
    final out = <FoundBinder>[];
    final (:all, :settled) = await _readAll();
    final folders = all ?? const <_Folder>[];
    for (final f in folders) {
      final binder = f.binder;
      if (binder == null) continue;
      final folderId = f.id;
      final library = NotedLibrary.fromFolders([BinderFolder(binder.id, folderId, FolderState.listed, f.files ?? const {})]);
      out.add((
        binderId: binder.id,
        folderId: folderId,
        name: library.binders.single.name,
        allGuarded: library.pages.isNotEmpty && library.pages.every((p) => p.locked || p.access == AiAccess.guarded),
      ));
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return FoundBinders(out, unreadable: _unreadable(folders), settled: settled);
  }

  static Set<String> _unreadable(List<_Folder> folders) => {
    for (final f in folders)
      if (f.binder == null) f.name,
  };

  /// Throws a [FileSystemException] when the folders never hold still: then it
  /// isn't known which pages have copies.
  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async {
    final (:all, :settled) = await _readAll();
    if (!settled) throw const FileSystemException('The binder folders keep changing.');
    if (all == null) return [for (final g in grants) BinderFolder(g.binderId, g.folderId, FolderState.failed, const {})];
    final ids = [
      for (final f in all)
        if (f.binder != null) f.id,
    ];
    final unreadable = _unreadable(all);
    final used = <_Folder>{};
    final out = <BinderFolder>[];
    for (final g in grants) {
      final (:folderId, :holding) = folderFor(g.binderId, g.folderId, ids, unreadable);
      if (folderId == null && holding.length > 1) {
        out.add(BinderFolder(g.binderId, g.folderId, FolderState.failed, const {}));
        continue;
      }
      // With no folder that can be read, the granted one: it serves nothing without
      // its binder file, and its pages count as copies.
      final name = folderNameOf(folderId ?? g.folderId);
      final found = all.where((f) => f.name == name && (folderId != null || f.binder == null)).firstOrNull;
      if (found == null || !used.add(found)) {
        out.add(BinderFolder(g.binderId, g.folderId, FolderState.absent, const {}));
        continue;
      }
      out.add(BinderFolder(g.binderId, g.folderId, found.files == null ? FolderState.failed : FolderState.listed, found.files ?? const {}));
    }
    for (final f in all) {
      if (used.contains(f)) continue;
      final state = f.files == null ? FolderState.failed : FolderState.listed;
      out.add(BinderFolder(f.binder?.id ?? '?', '/${f.name}', state, f.files ?? const {}, granted: false));
    }
    return out;
  }

  // Every folder in the root with a binder file or pages, or null when the root
  // can't be listed. One without a binder file that can be read serves nothing, and
  // its pages still count as copies.
  //
  // All of it is read whole twice: what two passes in a row agree on was all there
  // at once, between them. A folder or a file at a time wouldn't say that: a copy
  // could move from a folder still to be read to one already read, and an old binder
  // file could come with a page saved under a new one. Not settled when no two
  // agreed: then it is what the last pass saw.
  Future<({List<_Folder>? all, bool settled})> _readAll() async {
    try {
      var now = await _passAll();
      var settled = false;
      for (var i = 0; i < _tries && !settled; i++) {
        final before = now;
        now = await _passAll();
        settled = _same(before, now, (a, b) => a == null || b == null ? a == b : _same(a, b, _sameBytes));
      }
      final all = [for (final f in now.entries) _Folder(f.key, f.value)]..sort((a, b) => a.name.compareTo(b.name));
      return (all: all, settled: settled);
    } on FileSystemException {
      return (all: null, settled: true);
    }
  }

  // The folders that hold files that count, by name. Null for one that can't be
  // listed.
  Future<Map<String, Map<String, List<int>?>?>> _passAll() async {
    final out = <String, Map<String, List<int>?>?>{};
    // A link could lead anywhere, so it isn't a binder.
    for (final e in await Directory(root).list(followLinks: false).where((e) => e is Directory).toList()) {
      Map<String, List<int>?>? files;
      try {
        files = await _pass(e.path);
      } on FileSystemException {
        // Null.
      }
      if (files == null || files.isNotEmpty) out[_nameOf(e.path)] = files;
    }
    return out;
  }

  // The files of a folder that count, by name, each read once. Null for one that
  // can't be read now or isn't here: that one isn't fetched.
  Future<Map<String, List<int>?>> _pass(String path) async {
    final out = <String, List<int>?>{};
    for (final n in (await _namesIn(path)).entries) {
      final file = '$path${Platform.pathSeparator}${n.key}';
      final read = n.value ? await readStored(file) : null;
      out[n.key] = read is StoredBytes ? read.bytes : null;
      if (read is StoredBytes) afterRead?.call(file);
    }
    return out;
  }

  // The files that count, by name; false for one that isn't a plain file.
  static Future<Map<String, bool>> _namesIn(String path) async {
    final out = <String, bool>{};
    await for (final e in Directory(path).list(followLinks: false)) {
      final name = _nameOf(e.path);
      if (_counts(name)) {
        out[name] = e is File;
      } else if (_counts(stubTargetName(name) ?? '')) {
        out[name] = false;
      }
    }
    return out;
  }

  static bool _counts(String name) => name.endsWith('.canvas') || name == binderFileName || isStewardCopyName(name);

  static bool _same<T>(Map<String, T?> a, Map<String, T?> b, bool Function(T? a, T? b) same) =>
      a.length == b.length && a.entries.every((f) => b.containsKey(f.key) && same(f.value, b[f.key]));

  static bool _sameBytes(List<int>? a, List<int>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _nameOf(String path) => path.substring(path.lastIndexOf(RegExp(r'[\\/]')) + 1);
}

final class _Folder {
  _Folder(this.name, this.files) : binder = files == null ? null : NotedLibrary.binderOf(files[binderFileName]);

  final String name;
  final Map<String, List<int>?>? files;
  final Binder? binder;

  /// Its folder id, when its binder can be read.
  String get id => '${binder!.id}/$name';
}
