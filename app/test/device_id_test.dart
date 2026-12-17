// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildAppNotebook;
import 'package:noted/src/device_storage.dart';
import 'package:noted/src/notebook.dart' show defaultBindersFile;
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

  test('the web check is the first line of the default file lookup (Platform.pathSeparator throws on web)', () {
    final text = File('lib/src/device_id.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final body = text.substring(text.indexOf('File? defaultDeviceIdFile('));
    final first = body.substring(body.indexOf('}) {') + 4).trimLeft().split('\n').first.trim();
    expect(first, 'if (kIsWeb) return null;');
  });

  test('on Android the id file is in the no_backup folder beside cache; a cache folder of another shape gives no file (an in-memory id)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      resetDeviceStorage();
    });
    final sep = Platform.pathSeparator;
    await initDeviceStorage(cache: () async => Directory('${root.path}${sep}pkg${sep}cache'), documents: () async => root, support: () async => root);
    final f = defaultDeviceIdFile(dataFolder: root)!;
    expect(f.path, '${root.path}${sep}pkg${sep}no_backup$sep$deviceIdFileName');
    await initDeviceStorage(cache: () async => Directory('${root.path}${sep}pkg${sep}elsewhere'), documents: () async => root, support: () async => root);
    expect(defaultDeviceIdFile(dataFolder: root), isNull);
  });

  test('codex round 2: a test factory without bindersFile never reads or writes the installed app\'s id file', () {
    final installed = defaultDeviceIdFile(dataFolder: defaultBindersFile().absolute.parent);
    final existed = installed?.existsSync() ?? false;
    final before = existed ? installed!.readAsBytesSync() : null;
    final nb = buildAppNotebook();
    try {
      final id = nb.inboxDevice;
      expect(id, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(installed?.existsSync() ?? false, existed, reason: 'no id file was made in the installed profile');
      if (existed) expect(installed!.readAsBytesSync(), before, reason: 'the installed id is untouched');
    } finally {
      nb.aiAccess?.dispose();
      nb.dispose();
      if (!existed && installed != null && installed.existsSync()) installed.deleteSync();
    }
  });
}
