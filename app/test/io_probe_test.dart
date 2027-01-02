// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The probes for a slow disk and for Windows' rule on open files (io_probe.dart):
// off unless asked for, and refusing what Windows refuses.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/drop_verified.dart' show debugDeleteSharingAsWindows;

import 'support/io_probe.dart';
import 'support/io_trace.dart';
import 'support/user_move.dart';

void main() {
  late Directory dir;
  late File page;

  // The probe of [environment] for this test.
  void use(Map<String, String> environment) {
    final (rules, files) = (ioRules, IOOverrides.current);
    addTearDown(() {
      ioRules = rules;
      IOOverrides.global = files;
    });
    ioRules = ioProbeOf(environment);
    IOOverrides.global = ProbeIoOverrides();
  }

  int? refusal(void Function() step) {
    try {
      step();
      return null;
    } on FileSystemException catch (e) {
      return e.osError?.errorCode;
    }
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_probe');
    page = File('${dir.path}/pages/p.canvas')
      ..createSync(recursive: true)
      ..writeAsStringSync('old');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('no probe unless a variable asks for one', () {
    expect(ioProbeOf(const {}), isNull);
    expect(ioProbeOf(const {'NOTED_IO_HOLD': '5'})!.refuses, isTrue);
    expect(ioProbeOf(const {'NOTED_IO_SLOW': '5'})!.refuses, isFalse);
  });

  test('a file being read is not deleted or renamed, nor its folder; it can be written over', () async {
    use(const {'NOTED_IO_HOLD': '150'});
    final other = File('${dir.path}/other.canvas')..writeAsStringSync('new');
    final read = File(page.path).readAsString();
    expect(refusal(() => File(page.path).deleteSync()), 32);
    expect(refusal(() => File(page.path).renameSync('${dir.path}/moved.canvas')), 32);
    expect(refusal(() => File(other.path).renameSync(page.path)), 5);
    expect(refusal(() => Directory(page.parent.path).renameSync('${dir.path}/away')), 5);
    expect(refusal(() => Directory(page.parent.path).deleteSync(recursive: true)), 32);
    expect(refusal(() => File(page.path).writeAsStringSync('over')), isNull);
    await read;
    expect(refusal(() => File(page.path).deleteSync()), isNull);
  });

  test('NOTED_IO_SHARE: another process has the file of the n-th step that Noted tries again', () async {
    for (final (asked, refused) in [('1', 3), ('2:1', 1), ('3', 0)]) {
      page.writeAsStringSync('old');
      use({'NOTED_IO_SHARE': asked});
      final probe = (ioRules! as IoProbe)..sharingAsWindows();
      addTearDown(() => debugSharingAsWindows = debugDeleteSharingAsWindows = null);
      final next = File('${dir.path}/pages/next.tmp')..writeAsStringSync('new');
      final r = await replaceIfUnchanged(next, page.path, utf8.encode('old'));
      expect((r.replaced, page.readAsStringSync()), (true, 'new'), reason: asked);
      expect(probe.refusals, refused, reason: asked);
      expect(refusal(() => File(page.path).renameSync(page.path)), isNull, reason: 'the test itself is not refused');
    }
  });

  test('userDelete waits for the read', () async {
    use(const {'NOTED_IO_HOLD': '150'});
    final clock = Stopwatch()..start();
    final read = File(page.path).readAsString();
    await userDelete(File(page.path));
    // By the time and not by the end of [read]: the file is free a moment before that is
    // told, and a try of the delete can fall in between.
    expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(145));
    expect(page.existsSync(), isFalse);
    expect(await read, 'old');
  });

  test('a slow disk: a step takes that much longer, and nothing is refused', () async {
    use(const {'NOTED_IO_SLOW': '100'});
    final clock = Stopwatch()..start();
    expect(await File(page.path).readAsString(), 'old');
    expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(95));
    // It may be gone before the read has begun.
    final read = File(page.path).readAsString().then<void>((_) {}, onError: (Object _) {});
    expect(refusal(() => File(page.path).deleteSync()), Platform.isWindows ? anything : isNull);
    await read;
  });
}
