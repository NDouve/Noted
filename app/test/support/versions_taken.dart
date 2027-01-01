// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Which words of a page went only because a file came out of turn that nothing
// shows to be old, so that no app could keep them. Used by the versions model
// (versions_world.dart), which counts those apart.
//
// All of this must hold on every device that had the word:
//  - the device never had that file;
//  - the file holds no box in a version the device had and has since replaced.
//    The same type and words are the same version;
//  - where the file has the word's box: its version is stamped later than the one
//    that held the word, its writer had the word in no file on its disk, and wrote
//    it after the word was saved;
//  - where it lacks the whole box: it came out of turn, and its time is not
//    earlier than the box's.
// What goes from there to another device goes in the same way, if there too nothing
// shows the file to be old.
//
// Who wrote first goes by the true order; the stamps and file times are those of
// the devices' clocks, as an app sees them.

import 'versions_page.dart';

/// How a file came to a device.
enum Turn {
  /// As a drive that makes conflict copies brings it. It takes nothing that its
  /// writer didn't know of.
  ordinary,

  /// From a drive that lets the last upload win: in place of files its writer
  /// never had.
  overwriting,

  /// Put back, or late.
  outOfTurn,
}

/// What took a word. Where several did, the last of these counts.
enum Way {
  /// Ordinary delivery by an overwriting drive.
  overwritten,

  /// A file that came out of turn.
  unseen,

  /// A file that came out of turn and lacks the whole box.
  wholeBox;

  Way or(Way? other) => other == null || other.index < index ? this : other;
}

final class _File {
  _File(this.n, this.view, this.writerHad);

  /// The how manieth file it is that anybody wrote.
  final int n;
  final PageView view;

  /// The words its writer had in a file until then.
  final Set<String> writerHad;

  /// What a device that has it lost in the way this is about.
  final Map<String, Way> without = {};
}

/// A file that came.
typedef _Came = ({
  String text,
  Turn turn,
  DateTime? time,
  // Whether the device had it before, and which versions in it.
  bool wasHere,
  Set<String> versionsHad,
  // From which of the device's views on it may have been taken in.
  int from,
});

final class _Device {
  /// Every word, file and version of a box it ever had.
  final Set<String> ever = {}, files = {}, versions = {};

  /// What it had when it last had nothing left to do, and since then.
  final Set<String> had = {};

  /// What it showed then, and since, in order.
  final List<List<PageView>> showed = [];

  /// What came since it last had nothing left to do.
  final List<_Came> came = [];

  final Map<String, Way> taken = {};
}

final class TakenWords {
  final Map<String, _File> _files = {};
  final Map<String, _Device> _devices = {};
  final Map<String, int> _savedAt = {};

  _Device _on(String device) => _devices[device] ??= _Device();

  static Iterable<String> _versionsIn(PageView v) sync* {
    for (final b in v.boxes) {
      yield _version(b);
      for (final o in PageView([b]).versions) {
        yield '${b.id} ${b.type} ${o.words.join(' ')}';
      }
    }
  }

  static String _version(BoxView b) => '${b.id} ${b.type} ${b.words.join(' ')}';

  /// The files of [device] hold [text] now, which reads as [view].
  void has(String device, String text, PageView view) {
    final d = _on(device);
    final f = _files[text] ??= _File(_files.length, view, {...d.ever});
    d.ever.addAll(view.all);
    d.files.add(text);
    d.versions.addAll(_versionsIn(view));
    for (final w in view.all) {
      _savedAt[w] ??= f.n;
    }
    d.taken.forEach((w, way) {
      if (!view.all.contains(w)) f.without[w] ??= way;
    });
  }

  /// [text], which reads as [view], was put in place of a file of [device], which
  /// showed [showed] until then. [time] is the file's time there.
  void came(String device, String text, PageView view, Turn turn, {required List<PageView> showed, DateTime? time}) {
    final d = _on(device)..showed.add(showed);
    for (final v in showed) {
      d.versions.addAll(_versionsIn(v));
    }
    d.came.add((
      text: text,
      turn: turn,
      time: time,
      wasHere: d.files.contains(text),
      versionsHad: view.boxes.map(_version).toSet().intersection(d.versions),
      from: d.showed.length - 1,
    ));
    // It had this from now on, also when it is merged before anybody looks.
    d.files.add(text);
    d.versions.addAll(_versionsIn(view));
    d.ever.addAll(view.all);
  }

