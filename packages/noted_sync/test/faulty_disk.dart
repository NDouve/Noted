// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// A disk that refuses new folders or deletions, for what is done to files beside
/// the store's own. In use from [install] on.
final class FaultyDisk extends IOOverrides {
  void install() => IOOverrides.global = this;
  void remove() => IOOverrides.global = null;

  /// Whether there is no room for a new folder.
  bool isFull = false;

  /// Whether the file at a path can't be deleted.
  bool Function(String path)? keeps;

  /// Whether the file at a path can't be opened for writing.
  bool Function(String path)? isReadOnly;

  /// What is done when the file at a path is deleted, before it is; null for nothing.
  void Function()? Function(String path)? onDelete;

  /// What was refused, in order: `make` or `delete`, and the last name of the path.
  final List<String> refused = [];

  void _check(bool isRefused, String what, String path) {
    if (!isRefused) return;
    refused.add('$what ${path.split(RegExp(r'[/\\]')).last}');
    throw FileSystemException('Refused', path);
  }

  @override
  Directory createDirectory(String path) => isFull
      ? _Folder(super.createDirectory(path), this)
      : super.createDirectory(path);

  @override
  File createFile(String path) =>
      (keeps?.call(path) ?? false) ||
          (isReadOnly?.call(path) ?? false) ||
          onDelete?.call(path) != null
      ? _File(super.createFile(path), this)
      : super.createFile(path);
}

final class _Folder implements Directory {
  _Folder(this._to, this._disk);

  final Directory _to;
  final FaultyDisk _disk;

  @override
  String get path => _to.path;

  @override
  Directory get absolute => _to.absolute;

  @override
  Directory get parent => _to.parent;

  @override
  String resolveSymbolicLinksSync() => _to.resolveSymbolicLinksSync();

  @override
  void createSync({bool recursive = false}) {
    _disk._check(_disk.isFull && !_to.existsSync(), 'make', path);
    _to.createSync(recursive: recursive);
  }

  @override
  Future<Directory> create({bool recursive = false}) async {
    createSync();
    return this;
  }

  @override
  bool existsSync() => _to.existsSync();

  @override
  Future<bool> exists() => _to.exists();

  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => _to.listSync(recursive: recursive, followLinks: followLinks);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => _to.list(recursive: recursive, followLinks: followLinks);

  @override
  void deleteSync({bool recursive = false}) =>
      _to.deleteSync(recursive: recursive);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _to.delete(recursive: recursive);

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _File implements File {
  _File(this._to, this._disk);

  final File _to;
  final FaultyDisk _disk;

  @override
  String get path => _to.path;

  @override
  bool existsSync() => _to.existsSync();

  @override
  Future<bool> exists() => _to.exists();

  @override
  File get absolute => _to.absolute;

  @override
  Directory get parent => _to.parent;

  @override
  Future<int> length() => _to.length();

  @override
  int lengthSync() => _to.lengthSync();

  @override
  Future<FileStat> stat() => _to.stat();

  @override
  Future<Uint8List> readAsBytes() => _to.readAsBytes();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _to.readAsString(encoding: encoding);

  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      _to.openRead(start, end);

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    _disk._check(
      mode != FileMode.read && (_disk.isReadOnly?.call(path) ?? false),
      'open',
      path,
    );
    return _to.openSync(mode: mode);
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _to.open(mode: mode);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    _disk._check(_disk.keeps?.call(path) ?? false, 'delete', path);
    _disk.onDelete?.call(path)?.call();
    return _to.delete(recursive: recursive);
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
