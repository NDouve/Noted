// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_flow/noted_box_flow.dart';

import 'notebook.dart';

/// What the app supplies the flow box for its tracker proposals (design
/// 2026-12-13-02, revision 2), over the notebook: given lazily because the
/// modules are built before the notebook. The records, the approval, Reject and
/// the reason Approve is off all come from the notebook, so the box's view has
/// one path to each and commits nothing of its own.
FlowProposals flowProposalsOf(Notebook Function() notebook) => FlowProposals(
  recordsFor: (boxId) => notebook().trackerRecordsFor(boxId),
  reject: (boxId, p) => notebook().trackerRejectFor(p),
  approve: (boxId, shown, exitsMet, commitDraft) =>
      notebook().trackerApproveFor(boxId, shown, exitsMet, commitDraft),
  approveBlocked: (boxId) => notebook().trackerApproveBlockedFor(boxId),
  reviewRequest: (boxId) => notebook().trackerRecordsFor(boxId).review,
);
