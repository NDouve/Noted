// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/device_id.dart';

import 'support/notebook_folder.dart';

// The per-install id (design 2026-12-16-01-t4-binder-inbox, revisions 8 and 9):
// made once, kept in a file of its own, new when the file came from another
// machine or folder, in memory when the file can't be used, never a host name.

void main() {
  late Directory root;
  late File file;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_device_id');
    file = File('${root.path}${Platform.pathSeparator}$deviceIdFileName');
  });
  tearDown(() => deleteTestFolder(root));

  test('an id is 16 hex digits, made once and read back', () {
    final a = loadDeviceId(file);
    expect(a.id, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(a.persisted, isTrue);
    expect(loadDeviceId(file).id, a.id);
    expect(newDeviceId(), isNot(newDeviceId()));
  });

  test('a restored file with a different fingerprint gets a new id before anything else, and the new fingerprint is kept', () {
    final fp1 = deviceFingerprint('host', '/data/a');
    final fp2 = deviceFingerprint('host', '/data/b');
    expect(fp1, isNot(fp2));
    final first = loadDeviceId(file, fingerprint: fp1);
    final restored = file.readAsBytesSync();
    // Two notebooks start from one restored file: the second sees another fingerprint.
    final second = loadDeviceId(file, fingerprint: fp2);
    expect(second.id, isNot(first.id));
    expect(second.persisted, isTrue);
    expect(loadDeviceId(file, fingerprint: fp2).id, second.id);
    // The restored copy again, with the first fingerprint: its own id returns only if the file does.
    file.writeAsBytesSync(restored);
    expect(loadDeviceId(file, fingerprint: fp1).id, first.id);
  });

  test('an unreadable file gives an in-memory id and the file is never written over', () {
    file.writeAsStringSync('{ not json');
    final before = file.readAsBytesSync();
    final a = loadDeviceId(file, fingerprint: 'x');
    expect(a.persisted, isFalse);
    expect(a.id, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(file.readAsBytesSync(), before);
    file.writeAsStringSync('{"format":1,"id":"not hex"}');
    expect(loadDeviceId(file).persisted, isFalse);
  });

  test('an unwritable place gives an in-memory id', () {
    // The parent is a file, so the id file can't be made.
    final blocker = File('${root.path}${Platform.pathSeparator}blocker')..writeAsStringSync('x');
    final a = loadDeviceId(File('${blocker.path}${Platform.pathSeparator}$deviceIdFileName'));
    expect(a.persisted, isFalse);
    expect(a.id, matches(RegExp(r'^[0-9a-f]{16}$')));
  });

  test('the Android backup rules exclude the id file (auto-backup, cloud backup and device transfer)', () {
    for (final name in ['backup_rules.xml', 'data_extraction_rules.xml']) {
      final text = File('android/app/src/main/res/xml/$name').readAsStringSync();
      expect(text, contains('device-id'), reason: name);
    }
    final rules = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();
    expect(RegExp('device-id').allMatches(rules).length, greaterThanOrEqualTo(2), reason: 'cloud-backup and device-transfer both');
  });
}
