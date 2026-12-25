// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ffi';
import 'dart:io';

/// The data folder can't be used, for a reason the person who starts the server
/// can act on. The text holds no stored value.
final class DataFolderProblem implements Exception {
  const DataFolderProblem(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The connector's own folder, held by one process at a time: every file the
/// connector writes is directly in it.
///
/// On macOS and Linux the folder is 0700 and its files 0600, made so and checked at
/// the start. `dart:io` can neither set nor read a Windows ACL, so there the
/// folder's inherited rights apply.
final class DataFolder {
  DataFolder._(this.path, this._lock, this._key);

  /// Opens [path], which with [create] is made if it isn't there, and holds its
  /// lock until [close].
  factory DataFolder.open(String path, {bool create = false}) {
    if (_posix) _umask(0x3f); // 0077
    final folder = Directory(path).absolute;
    switch (FileSystemEntity.typeSync(folder.path, followLinks: false)) {
      case FileSystemEntityType.directory:
        break;
      case FileSystemEntityType.notFound when create:
        folder.createSync(recursive: true);
      case FileSystemEntityType.notFound:
        throw const DataFolderProblem('There is no data folder there. Run "noted_connector init" first.');
      default:
        throw const DataFolderProblem('The data folder is a link or a file. Give the folder itself.');
    }
    final real = folder.resolveSymbolicLinksSync();
    _checkEntries(real);
    // A lock of macOS and Linux doesn't exclude its own process.
    if (!_held.add(real)) throw const DataFolderProblem(_inUse);
    RandomAccessFile? file;
    try {
      // Opened once and never again: on macOS and Linux closing any other handle to
      // it would drop the lock.
      file = File('$real/$lockName').openSync(mode: FileMode.append);
      file.lockSync(FileLock.exclusive);
    } on FileSystemException {
      file?.closeSync();
      _held.remove(real);
      throw const DataFolderProblem(_inUse);
    }
    return DataFolder._(real, file, real);
  }

  static const String lockName = 'connector.lock';
  static const String _inUse = 'The data folder is in use, or it can\'t be locked. Stop the other noted_connector first.';
  static final Set<String> _held = {};
  static final bool _posix = Platform.isLinux || Platform.isMacOS;

  final String path;
  final RandomAccessFile _lock;
  final String _key;

  File file(String name) => File('$path/$name');

  void close() {
    if (_held.remove(_key)) _lock.closeSync();
  }

  // Every entry a file (no link, no folder), for the owner only.
  static void _checkEntries(String real) {
    void private(String path, String what) {
      if (_posix && FileStat.statSync(path).mode & 0x3f != 0) {
        throw DataFolderProblem('Others can open the $what. Allow only its owner (chmod 700 for the folder, 600 for its files).');
      }
    }

    private(real, 'data folder');
    for (final e in Directory(real).listSync(followLinks: false)) {
      final name = e.path.split(RegExp(r'[\\/]')).last;
      if (FileSystemEntity.typeSync(e.path, followLinks: false) != FileSystemEntityType.file) {
        throw DataFolderProblem('"$name" in the data folder isn\'t a file. Only the connector\'s files belong there.');
      }
      private(e.path, 'file "$name" in the data folder');
    }
  }

  // dart:io has no mode for a new file; with this mask every file of the process
  // is made for its owner only. `mode_t` fits the 32 bits on both systems.
  static int _umask(int mask) => DynamicLibrary.process().lookupFunction<Uint32 Function(Uint32), int Function(int)>('umask')(mask);
}

/// The file operations of the journal and the access log. A test puts a full
/// disk or a stop in one of them.
class StoreFiles {
  StoreFiles(this.folder);

  final DataFolder folder;

  /// Whether [name] is there. A link or a folder of that name is a problem.
  bool exists(String name) => switch (FileSystemEntity.typeSync(folder.file(name).path, followLinks: false)) {
    FileSystemEntityType.file => true,
    FileSystemEntityType.notFound => false,
    _ => throw DataFolderProblem('"$name" in the data folder isn\'t a file.'),
  };

  List<int> read(String name) => folder.file(name).readAsBytesSync();

  /// The length of [name] and its last [count] bytes.
  (int, List<int>) tail(String name, int count) {
    if (!exists(name)) throw FileSystemException('Missing', name);
    final f = folder.file(name).openSync();
    try {
      final length = f.lengthSync();
      f.setPositionSync(length > count ? length - count : 0);
      return (length, f.readSync(count));
    } finally {
      f.closeSync();
    }
  }

  /// Writes a new file and flushes it; fails if [name] is there.
  void create(String name, List<int> bytes) {
    folder.file(name).createSync(exclusive: true);
    append(name, bytes);
  }

  /// Adds [bytes] at the end of [name] and flushes them. The file is opened by
  /// name each time, so one that was replaced is never written unseen.
  void append(String name, List<int> bytes) {
    final f = folder.file(name).openSync(mode: FileMode.append);
    try {
      f.writeFromSync(bytes);
      f.flushSync();
    } finally {
      f.closeSync();
    }
  }

  /// Puts [from] in the place of [to] in one step.
  void replace(String from, String to) => folder.file(from).renameSync(folder.file(to).path);

  /// Removes a temporary file this package made.
  void dropTemporary(String name) {
    if (!name.endsWith('.new')) throw ArgumentError.value(name);
    if (exists(name)) folder.file(name).deleteSync();
  }
}
