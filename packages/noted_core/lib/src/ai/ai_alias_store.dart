// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'ai_alias.dart';
import 'ai_code_format.dart' show parseAiToken;
import 'locked_file.dart';

/// How a change to the alias store ended.
enum AiAliasSave {
  /// Done (or there was nothing to change).
  saved,

  /// The name holds an entry this build can't read (not an object, or a code
  /// that isn't one): it is kept as it is, and nothing changed.
  kept,

  /// The name is held by another code than the one the caller saw: nothing
  /// changed.
  taken,

  /// The store is in use (the lock or the rename didn't come free in time).
  busy,

  /// The file is of a newer format or unreadable: it is never overwritten.
  unreadable,

  /// The file could not be restricted to the current user, so nothing was
  /// written.
  notRestricted,

  /// Any other failure.
  failed,
}

/// The aliases of a code and the name they were removed under, as a result.
typedef AiAliasRemoved = ({AiAliasSave status, List<String> names});

/// Restricts [file] to the current user; false when it could not be done.
typedef AiAliasRestrict = bool Function(File file);

/// Makes sure the store's folder exists and is restricted to the current user
/// (mode 700 where there are modes), every time; false when it could not be done.
typedef AiAliasFolderRestrict = bool Function(Directory dir);

/// The alias store (0272): `aliases.json` in a folder the caller names (a
/// test always passes a scratch folder). Every writer holds
/// `aliases.json.lock` from the read to the rename: read, change, a
/// restricted temporary file, flush, one atomic rename over the target. The
/// MCP server never imports this file (invariant 4): it reads only.
class AiAliasStore {
  AiAliasStore(
    this.dir, {
    this.lockTimeout = const Duration(seconds: 2),
    this.renameWindow = const Duration(seconds: 1),
    AiAliasRestrict? restrict,
    AiAliasFolderRestrict? restrictFolder,
    this.onStep,
    this.onRenameRetry,
  }) : restrict = restrict ?? restrictToCurrentUser,
       restrictFolder = restrictFolder ?? restrictFolderToCurrentUser;

  final Directory dir;

  /// Makes the folder and restricts it, on every check and every change.
  final AiAliasFolderRestrict restrictFolder;

  /// How long a change waits for the lock.
  final Duration lockTimeout;

  /// How long a rename that meets a sharing violation (the server has the file
  /// open) is tried again.
  final Duration renameWindow;

  final AiAliasRestrict restrict;

  /// Test hook: called with `lock`, `read`, `created`, `restricted`,
  /// `written` and `renamed` as a change passes each step. A test throws from
  /// it to stop there, as a crash would.
  final void Function(String step)? onStep;

  /// Test hook: called each time the rename meets a sharing violation and is
  /// about to be tried again.
  final void Function()? onRenameRetry;

  File get file => File('${dir.path}${Platform.pathSeparator}$aiAliasFileName');

  /// The store as it is now, read without the lock (a rename is atomic). A
  /// sharing violation is tried again for up to a second.
  AiAliasFile read() {
    try {
      return _read();
    } on FileSystemException {
      return AiAliasFile.parse('');
    }
  }

  /// The store as it is now, with a single try and no waiting: for a screen that
  /// reads it again after every change. Throws a [FileSystemException] when the
  /// file can't be opened right now (a sharing violation), so the caller keeps
  /// what it had and tries again; a missing file is an empty store, and bytes
  /// that aren't a store read as unreadable.
  AiAliasFile readOnce() {
    try {
      return AiAliasFile.parse(utf8.decode(file.readAsBytesSync()));
    } on PathNotFoundException {
      return AiAliasFile.empty;
    } on FormatException {
      return AiAliasFile.parse('');
    }
  }

  AiAliasFile _read() {
    final deadline = DateTime.now().add(renameWindow);
    while (true) {
      try {
        // Only a path that isn't there means a missing store.
        return AiAliasFile.parse(utf8.decode(file.readAsBytesSync()));
      } on PathNotFoundException {
        return AiAliasFile.empty;
      } on FormatException {
        return AiAliasFile.parse('');
      } on FileSystemException {
        if (DateTime.now().isAfter(deadline)) rethrow;
        sleep(const Duration(milliseconds: 20));
      }
    }
  }

