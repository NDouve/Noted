// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_copy.dart';
import 'export/export_targets.dart';

/// The bytes a working copy was being made from are not the attachment's (they
/// changed, or could not be read to the end). Nothing was published.
class CopySourceChanged implements Exception {
  const CopySourceChanged();
}

/// The working copies on this device: the files handed to other apps in place
/// of attachments, so a save there never reaches a stored file.
///
/// Each is `<root>/<key>/<id>/data/<name>`, with `name` (that file name) and an
/// empty `ready` beside `data` once it is complete; [keyOf] ties it to one box
/// and one attachment, whatever the attachment is called now. Without `ready` a
/// folder is an interrupted copy and is ignored. Nothing here is ever
/// written to again, replaced or deleted: an app may have it open or have saved
/// to it. Never synced, and never on a page, in an export or in what an AI
/// reads.
class WorkingCopies {
  /// [settle] and [typeAt] (what is at a path, links not followed) are seams
  /// for tests.
  WorkingCopies(
    this.root, {
    Directory? legacyRoot,
    Future<void> Function()? settle,
    FileSystemEntityType Function(String path)? typeAt,
  }) : legacyRoot = legacyRoot ?? Directory('${Directory.systemTemp.path}${_sep}noted-open'),
       _settle = settle ?? (() => Future<void>.delayed(const Duration(milliseconds: 500))),
       _typeAt = typeAt ?? ((path) => FileSystemEntity.typeSync(path, followLinks: false));

  static final String _sep = Platform.pathSeparator;
  static final RegExp _id = RegExp(r'^copy-[A-Za-z0-9_-]+$');

  /// `Noted/open` in this device's own (never roaming) app data.
  final Directory root;

  /// Where earlier versions put the copies of embedded files. Only looked at.
  final Directory legacyRoot;

  // The wait between the two looks of [list].
  final Future<void> Function() _settle;

  // What is at a path, for [_refuseLinks].
  final FileSystemEntityType Function(String path) _typeAt;

  final Map<String, Future<void>> _turns = {};

  /// The folder name of the copies of the attachment [hash] in box [boxId] of
  /// page [pageId].
  static String keyOf(String pageId, String boxId, String hash) =>
      contentHash(Uint8List.fromList(utf8.encode(jsonEncode([pageId, boxId, hash]))));

  /// Runs [job] after the earlier jobs for [key], so opening a file twice at
  /// once makes one copy.
  Future<T> turn<T>(String key, Future<T> Function() job) async {
    final before = _turns[key];
    final done = Completer<void>();
    _turns[key] = done.future;
    await before;
    try {
      return await job();
    } finally {
      done.complete();
      if (identical(_turns[key], done.future)) unawaited(_turns.remove(key));
    }
  }

  /// Whether copies can be kept here: neither [root] nor its folder is a link,
  /// and it doesn't overlap the notebook folders [storage]. There is no other
  /// place to fall back to.
  bool usable(Iterable<Directory> storage) {
    for (final d in [root.parent, root]) {
      final t = FileSystemEntity.typeSync(d.path, followLinks: false);
      if (t != FileSystemEntityType.directory && t != FileSystemEntityType.notFound) return false;
    }
    try {
      // The nearest folder that is there: a path below it has no links.
      String real(Directory d) {
        final missing = <String>[];
        var at = d.absolute;
        while (!at.existsSync() && at.parent.path != at.path) {
          missing.insert(0, _baseName(at.path));
          at = at.parent;
        }
        return [at.resolveSymbolicLinksSync(), ...missing].join(_sep);
      }

      final here = real(root);
      for (final d in storage) {
        final there = real(d);
        if (_within(here, there) || _within(there, here)) return false;
      }
    } on FileSystemException {
      return false;
    }
    return true;
  }

  static bool _within(String path, String folder) {
    final check = ExportTargetCheck(roots: () => const [], sandboxed: false);
    final p = check.keyOf(path), f = check.keyOf(folder);
    return p.length >= f.length && listEquals(p.sublist(0, f.length), f);
  }

  Directory _folder(String key) => Directory('${root.path}$_sep$key');

  // Throws when [dir] or a folder above it is a link (on Windows also a
  // junction): a copy there would be kept somewhere else. A link directly under
  // `/` is the system's own layout (`/home`, `/tmp` and `/var` are links on
  // several systems, and only an administrator can make one), so it is accepted.
  void _refuseLinks(Directory dir) {
    for (var at = dir.absolute; at.parent.path != at.path; at = at.parent) {
      // With a separator at its end, a path to a link is what the link leads to.
      final path = at.path.replaceFirst(_endSeparators, '');
      if (path.isEmpty || _typeAt(path) != FileSystemEntityType.link) continue;
      if (Platform.isWindows || at.parent.path != '/') {
        throw FileSystemException('A folder of the working copies is a link', path);
      }
    }
  }

