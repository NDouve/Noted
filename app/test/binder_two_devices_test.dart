// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that hangs fails after 5 minutes instead of holding the run.
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart' show BinderHold;

import 'support/two_devices.dart';

// Two devices rename, move, change and delete one binder (0280), and what one did
// reaches the other in small steps (see support/two_devices.dart). After each
// sequence everything is synced and looked at until nothing changes, and then:
//
//  1. every text typed is in a page of its binder, in a conflict copy or in
//     recovery, on both devices when both list the binder, and in no other binder
//     (`lost`, `hidden`, `wrong binder`);
//  2. a start shows what the running notebook showed, and changes no file
//     (`restart`);
//  3. no folder is left without a binder file, and no removed binder is listed
//     again (`half folder`, `back`);
//  4. both devices list the binder by one id, in one folder of the same name
//     (`apart`, `twice`);
//  5. a further look and sync change no file (`loops`, `unsettled`).
//
// Known not to hold, so left out below:
//  - a new binder and a binder renamed to the same title before either device
//    hears of the other: the client joins the two folders, or gives one of them
//    another name;
//  - with a client that knows files by path only, a rename while the other device
//    changed the binder (also only its title, to the same one) or renamed it to
//    something else: files stay at the old name, or there are two folders;
//  - an open page that another device deleted keeps its row until the next start.
void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('noted_two_devices'));

  Future<void> holds(String what, TwoDevices w, Future<void> Function() body, {bool byHand = false}) async {
    try {
      await w.start(byHand: byHand);
      await body();
      final problems = await w.finish();
      expect(problems, isEmpty, reason: '$what, seed ${w.seed}\n${w.report()}');
    } finally {
      await w.dispose();
      await root.delete(recursive: true);
    }
  }

  const renames = ['title', 'command', 'outside'];
  const others = ['edit', 'editOpen', 'editSame', 'newPage', 'movePage', 'deletePage', 'remove', 'moveAway', 'deleteFolder', 'newBinder'];

  // What each device does, in turn. With [seen] the second device has synced and looked
  // before it does its part; otherwise neither knows of the other.
  void pair(Join join, String first, String second, {required int seed, bool seen = false, bool same = true, bool firstRenameWins = false}) {
    final how = [
      if (renames.contains(first) && renames.contains(second)) same ? 'to one title' : 'to two titles',
      if (join == Join.ids && !same) firstRenameWins ? 'the first wins' : 'the last wins',
      seen ? 'one after the other' : 'at once',
    ].join(', ');
    test('$first and $second, $how', () async {
      final w = TwoDevices(root, join, seed: seed, order: Order.values[seed % Order.values.length], firstRenameWins: firstRenameWins);
      // The command is for a folder the user named: one Noted named follows the title by itself.
      final command = first == 'command' || second == 'command';
      await holds('$first and $second', w, byHand: command, () async {
        await w.act(w.a, first, same: same);
        if (first == 'command') expect(w.commandsRun, 1, reason: w.report());
        if (seen) {
          await w.syncAll();
          await w.b.look();
        }
        final before = w.commandsRun;
        await w.act(w.b, second, same: same);
        // On a share the first device's rename took the folder from where the second has it.
        final gone = join == Join.share && !seen && first != 'title';
        // After the first device's command, seen here, the folder follows the title by itself.
        final follows = first == 'command' && seen;
        if (second == 'command' && !gone) expect(w.commandsRun, follows ? before : before + 1, reason: w.report());
        await w.settle(partial: 4);
      });
    });
  }

  for (final join in Join.values) {
    group(join.name, () {
      var seed = 0;
      for (final x in renames) {
        for (final y in renames) {
          ++seed;
          // A title changed in a folder the user named changes the binder file there (see above).
          final stays = join == Join.paths && {x, y}.containsAll(const ['title', 'command']);
          if (!stays) pair(join, x, y, seed: seed);
          pair(join, x, y, seed: ++seed, seen: true, same: false);
          if (join != Join.paths) pair(join, x, y, seed: ++seed, same: false);
          if (join == Join.ids) pair(join, x, y, seed: ++seed, same: false, firstRenameWins: true);
        }
        for (final y in others) {
          pair(join, x, y, seed: ++seed, seen: true);
          if (join != Join.paths && x == 'title' && (join == Join.share || y != 'newBinder')) pair(join, y, x, seed: ++seed);
        }
      }
    });
  }

  test('the binder file is deleted first, and the folder is looked at while the rest is still there', () async {
    final w = TwoDevices(root, Join.paths, order: Order.deletesFirst);
    await holds('deleted first', w, () async {
      await w.act(w.a, 'title', same: true);
      for (var i = 0; i < 3; i++) {
        w.step(w.a);
      }
      w.step(w.b);
      await w.b.look();
      expect(w.b.binder(w.binderId)!.hold, BinderHold.missing);
    });
  });

  for (final join in [Join.ids, Join.share]) {
    for (final shelf in [false, true]) {
      test('${join.name}: typing in an open page after its folder got another name and before the next look${shelf ? ', outside the default folder' : ''}', () async {
        final w = TwoDevices(root, join, shelf: shelf);
        await holds('typing as it is renamed', w, () async {
          await w.act(w.b, 'editOpen');
          await w.act(w.a, 'title', same: true);
          expect(w.a.binder(w.binderId)!.path, endsWith('Work'));
          w.step(w.a);
          while (w.step(w.b)) {}
          await w.act(w.b, 'editOpen');
          expect(w.typed, hasLength(4), reason: 'B could type');
        });
      });
    }
  }

  test('a renamed folder outside the default folder is found by its id on the second device, with no click', () async {
    for (final join in Join.values) {
      await root.create(recursive: true);
      final w = TwoDevices(root, join, shelf: true);
      await holds('found by id, ${join.name}', w, () async {
        await w.act(w.a, 'title', same: true);
        expect(w.a.binder(w.binderId)!.path, endsWith('Work'), reason: join.name);
        await w.syncAll();
        await w.b.look();
        expect(w.b.binder(w.binderId)!.path, endsWith('Work'), reason: join.name);
        expect(w.b.binder(w.binderId)!.available, isTrue);
      });
    }
  });

  // Longer sequences, with syncing, looks and starts at random between.
  for (final join in [Join.ids, Join.share]) {
    for (var seed = 1; seed <= 8; seed++) {
      for (final byHand in [false, true]) {
        test('${join.name}: six things at random${byHand ? ' in a folder the user named' : ''}, seed $seed', () async {
          final w = TwoDevices(root, join, seed: seed, firstRenameWins: seed.isEven);
          await holds('at random', w, byHand: byHand, () => w.walk(6, const ['title', 'command', 'outside', 'edit', 'editSame', 'newPage', 'movePage', 'deletePage', 'remove', 'deleteFolder']));
        });
      }
    }
  }
}
