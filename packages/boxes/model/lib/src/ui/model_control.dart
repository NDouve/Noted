// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io' show FileSystemException;
import 'dart:ui' show Size;

import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;
import 'package:noted_core/noted_core.dart' show BoxRecord, commitBox, mergeLosesRecord, mergePage;

import '../../model_model.dart';
import '../render/model_renderer.dart';
import 'model_edits.dart';
import 'model_loader.dart';
import 'model_measure.dart';
import 'model_measure_painter.dart';
import 'model_module.dart';
import 'model_picture_maker.dart';
import 'model_viewport.dart';
import 'model_words_ui.dart';

/// Asks which unit the numbers of an STL are in; null adds nothing.
typedef AskModelUnit = Future<ModelFileUnit?> Function(String fileName);

/// One box's model and everything the user can do with it. A key, a button and
/// the panel call the same method.
final class ModelControl extends ChangeNotifier {
  ModelControl({
    required this.module,
    required this.boxId,
    required this.canvas,
    required this._data,
    required this._store,
    required this.askUnit,
  }) {
    module.addLive(this);
    viewport = ModelViewport(
      onMoved: (place) {
        if (isInFocusView) module.keepPlace(boxId, place);
      },
      onFailed: (renderer) => loader.failed(renderer),
    );
    loader = ModelLoader(
      budget: module.budget,
      limits: module.limits,
      maker: module.renderer,
      isBrowser: module.isBrowser,
    )..addListener(_tell);
    measure = ModelMeasure(
      pick: (at, within) => viewport.pickAt(at, snapWithin: within),
      file: () => loader.isReady ? loader.hash : null,
      add: _addMeasurement,
      onToggled: _tell,
    );
    loader.addListener(measure.fileChanged);
    loader.share.isWaiting = () => (edits?.isWaiting ?? false) || isExporting;
    if (canvas case final canvas?) {
      edits = ModelEdits(
        canvas: canvas,
        boxId: boxId,
        codec: module.codec,
        say: say,
        notify: _notify,
        isReadOnly: () => isReadOnly,
      )..addListener(_tell);
    }
  }

  final ModelModule module;
  final String boxId;

  /// Null in a preview, where nothing is edited.
  final CanvasController? canvas;

  final AskModelUnit askUnit;
  final ModelData Function() _data;
  final AttachmentStore? Function() _store;

  late final ModelViewport viewport;
  late final ModelLoader loader;
  late final ModelMeasure measure;
  ModelEdits? edits;

  bool isInFocusView = false;
  bool isReadOnly = false;
  bool isAdding = false;
  bool _isDisposed = false;

  /// A line for the user over the model.
  String? notice;

  ModelData get data => _data();

  int _exports = 0;

  /// Whether an export draws with this box's model: it stays until then.
  bool get isExporting => _exports > 0;

  void beginExport() {
    _exports++;
    _tell();
  }

  void endExport() {
    _exports--;
    _tell();
  }

  /// What the drawing was last shown with, for an export of it.
  ({Color back, ModelInk ink})? look;

  bool get canEdit => !isReadOnly && edits != null;

  /// Whether what needs the triangles can be done.
  bool get hasModel => loader.isReady;

  void _tell() {
    if (!_isDisposed) notifyListeners();
  }

  void say(String words) {
    notice = words;
    _tell();
  }

  void closeNotice() {
    notice = null;
    _tell();
  }

  // Where a notice goes when the box is gone from the screen.
  AttachmentStore? _noticed;

  void _notify(String words) {
    (_store() ?? _noticed)?.notify(words);
    say(words);
  }

  // Edits --------------------------------------------------------------------

  void _edit(ModelChange change) {
    if (!canEdit) return;
    notice = null;
    edits!.add(change);
    _tell();
  }

  /// An edit that changes the picture: it needs the model.
  void _editLook(ModelChange change) {
    final renderer = loader.renderer, description = loader.description;
    if (!canEdit || renderer == null || description == null) return;
    notice = null;
    _noticed = _store();
    edits!.add(change, file: loader.hash, picture: (after) => _picture(renderer, description, after));
    _tell();
  }

  Future<ModelPicture?> _picture(ModelRenderer renderer, ModelDescription description, ModelData after) {
    final bounds = canvas?.page.node(boxId)?.bounds;
    if (bounds == null) return Future.value();
    return makeBoxPicture(
      renderer,
      description,
      after,
      Size(bounds.width, bounds.height),
      isBrowser: module.isBrowser,
      onTooDense: () {
        _denseLook = after.look;
        if (!_saidDense) say(ModelText.tooDenseForPicture);
        _saidDense = true;
      },
    );
  }

  ModelLook? _denseLook;
  bool _saidDense = false;

  /// Whether the picture of [data] as it looks was refused for its density: its
  /// view is then as kept as it can be.
  bool isTooDense(ModelData data) => data.look == _denseLook;

