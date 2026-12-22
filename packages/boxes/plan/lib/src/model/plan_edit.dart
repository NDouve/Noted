// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

import 'plan_data.dart';

/// A Plan box's undoable change: puts [before] back in place of [after]. What
/// the edit didn't touch is the same objects in both.
final class PlanSwap implements BoxEdit {
  const PlanSwap({required this.before, required this.after});

  final PlanData before;
  final PlanData after;

  @override
  (Object?, BoxEdit) apply(Object? data) => applyTo(data! as PlanData);

  /// Changes nothing when the box holds another plan than [after]. Page
  /// history refuses a step over an outside change (0204), so that isn't
  /// reached in practice. History decodes the box again before a step, so this
  /// compares values.
  ///
  /// It changes nothing either when [before] can't be saved: the repair of such
  /// a plan stays.
  (PlanData, PlanSwap) applyTo(PlanData data) => data == after && before.isWritable
      ? (before, PlanSwap(before: after, after: before))
      : (data, PlanSwap(before: data, after: data));
}
