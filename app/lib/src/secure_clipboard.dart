// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart' show textDigest;
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics, NotedTypography;

/// Where the secure clipboard runs: each platform marks and recognizes its copy
/// differently (decision 0010).
enum ClipboardPlatform { windows, macos, linux, android, ios, web }

/// The platform of this build.
ClipboardPlatform clipboardPlatformOf(TargetPlatform platform, {required bool web}) {
  if (web) return ClipboardPlatform.web;
  return switch (platform) {
    TargetPlatform.windows => ClipboardPlatform.windows,
    TargetPlatform.macOS => ClipboardPlatform.macos,
    TargetPlatform.android => ClipboardPlatform.android,
    TargetPlatform.iOS => ClipboardPlatform.ios,
    _ => ClipboardPlatform.linux,
  };
}

/// The label of Noted's secure copy on Android (`ClipDescription`).
const String secureClipLabel = 'noted-secure';

/// The text of a copy that waits for its turn; emptied by a lock.
class _Waiting {
  _Waiting(this.text);
  String? text;
}

/// A copy from an encrypted box (0010): kept out of clipboard history and cloud
/// sync by the runner (`noted/secure_clipboard`), with a visible countdown, and
/// cleared after [timeout], on lock and on quit, only while the clipboard still
/// holds this copy.
///
/// How the copy is recognized without keeping its text:
/// - desktop: the SHA-256 of the text, in memory;
/// - Android: the clip's label and timestamp, read only in the foreground;
/// - iOS: the pasteboard's change count right after the copy (no read, so no
///   paste prompt).
///
/// Linux has no runner side here, so copying is off there, as on the web.
class SecureClipboard extends ChangeNotifier {
  SecureClipboard({
    required this.platform,
    Duration Function()? timeout,
    MethodChannel? channel,
  }) : _timeout = timeout ?? (() => const Duration(seconds: 30)),
       _channel = channel ?? const MethodChannel('noted/secure_clipboard');

  final ClipboardPlatform platform;
  final Duration Function() _timeout;
  final MethodChannel _channel;

  Timer? _clearTimer;
  Timer? _tick;
  bool _retrying = false;
  int _failures = 0;
  static const int _maxFailures = 30;

  // Copies and cleanups run one at a time (R-3): an older cleanup can't act on
  // a newer copy, and a copy waits for a cleanup in flight.
  Future<void> _queue = Future<void>.value();

  // Counts installed copies: a timer's cleanup acts only on its own copy.
  int _generation = 0;

  // The copy is still ours as far as we know, but its clear didn't happen:
  // the clipboard couldn't be read (Android, unfocused), or the bounded
  // retries ran out. The periodic retries stop; lock, quit and the app coming
  // back to the front still try (R-2, R-5).
  bool _pending = false;

  /// Seconds left of the live copy (counted by [_tick]), or null.
  int? _left;

  // What recognizes the live copy (one of them, by platform).
  String? _digest;
  int? _stamp;
  int? _changeCount;

  // Windows and macOS: the clipboard's sequence number or change count after
  // Noted's own write. The native clear acts only while it is unchanged, so a
  // copy from another app between our read and the clear survives (R-3).
  int? _sequence;

  /// Whether a copy is live (its countdown is running).
  bool get live => _left != null;

  bool get _owned => _digest != null || _stamp != null || _changeCount != null;

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Whole seconds until the copy is cleared, or null when none is live.
  int? get secondsLeft => _left;

  /// Copies [text]; true once the copy is recorded as the live one. Does
  /// nothing (false) on the web or Linux, where copying is off, or where the
  /// runner has no secure side: there is never a plain copy (review B2). A
  /// failed copy throws and leaves an older live copy tracked.
  Future<bool> copy(String text) {
    if (platform == ClipboardPlatform.web || platform == ClipboardPlatform.linux) return Future.value(false);
    // The queued action holds the text only through this holder, so a lock can
    // empty it while the copy waits for its turn.
    final waiting = _Waiting(text);
    _waiting.add(waiting);
    return _exclusive(() => _copy(waiting));
  }

  // Copies still waiting behind an earlier clipboard operation.
  final Set<_Waiting> _waiting = {};

  /// A lock (Lock all, a box's own lock, quit): every copy still waiting for its
  /// turn answers false without reaching the platform and drops its text
  /// (invariant 3). A copy already in its platform call is the one the user
  /// asked for and finishes.
  void cancelPendingCopies() {
    for (final w in _waiting) {
      w.text = null;
    }
    _waiting.clear();
  }