  void setTitle(String title) => _edit((c, _) => c.setTitle(title));
  void setUnits(ModelUnits units) => _edit((c, _) => c.setUnits(units));
  void setFileUnit(ModelFileUnit unit) => _edit((c, _) => c.setFileUnit(unit));
  void setBackground(ModelBackground? background) => _edit((c, _) => c.setBackground(background));
  void removeProblem(ModelProblem problem) => _edit((c, _) => c.removeProblem(problem));
  void removeUnwritable() => _edit((c, _) => c.removeUnwritable());

  // A measurement placed on one file isn't added to another.
  void _addMeasurement(ModelPoint a, ModelPoint b, String file) {
    if (!canEdit) return;
    notice = null;
    edits!.add((c, _) => c.addMeasurement(a, b), file: file);
    _tell();
  }

  /// The title that is typed and not yet written: kept here, as [linkDraft] is.
  String? titleDraft;
  String? _titleWas;
  CanvasController? _titling;

  /// [was] is what the field held before anything was typed.
  void draftTitle(String text, {required String was}) {
    if (titleDraft == null) _titleWas = was;
    titleDraft = text;
    if (_titling != null) return;
    _titling = canvas;
    _titling?.addEditorCommit(commitTitle, boxId: boxId);
  }

  void dropTitle() {
    titleDraft = null;
    _titling?.removeEditorCommit(commitTitle);
    _titling = null;
  }

  /// Writes the typed title, behind a picture that waits, if one does.
  void commitTitle() {
    final typed = titleDraft;
    if (_isDisposed) return;
    dropTitle();
    if (typed == null || typed == _titleWas) return;
    // The field may still hold a space the box left out.
    if (!_mergedOver(_titleWas!.trim(), typed, (d) => d.title.trim(), (c, v) => c.setTitle(v))) setTitle(typed);
  }

  /// Links the box to a web address or a page; empty for none.
  void setLink(String link) => _edit((c, _) => c.setLink(link));

  /// The address that is typed and not yet added: kept here, as the panel is
  /// gone by the time a view that is left is asked for it.
  String? linkDraft;
  CanvasController? _drafting;
  String? _linkWas;

  void draftLink(String text) {
    if (linkDraft == null) _linkWas = data.linkText;
    linkDraft = text;
    if (_drafting != null) return;
    _drafting = canvas;
    // It must not be lost with the view.
    _drafting?.addEditorCommit(commitLink, boxId: boxId);
  }

  void dropLink() {
    linkDraft = _linkWas = null;
    _drafting?.removeEditorCommit(commitLink);
    _drafting = null;
  }

  /// Adds the typed address, if it is one.
  void commitLink() {
    final typed = linkDraft, was = _linkWas;
    dropLink();
    if (typed != null && ModelLink.tryParse(typed) != null) _saveLink(typed, was);
  }

  /// [setLink] for a typed address.
  void saveLink(String link) => _saveLink(link, _linkWas);

  void _saveLink(String link, String? was) {
    if (was == null || !_mergedOver(was, link, (d) => d.linkText, (c, v) => c.setLink(v))) setLink(link);
  }

  // Another device gave the value [of] a new one while [typed] was typed over
  // [was]: the typed one is merged with it (0020), so the box holds both. It
  // isn't an undo step. False when nothing changed elsewhere.
  bool _mergedOver(
    String was,
    String typed,
    String Function(ModelData data) of,
    ModelOutcome Function(ModelCommands commands, String value) set,
  ) {
    final waiting = edits;
    if (waiting == null) return false;
    if (waiting.current case final seen? when of(seen) == was) return false;
    // What waits for a picture goes in first.
    waiting.flush();
    final now = waiting.current, c = canvas;
    if (now == null || c == null || of(now) == was) return false;
    final newer = set(ModelCommands(now), typed);
    if (newer is! ModelChanged) return false;
    var older = set(ModelCommands(now), was);
    if (older is ModelRefused) older = set(ModelCommands(now), '');
    final page = c.page, record = page.node(boxId)! as BoxRecord, codec = module.codec;
    // Stamped as the controller stamps an edit here.
    final time = DateTime.now().millisecondsSinceEpoch, device = c.deviceName;
    final base = commitBox(record, codec, older is ModelChanged ? older.data : now);
    final mine = commitBox(base, codec, newer.data, device: device, at: device == null ? null : time);
    final basePage = page.replaceNode(base), minePage = page.replaceNode(mine);
    final merged = mergePage(
      basePage,
      minePage,
      page,
      c.modules.codecs,
      theirsTime: record.editedAt ?? time,
      markLanded: false,
    ).page;
    // A recorded version this build can't read stays (invariant 2).
    if (mergeLosesRecord(base: basePage, mine: minePage, theirs: page, merged: merged) != null) {
      say(ModelText.blocked);
      return true;
    }
    c.applyExternal(merged);
    say('The model changed elsewhere too. Both versions are kept.');
    return true;
  }

  void removeMeasurement(String id) => _edit((c, _) => c.removeMeasurement(id));

