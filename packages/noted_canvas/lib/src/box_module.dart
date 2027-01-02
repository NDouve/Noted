// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;

import 'package:flutter/widgets.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_store.dart';
import 'canvas_controller.dart';
import 'canvas_tool.dart';
import 'command_host.dart';
import 'commands.dart';
import 'export_format.dart';

/// What a box module sees of its box while it is on screen.
///
/// The module keeps its live editing state (cursor, selection, the editor's
/// own undo) in its widgets. Content reaches the page only through [commit],
/// which runs the data through the codec's `encode`.
abstract interface class BoxContext<D> {
  String get boxId;

  /// The box's current data. The object a module passed to [commit] comes
  /// back here unchanged, so a module can tell its own edits from changes
  /// made elsewhere (undo, reload) by identity.
  D get data;

  /// The box's rectangle in page coordinates.
  Rect get bounds;

  /// The box is shown but can't be edited.
  bool get readOnly;

  /// The box sizes itself to its content: its type grows with content and
  /// the user hasn't set its height. When false the box keeps its height
  /// and the module scrolls content that overflows (see [BoxScrollScope]).
  bool get autoHeight;

  /// The box was just created by the user and should take keyboard focus.
  bool get autofocus;

  /// Saves new content: encoded by the codec, with a fresh snapshot and a
  /// new revision. Doesn't rebuild the canvas.
  void commit(D data);

  /// Find on page (Box API 0.6): what is being looked for while the find bar
  /// is open, or null. A module may mark the matches in its own content;
  /// the canvas frames the matching boxes either way.
  ValueListenable<BoxFind?> get find;

  /// Asks the host to move or resize the box, for example to grow it with
  /// its content. The host applies the request after the current frame and
  /// ignores it while the user is dragging or resizing that box.
  void requestBounds(Rect bounds);

  /// The page's images and files (Box API 0.7), or null where there are
  /// none (a page that isn't stored in a folder, a conflict preview).
  AttachmentStore? get attachments;

  /// Creates boxes for [files] beside this box (Box API 0.7), for example an
  /// image pasted while the caret is in a note.
  void insertFilesBeside(List<IncomingFile> files);

  /// The view is drawn only to be rasterised for an export (Box API 0.18): it
  /// is read-only, in the light theme, off screen. A module keeps it out of
  /// anything that tracks the boxes the user is working in (the note and AI
  /// modules keep it out of their live-editor registry).
  bool get offscreen;
}

/// The Flutter side of a box type (0034). Each box type is one module.
///
/// The data side is [codec], which has no Flutter dependency.
abstract class BoxModule<D> {
  const BoxModule();

  BoxCodec<D> get codec;

  /// The live box on the canvas.
  Widget buildEditor(BuildContext context, BoxContext<D> box);

  /// The data of a box holding the plain [text] someone typed, lines separated
  /// by `\n` (Box API 0.36, additive). Where the default module gives it, typing
  /// after naming a page starts such a box (0318), and its editor asks
  /// [CanvasController.takeTypedText] for the caret. Null: typing starts none.
  D? dataForTypedText(String text) => null;

  /// How Focus view shows this module's boxes (Box API 0.27).
  FocusLayout get focusLayout => FocusLayout.fill;

  /// The live box in Focus view (Box API 0.27): the module's own larger
  /// editor, by default the normal one. It takes the place of [buildEditor]'s
  /// widget in the tree, so a module that returns the same widget type with
  /// another configuration keeps its live state (caret, draft, undo); one that
  /// returns another type keeps its draft through
  /// `CanvasController.addEditorCommit`.
  Widget buildFocusEditor(BuildContext context, BoxContext<D> box) => buildEditor(context, box);

  /// The box shown read-only.
  Widget buildView(BuildContext context, BoxContext<D> box);

  /// The box's settings panel, if it has settings.
  Widget? buildSettings(BuildContext context, BoxContext<D> box) => null;

  /// Canvas tools this module adds, for example a pen (Box API 0.2).
  List<CanvasTool> get tools => const [];

  /// Commands this module adds, for example "insert table" (Box API 0.4).
  /// Called once for each open page canvas; the canvas owns the commands and
  /// disposes them. Each tool in [tools] is already a command (same id), so
  /// list only the others. Ids are namespaced by module and must be unique.
  List<Command> commands(CommandHost host) => const [];

  /// How the canvas frames this module's boxes (Box API 0.5).
  BoxFrameStyle get frameStyle => BoxFrameStyle.framed;

