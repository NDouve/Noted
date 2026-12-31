// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// The kinds of text in a plan.
enum PlanTextKind {
  /// A room's name.
  name,

  /// What is under a name, and a symbol's label.
  note,

  /// A length.
  measure,
}

enum PlanTone { normal, muted, error, selected }

/// The colors and text styles of a plan.
@immutable
final class PlanLook {
  const PlanLook({
    required this.background,
    required this.text,
    required this.muted,
    required this.error,
    required this.accent,
    required this.accentSoft,
    required this.grid,
    required this.small,
    required this.scaler,
  });

  /// A box on the page is on `surface`; a plan that is worked in is a canvas.
  factory PlanLook.of(BuildContext context, {required bool onCanvas}) =>
      PlanLook.from(Theme.of(context), onCanvas: onCanvas, scaler: MediaQuery.textScalerOf(context));

  factory PlanLook.from(ThemeData theme, {required bool onCanvas, required TextScaler scaler}) {
    final scheme = theme.colorScheme;
    final colors = theme.extension<NotedColors>() ?? NotedColors.forBrightness(theme.brightness);
    final typography = theme.extension<NotedTypography>() ?? NotedTypography.withColor(scheme.onSurface);
    return PlanLook(
      background: onCanvas ? scheme.surfaceContainerLowest : scheme.surface,
      text: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      error: scheme.error,
      accent: scheme.primary,
      accentSoft: scheme.primaryContainer,
      // On a box the paper's line would not show in dark.
      grid: onCanvas ? colors.paperLine : scheme.outlineVariant,
      small: typography.small,
      scaler: scaler,
    );
  }

  final Color background;
  final Color text;
  final Color muted;
  final Color error;
  final Color accent;
  final Color accentSoft;
  final Color grid;
  final TextStyle small;
  final TextScaler scaler;

  TextStyle style(PlanTextKind kind, PlanTone tone) => small.copyWith(
    color: switch (tone) {
      PlanTone.normal => text,
      PlanTone.muted => muted,
      PlanTone.error => error,
      PlanTone.selected => accent,
    },
    fontWeight: kind == PlanTextKind.name ? FontWeight.w600 : null,
    fontFeatures: kind == PlanTextKind.note ? null : const [FontFeature.tabularFigures()],
  );

  (Color, Color, Color, Color, Color, Color, Color, TextStyle, TextScaler) get _all =>
      (background, text, muted, error, accent, accentSoft, grid, small, scaler);

  @override
  bool operator ==(Object other) => other is PlanLook && other._all == _all;

  @override
  int get hashCode => _all.hashCode;
}
