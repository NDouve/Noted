// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart';

/// Takes the press [event] for the box, so the canvas opens no context menu
/// for it: what is under the pointer didn't become active.
void takePress(PointerDownEvent event) =>
    GestureBinding.instance.gestureArena.add(event.pointer, const _TakenPress()).resolve(GestureDisposition.accepted);

final class _TakenPress implements GestureArenaMember {
  const _TakenPress();

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {}
}