  /// Renders an image snapshot (0035) as PNG bytes, or returns null for a
  /// text-only snapshot. Not stored yet: Prototype 1 boxes are text only.
  Future<Uint8List?> snapshotImage(D data, Size size) async => null;

  /// How well this module can hold [file] (Box API 0.7): 0 for not at all;
  /// a pasted, dropped or picked file goes to the module with the highest
  /// value (an image module above a module that takes any file).
  int fileAffinity(IncomingFile file) => 0;

  /// Makes the data and size of a new box holding [file], storing the file
  /// through [store] (Box API 0.7). Null if the file can't be used (an
  /// image that doesn't decode).
  Future<(D, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async => null;

  /// The width / height the box keeps while the user resizes it (Box API
  /// 0.7), or null for none. Holding Shift resizes freely.
  double? aspectRatio(D data) => null;

  /// Height in page units added below the part that keeps [aspectRatio]
  /// (Box API 0.8), for example a caption under a picture: while resizing,
  /// `height - aspectRatioExtraHeight = width / aspectRatio`.
  double aspectRatioExtraHeight(D data) => 0;

  /// The frame size that fits [data], for a box that comes from a template
  /// (Box API 0.23, additive), or null to keep [current]. The host asks once
  /// for each box of a page it has just made from a template (any template),
  /// and on no other page. The size may be larger or smaller than [current];
  /// the host bounds it and keeps the box's position. A box with a managed
  /// layout takes only the height.
  Size? templateSize(D data, Size current) => null;

  /// The same content with its files kept the [to] way (Box API 0.7: "Embed
  /// attachments", "Move attachments to folder"), or null if nothing
  /// changes. Names of files that stay in the folder because they are over
  /// [embedLimitBytes] are added to [overLimit].
  Future<D?> convertAttachments(
    D data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async => null;

  /// Whether the live box has a link at the screen point [global] (Box API
  /// 0.15). The canvas asks the topmost box under an Alt/Option click and,
  /// when it answers true, leaves the click to the link (decision 0099)
  /// instead of opening the list of boxes under the point. Default: no links.
  bool linkAt(String boxId, Offset global) => false;

  /// Whether box [id] shows private text on [canvas] now (Box API 0.35): text that
  /// is stored encrypted and is readable only in its editor on the screen. The canvas
  /// asks as a stroke starts in the box, and refuses it: the stroke would be stored
  /// readable. The answer is for that moment: [origin] is the same object until the
  /// box locks or its editor is replaced, and [lock] is what its own Lock button
  /// runs. The canvas asks again before it uses either and keeps no [lock]. Default:
  /// null, no private text.
  ({Object origin, VoidCallback lock})? privateEditor(CanvasController canvas, String id) => null;

  /// The formats this box can be exported in (Box API 0.18), or none, which
  /// turns Export off for the box. The host adds JPEG and PDF after a listed
  /// PNG itself (and drops a `jpeg` or `pdf` listed here).
  List<ExportFormat> exportFormats(D data) => const [];

  /// Makes the file for [format], one of [exportFormats], from the box's
  /// saved [data] (Box API 0.18). Null when it can't (the host then says
  /// nothing was exported).
  Future<ExportedFile?> export(D data, ExportFormat format, ExportContext context) async => null;

  /// Untyped [exportFormats], for the host.
  List<ExportFormat> hostExportFormats(Object? data) => data is D ? exportFormats(data) : const [];

  /// Untyped [export], for the host.
  Future<ExportedFile?> hostExport(Object? data, ExportFormat format, ExportContext context) async =>
      data is D ? await export(data, format, context) : null;

  /// Untyped [dataForTypedText], for the canvas.
  Object? hostDataForTypedText(String text) => dataForTypedText(text);

  /// Untyped [createFromFile], for the canvas.
  Future<(Object?, Size)?> hostCreateFromFile(IncomingFile file, AttachmentStore store) async =>
      await createFromFile(file, store);

  /// Untyped [aspectRatio], for the canvas.
  double? hostAspectRatio(Object? data) => data is D ? aspectRatio(data) : null;

  /// Untyped [templateSize], for the host.
  Size? hostTemplateSize(Object? data, Size current) => data is D ? templateSize(data, current) : null;

  /// Untyped [aspectRatioExtraHeight], for the canvas.
  double hostAspectRatioExtraHeight(Object? data) => data is D ? aspectRatioExtraHeight(data) : 0;

  /// Untyped [convertAttachments], for the canvas.
  Future<Object?> hostConvertAttachments(
    Object? data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async => data is D ? await convertAttachments(data, to, store, overLimit) : null;

  /// Called by the box host. Keeps [D] typed across the untyped host.
  Widget hostBuild(BuildContext context, BoxBinding binding) {
    final box = _TypedBoxContext<D>(binding);
    return binding.readOnly
        ? buildView(context, box)
        : binding.focusView
        ? buildFocusEditor(context, box)
        : buildEditor(context, box);
  }
}

/// The host's untyped side of a [BoxContext].
final class BoxBinding {
  const BoxBinding({
    required this.boxId,
    required this.data,
    required this.bounds,
    required this.readOnly,
    required this.autoHeight,
    required this.autofocus,
    required this.commit,
    this.commitEndingContentHistory,
    required this.requestBounds,
    this.find,
    this.attachments,
    this.insertFilesBeside,
    this.offscreen = false,
    this.focusView = false,
    this.hidden = false,
  });

  final String boxId;
  final Object? data;
  final Rect bounds;
  final bool readOnly;
  final bool autoHeight;
  final bool autofocus;
  final void Function(Object? data) commit;

  /// [commit], after which no Undo or Redo brings back what the box held before
  /// (Box API 0.35), or null where the host keeps no history.
  final void Function(Object? data)? commitEndingContentHistory;
  final void Function(Rect bounds) requestBounds;

  /// Find on page, or null where there is none (a conflict dialog preview).
  final ValueListenable<BoxFind?>? find;

  /// The page's images and files, or null.
  final AttachmentStore? attachments;

  /// Creates boxes beside this one, or null where boxes can't be added.
  final void Function(List<IncomingFile> files)? insertFilesBeside;

  /// The view is drawn only to be rasterised for an export (see
  /// [BoxContext.offscreen]).
  final bool offscreen;

  /// The box is in Focus view: the module's [BoxModule.buildFocusEditor] is
  /// used.
  final bool focusView;

  /// Focus view shows another box, so this one isn't drawn (Box API 0.30). Its
  /// widget stays in the tree; a module reads it as `box.hidden`.
  final bool hidden;
}

/// Whether Focus view hides a box (Box API 0.30). An extension, so that code
/// that implements [BoxContext] needs no change.
extension BoxVisibility<D> on BoxContext<D> {
  bool get hidden => switch (this) {
    final _TypedBoxContext<D> box => box._b.hidden,
    _ => false,
  };
}

/// A commit no Undo or Redo goes back over (Box API 0.35): what the box held
/// before must not come back, for example under a passphrase it no longer has. An
/// extension, so that code that implements [BoxContext] needs no change.
extension BoxHistoryBoundary<D> on BoxContext<D> {
  /// Commits [data] and ends Undo and Redo of this box's content before it. Steps on
  /// its place and size, and its adding, stay. Where the host can't promise that
  /// (a preview, a context of another kind), nothing is committed.
  void commitEndingContentHistory(D data) {
    if (this case final _TypedBoxContext<D> box) box._b.commitEndingContentHistory?.call(data);
  }
}

final class _TypedBoxContext<D> implements BoxContext<D> {
  _TypedBoxContext(this._b);

  final BoxBinding _b;

  @override
  String get boxId => _b.boxId;
  @override
  D get data => _b.data as D;
  @override
  Rect get bounds => _b.bounds;
  @override
  bool get readOnly => _b.readOnly;
  @override
  bool get autoHeight => _b.autoHeight;
  @override
  bool get autofocus => _b.autofocus;
  @override
  void commit(D data) => _b.commit(data);
  @override
  void requestBounds(Rect bounds) => _b.requestBounds(bounds);
  @override
  ValueListenable<BoxFind?> get find => _b.find ?? _noFind;
  @override
  AttachmentStore? get attachments => _b.attachments;
  @override
  void insertFilesBeside(List<IncomingFile> files) => _b.insertFilesBeside?.call(files);
  @override
  bool get offscreen => _b.offscreen;

  static final ValueNotifier<BoxFind?> _noFind = ValueNotifier<BoxFind?>(null);
}

/// How Focus view shows a module's boxes (Box API 0.27).
enum FocusLayout {
  /// The box is laid out at the size of the canvas area, at 100%: content that
  /// reflows.
  fill,

  /// The box keeps its own size and the view is fitted to it: content in page
  /// coordinates (ink), or that keeps its proportions (a picture).
  scale,
}

/// How the canvas frames a module's boxes (Box API 0.5, BoxFrame
/// guidelines).
enum BoxFrameStyle {
  /// A surface fill and a hairline frame while idle; an accent border when
  /// selected.
  framed,

  /// No fill and no frame until selected (the drawing box: ink straight on
  /// the page); a dashed accent outline when selected.
  framelessUntilSelected,
}
