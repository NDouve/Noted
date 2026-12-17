// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/src/inbox_reader.dart';
import 'package:noted_mcp/src/running_probe.dart';

// 0144: a file the server reads is checked against the running-lock file's
// identity (a hard link to it must not be opened and closed). The inbox reader
// reads through LockIdentity.

void main() {
  late Directory dir;
  late String lock;
  late String folder;
  late Binder binder;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_inbox_lock');
    lock = '${dir.path}/$aiRunningLockFileName';
    folder = '${dir.path}/binder';
    Directory(folder).createSync();
    binder = Binder.create(title: 'T', color: '#FF2E8B57');
    File('$folder/$binderFileName').writeAsStringSync(binder.write());
  });
  tearDown(() => dir.deleteSync(recursive: true));

  const entry = '## 2026-12-15T10:00:00Z · A\n\nfrom the lock file\n';

  test('a hard link named Inbox.md to the lock file is not read; an ordinary copy is (control)', () async {
    File(lock).writeAsStringSync('$inboxHeaderLine\n\n$entry');
    final r = Platform.isWindows
        ? await Process.run('fsutil', ['hardlink', 'create', '$folder/Inbox.md', lock])
        : await Process.run('ln', [lock, '$folder/Inbox.md']);
    if (r.exitCode != 0) {
      // Only Windows may lack the right to make a hard link (`fsutil`); on
      // Linux and macOS, where the lock matters, a failure is a failure.
      if (Platform.isWindows) {
        markTestSkipped('this machine cannot create hard links');
        return;
      }
      fail('ln failed: ${r.stderr}');
    }
    final id = await LockIdentity.forLockFile(lock);
    final linked = await readBinderInbox(folder, binder.id, id);
    expect(linked.entries, isEmpty, reason: 'the lock file is never opened');
    expect(linked.identified, isFalse);
    File('$folder/Inbox.md').deleteSync();
    File('$folder/Inbox.md').writeAsStringSync('$inboxHeaderLine\n\n$entry');
    final control = await readBinderInbox(folder, binder.id, id);
    expect(control.entries.map((e) => e.text), ['from the lock file']);
  });
}
