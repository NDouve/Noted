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
//    choose is to pick the version that holds it, or to bring it back with Undo.
//    Having it on the page is not a choice. What a person knew is a version
//    vector that travels with the files.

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

final class _Word {
  _Word(this.typed);

  final Act typed;
  bool isOwed = false;
  final Set<Act> keepers = {};
  final Set<Act> removers = {};
}

/// What can be seen in one place at the end of a run: on a device, or in the
/// drive's file.
final class Seen {
  const Seen({
    this.live = const {},
    this.offered = const {},
    this.kept = const {},
    this.listed = const {},
    this.turnedDown = const [],
  });

  /// How often each word stands on the page itself.
  final Map<String, int> live;

  /// The words of the recorded versions, at any depth.
  final Set<String> offered;

  /// The words only the list of kept edits holds, as the app shows it.
  final Set<String> kept;

  /// The words of a second file of the page, which the app lists as a duplicate
  /// and leaves as it is.
  final Set<String> listed;

  /// The own words of each offered version, to tell a question asked again.
  final List<Set<String>> turnedDown;

  bool shows(String word) => live.containsKey(word) || offered.contains(word);
}

/// What the end of a run can show. Only [gone] and [goneOnOne] break the rule.
enum Kind {
  /// Owed, and nowhere.
  gone(breaksRule: true),

  /// Owed, and missing in one place while another has it.
  goneOnOne(breaksRule: true),

  /// Nowhere but in the list of kept edits.
  onlyKept,

  /// Nowhere but in a second file of the page that the app lists as a duplicate.
  onlyListed,

  /// Typed once and twice on the page, though nobody placed both or copied it.
  doubled,

  /// The devices never came to rest.
  neverRests,

  /// An operation threw, or a page can't be opened.
  refused,

  /// Not a fault: a version somebody turned down is offered again.
  askedAgain;

  const Kind({this.breaksRule = false});

  final bool breaksRule;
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

/// Judges one page. See the top of the file.
final class VersionsJudge {
  final Map<String, _Word> _words = {};
  final Map<String, List<Act>> _acts = {};
  final Map<String, Map<String, int>> _knows = {};
  final Set<String> _mayDouble = {};
  final Set<String> _refusedInDialog = {};

  Iterable<String> get words => _words.keys;

  /// A person on [device] did something: they typed [typed], took away
  /// [removed] and picked [chosen]. A word both removed and chosen was moved:
  /// it is chosen. [inDialog]: [removed] was turned down where it was offered.
  Act act(
    String device, {
    Iterable<String> typed = const [],
    Iterable<String> removed = const [],
    Iterable<String> chosen = const [],
    bool inDialog = false,
  }) {
    final mine = _acts[device] ??= [];
    final knows = _knows[device] ??= {};
    final a = Act._(device, mine.length + 1, Map.of(knows), inDialog: inDialog);
    mine.add(a);
    knows[device] = a.n;
    for (final w in typed) {
      assert(!_words.containsKey(w), 'a word is typed once: $w');
      _words[w] = _Word(a);
    }
    final kept = chosen.toSet();
    for (final w in kept) {
      _words[w]?.keepers.add(a);
    }
    for (final w in removed) {
      if (kept.contains(w)) continue;
      _words[w]?.removers.add(a);
      if (inDialog) _refusedInDialog.add(w);
    }
    return a;
  }

  /// A person on [device] pressed Undo or Redo: [away] left the page, [back]
  /// came onto it, or back among the offered versions. What this device had
  /// chosen of [away] isn't chosen any more. Of [away], [gone] is what is
  /// neither on the page nor offered now, and what this device's own steps had
  /// put there: the person took it away.
  Act undid(String device, {required Iterable<String> away, required Iterable<String> back, required Iterable<String> gone}) {
    for (final w in away) {
      _words[w]?.keepers.removeWhere((k) => k.device == device);
    }
    return act(device, removed: gone, chosen: back);
  }

  /// Someone placed both versions or made a copy: [words] may stand twice.
  void copied(Iterable<String> words) => _mayDouble.addAll(words);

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

  /// [words] are on the page or offered on some device: they are owed.
  void shown(Iterable<String> words) {
    for (final w in words) {
      _words[w]?.isOwed = true;
    }
  }

  /// [device] ended without saving and was started again; [live] and
  /// [offered] is what it shows now. What was done after the last [quiet] moment
  /// may be lost with it:
  ///  - a word typed then is owed only if it shows;
  ///  - a choice made then counts only if the word is on the page;
  ///  - a removal made then doesn't count if the word shows again, unless
  ///    [hasKept] edits still wait and may bring the removal back. A version
  ///    turned down in the dialog stays turned down: somebody made that choice.
  void crashed(String device, {required Set<String> live, required Set<String> offered, bool hasKept = false}) {
    final lost = _open(device).toSet();
    for (final MapEntry(key: name, value: w) in _words.entries) {
      final shows = live.contains(name) || offered.contains(name);
      if (!live.contains(name)) w.keepers.removeWhere(lost.contains);
      if (shows && !hasKept) w.removers.removeWhere((r) => !r.inDialog && lost.contains(r));
    }
    for (final a in lost) {
      a.isSafe = true;
    }
    shown(live);
    shown(offered);
  }

  // The last acts of [device], back to the last quiet moment.
  Iterable<Act> _open(String device) => (_acts[device] ?? const <Act>[]).reversed.takeWhile((a) => !a.isSafe);

  /// Whether [word] must be on the page or offered.
  bool isOwed(String word) {
    final w = _words[word];
    if (w == null || !w.isOwed) return false;
    if (w.removers.isEmpty) return true;
    // Some choice to keep it that nobody took back knowing of it.
    return w.keepers.any((k) => w.removers.every((r) => !r.knows(k)));
  }

  /// Whether [word] is owed only by the rule for two people at once: one chose
  /// it, and another took it away, neither knowing. Somebody who chose it after
  /// it was taken away knew.
  bool isContested(String word) {
    final w = _words[word];
    if (w == null || !isOwed(word) || w.removers.isEmpty) return false;
    return !w.keepers.any((k) => w.removers.every((r) => k.knows(r) && !r.knows(k)));
  }

  /// Whether somebody turned [word] down in the conflict dialog.
  bool wasTurnedDown(String word) => _refusedInDialog.contains(word);

  /// What is wrong at the end, when [places] (every device, and `drive`) show
  /// what they show. Sorted by word, so equal runs give equal lists.
  List<Finding> verdict(Map<String, Seen> places) {
    final out = <Finding>[];
    for (final w in _words.keys.toList()..sort()) {
      if (isOwed(w)) {
        final having = [for (final e in places.entries) if (e.value.shows(w)) e.key];
        final kept = [for (final e in places.entries) if (!e.value.shows(w) && e.value.kept.contains(w)) e.key];
        final listed = [for (final e in places.entries) if (!e.value.shows(w) && e.value.listed.contains(w)) e.key];
        if (having.isEmpty && kept.isEmpty && listed.isEmpty) {
          out.add(Finding(Kind.gone, word: w));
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
            } else {
              out.add(Finding(Kind.goneOnOne, word: w, place: p));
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
