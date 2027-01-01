// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core_read.dart' show isBinderFolderFile;
// Not exported by noted_core_read.dart, as in noted_mcp's library.dart.
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show stubTargetName;
// ignore: implementation_imports
import 'package:noted_core/src/storage/stored_read.dart' show StoredBytes, readStored;
import 'package:noted_mcp/noted_mcp.dart';

import 'binder_folders.dart';
import 'storage.dart';

/// Binder folders directly in one folder of this computer. It only reads.
///
/// A binder is found in the folder it was granted in, or by its id where that was
/// renamed to ([folderFor]).
final class LocalStorage implements ConnectorStorage {
  LocalStorage(this.root, {this.afterRead});

  /// Noted's data folder, where change requests are sent beside a Noted of this
  /// computer: its lock under another name among the files is never opened, as
  /// closing it would let go of a lock held here. Set by the server at its start.
  Directory? notedData;

  final String root;

  /// Called after each file is read: what another program does meanwhile, in a
  /// test.
  final void Function(String path)? afterRead;

  static const int _tries = 4;

  /// Why an AI's entry wasn't filed.
  static const String noFiling = 'This server can\'t file to an inbox in a folder of its computer.';

  /// Why nothing is given out while two folders or files have one name.
  static const String ambiguous = 'Binder folder names are ambiguous. Check the folders and try again.';

  @override
  String get kind => 'local';

  @override
  String get whyNoFiling => 'This version can\'t file to an inbox in a folder of this computer yet: an AI that tries is told that nothing was filed.';

  @override
  bool get canFile => false;

  @override
  int get refusals => 0;

  @override
  InboxStore inbox(bool Function(InboxRequest request) stillGranted) => const _NoFiling();

  @override
  Future<void> close() async {}

  @override
  Future<FoundBinders> discover() async {
    try {
      final (:all, :settled) = await _readAll();
      return foundBinders(all ?? const [], settled: settled, areNames: true);
    } on StorageUnavailable catch (e) {
      return FoundBinders(const [], settled: false, note: e.message, areNames: true);
    }
  }

  /// Throws a [FileSystemException] when the folders never hold still: then it
  /// isn't known which pages have copies.
  /// A [StorageUnavailable] when two have one name.
  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async {
    final (:all, :settled) = await _readAll();
    if (!settled) throw const FileSystemException('The binder folders keep changing.');
    if (all == null) return [for (final g in grants) BinderFolder(g.binderId, g.folderId, FolderState.failed, const {})];
    return servedFolders(grants, all);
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
  Future<({List<HeldFolder>? all, bool settled})> _readAll() async {
    try {
      var now = await _passAll();
      var settled = false;
      for (var i = 0; i < _tries && !settled; i++) {
        final before = now;
        now = await _passAll();
        settled = _same(before, now, (a, b) => a == null || b == null ? a == b : _same(a, b, _sameBytes));
      }
      final all = [for (final f in now.entries) HeldFolder(f.key, f.value)]..sort((a, b) => a.key.compareTo(b.key));
      return (all: all, settled: settled);
    } on FileSystemException {
      return (all: null, settled: true);
    }
  }

  // The folders that hold files that count, by name. Null for one that can't be
  // listed.
  Future<Map<String, Map<String, List<int>?>?>> _passAll() async {
    final out = <String, Map<String, List<int>?>?>{};
    // Also of the ones that hold nothing that counts.
    final names = <String>{};
    // A link could lead anywhere, so it isn't a binder.
    for (final e in await Directory(root).list(followLinks: false).where((e) => e is Directory).toList()) {
      Map<String, List<int>?>? files;
      try {
        files = await _pass(e.path);
      } on FileSystemException {
        // Null.
      }
      if (!names.add(_nameOf(e.path))) throw const StorageUnavailable(ambiguous);
      if (files == null || files.isNotEmpty) out[_nameOf(e.path)] = files;
    }
    return out;
  }

  // The files of a folder that count, by name, each read once. Null for one that
  // can't be read now or isn't here: that one isn't fetched.
  Future<Map<String, List<int>?>> _pass(String path) async {
    final lock = notedData == null ? LockIdentity.none : await LockIdentity.of(notedData!);
    final out = <String, List<int>?>{};
    for (final n in (await _namesIn(path)).entries) {
      final file = '$path${Platform.pathSeparator}${n.key}';
      final read = n.value && !await lock.isLock(file) ? await readStored(file) : null;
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
      final isFile = isBinderFolderFile(name);
      if (!isFile && !isBinderFolderFile(stubTargetName(name) ?? '')) continue;
      // A library has no name twice, and none with a backslash.
      if (out.containsKey(name) || name.contains(r'\')) throw const StorageUnavailable(ambiguous);
      out[name] = isFile && e is File;
    }
    return out;
  }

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

  static String _nameOf(String path) => path.split(Platform.pathSeparator).last;
}

// Files nothing, and tells the AI why.
final class _NoFiling implements ExplainedInboxStore {
  const _NoFiling();

  @override
  Future<({InboxOutcome outcome, String? why})> file(InboxRequest request) async => (outcome: await append(request), why: LocalStorage.noFiling);

  @override
  Future<InboxOutcome> append(InboxRequest request) async => InboxOutcome.notFiled;

  @override
  bool mayHold(String connectionId, String entryId) => false;
}
