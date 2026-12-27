// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'report_limits.dart';

/// Cancels a run that works in slices, and counts what it did.
final class RunToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  /// Bytes, values and comparisons so far: a count for tests, which don't
  /// measure time.
  int work = 0;

  /// The times the run gave way to the event loop.
  int pauses = 0;

  /// The run gives nothing. It ends at its next pause.
  void cancel() => _cancelled = true;

  /// Lets the event loop run. False when the run was cancelled.
  Future<bool> pause() async {
    pauses++;
    await Future<void>.delayed(Duration.zero);
    return !_cancelled;
  }
}

/// Sorts [items] in slices, keeping equal items in their order. Null when the
/// run was cancelled.
Future<List<int>?> sortInSlices(List<int> items, int Function(int a, int b) compare, RunToken token) async {
  var from = items, to = List<int>.filled(items.length, 0);
  var untilPause = ReportLimits.comparisonsPerSlice;
  for (var width = 1; width < items.length; width *= 2) {
    for (var start = 0; start < items.length; start += 2 * width) {
      final middle = _atMost(start + width, items.length), end = _atMost(start + 2 * width, items.length);
      var left = start, right = middle;
      for (var i = start; i < end; i++) {
        if (left < middle && right < end) {
          token.work++;
          if (--untilPause == 0) {
            if (!await token.pause()) return null;
            untilPause = ReportLimits.comparisonsPerSlice;
          }
          to[i] = compare(from[left], from[right]) <= 0 ? from[left++] : from[right++];
        } else {
          to[i] = left < middle ? from[left++] : from[right++];
        }
      }
    }
    (from, to) = (to, identical(from, items) ? List<int>.filled(items.length, 0) : from);
  }
  return from;
}

int _atMost(int value, int most) => value < most ? value : most;
