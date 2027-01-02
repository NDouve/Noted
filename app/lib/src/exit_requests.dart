// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show AppExitResponse;

/// Answers the requests to close the app, one at a time. A second click on the
/// close button while the first is being answered is cancelled: it would find
/// nothing left to save and close the app while the first still writes the
/// unsaved edits to recovery, or ask the same question twice.
class ExitRequests {
  bool _answering = false;

  Future<AppExitResponse> answer(Future<AppExitResponse> Function() saveThenAnswer) async {
    if (_answering) return AppExitResponse.cancel;
    _answering = true;
    try {
      return await saveThenAnswer();
    } finally {
      _answering = false;
    }
  }
}
