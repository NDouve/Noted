// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:noted_canvas/noted_canvas.dart' show DesignMetrics;

/// A width the sidebar can have: [DesignMetrics.sidebarWidthMin] to
/// [DesignMetrics.sidebarWidthMax]. A stored width outside it is clamped.
double clampSidebarWidth(double width) =>
    width.clamp(DesignMetrics.sidebarWidthMin, DesignMetrics.sidebarWidthMax);

/// Indent of one level of nesting, in logical pixels.
const double sidebarLevel = 16;

/// How many levels deep a row is drawn indented at [width]:
/// `max(0, floor((width - 192) / 16))`, which keeps 112 px for a title at the
/// narrowest width (depth 3, 4 and 8 at 240, 264 and 320).
int sidebarDepthCap(double width) => math.max(0, ((width - 192) / sidebarLevel).floor());

/// The depth a row of true depth [actual] is drawn at in a sidebar [width]
/// wide. Only the drawing is capped, never the tree.
int sidebarVisualDepth(int actual, double width) =>
    math.min(actual, sidebarDepthCap(width));

/// x of the disclosure center of a page at visual depth [visual].
double sidebarDisclosureX(int visual) => 32 + sidebarLevel * visual;

/// x where the label of a page at visual depth [visual] starts.
double sidebarLabelX(int visual) => 44 + sidebarLevel * visual;
