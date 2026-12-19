// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

/// What a coordinated call does to a path.
enum CoordinationKind {
  /// Writes inside the folder, or to the file.
  write,

  /// Moves the file or folder (its versions must be settled first).
  move,

  /// Deletes the file or folder.
  delete,
}

/// One path a coordinated call touches, and how.
final class CoordinationIntent {
  const CoordinationIntent(this.path, this.kind);

  final String path;
  final CoordinationKind kind;

  @override
  bool operator ==(Object other) =>
      other is CoordinationIntent && other.path == path && other.kind == kind;

  @override
  int get hashCode => Object.hash(path, kind);

  @override
  String toString() => '${kind.name} $path';
}

/// Everything one outermost storage call touches, sent to the coordinator in
/// one piece, whichever roots the paths are under.
final class CoordinatedWrite {
  const CoordinatedWrite(this.intents);

  final List<CoordinationIntent> intents;

  @override
  String toString() => 'CoordinatedWrite($intents)';
}

/// Why a coordinated call did not run.
enum StorageBusyReason {
  /// The coordinator is unavailable, refused, or didn't start the call within
  /// [coordinationStartTimeout].
  coordination,

  /// A file the call needs is not downloaded yet.
  dataless,

  /// A file the call would move or delete has unresolved versions.
  versionsPending,
}

/// A coordinated call did not run: nothing was written. It is a
/// [FileSystemException], so a handler that catches that around a storage call
/// must catch this first and rethrow it or answer "busy"; it must never fall
/// back to an uncoordinated write.
class StorageBusy extends FileSystemException {
  StorageBusy(this.reason, this.paths, [String message = ''])
    : super(
        message.isEmpty ? 'The folder is busy (${reason.name})' : message,
        paths.isEmpty ? null : paths.first,
      );

  final StorageBusyReason reason;

  /// The paths the refused call named.
  final List<String> paths;
}

/// Runs a body while the platform holds access to the paths of a
/// [CoordinatedWrite]. One method: the body runs inside the platform's file
/// coordination, and the future completes when the body has, with the body's
/// result or error.
///
/// An implementation that can't start the body throws [StorageBusy] (or any
/// error) without running it; [coordinated] also gives up if the body hasn't
/// started within [coordinationStartTimeout].
abstract interface class StorageCoordinator {
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body);
}

/// How long [coordinated] waits for the coordinator to start the body.
const Duration coordinationStartTimeout = Duration(seconds: 60);

StorageCoordinator? _coordinator;
final List<String> _roots = [];

// The epoch of each registered root: a fresh number at every registration.
final Map<String, int> _epochs = {};
int _lastEpoch = 0;

// Roots whose process (a simulated one, in a test) ended: they stay busy until
// a registration at, above or below them clears them.
final Set<String> _ended = {};

// Counts every register, unregister and end, so a check that nothing changed
// since it was taken is one comparison.
int _changes = 0;

/// What a caller's decision to use, or not use, the coordinator rested on when
/// it decided: the roots its paths were under and their epochs. [holds] asks,
/// synchronously and with no system call, whether that is still so.
///
/// The decision is made once, by the caller, after its last `await`; every
/// destructive step (the entry of [coordinated] and the OS call of each
/// primitive) asks [holds] again, because a root released or registered in
/// between (a binder closed, a folder switched) would otherwise send the call
/// down the other path. Host-only: the MCP server takes the check with nothing registered, which makes no system call.
final class CoordinationCheck {
  CoordinationCheck._(this._paths, this._key, this._seen, [this._guard]);

  final List<String> _paths;

  // The caller's live check added by [also], asked first on every [holds].
  final bool Function()? _guard;

  /// This check, also refusing whenever [guard] says no (a live check of the
  /// caller's, such as whether the place may still be written). [guard] is
  /// asked on every [holds], so each call that rides the check asks it right
  /// before its body and its OS call.
  CoordinationCheck also(bool Function() guard) {
    final before = _guard;
    return CoordinationCheck._(_paths, _key, _seen, before == null ? guard : () => before() && guard());
  }

