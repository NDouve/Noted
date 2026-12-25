// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart' show AiAccess, Binder, binderFileName, isStewardCopyName;
// Not exported by noted_core_read.dart, as in noted_mcp's library.dart.
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show stubTargetName;
// ignore: implementation_imports
import 'package:noted_core/src/storage/stored_read.dart' show StoredBytes, StoredNotDownloaded, readStored;
import 'package:noted_mcp/noted_mcp.dart';

import 'storage.dart';

/// Binder folders directly in one folder of this computer. It only reads.
///
/// A folder id is `<binder id>/<folder name>`. A binder is found in that folder,
/// or by its id where it was renamed to.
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
  Future<List<FoundBinder>> discover() async {
    final out = <FoundBinder>[];
    for (final f in await _readAll() ?? const <_Folder>[]) {
      final binder = f.binder;
      if (binder == null) continue;
      final folderId = '${binder.id}/${f.name}';
      final library = NotedLibrary.fromFolders([BinderFolder(binder.id, folderId, FolderState.listed, f.files ?? const {})]);
      out.add((
        binderId: binder.id,
        folderId: folderId,
        name: library.binders.single.name,
        allGuarded: library.pages.isNotEmpty && library.pages.every((p) => p.locked || p.access == AiAccess.guarded),
      ));
    }
    return out..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async {
    final all = await _readAll();
    if (all == null) return [for (final g in grants) BinderFolder(g.binderId, g.folderId, FolderState.failed, const {})];
    final used = <_Folder>{};
    final out = <BinderFolder>[];
    for (final g in grants) {
      final pinned = g.folderId.substring(g.folderId.lastIndexOf('/') + 1);
      final at = all.where((f) => f.name == pinned).firstOrNull;
      final holding = [
        for (final f in all)
          if (f.binder?.id == g.binderId) f,
      ];
      final _Folder? found;
      if (at != null && holding.contains(at)) {
        found = at;
      } else if (holding.isEmpty) {
        // Its binder file can't be read now: the pages still count as copies.
        found = at != null && at.binder == null ? at : null;
      } else if (holding.length == 1) {
        found = holding.single;
      } else {
        out.add(BinderFolder(g.binderId, g.folderId, FolderState.failed, const {}));
        continue;
      }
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

  // Every folder in the root with a binder file, or null when it can't be listed.
  Future<List<_Folder>?> _readAll() async {
    try {
      final out = <_Folder>[];
      await for (final e in Directory(root).list(followLinks: false)) {
        // A link could lead anywhere, so it isn't a binder.
        if (e is! Directory) continue;
        final name = _nameOf(e.path);
        final files = await _readFolder(e.path);
        if (files != null && !files.containsKey(binderFileName)) continue;
        out.add(_Folder(name, files));
      }
      return out..sort((a, b) => a.name.compareTo(b.name));
    } on FileSystemException {
      return null;
    }
  }

  // The page and binder files of a folder at one moment, or null when it can't be
  // listed or never holds still.
  Future<Map<String, List<int>?>?> _readFolder(String path) async {
    try {
      var before = await _namesIn(path);
      for (var i = 0; i < _tries; i++) {
        final files = <String, List<int>?>{
          for (final n in before.entries) n.key: n.value ? await _readFile('$path${Platform.pathSeparator}${n.key}') : null,
        };
        final after = await _namesIn(path);
        if (after.length == before.length && after.entries.every((n) => before[n.key] == n.value)) return files;
        before = after;
      }
    } on FileSystemException {
      // Below.
    }
    return null;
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

  // The bytes of a file that was the same twice, or null.
  Future<List<int>?> _readFile(String path) async {
    for (var i = 0; i < _tries; i++) {
      final first = await readStored(path);
      if (first is StoredNotDownloaded) return null;
      // Being replaced, or not ours to read.
      if (first is! StoredBytes) continue;
      afterRead?.call(path);
      final second = await readStored(path);
      if (second is StoredNotDownloaded) return null;
      if (second is StoredBytes && _same(first.bytes, second.bytes)) return second.bytes;
    }
    return null;
  }

  static bool _same(Uint8List a, Uint8List b) {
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
}
