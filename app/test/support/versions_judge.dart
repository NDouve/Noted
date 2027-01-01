// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The judge of the versions model. It knows one rule, from the user's side:
//
//   Text that was shown or saved on a device is afterwards on the page, offered
//   as a conflict, or was settled by a choice someone made. Nothing else
//   happens to it.
//
// It knows nothing of how Noted merges, saves or recovers. It is told what
// people did ([VersionsJudge.act]), what each device received
// ([VersionsJudge.received]) and what can be seen at the end
// ([VersionsJudge.verdict]). Each typed piece of text is a word that occurs
// nowhere else.
//
// When a word is owed:
//  - It is owed from the moment it was shown to somebody other than the typist
//    as text that came back or arrived ([VersionsJudge.shown]), or that it could
//    have been saved ([VersionsJudge.quiet]). The world calls `quiet` when a
//    device has nothing left to do: every timer that was due has fired and every
//    write has ended, so an ordinary save, or the kept edit made when the page
//    was left, is finished. A word typed after the last quiet moment and gone in
//    a crash isn't owed; one that shows after the crash is owed again
//    ([VersionsJudge.crashed]).
//  - It stops being owed only when a person removed it: typed over it, deleted
//    its box, or turned its version down where it was offered.
//  - Two people at once. A removal doesn't count while somebody *chose* to keep
//    the word without the remover knowing: at the same time, or after it. To
//    choose is to pick the version that holds it, or to bring it back with Undo
//    once another device knows it was gone.
//    Having it on the page is not a choice. What a person knew is a version
//    vector that travels with the files.
//  - A word can stand in several boxes: Place both, sealing and encrypting make
//    another ([VersionsJudge.copied]). Each is judged apart, so deleting one
//    doesn't excuse losing the other. But the word is lost only when it shows
//    nowhere: while one is there, the loss of another isn't seen.
//
// Four things are counted apart, and a run doesn't fail for them:
//  - [Kind.goneUnseen] and [Kind.goneBoxUnseen]: a file that came out of turn took
//    the word, or the whole box, and nothing shows that file to be old
//    (versions_taken.dart).
//  - [Kind.goneWithBox]: the word was typed into a box after that was made
//    encrypted, and the Undo of that making took it, and Redo brings it back. Or
//    it was typed after the box's deletion was undone, Redo deleted it again, and
//    Undo brings it back.
//  - [Kind.askedDeletion] ([kindOfQuestion]).
//
// What a device received counts from when Noted read the file into the page; a
// second file of the page that it only lists isn't read.

import 'versions_taken.dart';

/// What one person did at one moment, on one device.
final class Act {
  Act._(this.device, this.n, this.knew, {this.inDialog = false});

  final String device;

  /// The how manieth act of [device].
  final int n;

  /// The last act of each device that [device] had received.
  final Map<String, int> knew;

  /// Whether it answered a question in the conflict dialog.
  final bool inDialog;

  /// Whether the save it needs could have ended ([VersionsJudge.quiet]), or a
  /// crash already said what is left of it.
  bool isSafe = false;

  bool knows(Act other) => (knew[other.device] ?? 0) >= other.n;

  @override
  String toString() => '$device$n';
}

// One of the boxes a word stands in.
final class _Home {
  _Home(this.madeBy);

  final Act madeBy;
  final Set<Act> keepers = {};
  final Set<Act> removers = {};

  // Removals that Undo took back, with the Undo.
  final Map<Act, Act> undone = {};

  // The Undo that took the whole box, with this in it ([VersionsJudge.undid]).
  Act? wentWithBox;

  void takeBack(bool Function(Act removal) which, Act by) {
    for (final r in removers.where(which).toList()) {
      removers.remove(r);
      undone[r] = by;
    }
  }

  // Nobody took it away, or some choice to keep it stands that nobody took back
  // knowing of it.
  bool get isOwed => removers.isEmpty || keepers.any((k) => removers.every((r) => !r.knows(k)));

  // Owed, and no choice to keep it was made knowing of every removal.
  bool get isContested =>
      removers.isNotEmpty && isOwed && !keepers.any((k) => removers.every((r) => k.knows(r) && !r.knows(k)));
}

final class _Word {
  _Word(this.typed, {required this.isTitle});

  final Act typed;
  final bool isTitle;
  bool isOwed = false;