  // Null for a check taken with nothing registered: its paths are still as
  // given and are resolved only if a root is registered later.
  final String? _key;
  int _seen;

  /// Whether the call is under a registered coordinator (or a root that ended).
  bool get coordinated => _key != null && _key.isNotEmpty;

  /// True while the roots the paths are under, and their epochs, are the ones
  /// recorded. A check taken with nothing registered holds while no registered
  /// or ended root is over its paths; it resolves them (a system call) only
  /// when some root exists.
  bool holds() {
    final guard = _guard;
    if (guard != null && !guard()) return false;
    if (_seen == _changes) return true;
    if (_key == null) {
      if (_roots.isEmpty && _ended.isEmpty) return true;
      if (_keyOf(_resolve(_paths)).isNotEmpty) return false;
    } else if (_keyOf(_paths) != _key) {
      return false;
    }
    _seen = _changes;
    return true;
  }

  @override
  String toString() => 'CoordinationCheck(${_key ?? 'none'})';
}

List<String> _resolve(Iterable<String> paths) => [for (final p in paths) _trim(_real(_absolute(p)))];

/// Takes the check for a call on [paths], synchronously. With no root
/// registered and none ended it resolves nothing.
CoordinationCheck captureCoordinationCheck(Iterable<String> paths) {
  if (_roots.isEmpty && _ended.isEmpty) return CoordinationCheck._(List.of(paths), null, _changes);
  final resolved = _resolve(paths);
  return CoordinationCheck._(resolved, _keyOf(resolved), _changes);
}

String _keyOf(List<String> resolved) {
  final parts = <String>[];
  for (final r in [..._roots]..sort()) {
    if (resolved.any((p) => _under(p, r))) parts.add('$r#${_epochs[r]}');
  }
  for (final e in [..._ended]..sort()) {
    if (resolved.any((p) => _under(p, e))) parts.add('$e#ended');
  }
  return parts.join('|');
}

/// Ends the process of the folder tree at [realRoot] (host-only): its
/// coordination is gone and nothing may be written under it until a root is
/// registered at, above or below it. What a gone process still had running
/// then gets [StorageBusy] from [coordinated] instead of writing uncoordinated.
void endCoordinator(String realRoot) {
  final root = _trim(_real(realRoot));
  _roots.remove(root);
  _epochs.remove(root);
  _ended.add(root);
  if (_roots.isEmpty) _coordinator = null;
  _changes++;
}

/// Forgets every registration and ended root (for tests' tear-down). With
/// [roots], only those at or under them: another test's registrations stay.
void debugResetCoordination([Iterable<String>? roots]) {
  if (roots == null) {
    _roots.clear();
    _epochs.clear();
    _ended.clear();
  } else {
    final scope = [for (final r in roots) _trim(_real(_absolute(r)))];
    bool mine(String p) => scope.any((r) => _under(p, r));
    for (final r in _roots.where(mine).toList()) {
      _roots.remove(r);
      _epochs.remove(r);
    }
    _ended.removeWhere(mine);
  }
  if (_roots.isEmpty) _coordinator = null;
  _changes++;
}

/// Registers [coordinator] for the folder tree at [realRoot] (a real path;
/// resolved here too when it exists). There is one coordinator per process:
/// registering a different one while any root is registered is a
/// [StateError].
void registerCoordinator(String realRoot, StorageCoordinator coordinator) {
  final current = _coordinator;
  if (current != null && _roots.isNotEmpty && !identical(current, coordinator)) {
    throw StateError('Another storage coordinator is registered');
  }
  _coordinator = coordinator;
  final root = _trim(_real(realRoot));
  if (!_roots.contains(root)) _roots.add(root);
  _epochs[root] = ++_lastEpoch;
  // A root at, above or below an ended one starts it again.
  _ended.removeWhere((e) => _under(e, root) || _under(root, e));
  _changes++;
}

