// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

/// A page file another program holds: it is there, and its content can't be read.
class UnreadableFile implements File {
  UnreadableFile(this._f);
  final File _f;

  @override
  String get path => _f.path;
  @override
  File get absolute => _f.absolute;
  @override
  Directory get parent => _f.parent;
  @override
  FileStat statSync() => _f.statSync();
  @override
  Uint8List readAsBytesSync() => throw FileSystemException('held', path, const OSError('', 32));
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}
