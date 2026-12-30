// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

import 'active_plan.dart';

/// The plan that is edited, if any. It tells its listeners when that, or what
/// the plan's tools show, may have changed.
final class PlanInFocus extends ChangeNotifier {
  ActivePlan? _plan;

  ActivePlan? get plan => _plan;

  // What was typed in a box and couldn't be written, until its plan is edited
  // again.
  final Map<String, String> _kept = {};

  void enter(ActivePlan plan) {
    if (identical(plan, _plan)) return;
    _plan?.removeListener(notifyListeners);
    _plan = plan..addListener(notifyListeners);
    if (_kept.remove(plan.boxId) case final typed?) plan.refuse('This wasn\'t saved: $typed');
    notifyListeners();
  }

  /// [plan] isn't edited any more; nothing if another one is.
  void leave(ActivePlan plan) {
    if (plan.takeKept() case final typed?) _kept[plan.boxId] = typed;
    if (!identical(plan, _plan)) return;
    plan.removeListener(notifyListeners);
    _plan = null;
    notifyListeners();
  }
}
