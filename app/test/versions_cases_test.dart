// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Named cases of the versions model: known ways to lose text, as steps in the
// world of versions_world.dart, judged by the same judge as the random runs.
//
// The ones that lose text today are skipped until the versions lane is built;
// run them with --dart-define=VERSIONS_RED=true. The others pass, and stay as
// they are: each says what was tried and what Noted does.

import 'dart:convert' show jsonEncode;

import 'package:flutter/foundation.dart' show debugPrint, debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted_core/noted_core.dart';

import 'support/versions_device.dart';
import 'support/versions_judge.dart';
import 'support/versions_notebook.dart';
import 'support/versions_steps.dart';
import 'support/versions_world.dart';

/// Lifted by --dart-define=VERSIONS_RED=true, and removed when they pass.
const Object untilVersionsBuilt = bool.fromEnvironment('VERSIONS_RED') ? false : 'loses text until the versions lane is built';

const _note = VersionsWorld.noteBox;
const _code = VersionsWorld.codeBox;
const _file = 'p/$firstPage.canvas';

void main() {
  debugPrint = debugPrintSynchronously;

  test('the folder of a device is left out of its files also where JSON doubles its backslashes', () {
    const from = r'C:\Temp\A', to = r'D:\n\B';
    final file = '$from\n{"path":${jsonEncode('$from\\binders')}}';
    final bare = withoutRoot(file, from);
    expect(bare, isNot(contains('Temp')));
    expect(withRoot(bare, to), '$to\n{"path":${jsonEncode('$to\\binders')}}');
  });

  late NotebookDevices devices;
  late VersionsKeys keys;
  setUpAll(() async => devices = NotebookDevices(keys = await VersionsKeys.make()));

  // Runs [steps] in a new world and ends it as every run ends. It fails for what a
  // random run fails for.
  // [only]: the words the case is about, where its steps lose others for a reason
  // that has a case of its own.
  Future<void> check(Future<void> Function(VersionsWorld w) steps, Plan plan, {Set<String>? only}) async {
    final w = await VersionsWorld.start(plan, devices.make, open: keys.open);
    addTearDown(w.end);
    await steps(w);
    final r = await w.verdict(cameToRest: await w.finish());
    final wrong = [
      for (final f in r.findings)
        if (only?.contains(f.finding.word) ?? true)
          if (f.finding.kind.failsRun) '${f.finding}',
    ];
    expect(wrong, isEmpty, reason: r.describe());
  }

  void loses(
    String name,
    Future<void> Function(VersionsWorld w) steps, {
    Plan plan = const Plan(steps: []),
  }) => test(name, () => check(steps, plan), skip: untilVersionsBuilt);

  void keeps(String name, Future<void> Function(VersionsWorld w) steps, {Plan plan = const Plan(steps: []), Set<String>? only}) =>
      test(name, () => check(steps, plan, only: only));

  // Every device has the page and the same question about box [box]: A's words
  // or B's.
  Future<void> ask(VersionsWorld w, String box) async {
    await w.typeOver(0, box);
    await w.typeOver(1, box);
    await w.deliver(0);
    await w.deliver(1);
    await w.deliver(1);
    for (var d = 0; d < w.devices.length; d++) {
      await w.deliver(d);
      await w.open(d, firstPage);
      expect(w.devices[d].questionOf(box), isNotNull, reason: 'device $d asks');
    }
  }

  /// The page is moved to the other folder on device [d], and is there then.
  Future<void> moved(VersionsWorld w, int d, {bool isQuiet = true}) async =>
      expect(await w.movePage(d, firstPage, isQuiet: isQuiet), isTrue, reason: 'the page moved');

  // An older file of the page is put back on device [d].
  Future<void> putBack(VersionsWorld w, int d, String text, {bool isQuiet = true}) =>
      w.older(d, _file, text, isQuiet: isQuiet);

  group('(a) two devices settle one conflict', () {
    // Both type over the box before either hears of the other; the files go to
    // the drive in the order [up]; then each answers, in the order [asked], once
    // it has the file of the drive. Neither knows what the other chose, so both
    // texts stay. [again]: the first to answer gets the drive's files once more.
    const mine = Choice.keepThis, other = Choice.keepOther;
    for (final (up, asked, one, next, again) in const [
      ([1, 0], [0, 1], mine, other, false),
      ([0, 1], [1, 0], other, mine, false),
      ([0, 1], [0, 1], mine, other, true),
      ([0, 1], [0, 1], other, mine, true),
      ([1, 0], [1, 0], other, mine, true),
      ([1, 0, 2], [0, 1, 2], mine, other, false),
      ([1, 0, 2], [0, 1, 2], other, mine, false),
    ]) {
      String names(List<int> list) => [for (final d in list) 'ABC'[d]].join(', ');
      for (final box in [_code, _note]) {
        loses('${box == _code ? 'code' : 'note'}, uploaded by ${names(up)}; ${names(asked)}'
            '${again ? ' (after another sync)' : ''} answer ${one.name}, then ${next.name}',
            plan: Plan(devices: up.length, steps: const []), (w) async {
          for (var d = 0; d < up.length; d++) {
            await w.typeOver(d, box);
          }
          for (final d in up) {
            await w.deliver(d);
          }
          for (final (i, d) in asked.indexed) {
            if (i > 0 || again) await w.deliver(d);
            await w.open(d, firstPage);
            expect(await w.settle(d, box, i == 0 ? one : next), isTrue);
          }
        });
      }
    }

    // The same answers once every device has the merged page with the question.
    const choices = [Choice.keepThis, Choice.keepOther, Choice.placeBoth, Choice.merge];
    for (final box in [_code, _note]) {
      for (final (i, one) in choices.indexed) {
        for (final two in choices.skip(i)) {
          keeps('${box == _code ? 'code' : 'note'}: ${one.name} and ${two.name}', (w) async {
            await ask(w, box);
            expect(await w.settle(0, box, one), isTrue);
            expect(await w.settle(1, box, two), isTrue);
          });
        }
      }
    }
    for (final (one, two) in [(Choice.deleteIt, Choice.keepBox), (Choice.keepBox, Choice.deleteIt)]) {
      keeps('deleted here, edited there: ${one.name} and ${two.name}', (w) async {
        await w.delete(0, _code);
        await w.deliver(0);
        // Not saved yet when the file without it comes, so B is asked.
        await w.typeOver(1, _code, isQuiet: false);
        await w.deliver(1);
        await w.deliver(1);
        await w.deliver(0);
        expect(await w.settle(0, _code, one), isTrue);
        expect(await w.settle(1, _code, two), isTrue);
      });
    }
    for (final (a, b, c) in [
      (Choice.keepThis, Choice.keepOther, Choice.placeBoth),
      (Choice.keepThis, Choice.keepOther, Choice.keepThis),
      (Choice.keepThis, Choice.keepOther, Choice.keepOther),
      (Choice.keepOther, Choice.keepThis, Choice.merge),
    ]) {
      keeps('three devices: ${a.name}, ${b.name}, ${c.name}', plan: const Plan(devices: 3, steps: []), (w) async {
        await ask(w, _code);
        expect(await w.settle(0, _code, a), isTrue);
        expect(await w.settle(1, _code, b), isTrue);
        expect(await w.settle(2, _code, c), isTrue);
      });
    }
  });

  group('(d) an older file put back', () {
    keeps('the page open since the text was typed: it is kept', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.typeOver(0, _note);
      await putBack(w, 0, was);
    });

    loses('after a restart', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.typeOver(0, _note);
      await w.restart(0);
      await putBack(w, 0, was);
    });

    loses('on a page that isn\'t open', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.typeOver(0, _note);
      await w.leave(0);
      await putBack(w, 0, was);
    });

    loses('while Noted is closed', (w) async {
      await w.typeOver(0, _note);
      await w.restart(0, whileOff: Delivery.older); // there is one
    });

    loses('R-23: a file of another device came between the typing and its save', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.typeOver(1, _code);
      await w.deliver(1);
      await w.typeOver(0, _code, isQuiet: false);
      await w.deliver(0);
      await putBack(w, 0, was);
    });

    loses('R-24: over text of another device', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.typeOver(1, _note);
      await w.deliver(1);
      // The device that typed it would still know it while Noted runs.
      await w.restart(1);
      await w.deliver(0);
      await putBack(w, 0, was);
    });

    keeps('R-24: over text of another device, where the page stayed open', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.typeOver(1, _note);
      await w.deliver(1);
      await w.deliver(0);
      await putBack(w, 0, was);
    });

    loses('R-27: a box inserted since goes from the open page', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.insert(0, BoxKind.note);
      await putBack(w, 0, was);
    });

    keeps('R-28: a box inserted since, and the newer file comes again', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.insert(0, BoxKind.note);
      final now = w.devices[0].read(_file)!;
      await putBack(w, 0, was, isQuiet: false);
      await putBack(w, 0, now, isQuiet: false);
    });

    loses('the older version has no revision', (w) async {
      final was = w.devices[0].read(_file)!.replaceAll(RegExp('"rev":"[0-9a-f]{16}",?'), '');
      await putBack(w, 0, was);
      await w.typeOver(0, _note);
      await putBack(w, 0, was);
    });

    loses('more than 200 versions since', (w) async {
      final was = w.devices[0].read(_file)!;
      for (var i = 0; i < 202; i++) {
        await w.typeOver(0, _code);
      }
      await putBack(w, 0, was);
    });

    keeps('fewer than 200 versions since', (w) async {
      final was = w.devices[0].read(_file)!;
      for (var i = 0; i < 190; i++) {
        await w.typeOver(0, _code);
      }
      await putBack(w, 0, was);
    });

    loses('a paragraph is there twice once the newer file comes again', (w) async {
      final was = w.devices[0].read(_file)!;
      await w.type(1, _note);
      await w.deliver(1);
      await w.deliver(0);
      final now = w.devices[0].read(_file)!;
      await w.type(0, _note, isQuiet: false);
      await putBack(w, 0, was, isQuiet: false);
      await putBack(w, 0, now, isQuiet: false);
    });
  });

  // B's text is on the page and A's is asked about, from A's conflict copy; the
  // file of the page before that.
  Future<String> merged(VersionsWorld w, {String box = _code}) async {
    await w.typeOver(1, box);
    await w.deliver(1);
    final before = w.devices[1].read(_file)!;
    await w.typeOver(0, box);
    await w.deliver(0);
    expect(w.devices[0].questionOf(box), isNotNull);
    return before;
  }

  String placedBox(VersionsWorld w) => w.screen(0).boxes.singleWhere((b) => b.type == 'noted.code' && b.id != _code).id;

  group('(b) versions of a merged conflict copy', () {
    // `main` asks for the placed version by itself, so the fault of the register
    // isn't there: it came with the tracking of placed versions on that branch.
    for (final (name, comesBack) in [('', false), (', and the file from before the merge comes', true)]) {
      keeps('TR-1: placed, replaced by another program, edited$name: the placed version is still there', only: {'wA5x'}, (w) async {
        final before = await merged(w);
        expect(await w.settle(0, _code, Choice.placeBoth), isTrue);
        final x = placedBox(w);
        await w.move(0, _note);
        // Another program writes other text in that box and keeps its revision.
        final page = readPage(w.devices[0].read(_file)!);
        final b = page.node(x)! as BoxRecord;
        final outside = b.withContent(
          data: RawJson.encode({'language': 'plain', 'text': 'outside'}),
          dataVersion: b.dataVersion,
          snapshotText: 'outside',
          newRev: b.rev!,
        );
        await putBack(w, 0, writePage(page.replaceNode(outside)));
        await w.type(0, x);
        await w.leave(0);
        if (comesBack) await putBack(w, 0, before);
      });
    }

    loses('a version placed from a conflict copy, once Noted forgot the copy: the file from before comes back', (w) async {
      final before = await merged(w);
      expect(await w.settle(0, _code, Choice.placeBoth), isTrue);
      await w.leave(0);
      await w.wait(0, const Duration(minutes: 5));
      await putBack(w, 0, before);
    });

    for (final deletes in [false, true]) {
      keeps('TR-2: a second version stays asked about${deletes ? ', the first placed and deleted' : ', the first placed'}; '
          'a file without it comes', plan: const Plan(devices: 3, steps: []), (w) async {
        for (var d = 0; d < 3; d++) {
          await w.typeOver(d, _code);
        }
        await w.deliver(1);
        await w.deliver(2);
        await w.deliver(2);
        final before = w.devices[2].read(_file)!;
        await w.deliver(0);
        expect(w.screen(0).box(_code)!.versions, hasLength(2));
        expect(await w.settle(0, _code, Choice.placeBoth), isTrue);
        if (deletes) await w.delete(0, placedBox(w));
        await w.leave(0);
        await putBack(w, 0, before);
      });
    }
  });

  group('(c) sealed boxes', () {
    const sealed = VersionsWorld.sealedBox;
    // The page of [w] with [box] in place of the box of its id.
    String withBox(VersionsWorld w, BoxRecord box) => writePage(readPage(w.devices[0].read(_file)!).replaceNode(box));
    BoxRecord made(String word, {required bool isSealed}) =>
        devices.startBox((id: sealed, type: 'note', words: [word], isSealed: isSealed, other: const []), () => 0);
    void typed(VersionsWorld w, List<String> words) => w.judges[firstPage]!
      ..act('A', typed: words)
      ..quiet('A');

    keeps('R-5: the deletion of one box settled, and a file comes without the sealed one', plan: const Plan(boxes: 2, steps: []), (w) async {
      await w.delete(0, sealed, isQuiet: false);
      await w.delete(0, _code);
      await w.deliver(0);
      // B wants the sealed box: it deletes it and takes that back.
      await w.delete(1, sealed, isQuiet: false);
      await w.undo(1, isQuiet: false);
      await w.move(1, sealed, isQuiet: false);
      await w.typeOver(1, _code, isQuiet: false);
      await w.deliver(1);
      expect(w.devices[1].questionOf(sealed), isNotNull);
      expect(w.devices[1].questionOf(_code), isNotNull);
      await w.type(0, _note);
      await w.deliver(0);
      final bare = w.devices[0].read(_file)!;
      await w.deliver(1); // B's file becomes a conflict copy, and is merged
      expect(await w.settle(1, _code, Choice.keepBox), isTrue);
      await w.delete(1, _code);
      await w.leave(1);
      await w.older(1, _file, bare);
    });

    loses('R-6: a file with one of the versions a sealed box asks about, without the plain one', plan: const Plan(boxes: 2, steps: []), (w) async {
      typed(w, ['wA90x', 'wA91x']);
      final b = made('wA90x', isSealed: true), c = made('wA91x', isSealed: false);
      final a = readPage(w.devices[0].read(_file)!).node(sealed)! as BoxRecord;
      final older = withBox(w, b);
      await putBack(
        w,
        0,
        withBox(w, a.withConflicts([BoxConflict.other(node: b.toRaw(), at: 1), BoxConflict.other(node: c.toRaw(), at: 2)])),
      );
      await w.move(0, sealed);
      await putBack(w, 0, older);
    });

    keeps('R-7: a restart after the choice about a sealed box: both texts are still there', plan: const Plan(boxes: 2, steps: []), (w) async {
      typed(w, ['wA90x', 'wA91x']);
      final c = made('wA91x', isSealed: false);
      final before = w.devices[0].read(_file)!;
      // The copy has another sealed box under the same id, which asks about C.
      final x = made('wA90x', isSealed: true).withConflicts([BoxConflict.other(node: c.toRaw(), at: 1)]);
      await w.leave(0);
      w.devices[0].put('p/$firstPage-PCB.canvas', withBox(w, x));
      await w.devices[0].arrived(['p/$firstPage-PCB.canvas']);
      await w.open(0, firstPage);
      for (final b in w.screen(0).boxes) {
        while (await w.settle(0, b.id, Choice.placeBoth)) {}
      }
      await w.restart(0, opens: false);
      await putBack(w, 0, before);
      await w.wait(0, const Duration(minutes: 5));
    });
  });

  group('(e) recovery marks', () {
    NotebookDevice real(VersionsWorld w) => w.devices[0] as NotebookDevice;

    // B's text kept, that taken back and both placed; then a crash and the file
    // from before the merge.
    Future<void> takenBack(VersionsWorld w, {required bool marksFail, required bool places}) async {
      final before = await merged(w);
      expect(await w.settle(0, _code, Choice.keepThis), isTrue);
      real(w).isRecoveryBlocked = marksFail;
      await w.undo(0);
      if (places) expect(await w.settle(0, _code, Choice.placeBoth), isTrue);
      await w.crash(0, opens: false);
      real(w).isRecoveryBlocked = false;
      await putBack(w, 0, before);
      await w.wait(0, const Duration(minutes: 5));
    }

    keeps('R-2 of 12-18, the choice taken back, marks written', (w) => takenBack(w, marksFail: false, places: false));
    loses('R-2 of 12-18, the choice taken back, marks that can\'t be written', (w) => takenBack(w, marksFail: true, places: false));
    keeps('R-2 of 12-18, both placed instead, marks written', (w) => takenBack(w, marksFail: false, places: true));
    loses('R-2 of 12-18, both placed instead, marks that can\'t be written', (w) => takenBack(w, marksFail: true, places: true));

    // RV-4 of 12-26: a mark cut short. R-9 brings a deleted box back, which loses
    // no text, and no steps here are known to reach R-6.
    for (final choice in [Choice.keepThis, Choice.keepOther, Choice.placeBoth]) {
      for (final from in [0, 8, 16]) {
        test('a crash at write $from to ${from + 7} after ${choice.name}, then the file from before', () async {
          for (var n = from; n < from + 8; n++) {
            await check((w) async {
              final before = await merged(w);
              await w.settle(0, _code, choice, isQuiet: false);
              await w.crash(0, during: During.save, operations: n, doesLast: n.isOdd, opens: false);
              await putBack(w, 0, before);
              await w.wait(0, const Duration(minutes: 5));
            }, const Plan(steps: []));
          }
        }, timeout: const Timeout(Duration(minutes: 3)));
      }
    }
  });

  group('(f) a settled version, and the page moved to another folder', () {
    for (final moves in [false, true]) {
      for (final choice in [Choice.keepThis, Choice.keepOther]) {
        keeps('${choice.name}, ${moves ? 'moved' : 'not moved'}, then the file from before the merge', plan: const Plan(hasBinder: true, steps: []), (w) async {
          final before = await merged(w);
          expect(await w.settle(0, _code, choice, isQuiet: false), isTrue);
          await w.leave(0, isQuiet: false);
          if (moves) await moved(w, 0, isQuiet: false);
          await w.older(0, moves ? 'b/$firstPage.canvas' : _file, before);
          await w.wait(0, const Duration(minutes: 5));
        });
      }
    }

    // The only thing the move forgets is which box a version was settled on. What
    // that shows is a Writer code of an AI box: taken away on the box that was
    // kept, and not on the version the older file brings back.
    for (final moves in [false, true]) {
      Future<void> body(VersionsWorld w) async {
        final device = w.devices[0] as NotebookDevice;
        final page = readPage(device.read(_file)!);
        BoxRecord ai(String text, String rev, {bool revoked = false, BoxRecord? other}) {
          final box = _aiBox(text, rev, revoked: revoked);
          return other == null ? box : box.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]);
        }

        final c = ai('C', 'r-c');
        await w.leave(0);
        await putBack(w, 0, writePage(page.insertNode(ai('mine', 'r-mine', revoked: true, other: c))));
        device.put('p/$firstPage-PCB.canvas', writePage(page.insertNode(ai('B', 'r-b', other: c))));
        await device.arrived(['p/$firstPage-PCB.canvas']);
        await w.open(0, firstPage, isQuiet: false);
        // Keep this version, against C; B is still asked about.
        expect(await w.settle(0, 'ai', Choice.keepThis, isQuiet: false), isTrue);
        await w.leave(0, isQuiet: false);
        if (moves) await moved(w, 0, isQuiet: false);
        final path = moves ? 'b/$firstPage.canvas' : _file;
        expect(_isRevoked(device.read(path)!), isTrue);
        await w.older(0, path, writePage(page.insertNode(ai('B', 'r-b'))));
        await w.wait(0, const Duration(minutes: 10));
        expect(_isRevoked(device.read(path)!), isTrue, reason: 'the code was taken away here');
      }

      const plan = Plan(hasBinder: true, steps: []);
      keeps('a code taken away on the box that was kept is still taken away${moves ? ' after a move' : ''}', body, plan: plan);
    }
  });

  // Keep the other version also takes the dropped side's revocations, so the kept
  // box is a new revision made from the version taken.
  group('(h) Keep the other version on an AI box whose settings are merged', () {
    keeps('the version kept stays shown, with the code taken away', (w) async {
      final device = w.devices[0] as NotebookDevice;
      final page = readPage(device.read(_file)!);
      final r = _aiBox('R', 'r-r', revoked: false);
      final c = _aiBox('C', 'r-c', revoked: true);
      final edited = r.withContent(data: c.data!, dataVersion: c.dataVersion, snapshotText: c.snapshotText, newRev: 'r-c', device: 'B', at: 1);
      await w.leave(0);
      await putBack(w, 0, writePage(page.insertNode(edited.withConflicts([BoxConflict.other(node: r.toRaw(), at: 1)]))));
      device.put('p/$firstPage-PCB.canvas', writePage(page.insertNode(edited)));
      await device.arrived(['p/$firstPage-PCB.canvas']);
      await w.open(0, firstPage, isQuiet: false);
      expect(await w.settle(0, 'ai', Choice.keepOther, isQuiet: false), isTrue);
      await w.leave(0, isQuiet: false);
      await w.wait(0, const Duration(minutes: 10));
      final after = readPage(device.read(_file)!).node('ai')! as BoxRecord;
      expect(after.snapshotText, r.snapshotText, reason: 'the version kept is shown');
      expect(_isRevoked(device.read(_file)!), isTrue);
      expect(after.baseRev, r.rev, reason: 'the settings were merged in');
    });
  });

  // These never have more than one kept edit of a page, so nothing here says what
  // happens to two.
  group('(g) in part: one kept edit of a page, and the page moved', () {
    for (final (name, byOther) in [('here', false), ('on another device', true)]) {
      keeps('typed twice while nothing can be saved, moved $name', plan: const Plan(hasBinder: true, steps: []), (w) async {
        await w.block(0, isBlocked: true);
        await w.insert(0, BoxKind.note);
        await w.leave(0);
        await w.open(0, firstPage);
        await w.insert(0, BoxKind.code);
        await w.leave(0);
        await w.crash(0, opens: false);
        if (byOther) {
          await moved(w, 1);
          await w.deliver(1);
          await w.deliver(0);
        }
        await w.block(0, isBlocked: false);
        if (!byOther) await moved(w, 0);
      });
    }
  });

  group('(h) found by the random runs', () {
    keeps('a version kept from a conflict copy stays when the page is left', (w) async {
      await w.typeOver(0, _code);
      await w.move(1, _code);
      await w.deliver(1);
      await w.deliver(0);
      expect(await w.settle(0, _code, Choice.keepOther), isTrue);
      await w.leave(0);
      await w.wait(0, const Duration(minutes: 2));
    });

    // The version of the conflict copy is the one shown, B's the one asked
    // about; Keep the other version takes B's.
    Future<void> keptOther(VersionsWorld w) async {
      await w.typeOver(0, _code);
      await w.move(1, _code);
      await w.deliver(1);
      await w.deliver(0);
      expect(await w.settle(0, _code, Choice.keepOther), isTrue);
    }

    keeps('the other version kept, then a restart: it stays kept', (w) async {
      await keptOther(w);
      await w.restart(0);
      await w.leave(0);
      await w.wait(0, const Duration(minutes: 2));
    });

    keeps('the other version kept and taken back: the copy\'s is required again', (w) async {
      await keptOther(w);
      final kept = w.devices[0].read(_file)!;
      await w.undo(0);
      await w.leave(0);
      await w.older(0, _file, kept);
      await w.wait(0, const Duration(minutes: 2));
    });

    // B merged A's copy too, so B has a mark of it: its page records the copy's
    // version, and the re-check mustn't put that over the one kept on A.
    for (final restarts in [false, true]) {
      keeps('both devices merged the copy: the other version kept on one stays on the other${restarts ? ', after a restart' : ''}', (w) async {
        await w.typeOver(0, _code);
        await w.move(1, _code);
        for (final d in [1, 0, 1, 0, 1, 1]) {
          await w.deliver(d);
        }
        expect(await w.settle(0, _code, Choice.keepOther), isTrue);
        await w.deliver(0);
        await w.deliver(1);
        if (restarts) await w.restart(1);
        await w.wait(1, const Duration(minutes: 2));
      });
    }

    // Nothing in the files says yet that a choice was made, so merging the copy
    // again is what brings back the version the other device kept.
    keeps('two devices keep different versions, and the file of the one deleted a box since: both stay', (w) async {
      const now = Delivery.current;
      for (final step in const [
        Step(1, StepKind.typeOver, a: 1, b: 42),
        Step(1, StepKind.type, a: 1, b: 32),
        Step(1, StepKind.deliver, delivery: now),
        Step(0, StepKind.insert, a: 18, b: 11, c: 39),
        Step(0, StepKind.deliver, delivery: now),
        Step(1, StepKind.deliver, delivery: now),
        Step(0, StepKind.delete, a: 2, b: 28),
        Step(0, StepKind.deliver, delivery: now),
        Step(1, StepKind.deliver, delivery: now),
        Step(1, StepKind.deliver, delivery: now),
        Step(1, StepKind.settle, a: 18, b: 42),
        Step(0, StepKind.settle, a: 25, b: 48),
      ]) {
        await w.step(step);
      }
    });

    // What happens today. Redo brings the text back while the page is open.
    test('an Undo of an encrypted box takes what was typed in it since, which is counted apart', () async {
      final w = await VersionsWorld.start(const Plan(steps: []), devices.make, open: keys.open);
      addTearDown(w.end);
      final box = await w.insert(0, BoxKind.encrypted);
      final word = await w.type(0, box);
      await w.undo(0);
      final r = await w.verdict(cameToRest: await w.finish());
      expect([for (final f in r.findings) (f.finding.kind, f.finding.word)], [(Kind.goneWithBox, word)], reason: r.describe());
    });

    test('the same after a newer box that another device changed, whose own Undo does nothing', () async {
      final w = await VersionsWorld.start(const Plan(steps: []), devices.make, open: keys.open);
      addTearDown(w.end);
      final box = await w.insert(0, BoxKind.encrypted);
      final word = await w.type(0, box);
      final newer = await w.insert(0, BoxKind.encrypted);
      await w.deliver(0);
      await w.deliver(1);
      await w.type(1, newer);
      await w.deliver(1);
      await w.deliver(0);
      await w.undo(0);
      await w.undo(0);
      final r = await w.verdict(cameToRest: await w.finish());
      expect([for (final f in r.findings) (f.finding.kind, f.finding.word)], [(Kind.goneWithBox, word)], reason: r.describe());
    });

    keeps('a box deleted, typed in elsewhere and deleted again in the dialog; Undo and Redo of that', (w) async {
      await w.block(0, isBlocked: true);
      await w.delete(0, _note);
      await w.typeOver(1, _note);
      await w.deliver(1);
      await w.deliver(0);
      expect(w.devices[0].questionOf(_note)?.choices, contains(Choice.deleteIt));
      expect(await w.settle(0, _note, Choice.deleteIt), isTrue);
      await w.undo(0);
      await w.redo(0);
      await w.block(0, isBlocked: false);
    });

    // Typing in an editor with its own undo ends Redo (0368).
    test('after an Undo and typing in an encrypted box, Redo does not delete it again', () async {
      for (final isOver in [false, true]) {
        final w = await VersionsWorld.start(const Plan(steps: []), devices.make, open: keys.open);
        addTearDown(w.end);
        final box = await w.insert(0, BoxKind.encrypted);
        await w.delete(0, box);
        await w.undo(0);
        await (isOver ? w.typeOver(0, box) : w.type(0, box));
        await w.redo(0);
        final r = await w.verdict(cameToRest: await w.finish());
        expect(r.findings, isEmpty, reason: r.describe());
      }
    });

    // Nothing is lost here, but one person is asked what they answered (the limit
    // in 0348).
    for (final what in [Choice.keepThis, Choice.keepOther]) {
      loses(
        'one person: a choice taken back on one device, then ${what.name} on the other, is asked about again',
        plan: const Plan(isAlone: true, hasQuestion: true, steps: []),
        (w) async {
          await w.step(const Step(0, StepKind.settle));
          await w.step(const Step(0, StepKind.undo));
          await w.step(Step(1, StepKind.settle, b: what == Choice.keepThis ? 0 : 2));
        },
      );
    }
  });

  // Noted shows one of the two and lists the other, whose text is then nowhere else.
  group('a second file of the page', () {
    for (final order in [[0, 1], [1, 0]]) {
      for (final edits in [false, true]) {
        loses('moved${edits ? ' and edited' : ''} on one device, edited on the other; the ${order.first == 0 ? 'move' : 'edit'} goes first',
            plan: const Plan(hasBinder: true, steps: []), (w) async {
          if (!edits) {
            await moved(w, 0);
            for (final d in [0, 1, 0]) {
              await w.deliver(d);
            }
          }
          if (edits) await w.type(0, _code);
          await moved(w, 0);
          await w.typeOver(1, _note);
          for (final d in [...order, ...order]) {
            await w.deliver(d);
          }
        });
      }
    }
  });

  test('the time of a box and that of its file are of one clock, on a device an hour behind', () async {
    final w = await VersionsWorld.start(const Plan(clocks: [-3600], steps: []), devices.make, open: keys.open);
    addTearDown(w.end);
    for (final box in [_note, await w.insert(0, BoxKind.note)]) {
      await w.typeOver(0, box);
      final typed = w.screen(0).box(box)!.time!;
      final written = w.devices[0].timeOf(_file)!;
      expect(written.difference(typed).abs(), lessThan(const Duration(seconds: 30)));
    }
  });
}

const _aiCode = '3100000000000001';

// An AI box with a Writer code, [revoked] or not.
BoxRecord _aiBox(String text, String rev, {required bool revoked}) {
  final codec = buildModules().codecs.codecFor(aiBoxTypeId)!;
  final doc = {
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': text},
            ],
          },
        },
      ],
    },
  };
  final settings = {
    'v': 1,
    'access': {
      'codes': [
        BoxSettingsCode.entry(
          id: _aiCode,
          role: AiCodeRole.writer,
          label: 'Chat',
          hash: aiKeyHash('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ'),
          created: DateTime.utc(2026),
          box: 'ai',
          page: firstPage,
        ),
      ],
      if (revoked) 'revoked': [_aiCode],
      'closedWrites': true,
    },
  };
  final data = codec.decode(dataWithSettings(doc, settings), 1);
  return BoxRecord.create(
    id: 'ai',
    typeId: aiBoxTypeId,
    dataVersion: codec.dataVersion,
    bounds: const Bounds(10, 700, 200, 40),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: rev,
  );
}

// Whether the AI box of the page [text], or a version it asks about, says that the
// code is taken away: one is enough.
bool _isRevoked(String text) => text.contains('"revoked":["$_aiCode"]');