  // By box; one under '' until somebody copies it, wherever it stands.
  late final Map<String, _Home> homes = {'': _Home(typed)};

  Iterable<_Home> at(String box) => homes.containsKey(box) ? [homes[box]!] : homes.values;
}

/// What can be seen in one place at the end of a run: on a device, or in the
/// drive's file.
final class Seen {
  const Seen({
    this.live = const {},
    this.offered = const {},
    this.kept = const {},
    this.listed = const {},
    this.shownThere = const {},
    this.shownEarlier = const {},
    this.ever,
    this.turnedDown = const [],
  });

  /// How often each word stands on the page itself.
  final Map<String, int> live;

  /// The words of the recorded versions, at any depth.
  final Set<String> offered;

  /// The words only the list of kept edits holds, as the app shows it.
  final Set<String> kept;

  /// The words of a second file of the page, which the app lists as a duplicate
  /// and leaves as it is. For the drive: of a file every device lists so.
  final Set<String> listed;

  /// The words of such a file that can be read: the page says that there is one
  /// with text it hasn't, and *Show* opens it. For the drive: on every device.
  final Set<String> shownThere;

  /// The same for an earlier place of the page, whose text only this device kept.
  final Set<String> shownEarlier;

  /// Every word it had at some time; null: not known, so it may have had all.
  final Set<String>? ever;

  /// The own words of each offered version, to tell a question asked again.
  final List<Set<String>> turnedDown;

  bool shows(String word) => live.containsKey(word) || offered.contains(word) || shownThere.contains(word) || shownEarlier.contains(word);

  /// Whether only the offer of an earlier place has it.
  bool showsOnlyEarlier(String word) =>
      shownEarlier.contains(word) && !live.containsKey(word) && !offered.contains(word) && !shownThere.contains(word);
}

/// What the end of a run can show. Only [gone] and [goneOnOne] break the rule; a
/// run fails for more, and some things are only counted.
enum Kind {
  /// Owed, and nowhere, or nowhere but in a second file of the page that the app
  /// lists as a duplicate and doesn't show.
  gone(breaksRule: true),

  /// Owed, and missing in one place while another has it.
  goneOnOne(breaksRule: true),

  /// Owed and nowhere: a file took it that came out of turn, whose writer never
  /// had it and wrote after it was saved, and that nothing shows to be old.
  goneUnseen,

  /// Owed and nowhere: gone with its whole box, which a file lacks that came out of
  /// turn and that nothing shows to be old.
  goneBoxUnseen,

  /// Owed and nowhere: typed into an encrypted box since that was made, and gone
  /// with the box by the Undo of its making, or typed since its deletion was
  /// undone, and gone by the Redo of that.
  goneWithBox,

  /// Nowhere but in the list of kept edits.
  onlyKept(failsRun: true),

  /// On this device only in a second file of the page that the app lists as a
  /// duplicate and doesn't show, while another place shows it.
  onlyListed(failsRun: true),

  /// A title somebody gave the page that nobody replaced, and it is nowhere.
  goneTitle,

  /// Typed once and twice on the page, though nobody placed both or copied it.
  doubled(failsRun: true),

  /// The devices never came to rest.
  neverRests(failsRun: true),

  /// An operation threw, or a page can't be opened.
  refused(failsRun: true),

  /// A question where one person used one device after the other.
  asked(failsRun: true),

  /// There too, whether to keep a box that was deleted ([kindOfQuestion]).
  askedDeletion,

  /// Not a fault: a version somebody turned down is offered again.
  askedAgain;

  const Kind({this.breaksRule = false, bool failsRun = false}) : failsRun = failsRun || breaksRule;

  final bool breaksRule;
  final bool failsRun;
}

final class Finding {
  const Finding(this.kind, {this.word, this.place, this.note = ''});

  final Kind kind;
  final String? word;

  /// The device, or `drive`. Null for a word that is nowhere.
  final String? place;
  final String note;

  @override
  String toString() => [kind.name, ?word, if (place != null) 'on $place', if (note.isNotEmpty) '($note)'].join(' ');
}

