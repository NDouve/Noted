// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../window_channel.dart';

/// Decides when the taskbar button (or dock icon) calls for the user while an
/// AI question waits (task 6). It counts the questions on screen or queued and
/// holds [missed]: a displayed question ended unanswered and the user hasn't
/// come back to Noted since. It decides only when to call [flash]; it does no
/// file I/O and never reads a question's content.
///
/// On Windows the flash is `FLASHW_TIMERNOFG`: it is skipped while Noted is in
/// front and stops when Noted comes to the front. Because that is unverified
/// for a window that loses focus after the call, the flash is renewed when the
/// app goes `inactive` or `hidden` and at each miss.
class ApprovalAttention with WidgetsBindingObserver {
  ApprovalAttention({void Function(bool on)? flash}) : _flash = flash ?? _flashRunner;

  // Never throws: before the bindings exist (a plain unit test) there is no
  // channel to call.
  static void _flashRunner(bool on) {
    try {
      unawaited(flashWindow(on).catchError((Object _) {}));
    } on Object {
      // Nothing to flash.
    }
  }

  final void Function(bool on) _flash;
  int _count = 0;
  bool _missed = false;
  AppLifecycleState? _state;
  bool _observing = false;

  /// Questions on screen or queued.
  int get count => _count;

  /// A displayed question ended unanswered and Noted hasn't been in front since.
  bool get missed => _missed;

  /// Listens to the app's lifecycle (the running app; not needed in tests that
  /// call [onLifecycle]).
  void observe() {
    if (_observing) return;
    try {
      final binding = WidgetsBinding.instance;
      _state = binding.lifecycleState;
      binding.addObserver(this);
      _observing = true;
    } on Object {
      // No bindings (a plain unit test): the lifecycle isn't followed.
    }
  }

  void dispose() {
    if (!_observing) return;
    _observing = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  /// A question enters the line (shown or waiting its turn).
  void started() {
    _count++;
    if (_count == 1) _flash(true);
  }

  /// A question ended. [missed]: it was displayed and nobody answered. Any other
  /// end (an answer, withdrawn, never shown) stops the flash when nothing else
  /// waits and no miss is unseen.
  void ended({required bool missed}) {
    if (_count > 0) _count--;
    if (missed) {
      // The user is looking: nothing was missed.
      if (_state == AppLifecycleState.resumed) {
        if (_count == 0 && !_missed) _flash(false);
        return;
      }
      _missed = true;
      _flash(true);
      return;
    }
    if (_count == 0 && !_missed) _flash(false);
  }

  /// The app's lifecycle changed.
  void onLifecycle(AppLifecycleState state) {
    _state = state;
    switch (state) {
      case AppLifecycleState.resumed:
        _missed = false;
        if (_count == 0) _flash(false);
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
        if (_count > 0 || _missed) _flash(true);
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        break;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => onLifecycle(state);
}
