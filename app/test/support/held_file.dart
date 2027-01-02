// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'same_path.dart';

/// Runs [op] with every read of the file at [path] failing while [fails] says so,
/// as when another program holds it on Windows (error 32).
Future<T> withHeldFile<T>(String path, bool Function() fails, Future<T> Function() op) => IOOverrides.runZoned(
  op,
  createFile: (p) {
    final real = Zone.root.run(() => File(p));
    return samePath(p, path) ? _HeldFile(real, fails) : real;
  },
);

class _HeldFile implements File {
  _HeldFile(this._real, this._fails);
  final File _real;
  final bool Function() _fails;

  void _check() {
    if (_fails()) throw FileSystemException('held', path, const OSError('sharing violation', 32));
  }

  @override
  String get path => _real.path;
  @override
  Directory get parent => _real.parent;
  // What every Windows call of the storage code makes its path with.
  @override
  File get absolute => _HeldFile(_real.absolute, _fails);
  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    _check();
    return _real.openSync(mode: mode);
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    _check();
    return _real.open(mode: mode);
  }

  @override
  Future<Uint8List> readAsBytes() async {
    _check();
    return _real.readAsBytes();
  }

  @override
  Uint8List readAsBytesSync() {
    _check();
    return _real.readAsBytesSync();
  }

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    _check();
    return _real.readAsString(encoding: encoding);
  }

  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    _check();
    return _real.readAsStringSync(encoding: encoding);
  }

  @override
  Future<int> length() => _real.length();
  @override
  Future<bool> exists() => _real.exists();
  @override
  bool existsSync() => _real.existsSync();
  @override
  Future<FileStat> stat() => _real.stat();
  @override
  FileStat statSync() => _real.statSync();
  @override
  Future<File> rename(String newPath) => _real.rename(newPath);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}