/// Removes [realRoot]; with no root left, the coordinator is forgotten.
void unregisterCoordinator(String realRoot) {
  final root = _trim(_real(realRoot));
  _roots.remove(root);
  _epochs.remove(root);
  if (_roots.isEmpty) _coordinator = null;
  _changes++;
}

/// Runs [body] under the coordinator when any path of [write] is under a
/// registered root, with every path of the call. With nothing registered, or
/// when no path is under a root, [body] runs directly, with no system call.
///
/// Throws [StorageBusy] (reason `coordination`) without running [body] when a
/// coordinator is needed and doesn't start it: it throws, or doesn't answer
/// within [coordinationStartTimeout]. An error from [body] is the body's.
///
/// [expect], when given, is the caller's [CoordinationCheck]: when it no longer
/// holds, or the call is under a root that ended, [StorageBusy] is thrown
/// without running [body], before the fast path, and again right before the
/// body starts (after a grant wait of up to [coordinationStartTimeout]).
///
/// For a call that goes to a coordinator, the registration it started under is
/// always captured (the caller's [expect], or one taken at the start), so a root
/// that ended, was released or was registered again while the grant was pending
/// also ends the call, whether or not [expect] was given.
Future<T> coordinated<T>(
  CoordinatedWrite write,
  Future<T> Function() body, {
  CoordinationCheck? expect,
}) async {
  final paths = [for (final i in write.intents) i.path];
  if (expect != null && !expect.holds()) {
    throw StorageBusy(StorageBusyReason.coordination, paths, 'The folder\'s coordination changed');
  }
  if (_ended.isNotEmpty && _anyUnder(paths, _ended)) {
    throw StorageBusy(StorageBusyReason.coordination, paths, 'The folder\'s process has ended');
  }
  final c = _coordinator;
  if (c == null || _roots.isEmpty) return body();
  if (!_anyUnderRoot(paths)) return body();
  // The registration this call starts under: the caller's check, or one taken
  // now. A grant that arrives after the root ended (even if it was registered
  // again, a new epoch) or was released does not run the body.
  final grantCheck = expect ?? captureCoordinationCheck(paths);
  var started = false;
  var abandoned = false;
  Object? bodyError;
  final timedOut = Completer<void>();
  final timer = Timer(coordinationStartTimeout, () {
    if (started) return;
    abandoned = true;
    timedOut.complete();
  });
  Future<T> guarded() async {
    if (abandoned) {
      throw StorageBusy(StorageBusyReason.coordination, paths);
    }
    if (!grantCheck.holds()) {
      throw StorageBusy(StorageBusyReason.coordination, paths, 'The folder\'s coordination changed');
    }
    // A root that ended while the grant was pending ends the call too, with
    // or without a caller's check.
    if (_ended.isNotEmpty && _anyUnder(paths, _ended)) {
      throw StorageBusy(StorageBusyReason.coordination, paths, 'The folder\'s process has ended');
    }
    started = true;
    timer.cancel();
    try {
      return await body();
    } catch (e) {
      bodyError = e;
      rethrow;
    }
  }

  try {
    return await Future.any<T>([
      c.coordinate<T>(write, guarded),
      timedOut.future.then<T>(
        (_) => throw StorageBusy(
          StorageBusyReason.coordination,
          paths,
          'The folder did not answer in time',
        ),
      ),
    ]);
  } on StorageBusy catch (e) {
    if (!started || identical(e, bodyError)) rethrow;
    // The coordinator, not the body, refused after the body ran: the call may
    // have written, so this must not read as "nothing written".
    throw FileSystemException(
      'The coordinator failed after the call ran; it may have written: '
      '${e.message}',
      paths.isEmpty ? null : paths.first,
    );
  } catch (e) {
    if (started) rethrow;
    throw StorageBusy(
      StorageBusyReason.coordination,
      paths,
      'The folder is not available: $e',
    );
  } finally {
    timer.cancel();
  }
}

