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

// The notices of each messenger that the user hasn't closed, shown or waiting.
final Expando<Set<_TypedText>> _open = Expando();

typedef _TypedText = ({String message, String text, Object id});

/// [ScaffoldMessengerState.clearSnackBars], but the notices of
/// [showTypedTextNotice] come back, also those still waiting for their turn: after
/// a bar shown right after this call.
void clearSnackBarsButTypedText(ScaffoldMessengerState messenger) {
  final open = [...?_open[messenger]];
  _open[messenger]?.clear();
  messenger.clearSnackBars();
  scheduleMicrotask(() {
    for (final n in open) {
      showTypedTextNotice(messenger, message: n.message, text: n.text);
    }
  });
}

/// Says [message] about [text] the user typed, whose only copy may be here. The
/// notice stays until the user closes it or presses Copy, which puts all of [text]
/// on the clipboard: when another notice takes its place, it comes back after that
/// one. Empty [text]: no Copy. Never for text of an encrypted box (invariant 3).
void showTypedTextNotice(ScaffoldMessengerState? messenger, {required String message, String text = ''}) {
  if (messenger == null || !messenger.mounted) return;
  void again() => showTypedTextNotice(messenger, message: message, text: text);
  final shown = text.characters.length > _shownCharacters ? '${text.characters.take(_shownCharacters)}…' : text;
  final _TypedText notice = (message: message, text: text, id: Object());
  (_open[messenger] ??= {}).add(notice);
  final bar = messenger.showSnackBar(
    SnackBar(
      key: const ValueKey('typed-text-notice'),
      persist: true,
      showCloseIcon: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message),
          if (text.isNotEmpty)
            Text(shown, key: const ValueKey('typed-text-shown'), maxLines: _shownLines, overflow: TextOverflow.ellipsis),
        ],
      ),
      action: text.isEmpty
          ? null
          : SnackBarAction(
              label: 'Copy',
              // Not copied: the text is still only here.
              onPressed: () => Clipboard.setData(ClipboardData(text: text)).catchError((Object _) => again()),
            ),
    ),
  );
  unawaited(
    bar.closed.then((reason) {
      // Not there any more: [clearSnackBarsButTypedText] has shown it again.
      if (!_open[messenger]!.remove(notice)) return;
      if (reason == SnackBarClosedReason.hide || reason == SnackBarClosedReason.remove) again();
    }),
  );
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
