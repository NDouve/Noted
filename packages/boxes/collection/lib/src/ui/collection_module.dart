// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../collection_model.dart';
import 'card_geometry.dart';
import 'collection_box_view.dart';
import 'collection_scrollbar.dart' show collectionScrollbarSize;
import 'collection_tools.dart';
import 'record_cards.dart' show cardFieldCount, cardSizes;
import 'table_geometry.dart';

/// The size of a new Collection box, in page units.
const Size newCollectionBoxSize = Size(640, 360);

/// Shows the app's page picker and gives the page chosen, or null.
typedef PickCollectionPage = Future<LinkablePage?> Function(BuildContext context, NotedLinkHost host);

/// The Collection box module (`noted.collection`): records with typed fields.
/// On by default and switchable, like drawing.
final class CollectionModule extends BoxModule<CollectionData> {
  CollectionModule({
    this.pickPage,
    this.openAddress,
    this.clock = DateTime.now,
    @visibleForTesting this.codec = const CollectionCodec(),
    @visibleForTesting this.limits = const CollectionLimits(),
  });

  @override
  final BoxCodec<CollectionData> codec;

  /// The caps of an edit.
  final CollectionLimits limits;

  /// Picks the page of a Page field; without it an address is typed.
  final PickCollectionPage? pickPage;

  /// Opens a web address, `http` or `https` only, as the app opens the links of
  /// notes. Without it "Open link" is off for addresses.
  final Future<void> Function(String address)? openAddress;

  /// The time of an edit, and today for the filters about days.
  final DateTime Function() clock;

  /// The Collection box that is worked in, for the commands.
  final ActiveCollection active = ActiveCollection();

  // The view each box shows, by box id, the one shown last at the end. For this
  // session only.
  final Map<String, String> _shown = {};

  /// Box [boxId] shows the view [viewId] now.
  void showsView(String boxId, String viewId) {
    _shown.remove(boxId);
    _shown[boxId] = viewId;
  }

  /// The view box [boxId] shows, or else the one of [data] shown last; the
  /// first when none was, and null when there is none.
  CollectionView? shownView(CollectionData data, [String? boxId]) {
    for (final id in [?_shown[boxId], ..._shown.values.toList().reversed]) {
      if (data.view(id) case final view?) return view;
    }
    return data.shownViews.firstOrNull;
  }

  /// A `.noted-collection.json` file: above the file module (1).
  @override
  int fileAffinity(IncomingFile file) => isCollectionFileName(file.name) ? 2 : 0;

  @override
  Future<(CollectionData, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async {
    if (!isCollectionFileName(file.name)) return null;
    switch (decodeCollectionFile(file.bytes, limits: limits)) {
      case CollectionFileOk(:final data):
        return (data, newCollectionBoxSize);
      case CollectionFileRefused(:final reason):
        store.notify('"${file.name}" $reason${reason.endsWith('.') ? '' : '.'}');
        return null;
    }
  }

  static const Size minTemplateSize = Size(320, 200);
  static const Size maxTemplateSize = Size(960, 640);

  // The width of a box of cards: three beside each other.
  static const double _cardsWidth = 3 * (collectionCardWidth + collectionCardGap) + collectionCardGap;

  /// The columns and records of the first view.
  @override
  Size? templateSize(CollectionData data, Size current) {
    final view = data.shownViews.firstOrNull;
    if (view == null) return null;
    const row = 28.0, header = 32.0;
    final shown = data.fieldsIn(view);
    final (width, height) = switch (view.kind) {
      // The bar, and a label over each value.
      CollectionViewKind.form => (420.0, header + 30 + 24 + shown.length * 64),
      CollectionViewKind.cards => (_cardsWidth, header + _cardsHeight(data, view, shown.length)),
      CollectionViewKind.table => (
        48 + collectionOpenWidth + TableGeometry(shown).width + collectionScrollbarSize,
        header + (data.records.length + 1) * row + collectionScrollbarSize,
      ),
    };
    return Size(
      width.clamp(minTemplateSize.width, maxTemplateSize.width),
      height.clamp(minTemplateSize.height, maxTemplateSize.height),
    );
  }

  static double _cardsHeight(CollectionData data, CollectionView view, int shown) {
    final groups = groupedRecords(data, view, [for (final record in data.records) record.id]);
    return CardGeometry(
      groups: groups == null ? [data.records.length] : [for (final group in groups) group.records.length],
      hasHeadings: groups != null,
      width: _cardsWidth,
      sizes: cardSizes(cardFieldCount(shown, isGrouped: groups != null)),
      canAdd: true,
    ).height;
  }

  @override
  List<Command> commands(CommandHost host) => collectionCommands(this, host);

  @override
  Widget buildEditor(BuildContext context, BoxContext<CollectionData> box) =>
      CollectionBoxView(module: this, box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<CollectionData> box) =>
      CollectionBoxView(module: this, box: box, editable: false);

  @override
  List<ExportFormat> exportFormats(CollectionData data) => [
    ExportFormat.png,
    // A new box has nothing to write.
    if (data.fields.isNotEmpty) ExportFormat.csv,
  ];

  /// PNG: the part of the shown view that fits the box. CSV: every record and
  /// field, whatever the view shows.
  @override
  Future<ExportedFile?> export(CollectionData data, ExportFormat format, ExportContext context) async {
    if (format == ExportFormat.csv) {
      final made = collectionToCsv(data);
      return ExportedFile('', made.bytes, notice: made.notice);
    }
    if (format != ExportFormat.png) return null;
    final bytes = await context.renderView();
    return bytes == null ? null : ExportedFile('', bytes);
  }
}