/// What a question is where one person used one device after the other, and none
/// was needed: [Kind.asked], but for *Keep the box* or *Delete it* about the
/// deleted box itself ([isDeletion]) when the files that came without the box
/// look old: each was on this device before, or has a file time earlier than
/// the time of the box ([boxTime]).
Kind kindOfQuestion({
  required bool isDeletion,
  required DateTime? boxTime,
  required Iterable<({bool wasHere, DateTime? time})> without,
}) {
  bool looksOld(({bool wasHere, DateTime? time}) f) =>
      f.wasHere || (f.time != null && boxTime != null && f.time!.isBefore(boxTime));
  return isDeletion && without.isNotEmpty && without.every(looksOld) ? Kind.askedDeletion : Kind.asked;
}

/// The note of a word of [Kind.goneUnseen] that only a drive took on which the
/// last upload wins.
const byOverwriting = 'by an overwriting drive';

/// The note of a lost word that a listed second file still holds.
const onlyInListed = 'only in a listed second file';

/// Judges one page. See the top of the file.
final class VersionsJudge {
  final Map<String, _Word> _words = {};
  final Map<String, List<Act>> _acts = {};
  final Map<String, Map<String, int>> _knows = {};
  final Set<String> _mayDouble = {};
  final Set<String> _refusedInDialog = {};

  Iterable<String> get words => _words.keys;

  /// A person on [device] did something to [box]: they typed [typed], took away
  /// [removed] and picked [chosen]. A word both removed and chosen was moved:
  /// it is chosen. [inDialog]: [removed] was turned down where it was offered.
  /// [isTitle]: [typed] is the page's title.
  Act act(
    String device, {
    Iterable<String> typed = const [],
    Iterable<String> removed = const [],
    Iterable<String> chosen = const [],
    bool inDialog = false,
    String box = '',
    bool isTitle = false,
  }) {
    final mine = _acts[device] ??= [];
    final knows = _knows[device] ??= {};
    final a = Act._(device, mine.length + 1, Map.of(knows), inDialog: inDialog);
    mine.add(a);
    knows[device] = a.n;
    for (final w in typed) {
      assert(!_words.containsKey(w), 'a word is typed once: $w');
      _words[w] = _Word(a, isTitle: isTitle);
    }
    final kept = chosen.toSet();
    for (final w in kept) {
      for (final h in _at(w, box)) {
        h.keepers.add(a);
      }
    }
    for (final w in removed) {
      if (kept.contains(w)) continue;
      for (final h in _at(w, box)) {
        h.removers.add(a);
      }
      if (inDialog) _refusedInDialog.add(w);
    }
    return a;
  }

  Iterable<_Home> _at(String word, String box) => _words[word]?.at(box) ?? const [];

  /// A person on [device] pressed Undo or Redo: [away] left [box], [back] came
  /// into it, or back among the versions it offers. What this device had chosen
  /// of [away] isn't chosen any more. Of [away], [gone] is what the box neither
  /// shows nor offers now, and what the step itself had put there: the person took
  /// it away. [moved] came into the box from another one, where the step had put
  /// it: this device's taking it out of here is undone, but nobody chose it.
  /// [withBox] went with the whole box, and no step had put it there
  /// ([Kind.goneWithBox]): nobody took it away.
  /// Neither did they choose what they took away and brought back before any other
  /// device heard of it: the page is as it was, and nobody could ever tell.
  Act undid(
    String device, {
    required Iterable<String> away,
    required Iterable<String> back,
    required Iterable<String> gone,
    Iterable<String> moved = const [],
    Iterable<String> withBox = const [],
    String box = '',
  }) {
    for (final w in away) {
      for (final h in _at(w, box)) {
        h.keepers.removeWhere((k) => k.device == device);
      }
    }
    // A removal of its own that no other device has heard of never was.
    bool isSecret(Act r) => r.device == device && !_knows.entries.any((e) => e.key != device && (e.value[device] ?? 0) >= r.n);
    final by = act(device, removed: gone, box: box);
    for (final w in withBox) {
      for (final h in _at(w, box)) {
        h.wentWithBox = by;
      }
    }
    // What is there again did not go with its box.
    for (final w in [...back, ...moved]) {
      for (final h in _at(w, box)) {
        h.wentWithBox = null;
      }
    }
    for (final w in moved) {
      for (final h in _at(w, box)) {
        h.takeBack((r) => r.device == device, by);
      }
    }
    for (final w in back) {
      for (final h in _at(w, box)) {
        h.removers.any(isSecret) ? h.takeBack(isSecret, by) : h.keepers.add(by);
      }
    }
    return by;
  }

