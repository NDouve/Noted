// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The judge of the versions model on histories written by hand, then the whole
// model against a stand-in for a device: it finds nothing in one that keeps
// every version, and finds each fault put into it.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'support/versions_device.dart';
import 'support/versions_fake.dart';
import 'support/versions_judge.dart';
import 'support/versions_page.dart';
import 'support/versions_steps.dart';
import 'support/versions_taken.dart';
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
      s.judge.shown('B', ['one']);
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
      s.judge.shown('A', ['one']);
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

  test('a choice that a crash undid, so that the question is open again, protects nothing', () {
    for (final isOpen in [true, false]) {
      s = _Story();
      s.typed('A', 'one');
      s.typed('B', 'two');
      s.sync('A', 'B');
      s.sync('B', 'A');
      s.judge.act('A', chosen: ['one'], removed: ['two'], inDialog: true);
      s.judge.crashed('A', live: {'one'}, offered: {if (isOpen) 'two'});
      s.did('B', chosen: 'two', removed: 'one', inDialog: true);
      expect(s.all(_on(['two'])), isOpen ? isEmpty : ['gone one']);
    }
  });

  test('the same for both placed, while one of them is only offered again', () {
    for (final isOpen in [true, false]) {
      s = _Story();
      s.typed('A', 'one');
      s.typed('B', 'two');
      s.sync('A', 'B');
      s.sync('B', 'A');
      s.judge.act('A', chosen: ['one', 'two']);
      s.judge.crashed('A', live: {'one', if (!isOpen) 'two'}, offered: {if (isOpen) 'two'});
      s.did('B', chosen: 'two', removed: 'one', inDialog: true);
      expect(s.all(_on(['two'])), isOpen ? isEmpty : ['gone one']);
    }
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
    });

    test('in a second file that the page speaks of, and Show shows the text', () {
      s.typed('A', 'one');
      Seen there(Set<String> shown) => Seen(listed: const {'one'}, shownThere: shown);
      expect(s.all(there({'one'})), isEmpty);
      expect(s.all(there({'two'})), ['gone one ($onlyInListed)'], reason: 'Show has other text');
      expect(s.verdict({'A': there({'one'}), 'B': there(const {}), 'drive': there(const {})}), [
        'onlyListed one on B', 'onlyListed one on drive', //
      ]);
      expect(s.verdict({'A': there({'one'}), 'B': _nothing}), ['goneOnOne one on B']);
    });

    test('in an earlier place of the page that it speaks of, and Show shows the text', () {
      s.typed('A', 'one');
      Seen offer(Set<String> words, {Set<String>? ever}) => Seen(shownEarlier: words, ever: ever);
      expect(s.verdict({'A': offer({'one'}, ever: {'one'}), 'B': offer({}, ever: {}), 'drive': offer({}, ever: {})}), isEmpty,
          reason: 'B never had it, and the offer does not travel');
      expect(s.verdict({'A': offer({'one'}, ever: {'one'}), 'B': offer({}, ever: {'one'}), 'drive': offer({}, ever: {})}), ['goneOnOne one on B']);
      expect(s.verdict({'A': offer({'two'}, ever: {'one'}), 'B': offer({}, ever: {})}), ['gone one'], reason: 'Show has other text');
      expect(s.verdict({'A': const Seen(live: {'one': 1}, shownEarlier: {'one'}), 'B': offer({}, ever: {})}), ['goneOnOne one on B'],
          reason: 'it is on the page, and that does travel');
    });

    test('a run also fails for what cannot be judged, not for what is only counted', () {
      expect(Kind.values.where((k) => !k.failsRun), [
        Kind.goneUnseen, Kind.goneBoxUnseen, Kind.goneWithBox, Kind.goneTitle, Kind.askedDeletion, Kind.askedAgain, //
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

  group('text that a file took out of turn', () {
    // A has "old", then saves "new" beside it. B never has "new". All of it is in
    // the box "x", unless a test gives the boxes.
    late TakenWords t;
    var clock = 0;
    final views = <String, PageView>{};
    DateTime time(int n) => DateTime.utc(2026).add(Duration(seconds: n));
    BoxView box(String id, String words, {int? at, List<VersionView> versions = const [], String? rev, String? from}) => BoxView(
      id, 'note', _Story._split(words), versions, //
      isSealed: false, time: at == null ? null : time(at), rev: rev, ancestorRev: from,
    );
    VersionView offer(String words, {int? at, String? rev}) => VersionView(
      {..._Story._split(words)}, const [], words: _Story._split(words), time: at == null ? null : time(at), rev: rev, //
    );
    PageView view(Set<String> words) => PageView([box('x', words.join(' '), at: ++clock)]);

    // What a device shows is its last file, or "words" typed since.
    final shows = <String, PageView>{};
    void fresh() {
      t = TakenWords();
      clock = 0;
      views.clear();
      shows.clear();
    }

    void sees(String device, Set<String> words, {bool isIdle = true}) {
      final was = shows[device];
      final now = was != null && was.all.length == words.length && was.all.containsAll(words) ? was : view(words);
      t.sees(device, words, shows: [shows[device] = now], isIdle: isIdle);
    }

    void savesPage(String device, String text, PageView page) {
      views[text] = shows[device] = page;
      t
        ..sees(device, page.all, shows: [page], isIdle: true)
        ..has(device, text, page);
    }

    void saves(String device, String text, Set<String> words) => savesPage(device, text, view(words));

    void came(String device, String text, Turn turn, {int? at}) =>
        t.came(device, text, views[text] ?? view(const {}), turn, showed: [?shows[device]], time: time(at ?? ++clock));

    void comesPage(String device, String text, {Turn turn = Turn.outOfTurn, int? at}) {
      came(device, text, turn, at: at);
      final page = shows[device] = views[text]!;
      t
        ..has(device, text, page)
        ..sees(device, page.all, shows: [page], isIdle: true);
    }

    void comes(String device, String text, Set<String> words, [Turn turn = Turn.outOfTurn]) {
      views[text] ??= view(words);
      comesPage(device, text, turn: turn);
    }

    setUp(() {
      fresh();
      final start = view({'old'});
      for (final d in ['A', 'B']) {
        savesPage(d, 'start', start);
      }
    });

    test('its writer never had it and wrote later', () {
      saves('A', 'a1', {'old', 'new'});
      saves('B', 'b1', {'old', 'b'});
      comes('A', 'b1', {'old', 'b'});
      expect(t.wayOf('new'), Way.unseen);
      expect(t.wayOf('old'), isNull);
    });

    test('its writer had it in a file', () {
      saves('A', 'a1', {'old', 'new'});
      comes('B', 'a1', {'old', 'new'}, Turn.ordinary);
      saves('B', 'b1', {'old', 'b'});
      comes('A', 'b1', {'old', 'b'});
      expect(t.wayOf('new'), isNull);
    });

    test('its writer had it in a file, and lost it in such a way only later', () {
      saves('A', 'a1', {'old', 'new'});
      comes('B', 'a1', {'old', 'new'}, Turn.ordinary);
      saves('B', 'b1', {'old', 'b'});
      saves('B', 'b2', {'old', 'new', 'again'});
      saves('C', 'c1', {'old', 'c'});
      comes('B', 'c1', {'old', 'c'});
      comes('A', 'b1', {'old', 'b'});
      expect(t.wayOf('new'), isNull);
    });

    test('no box showed it, only the list of kept edits', () {
      saves('A', 'a1', {'old'});
      t.has('A', 'kept', view({'new'}));
      t.sees('A', {'old', 'new'}, isIdle: true, shows: [shows['A']!]);
      saves('B', 'b1', {'old', 'b'});
      comes('A', 'b1', {'old', 'b'});
      expect(t.wayOf('new'), isNull);
    });

    test('it was written before the word was saved', () {
      saves('B', 'b1', {'old', 'b'});
      saves('A', 'a1', {'old', 'new'});
      comes('A', 'b1', {'old', 'b'});
      expect(t.wayOf('new'), isNull);
    });

    test('an older file of its own', () {
      saves('A', 'a1', {'old', 'new'});
      comes('A', 'start', {'old'});
      expect(t.wayOf('new'), isNull);
    });

    test('by ordinary delivery: no, and from an overwriting drive told apart', () {
      saves('A', 'a1', {'old', 'new'});
      saves('B', 'b1', {'old', 'b'});
      comes('A', 'b1', {'old', 'b'}, Turn.ordinary);
      expect(t.wayOf('new'), isNull);
      saves('A', 'a2', {'old', 'b', 'next'});
      saves('B', 'b2', {'old', 'b', 'c'});
      comes('A', 'b2', {'old', 'b', 'c'}, Turn.overwriting);
      expect(t.wayOf('next'), Way.overwritten);
    });

    test('a file nobody is known to have written', () {
      saves('A', 'a1', {'old', 'new'});
      comes('A', 'made up', {'old'});
      expect(t.wayOf('new'), isNull);
    });

    test('with another file that has it, or an ordinary one without it', () {
      saves('A', 'a1', {'old', 'new'});
      saves('B', 'b1', {'old', 'b'});
      came('A', 'a1', Turn.ordinary);
      comes('A', 'b1', {'old', 'b'});
      expect(t.wayOf('new'), isNull);
      saves('A', 'a2', {'old', 'next'});
      saves('B', 'b2', {'old', 'c'});
      came('A', 'start', Turn.ordinary);
      comes('A', 'b2', {'old', 'c'});
      expect(t.wayOf('next'), isNull);
    });

    test('it was still there once the file was taken in: what lost it came later', () {
      saves('A', 'a1', {'old', 'new'});
      saves('B', 'b1', {'old', 'b'});
      came('A', 'b1', Turn.outOfTurn);
      sees('A', {'old', 'new'}, isIdle: false);
      sees('A', {'old', 'new'});
      sees('A', {'old', 'b'});
      expect(t.wayOf('new'), isNull);
    });

    test('while there is work left the file may still take it', () {
      saves('A', 'a1', {'old', 'new'});
      saves('B', 'b1', {'old', 'b'});
      came('A', 'b1', Turn.outOfTurn);
      sees('A', {'old', 'new'}, isIdle: false);
      sees('A', {'old', 'b'});
      expect(t.wayOf('new'), Way.unseen);
    });

    test('from there to a device that had it, and not when that one lost it by itself', () {
      for (final losesIt in [false, true]) {
        fresh();
        saves('A', 'a1', {'new'});
        saves('B', 'b1', {'b'});
        comes('C', 'a1', {'new'}, Turn.ordinary);
        if (losesIt) sees('C', const {});
        comes('A', 'b1', {'b'});
        saves('A', 'a2', {'b', 'more'});
        comes('C', 'a2', {'b', 'more'}, Turn.ordinary);
        expect(t.wayOf('new'), losesIt ? isNull : Way.unseen);
      }
    });

    test('back again, and then lost another way', () {
      saves('A', 'a1', {'old', 'new'});
      saves('B', 'b1', {'old', 'b'});
      comes('A', 'b1', {'old', 'b'});
      sees('A', {'old', 'new'});
      sees('A', {'old'});
      expect(t.wayOf('new'), isNull);
    });

    group('which something shows to be old', () {
      // A file that takes "new" from the box "x" of A, as above, and holds "y" too.
      void story({String y = 'b', bool hadIt = false, int at = 50}) {
        savesPage('A', 'a0', PageView([box('x', 'old', at: 1), box('y', 'first', at: 2)]));
        savesPage('A', 'a1', PageView([box('x', 'old new', at: 10), box('y', 'second', at: 11)]));
        savesPage('B', 'b1', PageView([box('x', 'old b', at: at), box('y', y, at: 51)]));
        if (hadIt) comesPage('A', 'b1', turn: Turn.ordinary);
        if (hadIt) savesPage('A', 'a2', PageView([box('x', 'old new', at: 60), box('y', 'third', at: 61)]));
        comesPage('A', 'b1');
      }

      test('nothing does', () {
        for (final y in ['b', 'second']) {
          fresh();
          story(y: y);
          expect(t.wayOf('new'), Way.unseen, reason: 'a version A never had, or the one it has');
        }
      });

      test('the device had that file', () {
        story();
        expect(t.wayOf('new'), Way.unseen);
        fresh();
        savesPage('B', 'b1', PageView([box('x', 'old b', at: 50)]));
        comesPage('A', 'b1', turn: Turn.ordinary);
        // The box has other words since, and then the same ones, but for "new".
        savesPage('A', 'a1', PageView([box('x', 'old b', at: 30), box('z', 'new', at: 31)]));
        comesPage('A', 'b1');
        expect(t.wayOf('new'), isNull);
      });

      test('the device had that file, or its version of a box, only until it was merged at once', () {
        for (final again in ['b1', 'b2', 'b3']) {
          fresh();
          savesPage('A', 'a1', PageView([box('x', 'old', at: 10), box('y', 'second', at: 11)]));
          savesPage('B', 'b1', PageView([box('x', 'old', at: 10), box('y', 'b', at: 12)]));
          came('A', 'b1', Turn.ordinary);
          savesPage('A', 'a2', PageView([box('x', 'old new', at: 20), box('y', 'second b', at: 21)]));
          savesPage('B', 'b2', PageView([box('x', 'old more', at: 50), box('y', 'b', at: 12)]));
          savesPage('B', 'b3', PageView([box('x', 'old most', at: 50), box('y', 'c', at: 51)]));
          comesPage('A', again);
          expect(t.wayOf('new'), again == 'b3' ? Way.unseen : isNull, reason: again);
        }
      });

      test('the whole box goes with a file that it had only so', () {
        savesPage('B', 'b1', PageView([box('x', 'b', at: 5)]));
        came('A', 'b1', Turn.ordinary);
        savesPage('A', 'a1', PageView([box('x', 'b', at: 5), box('z', 'new', at: 10)]));
        comesPage('A', 'b1', at: 50);
        expect(t.wayOf('new'), isNull);
      });

      test('it holds another box in a version the device had and replaced', () {
        story(y: 'first');
        expect(t.wayOf('new'), isNull);
      });

      test('it holds the box as it was before the word was typed there, while the file waited', () {
        savesPage('A', 'a1', PageView([box('x', 'old new', at: 10), box('y', 'first', at: 2)]));
        savesPage('B', 'b1', PageView([box('x', 'old b', at: 50), box('y', 'first', at: 2)]));
        came('A', 'b1', Turn.outOfTurn);
        t.sees('A', {'old', 'new', 'next'}, isIdle: false, shows: [PageView([box('x', 'old new', at: 10), box('y', 'next', at: 20)])]);
        t.sees('A', {'old', 'b', 'first'}, isIdle: true, shows: [views['b1']!]);
        expect(t.wayOf('new'), isNull);
      });

      test('a version the device had only as an offer', () {
        savesPage('A', 'a1', PageView([
          box('x', 'old new', at: 10),
          box('y', 'second', at: 11, versions: [VersionView({'first'}, const [], words: const ['first'], time: time(2))]),
        ]));
        savesPage('B', 'b1', PageView([box('x', 'old b', at: 50), box('y', 'first', at: 2)]));
        comesPage('A', 'b1');
        expect(t.wayOf('new'), isNull);
      });

      test("its version of the word's box is not stamped later", () {
        for (final (at, way) in [(9, null), (10, null), (11, Way.unseen)]) {
          fresh();
          story(at: at);
          expect(t.wayOf('new'), way, reason: '$at');
        }
      });

      test('later than the offer that held the word, but not than what the box shows', () {
        for (final (at, way) in [(5, null), (15, null), (25, Way.unseen)]) {
          fresh();
          savesPage('A', 'a1', PageView([
            box('x', 'old', at: 20, versions: [VersionView({'new'}, const [], words: const ['new'], time: time(10))]),
          ]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: at)]));
          comesPage('A', 'b1');
          expect(t.wayOf('new'), way, reason: '$at');
        }
      });

      test('later than what the box shows, but not than the offer that held the word', () {
        for (final (at, way) in [(15, null), (25, Way.unseen)]) {
          fresh();
          savesPage('A', 'a1', PageView([
            box('x', 'old', at: 10, versions: [VersionView({'new'}, const [], words: const ['new'], time: time(20))]),
          ]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: at)]));
          comesPage('A', 'b1');
          expect(t.wayOf('new'), way, reason: '$at');
        }
      });

      test("its version of the word's box was made from one that was replaced", () {
        for (final (from, way) in [('r0', null), ('r1', Way.unseen), ('r1m', Way.unseen), ('b0', Way.unseen), (null, Way.unseen)]) {
          fresh();
          savesPage('A', 'a0', PageView([box('x', 'old', at: 1, rev: 'r0')]));
          savesPage('A', 'a1', PageView([box('x', 'old new', at: 10, rev: 'r1')]));
          // Only moved: what was made from the one before was made from this text.
          savesPage('A', 'a2', PageView([box('x', 'old new', at: 10, rev: 'r1m')]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: 50, rev: 'b1', from: from)]));
          comesPage('A', 'b1');
          expect(t.wayOf('new'), way, reason: '$from');
        }
      });

      test('the same, replaced while the file waited', () {
        savesPage('A', 'a1', PageView([box('x', 'old new', at: 10, rev: 'r1')]));
        savesPage('B', 'b1', PageView([box('x', 'old b', at: 50, rev: 'b1', from: 'r1')]));
        came('A', 'b1', Turn.outOfTurn);
        t.sees('A', {'old', 'new', 'next'}, isIdle: false, shows: [PageView([box('x', 'old new next', at: 20, rev: 'r2')])]);
        t.sees('A', {'old', 'b'}, isIdle: true, shows: [views['b1']!]);
        expect(t.wayOf('new'), isNull);
      });

      test('made from an offered version: only once it is offered no more, or if it was shown before', () {
        for (final (wasShown, isOffered, way) in [(false, true, Way.unseen), (true, true, null), (false, false, null)]) {
          fresh();
          if (wasShown) savesPage('A', 'a0', PageView([box('x', 'first', at: 2, rev: 'r0')]));
          savesPage('A', 'a1', PageView([box('x', 'old', at: 10, rev: 'r1', versions: [offer('first', at: 2, rev: 'r0')])]));
          savesPage('A', 'a2', PageView([
            box('x', 'old new', at: 11, rev: 'r2', versions: [if (isOffered) offer('first', at: 2, rev: 'r0')]),
          ]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: 50, rev: 'b1', from: 'r0')]));
          comesPage('A', 'b1');
          expect(t.wayOf('new'), way, reason: '$wasShown $isOffered');
        }
      });

      test('a box without a stamp, here or there', () {
        for (final (here, there) in [(null, 50), (10, null)]) {
          fresh();
          savesPage('A', 'a1', PageView([box('x', 'old new', at: here)]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: there)]));
          comesPage('A', 'b1');
          expect(t.wayOf('new'), isNull);
        }
      });

      test('the same for a drive that overwrites', () {
        for (final (at, y, way) in [(50, 'b', Way.overwritten), (9, 'b', null), (50, 'first', null)]) {
          fresh();
          savesPage('A', 'a0', PageView([box('x', 'old', at: 1), box('y', 'first', at: 2)]));
          savesPage('A', 'a1', PageView([box('x', 'old new', at: 10), box('y', 'second', at: 11)]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: at), box('y', y, at: 51)]));
          comesPage('A', 'b1', turn: Turn.overwriting);
          expect(t.wayOf('new'), way, reason: '$at $y');
        }
      });

      test('it went on to a device whose box is stamped later', () {
        for (final (at, way) in [(70, null), (20, Way.unseen)]) {
          fresh();
          savesPage('A', 'a1', PageView([box('x', 'old new', at: 10)]));
          comesPage('C', 'a1', turn: Turn.ordinary);
          savesPage('C', 'c1', PageView([box('x', 'old new more', at: at)]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: 50)]));
          comesPage('A', 'b1');
          savesPage('A', 'a2', PageView([box('x', 'old b', at: 50), box('y', 'y', at: 60)]));
          comesPage('C', 'a2', turn: Turn.ordinary);
          expect(t.wayOf('new'), way, reason: '$at');
        }
      });

      test('it went on to a device that can tell', () {
        for (final (y, way) in [('first', null), ('second', Way.unseen)]) {
          fresh();
          savesPage('A', 'a1', PageView([box('x', 'old new', at: 10)]));
          savesPage('C', 'c0', PageView([box('x', 'old new', at: 10), box('y', 'first', at: 2)]));
          savesPage('C', 'c1', PageView([box('x', 'old new', at: 10), box('y', 'second', at: 20)]));
          savesPage('B', 'b1', PageView([box('x', 'old b', at: 50)]));
          comesPage('A', 'b1');
          savesPage('A', 'a2', PageView([box('x', 'old b', at: 50), box('y', y, at: 60)]));
          comesPage('C', 'a2', turn: Turn.ordinary);
          expect(t.wayOf('new'), way, reason: y);
        }
      });
    });

    group('a whole box that a file lacks', () {
      // B's file has no "z". It was written before A put "new" there.
      void story({int? z = 10, int at = 50, Turn turn = Turn.outOfTurn, String x = 'old b', bool hadIt = false}) {
        fresh();
        savesPage('A', 'a0', PageView([box('x', 'old', at: 1)]));
        savesPage('B', 'b1', PageView([box('x', x, at: 7)]));
        if (hadIt) comesPage('A', 'b1', turn: Turn.ordinary);
        savesPage('A', 'a1', PageView([box('x', hadIt ? x : 'now', at: 6), box('z', 'new', at: z)]));
        comesPage('A', 'b1', turn: turn, at: at);
      }

      test('and that nothing shows to be old', () {
        story();
        expect(t.wayOf('new'), Way.wholeBox);
        story(z: null);
        expect(t.wayOf('new'), Way.wholeBox, reason: 'the box has no stamp to compare with');
      });

      test('with a file time earlier than the box', () {
        story(at: 9);
        expect(t.wayOf('new'), isNull);
        story(at: 10);
        expect(t.wayOf('new'), Way.wholeBox);
      });

      test('the device had that file', () {
        story(hadIt: true);
        expect(t.wayOf('new'), isNull);
      });

      test('with another box in a version that was replaced', () {
        story(x: 'old');
        expect(t.wayOf('new'), isNull);
      });

      // B's file has no "z", and another "x" than A has.
      void other({int? here = 6, int? there, String? from, String y = 'now'}) {
        fresh();
        savesPage('A', 'a0', PageView([box('x', 'old', at: 1, rev: 'r0')]));
        savesPage('B', 'b1', PageView([box('x', y, at: there, rev: 'b1', from: from)]));
        savesPage('A', 'a1', PageView([box('x', 'now', at: here, rev: 'r1'), box('z', 'new', at: 10)]));
        comesPage('A', 'b1', at: 50);
      }

      test('with another box that differs and is stamped no later', () {
        for (final (there, way) in [(5, null), (6, null), (7, Way.wholeBox)]) {
          other(there: there, y: 'b');
          expect(t.wayOf('new'), way, reason: '$there');
        }
        other(there: 5);
        expect(t.wayOf('new'), Way.wholeBox, reason: 'it does not differ');
        other(there: 5, here: null, y: 'b');
        expect(t.wayOf('new'), Way.wholeBox, reason: 'nothing to compare with');
      });

      test('with another box that was made from a replaced version', () {
        for (final (from, way) in [('r0', null), ('r1', Way.wholeBox), ('b0', Way.wholeBox)]) {
          other(there: 20, from: from, y: 'b');
          expect(t.wayOf('new'), way, reason: from);
        }
      });

      test('by ordinary delivery, also of a drive that overwrites', () {
        for (final turn in [Turn.ordinary, Turn.overwriting]) {
          story(turn: turn);
          expect(t.wayOf('new'), isNull);
        }
      });

      test('words that went from a box that is still there are not that', () {
        fresh();
        savesPage('B', 'b1', PageView([box('z', 'b', at: 50)]));
        savesPage('A', 'a1', PageView([box('z', 'new', at: 10)]));
        comesPage('A', 'b1');
        expect(t.wayOf('new'), isNull, reason: 'the file was written first, and has the box');
      });

      test('from one of two boxes, and the other is still there', () {
        fresh();
        savesPage('B', 'b1', PageView([box('z', 'b', at: 5)]));
        savesPage('A', 'a1', PageView([box('y', 'new', at: 10), box('z', 'new', at: 10)]));
        comesPage('A', 'b1', at: 50);
        expect(t.wayOf('new'), isNull);
      });
    });

    test('a page file says which version a box was made from', () {
      Map<String, Object?> node(String rev, String baseRev, [List<Object?> conflicts = const []]) => {
        'id': 'x',
        'text': '',
        'noted': {'type': 'note', 'rev': rev, 'baseRev': baseRev, 'conflicts': conflicts},
      };
      final b = PageView.read(jsonEncode({
        'nodes': [node('r2', 'r1', [{'node': node('r0', 'r')}])],
      })).boxes.single;
      expect((b.rev, b.ancestorRev, b.versions.single.rev), ('r2', 'r1', 'r0'));
      final own = PageView.read(jsonEncode({'nodes': [node('r2', 'r2')]})).boxes.single;
      expect(own.ancestorRev, isNull, reason: 'its own revision says nothing');
    });

    test('the judge counts it apart, but not what only a listed file has', () {
      s.typed('A', 'one');
      List<String> verdict(Map<String, Seen> places, Way? way) =>
          [for (final f in s.judge.verdict(places, unseen: (_) => way)) '$f'];
      expect(verdict({'A': _nothing}, Way.unseen), ['goneUnseen one']);
      expect(verdict({'A': _nothing}, Way.wholeBox), ['goneBoxUnseen one']);
      expect(verdict({'A': _nothing}, Way.overwritten), ['goneUnseen one ($byOverwriting)']);
      expect(verdict({'A': _nothing}, null), ['gone one']);
      expect(verdict({'A': const Seen(listed: {'one'})}, Way.unseen), ['gone one ($onlyInListed)']);
      expect(verdict({'A': _nothing, 'B': _on(['one'])}, Way.unseen), ['goneOnOne one on A']);
    });
  });

  group('text typed in an encrypted box, and the Undo of making it', () {
    // "one" is what the box was made with, "two" was typed in it since.
    void undo({String withBox = 'two', String gone = 'one'}) => s.judge.undid('A',
        box: 'X', away: ['one', 'two'], back: const [], gone: _Story._split(gone), withBox: _Story._split(withBox));
    setUp(() {
      s.judge
        ..act('A', typed: ['one'], box: 'X')
        ..act('A', typed: ['two'], box: 'X')
        ..quiet('A');
      s.sync('A', 'B');
    });

    test('goes with the box', () {
      undo();
      expect(s.all(_nothing), ['goneWithBox two']);
    });

    test('went, and not with the box', () {
      undo(withBox: '');
      expect(s.all(_nothing), ['gone two']);
    });

    test('what was moved into the box is moved there until an Undo brings it back', () {
      final by = s.judge.act('A');
      s.judge.copied(['one'], from: 'X', to: 'Y', by: by, leaves: true);
      expect(s.judge.isStillMovedTo('one', 'Y'), isTrue);
      s.judge.undid('A', box: 'X', away: const [], back: const [], gone: const [], moved: ['one']);
      expect(s.judge.isStillMovedTo('one', 'Y'), isFalse);
      expect(s.judge.isStillMovedTo('two', 'X'), isFalse);
    });

    test('what the box held before must be back', () {
      undo(gone: '');
      expect(s.all(_nothing), ['gone one', 'goneWithBox two']);
    });

    test('there again by Undo or Redo is enough, before anything is saved', () {
      undo();
      s.judge.undid('A', box: 'X', away: const [], back: ['one', 'two'], gone: const []);
      expect(s.all(_nothing), ['gone one', 'gone two']);
    });

    test('there again after Redo, or on a device that heard of the Undo, and lost then', () {
      undo();
      s.judge.undid('A', box: 'X', away: const [], back: ['one', 'two'], gone: const []);
      s.judge.shown('A', ['one', 'two']);
      expect(s.all(_nothing), ['gone one', 'gone two']);
      undo();
      s.judge.shown('B', ['two']);
      expect(s.all(_nothing), ['goneWithBox two'], reason: 'B has not heard of it yet');
      s.sync('A', 'B');
      s.judge.shown('B', ['two']);
      expect(s.all(_nothing), ['gone two']);
    });
  });

  group('a question after a deletion', () {
    final time = DateTime.utc(2026);
    final before = time.subtract(const Duration(seconds: 1)), after = time.add(const Duration(seconds: 1));
    Kind kind(List<({bool wasHere, DateTime? time})> without, {bool isDeletion = true, bool hasTime = true}) =>
        kindOfQuestion(isDeletion: isDeletion, boxTime: hasTime ? time : null, without: without);

    test('a file had here before, or one older than the box by its time', () {
      expect(kind([(wasHere: true, time: after)]), Kind.askedDeletion);
      expect(kind([(wasHere: false, time: before)]), Kind.askedDeletion);
    });

    test('every other question should not be', () {
      expect(kind([(wasHere: false, time: after)]), Kind.asked, reason: 'a new and later file');
      expect(kind([(wasHere: false, time: time)]), Kind.asked, reason: 'as old as the box');
      expect(kind([(wasHere: true, time: before)], isDeletion: false), Kind.asked, reason: 'not about a deletion');
      expect(kind(const []), Kind.asked, reason: 'no file came without the box');
      expect(kind([(wasHere: false, time: before)], hasTime: false), Kind.asked, reason: 'the box has no time');
      expect(kind([(wasHere: true, time: null), (wasHere: false, time: after)]), Kind.asked, reason: 'another file');
    });
  });

  group('the whole model against a stand-in for a device', () {
    MakeDevices fakes([FakeFault? fault]) => (plan, pages) async {
      final ids = FakeIds();
      final files = {for (final e in pages.entries) e.key: FakeDevice.file(ids, e.value)};
      return [for (var d = 0; d < plan.devices; d++) FakeDevice('ABC'[d], ids, files, fault: fault, ahead: Duration(seconds: plan.clocks.elementAtOrNull(d) ?? 0))];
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

    // Random runs seldom undo a step whose box another device changed since (about
    // one seed in 500): takesOthersToo has a test of its own below.
    for (final fault in FakeFault.values.where((f) => f != FakeFault.takesOthersToo)) {
      test('a device that ${fault.name} is found within 100 seeds', () async {
        // A version behind another version needs a third device.
        final devices = fault == FakeFault.settlesNestedUnseen ? 3 : 2;
        var found = 0;
        for (var seed = 1; seed <= 100 && found == 0; seed++) {
          final plan = Plan.ofSeed(seed, devices: devices, isAlone: const {FakeFault.asksForNothing, FakeFault.asksAboutDeletion}.contains(fault));
          final r = await runPlan(plan, fakes(fault));
          final isFound = switch (fault) {
            FakeFault.asksForNothing => r.has(Kind.asked),
            FakeFault.losesTitle => r.has(Kind.goneTitle),
            FakeFault.undoTakesBox => r.has(Kind.goneWithBox),
            FakeFault.asksAboutDeletion => r.has(Kind.askedDeletion),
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

    test('an Undo of an encrypted box is counted apart only when Redo brings back what was typed in it', () async {
      for (final (fault, kind) in [(FakeFault.undoTakesBox, Kind.goneWithBox), (FakeFault.redoForgetsTyping, Kind.gone)]) {
        final w = await VersionsWorld.start(const Plan(steps: []), fakes(fault));
        final box = await w.insert(0, BoxKind.encrypted);
        final word = await w.type(0, box);
        await w.undo(0);
        final r = await w.verdict(cameToRest: await w.finish());
        expect([for (final f in r.findings) (f.finding.kind, f.finding.word)], [(kind, word)], reason: r.describe());
      }
    });

    test('the same for Redo that deletes it again, only when Undo brings back what was typed in between', () async {
      for (final (fault, kind) in [(FakeFault.undoTakesBox, Kind.goneWithBox), (FakeFault.redoForgetsTyping, Kind.gone)]) {
        final w = await VersionsWorld.start(const Plan(steps: []), fakes(fault));
        final box = await w.insert(0, BoxKind.encrypted);
        await w.delete(0, box);
        await w.undo(0);
        final word = await w.type(0, box);
        await w.redo(0);
        final r = await w.verdict(cameToRest: await w.finish());
        // What it held when it was deleted is the person's to delete again.
        expect([for (final f in r.findings) (f.finding.kind, f.finding.word)], [(kind, word)], reason: r.describe());
      }
    });

    test('the same when all its text was typed over, back and forth', () async {
      for (final isDeleted in [false, true]) {
        final w = await VersionsWorld.start(const Plan(steps: []), fakes(FakeFault.undoTakesBox));
        final box = await w.insert(0, BoxKind.encrypted);
        if (isDeleted) {
          await w.delete(0, box);
          await w.undo(0);
        }
        final word = await w.typeOver(0, box);
        final (take, back) = isDeleted ? (w.redo, w.undo) : (w.undo, w.redo);
        await take(0);
        await back(0);
        await take(0);
        final r = await w.verdict(cameToRest: await w.finish());
        expect([for (final f in r.findings) (f.finding.kind, f.finding.word)], [(Kind.goneWithBox, word)], reason: r.describe());
      }
    });

    test('a Redo that also takes text the box held, which nobody typed here, is not excused for that', () async {
      final w = await VersionsWorld.start(const Plan(steps: []), fakes(FakeFault.takesOthersToo));
      final box = await w.insert(0, BoxKind.encrypted);
      await w.deliver(0);
      await w.deliver(1);
      await w.delete(0, box);
      await w.undo(0);
      final others = await w.type(1, box);
      for (final d in [0, 1, 0]) {
        await w.deliver(d);
      }
      final mine = await w.type(0, box);
      await w.redo(0);
      final r = await w.verdict(cameToRest: await w.finish());
      expect({for (final f in r.findings) (f.finding.kind, f.finding.word)}, {(Kind.gone, others), (Kind.goneWithBox, mine)},
          reason: r.describe());
    });

    test('a deletion is asked about: counted apart only from a device whose clock is behind', () async {
      for (final (clocks, kind) in [([0, -3600], Kind.askedDeletion), ([-3600, -3600], Kind.asked), ([0, 0], Kind.asked)]) {
        final w = await VersionsWorld.start(Plan(isAlone: true, clocks: clocks, steps: const []), fakes(FakeFault.asksAboutDeletion));
        await w.step(const Step(0, StepKind.type));
        await w.step(const Step(1, StepKind.delete));
        await w.step(const Step(0, StepKind.save));
        final r = await w.verdict(cameToRest: true);
        expect([for (final f in r.findings) f.finding.kind], [kind], reason: r.describe());
      }
    });

    test('a second file counts only when the page speaks of it and Show has the text, for every device', () async {
      for (final (shown, kinds) in [
        ((int d) => 'wA90x', isEmpty),
        ((int d) => 'wA91x', [Kind.gone]),
        ((int d) => d == 0 ? 'wA90x' : 'wA91x', [Kind.onlyListed, Kind.onlyListed]),
        ((int d) => null, [Kind.gone]),
      ]) {
        final w = await VersionsWorld.start(const Plan(steps: []), fakes());
        String file(String word) => FakeDevice.file(FakeIds(), [(id: 'x', type: 'note', words: [word], isSealed: false, other: const [])]);
        const path = 'b/$firstPage.canvas';
        for (final (d, device) in w.devices.cast<FakeDevice>().indexed) {
          device.spare = {path: w.drive[path] = file('wA90x')};
          if (shown(d) case final word?) device.shownThere = {path: file(word)};
        }
        w.judges[firstPage]!
          ..act('A', typed: ['wA90x'])
          ..quiet('A');
        final r = await w.verdict(cameToRest: true);
        expect([for (final f in r.findings) f.finding.kind], kinds, reason: r.describe());
      }
    });

    test('an earlier place counts when the page speaks of it, on each device that had the text', () async {
      for (final (shown, kinds) in [
        ((int d) => 'word', isEmpty),
        ((int d) => 'other', [Kind.gone]),
        ((int d) => d == 0 ? 'word' : null, [Kind.goneOnOne]),
        ((int d) => null, [Kind.gone]),
      ]) {
        final w = await VersionsWorld.start(const Plan(steps: []), fakes(FakeFault.takesOlderFile));
        final old = w.drive['p/$firstPage.canvas']!;
        final word = await w.type(0, VersionsWorld.noteBox);
        for (final d in [0, 1]) {
          await w.deliver(d);
        }
        final text = w.drive['p/$firstPage.canvas']!;
        // Every device loses it, and may offer it from the place the page had before.
        for (final d in [0, 1]) {
          await w.older(d, 'p/$firstPage.canvas', old);
          final device = w.devices[d] as FakeDevice;
          if (shown(d) case final what?) device.shownThere = {'b/$firstPage.canvas': what == 'word' ? text : old};
        }
        w.drive['p/$firstPage.canvas'] = old;
        final r = await w.verdict(cameToRest: true);
        expect([for (final f in r.findings) if (f.finding.word == word) f.finding.kind], kinds, reason: r.describe());
      }
    });

    test('an encrypted box that Redo brings back on a blocked page is there again', () async {
      final w = await VersionsWorld.start(const Plan(steps: []), fakes(FakeFault.undoTakesBox));
      final box = await w.insert(0, BoxKind.encrypted);
      final word = await w.type(0, box);
      await w.block(0, isBlocked: true);
      await w.undo(0);
      expect(w.judges[firstPage]!.verdict({'A': _nothing}).map((f) => '$f'), contains('goneWithBox $word'));
      await w.redo(0);
      expect(w.judges[firstPage]!.verdict({'A': _nothing}).map((f) => '$f'), contains('gone $word'));
    });

    test('a file that is only listed tells its device nothing', () async {
      for (final isListed in [false, true]) {
        final w = await VersionsWorld.start(const Plan(steps: []), fakes());
        await w.type(0, VersionsWorld.noteBox);
        final text = w.devices[0].read('p/$firstPage.canvas')!;
        if (isListed) (w.devices[1] as FakeDevice).spare = {'b/$firstPage.canvas': ''};
        await w.older(1, isListed ? 'b/$firstPage.canvas' : 'p/$firstPage.canvas', text);
        expect(w.judges[firstPage]!.vectorOf('B')['A'], isListed ? 1 : 2);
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
