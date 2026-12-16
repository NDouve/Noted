// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_clock.dart';
import 'flow_codec.dart';
import 'flow_commands.dart' show flowCommands, newFlowBoxSize;
import 'flow_export.dart';
import 'flow_header.dart' show flowHeaderHeight;
import 'flowchart_layout.dart';
import 'roadmap_layout.dart';
import 'tracker_bar.dart' show flowTrackerExtraHeight;
import 'flow_view.dart';
import 'tracker_support.dart' show FlowProposals;

/// The flow box module (`noted.flow`): items, statuses, lanes and links in
/// one model, shown as a timeline with a list column. On by default and
/// switchable, like drawing.
final class FlowModule extends BoxModule<FlowData> {
  /// [clock] gives the today line (the device's local time by default).
  /// [weekStart] (1 Monday to 7 Sunday) defaults to the platform locale's,
  /// from CLDR (`flowWeekStart`).
  FlowModule({this.clock = const SystemFlowClock(), int? weekStart, this.proposals})
    : weekStart = weekStart ?? _localeWeekStart();

  final FlowClock clock;

  /// The tracker proposals the app supplies (task 7b), or null: the Review
  /// panel then has no proposals section.
  final FlowProposals? proposals;

  /// The first day of the week on the timeline's week zoom.
  final int weekStart;

  /// The flow box that has keyboard focus, for the commands.
  final ValueNotifier<FlowBoxTarget?> focused = ValueNotifier(null);

  // The app supports only `en`, so MaterialLocalizations always starts weeks
  // on Sunday; the platform locale says where the user is.
  static int _localeWeekStart() {
    final l = PlatformDispatcher.instance.locale;
    return flowWeekStart(l.languageCode, l.countryCode);
  }

  @override
  BoxCodec<FlowData> get codec => const FlowCodec();

  /// A `.noted-flow.json` file: above the file module (1), so dropping,
  /// pasting or importing one makes a flow box.
  @override
  int fileAffinity(IncomingFile file) => isFlowFileName(file.name) ? 2 : 0;

  /// A flow from a `.noted-flow.json` file, its data read as saved data is,
  /// ids kept and nothing cut. A newer `v`, invalid data or a file over a
  /// limit is refused with a notice (null). Nothing is stored.
  @override
  Future<(FlowData, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async {
    if (!isFlowFileName(file.name)) return null;
    switch (decodeFlowFile(file.bytes)) {
      case FlowFileOk(:final data):
        // A file never gives a grant: whatever settings it carries are stripped.
        return (flowDataForCopy(data), newFlowBoxSize);
      case FlowFileRefused(:final reason):
        store.notify('"${file.name}" $reason.');
        return null;
    }
  }

  /// A flow box from a template fits its frame to what it shows: the
  /// Roadmap's columns (with the "Add phase" column) or the Flowchart's laid
  /// out items (0265, Auto or Manual places alike), under the header (and a
  /// tracker's row and checks strip) and with a few pixels of slack. It
  /// replaces the template's size both ways, so a frame that is too small
  /// grows and one that is much too tall shrinks; never below
  /// [minTemplateSize]. The host bounds the other end. Timeline and Org
  /// chart keep the frame (null).
  @override
  Size? templateSize(FlowData data, Size current) {
    final Size content;
    switch (data.view) {
      case FlowView.roadmap:
        final l = layoutRoadmap(data);
        content = Size(l.contentWidth, l.contentHeight);
      case FlowView.flowchart:
        content = layoutFlowchart(data).bounds.size;
      default:
        return null;
    }
    final head = flowHeaderHeight + flowTrackerExtraHeight(data, strip: true);
    return Size(
      math.max(minTemplateSize.width, content.width),
      math.max(minTemplateSize.height, head + content.height + 8),
    );
  }

  /// The smallest frame [templateSize] gives.
  static const Size minTemplateSize = Size(320, 200);

  @override
  List<Command> commands(CommandHost host) => flowCommands(this, host);

  @override
  Widget buildEditor(BuildContext context, BoxContext<FlowData> box) =>
      FlowBoxView(module: this, box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<FlowData> box) =>
      FlowBoxView(module: this, box: box, editable: false);

  @override
  List<ExportFormat> exportFormats(FlowData data) =>
      const [ExportFormat.png, flowCsvExportFormat, flowJsonExportFormat, ExportFormat.text];

  /// PNG: the host's raster of the read view (light theme). CSV: the lossy
  /// table. JSON: the `.noted-flow.json` file. Text: the snapshot.
  @override
  Future<ExportedFile?> export(FlowData data, ExportFormat format, ExportContext context) =>
      exportFlow(data, format, context);
}
