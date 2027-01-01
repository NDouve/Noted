// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ffi';
import 'dart:io';

import 'package:noted_core/noted_core_read.dart' show binderFileName;
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show stubTargetName;

/// The data folder can't be used, for a reason the person who starts the server
/// can act on. The text holds no stored value.
final class DataFolderProblem implements Exception {
  const DataFolderProblem(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The connector's own folder, held by one process at a time: every file the
/// connector writes is directly in it, or in the copies of [CacheFolder].
///
/// On macOS and Linux the folder is 0700 and its files 0600, made so and checked at
/// the start. `dart:io` can neither set nor read a Windows ACL, so there the
/// folder's inherited rights apply.
final class DataFolder {
  DataFolder._(this.path, this._lock, this._key);

  /// Opens [path] and holds its lock until [close]. The folder must hold a store,
  /// or with [create] be new or empty; it may not be a binder folder, lie in one,
  /// or lie in [binders], where all binder folders are.
  ///
  /// Nothing is made before all of that is known, the lock included, and it is
  /// looked at once more under the lock. Where there is no lock yet, [checkStore]
  /// gets the store's files too and throws for one that will be refused.
  factory DataFolder.open(String path, {bool create = false, String? binders, void Function(List<int>? Function(String name) read)? checkStore}) {
    if (_posix) _umask(0x3f); // 0077
    final folder = Directory(path).absolute;
    if (!_check(folder.path, create: create, binders: binders)) {
      folder.createSync(recursive: true);
    }
    final real = folder.resolveSymbolicLinksSync();
    if (!create && checkStore != null && !File('$real/$lockName').existsSync()) {
      checkStore((name) {
        final file = File('$real/$name');
        return file.existsSync() ? file.readAsBytesSync() : null;
      });
    }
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
    final opened = DataFolder._(real, file, real);
    try {
      _check(real, create: create, binders: binders, held: true);
    } on Object {
      opened.close();
      rethrow;
    }
    return opened;
  }

  static const String lockName = 'connector.lock';

  /// Whether the lock of the data folder [path], which another holder has, is refused
  /// here. On some network disks a lock holds nobody back, and then two servers could
  /// write one folder.
  ///
  /// Asked in the process that holds it on Windows, where a lock belongs to a handle;
  /// on macOS and Linux only ever in another one. Where there is no lock file, none
  /// is made and the answer is no.
  static bool isLockRefused(String path) {
    if (!File('$path/$lockName').existsSync()) return false;
    final RandomAccessFile file;
    try {
      file = File('$path/$lockName').openSync(mode: FileMode.append);
    } on FileSystemException {
      return true;
    }
    try {
      file.lockSync(FileLock.exclusive);
      return false;
    } on FileSystemException {
      return true;
    } finally {
      file.closeSync();
    }
  }

  /// The one folder in it, of [CacheFolder].
  static const String cacheName = 'cache';

  /// The file that says a folder holds a store.
  static const String storeName = 'state.v1.jsonl';

  /// What an `init` that a full disk ended leaves beside it.
  static const String storeStartName = 'heads.v1.jsonl';
  static const String _inUse = 'The data folder is in use, or it can\'t be locked. Stop the other noted_connector first.';
  static final Set<String> _held = {};
  static final bool _posix = Platform.isLinux || Platform.isMacOS;

  final String path;
  final RandomAccessFile _lock;
  final String _key;

  /// The file [name]; none once the folder is closed, so whatever still runs then
  /// can't touch it.
  File file(String name) => _closed ? throw const FileSystemException('The data folder is closed.') : File('$path/$name');

  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    _held.remove(_key);
    _lock.closeSync();
  }

  // Whether the folder is there; throws when it isn't one to use. Only reads.
  static bool _check(String path, {required bool create, required String? binders, bool held = false}) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      if (!create) throw const DataFolderProblem('There is no data folder there. Run "noted_connector init" first.');
      var above = Directory(path).parent;
      while (!above.existsSync() && above.path != above.parent.path) {
        above = above.parent;
      }
      _checkPlace(above.resolveSymbolicLinksSync(), binders);
      return false;
    }
    if (type != FileSystemEntityType.directory) {
      throw const DataFolderProblem('The data folder is a link or a file. Give the folder itself.');
    }
    final real = Directory(path).resolveSymbolicLinksSync();
    if (!held && _held.contains(real)) throw const DataFolderProblem(_inUse);
    final names = _namesIn(real);
    // As Journal.isThere, with nothing opened.
    if (names.contains(storeName) || names.contains(storeStartName) && FileStat.statSync('$real/$storeStartName').size > 0) {
      if (create) {
        throw const DataFolderProblem('There is a store in this folder already. "noted_connector replace-owner" gives it a new owner key.');
      }
    } else if (!create) {
      throw const DataFolderProblem('There is no store in this folder. Run "noted_connector init" first.');
    }
    _checkPlace(real, binders);
    if (create && names.any((n) => n != lockName && n != storeStartName)) {
      throw const DataFolderProblem('There is something else in this folder. Give "noted_connector init" a new or an empty folder.');
    }
    _checkEntries(real);
    return true;
  }

  static List<String> _namesIn(String folder) => [
    for (final e in Directory(folder).listSync(followLinks: false)) e.path.split(Platform.pathSeparator).last,
  ];

  // Binder folders may be synced, and Noted takes what is in one for its own.
  static void _checkPlace(String real, String? binders) {
    var at = Directory(real);
    while (true) {
      if (binders != null && FileSystemEntity.identicalSync(at.path, binders)) {
        throw const DataFolderProblem('The data folder is in the binder folder, which may be synced. Keep it somewhere else.');
      }
      List<String> names;
      try {
        names = _namesIn(at.path);
      } on FileSystemException {
        if (at.path == real) rethrow;
        // A folder above that this account can't list may still be a binder: its
        // binder file, or the stub of one only in the cloud, is asked for by name.
        // Such a folder that holds only pages, with no binder file, isn't noticed.
        names = [
          for (final n in const [binderFileName, '.$binderFileName.icloud'])
            if (FileSystemEntity.typeSync('${at.path}/$n', followLinks: false) != FileSystemEntityType.notFound) n,
        ];
      }
      if (names.map((n) => stubTargetName(n) ?? n).any((n) => n == binderFileName || n.endsWith('.canvas'))) {
        throw const DataFolderProblem('The data folder is a binder, or lies in one. Keep it somewhere else.');
      }
      final above = at.parent;
      if (above.path == at.path) return;
      at = above;
    }
  }

  // Every entry but the copies' folder a file, none a link, for the owner only.
  static void _checkEntries(String real) {
    void private(String path, String what) {
      if (_posix && FileStat.statSync(path).mode & 0x3f != 0) {
        throw DataFolderProblem('Others can open the $what. Allow only its owner (chmod 700 for the folder, 600 for its files).');
      }
    }

    private(real, 'data folder');
    for (final e in Directory(real).listSync(followLinks: false)) {
      final name = e.path.split(Platform.pathSeparator).last;
      final type = FileSystemEntity.typeSync(e.path, followLinks: false);
      if (name == cacheName && type == FileSystemEntityType.directory) {
        private(e.path, 'folder "$name" in the data folder');
        continue;
      }
      if (type != FileSystemEntityType.file) {
        throw DataFolderProblem('"$name" in the data folder isn\'t a file. Only the connector\'s files belong there.');
      }
      private(e.path, 'file "$name" in the data folder');
    }
  }

  // dart:io has no mode for a new file; with this mask every file of the process
  // is made for its owner only. `mode_t` fits the 32 bits on both systems.
  static int _umask(int mask) => DynamicLibrary.process().lookupFunction<Uint32 Function(Uint32), int Function(int)>('umask')(mask);
}

