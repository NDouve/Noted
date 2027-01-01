// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The files of an update and the start of its setup. A is the installed
// program's folder, R is `Noted\update` in the local application data folder,
// U is one folder in R for one attempt. What passes between Noted and its setup
// is read by the installer as well: change both or neither.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'update_feed.dart' show hexOf;

/// A file held open for reading: while it is, nothing can write, rename or
/// replace it.
abstract interface class HeldFile {
  /// The next at most [max] bytes; empty at the end.
  List<int> read(int max);

  void release();
}

abstract interface class StartedProcess {
  bool get ended;

  /// Lets go of the system's handle on it; not asked about afterwards.
  void release();
}

/// A setup that was started, with the hold on its file. Both are let go once,
/// when it has ended: looked for every [poll], whatever became of its attempt.
/// Noted closing lets go of them by itself.
class RunningSetup {
  RunningSetup(this._process, this._held, Duration poll) {
    _watch = Timer.periodic(poll, (_) => ended);
  }

  final StartedProcess _process;
  final HeldFile _held;
  late final Timer _watch;
  bool _ended = false;

  bool get ended {
    if (_ended || !_process.ended) return _ended;
    _ended = true;
    _watch.cancel();
    _process.release();
    _held.release();
    return true;
  }

  /// Noted closes.
  void stopWatching() => _watch.cancel();
}

/// What an update needs from the operating system.
abstract interface class UpdateSystem {
  String get runningExe;

  /// A and R; null when the system gives no local application data folder.
  String? get programDirectory;
  String? get updateDirectory;

  int get processId;

  HeldFile holdForReading(String path);

  StartedProcess start(String program, String commandLine, String currentDirectory);
}

/// The setup on disk isn't the one that was checked.
class SetupChanged implements Exception {
  const SetupChanged();
}

String joinPath(String folder, String name) => '$folder${Platform.pathSeparator}$name';

String parentOf(String path) {
  final at = path.lastIndexOf(RegExp(r'[\\/]'));
  return at < 0 ? '.' : path.substring(0, at);
}

bool isLinkPath(String path) => FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.link;

String _place(String path) {
  final s = path.replaceAll('\\', '/').replaceAll(RegExp('/+'), '/').toLowerCase();
  return s.startsWith('/?/') ? s.substring(3) : s;
}

/// Whether the running copy is the one the installer made, which alone can
/// update: it is `A\noted.exe`, A is no link and the installer's marker is
/// there.
bool isInstalledCopy(UpdateSystem system) {
  final a = system.programDirectory;
  if (a == null) return false;
  try {
    return _place(system.runningExe) == _place(joinPath(a, 'noted.exe')) &&
        !isLinkPath(a) &&
        File(joinPath(a, '.setup-complete')).existsSync();
  } on FileSystemException {
    return false;
  }
}

/// Writes [text] as `<path>.tmp` and renames it, so a reader never sees a part.
void writeWhole(String path, String text) {
  final tmp = File('$path.tmp');
  tmp.writeAsStringSync(text, flush: true);
  tmp.renameSync(path);
}

/// A small file's text without its trailing newline; null when there is none.
String? readSmall(String path) {
  try {
    final file = File(path);
    if (!file.existsSync() || file.lengthSync() > 64 * 1024) return null;
    return latin1.decode(file.readAsBytesSync()).trimRight();
  } on FileSystemException {
    return null;
  }
}