  static final RegExp _endSeparators = RegExp(Platform.isWindows ? r'[\\/]+$' : r'/+$');

  File _file(String key, String id, String name) =>
      File('${_folder(key).path}$_sep$id${_sep}data$_sep$name');

  // The complete copies of [key], oldest first, each with the file name it was
  // opened under (null when that can't be read).
  Future<List<({String id, String? name})>> _ready(String key) async {
    final dir = _folder(key);
    if (FileSystemEntity.typeSync(dir.path, followLinks: false) != FileSystemEntityType.directory) return const [];
    final found = <(DateTime, String)>[];
    await for (final e in dir.list(followLinks: false)) {
      final id = _baseName(e.path);
      if (e is! Directory || !_id.hasMatch(id)) continue;
      if (FileSystemEntity.typeSync('${e.path}${_sep}data', followLinks: false) == FileSystemEntityType.link) continue;
      final ready = '${e.path}${_sep}ready';
      if (FileSystemEntity.typeSync(ready, followLinks: false) != FileSystemEntityType.file) continue;
      found.add((FileStat.statSync(ready).modified, id));
    }
    found.sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : a.$2.compareTo(b.$2);
    });
    return [for (final f in found) (id: f.$2, name: await _nameOf(key, f.$2))];
  }

  Future<String?> _nameOf(String key, String id) async {
    final f = File('${_folder(key).path}$_sep$id${_sep}name');
    try {
      if (FileSystemEntity.typeSync(f.path, followLinks: false) != FileSystemEntityType.file) return null;
      final name = await f.readAsString();
      // One name in this copy's own folder, never a path out of it.
      return name.isEmpty || name == '.' || name == '..' || name.contains(RegExp(r'[\\/:]')) ? null : name;
    } on FileSystemException {
      return null;
    }
  }

  /// A copy called [name] that still holds [hash], or null. Throws a
  /// [FileSystemException] when it is under a linked folder: another app would
  /// be handed a file that is somewhere else.
  Future<File?> unchanged(String key, String name, String hash) async {
    for (final c in await _ready(key)) {
      if (c.name != name) continue;
      final f = _file(key, c.id, name);
      if ((await _look(f)).hash != hash) continue;
      _refuseLinks(f.parent);
      return f;
    }
    return null;
  }

  /// Makes a copy called [name] of [bytes], which must hash to [hash]: written
  /// to a new folder, published without replacing anything, checked there and
  /// only then marked complete. Throws [CopySourceChanged] when [bytes] are
  /// something else, and a [FileSystemException] when the copy can't be saved;
  /// what was written so far then stays, ignored. It isn't saved under a linked
  /// folder either, and nothing is made there.
  Future<File> create(String key, String name, String hash, Stream<List<int>> bytes) async {
    _refuseLinks(_folder(key));
    await _folder(key).create(recursive: true);
    final own = await _folder(key).createTemp('copy-');
    // Again, now that all of them are there and before anything is written.
    _refuseLinks(own);
    final tmp = File('${own.path}${_sep}copy.tmp');
    await tmp.create(exclusive: true);
    final out = await tmp.open(mode: FileMode.writeOnlyAppend);
    final source = StreamIterator(bytes);
    try {
      while (true) {
        try {
          if (!await source.moveNext()) break;
        } on FileSystemException {
          throw const CopySourceChanged();
        }
        await out.writeFrom(source.current);
      }
      await out.flush();
    } finally {
      await out.close();
      await source.cancel();
    }
    if ((await _look(tmp)).hash != hash) throw const CopySourceChanged();
    final data = Directory('${own.path}${_sep}data');
    await data.create();
    final target = File('${data.path}$_sep$name');
    if (!await publishAttachment(tmp, target.path) || (await _look(target)).hash != hash) {
      throw FileSystemException('The copy could not be saved', target.path);
    }
    try {
      // A volume without hard links: the published file is a second copy.
      if (await tmp.exists()) await tmp.delete();
    } on FileSystemException {
      // Only a leftover with this call's own name.
    }
    await File('${own.path}${_sep}name').writeAsString(name, flush: true);
    await File('${own.path}${_sep}ready').create(exclusive: true);
    return target;
  }

  /// What the copies of [key] hold now, oldest first, compared with [hash],
  /// under whatever name each was opened. Each is read twice with a wait
  /// between, and judged only when both looks agree.
  Future<List<CopyEdit>> list(String key, String hash) async {
    final copies = await _ready(key);
    if (copies.isEmpty) return const [];
    Future<_Look> look(({String id, String? name}) c) async =>
        c.name == null ? const _Look(busy: true) : await _look(_file(key, c.id, c.name!));
    final first = [for (final c in copies) await look(c)];
    await _settle();
    return [for (var i = 0; i < copies.length; i++) _judge(copies[i], first[i], await look(copies[i]), hash)];
  }

  static CopyEdit _judge(({String id, String? name}) c, _Look a, _Look b, String hash) {
    if (a != b || b.busy) return CopyEdit(id: c.id, name: c.name, state: CopyState.busy);
    if (b.hash == null) return CopyEdit(id: c.id, name: c.name, state: CopyState.missing);
    return CopyEdit(
      id: c.id,
      name: c.name,
      state: b.hash == hash ? CopyState.unchanged : CopyState.edited,
      length: b.length,
      hash: b.hash,
      modified: b.modified,
    );
  }

  /// The bytes of copy [id], read once, and the name it was opened under. Throws
  /// a [FileSystemException] unless they are the [hash] and [length] seen before.
  Future<({String name, Uint8List bytes})> snapshot(
    String key,
    String id, {
    required String hash,
    required int length,
  }) async {
    if (!_id.hasMatch(id)) throw FileSystemException('Not a working copy', id);
    final name = await _nameOf(key, id);
    if (name == null) throw FileSystemException('The copy can not be read', id);
    final f = _file(key, id, name);
    final changed = FileSystemException('The copy changed', f.path);
    final before = _Meta.of(f);
    if (before == null || before.size != length) throw changed;
    final r = await readStored(f.path);
    if (r is StoredFailed) throw r.error;
    if (r is! StoredBytes || _Meta.of(f) != before || r.bytes.length != length || contentHash(r.bytes) != hash) {
      throw changed;
    }
    return (name: name, bytes: r.bytes);
  }

  /// A file an earlier version opened for the attachment [hash] under [name],
  /// when it may hold an edit (it differs, or can't be judged now); null
  /// otherwise. It is only read.
  Future<File?> legacyEdit(String name, String hash) async {
    // No file has such a name, and a path with it can't be asked about.
    if (name.contains('\x00')) return null;
    final f = File('${legacyRoot.path}$_sep${hash.substring(0, 16)}$_sep$name');
    if (FileSystemEntity.typeSync(f.path, followLinks: false) != FileSystemEntityType.file) return null;
    return (await _look(f)).hash == hash ? null : f;
  }

  // One look at [f]: its hash and length, nothing (it isn't there), or busy.
  static Future<_Look> _look(File f) async {
    const busy = _Look(busy: true);
    try {
      final before = _Meta.of(f);
      if (before == null) {
        return FileSystemEntity.typeSync(f.path, followLinks: false) == FileSystemEntityType.notFound
            ? const _Look()
            : busy;
      }
      final opened = await openStoredRead(f.path);
      if (opened is! StoredOpened<Stream<List<int>>>) return busy;
      var length = 0;
      final hash = await contentHashOfStream(
        opened.value.map((c) {
          length += c.length;
          return c;
        }),
      );
      if (_Meta.of(f) != before || length != before.size) return busy;
      return _Look(hash: hash, length: length, modified: before.modified, stamp: before.stamp);
    } on FileSystemException {
      return busy;
    }
  }
}

