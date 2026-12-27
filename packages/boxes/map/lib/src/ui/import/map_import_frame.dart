// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// The shell of an import dialog: a title, a body that scrolls and the buttons
/// under it. A window too low for that scrolls as a whole, so that large text
/// or an on-screen keyboard never cuts anything off.
class MapImportFrame extends StatelessWidget {
  const MapImportFrame({super.key, required this.title, required this.body, required this.actions});

  final String title;
  final Widget body;
  final List<Widget> actions;

  static const double width = 560;

  /// The height, at text scale 1, under which title and buttons scroll too.
  static const double _low = 480;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final head = Padding(
      padding: EdgeInsets.fromLTRB(m.space6, m.space6, m.space6, m.space3),
      child: Semantics(
        header: true,
        namesRoute: true,
        child: Text(title, style: Theme.of(context).textTheme.titleLarge),
      ),
    );
    final content = Padding(
      padding: EdgeInsets.symmetric(horizontal: m.space6),
      child: body,
    );
    final buttons = Padding(
      padding: EdgeInsets.all(m.space4),
      child: Wrap(alignment: WrapAlignment.end, spacing: m.space2, runSpacing: m.space2, children: actions),
    );
    return Dialog(
      insetPadding: EdgeInsets.all(m.space4),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: width),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isLow = constraints.maxHeight < _low * scale;
            final column = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                head,
                isLow ? content : Flexible(child: SingleChildScrollView(child: content)),
                buttons,
              ],
            );
            return isLow ? SingleChildScrollView(child: column) : column;
          },
        ),
      ),
    );
  }
}
