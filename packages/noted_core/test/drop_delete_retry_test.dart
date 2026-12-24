// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// dropVerified's delete while another process has the file open: tried again
// on a sharing violation only, each time after the whole check.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/drop_verified.dart';

/// A file whose delete asks [onDelete] first; its throw is the delete's.
class _HeldFile implements File {
  _HeldFile(this._f, this.onDelete);

  final File _f;
  final void Function(File file) onDelete;

  @override
  String get path => _f.path;

  @override
  File get absolute => _f.absolute;

  @override
  Uri get uri => _f.uri;

  @override
  Directory get parent => _f.parent;

  @override
  Future<bool> exists() => _f.exists();

  @override
  bool existsSync() => _f.existsSync();

  @override
  Future<FileStat> stat() => _f.stat();

  @override
  FileStat statSync() => _f.statSync();

  @override
  Future<int> length() => _f.length();

  @override
  int lengthSync() => _f.lengthSync();

  @override
  Stream<List<int>> openRead([int? start, int? end]) => _f.openRead(start, end);

  @override
  Future<Uint8List> readAsBytes() => _f.readAsBytes();

  @override
  Uint8List readAsBytesSync() => _f.readAsBytesSync();

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => _f.openSync(mode: mode);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) => _f.open(mode: mode);

  @override
  Future<File> rename(String newPath) => _f.rename(newPath);

  @override
  void deleteSync({bool recursive = false}) {
    onDelete(_f);
    _f.deleteSync();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_drop_retry');
    debugDeleteSharingAsWindows = true;
  });
  tearDown(() async {
    debugDeleteSharingAsWindows = null;
    await dir.delete(recursive: true);
  });

  List<String> names() => [for (final e in dir.listSync()) e.path.split(RegExp(r'[\\/]')).last]..sort();

  Never refuse(File f, [int code = 32]) => throw FileSystemException('held', f.path, OSError('held', code));

  /// Runs [op] with every dropped file's delete going through [onDelete].
  Future<T> held<T>(Future<T> Function() op, void Function(File file) onDelete) => IOOverrides.runZoned(
    op,
    createFile: (path) {
      final f = Zone.root.run(() => File(path));
      return path.endsWith(verifiedSuffix) ? _HeldFile(f, onDelete) : f;
    },
  );

  Future<DropResult> drop(void Function(File file) onDelete) {
    final aside = File('${dir.path}/a.bin')..writeAsBytesSync([1, 2, 3]);
    bool same(File f) => f.readAsBytesSync().join(',') == '1,2,3';
    return held(() => dropVerified(aside, '${dir.path}/a$verifiedSuffix', (f) async => same(f), same), onDelete);
  }

  test('a delete refused once is tried again: the file is gone', () async {
    var tries = 0;
    final r = await drop((f) {
      if (++tries == 1) refuse(f);
    });
    expect(r.kind, DropKind.deleted);
    expect(tries, 2);
    expect(names(), isEmpty);
  });

  test('a delete refused every time is given up: failed, the file kept', () async {
    var tries = 0;
    final r = await drop((f) {
      tries++;
      refuse(f);
    });
    expect(r.kind, DropKind.failed);
    expect(r.error, isA<FileSystemException>());
    expect(tries, 5);
    expect(names(), ['a$verifiedSuffix']);
  });

  test('a file changed between two tries is kept, never deleted', () async {
    var tries = 0;
    final r = await drop((f) {
      tries++;
      f.writeAsBytesSync([9, 9, 9]);
      refuse(f);
    });
    expect(r.kind, DropKind.keep);
    expect(tries, 1);
    expect(File(r.file!.path).readAsBytesSync(), [9, 9, 9]);
  });

  test('any other refusal is not tried again', () async {
    var tries = 0;
    final r = await drop((f) {
      tries++;
      refuse(f, 5);
    });
    expect(r.kind, DropKind.failed);
    expect(tries, 1);
  });

  test('BinderStore.removeTemps: a temp a sweep is still reading is removed, not left', () async {
    final store = BinderStore(dir);
    final original = Binder.create(id: 'aa11', title: 'Work', color: binderPalette.first);
    expect(await store.create(original), BinderCreated.created);
    final bytes = original.write().codeUnits;
    final temp = store.newTempFile()..writeAsBytesSync(bytes);
    final d = BinderDelta(
      binderId: original.id,
      kind: BinderDeltaKind.cover,
      apply: (b) => b,
      temps: [BinderTemp(temp.path, bytes, original.id)],
    );
    var tries = 0;
    final stayed = await held(() => store.removeTemps(d), (f) {
      if (++tries == 1) refuse(f);
    });
    expect(stayed, isEmpty);
    expect(tries, 2);
    expect(names(), [binderFileName]);
  });
}
