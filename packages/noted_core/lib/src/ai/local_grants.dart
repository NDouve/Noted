// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import '../json/raw_json.dart';
import 'ai_alias.dart' show cleanAiAliasName;
import 'project_binding.dart' show isProjectKeyHash, isProjectSalt;

/// The grants of the AI apps on this computer: the binders the user chose for
/// them. This file is the read side, pure Dart with no file access: the file's
/// name and format, and a parse that gives the whole set or none of it. The MCP
/// server (invariant 4) reads the file through this and never writes it; the
/// writer is `local_grant_store.dart`, which the server doesn't import.

/// The file's name, in the same private folder as the saved names (never in a
/// binder or a synced folder).
const String localGrantsFileName = 'local-grants.json';

/// The `format` this build reads and writes.
const int localGrantsFormat = 1;

/// What the AI is told when the grants a change rests on were changed before it
/// was made.
const String localGrantsChangedText =
    'The AI access set up on this computer has just changed, so this was not done. Try again.';

/// The same for a rollover that had made its archive copy. The copy isn't looked
/// up: the server no longer reads that folder.
const String localGrantsChangedCopyText =
    'The AI access set up on this computer has just changed. The archive copy could not be confirmed, and the live entries were not cleared. Try again.';

/// What the AI is told when the app is too old to compare them: nothing is sent.
const String localGrantsNotSupportedText =
    'Noted is older than this server, so it cannot check the AI access set up on this computer. Update Noted.';

/// The name setup saves a Reader code under ([LocalGrant.readerAlias]), with a
/// random [id] (`newId`). The server never offers such a name to an AI.
String localReaderAlias(String id) => 'Local reader $id';

/// Whether [name] is one [localReaderAlias] makes.
bool isLocalReaderAlias(String name) => RegExp(r'^Local reader [0-9a-f]{16}$').hasMatch(name);

/// What the AI apps may do in a chosen binder.
enum LocalGrantPermission { read, readAndFile }

/// What a bound binder still gives a call without its project's phrase: nothing
/// at all, or reads only.
enum LocalGrantFallback { nothing, readOnly }

/// A binder's project phrase: a [salt] of its own and the [hash] of it under the
/// phrase's key (`projectKeyHash`). The phrase is never stored.
final class LocalGrantBinding {
  const LocalGrantBinding(this.salt, this.hash, this.fallback);

  final String salt;
  final String hash;
  final LocalGrantFallback fallback;

  @override
  bool operator ==(Object other) =>
      other is LocalGrantBinding && other.salt == salt && other.hash == hash && other.fallback == fallback;

  @override
  int get hashCode => Object.hash(salt, hash, fallback);
}

/// One chosen binder.
final class LocalGrant {
  const LocalGrant({
    required this.binderId,
    required this.folderId,
    required this.identity,
    required this.permission,
    required this.readerAlias,
    this.binding,
  });

  final String binderId;

  /// The binder's folder: an absolute path with its links resolved.
  final String folderId;

  /// What `folderIdentity` said of the folder when it was chosen. Another folder
  /// at the same path has another one, and gets nothing.
  final String identity;

  final LocalGrantPermission permission;

  /// The saved name of the Reader code behind every read of a Privileged page.
  final String readerAlias;

  final LocalGrantBinding? binding;

  @override
  bool operator ==(Object other) =>
      other is LocalGrant &&
      other.binderId == binderId &&
      other.folderId == folderId &&
      other.identity == identity &&
      other.permission == permission &&
      other.readerAlias == readerAlias &&
      other.binding == binding;

  @override
  int get hashCode => Object.hash(binderId, folderId, identity, permission, readerAlias, binding);
}

/// Where [grant]'s folder is when it was only given another name: the one of
/// [folders] with its binder id, its identity and its parent folder. Null when
/// there is none, or more than one. Paths have their links resolved.
String? renamedGrantFolder(LocalGrant grant, Iterable<({String path, String? binderId, String? identity})> folders) {
  String parent(String path) {
    final key = LocalGrantsFile._folderKey(path);
    return key.substring(0, key.lastIndexOf(RegExp(r'[\\/]')) + 1);
  }

  final found = {
    for (final f in folders)
      if (f.binderId == grant.binderId && f.identity == grant.identity && parent(f.path) == parent(grant.folderId))
        LocalGrantsFile._folderKey(f.path): f.path,
  };
  return found.length == 1 ? found.values.single : null;
}

/// Why the file gives no grants.
enum LocalGrantsProblem {
  /// There is no file: nothing was set up.
  missing,

  /// The file is there and could not be read now.
  unreadable,

  /// Not exactly the format: not JSON, a key that is unknown or there twice, a
  /// field that isn't valid, a binder or a folder there twice.
  damaged,

  /// A `format` above [localGrantsFormat].
  newer,
}

/// A whole set of grants.
final class LocalGrants {
  const LocalGrants({required this.revision, required this.salt, required this.grants});

  /// Random, and new with every publish.
  final String revision;

  /// What a phrase's key is derived with (`deriveProjectKey`); the same for every
  /// binding of the file.
  final String salt;

  final List<LocalGrant> grants;