/// The file operations of the journal and the access log, each one synchronous
/// step. A test puts a full disk or a stop in one of them.
class StoreFiles {
  StoreFiles(this.folder);

  final DataFolder folder;

  /// Whether the server is stopping: from then on every write is refused.
  bool get isStopping => _stopping;
  bool _stopping = false;

  void stopWriting() => _stopping = true;

  void _write() {
    if (_stopping) throw const FileSystemException('The server is stopping.');
  }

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
    _write();
    folder.file(name).createSync(exclusive: true);
    append(name, bytes);
  }

  /// Adds [bytes] at the end of [name] and flushes them. The file is opened by
  /// name each time, so one that was replaced is never written unseen.
  void append(String name, List<int> bytes) {
    _write();
    final f = folder.file(name).openSync(mode: FileMode.append);
    try {
      f.writeFromSync(bytes);
      f.flushSync();
    } finally {
      f.closeSync();
    }
  }

  /// Puts [from] in the place of [to] in one step.
  void replace(String from, String to) {
    _write();
    folder.file(from).renameSync(folder.file(to).path);
  }

  /// Removes a temporary file this package made.
  void dropTemporary(String name) {
    if (!name.endsWith('.new')) throw ArgumentError.value(name);
    _write();
    if (exists(name)) folder.file(name).deleteSync();
  }
}

