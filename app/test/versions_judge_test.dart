// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The judge of the versions model on histories written by hand, then the whole
// model against a stand-in for a device: it finds nothing in one that keeps
// every version, and finds each fault put into it.

import 'package:flutter_test/flutter_test.dart';

import 'support/versions_fake.dart';
import 'support/versions_judge.dart';
import 'support/versions_steps.dart';
import 'support/versions_world.dart';

const _nothing = Seen();

Seen _on(List<String> live, {List<String> offered = const [], List<String> kept = const []}) => Seen(
  live: {for (final w in live.toSet()) w: live.where((x) => x == w).length},
  offered: offered.toSet(),
  kept: kept.toSet(),
);

/// A history of the devices A, B and C.
class _Story {
  final judge = VersionsJudge();

  void typed(String device, String words) {
    judge.act(device, typed: words.split(' '));
    judge.quiet(device);
  }

  /// [to] receives all that [from] has.
  void sync(String from, String to) => judge.received(to, judge.vectorOf(from));

  void did(String device, {String removed = '', String chosen = '', String typed = '', bool inDialog = false}) {
    judge.act(device, removed: _split(removed), chosen: _split(chosen), typed: _split(typed), inDialog: inDialog);
    judge.quiet(device);
  }

  static List<String> _split(String s) => s.isEmpty ? const [] : s.split(' ');

  List<String> verdict(Map<String, Seen> places) => [for (final f in judge.verdict(places)) '$f'];

  /// What is wrong when every place shows [seen].
  List<String> all(Seen seen) => verdict({'A': seen, 'B': seen, 'drive': seen});
}