  /// The file's text.
  String write() => '${const JsonEncoder.withIndent('  ').convert({
    'format': localGrantsFormat,
    'revision': revision,
    'salt': salt,
    'grants': [
      for (final g in grants)
        {
          'binderId': g.binderId,
          'folderId': g.folderId,
          'identity': g.identity,
          'permission': g.permission.name,
          'readerAlias': g.readerAlias,
          if (g.binding case final b?) 'binding': {'salt': b.salt, 'hash': b.hash, 'fallback': b.fallback.name},
        },
    ],
  })}\n';
}

/// What a read of the file found: the [grants], or the [problem] that leaves
/// none.
final class LocalGrantsFile {
  const LocalGrantsFile._(this.grants, this.problem);

  const LocalGrantsFile.none(LocalGrantsProblem this.problem) : grants = null;

  final LocalGrants? grants;
  final LocalGrantsProblem? problem;

  static final RegExp _revision = RegExp(r'^[A-Za-z0-9_-]{43}$');
  static final RegExp _absolute = RegExp(r'^(/|[A-Za-z]:[\\/]|\\\\[^\\/])');
  static final RegExp _windows = RegExp(r'^([A-Za-z]:|\\\\)');

  /// Parses the file's [text]. One thing wrong anywhere, and there are no grants.
  static LocalGrantsFile parse(String text) {
    try {
      final top = RawObject.parse(text);
      // Before the keys: a newer format may have others.
      final formats = [for (final (k, v) in top.entries) if (k == 'format') v.decode()];
      if (formats case [final int f] when f > localGrantsFormat) return const LocalGrantsFile.none(LocalGrantsProblem.newer);
      final m = _object(top, const {'format', 'revision', 'salt', 'grants'});
      if (m['format']?.decode() != localGrantsFormat || !m['grants']!.isArray) throw const FormatException();
      final grants = [for (final g in JsonSpanReader.readArray(m['grants']!.text)) _grant(g)];
      bool twice(Iterable<String> of) => of.toSet().length != of.length;
      if (twice(grants.map((g) => g.binderId)) ||
          twice(grants.map((g) => _folderKey(g.folderId))) ||
          // An inode alone (`posixFolderIdentity`) can be there on two volumes.
          twice(grants.map((g) => g.identity).where((i) => i.contains('-')))) {
        throw const FormatException();
      }
      return LocalGrantsFile._(
        LocalGrants(
          revision: _text(m['revision'], _revision.hasMatch),
          salt: _text(m['salt'], isProjectSalt),
          grants: List.unmodifiable(grants),
        ),
        null,
      );
    } on FormatException {
      return const LocalGrantsFile.none(LocalGrantsProblem.damaged);
    }
  }

  static LocalGrant _grant(RawJson raw) {
    final m = _object(_raw(raw), const {
      'binderId',
      'folderId',
      'identity',
      'permission',
      'readerAlias',
    }, optional: 'binding');
    return LocalGrant(
      binderId: _text(m['binderId'], _notEmpty),
      folderId: _text(m['folderId'], _isFolder),
      identity: _text(m['identity'], _notEmpty),
      permission: _named(LocalGrantPermission.values, m['permission']),
      readerAlias: _text(m['readerAlias'], (n) => cleanAiAliasName(n) == n),
      binding: switch (m['binding']) {
        final b? => _binding(b),
        null => null,
      },
    );
  }

  static LocalGrantBinding _binding(RawJson raw) {
    final m = _object(_raw(raw), const {'salt', 'hash', 'fallback'});
    return LocalGrantBinding(
      _text(m['salt'], isProjectSalt),
      _text(m['hash'], isProjectKeyHash),
      _named(LocalGrantFallback.values, m['fallback']),
    );
  }

  static RawObject _raw(RawJson raw) => raw.isObject ? RawObject.parse(raw.text) : throw const FormatException();

  // The object's members: every key of [keys] once, [optional] at most once, and
  // no other.
  static Map<String, RawJson> _object(RawObject o, Set<String> keys, {String? optional}) {
    final m = <String, RawJson>{};
    for (final (k, v) in o.entries) {
      if (m.containsKey(k) || !keys.contains(k) && k != optional) throw const FormatException();
      m[k] = v;
    }
    if (!keys.every(m.containsKey)) throw const FormatException();
    return m;
  }

  static String _text(RawJson? raw, bool Function(String) valid) {
    final v = raw?.decode();
    return v is String && valid(v) ? v : throw const FormatException();
  }

  static T _named<T extends Enum>(List<T> values, RawJson? raw) {
    final v = raw?.decode();
    for (final e in values) {
      if (e.name == v) return e;
    }
    throw const FormatException();
  }

  static bool _notEmpty(String s) => s.trim().isNotEmpty;

  static bool _isFolder(String s) =>
      _absolute.hasMatch(s) && !s.contains('\u0000') && !s.split(RegExp(r'[\\/]')).any((p) => p == '.' || p == '..');

  // One folder written two ways: on Windows the case, the slashes and a trailing
  // slash don't matter.
  static String _folderKey(String s) {
    final k = _windows.hasMatch(s) ? s.replaceAll('/', r'\').toLowerCase() : s;
    return k.replaceFirst(RegExp(r'[\\/]+$'), '');
  }
}
