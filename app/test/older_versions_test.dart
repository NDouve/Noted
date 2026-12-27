// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Older page files that sync puts back, against what this device keeps for 30
// days (0315). The rule itself is tested in noted_core; the store alone in
// kept_versions_test.dart; the open page also in older_file_back_test.dart.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/versions_world.dart';

const _second = Duration(seconds: 1);
const _minute = Duration(minutes: 1);

void main() {
  late Directory top;
  late VersionsDevice d;

  // One page, saved as `old` and then as `new`.
  late String old, newer;
  setUp(() async {
    top = versionsFolder();
    d = VersionsDevice(top);
    await d.start();
    await d.newPage();
    old = await d.save('old');
    newer = await d.save('new');
  });

  test('open: the newer text stays, at once', () async {
    await d.arrives(old);
    expect(d.shown, ['new', 'old']);
    await d.saved();
    expect(d.texts(), ['new', 'old']);
  });

  group('closed:', () {
    setUp(() => d.leave());

    test('after 10 s the newer text is back, and the older one recorded', () async {
      await d.arrives(old);
      await d.pass(_second * 9);
      expect(d.texts(), ['old'], reason: 'the file is taken as it is');
      await d.pass(_second);
      expect(d.texts(), ['new', 'old']);
      await d.open();
      expect(d.shown, ['new', 'old']);
    });

    test('gone within 10 s: nothing is written', () async {
      await d.arrives(old);
      await d.pass(_second * 5);
      await d.arrives(newer);
      await d.pass(_minute);
      expect(d.file.readAsStringSync(), newer);
      expect(d.time.next, isNull);
    });

    test("a text another device wrote: after 60 s, as that one's own comes first", () async {
      final theirs = typedInto(newer, d.box, 'theirs');
      await d.arrives(theirs);
      await d.pass(_minute);
      await d.arrives(newer);
      await d.pass(_second * 59);
      expect(d.texts(), ['new']);
      await d.pass(_second);
      expect(d.texts(), ['theirs', 'new']);
    });

    test('an ordinary change made elsewhere is taken, and nothing is written', () async {
      final theirs = typedInto(newer, d.box, 'theirs');
      await d.arrives(theirs);
      await d.pass(_minute);
      expect(d.file.readAsStringSync(), theirs);
      await d.open();
      expect(d.shown, ['theirs']);
    });

    test('after a restart', () async {
      await d.restart();
      await d.arrives(old);
      await d.pass(_second * 10);
      expect(d.texts(), ['new', 'old']);
    });

    test('while Noted was closed', () async {
      await d.quit();
      await d.arrives(old, seen: false);
      await d.start();
      expect(d.nb.currentId, isNot(d.page), reason: 'control');
      await d.pass(_second * 10);
      expect(d.texts(), ['new', 'old']);
    });

    test('while Noted was closed, and opened at once', () async {
      await d.quit();
      await d.arrives(old, seen: false);
      await d.start();
      await d.open();
      expect(d.shown, ['new', 'old']);
      await d.saved();
      expect(d.texts(), ['new', 'old']);
    });

    test('opened within the 10 s', () async {
      await d.arrives(old);
      await d.open();
      expect(d.shown, ['new', 'old']);
      await d.saved();
      expect(d.texts(), ['new', 'old']);
      await d.pass(_minute);
      expect(d.texts(), ['new', 'old']);
    });

    test('put back five times: each write after the third waits longer, with one notice', () async {
      Future<Duration> putBack() async {
        await d.arrives(old);
        final from = d.time.ms;
        while (d.texts().first != 'new') {
          await d.pass(d.time.next!);
        }
        return Duration(milliseconds: d.time.ms - from);
      }

      for (var i = 0; i < 3; i++) {
        expect(await putBack(), _second * 10, reason: '$i');
      }
      expect(d.notices, isEmpty);
      final waits = [for (var i = 0; i < 6; i++) await putBack()];
      expect(waits.map((w) => w.inMinutes), [5, 10, 20, 40, 60, 60]);
      expect(d.notices, ['Sync keeps putting back an older version of Untitled page.']);
      // A change of the page ends it.
      await d.open();
      await d.save('newest');
      await d.leave();
      await d.arrives(old);
      await d.pass(_second * 10);
      expect(d.texts().first, 'newest');
    });
  });

  test('put back five times over the open page: it stays on screen, and only its saving waits', () async {
    for (var i = 0; i < 3; i++) {
      await d.arrives(old);
      expect(d.texts(), ['old']);
      await d.saved();
      expect(d.texts(), ['new', 'old'], reason: '$i');
    }
    await d.arrives(old);
    await d.saved();
    expect(d.shown, ['new', 'old']);
    expect(d.texts(), ['old'], reason: 'it waits');
    expect(d.notices, hasLength(1));
    await d.pass(_minute * 5);
    await d.saved();
    expect(d.texts(), ['new', 'old']);
    // Typing saves as usual.
    await d.arrives(old);
    await d.saved();
    expect(d.texts(), ['old']);
    await d.save('typed');
    expect(d.texts(), ['typed', 'old']);
    // The page is left while it waits.
    for (var i = 0; i < 4; i++) {
      await d.arrives(old);
      await d.saved();
    }
    expect(d.texts(), ['old']);
    await d.leave();
    await d.pass(_minute * 5);
    expect(d.texts(), ['typed', 'old']);
    expect(d.notices, hasLength(2), reason: 'one for each text');
  });

  group('without what is known, the file is taken as it is:', () {
    Future<void> taken(void Function(File f) change) async {
      await d.leave();
      await d.quit();
      change(d.versions.listSync().whereType<File>().firstWhere((f) => f.readAsStringSync().contains('"${d.page}"')));
      await d.arrives(old, seen: false);
      await d.start();
      await d.pass(_minute);
      expect(d.file.readAsStringSync(), old);
      await d.open();
      expect(d.shown, ['old']);
      await d.save('again');
      expect(d.texts(), ['again'], reason: 'and it is saved');
    }

    test('lost', () => taken((f) => f.deleteSync()));
    test('damaged', () => taken((f) => f.writeAsStringSync(f.readAsStringSync().replaceFirst('new', 'nXw'))));
    test(
      'of a newer format',
      () => taken((f) => f.writeAsStringSync(f.readAsStringSync().replaceAll('"format":1', '"format":2'))),
    );
  });

  test('30 days after the last save nothing is known', () async {
    await d.leave();
    await d.quit();
    d.time.ms += const Duration(days: 31).inMilliseconds;
    await d.start();
    await d.arrives(old);
    await d.pass(_minute);
    expect(d.file.readAsStringSync(), old);
    expect(d.kept, isNot(contains(d.page)));
  });
}
