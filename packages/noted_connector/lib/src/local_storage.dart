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
    final folders = await _readAll() ?? const <_Folder>[];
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
    return FoundBinders(out, unreadable: _unreadable(folders));
  }

  static Set<String> _unreadable(List<_Folder> folders) => {
    for (final f in folders)
      if (f.binder == null) f.name,
  };

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async {
    final all = await _readAll();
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

  // Every folder in the root with a binder file or pages, or null when it can't be
  // listed. One without a binder file that can be read serves nothing, and its
  // pages still count as copies.
  Future<List<_Folder>?> _readAll() async {
    try {
      final out = <_Folder>[];
      await for (final e in Directory(root).list(followLinks: false)) {
        // A link could lead anywhere, so it isn't a binder.
        if (e is! Directory) continue;
        final name = _nameOf(e.path);
        final files = await _readFolder(e.path);
        if (files != null && files.isEmpty) continue;
        out.add(_Folder(name, files));
      }
      return out..sort((a, b) => a.name.compareTo(b.name));
    } on FileSystemException {
      return null;
    }
  }

  // The page and binder files of a folder at one moment, or null when it can't be
  // listed or never holds still. Read whole twice: what two passes in a row agree
  // on was all there at once, between them. A file at a time wouldn't say
  // that: an old binder file could come with a page saved under a new one.
  Future<Map<String, List<int>?>?> _readFolder(String path) async {
    try {
      var before = await _pass(path);
      for (var i = 0; i < _tries; i++) {
        final now = await _pass(path);
        if (_same(before, now)) return now;
        before = now;
      }
    } on FileSystemException {
      // Below.
    }
    return null;
  }

  // The files that count, by name, each read once. Null for one that can't be read
  // now or isn't here: that one isn't fetched.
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

  static bool _same(Map<String, List<int>?> a, Map<String, List<int>?> b) =>
      a.length == b.length && a.entries.every((f) => b.containsKey(f.key) && _sameBytes(f.value, b[f.key]));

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
