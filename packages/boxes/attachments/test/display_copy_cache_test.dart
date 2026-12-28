// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The cached display copy of a picture: boxes with one picture write it at the same
// time, a write can stop half way, and what is in the cache then is never shown for
// the picture.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';

/// Lets the second write of a temporary file begin when the first one is done (its file
/// is open, and empty, before the first is renamed), and fail, half way, when [go] is
/// completed.
base class _TwoWrites extends IOOverrides {
  int writes = 0;
  final Completer<void> first = Completer<void>(), second = Completer<void>(), renamed = Completer<void>(), go = Completer<void>();

  /// Refuses every rename, as Windows does while the other box reads the file.
  bool refuse = false;

  @override
  File createFile(String path) => path.endsWith('.tmp') ? _Temp(super.createFile(path), this) : super.createFile(path);
}

class _Temp implements File {
  _Temp(this._f, this._of);
  final File _f;
  final _TwoWrites _of;

  @override
  Future<File> writeAsBytes(List<int> bytes, {FileMode mode = FileMode.write, bool flush = false}) async {
    if (_of.refuse) return _f.writeAsBytes(bytes, mode: mode, flush: flush);
    if (++_of.writes == 1) {
      await _f.writeAsBytes(bytes, mode: mode, flush: flush);
      _of.first.complete();
      await _of.second.future;
      return this;
    }
    await _of.first.future;
    final file = await _f.open(mode: mode);
    _of.second.complete();
    await _of.go.future;
    await file.writeFrom(bytes, 0, bytes.length ~/ 2);
    await file.close();
    throw const FileSystemException('Cannot write', '', OSError('No space left on device', 28));
  }

  @override
  Future<File> rename(String newPath) async {
    if (_of.refuse) throw FileSystemException('Cannot rename', newPath, const OSError('Access is denied', 5));
    final file = await _f.rename(newPath);
    if (!_of.renamed.isCompleted) _of.renamed.complete();
    return file;
  }

  @override
  String get path => _f.path;
  @override
  Future<bool> exists() => _f.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => _f.delete(recursive: recursive);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Counts the reads of the original.
class _Counted extends FakeStore {
  int reads = 0;

  @override
  Future<Uint8List?> read(String file) {
    reads++;
    return super.read(file);
  }
}

void main() {
  late _Counted store;
  final hash = contentHash(redPng);
  late File cache;

  AttachmentRef refTo(Uint8List bytes) {
    final hash = contentHash(bytes);
    return AttachmentRef(name: 'a.png', size: bytes.length, hash: hash, file: '$hash.png');
  }

  final ref = refTo(redPng);

  setUp(() {
    store = _Counted()..arrive('$hash.png', redPng);
    cache = displayCopyFile(store.cacheDirectory, hash);
  });
  tearDown(() => store.cacheDirectory.deleteSync(recursive: true));

  Future<void> whole(AttachmentRead read, String reason) async {
    expect(read.state, AttachmentState.ok, reason: reason);
    expect(await imageSize(read.bytes!), (4, 4), reason: reason);
  }

  List<String> inCache() => [for (final f in cache.parent.listSync()) f.uri.pathSegments.last]..sort();

  test('two boxes cache one picture, and the second write stops half way: every box gets the picture', () async {
    final io = _TwoWrites();
    await IOOverrides.runWithIOOverrides(() async {
      final two = [loadDisplayCopyChecked(ref, store), loadDisplayCopyChecked(ref, store)];
      await io.renamed.future;
      await whole(await loadDisplayCopyChecked(ref, store), 'a third box, while the second one writes');
      io.go.complete();
      for (final read in await Future.wait(two)) {
        await whole(read, 'the two boxes');
      }
    }, io);
    await whole(await loadDisplayCopyChecked(ref, store), 'later');
    expect(await imageSize(cache.readAsBytesSync()), (4, 4));
    expect(inCache(), [cache.uri.pathSegments.last], reason: 'nothing is left over');
  });

  test('a cached copy that is not whole is made again from the original, once', () async {
    await loadDisplayCopyChecked(ref, store);
    final good = cache.readAsBytesSync();
    for (final (name, bad) in <(String, List<int>)>[
      ('empty', const []),
      ('half', good.sublist(0, good.length ~/ 2)),
      ('without its last byte', good.sublist(0, good.length - 1)),
      ('zeros at its end', [...good.sublist(0, good.length ~/ 2), ...List.filled(good.length - good.length ~/ 2, 0)]),
      ('no picture', 'something else'.codeUnits),
    ]) {
      cache.writeAsBytesSync(bad);
      store.reads = 0;
      await whole(await loadDisplayCopyChecked(ref, store), name);
      expect(store.reads, 1, reason: name);
      expect(cache.readAsBytesSync(), good, reason: name);
      await whole(await loadDisplayCopyChecked(ref, store), '$name, the next load');
      expect(store.reads, 1, reason: '$name: the next load is from the cache');
    }
  });

  test('an original that does not decode gives no picture, with one read of it, whatever is cached', () async {
    final text = Uint8List.fromList('no picture'.codeUnits), broken = refTo(text);
    store.arrive(broken.file!, text);
    final copy = displayCopyFile(store.cacheDirectory, broken.hash);
    for (final cached in [false, true]) {
      if (cached) {
        copy.parent.createSync(recursive: true);
        copy.writeAsStringSync('half');
      }
      store.reads = 0;
      final read = await loadDisplayCopyChecked(broken, store);
      expect((read.state, read.bytes, store.reads), (AttachmentState.ok, null, 1), reason: 'cached: $cached');
    }
  });

  test('the cached copy can not be replaced: the box gets the picture, and no temporary file stays', () async {
    final io = _TwoWrites()..refuse = true;
    cache.parent.createSync(recursive: true);
    await IOOverrides.runWithIOOverrides(() async => whole(await loadDisplayCopyChecked(ref, store), 'refused'), io);
    expect(inCache(), isEmpty);
  });

  test('what a stopped write of this picture left goes at the next one, and only that', () async {
    cache.parent.createSync(recursive: true);
    final name = cache.uri.pathSegments.last;
    final other = '${contentHash([1])}-$displayCopyMaxSide.png.1-1.tmp';
    for (final left in ['$name.tmp', '$name.1700000000000000-3.tmp', other]) {
      File('${cache.parent.path}/$left').writeAsStringSync('half');
    }
    await whole(await loadDisplayCopyChecked(ref, store), 'made');
    expect(inCache(), [name, other]..sort());
  });
}
