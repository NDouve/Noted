// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Where the credit goes: the credit while imagery is on the screen, else what
/// became of it.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../map_model.dart';
import 'imagery_status.dart';
import 'imagery_text.dart';
import 'map_overlay.dart';
import 'map_painting.dart';

/// Null for [ImageryPhase.none]: there is nothing to say.
String? imageryWords(ImageryPhase phase, {bool canMove = true}) => switch (phase) {
  ImageryPhase.none => null,
  ImageryPhase.shown => imageryCredit,
  ImageryPhase.loading => imageryLoadingText,
  ImageryPhase.failed => canMove ? imageryFailedText : imageryFailedOnPageText,
  ImageryPhase.absent => imageryAbsentText,
};

/// The words of [phase], right of the scale [bar] and never over it. The words
/// that change are told to assistive technology.
class ImageryNote extends StatelessWidget {
  const ImageryNote({
    super.key,
    required this.phase,
    required this.bar,
    required this.width,
    required this.gap,
    required this.style,
    required this.look,
    this.textKey,
    this.canMove = true,
  });

  final ImageryPhase phase;

  /// Whether the user can move the map here.
  final bool canMove;
  final MapScaleBar? bar;

  /// The width of the map.
  final double width;

  /// The room left at each side.
  final double gap;
  final TextStyle style;
  final MapLook look;
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    final words = imageryWords(phase, canMove: canMove);
    if (words == null) return const SizedBox.shrink();
    var left = width / 3;
    // The credit keeps its place; other words are longer and clear the bar,
    // whose label can be wider than its line.
    if (phase != ImageryPhase.shown) {
      if (bar case final bar? when bar.pixels < width) {
        final label = TextPainter(
          text: TextSpan(text: bar.label, style: style),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        left = math.max(left, math.max(bar.pixels, label.width) + 2 * gap);
        label.dispose();
      }
    }
    return Padding(
      padding: EdgeInsets.only(left: math.max(0, left - gap)),
      child: Align(
        alignment: Alignment.bottomRight,
        child: Semantics(
          container: true,
          liveRegion: phase != ImageryPhase.shown,
          child: Text(
            words,
            key: textKey,
            textAlign: TextAlign.right,
            style: style.copyWith(color: look.text, shadows: mapHalo(look)),
          ),
        ),
      ),
    );
  }
}