  /// Makes what is seen what the page shows.
  void keepView() {
    final camera = viewport.camera;
    if (camera == null) return;
    // A view that only shows the kept one is kept as it is, whatever the shape
    // of this drawing.
    final view = viewport.place == null && data.view != null
        ? data.view
        : ModelView.tryOf(
            turn: camera.turn,
            center: camera.center,
            span: camera.span,
            aspect: camera.width / camera.height,
          );
    if (view != null) _editLook((c, picture) => c.keepView(view, picture: picture));
  }

  void fitOnPage() => _editLook((c, picture) => c.forgetView(picture: picture));

  void setHidden(Iterable<String> keys, {required bool hidden}) {
    final parts = keys.toList();
    _editLook((c, picture) => c.setHidden(parts, hidden: hidden, picture: picture));
  }

  void showAll() => setHidden(data.hidden, hidden: false);

  /// Shows the part [key] and hides every other, as one undo step.
  void onlyThis(String key) {
    final others = [
      for (final part in loader.description?.parts ?? const <ModelPartDescription>[])
        if (part.key != key) part.key,
    ];
    _editLook((c, picture) {
      final hidden = c.setHidden(others, hidden: true, picture: picture);
      final between = switch (hidden) {
        ModelChanged(:final data) => data,
        ModelUnchanged() => c.data,
        ModelRefused() => null,
      };
      if (between == null) return hidden;
      return switch (ModelCommands(between).setHidden([key], hidden: false, picture: picture)) {
        ModelChanged(:final data) => ModelChanged(data, ModelSwap(before: c.data, after: data)),
        ModelUnchanged() => hidden,
        final ModelRefused refused => refused,
      };
    });
  }

  // Adding a file ------------------------------------------------------------

  /// The renderer that reads a file being added, until the box has it.
  ModelRenderer? _adding;

  /// Asks for a file and puts it in the box. A file that is refused says why
  /// and changes nothing.
  Future<void> addFile() async {
    final pick = module.pickFile;
    if (pick == null || isAdding || !canEdit || data.file != null) return;
    notice = null;
    isAdding = true;
    _tell();
    var isHandedOn = false;
    try {
      final offered = await pick();
      if (offered == null || _isDisposed) return;
      final name = shownName(offered.name).isEmpty ? 'The file' : shownName(offered.name);
      final format = switch (offered.name.toLowerCase().split('.').last) {
        'stl' => ModelFormat.stl,
        '3mf' => ModelFormat.threeMf,
        _ => null,
      };
      if (format == null) return say('$name isn\'t an STL or 3MF file.');
      if (module.isBrowser && format == ModelFormat.threeMf) return say('${ModelText.browser3mf}.');
      final cap = format == ModelFormat.stl ? module.limits.stlBytes : module.limits.threeMfBytes;
      final Uint8List bytes;
      final ModelDescription description;
      try {
        checkFileLength(offered.length, cap);
        bytes = await offered.read();
        checkFileLength(bytes.length, cap);
        if (_isDisposed) return;
        final made = _adding = module.renderer();
        description = await made.load(bytes, format, module.limits);
      } on ImportException catch (e) {
        return say('$name ${e.reason}.');
      } on FileSystemException {
        return say('$name can\'t be read.');
      } on ModelStopped {
        return say('${ModelText.stopped}.');
      }
      if (_isDisposed) return;
      final unit = format == ModelFormat.stl ? await askUnit(name) : description.fileUnit ?? ModelFileUnit.mm;
      final store = _store();
      if (unit == null || _isDisposed || store == null) return;
      if (edits!.current == null) return _notify(ModelText.dropped);
      final ref = await storeIncomingOrNotify(IncomingFile(offered.name, bytes), store);
      if (ref == null || _isDisposed) return;
      final file = NewModelFile(file: ref.toJson(), format: format, unit: unit, summary: modelSummaryOf(description));
      final renderer = _adding!;
      isHandedOn = true;
      edits!.add(
        (c, picture) => c.addFile(file, picture: picture),
        picture: (after) => _picture(renderer, description, after),
        done: (written) {
          if (written && !_isDisposed) {
            loader.adopt(ref.hash, renderer, description);
          } else {
            unawaited(renderer.dispose());
          }
        },
      );
    } on Object catch (e) {
      debugPrint('Noted: adding a model failed: ${e.runtimeType}');
      say('The file couldn\'t be added.');
    } finally {
      if (!isHandedOn) unawaited(_adding?.dispose());
      _adding = null;
      isAdding = false;
      _tell();
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    // A page that is left ends the reading.
    unawaited(_adding?.dispose());
    module.removeLive(this);
    _drafting?.removeEditorCommit(commitLink);
    _titling?.removeEditorCommit(commitTitle);
    edits?.dispose();
    loader.dispose();
    measure.dispose();
    viewport.dispose();
    super.dispose();
  }
}

/// What the box keeps of a model as read.
ModelSummary modelSummaryOf(ModelDescription description) => ModelSummary(
  bounds: (min: description.bounds.min, max: description.bounds.max),
  triangles: description.triangles,
  skipped: description.skipped,
  parts: [for (final part in description.parts) (key: part.key, name: part.name, triangles: part.triangles)],
  notes: description.notes,
);