  /// Someone placed both versions or made a copy: [words] may stand twice.
  void mayStandTwice(Iterable<String> words) => _mayDouble.addAll(words);

  /// With [by], [words] of the box [from] came to stand in the box [to] too, or
  /// only there now ([leaves]).
  void copied(Iterable<String> words, {required String from, required String to, required Act by, bool leaves = false}) {
    mayStandTwice(words);
    for (final w in words) {
      final homes = _words[w]?.homes;
      if (homes == null) continue;
      if (homes.remove('') case final only?) homes[from] = only;
      final there = homes[to] ??= _Home(by);
      if (!leaves) continue;
      // What was chosen of it was chosen there.
      if (homes[from]?.keepers.remove(by) ?? false) there.keepers.add(by);
      homes[from]?.removers.add(by);
    }
  }

  /// Whether [word] was moved to [box], and no Undo brought it back to where it was.
  bool isStillMovedTo(String word, String box) {
    final homes = _words[word]?.homes;
    final by = homes?[box]?.madeBy;
    return by != null && homes!.values.any((h) => h.removers.contains(by));
  }

  /// The version vector of [device] now, for a file it wrote.
  Map<String, int> vectorOf(String device) => Map.of(_knows[device] ?? const {});

  /// [device] took in a file with [vector].
  void received(String device, Map<String, int> vector) {
    final knows = _knows[device] ??= {};
    vector.forEach((d, n) {
      if (n > (knows[d] ?? 0)) knows[d] = n;
    });
  }

  /// Every save [device] owes has ended: what was done there is safe.
  void quiet(String device) {
    final now = _open(device).toSet();
    for (final a in now) {
      a.isSafe = true;
    }
    for (final w in _words.values) {
      if (now.contains(w.typed)) w.isOwed = true;
    }
  }

  /// [words] are on the page or offered on [device]: they are owed. What went
  /// with its box and is there again, on a device that heard of that, stayed.
  void shown(String device, Iterable<String> words) {
    final knows = _knows[device] ?? const {};
    for (final w in words) {
      final word = _words[w];
      if (word == null) continue;
      word.isOwed = true;
      for (final h in word.homes.values) {
        if (h.wentWithBox case final by? when (knows[by.device] ?? 0) >= by.n) h.wentWithBox = null;
      }
    }
  }

  /// [device] ended without saving and was started again; [live] and
  /// [offered] is what it shows now, in [boxes]. What was done after the last [quiet] moment
  /// may be lost with it:
  ///  - a word typed then is owed only if it shows;
  ///  - a choice made then counts only if the word is on the page, and what it was
  ///    chosen against isn't asked about again (but for [hasKept]);
  ///  - a removal made then doesn't count if the word shows again, unless
  ///    [hasKept] edits still wait and may bring the removal back. A version
  ///    turned down in the dialog stays turned down: somebody made that choice;
  ///  - a copy made then counts only if its box is there.
  void crashed(
    String device, {
    required Set<String> live,
    required Set<String> offered,
    Set<String> boxes = const {},
    bool hasKept = false,
  }) {
    final all = _open(device).toSet();
    final lost = {...all};
    for (final w in _words.values) {
      w.homes.forEach((box, h) {
        if (boxes.contains(box)) lost.remove(h.madeBy);
      });
    }
    // The choices whose question is open again.
    final reopened = {
      if (!hasKept)
        for (final MapEntry(key: name, value: w) in _words.entries)
          if (offered.contains(name) && !live.contains(name))
            for (final h in w.homes.values) ...[
              ...h.removers.where((r) => r.inDialog && lost.contains(r)),
              ...h.keepers.where(lost.contains),
            ],
    };
    for (final MapEntry(key: name, value: w) in _words.entries) {
      final shows = live.contains(name) || offered.contains(name);
      final unmade = {
        for (final MapEntry(key: box, value: h) in w.homes.entries)
          if (h.madeBy != w.typed && lost.contains(h.madeBy)) box: h.madeBy,
      };
      w.homes.removeWhere((box, _) => unmade.containsKey(box));
      for (final h in w.homes.values) {
        h.removers.removeWhere(unmade.values.contains);
        h.keepers.removeWhere(reopened.contains);
        if (!live.contains(name)) {
          h.keepers.removeWhere(lost.contains);
          h.removers.addAll([for (final e in h.undone.entries) if (lost.contains(e.value)) e.key]);
        }
        if (shows && !hasKept) h.removers.removeWhere((r) => !r.inDialog && lost.contains(r));
      }
    }
    for (final a in all) {
      a.isSafe = true;
    }
    shown(device, live);
    shown(device, offered);
  }

