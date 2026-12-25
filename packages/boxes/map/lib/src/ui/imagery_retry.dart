// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// When a map of which no tile came may ask for its view again.
library;

import 'dart:async';

/// The view has to stand still this long after it changed.
const Duration imageryRetryRest = Duration(seconds: 1);

/// The least time from when the last tiles were asked for.
const Duration imageryRetryPause = Duration(seconds: 10);

/// Calls [retry] once the view has moved and then stood still, and the pause
/// since the last asking is over. A service that asked for a longer wait gets
/// it from the store, which sends nothing before. A view that still waits for
/// tiles then stays wanted until it has [ended].
final class ImageryRetry {
  ImageryRetry(this.retry);

  /// Asks for the view again if nothing came of it; false while that isn't
  /// known yet.
  final bool Function() retry;
  Timer? _rest;
  Timer? _pause;
  bool _wanted = false;

  /// A tile was asked for: the pause begins again.
  void asked() {
    _pause?.cancel();
    _pause = Timer(imageryRetryPause, () {
      _pause = null;
      _retryIfDue();
    });
  }

  /// The view changed; [hasFailed] says nothing came of the one before.
  void moved({required bool hasFailed}) {
    if (!hasFailed && !_wanted) return;
    _wanted = true;
    _rest?.cancel();
    _rest = Timer(imageryRetryRest, () {
      _rest = null;
      _retryIfDue();
    });
  }

  /// Tiles came or failed: a view that was waited for may be known now.
  void ended() => _retryIfDue();

  void _retryIfDue() {
    if (!_wanted || _rest != null || _pause != null) return;
    if (retry()) _wanted = false;
  }

  /// Imagery may not be fetched: no timer runs, and nothing is wanted. The
  /// layer built on return asks for its tiles, which begins the pause again.
  void stop() {
    _rest?.cancel();
    _pause?.cancel();
    _rest = _pause = null;
    _wanted = false;
  }
}
