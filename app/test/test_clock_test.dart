// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/src/storage/replace_if_unchanged.dart';

import 'support/real_io.dart';
import 'support/test_clock.dart';

void main() {
  // On Windows a file in use is tried again after 100, 200, 400 and 800 ms. The
  // clock waited for the work, and the work for the clock (hung_save_model_test,
  // seed 21, in CI).
  test('file work that waits for a file in use ends, with the clock waiting for it', () async {
    final dir = Directory.systemTemp.createTempSync('noted_test_clock');
    addTearDown(() {
      debugBeforeCompare = null;
      debugSharingAsWindows = null;
      dir.deleteSync(recursive: true);
    });
    final target = File('${dir.path}/a.txt')..writeAsStringSync('old');
    final tmp = File('${dir.path}/a.tmp')..writeAsStringSync('new');
    var refused = 0;
    debugSharingAsWindows = true;
    debugBeforeCompare = (path) {
      if (refused == 3) return;
      refused++;
      throw FileSystemException('in use', path, const OSError('in use', 32));
    };
    final clock = TestClock();
    var others = 0;
    await clock.run(() async {
      Timer(const Duration(seconds: 1), () {});
      Timer(const Duration(seconds: 5), () => others++);
      await clock.forward(const Duration(seconds: 2), () async {
        final r = await replaceIfUnchanged(tmp, target.path, utf8.encode('old'));
        expect(r.replaced, isTrue);
      });
    });
    expect(refused, 3);
    expect(target.readAsStringSync(), 'new');
    expect(others, 0, reason: 'the clock itself stood still');
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('work that waits for a timer of its own ends too, and later timers keep their order', () async {
    final clock = TestClock();
    final ended = <String>[];
    await clock.run(() async {
      Timer(const Duration(seconds: 1), () => ended.add('first'));
      Timer(const Duration(seconds: 5), () => ended.add('later'));
      await clock.forward(const Duration(seconds: 1), () async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        ended.add('work');
      });
    });
    expect(ended, ['first', 'work']);
    expect(clock.now, const Duration(milliseconds: 1200));
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('no time passes while a file in use is waited for', () async {
    final dir = Directory.systemTemp.createTempSync('noted_test_clock');
    addTearDown(() {
      debugBeforeCompare = null;
      debugSharingAsWindows = null;
      dir.deleteSync(recursive: true);
    });
    final target = File('${dir.path}/a.txt')..writeAsStringSync('old');
    final tmp = File('${dir.path}/a.tmp')..writeAsStringSync('new');
    var refused = 0;
    debugSharingAsWindows = true;
    debugBeforeCompare = (path) {
      if (refused == 3) return;
      refused++;
      throw FileSystemException('in use', path, const OSError('in use', 32));
    };
    final clock = TestClock();
    await clock.run(() async {
      var over = false, late = false;
      Timer(const Duration(seconds: 6), () => late = !over); // the limit of the work
      unawaited(replaceIfUnchanged(tmp, target.path, utf8.encode('old')).then((_) => over = true));
      var stepping = false;
      await realIoUntil(() {
        if (!stepping) {
          stepping = true;
          unawaited(clock.forward(const Duration(milliseconds: 200), () async {}).whenComplete(() => stepping = false));
        }
        return over;
      }, 'the file to be replaced');
      expect(late, isFalse);
    });
    expect(target.readAsStringSync(), 'new');
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('a timer of the same length that is not such a wait goes by the clock', () async {
    final clock = TestClock();
    var ended = false;
    final timer = clock.run(() => Timer(const Duration(milliseconds: 200), () => ended = true));
    expect(timer, isA<TestClockTimer>());
    await clock.forward(const Duration(milliseconds: 199), () async {});
    expect(ended, isFalse);
    await clock.forward(const Duration(milliseconds: 1), () async {});
    expect(ended, isTrue);
  });
}