void main() {
  late _Story s;
  setUp(() => s = _Story());

  group('a removal by a person', () {
    setUp(() {
      s.typed('A', 'one');
      s.sync('A', 'B');
    });

    test('nothing done: the word is owed', () {
      expect(s.all(_on(['one'])), isEmpty);
      expect(s.all(_on([], offered: ['one'])), isEmpty);
      expect(s.all(_nothing), ['gone one']);
    });

    test('typed over, on either device', () {
      s.did('B', removed: 'one', typed: 'two');
      expect(s.all(_on(['two'])), isEmpty);
      expect(s.all(_on(['one'])), ['gone two']);
      expect(s.all(_on(['two', 'one'])), isEmpty, reason: 'nothing says it must go');
    });

    test('its box deleted', () {
      s.did('A', removed: 'one');
      expect(s.all(_nothing), isEmpty);
    });

    test('its version turned down where it was offered', () {
      s.typed('B', 'two');
      s.sync('B', 'A');
      s.did('A', removed: 'one', chosen: 'two', inDialog: true);
      expect(s.all(_on(['two'])), isEmpty);
    });

    test('Undo of the removal makes it owed again', () {
      s.did('A', removed: 'one', typed: 'two');
      s.judge.undid('A', away: ['two'], back: ['one'], gone: ['two']);
      s.judge.quiet('A');
      expect(s.all(_on(['one'])), isEmpty);
      expect(s.all(_nothing), ['gone one']);
    });

    test('and Redo takes it away again', () {
      s.did('A', removed: 'one', typed: 'two');
      s.judge.undid('A', away: ['two'], back: ['one'], gone: ['two']);
      s.judge.undid('A', away: ['one'], back: ['two'], gone: ['one']);
      s.judge.quiet('A');
      expect(s.all(_on(['two'])), isEmpty);
      expect(s.all(_on(['one'])), ['gone two']);
    });

    test('an Undo that drops a word nobody took away is not a removal', () {
      s.typed('B', 'two');
      s.sync('B', 'A');
      s.did('A', removed: 'one', typed: 'three');
      // The app's Undo brought "one" back and dropped B's "two" with it.
      s.judge.undid('A', away: ['three', 'two'], back: ['one'], gone: ['three']);
      s.judge.quiet('A');
      expect(s.all(_on(['one'])), ['gone two']);
    });

    test('choosing the version that holds it makes it owed again', () {
      s.did('A', removed: 'one', typed: 'two');
      s.sync('A', 'B');
      s.did('B', chosen: 'one', removed: 'two', inDialog: true);
      expect(s.all(_on(['one'])), isEmpty);
      expect(s.all(_on(['two'])), ['gone one']);
    });
  });

  group('two people at once', () {
    // V1 is A's text, V2 is B's; both devices show the conflict.
    setUp(() {
      s.typed('A', 'one');
      s.typed('B', 'two');
      s.sync('A', 'B');
      s.sync('B', 'A');
    });

    void keepsOne(String d) => s.did(d, chosen: 'one', removed: 'two', inDialog: true);
    void keepsTwo(String d) => s.did(d, chosen: 'two', removed: 'one', inDialog: true);

    for (final aFirst in [true, false]) {
      final order = aFirst ? 'A first' : 'B first';

      test('A keeps V1 and B keeps V2: both are owed, $order', () {
        if (aFirst) keepsOne('A');
        keepsTwo('B');
        if (!aFirst) keepsOne('A');
        expect(s.all(_on(['one'], offered: ['two'])), isEmpty);
        expect(s.all(_on(['two'], offered: ['one'])), isEmpty);
        expect(s.all(_on(['one', 'two'])), isEmpty);
        expect(s.all(_on(['one'])), ['gone two']);
        expect(s.all(_on(['two'])), ['gone one']);
      });

      test('both keep V1: V2 is settled, $order', () {
        keepsOne(aFirst ? 'A' : 'B');
        keepsOne(aFirst ? 'B' : 'A');
        expect(s.all(_on(['one'])), isEmpty);
      });

      test('A keeps V1, B types over it without having chosen: V1 is owed, $order', () {
        if (aFirst) keepsOne('A');
        s.did('B', removed: 'one', typed: 'three');
        if (!aFirst) keepsOne('A');
        expect(s.all(_on(['three'], offered: ['one'])), isEmpty);
        expect(s.all(_on(['three'])), ['gone one']);
      });

      test('having it on the page is no choice: A types over it, B only types beside it, $order', () {
        if (aFirst) s.did('A', removed: 'one', typed: 'three');
        s.did('B', typed: 'four');
        if (!aFirst) s.did('A', removed: 'one', typed: 'three');
        expect(s.all(_on(['three', 'four', 'two'])), isEmpty);
      });
    }

    test('a removal that knows of the choice counts', () {
      keepsOne('A');
      s.sync('A', 'B');
      keepsTwo('B');
      expect(s.all(_on(['two'])), isEmpty);
      expect(s.all(_on(['one'])), ['gone two']);
    });

    test('a third person who knows of both choices settles them', () {
      keepsOne('A');
      keepsTwo('B');
      s
        ..sync('A', 'C')
        ..sync('B', 'C');
      keepsOne('C');
      expect(s.all(_on(['one'])), isEmpty);
      expect(s.all(_on(['two'])), ['gone one']);
    });

    test('a third person who knows of one choice only does not', () {
      keepsOne('A');
      keepsTwo('B');
      s.sync('A', 'C');
      keepsOne('C');
      expect(s.all(_on(['one'])), ['gone two']);
    });

    test('Undo of a choice: only the other person\'s stands', () {
      keepsOne('A');
      keepsTwo('B');
      s.judge.undid('A', away: const [], back: ['two'], gone: const []);
      s.judge.quiet('A');
      expect(s.all(_on(['two'])), ['gone one'], reason: 'A chose it, and did not take that back');
      s.judge.undid('A', away: ['one'], back: ['two'], gone: const []);
      expect(s.all(_on(['two'])), isEmpty);
    });
  });

  group('a crash', () {
    test('a word nothing could have saved yet is not owed', () {
      s.judge.act('A', typed: ['one']);
      s.judge.crashed('A', live: {}, offered: {});
      expect(s.all(_nothing), isEmpty);
    });

    test('and the next save makes no difference', () {
      s.judge.act('A', typed: ['one']);
      s.judge.crashed('A', live: {}, offered: {});
      s.typed('A', 'two');
      expect(s.all(_nothing), ['gone two']);
    });

    test('but is once it shows again', () {
      s.judge.act('A', typed: ['one']);
      s.judge.crashed('A', live: {'one'}, offered: {});
      expect(s.all(_nothing), ['gone one']);
    });

    test('or arrives on another device', () {
      s.judge.act('A', typed: ['one']);
      s.judge.crashed('A', live: {}, offered: {});
      s.judge.shown(['one']);
      expect(s.all(_nothing), ['gone one']);
    });

    test('a word that was saved is owed after it', () {
      s.typed('A', 'one');
      s.judge.crashed('A', live: {}, offered: {});
      expect(s.all(_nothing), ['gone one']);
    });

    test('a removal that did not last is none; one that may still come back counts', () {
      s.typed('A', 'one');
      s.judge.act('A', removed: ['one']);
      s.judge.crashed('A', live: {'one'}, offered: {}, hasKept: true);
      expect(s.all(_nothing), isEmpty);
      s.judge.shown(['one']);
      s.typed('A', 'two');
      s.judge.act('A', removed: ['two']);
      s.judge.crashed('A', live: {'two'}, offered: {});
      expect(s.all(_nothing), ['gone two']);
    });

    test('a version turned down in the dialog stays turned down', () {
      s.typed('A', 'one');
      s.judge.act('A', removed: ['one'], inDialog: true);
      s.judge.crashed('A', live: {}, offered: {'one'});
      expect(s.all(_nothing), isEmpty);
    });

    test('a choice that did not last is none', () {
      s.typed('A', 'one');
      s.typed('B', 'two');
      s.sync('B', 'A');
      s.sync('A', 'B');
      s.did('B', chosen: 'one', removed: 'two', inDialog: true);
      s.judge.act('A', chosen: ['two'], removed: ['one'], inDialog: true);
      s.judge.crashed('A', live: {'one'}, offered: {'two'});
      expect(s.all(_on(['one'])), isEmpty);
      expect(s.all(_on(['two'])), ['gone one']);
    });
  });

  test('a choice to keep that the same person took back later protects nothing', () {
    s.typed('A', 'one');
    s.sync('A', 'B');
    // Each of them keeps it, and then takes it away, without the other knowing.
    s.did('A', chosen: 'one');
    s.did('B', chosen: 'one');
    s.did('A', removed: 'one');
    expect(s.all(_nothing), ['gone one']);
    s.did('B', removed: 'one');
    expect(s.all(_nothing), isEmpty);
  });

  test('a word is contested when it was chosen and taken away at the same time, not one after the other', () {
    s.typed('A', 'one');
    s.did('A', removed: 'one');
    s.did('A', chosen: 'one');
    expect(s.judge.isOwed('one'), isTrue);
    expect(s.judge.isContested('one'), isFalse);
    s.typed('B', 'two');
    s.sync('B', 'A');
    s.did('A', chosen: 'two');
    s.did('B', removed: 'two');
    expect(s.judge.isContested('two'), isTrue);
  });

  group('a word in two boxes', () {
    // "one" of box X was placed in box Y too.
    void place({bool leaves = false}) {
      s.judge.act('A', typed: ['one'], box: 'X');
      final by = s.judge.act('A', chosen: ['one'], box: 'X');
      s.judge
        ..copied(['one'], from: 'X', to: 'Y', by: by, leaves: leaves)
        ..quiet('A');
      s.sync('A', 'B');
    }

    void deletes(String device, String box) => s.judge
      ..act(device, removed: ['one'], box: box)
      ..quiet(device);

    test('deleting one does not excuse losing the other', () {
      place();
      deletes('A', 'X');
      expect(s.all(_nothing), ['gone one']);
      deletes('A', 'Y');
      expect(s.all(_nothing), isEmpty);
    });

    test('each deleted on another device, neither knowing: both went by a choice', () {
      place();
      deletes('A', 'X');
      deletes('B', 'Y');
      expect(s.all(_nothing), isEmpty);
    });

    test('moved to another box: deleting that is enough, and Undo of the move brings the first back', () {
      place(leaves: true);
      s.judge.undid('A', box: 'Y', away: ['one'], back: const [], gone: ['one']);
      s.judge.undid('A', box: 'X', away: const [], back: const [], gone: const [], moved: ['one']);
      expect(s.all(_nothing), ['gone one']);
      deletes('A', 'X');
      expect(s.all(_nothing), isEmpty);
    });

    test('a copy lost in a crash leaves the first', () {
      s.typed('A', 'one');
      s.judge.copied(['one'], from: 'X', to: 'Y', by: s.judge.act('A'), leaves: true);
      s.judge.crashed('A', live: {}, offered: {});
      expect(s.all(_nothing), ['gone one']);
      deletes('A', 'X');
      expect(s.all(_nothing), isEmpty);
    });
  });

  group('the kinds', () {
    test('missing on one device, or in the drive\'s file', () {
      s.typed('A', 'one');
      expect(s.verdict({'A': _on(['one']), 'B': _nothing, 'drive': _on([], offered: ['one'])}), ['goneOnOne one on B']);
      expect(s.verdict({'A': _on(['one']), 'B': _on(['one']), 'drive': _nothing}), ['goneOnOne one on drive']);
    });

    test('only in the list of kept edits of one device: the others are not blamed', () {
      s.typed('A', 'one');
      expect(s.verdict({'A': _on([], kept: ['one']), 'B': _nothing, 'drive': _nothing}), ['onlyKept one on A']);
    });

    test('only in a second file of the page that is listed', () {
      s.typed('A', 'one');
      final seen = {'A': const Seen(listed: {'one'}), 'B': _nothing};
      expect(s.verdict(seen), ['gone one ($onlyInListed)']);
      expect(s.judge.verdict(seen).single.kind.breaksRule, isTrue);
      expect(s.verdict({...seen, 'B': _on(['one'])}), ['onlyListed one on A'], reason: 'B still shows it');
    });

    test('only in the list of kept edits', () {
      s.typed('A', 'one');
      expect(s.verdict({'A': _on([], kept: ['one']), 'B': _on(['one'])}), ['onlyKept one on A']);
      expect(s.judge.verdict({'A': _on([], kept: ['one'])}).single.kind.breaksRule, isFalse);
    });

    test('a run also fails for what cannot be judged, not for what is only counted', () {
      expect(Kind.values.where((k) => k.failsRun), [
        Kind.gone, Kind.goneOnOne, Kind.neverRests, Kind.refused, Kind.asked, //
      ]);
    });

    test('a title nobody replaced has a kind of its own', () {
      s.judge
        ..act('A', typed: ['one'], isTitle: true, box: 'title')
        ..quiet('A');
      expect(s.verdict({'A': _nothing, 'B': _nothing}), ['goneTitle one']);
      expect(s.verdict({'A': _on(['one']), 'B': _nothing}), ['goneTitle one on B']);
      s.judge.act('A', typed: ['two'], removed: ['one'], isTitle: true, box: 'title');
      expect(s.verdict({'A': _on(['two'])}), isEmpty);
    });

    test('twice on the page, unless someone placed both', () {
      s.typed('A', 'one');
      expect(s.verdict({'A': _on(['one', 'one'])}), ['doubled one on A']);
      s.judge.mayStandTwice(['one']);
      expect(s.verdict({'A': _on(['one', 'one'])}), isEmpty);
    });

    test('a settled question asked again is counted, and is no fault', () {
      s.typed('A', 'one');
      s.typed('B', 'two');
      s.sync('B', 'A');
      s.did('A', chosen: 'one', removed: 'two', inDialog: true);
      const again = Seen(live: {'one': 1}, offered: {'two'}, turnedDown: [{'two'}]);
      final found = s.judge.verdict({'A': again});
      expect([for (final f in found) '$f'], ['askedAgain two on A']);
      expect(found.single.kind.breaksRule, isFalse);
      // A version that holds a word still owed is a question of its own.
      s.typed('B', 'three');
      const open = Seen(live: {'one': 1}, offered: {'two', 'three'}, turnedDown: [{'two', 'three'}]);
      expect(s.verdict({'A': open}), isEmpty);
    });
  });

  group('the whole model against a stand-in for a device', () {
    MakeDevices fakes([FakeFault? fault]) => (plan, pages) async {
      final ids = FakeIds();
      final files = {for (final e in pages.entries) e.key: FakeDevice.file(ids, e.value)};
      return [for (var d = 0; d < plan.devices; d++) FakeDevice('ABC'[d], ids, files, fault: fault)];
    };

    for (final (devices, profile) in [(2, 'copies'), (3, 'copies'), (2, 'overwrites'), (3, 'overwrites'), (2, 'alone')]) {
      test('$devices devices that keep every version, $profile: '
          'nothing is found in 500 seeds', () async {
        for (var seed = 1; seed <= 500; seed++) {
          final plan = Plan.ofSeed(seed, devices: devices, overwrites: profile == 'overwrites', isAlone: profile == 'alone');
          final r = await runPlan(plan, fakes());
          final wrong = r.kinds.difference({Kind.askedAgain});
          expect(wrong, isEmpty, reason: 'seed $seed\n$plan\n${r.describe()}');
        }
      });
    }

    for (final fault in FakeFault.values) {
      test('a device that ${fault.name} is found within 100 seeds', () async {
        // A version behind another version needs a third device.
        final devices = fault == FakeFault.settlesNestedUnseen ? 3 : 2;
        var found = 0;
        for (var seed = 1; seed <= 100 && found == 0; seed++) {
          final plan = Plan.ofSeed(seed, devices: devices, isAlone: fault == FakeFault.asksForNothing);
          final r = await runPlan(plan, fakes(fault));
          final isFound = switch (fault) {
            FakeFault.asksForNothing => r.has(Kind.asked),
            FakeFault.losesTitle => r.has(Kind.goneTitle),
            _ => r.breaksRule,
          };
          if (isFound) found = seed;
        }
        expect(found, isNot(0));
        printOnFailure('found at seed $found');
      });
    }

    test('an Undo that takes more than its step is not excused by what the person typed before', () async {
      for (final fault in [null, FakeFault.undoTakesMore]) {
        final w = await VersionsWorld.start(const Plan(steps: []), fakes(fault));
        final word = await w.type(0, VersionsWorld.noteBox);
        await w.type(0, VersionsWorld.codeBox);
        await w.undo(0);
        final r = await w.verdict(cameToRest: await w.finish());
        // The step before is ended with what it was made from.
        expect(r.findings.map((f) => f.finding.word), fault == null ? isEmpty : contains(word), reason: r.describe());
      }
    });

    test('a run that never rests still tells what one device misses', () async {
      final w = await VersionsWorld.start(const Plan(steps: []), fakes());
      final word = await w.type(0, VersionsWorld.noteBox);
      final r = await w.verdict(cameToRest: false);
      expect(r.kinds, {Kind.neverRests, Kind.goneOnOne}, reason: r.describe());
      expect(r.findings.last.finding.word, word);
    });

    test('a broken run is made shorter and still breaks', () async {
      Future<bool> fails(Plan p) async => (await runPlan(p, fakes(FakeFault.dropsLosingVersion))).breaksRule;
      late Plan plan;
      for (var seed = 1; ; seed++) {
        plan = Plan.ofSeed(seed);
        if (await fails(plan)) break;
      }
      final short = await shrink(plan, fails);
      expect(await fails(short), isTrue);
      expect(short.steps.length, lessThan(8));
    });
  });
}
