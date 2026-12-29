// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core_read.dart';

import 'running_probe.dart';

/// How a closed write ended: a response to give, or [runningNow] if Noted
/// turned out to be running (the caller sends the write over the link).
final class ClosedWriteResult {
  ClosedWriteResult.response(AiLinkResponse this.response, {this.copyStays = false}) : runningNow = null;
  ClosedWriteResult.running(LockClass this.runningNow) : response = null, copyStays = false;

  final AiLinkResponse? response;

  /// A refusal of a rollover whose archive copy is there: the answer says so,
  /// and never that nothing was changed.
  final bool copyStays;

  /// Why the server thinks Noted is running ([LockClass.running] or
  /// [LockClass.unusable]).
  final LockClass? runningNow;
}