  Future<bool> _copy(_Waiting waiting) async {
    final text = waiting.text;
    _waiting.remove(waiting);
    if (text == null) return false;
    final timeout = _timeout();
    String? digest;
    int? stamp;
    int? changeCount;
    int? sequence;
    try {
      switch (platform) {
        case ClipboardPlatform.android:
          stamp = await _channel.invokeMethod<int>('copy', {'text': text, 'label': secureClipLabel});
        case ClipboardPlatform.ios:
          changeCount = await _channel.invokeMethod<int>('copy', {'text': text, 'seconds': timeout.inSeconds});
        case ClipboardPlatform.windows || ClipboardPlatform.macos:
          // The runner returns the clipboard's sequence number (Windows) or
          // change count (macOS) right after its own write.
          sequence = await _channel.invokeMethod<int>('copy', {'text': text});
          digest = textDigest(text);
        case ClipboardPlatform.linux || ClipboardPlatform.web:
          return false;
      }
    } on MissingPluginException {
      // No runner side: nothing copied, and a live copy stays tracked.
      return false;
    }
    // Only now is the first copy replaced (a failed copy keeps tracking it).
    _forget();
    final generation = ++_generation;
    _digest = digest;
    _stamp = stamp;
    _changeCount = changeCount;
    _sequence = sequence;
    _left = (timeout.inMilliseconds / 1000).ceil();
    _clearTimer = Timer(timeout, () => unawaited(_cleanup(generation)));
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final left = _left;
      if (left != null && left > 0) _left = left - 1;
      if (_failures > 0 && !_retrying) {
        _retrying = true;
        unawaited(_cleanup(generation).whenComplete(() => _retrying = false));
      }
      notifyListeners();
    });
    notifyListeners();
    return true;
  }

  /// Whether the clipboard still holds the live copy: null when that can't be
  /// told (Android lets only the focused app read the clipboard).
  Future<bool?> _isOurs() async {
    if (_digest != null) {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      return text != null && textDigest(text) == _digest;
    }
    if (_stamp != null) {
      return await _channel.invokeMethod<bool>('isOurs', {'label': secureClipLabel, 'stamp': _stamp});
    }
    if (_changeCount != null) {
      return await _channel.invokeMethod<int>('changeCount') == _changeCount;
    }
    return false;
  }

  /// Clears the clipboard if it still holds the live copy, and ends the
  /// countdown either way. A clear that fails (a busy clipboard) keeps the copy
  /// tracked and is retried on every tick, up to [_maxFailures] times. When the
  /// clipboard can't be read, or the retries ran out, the copy stays ours but
  /// the retries stop: lock, quit and [retryPending] try again.
  Future<void> clearIfOurs() => _cleanup(null);

  /// Back in the foreground: tries the clear that was left pending, if any.
  Future<void> retryPending() => _pending ? _cleanup(null) : Future<void>.value();

  // [generation] is the copy a timer was set for; null acts on the live copy.
  Future<void> _cleanup(int? generation) => _exclusive(() async {
    if (!_owned || (generation != null && generation != _generation)) return;
    var failed = false;
    try {
      final ours = await _isOurs();
      if (ours == null) {
        _suspend();
        return;
      }
      if (ours) await _clear();
    } on Object {
      failed = true;
    }
    if (failed && ++_failures < _maxFailures) {
      _clearTimer?.cancel();
      _clearTimer = null;
      return;
    }
    if (failed) {
      _suspend();
      return;
    }
    _forget();
    notifyListeners();
  });

  void _suspend() {
    _clearTimer?.cancel();
    _tick?.cancel();
    _clearTimer = null;
    _tick = null;
    _left = null;
    _pending = true;
    notifyListeners();
  }

  Future<void> _clear() async {
    try {
      // Windows and macOS check inside the native clear and report whether they
      // cleared: Windows needs Noted to still own the clipboard and the
      // sequence number to match (ownership alone if none was recorded, 0);
      // macOS needs the change count to match. False means another app copied
      // since, so nothing is erased. Android and iOS check just before (their own read), and Linux
      // and the web never copy, so on those the check and the clear are not one
      // step: a copy landing in that gap can still be erased (known limit).
      // The native false ("not ours") is not retried either: an app that
      // writes the same text back after every change (the number moves, the
      // text is identical) leaves Noted's copy uncleared (known limit).
      await _channel.invokeMethod<Object?>('clear', _sequence == null ? null : {'sequence': _sequence});
    } on MissingPluginException {
      await Clipboard.setData(const ClipboardData(text: ''));
    }
  }

  void _forget() {
    _clearTimer?.cancel();
    _tick?.cancel();
    _clearTimer = null;
    _tick = null;
    _left = null;
    _digest = null;
    _stamp = null;
    _changeCount = null;
    _sequence = null;
    _failures = 0;
    _pending = false;
  }

  @override
  void dispose() {
    cancelPendingCopies();
    _forget();
    super.dispose();
  }
}

/// The countdown of a live secure copy: "Copied securely · clears in 12 s".
class SecureCopyChip extends StatelessWidget {
  const SecureCopyChip({super.key, required this.clipboard});

  final SecureClipboard clipboard;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: clipboard,
    builder: (context, _) {
      final left = clipboard.secondsLeft;
      if (left == null) return const SizedBox.shrink();
      final scheme = Theme.of(context).colorScheme;
      final m = NotedMetrics.of(context);
      return Material(
        key: const ValueKey('secure-copy-chip'),
        color: scheme.inverseSurface,
        borderRadius: m.borderSm,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: m.space3, vertical: m.space1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_clock, size: m.icon - 2, color: scheme.onInverseSurface),
              SizedBox(width: m.space2),
              Text(
                'Copied securely · clears in $left s',
                style: NotedTypography.of(context).small.copyWith(color: scheme.onInverseSurface),
              ),
              SizedBox(width: m.space2),
              TextButton(
                key: const ValueKey('secure-copy-clear'),
                onPressed: () => unawaited(clipboard.clearIfOurs()),
                child: Text('Clear now', style: TextStyle(color: scheme.onInverseSurface)),
              ),
            ],
          ),
        ),
      );
    },
  );
}