/// Whether a coordinated call on [paths] would go to a coordinator: one is
/// registered and a path is under a registered root. With nothing registered
/// it makes no system call.
bool underCoordination(Iterable<String> paths) {
  if (_ended.isNotEmpty && _anyUnder(paths, _ended)) return true;
  if (_coordinator == null || _roots.isEmpty) return false;
  return _anyUnderRoot(paths);
}

bool _anyUnderRoot(Iterable<String> paths) => _anyUnder(paths, _roots);

bool _anyUnder(Iterable<String> paths, Iterable<String> roots) {
  for (final path in paths) {
    final p = _trim(_real(_absolute(path)));
    for (final r in roots) {
      if (_under(p, r)) return true;
    }
  }
  return false;
}

// Compared without case: an extra match only sends a call to the coordinator.
bool _under(String path, String root) {
  final p = path.toLowerCase(), r = root.toLowerCase();
  if (p == r) return true;
  if (!p.startsWith(r)) return false;
  return r.endsWith('/') || r.endsWith(r'\') || _isSep(p.codeUnitAt(r.length));
}

bool _isSep(int c) => c == 0x2F || (Platform.isWindows && c == 0x5C);

String _trim(String p) {
  var end = p.length;
  while (end > 1 && _isSep(p.codeUnitAt(end - 1))) {
    end--;
  }
  // "X:" alone means the current folder of the drive: keep "X:\\".
  if (Platform.isWindows && end == 2 && p.length > 2 && p.codeUnitAt(1) == 0x3A) {
    end = 3;
  }
  return end == p.length ? p : p.substring(0, end);
}

/// [path] with its nearest existing ancestor resolved (links followed) and the
/// missing tail appended; [path] itself when nothing resolves.
String _real(String path) {
  var cur = path;
  final tail = <String>[];
  for (var i = 0; i < 4096; i++) {
    if (FileSystemEntity.typeSync(cur, followLinks: false) !=
        FileSystemEntityType.notFound) {
      try {
        final real = Directory(cur).resolveSymbolicLinksSync();
        if (tail.isEmpty) return real;
        final sep = Platform.pathSeparator;
        return '${_trim(real)}$sep${tail.join(sep)}';
      } on FileSystemException {
        // A dangling link: treat it as missing and climb.
      }
    }
    final parent = folderOf(cur);
    if (parent == cur) break;
    final trimmed = _trim(cur);
    var cut = trimmed.length - 1;
    while (cut >= 0 && !_isSep(trimmed.codeUnitAt(cut))) {
      cut--;
    }
    tail.insert(0, trimmed.substring(cut + 1));
    cur = parent;
  }
  return path;
}

String _absolute(String path) {
  final rooted = Platform.isWindows
      ? RegExp(r'^([A-Za-z]:[\\/]|[\\/])').hasMatch(path)
      : path.startsWith('/');
  if (rooted) return path;
  final cwd = Directory.current.path;
  return '${_trim(cwd)}${Platform.pathSeparator}$path';
}

/// The folder part of [path] (the path with its last name cut), as text: it
/// asks the file system nothing. A name with no folder gives `.`; a name in
/// the root gives the root.
String folderOf(String path) {
  final t = _trim(path);
  var cut = t.length - 1;
  while (cut >= 0 && !_isSep(t.codeUnitAt(cut))) {
    cut--;
  }
  if (cut < 0) return '.';
  if (cut == 0) return t.substring(0, 1);
  // "C:\name": the folder is the drive root, kept with its separator.
  if (cut == 2 && t.codeUnitAt(1) == 0x3A) return t.substring(0, 3);
  return _trim(t.substring(0, cut));
}
