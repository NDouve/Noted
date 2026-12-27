// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A repair of older versions (0315) whose drive falls silent (0316) after its first
// answer: saves in other folders don't wait for it, and it is made once the drive
// answers.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/same_path.dart';
import 'support/versions_world.dart';

void main() {
  test('a save in another folder lands meanwhile, and the repair is made after the answer', () async {
    final d = VersionsDevice(versionsFolder());
    await d.start();
    final b = (await d.nb.createBinder(name: 'Work')).path;
    await d.newPage();
    final (page, box) = (d.page, d.box);
    final old = await d.save('OLD');
    await d.save('NEW');
    await d.newPage(binder: b); // on another drive, and open
    final (other, otherBox) = (d.page, d.box);
    await d.save('FIRST');
    void at(String p, String b) => d
      ..page = p
      ..box = b;
    at(page, box);
    await d.arrives(old);

    final drive = Completer<Object?>();
    var asked = 0;
    d.nb.driveGateForTest
      ..limit = const Duration(milliseconds: 60)
      ..question = (folder) => !samePath(folder, d.pages.path) || ++asked == 1 ? Future.value() : drive.future;
    d.time.ms += const Duration(seconds: 10).inMilliseconds;
    final check = d.nb.repairVersionsForTest();
    await untilTrue(() => asked == 2, 'the question of the repair');

    at(other, otherBox);
    d.type('SAVED');
    var landed = false;
    unawaited(d.nb.flush().then((_) => landed = true));
    await untilTrue(() => landed, 'the save');
    expect(d.texts(Directory(b)), ['SAVED']);
    at(page, box);
    expect(d.texts(), ['OLD'], reason: 'control: the drive is silent');
    expect(drive.isCompleted, isFalse);

    drive.complete(null);
    await check;
    await untilTrue(() {
      unawaited(d.check());
      return d.file.existsSync() && d.texts().first == 'NEW';
    }, 'the repair');
    await d.settle();
    expect(d.texts(), ['NEW', 'OLD']);
  });
}
