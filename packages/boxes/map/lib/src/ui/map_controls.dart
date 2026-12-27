// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The controls of a map's panel and overlays, all of the design system's size.
library;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_active.dart';

/// A button with words.
class MapTextButton extends StatelessWidget {
  const MapTextButton({super.key, required this.label, required this.onPressed, this.icon, this.isSelected = false});

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  /// Marked as the one in use.
  final bool isSelected;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    return Semantics(
      selected: isSelected ? true : null,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: Size(metrics.controlSize, metrics.controlSize),
          padding: EdgeInsets.symmetric(horizontal: metrics.space2),
          backgroundColor: isSelected ? colors.secondaryContainer : null,
          textStyle: NotedTypography.of(context).small.copyWith(fontWeight: FontWeight.w600),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: metrics.icon), SizedBox(width: metrics.space1)],
            Flexible(child: Text(label, textAlign: TextAlign.center)),
          ],
        ),
      ),
    );
  }
}

/// A button with an icon, named for the tooltip and assistive technology.
class MapIconButton extends StatelessWidget {
  const MapIconButton({super.key, required this.label, required this.icon, required this.onPressed, this.isOn});

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  /// For a button that switches something.
  final bool? isOn;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return Semantics(
      toggled: isOn,
      child: IconButton(
        tooltip: label,
        iconSize: metrics.icon,
        constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
        padding: EdgeInsets.zero,
        color: isOn == true ? Theme.of(context).colorScheme.primary : null,
        icon: Icon(icon),
        onPressed: onPressed,
      ),
    );
  }
}

/// Something that floats over the map.
class MapCard extends StatelessWidget {
  const MapCard({super.key, required this.child, this.outline});

  final Widget child;
  final Color? outline;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: outline ?? colors.outline),
        borderRadius: metrics.borderLg,
        boxShadow: metrics.shadowPopover,
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}

/// What the map tells the user.
class MapNoticeCard extends StatelessWidget {
  const MapNoticeCard({super.key, required this.map, required this.notice});

  final ActiveMap map;
  final MapNotice notice;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small.copyWith(color: colors.onSurface);
    return MapCard(
      outline: notice.isProblem ? colors.error : null,
      child: Padding(
        padding: EdgeInsets.only(left: metrics.space3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              notice.isProblem ? Icons.warning_rounded : Icons.info_outline_rounded,
              size: metrics.icon,
              color: notice.isProblem ? colors.error : colors.onSurfaceVariant,
            ),
            SizedBox(width: metrics.space2),
            Flexible(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: metrics.space2),
                child: Text(notice.text, style: style),
              ),
            ),
            if (notice.actionLabel case final label?) MapTextButton(label: label, onPressed: notice.action),
            MapIconButton(label: 'Close', icon: Icons.close_rounded, onPressed: map.closeNotice),
          ],
        ),
      ),
    );
  }
}