/// Where the copies of a cloud's folders are: `cache` in the data folder. Each copy
/// has a numbered folder below the key of what it copies, with its files (`work`)
/// and what the pull keeps about them (`state`). A key has a second copy while a new one
/// is on its way to take the place of a damaged one. This makes and removes folders
/// only, and goes through no link.
final class CacheFolder {
  CacheFolder(this._files);

  final StoreFiles _files;

  static final RegExp _key = RegExp(r'^[0-9a-f]{64}$'), _number = RegExp(r'^[1-9][0-9]{0,8}$');

  // An empty folder in a copy's, as long as that isn't whole and another one is used.
  static const String _beside = 'beside';

  // One beside a key's copies, while Microsoft refuses to list what they copy.
  static const String _refused = 'refused';

  String get _root => _files.folder.file(DataFolder.cacheName).path;
  String _at(String key, int number) => '$_root/$key/$number';

  /// The numbers of the copies there are, ascending, by key. What isn't a copy's
  /// folder is left out.
  Map<String, List<int>> copies() => {
    for (final key in _foldersIn(_root))
      if (_key.hasMatch(key))
        key: [
          for (final n in _foldersIn('$_root/$key'))
            if (_number.hasMatch(n)) int.parse(n),
        ]..sort(),
  };

  ({Directory work, Directory state}) folders(String key, int number) =>
      (work: Directory('${_at(key, number)}/work'), state: Directory('${_at(key, number)}/state'));

  /// Whether the folders of a copy are there, and none of them is a link.
  bool isThere(String key, int number) =>
      [_root, '$_root/$key', _at(key, number), '${_at(key, number)}/work', '${_at(key, number)}/state'].every(_isFolder);

  /// Makes the empty folders of a new copy. One that is [isBeside] another says so from
  /// its first moment, until [settle].
  void make(String key, int number, {bool isBeside = false}) {
    _files._write();
    final at = _at(key, number);
    _makeFolders([_root, '$_root/$key', at, if (isBeside) '$at/$_beside', '$at/work', '$at/state']);
  }

  static void _makeFolders(List<String> paths) {
    for (final path in paths) {
      if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) Directory(path).createSync();
      if (!_isFolder(path)) throw FileSystemException('Not a folder', path);
    }
  }

  /// Whether a copy was made beside another and isn't to be used in its place yet.
  bool isBeside(String key, int number) =>
      FileSystemEntity.typeSync('${_at(key, number)}/$_beside', followLinks: false) != FileSystemEntityType.notFound;

  /// Has a copy made beside another be used from now on, also after a restart.
  void settle(String key, int number) {
    _files._write();
    if (!isThere(key, number)) throw FileSystemException('Not a folder', _at(key, number));
    Directory('${_at(key, number)}/$_beside').deleteSync();
  }

  /// Whether [setRefused] said so last.
  bool isRefused(String key) =>
      FileSystemEntity.typeSync('$_root/$key/$_refused', followLinks: false) != FileSystemEntityType.notFound;

  /// Keeps beside the copies of [key], over a restart, whether Microsoft refuses to list
  /// their folder. A copy needn't be there.
  void setRefused(String key, bool isRefused) {
    if (this.isRefused(key) == isRefused) return;
    _files._write();
    final mark = '$_root/$key/$_refused';
    if (isRefused) {
      _makeFolders([_root, '$_root/$key', mark]);
    } else {
      if (![_root, '$_root/$key'].every(_isFolder)) throw FileSystemException('Not a folder', '$_root/$key');
      Directory(mark).deleteSync();
    }
  }

  /// Removes the empty folders of a copy, and its key's when that is empty then.
  /// Whether nothing of the copy is left.
  bool dropEmpty(String key, int number) {
    _files._write();
    final at = _at(key, number), above = [_root, '$_root/$key'];
    for (final path in ['$at/work', '$at/state', '$at/$_beside', at, '$_root/$key']) {
      final isReached = above.every(_isFolder) && (path.length <= at.length || _isFolder(at));
      if (isReached && _isFolder(path) && Directory(path).listSync(followLinks: false).isEmpty) Directory(path).deleteSync();
    }
    return FileSystemEntity.typeSync(at, followLinks: false) == FileSystemEntityType.notFound;
  }

  static bool _isFolder(String path) => FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.directory;

  static List<String> _foldersIn(String path) => [
    if (_isFolder(path))
      for (final e in Directory(path).listSync(followLinks: false))
        if (e is Directory) e.path.split(Platform.pathSeparator).last,
  ];
}
