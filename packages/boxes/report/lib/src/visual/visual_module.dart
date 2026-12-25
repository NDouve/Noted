// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show base64Encode;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show AttachmentRef, convertAttachment;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../model/result_csv.dart';
import '../model/visual_codec.dart';
import '../model/visual_data.dart';
import '../source/visual_reader.dart';
import '../source/visual_state.dart';
import 'visual_body.dart';
import 'visual_box_view.dart';
import 'visual_tools.dart';

/// The size of a new Visual box, in page units.
const Size newVisualBoxSize = Size(480, 360);

/// The Visual box module (`noted.visual`): a chart, a table or a number from a
/// Sheet on the page or from a CSV or JSON file. It is set up in Focus view.
final class VisualModule extends BoxModule<VisualData> {
  VisualModule();

  @override
  final BoxCodec<VisualData> codec = const VisualCodec();

  /// Whether the setup shows in Focus view, as the user left it.
  final ValueNotifier<bool> setupIsOpen = ValueNotifier(true);

  /// Whether the box [id] of [canvas] can be set up now.
  bool canSetUp(CanvasController canvas, String? id) {
    if (id == null || canvas.isDisposed || canvas.readOnly) return false;
    final node = canvas.page.node(id);
    return node is BoxRecord && node.typeId == VisualCodec.id && !node.isSealed && canvas.canFocusView(id);
  }

  /// Opens the setup of the box [id] in Focus view, or closes it when it is
  /// there.
  void showSetup(CanvasController canvas, String id) {
    if (!canSetUp(canvas, id)) return;
    if (canvas.focusViewId == id) {
      setupIsOpen.value = !setupIsOpen.value;
    } else {
      setupIsOpen.value = true;
      canvas.enterFocusView(id);
    }
  }

  @override
  List<Command> commands(CommandHost host) => visualCommands(this, host);

  @override
  FocusLayout get focusLayout => FocusLayout.fill;

  @override
  Widget buildEditor(BuildContext context, BoxContext<VisualData> box) => VisualBoxView(module: this, box: box);

  @override
  Widget buildFocusEditor(BuildContext context, BoxContext<VisualData> box) =>
      VisualBoxView(module: this, box: box, editing: true);

  @override
  Widget buildView(BuildContext context, BoxContext<VisualData> box) => box.offscreen
      ? VisualBody(data: box.data, state: _held[box.data] ?? const Calculating(), isOffscreen: true)
      : VisualBoxView(module: this, box: box);

  /// The results of the exports under way, for the first frame of the picture.
  final Map<VisualData, VisualReady> _held = Map.identity();

  @visibleForTesting
  int get heldResults => _held.length;

  @override
  List<ExportFormat> exportFormats(VisualData data) => const [ExportFormat.png, ExportFormat.csv];

  /// The chart of what the page holds now, whatever the screen is at.
  @override
  Future<ExportedFile?> export(VisualData data, ExportFormat format, ExportContext context) async {
    if (format != ExportFormat.png && format != ExportFormat.csv) return null;
    final state = await resultFor(data, context.page, context.attachments);
    if (state is! VisualReady) throw ExportRefused(state.text ?? '');
    final notice = _noticeOf(state);
    if (format == ExportFormat.csv) return ExportedFile('', resultToCsv(data, state.result), notice: notice);
    _held[data] = state;
    final Uint8List? png;
    try {
      png = await context.renderView();
    } finally {
      _held.remove(data);
    }
    return png == null ? null : ExportedFile('', png, notice: notice);
  }

  static String? _noticeOf(VisualReady ready) {
    final parts = [
      ?filterNotice(ready),
      for (final (:name, :count) in ready.invalid)
        '$count ${count == 1 ? 'value' : 'values'} in “$name” couldn\'t be used.',
    ];
    return parts.isEmpty ? null : parts.join(' ');
  }

  @override
  Future<VisualData?> convertAttachments(
    VisualData data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async {
    final ref = AttachmentRef.fromJson(data.file?.file);
    if (ref == null) return null;
    final other = await convertAttachment(ref, to, store, overLimit);
    if (other == null) return null;
    final bytes = other.bytes;
    return data.withFile(name: other.file, data: bytes == null ? null : base64Encode(bytes));
  }

  /// A chart in a template keeps the size it has there, unless that is too small
  /// for one.
  @override
  Size? templateSize(VisualData data, Size current) {
    final size = Size(math.max(current.width, 320), math.max(current.height, 240));
    return size == current ? null : size;
  }
}