  /// Saves [code] under [name]. The name must be free, or still hold the code
  /// whose id is [replacesCodeId] (the caller looked that up before the lock);
  /// anything else is [AiAliasSave.taken].
  AiAliasSave save(String name, String code, {String? replacesCodeId}) {
    final clean = cleanAiAliasName(name);
    if (clean == null || parseAiToken(code) == null) return AiAliasSave.failed;
    return _change((cur, aliases) {
      final held = cur.named(clean);
      if (held != null && held.code == code) return null;
      // An entry under the name that this build can't read is kept, never
      // written over (the store may be the only copy of what it holds).
      if (aliases.containsKey(clean) && (held == null || held.codeId == null)) {
        return AiAliasSave.kept;
      }
      if (held != null &&
          (replacesCodeId == null || held.codeId != replacesCodeId)) {
        return AiAliasSave.taken;
      }
      aliases[clean] = {
        if (held != null) ..._unknownKeys(aliases[clean]),
        'code': code,
        'created': DateTime.now().toUtc().toIso8601String(),
      };
      return _write;
    });
  }

  /// Removes every alias whose code has an id in [codeIds] (never by name),
  /// and the leftover temporary files, even when nothing is removed.
  AiAliasRemoved removeByCodeIds(Set<String> codeIds) {
    // No folder, no store: nothing to remove and nothing to clean.
    if (!dir.existsSync()) {
        return (status: AiAliasSave.saved, names: const <String>[]);
    }
    var names = <String>[];
    final status = _change((cur, aliases) {
      names = [
        for (final a in cur.aliases)
          if (codeIds.contains(a.codeId)) a.name,
      ];
      if (names.isEmpty) return null;
      for (final n in names) {
        aliases.remove(n);
      }
      return _write;
    });
    return (
      status: status,
      names: status == AiAliasSave.saved ? names : const <String>[],
    );
  }

  /// Removes the alias [name] when it still holds the code with id
  /// [codeId] (what the list showed).
  AiAliasSave removeName(String name, {required String codeId}) {
    return _change((cur, aliases) {
      final held = cur.named(name);
      if (held == null) return null;
      if (held.codeId != codeId) return AiAliasSave.taken;
      aliases.remove(name);
      return _write;
    });
  }

  /// The check a request for codes makes before any question: the store is
  /// readable (or missing) and a restricted file can be made in its folder.
  /// The trial file is made and removed under the lock.
  AiAliasSave check() {
    try {
      if (!restrictFolder(dir)) return AiAliasSave.notRestricted;
      return withFileLock(file, () {
        onStep?.call('lock');
        _sweepTemporary();
        if (!_readLocked().usable) return AiAliasSave.unreadable;
        final tmp = _newTemporary();
        try {
          tmp.createSync(exclusive: true);
          return restrict(tmp) ? AiAliasSave.saved : AiAliasSave.notRestricted;
        } finally {
          _deleteQuietly(tmp);
        }
      }, timeout: lockTimeout);
    } on FileLockTimeout {
      return AiAliasSave.busy;
    } on FileSystemException {
      return AiAliasSave.failed;
    }
  }

  static const Object _write = Object();

  // Runs [change] under the lock. It returns null for nothing to write, [_write]
  // to write, or an [AiAliasSave] to stop with.
  AiAliasSave _change(
    Object? Function(AiAliasFile cur, Map<String, Object?> aliases) change,
  ) {
    AiAliasSave status;
    try {
      if (!restrictFolder(dir)) return AiAliasSave.notRestricted;
      status = withFileLock(file, () {
        onStep?.call('lock');
        _sweepTemporary();
        final cur = _readLocked();
        onStep?.call('read');
        if (!cur.usable) return AiAliasSave.unreadable;
        final raw = cur.raw == null
            ? <String, Object?>{
                'format': aiAliasFormat,
                'aliases': <String, Object?>{},
              }
            : (jsonDecode(jsonEncode(cur.raw)) as Map<String, Object?>);
        final aliases = raw['aliases']! as Map<String, Object?>;
        final r = change(cur, aliases);
        if (r == null) return AiAliasSave.saved;
        if (r is AiAliasSave) return r;
        return _publish(raw);
      }, timeout: lockTimeout);
    } on FileLockTimeout {
      status = AiAliasSave.busy;
    } on FileSystemException {
      status = AiAliasSave.failed;
    }
    return status;
  }

  AiAliasFile _readLocked() {
    try {
      return _read();
    } on FileSystemException {
      return AiAliasFile.parse('');
    }
  }

