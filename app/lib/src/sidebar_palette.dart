// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show DesignColors, contrastRatio;

/// The contrast the accent of a binder (its icon and the current-page mark)
/// must have against the sidebar surface, the binder's hover band and its
/// current-page fill.
const double sidebarAccentMinContrast = 3.0;

/// `mix(base, tint, percent)`: opaque per-channel sRGB interpolation,
/// `floor((base * (100 - percent) + tint * percent + 50) / 100)` for each
/// 8-bit channel. Always computed against the stated token, never against a
/// composited row.
Color sidebarMix(Color base, Color tint, int percent) {
  int ch(Color c, int shift) => (c.toARGB32() >> shift) & 0xFF;
  int one(int shift) =>
      (ch(base, shift) * (100 - percent) + ch(tint, shift) * percent + 50) ~/ 100;
  return Color.fromARGB(255, one(16), one(8), one(0));
}

/// The neutral colors of the sidebar (the sidebar redesign spec, 2026-12-08).
class SidebarPalette {
  const SidebarPalette({
    required this.surface,
    required this.ink,
    required this.muted,
    required this.separator,
    required this.guide,
    required this.hover,
    required this.focusRing,
    required this.bandPercent,
    required this.bandHoverPercent,
    required this.currentPercent,
    required this.accentPercent,
  });

  /// `S`: the sidebar surface and the idle page fill.
  final Color surface;

  /// `T`: primary label ink.
  final Color ink;

  /// Muted ink for chevrons, menu glyphs and group labels.
  final Color muted;

  /// Group and rail separator.
  final Color separator;

  /// Branch guide.
  final Color guide;

  /// Unselected page and divider hover.
  final Color hover;

  /// Keyboard focus ring.
  final Color focusRing;

  /// The `mix` percentages of [SidebarRoles].
  final int bandPercent;
  final int bandHoverPercent;
  final int currentPercent;
  final int accentPercent;

  static final light = SidebarPalette._fromTokens(
    DesignColors.light,
    bandPercent: 8,
    bandHoverPercent: 12,
    currentPercent: 18,
    accentPercent: 68,
  );

  static final dark = SidebarPalette._fromTokens(
    DesignColors.dark,
    bandPercent: 12,
    bandHoverPercent: 18,
    currentPercent: 26,
    accentPercent: 80,
  );

  SidebarPalette._fromTokens(
    DesignColors c, {
    required this.bandPercent,
    required this.bandHoverPercent,
    required this.currentPercent,
    required this.accentPercent,
  }) : surface = c.bgSidebar,
       ink = c.text,
       muted = c.textMuted,
       separator = c.border,
       guide = c.border,
       hover = c.surfaceHover,
       focusRing = c.accent;

  static SidebarPalette of(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;
}

/// The colors derived from one color `B` (a stored binder color, or the
/// accent for a standalone page).
class SidebarRoles {
  const SidebarRoles({
    required this.band,
    required this.bandHover,
    required this.current,
    required this.accent,
    required this.spine,
  });

  /// Binder header band.
  final Color band;

  /// Binder header on hover.
  final Color bandHover;

  /// Current-page fill.
  final Color current;

  /// `A`: the icon and the current-page mark.
  final Color accent;

  /// The binder spine.
  final Color spine;

  static final Map<(Color, Color), SidebarRoles> _cache = {};

  /// [compute], remembered by palette surface and [b] (a build asks for the same
  /// few colors over and over).
  factory SidebarRoles.of(SidebarPalette palette, Color b) =>
      _cache.putIfAbsent((palette.surface, b), () => SidebarRoles.compute(palette, b));

  /// The roles of [b] on [palette]. `A` starts at `mix(T, B, accentPercent)`
  /// and loses one point of `B` at a time until it has
  /// [sidebarAccentMinContrast] against the surface, the hover band and the
  /// current-page fill (at 0 it is `T`, which does).
  factory SidebarRoles.compute(SidebarPalette palette, Color b) {
    final s = palette.surface;
    final band = sidebarMix(s, b, palette.bandPercent);
    final bandHover = sidebarMix(s, b, palette.bandHoverPercent);
    final current = sidebarMix(s, b, palette.currentPercent);
    var accent = sidebarMix(palette.ink, b, palette.accentPercent);
    for (var p = palette.accentPercent; p >= 0; p--) {
      accent = sidebarMix(palette.ink, b, p);
      if (contrastRatio(accent, s) >= sidebarAccentMinContrast &&
          contrastRatio(accent, bandHover) >= sidebarAccentMinContrast &&
          contrastRatio(accent, current) >= sidebarAccentMinContrast) {
        break;
      }
    }
    return SidebarRoles(
      band: band,
      bandHover: bandHover,
      current: current,
      accent: accent,
      spine: sidebarMix(s, accent, 72),
    );
  }
}
