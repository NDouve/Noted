// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_clock.dart';
import 'flow_codec.dart';
import 'flow_commands.dart';
import 'flow_export.dart';
import 'flow_view.dart';

/// The flow box module (`noted.flow`): items, statuses, lanes and links in
/// one model, shown as a timeline with a list column. On by default and
/// switchable, like drawing.
final class FlowModule extends BoxModule<FlowData> {
  /// [clock] gives the today line (the device's local time by default).
  /// [weekStart] (1 Monday to 7 Sunday) defaults to the platform locale's,
  /// from CLDR (`flowWeekStart`).
  FlowModule({this.clock = const SystemFlowClock(), int? weekStart})
    : weekStart = weekStart ?? _localeWeekStart();

  final FlowClock clock;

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

  @override
  List<Command> commands(CommandHost host) => flowCommands(this, host);

  @override
  Widget buildEditor(BuildContext context, BoxContext<FlowData> box) =>
      FlowBoxView(module: this, box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<FlowData> box) =>
      FlowBoxView(module: this, box: box, editable: false);

  @override
  List<ExportFormat> exportFormats(FlowData data) => const [ExportFormat.png, ExportFormat.text];

  /// PNG: the host's raster of the read view (light theme). Text: the
  /// snapshot.
  @override
  Future<ExportedFile?> export(FlowData data, ExportFormat format, ExportContext context) =>
      exportFlow(data, format, context);
}
