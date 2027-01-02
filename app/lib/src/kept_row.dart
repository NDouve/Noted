// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'kept_page_view.dart' show showKeptPages;
import 'notebook.dart';

/// The line under a folder that is held, gone or away which says what is kept in
/// recovery for it. A click shows the kept text (0317).
class KeptRow extends StatelessWidget {
  const KeptRow({super.key, required this.notebook, required this.path, required this.text, this.of, this.close = false});

  final Notebook notebook;
  final String path;
  final String text;

  /// The id of the other binder that the line is about; null: the folder's own.
  final String? of;

  /// Right under the row above.
  final bool close;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.only(left: 28, right: m.space1, top: close ? 0 : m.space1),
      child: TextButton(
        style: TextButton.styleFrom(
          alignment: Alignment.centerLeft,
          foregroundColor: color,
          padding: EdgeInsets.symmetric(horizontal: m.space2, vertical: m.space1),
          minimumSize: Size(0, m.touch ? m.touchTarget : 0),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: m.borderMd),
        ),
        onPressed: () => showKeptPages(context, notebook, path, of: of),
        child: Row(
          children: [
            Expanded(
              child: Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color)),
            ),
            Icon(Icons.chevron_right_rounded, size: m.icon, color: color),
          ],
        ),
      ),
    );
  }
}
