// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart' show textDigest, textHeldWhole;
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

/// The text of a copy that waits for its turn; emptied by a lock, and by the
/// step that sends it. The editor generation ([origin]) and the box that asked
/// say which copies a lock cancels.
class _Waiting {
  _Waiting(this.text, this.origin, this.boxId, this.pageId);
  String? text;
  final Object? origin;
  final String? boxId;
  final String? pageId;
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

  // The box that made the live copy: only that box's own Lock clears it (R5).
  String? _boxId;
  String? _pageId;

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
  ///
  /// [origin] is the editor generation that asks and [boxId] its box: a lock
  /// cancels the waiting copies by them ([cancelPendingCopies]), and a box's own
  /// lock clears only a live copy of its box ([clearIfOurs]).
  Future<bool> copy(String text, {Object? origin, String? boxId, String? pageId}) {
    if (platform == ClipboardPlatform.web || platform == ClipboardPlatform.linux) return Future.value(false);
    // A U+0000 ends a Windows clipboard text: the copy would lose what follows
    // it, and a lone surrogate becomes U+FFFD on the channel (R-2).
    if (!textHeldWhole(text)) return Future.value(false);
    // The queued action holds the text only through this holder, so a lock can
    // empty it while the copy waits for its turn.
    final waiting = _Waiting(text, origin, boxId, pageId);
    _waiting.add(waiting);
    return _exclusive(() => _copy(waiting));
  }

  // Copies still waiting behind an earlier clipboard operation.
  final Set<_Waiting> _waiting = {};

  // Copies sent to the platform whose reply is pending: their holders are
  // empty (R3), kept only so a test can see that.
  final Set<_Waiting> _sent = {};

  /// What the waiting copies still hold (tests): a copy that was sent holds
  /// nothing, and is no longer among them.
  @visibleForTesting
  List<String?> get debugHolders => [for (final w in [..._waiting, ..._sent]) w.text];

  /// A lock: every copy still waiting for its turn answers false without
  /// reaching the platform and drops its text (invariant 3). With [origin], only
  /// the copies of that editor generation; with [boxId], only those of that box;
  /// with neither, all of them (Lock all, quit). A copy already in its platform
  /// call is the one the user asked for and finishes.
  void cancelPendingCopies({Object? origin, String? boxId, String? pageId}) {
    final all = origin == null && boxId == null;
    _waiting.removeWhere((w) {
      final cancel = all || (origin != null && identical(w.origin, origin)) || (boxId != null && w.boxId == boxId && w.pageId == pageId);
      if (cancel) w.text = null;
      return cancel;
    });
  }

