// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Whether a widget is on the screen, measured: the canvas keeps every box in
/// the tree, wherever its view is.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Whether any of [box] is inside the window: its rectangle taken up through
/// its ancestors, cut by each one's clip, and gone under one that doesn't paint
/// its child (another box's Focus view, an offstage page).
bool isOnScreen(RenderBox box) {
  if (!box.attached || !box.hasSize) return false;
  var rect = Offset.zero & box.size;
  RenderObject child = box;
  for (var parent = child.parent; parent != null; child = parent, parent = parent.parent) {
    if (!parent.paintsChild(child)) return false;
    // The window itself. Its transform is the device's pixel ratio.
    if (parent is RenderView) return _isArea(rect.intersect(Offset.zero & parent.size));
    final clip = parent.describeApproximatePaintClip(child);
    final transform = Matrix4.identity();
    parent.applyPaintTransform(child, transform);
    rect = MatrixUtils.transformRect(transform, rect);
    if (clip != null) rect = rect.intersect(clip);
    if (!_isArea(rect)) return false;
  }
  return false;
}

bool _isArea(Rect rect) => rect.isFinite && rect.width > 0 && rect.height > 0;

/// Tells [onChanged] whether [child] is on the screen, first after its first
/// drawn frame and then after each frame that changes it. It never asks for a
/// frame itself.
class OnScreen extends SingleChildRenderObjectWidget {
  const OnScreen({super.key, required this.onChanged, super.child});

  final ValueChanged<bool> onChanged;

  @override
  RenderOnScreen createRenderObject(BuildContext context) => RenderOnScreen(onChanged);

  @override
  void updateRenderObject(BuildContext context, RenderOnScreen renderObject) => renderObject.onChanged = onChanged;
}

class RenderOnScreen extends RenderProxyBox {
  RenderOnScreen(this.onChanged);

  ValueChanged<bool> onChanged;

  bool? _last;
  bool _waiting = false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _wait();
  }

  @override
  void detach() {
    _last = null;
    super.detach();
  }

  // A post-frame callback waits for the next frame someone else asks for.
  void _wait() {
    if (_waiting) return;
    _waiting = true;
    SchedulerBinding.instance.addPostFrameCallback(_measure);
  }

  void _measure(Duration _) {
    _waiting = false;
    if (!attached) return;
    final now = isOnScreen(this);
    if (now != _last) {
      _last = now;
      onChanged(now);
    }
    _wait();
  }
}