  /// [words] is all [device] has now: on screen, in its files and in its lists.
  /// [shows] is what it shows of the page. [isIdle]: it has nothing left to do, so
  /// what came is taken in.
  void sees(String device, Set<String> words, {required List<PageView> shows, required bool isIdle}) {
    final d = _on(device);
    d.taken.removeWhere((w, _) => words.contains(w));
    for (final w in d.had.difference(words)) {
      if (!d.taken.containsKey(w)) {
        if (_takenBy(d, w) case final way?) d.taken[w] = way;
      }
    }
    if (isIdle) {
      d.had.clear();
      d.showed.clear();
      d.came.clear();
    }
    d.had.addAll(words);
    d.ever.addAll(words);
    d.showed.add(shows);
    for (final v in shows) {
      d.versions.addAll(_versionsIn(v));
    }
  }

  // How what came to [d] took [word], if it did in such a way: every file without
  // it is such a one, and none has it.
  Way? _takenBy(_Device d, String word) {
    Way? out;
    for (final c in d.came) {
      final f = _files[c.text];
      if (f == null || f.view.all.contains(word)) return null;
      if (c.wasHere || _holdsReplaced(d, c, f)) return null;
      final way = _wayOfFile(d, c, f, word);
      if (way == null) return null;
      out = way.or(out);
    }
    return out;
  }

  // Whether [f] holds a box in a version [d] had before, and has since replaced.
  static bool _holdsReplaced(_Device d, _Came c, _File f) => f.view.boxes.any((b) {
    final version = _version(b);
    return c.versionsHad.contains(version) &&
        d.showed.skip(c.from).any((views) {
          final now = [for (final v in views) ?v.box(b.id)];
          return now.isNotEmpty && !now.any((n) => _version(n) == version);
        });
  });

  Way? _wayOfFile(_Device d, _Came c, _File f, String word) {
    // The boxes that held it, as they were last.
    final held = [
      for (final v in d.showed.lastOrNull ?? const <PageView>[])
        for (final b in v.boxes) if (b.all.contains(word)) b,
    ];
    if (held.isEmpty) return null;
    final saved = _savedAt[word];
    Way? out = f.without[word];
    final isFollowing = out != null;
    for (final b in held) {
      final there = f.view.box(b.id);
      if (there == null) {
        // The stop between a save and the store's write (section 9, "With step 5"):
        // once part B has its store, what was typed in between and went with an
        // older file before the next start counts here too. Without a store there
        // is nothing to lose that way.
        if (c.time == null || (b.time?.isAfter(c.time!) ?? false)) return null;
        if (isFollowing) continue;
        if (c.turn != Turn.outOfTurn) return null;
        out = Way.wholeBox;
      } else {
        bool isLater(DateTime? than) => than != null && (there.time?.isAfter(than) ?? false);
        final holders = [
          if (b.words.contains(word)) b.time,
          for (final o in PageView([b]).versions) if (o.own.contains(word)) o.time,
        ];
        // Later than what the box shows too: a file is compared with that.
        if (!isLater(b.time) || !holders.every(isLater)) return null;
        if (isFollowing) continue;
        if (c.turn == Turn.ordinary || saved == null || f.n <= saved || f.writerHad.contains(word)) return null;
        out = (c.turn == Turn.overwriting ? Way.overwritten : Way.unseen).or(out);
      }
    }
    return out;
  }

  /// How [word] went from every device that had it, if it went from each in such a
  /// way.
  Way? wayOf(String word) {
    Way? out;
    for (final d in _devices.values) {
      if (!d.ever.contains(word)) continue;
      if (!d.taken.containsKey(word)) return null;
      out = d.taken[word]!.or(out);
    }
    return out;
  }
}
