// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the details panel shows.
enum PlanDetailsTab {
  selection('Selection'),
  plan('Plan'),
  items('Items');

  const PlanDetailsTab(this.label);

  final String label;
}

/// How the user left the details panel, whichever plan was edited. For this
/// session only.
final class PlanDetails {
  /// Null until the user opens or closes it.
  bool? isOpen;

  PlanDetailsTab tab = PlanDetailsTab.selection;
}