  // Writes [raw] through a restricted temporary file and one rename.
  AiAliasSave _publish(Map<String, Object?> raw) {
    final tmp = _newTemporary();
    tmp.createSync(exclusive: true);
    onStep?.call('created');
    if (!restrict(tmp)) {
      _deleteQuietly(tmp);
      return AiAliasSave.notRestricted;
    }
    onStep?.call('restricted');
    try {
      tmp.writeAsBytesSync(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(raw)),
        flush: true,
      );
    } on FileSystemException {
      _deleteQuietly(tmp);
      return AiAliasSave.failed;
    }
    onStep?.call('written');
    final deadline = DateTime.now().add(renameWindow);
    while (true) {
      try {
        tmp.renameSync(file.path);
        break;
      } on FileSystemException catch (e) {
        if (!_isSharing(e) || DateTime.now().isAfter(deadline)) {
          _deleteQuietly(tmp);
          return _isSharing(e) ? AiAliasSave.busy : AiAliasSave.failed;
        }
        onRenameRetry?.call();
        sleep(const Duration(milliseconds: 20));
      }
    }
    onStep?.call('renamed');
    return AiAliasSave.saved;
  }

  // A rename over a file another process has open, on Windows.
  static bool _isSharing(FileSystemException e) {
    final c = e.osError?.errorCode;
    return Platform.isWindows && (c == 5 || c == 32 || c == 33);
  }

  File _newTemporary() {
    final r = Random.secure();
    final name = List.generate(
      8,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return File('${file.path}.$name.tmp');
  }

  // A `aliases.json.*.tmp` found while the lock is held is stale, whatever its
  // age: it holds every code.
  void _sweepTemporary() {
    final prefix = '$aiAliasFileName.';
    try {
      for (final e in dir.listSync(followLinks: false)) {
        final n = e.path.split(RegExp(r'[\\/]')).last;
        if (e is File && n.startsWith(prefix) && n.endsWith('.tmp')) {
            _deleteQuietly(e);
        }
      }
    } on FileSystemException {
      // The next writer tries again.
    }
  }

  static void _deleteQuietly(File f) {
    try {
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      // Left for the next writer's sweep.
    }
  }

  static Map<String, Object?> _unknownKeys(Object? entry) => {
    if (entry is Map<String, Object?>)
      for (final e in entry.entries)
        if (e.key != 'code' && e.key != 'created') e.key: e.value,
  };
}

/// Restricts [file] to the current user: Windows `icacls` by its full System32
/// path (inheritance removed, full control for the current user's SID only);
/// elsewhere mode 600. False when it could not be done.
bool restrictToCurrentUser(File file) {
  try {
    if (Platform.isWindows) {
      final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
      final who = Process.runSync('$root\\System32\\whoami.exe', [
        '/user',
        '/fo',
        'csv',
        '/nh',
      ]);
      if (who.exitCode != 0) return false;
      final sid = RegExp(r'S-1-[0-9-]+').firstMatch('${who.stdout}')?.group(0);
      if (sid == null) return false;
      final r = Process.runSync('$root\\System32\\icacls.exe', [
        file.path,
        '/inheritance:r',
        '/grant:r',
        '*$sid:F',
      ]);
      if (r.exitCode != 0) return false;
      // A file made where nothing is inherited gets the creating token's default
      // list (SYSTEM, Administrators): those entries are explicit and stay unless
      // removed, so take them off by their well-known SIDs.
      final others = [
        for (final s in const ['S-1-5-18', 'S-1-5-32-544', 'S-1-1-0', 'S-1-5-11', 'S-1-5-32-545'])
          if (s != sid) '*$s',
      ];
      if (others.isEmpty) return true;
      final removed = Process.runSync('$root\\System32\\icacls.exe', [file.path, '/remove:g', ...others]);
      return removed.exitCode == 0;
    }
    return Process.runSync('chmod', ['600', file.path]).exitCode == 0;
  } on Object {
    return false;
  }
}

/// The default [AiAliasFolderRestrict]: the folder is made if it is missing, and
/// where there are modes it is set to 700 and read back, whether or not it
/// existed (a lock helper or an earlier run may have made it with the default
/// mode). On Windows the file's own access list does the work.
bool restrictFolderToCurrentUser(Directory dir) {
  try {
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    if (Platform.isWindows) return true;
    if (Process.runSync('chmod', ['700', dir.path]).exitCode != 0) return false;
    return dir.statSync().mode & 0x1ff == 448; // 0700
  } on Object {
    return false;
  }
}