/// [value] as JSON in ASCII: a cover's path may hold any character.
String asciiJson(Object? value) => jsonEncode(value)
    .replaceAllMapped(RegExp(r'[^\x00-\x7f]'), (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}');

/// Removes [path] if it is there; a failure is left for the next time.
void removeIfThere(String path) {
  try {
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
  } on FileSystemException {
    // Held, or already gone.
  }
}

/// The files an attempt folder holds, Noted's and the setup's.
const List<String> _attemptFiles = [
  'setup.part',
  'setup.exe',
  'ready',
  'ready.tmp',
  'closing',
  'closing.tmp',
  'cancel',
  'cancel.tmp',
];

final _attemptName = RegExp(r'^[0-9a-f]{32}$');

/// Removes earlier attempts from R, unless a previous version is still set
/// aside: its sign-in entry may need one of them.
void _clearOldAttempts(String r, String previous) {
  if (FileSystemEntity.typeSync(previous, followLinks: false) != FileSystemEntityType.notFound) return;
  for (final entry in Directory(r).listSync(followLinks: false)) {
    final name = entry.path.split(RegExp(r'[\\/]')).last;
    if (entry is! Directory || !_attemptName.hasMatch(name)) continue;
    // Windows refuses to delete a setup that runs: its `cancel` stays as well.
    final setup = joinPath(entry.path, 'setup.exe');
    removeIfThere(setup);
    if (FileSystemEntity.typeSync(setup, followLinks: false) != FileSystemEntityType.notFound) continue;
    for (final file in _attemptFiles) {
      removeIfThere(joinPath(entry.path, file));
    }
    try {
      if (entry.listSync(followLinks: false).isEmpty) entry.deleteSync();
    } on FileSystemException {
      // In use: the next attempt tries again.
    }
  }
}

/// Makes R if needed and a new U in it; neither may be a link.
String newAttemptFolder(UpdateSystem system) {
  final r = system.updateDirectory!;
  if (isLinkPath(r)) throw FileSystemException('a link', r);
  Directory(r).createSync(recursive: true);
  if (isLinkPath(r)) throw FileSystemException('a link', r);
  _clearOldAttempts(r, joinPath(parentOf(system.programDirectory!), 'Noted.previous'));
  final random = Random.secure();
  final u = joinPath(r, hexOf([for (var i = 0; i < 16; i++) random.nextInt(256)]));
  Directory(u).createSync();
  if (isLinkPath(u)) throw FileSystemException('a link', u);
  return u;
}

/// One argument of a Windows command line.
String quoteArgument(String argument) {
  if (argument.isNotEmpty && !argument.contains(RegExp('[ \t"]'))) return argument;
  final escaped = argument
      .replaceAllMapped(RegExp(r'(\\*)"'), (m) => '${m[1]}${m[1]}\\"')
      .replaceAllMapped(RegExp(r'\\+$'), (m) => '${m[0]}${m[0]}');
  return '"$escaped"';
}

/// Starts `U\setup.exe` in U, holding it from before it is checked until it has
/// ended, so what starts is what was checked. Null when [wanted] says no just
/// before the start.
Future<RunningSetup?> startCheckedSetup(
  UpdateSystem system, {
  required String folder,
  required int size,
  required String sha256,
  required bool Function() wanted,
  Duration poll = const Duration(milliseconds: 100),
}) async {
  final program = joinPath(folder, 'setup.exe');
  final held = system.holdForReading(program);
  var started = false;
  try {
    final hash = Sha256().newHashSink();
    var got = 0;
    while (got <= size) {
      final chunk = held.read(1 << 20);
      if (chunk.isEmpty) break;
      got += chunk.length;
      hash.add(chunk);
      await Future<void>.delayed(Duration.zero);
    }
    hash.close();
    if (got != size || hexOf((await hash.hash()).bytes) != sha256) throw const SetupChanged();
    if (!wanted()) return null;
    final line = [
      '"$program"',
      for (final a in [
        '/VERYSILENT',
        '/SUPPRESSMSGBOXES',
        '/NORESTART',
        '/NOTEDUPDATE=$folder',
        '/NOTEDPID=${system.processId}',
      ])
        quoteArgument(a),
    ].join(' ');
    final setup = RunningSetup(system.start(program, line, folder), held, poll);
    started = true;
    return setup;
  } finally {
    if (!started) held.release();
  }
}