String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

// A regular file's size, time and (where the volume has one) stamp.
@immutable
class _Meta {
  const _Meta(this.size, this.modified, this.stamp);

  // Null when there is no regular file at the path.
  static _Meta? of(File f) {
    if (FileSystemEntity.typeSync(f.path, followLinks: false) != FileSystemEntityType.file) return null;
    final s = f.statSync();
    if (s.type != FileSystemEntityType.file) return null;
    return _Meta(s.size, s.modified, fileStamp(f.path));
  }

  final int size;
  final DateTime modified;
  final FileStamp? stamp;

  @override
  bool operator ==(Object other) =>
      other is _Meta && other.size == size && other.modified == modified && other.stamp == stamp;

  @override
  int get hashCode => Object.hash(size, modified, stamp);
}

@immutable
class _Look {
  const _Look({this.hash, this.length, this.modified, this.stamp, this.busy = false});

  final String? hash;
  final int? length;
  final DateTime? modified;
  final FileStamp? stamp;
  final bool busy;

  @override
  bool operator ==(Object other) =>
      other is _Look &&
      other.hash == hash &&
      other.length == length &&
      other.modified == modified &&
      other.stamp == stamp &&
      other.busy == busy;

  @override
  int get hashCode => Object.hash(hash, length, modified, stamp, busy);
}