  // The last acts of [device], back to the last quiet moment.
  Iterable<Act> _open(String device) => (_acts[device] ?? const <Act>[]).reversed.takeWhile((a) => !a.isSafe);

  /// Whether [word] must be on the page or offered.
  bool isOwed(String word) {
    final w = _words[word];
    return w != null && w.isOwed && w.homes.values.any((h) => h.isOwed);
  }

  /// Whether [word] is owed only by the rule for two people at once: one chose
  /// it, and another took it away, neither knowing. Somebody who chose it after
  /// it was taken away knew.
  bool isContested(String word) {
    final w = _words[word];
    return isOwed(word) && !w!.homes.values.any((h) => h.isOwed && !h.isContested);
  }

  // Whether it went with its box, wherever it is owed.
  static bool _wentWithBox(_Word w) => w.homes.values.where((h) => h.isOwed).every((h) => h.wentWithBox != null);

  /// Whether somebody turned [word] down in the conflict dialog.
  bool wasTurnedDown(String word) => _refusedInDialog.contains(word);

  /// What is wrong at the end, when [places] (every device, and `drive`) show
  /// what they show. Sorted by word, so equal runs give equal lists. [unseen]:
  /// what files that came out of turn took ([TakenWords.wayOf]).
  List<Finding> verdict(Map<String, Seen> places, {Way? Function(String word)? unseen}) {
    final out = <Finding>[];
    for (final w in _words.keys.toList()..sort()) {
      if (isOwed(w)) {
        final having = [for (final e in places.entries) if (e.value.shows(w)) e.key];
        final kept = [for (final e in places.entries) if (!e.value.shows(w) && e.value.kept.contains(w)) e.key];
        final listed = [for (final e in places.entries) if (!e.value.shows(w) && e.value.listed.contains(w)) e.key];
        final isTitle = _words[w]!.isTitle;
        if (having.isEmpty && kept.isEmpty) {
          final way = unseen?.call(w);
          final (kind, note) = isTitle || listed.isNotEmpty
              ? (isTitle ? Kind.goneTitle : Kind.gone, listed.isEmpty ? '' : onlyInListed)
              : _wentWithBox(_words[w]!)
              ? (Kind.goneWithBox, '')
              : switch (way) {
                  null => (Kind.gone, ''),
                  Way.wholeBox => (Kind.goneBoxUnseen, ''),
                  Way.unseen => (Kind.goneUnseen, ''),
                  Way.overwritten => (Kind.goneUnseen, byOverwriting),
                };
          out.add(Finding(kind, word: w, note: note));
        } else {
          for (final p in places.keys) {
            if (having.contains(p)) continue;
            if (kept.contains(p)) {
              out.add(Finding(Kind.onlyKept, word: w, place: p));
            } else if (listed.contains(p)) {
              out.add(Finding(Kind.onlyListed, word: w, place: p));
            } else if (having.isEmpty) {
              // A kept edit doesn't travel, so no other place can have it yet.
              continue;
            } else if (having.every((x) => places[x]!.showsOnlyEarlier(w)) && places[p]!.ever?.contains(w) == false) {
              // Nor does what an earlier place had. It is missing where it was.
              continue;
            } else {
              out.add(Finding(isTitle ? Kind.goneTitle : Kind.goneOnOne, word: w, place: p));
            }
          }
        }
      }
      if (_mayDouble.contains(w)) continue;
      for (final MapEntry(key: p, value: seen) in places.entries) {
        if ((seen.live[w] ?? 0) > 1) out.add(Finding(Kind.doubled, word: w, place: p));
      }
    }
    for (final MapEntry(key: p, value: seen) in places.entries) {
      for (final own in seen.turnedDown) {
        final asked = own.where((w) => !seen.live.containsKey(w));
        if (asked.isNotEmpty && asked.every((w) => !isOwed(w)) && asked.any(wasTurnedDown)) {
          out.add(Finding(Kind.askedAgain, word: (asked.toList()..sort()).first, place: p));
        }
      }
    }
    return out;
  }
}
