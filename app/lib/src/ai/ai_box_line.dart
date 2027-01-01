// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

/// A ticket in a box's line. Its write is applied only when every ticket ahead
/// is done.
class AiBoxTicket {
  AiBoxTicket(this.prev, this.place);

  /// The ticket ahead; null once it is done (or there was none).
  AiBoxTicket? prev;
  final AiWritePlace place;
  final Completer<void> done = Completer<void>();

  /// Whether this write's per-write question is open now.
  bool asking = false;
}

/// One write's place in the line of its box, from its arrival to its answer.
class AiWritePlace {
  AiWritePlace._(this.box, this.codeId, this.arrival);

  final String box;
  final String codeId;

  /// Counts up with every write that arrives.
  final int arrival;

  /// Null while the user is asked about the code, and once the place is given back.
  AiBoxTicket? ticket;

  /// Until the write's code is looked up.
  bool looking = true;

  /// Done once the Allow this write waited for is recorded (or this write ended).
  Completer<void>? recording;
}

/// The writes to each box, applied in the order they arrived (0195).
class AiBoxLine {
  // The last ticket for each box, by box id.
  final Map<String, AiBoxTicket> _tail = {};
  int _arrivals = 0;

  // By code id, while an Allow for it is being recorded.
  final Map<String, Completer<void>> _recording = {};

  /// Takes the next place for [box]. Synchronous, so arrival order is ticket order.
  AiWritePlace arrive(String box, String codeId) {
    final place = AiWritePlace._(box, codeId, _arrivals++);
    _take(place);
    return place;
  }

  void _take(AiWritePlace place) {
    final prev = _tail[place.box];
    final mine = _tail[place.box] = place.ticket = AiBoxTicket(prev, place);
    if (prev != null) unawaited(prev.done.future.then((_) => mine.prev = null));
  }

  /// Gives the ticket back: it is done once every ticket ahead is done, so a
  /// write that gave up early still holds the places behind it back.
  void giveBack(AiWritePlace place) {
    final mine = place.ticket;
    if (mine == null) return;
    place.ticket = null;
    mine.asking = false;
    void finish() {
      if (!mine.done.isCompleted) mine.done.complete();
      if (identical(_tail[place.box], mine)) _tail.remove(place.box);
    }

    final prev = mine.prev;
    if (prev == null || prev.done.isCompleted) {
      finish();
    } else {
      unawaited(prev.done.future.then((_) => finish()));
    }
  }

  /// The write has its answer.
  void leave(AiWritePlace place) {
    recorded(place);
    giveBack(place);
  }

  /// The user allowed the code of [waiting]: these writes get their tickets in
  /// the order they arrived. A later write of the code that is still looking it
  /// up goes behind them; an earlier one kept its ticket ahead.
  void allowed(List<AiWritePlace> waiting) {
    if (waiting.isEmpty) return;
    final places = [...waiting]..sort((a, b) => a.arrival - b.arrival);
    final first = places.first;
    final recording = _recording[first.codeId] = Completer<void>();
    for (final w in waiting) {
      w.recording = recording;
    }
    for (var t = _tail[first.box]; t != null; t = t.prev) {
      final p = t.place;
      if (p.looking && p.codeId == first.codeId && p.arrival > first.arrival && identical(p.ticket, t)) places.add(p);
    }
    places.sort((a, b) => a.arrival - b.arrival);
    for (final p in places) {
      giveBack(p);
    }
    places.forEach(_take);
  }

  /// The Allow [place] waited for is recorded.
  void recorded(AiWritePlace place) {
    final c = place.recording;
    if (c == null) return;
    if (identical(_recording[place.codeId], c)) _recording.remove(place.codeId);
    if (!c.isCompleted) c.complete();
  }

  /// Completes when the Allow for [codeId] is recorded; null when none is being.
  Future<void>? recordingOf(String codeId) => _recording[codeId]?.future;

  /// Whether a write of the same code ahead of [place] has its question open.
  bool askingAhead(AiWritePlace place) {
    for (var t = place.ticket?.prev; t != null; t = t.prev) {
      if (!t.done.isCompleted && t.place.codeId == place.codeId && t.asking) return true;
    }
    return false;
  }
}
