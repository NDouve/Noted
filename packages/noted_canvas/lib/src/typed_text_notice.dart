// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'noted_theme.dart';
import 'scroll_cue.dart';

// The most of a typed text that a notice shows; Copy has all of it.
const int _shownCharacters = 200;
const int _shownLines = 3;

// The share of the height above the keyboard that a notice's text may take.
const double _mostOfRoom = 0.4;

/// How many times [showTypedTextNotice] was asked to say something. For the app,
/// which has the open editors commit and must know that one of them lost its text;
/// not for box modules (not part of the Box API).
int get typedTextNoticeCount => _count;
int _count = 0;

/// Says [message] about [text] the user typed, whose only copy may be here. The
/// notice stays until the user closes it or presses Copy, which puts all of [text]
/// on the clipboard. Under a [NotedMessenger] it makes way for every other bar and
/// comes back after it. Empty [text]: no Copy. Never for text of an encrypted box
/// (invariant 3).
void showTypedTextNotice(ScaffoldMessengerState? messenger, {required String message, String text = ''}) {
  _count++;
  if (messenger == null || !messenger.mounted) return;
  final shown = text.characters.length > _shownCharacters ? '${text.characters.take(_shownCharacters)}…' : text;
  final bar = SnackBar(
    // Its own: the next notice would take over the state of a pressed Copy.
    key: UniqueKey(),
    persist: true,
    showCloseIcon: true,
    content: Builder(
      key: const ValueKey('typed-text-notice'),
      builder: (context) => ConstrainedBox(
        // Large text over an open keyboard scrolls: Copy and Close stay in sight.
        constraints: BoxConstraints(maxHeight: (MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom) * _mostOfRoom),
        child: ScrollCue(
          cueKey: const ValueKey('typed-text-scroll-cue'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message),
              if (text.isNotEmpty)
                Text(shown, key: const ValueKey('typed-text-shown'), maxLines: _shownLines, overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      ),
    ),
    action: text.isEmpty
        ? null
        : SnackBarAction(
            label: 'Copy',
            onPressed: () => Clipboard.setData(ClipboardData(text: text)).catchError(
              // Not copied: the text is still only here.
              (Object _) => showTypedTextNotice(messenger, message: message, text: text),
            ),
          ),
  );
  messenger is NotedMessengerState ? messenger._showTyped(bar) : messenger.showSnackBar(bar);
}

/// The app's [ScaffoldMessenger]. The notices of [showTypedTextNotice] wait in a
/// list of its own, and the first is on screen only while there is no other bar:
/// one that stays never holds up an error, and nothing that hides or clears the
/// bars drops one.
class NotedMessenger extends ScaffoldMessenger {
  const NotedMessenger({super.key, required super.child});

  @override
  ScaffoldMessengerState createState() => NotedMessengerState();
}

class NotedMessengerState extends ScaffoldMessengerState {
  // The typed-text notices the user hasn't closed.
  final List<SnackBar> _typed = [];

  // The one of them in the messenger's queue, which then holds nothing else.
  SnackBar? _shown;

  // The other bars in the queue, the one on screen first.
  final List<Object> _others = [];

  void _showTyped(SnackBar bar) {
    _typed.add(bar);
    _next();
  }

  void _next() {
    if (!mounted || _shown != null || _others.isNotEmpty || _typed.isEmpty) return;
    final bar = _shown = _typed.first;
    unawaited(
      super.showSnackBar(bar).closed.then((_) {
        if (!identical(_shown, bar)) return; // it made way
        _shown = null;
        _next();
      }),
    );
  }

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(SnackBar snackBar, {AnimationStyle? snackBarAnimationStyle}) {
    if (_shown != null) {
      _shown = null;
      super.removeCurrentSnackBar();
    }
    final bar = super.showSnackBar(snackBar, snackBarAnimationStyle: snackBarAnimationStyle);
    _others.add(bar);
    unawaited(
      bar.closed.then((_) {
        _others.remove(bar);
        _next();
      }),
    );
    return bar;
  }

  // The user closed or copied the notice on screen: any other reason is the app's.
  void _closing(SnackBarClosedReason reason) {
    if (reason case SnackBarClosedReason.action || SnackBarClosedReason.dismiss || SnackBarClosedReason.swipe) _typed.remove(_shown);
  }

  @override
  void hideCurrentSnackBar({SnackBarClosedReason reason = SnackBarClosedReason.hide}) {
    _closing(reason);
    super.hideCurrentSnackBar(reason: reason);
  }

  @override
  void removeCurrentSnackBar({SnackBarClosedReason reason = SnackBarClosedReason.remove}) {
    _closing(reason);
    super.removeCurrentSnackBar(reason: reason);
  }

  @override
  void clearSnackBars() {
    // Those still waiting are dropped without being closed.
    if (_others.length > 1) _others.removeRange(1, _others.length);
    super.clearSnackBars();
  }
}

/// A dialog's content that scrolls ([child]), with [notice] under it, right above
/// the buttons: always in sight, whatever is scrolled, and announced when it
/// appears. A notice longer than half the room scrolls by itself. Give it a width:
/// it can't be measured before layout.
class DialogBodyWithNotice extends StatelessWidget {
  const DialogBodyWithNotice({super.key, this.notice, this.noticeKey, this.noticeStyle, required this.child});

  final String? notice;
  final Key? noticeKey;
  final TextStyle? noticeStyle;
  final Widget child;

  // Room for two lines of large text, when half the room is less.
  static const double _least = 96;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(child: SingleChildScrollView(child: child)),
        if (notice != null)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.min(room.maxHeight, math.max(room.maxHeight / 2, _least))),
            child: Padding(
              padding: EdgeInsets.only(top: NotedMetrics.of(context).space2),
              child: ScrollCue(
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(notice!, key: noticeKey, style: noticeStyle),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
