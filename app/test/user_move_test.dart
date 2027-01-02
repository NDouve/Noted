// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A file moved, or another device's put over it, while it is being read, which
// Windows refuses until the read is over: a brief read is waited for, one that
// does not end fails and is named.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/io_trace.dart';
import 'support/lost_publish.dart';
import 'support/user_move.dart';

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
  late Directory dir;
  late File page;
  late String moved;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_busy');
    page = File('${dir.path}/p.canvas')..writeAsStringSync('old');
    moved = '${dir.path}/moved.canvas';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a file is moved once its read is over', () async {
    final io = _Reading();
    await IOOverrides.runWithIOOverrides(() async {
      final move = userMove(File(page.path), moved, windows: true);
      expect(io.refused, 1);
      io.reading = false;
      await move;
    }, io);
    expect(File(moved).readAsStringSync(), 'old');
    expect(page.existsSync(), isFalse);
  });

  test('a file that stays open is not moved: it fails after 2 s, and names the read', () async {
    final trace = IoTrace.instance;
    final read = trace.begin('read', page.path);
    addTearDown(() => trace.end(read));
    final io = _Reading();
    final clock = Stopwatch()..start();
    await IOOverrides.runWithIOOverrides(
      () => expectLater(
        userMove(File(page.path), moved, windows: true),
        throwsA(
          isA<TestFailure>().having(
            (e) => e.message,
            'message',
            allOf(contains('Access is denied'), matches(RegExp(r'OPEN: .* read .*/p\.canvas \(not finished\)'))),
          ),
        ),
      ),
      io,
    );
    expect(clock.elapsed, greaterThan(const Duration(seconds: 2)));
    expect(clock.elapsed, lessThan(const Duration(seconds: 10)));
    expect(io.refused, greaterThan(1));
    expect(trace.muted, isFalse);
  });

  test('other than on Windows a refusal is told at once', () async {
    final io = _Reading();
    await IOOverrides.runWithIOOverrides(
      () => expectLater(userMove(File(page.path), moved, windows: false), throwsA(isA<PathAccessException>())),
      io,
    );
    expect(io.refused, 1);
  });

  test('theirs is put over a page once its read is over', () async {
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
}
