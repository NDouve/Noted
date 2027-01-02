// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/io_trace.dart';
import 'support/lost_publish.dart';
import 'support/real_io.dart';

/// An operation that fails [times] times with [code], on a clock that only
/// moves when the helper waits.
class _Held {
  _Held(this.code, {this.times = 1000000});

  final int code;
  final int times;
  int attempts = 0;
  DateTime time = DateTime(2000);

  Future<String> read() async {
    if (++attempts <= times) {
      throw FileSystemException(
        'Cannot open file',
        'a.txt',
        OSError('held', code),
      );
    }
    return 'text';
  }

  Future<String> run({bool windows = true, String? path}) => retryWhileHeld(
    read,
    windows: windows,
    path: path,
    now: () => time,
    wait: (d) async => time = time.add(d),
  );
}

Matcher _fails(int code, [String message = 'Cannot open file']) => throwsA(
  isA<FileSystemException>()
      .having((e) => e.osError?.errorCode, 'code', code)
      .having((e) => e.path, 'path', 'a.txt')
      .having((e) => e.message, 'message', message),
);

// The reads that run beside the app's writes try again for those writes only.

// Files whose synchronous rename is refused as long as [reading] holds.
base class _Reading extends IOOverrides {
  bool reading = true;
  int refused = 0;

  @override
  File createFile(String path) => _ReadFile(super.createFile(path), this);
}

class _ReadFile extends TracingFile {
  _ReadFile(File real, this._of) : super(real, IoTrace());
  final _Reading _of;

  @override
  File renameSync(String newPath) {
    if (!_of.reading) return super.renameSync(newPath);
    _of.refused++;
    throw PathAccessException(newPath, const OSError('Access is denied', 5), 'Cannot rename file');
  }
}

void main() {
  for (final code in [5, 32, 33]) {
    test('a file held with errno $code is read once it is free', () async {
      final h = _Held(code, times: 3);
      expect(await h.run(), 'text');
      expect(h.attempts, 4);
    });
  }

  test(
    'a file that stays held fails after the limit, with path and attempts',
    () async {
      final h = _Held(32);
      await expectLater(
        h.run(),
        _fails(32, 'Cannot open file (still held after 202 attempts)'),
      );
      expect(
        h.time.difference(DateTime(2000)),
        const Duration(milliseconds: 5025),
      );
    },
  );

  for (final code in [2, 3, 145]) {
    test('errno $code is thrown at once', () async {
      final h = _Held(code);
      await expectLater(h.run(), _fails(code));
      expect(h.attempts, 1);
    });
  }

  test('giving up keeps the type of the error', () async {
    var time = DateTime(2000);
    await expectLater(
      retryWhileHeld<void>(
        () async => throw const PathAccessException(
          'a.txt',
          OSError('held', 5),
          'Cannot open file',
        ),
        windows: true,
        now: () => time,
        wait: (d) async => time = time.add(d),
      ),
      throwsA(
        isA<PathAccessException>().having(
          (e) => e.message,
          'message',
          'Cannot open file (still held after 202 attempts)',
        ),
      ),
    );
  });

  test('nothing is retried off Windows', () async {
    final h = _Held(32);
    await expectLater(h.run(windows: false), _fails(32));
    expect(h.attempts, 1);
  });

  group('on real files', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('noted_busy'));
    tearDown(() => deleteFolderWhenFree(dir));

    test('text, bytes and JSON are the file as it is', () async {
      final f = File('${dir.path}/a.json')..writeAsStringSync('{"a":1}');
      expect(await readStringWhenFree(f), '{"a":1}');
      expect(await readBytesWhenFree(f), utf8.encode('{"a":1}'));
      expect(await readJsonWhenFree(f), {'a': 1});
    });

    test('a missing file and wrong content are not hidden', () async {
      await expectLater(
        readStringWhenFree(File('${dir.path}/none')),
        throwsA(isA<PathNotFoundException>()),
      );
      final f = File('${dir.path}/b.json')..writeAsStringSync('{');
      await expectLater(readJsonWhenFree(f), throwsFormatException);
    });

    test(
      'a folder is deleted with what is in it, and a gone one is left',
      () async {
        final sub = Directory('${dir.path}/sub')..createSync();
        File('${sub.path}/a').writeAsStringSync('x');
        await deleteFolderWhenFree(sub);
        expect(sub.existsSync(), isFalse);
        await deleteFolderWhenFree(sub);
      },
    );
  });

  group('reads beside the app\'s writes', _readsBesideWrites);
}

