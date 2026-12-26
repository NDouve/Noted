// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The controls of a model's panel and overlays, of the design system's size.
library;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// A button with words.
class ModelTextButton extends StatelessWidget {
  const ModelTextButton({super.key, required this.label, required this.onPressed, this.icon, this.isOutlined = false});

  /// Framed, where words alone would read as a heading.
  final bool isOutlined;

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final style = TextButton.styleFrom(
      minimumSize: Size(metrics.controlSize, metrics.controlSize),
      padding: EdgeInsets.symmetric(horizontal: metrics.space2),
      textStyle: NotedTypography.of(context).small.copyWith(fontWeight: FontWeight.w600),
    );
    return (isOutlined ? OutlinedButton.new : TextButton.new)(
      onPressed: onPressed,
      style: isOutlined
          ? OutlinedButton.styleFrom(
              minimumSize: style.minimumSize!.resolve({}),
              padding: style.padding!.resolve({}),
              textStyle: style.textStyle!.resolve({}),
            )
          : style,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: metrics.icon), SizedBox(width: metrics.space1)],
          Flexible(child: Text(label, textAlign: TextAlign.center)),
        ],
      ),
    );
  }
}

/// A button with an icon, named for the tooltip and assistive technology.
class ModelIconButton extends StatelessWidget {
  const ModelIconButton({super.key, required this.label, required this.icon, required this.onPressed, this.isOn});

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

/// Words that float over the model, with what can be done about them.
class ModelCard extends StatelessWidget {
  const ModelCard({super.key, required this.text, this.action, this.onClose});

  final String text;
  final Widget? action;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small.copyWith(color: colors.onSurface);
    return Padding(
      padding: EdgeInsets.all(metrics.space2),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border.all(color: colors.outline),
          borderRadius: metrics.borderLg,
          boxShadow: metrics.shadowPopover,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: metrics.space2),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: metrics.space2,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(vertical: metrics.space1),
                  child: Text(text, textAlign: TextAlign.center, style: style),
                ),
                ?action,
                if (onClose != null) ModelIconButton(label: 'Close', icon: Icons.close_rounded, onPressed: onClose),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
