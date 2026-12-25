// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../photos_model.dart';

/// How a color of a mark is drawn. It is on a photo, not on the theme's
/// surfaces, so it is the same in both themes, as a picked ink color is.
extension MarkColorLook on MarkColor {
  Color get fill => switch (this) {
    MarkColor.red => const Color(0xFFC62828),
    MarkColor.orange => const Color(0xFFFF9800),
    MarkColor.yellow => const Color(0xFFFFEB3B),
    MarkColor.green => const Color(0xFF2E7D32),
    MarkColor.blue => const Color(0xFF1565C0),
    MarkColor.white => const Color(0xFFFFFFFF),
  };

  /// The color around it and of the text on it. One of the two stands out from
  /// whatever the photo has there.
  Color get edge => switch (this) {
    MarkColor.red || MarkColor.green || MarkColor.blue => const Color(0xFFFFFFFF),
    MarkColor.orange || MarkColor.yellow || MarkColor.white => const Color(0xFF000000),
  };

  String get label => '${name[0].toUpperCase()}${name.substring(1)}';
}

/// The colors and text styles around the marks of a photo.
@immutable
final class PhotosLook {
  const PhotosLook({
    required this.background,
    required this.empty,
    required this.surface,
    required this.text,
    required this.muted,
    required this.accent,
    required this.small,
    required this.scaler,
  });

  /// A box on the page is on `surface`; a photo that is worked on is on the
  /// canvas.
  factory PhotosLook.of(BuildContext context, {required bool onCanvas}) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return PhotosLook(
      background: onCanvas ? scheme.surfaceContainerLowest : scheme.surface,
      empty: scheme.surfaceContainerHighest,
      surface: scheme.surface,
      text: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      accent: scheme.primary,
      small: NotedTypography.of(context).small,
      scaler: MediaQuery.textScalerOf(context),
    );
  }

  /// For a picture that is exported. The text size of this device is for its
  /// screen.
  factory PhotosLook.ofPicture(ThemeData theme) {
    final scheme = theme.colorScheme;
    return PhotosLook(
      background: scheme.surface,
      empty: scheme.surfaceContainerHighest,
      surface: scheme.surface,
      text: scheme.onSurface,
      muted: scheme.onSurfaceVariant,
      accent: scheme.primary,
      small: (theme.extension<NotedTypography>() ?? NotedTypography.withColor(scheme.onSurface)).small,
      scaler: TextScaler.noScaling,
    );
  }

  final Color background;

  /// Where a photo has no picture.
  final Color empty;
  final Color surface;
  final Color text;
  final Color muted;
  final Color accent;
  final TextStyle small;
  final TextScaler scaler;

  (Color, Color, Color, Color, Color, Color, TextStyle, TextScaler) get _all =>
      (background, empty, surface, text, muted, accent, small, scaler);

  @override
  bool operator ==(Object other) => other is PhotosLook && other._all == _all;

  @override
  int get hashCode => _all.hashCode;
}