// The reads that run beside the app's writes try again for those writes only.
void _readsBesideWrites() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('noted_busy_retry'));
  tearDown(() => deleteTestFolder(root));

  const inUse = PathAccessException('f', OSError('in use', 32));
  const denied = PathAccessException('f', OSError('denied', 5));
  const missing = PathNotFoundException('f', OSError('missing', 2));

  test('theirs is put over a page once its read is over', () async {
    final page = File('${root.path}/p.canvas')..writeAsStringSync('old');
    final io = _Reading();
    await IOOverrides.runWithIOOverrides(() async {
      final put = putTheirsWhenFree(page.path, 'theirs', windows: true);
      expect(io.refused, 1);
      expect(page.readAsStringSync(), 'old');
      io.reading = false;
      await put;
    }, io);
    expect(page.readAsStringSync(), 'theirs');
  });

  // A read that throws [first] once, and gives its number of tries after that.
  (int Function(), int Function()) failing(Object first) {
    var tries = 0;
    return (() => ++tries == 1 ? throw first : tries, () => tries);
  }

  test('a file in use is read again', () {
    expect(readInUse(failing(inUse).$1), 2);
    expect(readNow(failing(inUse).$1), 2);
  }, skip: Platform.isWindows ? false : 'sharing violations are of Windows');

  test(
    'a refusal of another kind, or what the text is, is not tried again',
    () {
      for (final e in [denied, const FormatException('not JSON')]) {
        for (final read in [readInUse<int>, readNow<int>]) {
          final (run, tries) = failing(e);
          expect(() => read(run), throwsA(same(e)));
          expect(tries(), 1);
        }
      }
    },
  );

  test('a missing file is null for a poll, and an error for a file that is never missing', () {
    expect(readNow(failing(missing).$1), isNull);
    expect(() => readInUse(failing(missing).$1), throwsA(same(missing)));
  });

  test('a read of the binder list waits for a rename over it that is under way', () async {
    final file = File('${root.path}${Platform.pathSeparator}binders.json')..writeAsStringSync('0');
    final tmp = File('${file.path}.tmp');
    for (var i = 1; i <= 1000; i++) {
      tmp.writeAsStringSync('$i');
      final renamed = tmp.rename(file.path);
      expect(savedText(file), '$i');
      await renamed;
    }
  });

  test('a file set aside while it is replaced is waited for, and its text is given as it is', () async {
    final file = File('${root.path}${Platform.pathSeparator}page.canvas');
    final text = textWhenThere(file);
    await pumpEventQueue();
    file.writeAsStringSync('the new text');
    expect(await text, 'the new text');
  });

  test('textIfThere: null for a file that went after it was listed, and one that is held is waited for', () {
    final dir = Directory.systemTemp.createTempSync('noted-text-there');
    addTearDown(() => dir.deleteSync(recursive: true));
    File at(String name) => File('${dir.path}/$name');
    at('a').writeAsStringSync('stays');
    at('b').writeAsStringSync('goes');
    final listed = [for (final f in dir.listSync()) f.path]..sort();
    at('b').deleteSync();
    expect([for (final p in listed) textIfThere(File(p))], ['stays', null]);
    final held = _HeldFor(at('a'), 2);
    expect(textIfThere(held, windows: true), 'stays');
    expect(held.left, 0, reason: 'it was tried again');
    expect(() => textIfThere(_HeldFor(at('a'), 1), windows: false), throwsA(isA<FileSystemException>()));
  });

  test('textNow: a file moved aside for a moment is empty, not an error', () async {
    final dir = Directory.systemTemp.createTempSync('noted-text-now');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/page.canvas')..writeAsStringSync('words');
    final aside = file.renameSync('${dir.path}/aside');
    expect(textNow(file), '');
    aside.renameSync(file.path);
    expect(textNow(file), 'words');
  });
}

/// A file that another process holds for the first [left] reads.
class _HeldFor extends TracingFile {
  _HeldFor(File real, this.left) : super(real, IoTrace());
  int left;

  @override
  String readAsStringSync({Encoding encoding = utf8}) {
    if (left == 0) return super.readAsStringSync(encoding: encoding);
    left--;
    throw FileSystemException('in use', path, const OSError('in use', 32));
  }
}
