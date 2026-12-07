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
  bool _clearing = false;
  int _failures = 0;
  static const int _maxFailures = 30;

  /// Seconds left of the live copy (counted by [_tick]), or null.
  int? _left;

  // What recognizes the live copy (one of them, by platform).
  String? _digest;
  int? _stamp;
  int? _changeCount;

  /// Whether a copy is live.
  bool get live => _left != null;

  /// Whole seconds until the copy is cleared, or null when none is live.
  int? get secondsLeft => _left;

  /// Copies [text]. Does nothing on the web or Linux, where copying is off,
  /// or where the runner has no secure side: there is never a plain copy
  /// (review B2).
  Future<void> copy(String text) async {
    if (platform == ClipboardPlatform.web || platform == ClipboardPlatform.linux) return;
    final timeout = _timeout();
    String? digest;
    int? stamp;
    int? changeCount;
    try {
      switch (platform) {
        case ClipboardPlatform.android:
          stamp = await _channel.invokeMethod<int>('copy', {'text': text, 'label': secureClipLabel});
        case ClipboardPlatform.ios:
          changeCount = await _channel.invokeMethod<int>('copy', {'text': text, 'seconds': timeout.inSeconds});
        case ClipboardPlatform.windows || ClipboardPlatform.macos:
          await _channel.invokeMethod<void>('copy', {'text': text});
          digest = textDigest(text);
        case ClipboardPlatform.linux || ClipboardPlatform.web:
          return;
      }
    } on MissingPluginException {
      // No runner side: nothing copied, and a live copy stays tracked.
      return;
    }
    // Only now is the first copy replaced (a failed copy keeps tracking it).
    _forget();
    _digest = digest;
    _stamp = stamp;
    _changeCount = changeCount;
    _left = (timeout.inMilliseconds / 1000).ceil();
    _clearTimer = Timer(timeout, () => unawaited(clearIfOurs()));
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final left = _left;
      if (left != null && left > 0) _left = left - 1;
      if (_failures > 0) unawaited(clearIfOurs());
      notifyListeners();
    });
    notifyListeners();
  }

  /// Whether the clipboard still holds the live copy.
  Future<bool> _isOurs() async {
    if (_digest != null) {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      return text != null && textDigest(text) == _digest;
    }
    if (_stamp != null) {
      return await _channel.invokeMethod<bool>('isOurs', {'label': secureClipLabel, 'stamp': _stamp}) ?? false;
    }
    if (_changeCount != null) {
      return await _channel.invokeMethod<int>('changeCount') == _changeCount;
    }
    return false;
  }

  /// Clears the clipboard if it still holds the live copy, and ends the
  /// countdown either way. A clear that fails (a busy clipboard) keeps the copy
  /// tracked and is retried on every tick, up to [_maxFailures] times, and
  /// again at lock and quit; then the copy is left to the OS.
  Future<void> clearIfOurs() async {
    if (!live || _clearing) return;
    _clearing = true;
    var failed = false;
    try {
      if (await _isOurs()) await _clear();
    } on Object {
      failed = true;
    } finally {
      _clearing = false;
    }
    if (failed && ++_failures < _maxFailures) {
      _clearTimer?.cancel();
      _clearTimer = null;
      return;
    }
    _forget();
    notifyListeners();
  }

  Future<void> _clear() async {
    try {
      await _channel.invokeMethod<void>('clear');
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
    _failures = 0;
  }

  @override
  void dispose() {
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
