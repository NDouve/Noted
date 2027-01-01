// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import '../../sheet_model.dart';

/// Calculates a box's formulas in slices, so frames and keys are served in
/// between. A small box is done in the first slice, at once.
final class SheetCalculator {
  SheetCalculator({required this.clock, required this.onChanged});

  /// The work units of one slice.
  static const int slice = 20000;

  final DateTime Function() clock;

  /// Called when a result is there, or a limit ended the calculation, after
  /// [load] has returned.
  final void Function() onChanged;

  SheetData? _data;
  SheetCalculation? _running;
  Timer? _next;

  // The last results there were, and the data they are of: what the next
  // calculation starts from.
  SheetData? _base;
  CalculationResult? _baseResults;

  /// How many formulas the last finished calculation evaluated (for tests).
  int evaluated = 0;

  /// How many calculations were started and cancelled (for tests).
  int started = 0;
  int cancelled = 0;

  /// The results for the data loaded last; null until they are all there.
  CalculationResult? get results => identical(_base, _data) ? _baseResults : null;

  bool get isRunning => _running != null;

  /// Whether the formulas take more work than the engine does.
  bool overLimit = false;

  /// Calculates [data]. What differs from the last results is found by
  /// comparing the cells; [all] calculates everything.
  void load(SheetData data, {bool all = false}) {
    if (_running != null) {
      _running!.cancel();
      cancelled++;
    }
    _next?.cancel();
    _data = data;
    overLimit = false;
    final base = _base, previous = _baseResults;
    final changed = all || base == null || previous == null ? null : changedCells(base, data);
    _running = changed == null
        ? SheetCalculation(data, clock: clock)
        : SheetCalculation.changed(data, previous: previous!, changed: changed, clock: clock);
    started++;
    _step();
  }

  void _step() {
    final running = _running!;
    switch (running.step(slice)) {
      case CalculationStatus.running:
        _next = Timer(Duration.zero, () {
          _step();
          if (_running == null) onChanged();
        });
        return;
      case CalculationStatus.done:
        _base = _data;
        _baseResults = running.result;
        evaluated = running.evaluated;
        keepResults(_data!, running.result!);
      case CalculationStatus.overLimit:
        overLimit = true;
      case CalculationStatus.cancelled:
        break;
    }
    _running = null;
  }

  void dispose() {
    _next?.cancel();
    _running?.cancel();
    _running = null;
  }
}
