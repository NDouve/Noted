// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Which words of a page went only because a file came out of turn that nobody
// could tell from a newer one: its writer had them in no file on its disk, and
// wrote it after they were saved. Used by the versions model (versions_world.dart),
// which counts those apart.
//
// The order is the true one, not that of the devices' clocks.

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

final class _File {
  _File(this.n, this.words, this.writerHad);

  /// The how manieth file it is that anybody wrote.
  final int n;
  final Set<String> words;

  /// The words its writer had in a file until then.
  final Set<String> writerHad;

  /// What a device that has it lost in the way this is about, and whether only an
  /// overwriting drive did that.
  final Map<String, bool> without = {};
}

final class _Device {
  /// Every word it ever had in a file.
  final Set<String> ever = {};

  /// What it had when it last had nothing left to do, and since then.
  final Set<String> had = {};

  /// What came since it last had nothing left to do.
  final List<(String, Turn)> came = [];

  final Map<String, bool> taken = {};
}

final class TakenWords {
  final Map<String, _File> _files = {};
  final Map<String, _Device> _devices = {};
  final Map<String, int> _savedAt = {};

  _Device _on(String device) => _devices[device] ??= _Device();

  /// The files of [device] hold [text] now, which shows or records [words].
  void has(String device, String text, Set<String> words) {
    final d = _on(device);
    final f = _files[text] ??= _File(_files.length, words, {...d.ever});
    d.ever.addAll(words);
    for (final w in words) {
      _savedAt[w] ??= f.n;
    }
    d.taken.forEach((w, isByOverwriting) {
      if (!words.contains(w)) f.without[w] ??= isByOverwriting;
    });
  }

  /// [text] was put in place of a file of [device].
  void came(String device, String text, Turn turn) => _on(device).came.add((text, turn));

  /// [words] is all [device] has now: on screen, in its files and in its lists.
  /// [isIdle]: it has nothing left to do, so what came is taken in.
  void sees(String device, Set<String> words, {required bool isIdle}) {
    final d = _on(device);
    d.taken.removeWhere((w, _) => words.contains(w));
    for (final w in d.had.difference(words)) {
      if (!d.taken.containsKey(w)) {
        if (_takenBy(d.came, w) case final isByOverwriting?) d.taken[w] = isByOverwriting;
      }
    }
    if (isIdle) {
      d.had.clear();
      d.came.clear();
    }
    d.had.addAll(words);
    d.ever.addAll(words);
  }

  // Whether [came] took [word] in this way: every file without it is such a one,
  // and none has it. The value: whether only by overwriting.
  bool? _takenBy(List<(String, Turn)> came, String word) {
    bool? out;
    for (final (text, turn) in came) {
      final f = _files[text];
      if (f == null || f.words.contains(word)) return null;
      final saved = _savedAt[word];
      final isUnseen = turn != Turn.ordinary && saved != null && f.n > saved && !f.writerHad.contains(word);
      if (!isUnseen && !f.without.containsKey(word)) return null;
      out = (out ?? true) && (isUnseen ? turn == Turn.overwriting : f.without[word]!);
    }
    return out;
  }

  /// Whether [word] went from every device that had it in this way alone; the
  /// value says whether only an overwriting drive did it. Null: it didn't.
  bool? wayOf(String word) {
    bool? out;
    for (final d in _devices.values) {
      if (!d.ever.contains(word)) continue;
      if (!d.taken.containsKey(word)) return null;
      out = (out ?? true) && d.taken[word]!;
    }
    return out;
  }
}
