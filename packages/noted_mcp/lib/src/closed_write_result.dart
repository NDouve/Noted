// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core_read.dart';

import 'running_probe.dart';

/// What the AI is told when a rollover's archive copy doesn't pass its check.
const String rolloverUnverifiedText = 'The archive copy could not be verified, so nothing was removed.';

/// How a closed write ended: a response to give, or [runningNow] if Noted
/// turned out to be running (the caller sends the write over the link).
final class ClosedWriteResult {
  ClosedWriteResult.response(AiLinkResponse this.response, {this.copyThere}) : runningNow = null;
  ClosedWriteResult.running(LockClass this.runningNow) : response = null, copyThere = null;

  final AiLinkResponse? response;

  /// For a refusal of a rollover whose archive copy was made or found: whether
  /// the copy was there when looked up for this answer. The answer says which,
  /// and never that nothing was changed. Null for every other response.
  final bool? copyThere;

  /// Why the server thinks Noted is running ([LockClass.running] or
  /// [LockClass.unusable]).
  final LockClass? runningNow;
}