  // Not async (R3): the step that has the text in hand takes it out of its
  // holder, encodes the call and sends it, all in one synchronous run, so no
  // suspended frame holds it for a lock to find. The encoded bytes are zeroed
  // after the send (the engine copies them while it sends) and the holder is
  // emptied. What waits for the reply never sees the text.
  Future<bool> _copy(_Waiting waiting) {
    final text = waiting.text;
    _waiting.remove(waiting);
    if (text == null) return Future.value(false);
    final timeout = _timeout();
    final Map<String, Object?> arguments;
    String? digest;
    switch (platform) {
      case ClipboardPlatform.android:
        arguments = {'text': text, 'label': secureClipLabel};
      case ClipboardPlatform.ios:
        arguments = {'text': text, 'seconds': timeout.inSeconds};
      case ClipboardPlatform.windows || ClipboardPlatform.macos:
        arguments = {'text': text};
        digest = textDigest(text);
      case ClipboardPlatform.linux || ClipboardPlatform.web:
        waiting.text = null;
        return Future.value(false);
    }
    final ByteData message = _channel.codec.encodeMethodCall(MethodCall('copy', arguments));
    final Future<ByteData?>? reply;
    try {
      reply = _channel.binaryMessenger.send(_channel.name, message);
    } finally {
      message.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes).fillRange(0, message.lengthInBytes, 0);
      waiting.text = null;
    }
    // The holder stays observable while the reply is pending (tests): it holds
    // no text by now.
    _sent.add(waiting);
    return _finishCopy(reply, digest, timeout, waiting.boxId, waiting.pageId).whenComplete(() => _sent.remove(waiting));
  }

  // Awaits the platform's answer and records the copy. Holds no plaintext (R3).
  Future<bool> _finishCopy(Future<ByteData?>? reply, String? digest, Duration timeout, String? boxId, String? pageId) async {
    final ByteData? envelope = await reply;
    // No runner side answered: nothing copied, and a live copy stays tracked.
    if (envelope == null) return false;
    // An error reply throws a PlatformException.
    final Object? answer = _channel.codec.decodeEnvelope(envelope);
    final int? value = answer is int ? answer : null;
    int? stamp;
    int? changeCount;
    int? sequence;
    switch (platform) {
      case ClipboardPlatform.android:
        stamp = value;
      case ClipboardPlatform.ios:
        changeCount = value;
      case ClipboardPlatform.windows || ClipboardPlatform.macos:
        // The runner returns the clipboard's sequence number (Windows) or
        // change count (macOS) right after its own write.
        sequence = value;
      case ClipboardPlatform.linux || ClipboardPlatform.web:
        return false;
    }
    // Only now is the first copy replaced (a failed copy keeps tracking it).
    _forget();
    final generation = ++_generation;
    _digest = digest;
    _stamp = stamp;
    _changeCount = changeCount;
    _sequence = sequence;
    _boxId = boxId;
    _pageId = pageId;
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
  /// told (Android lets only the focused app read the clipboard). Android and
  /// iOS only; Windows and macOS decide natively in [_clearNative] (R6).
  Future<bool?> _isOurs() async {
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
  ///
  /// With [boxId] (a box's own Lock) only a live copy of that box is cleared;
  /// another box's copy, and its countdown, are left (R5). The check is made
  /// when the clear gets its turn, behind any copy still in its platform call.
  Future<void> clearIfOurs({String? boxId, String? pageId}) => _cleanup(null, boxId: boxId, pageId: pageId);

  /// Back in the foreground: tries the clear that was left pending, if any.
  Future<void> retryPending() => _pending ? _cleanup(null) : Future<void>.value();

  // [generation] is the copy a timer was set for; null acts on the live copy.
  Future<void> _cleanup(int? generation, {String? boxId, String? pageId}) => _exclusive(() async {
    if (!_owned || (generation != null && generation != _generation)) return;
    if (boxId != null && (boxId != _boxId || pageId != _pageId)) return;
    var failed = false;
    try {
      if (_digest != null) {
        await _clearNative();
      } else {
        final ours = await _isOurs();
        if (ours == null) {
          _suspend();
          return;
        }
        if (ours) await _clear();
      }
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

  // Windows and macOS (R6): one native call checks and clears, and answers a
  // result code (0 cleared, 1 not ours), never text. The runner compares the
  // clipboard's sequence number or change count (0: none was recorded, and
  // ownership alone stands in for it on Windows) and the SHA-256 of its text
  // with what is passed here, so a copy from another app since survives and
  // Dart never reads the clipboard. Either code ends the countdown. The native
  // "not ours" is not retried: an app that writes the same text back after
  // every change leaves Noted's copy uncleared (known limit).
  Future<void> _clearNative() async {
    try {
      // (The digest as the 32 bytes it is: base64url without padding is how the
      // module writes it.)
      final digest = base64Url.decode(base64Url.normalize(_digest!));
      await _channel.invokeMethod<int>('clearIfOurs', {'digest': digest, 'sequence': _sequence ?? 0});
    } on MissingPluginException {
      // No runner side: nothing was copied through it, so nothing here is ours.
    }
  }

  // Android and iOS check just before (their own read), so on those the check
  // and the clear are not one step: a copy landing in that gap can still be
  // erased (known limit).
  Future<void> _clear() async {
    try {
      await _channel.invokeMethod<Object?>('clear');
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
    _boxId = null;
    _pageId = null;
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
