// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core_read.dart';

import 'running_probe.dart';

/// How a closed write ended: a response to give, or [runningNow] if Noted
/// turned out to be running (the caller sends the write over the link).
final class ClosedWriteResult {
  ClosedWriteResult.response(AiLinkResponse this.response, {this.copyMade = false}) : runningNow = null;
  ClosedWriteResult.running(LockClass this.runningNow) : response = null, copyMade = false;

  final AiLinkResponse? response;

  /// Whether this is a refusal of a rollover whose archive copy was made or
  /// found: the answer says so ([aiRolloverStoppedText]), and never that
  /// nothing was changed.
  final bool copyMade;

  /// Why the server thinks Noted is running ([LockClass.running] or
  /// [LockClass.unusable]).
  final LockClass? runningNow;
}
