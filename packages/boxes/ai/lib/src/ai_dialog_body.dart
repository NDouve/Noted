// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics, ScrollCue;

/// A message of a dialog: [about] is the change it is about, if any.
typedef AiDialogMessage = ({String key, String? about, String text, bool isError});

/// A dialog's content that scrolls ([child]), with [messages] under it, right
/// above the buttons: always in sight, whatever is scrolled, and announced when
/// they appear. Give it a width: it can't be measured before layout.
class AiDialogBody extends StatelessWidget {
  const AiDialogBody({super.key, this.cueKey, required this.messages, required this.child});

  final Key? cueKey;
  final List<AiDialogMessage> messages;
  final Widget child;

  // Room for two lines of large text, when half the room is less.
  static const double _least = 96;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final small = Theme.of(context).textTheme.bodySmall;
    final error = small?.copyWith(color: Theme.of(context).colorScheme.error);
    return LayoutBuilder(
      builder: (context, room) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(child: ScrollCue(cueKey: cueKey, child: child)),
          if (messages.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: math.min(room.maxHeight, math.max(room.maxHeight / 2, _least))),
              child: ScrollCue(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final n in messages)
                      Padding(
                        padding: EdgeInsets.only(top: m.space2),
                        child: Semantics(
                          container: true,
                          liveRegion: true,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (n.about != null)
                                Text(n.about!, style: (n.isError ? error : small)?.copyWith(fontWeight: FontWeight.w600)),
                              Text(n.text, key: ValueKey(n.key), style: n.isError ? error : small),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
