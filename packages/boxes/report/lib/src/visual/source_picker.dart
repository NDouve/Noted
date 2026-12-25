// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'setup_controls.dart';
import 'sheet_offers.dart';
import 'visual_edits.dart';

/// The key of the button of a sheet, by the ids of its box and of itself.
Key sheetOfferKey(String box, String sheet) => ValueKey('visual-sheet-$box-$sheet');

/// The key of the button that asks for a file.
const Key chooseFileKey = ValueKey('visual-choose-file');

/// Offers the sheets of the page and a file. Picking one makes it the source.
class SourcePicker extends StatelessWidget {
  const SourcePicker({super.key, required this.edits, this.first, this.onPicked, this.onCancel});

  final VisualEdits edits;

  /// The focus of the first offer.
  final FocusNode? first;

  /// Something was picked, and is the source now.
  final VoidCallback? onPicked;

  /// There while a source is replaced.
  final VoidCallback? onCancel;

  Future<void> _pick(Future<bool> picked) async {
    if (await picked) onPicked?.call();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // The page may have got a Sheet, or another title in one.
    listenable: Listenable.merge([edits, edits.canvas.boxes.changes]),
    builder: (context, _) {
      final metrics = NotedMetrics.of(context), boxes = edits.canvas.boxes;
      final offers = sheetOffers(boxes), hasFiles = edits.files() != null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SetupText(
            offers.isNotEmpty
                ? 'Pick a Sheet${hasFiles ? ' or a file' : ''} to make a chart from.'
                : [
                    hasClosedSheet(boxes)
                        ? 'No Sheet on this page can be read here.'
                        : 'There is no Sheet on this page.',
                    hasFiles ? 'Choose a CSV or JSON file.' : 'Add one first.',
                  ].join(' '),
          ),
          if (edits.problem case final problem?)
            Semantics(liveRegion: true, child: SetupText(problem, isProblem: true)),
          for (final (i, offer) in offers.indexed) _offer(context, offer, i == 0 ? first : null),
          Wrap(
            spacing: metrics.space2,
            children: [
              if (hasFiles)
                SetupButton(
                  key: chooseFileKey,
                  focusNode: offers.isEmpty ? first : null,
                  text: edits.isReading ? 'Reading the file…' : 'Choose a file',
                  icon: Icons.upload_file_rounded,
                  onPressed: edits.isReading ? null : () => _pick(edits.pickFile()),
                ),
              if (onCancel != null) SetupButton(text: 'Cancel', onPressed: onCancel),
            ],
          ),
        ],
      );
    },
  );

  Widget _offer(BuildContext context, SheetOffer offer, FocusNode? focusNode) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1),
      child: Tooltip(
        message: '${offer.name}\n${offer.details}',
        excludeFromSemantics: true,
        child: OutlinedButton(
          key: sheetOfferKey(offer.source.box, offer.source.sheet),
          focusNode: focusNode,
          onPressed: () => _pick(edits.pick(offer.source)),
          style: OutlinedButton.styleFrom(
            minimumSize: Size(0, metrics.controlSize),
            padding: EdgeInsets.symmetric(horizontal: metrics.space3, vertical: metrics.space2),
            alignment: AlignmentDirectional.centerStart,
            foregroundColor: scheme.onSurface,
            shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
            side: BorderSide(color: NotedColors.of(context).outlineControl),
          ),
          child: Row(
            children: [
              Icon(Icons.grid_on_rounded, size: metrics.icon),
              SizedBox(width: metrics.space3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      offer.name,
                      semanticsLabel: offer.name,
                      style: type.body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      offer.details,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.small.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
