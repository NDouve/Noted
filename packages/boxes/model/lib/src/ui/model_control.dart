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
import 'package:noted_core/noted_core.dart' show BoxRecord;

import '../../model_model.dart';
import '../model/json_value.dart';
import '../render/model_renderer.dart';
import 'model_edits.dart';
import 'model_field.dart';
import 'model_loader.dart';
import 'model_import.dart' show modelHeldRefusal;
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
        if (isInFocusView) module.keepPlace(boxId, loader.hash, place);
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
        onReplaced: _replaced,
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

  /// Whether a file can be added: one this version can't read is a file too.
  bool get hasNoFile => data.json['file'] == null;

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

  /// An edit that replaces the value of [field]; [was] is what the user saw
  /// there, when that isn't what is shown now.
  void _replace(ModelField field, ModelChange change, {Object? was}) {
    if (!canEdit) return;
    notice = null;
    edits!.add(change, field: field, was: was ?? field.of(data));
    _tell();
  }

  /// An edit that changes the picture: it needs the model.
  void _editLook(ModelChange change, {ModelField? field}) {
    final renderer = loader.renderer, description = loader.description;
    if (!canEdit || renderer == null || description == null) return;
    notice = null;
    _noticed = _store();
    edits!.add(
      change,
      file: loader.hash,
      picture: (after) => _picture(renderer, description, after),
      field: field,
      was: field?.of(data),
    );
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

  void setTitle(String title) => _setTitle(title);
  void _setTitle(String title, {String? was}) =>
      _replace(ModelField.title, (c, _) => c.setTitle(title), was: was?.trim());
  void setUnits(ModelUnits units) => _replace(ModelField.units, (c, _) => c.setUnits(units));
  void setFileUnit(ModelFileUnit unit, {Object? was}) =>
      _replace(ModelField.fileUnit, (c, _) => c.setFileUnit(unit), was: was);

  /// The stored unit of the file when its menu was opened: what a choice there
  /// replaces.
  Object? get fileUnitWas => _fileUnitWas;
  Object? _fileUnitWas;

  /// The menu of the file's unit was opened.
  void openFileUnit() => _fileUnitWas = ModelField.fileUnit.of(data);

  void setBackground(ModelBackground? background) =>
      _replace(ModelField.background, (c, _) => c.setBackground(background));

  /// Deletes what [problem] is about: what is stored there now, wherever it is
  /// by the time the edit is written.
  void removeProblem(ModelProblem problem) {
    Object? whole(ModelData data) =>
        data.json[problem.reason == ModelUnusableReason.hiddenNotAList ? 'hidden' : 'measurements'];
    final index = problem.index;
    if (index != null && index >= data.entries.length) return;
    final seen = index == null ? whole(data) : data.entries[index].json;
    _edit((c, _) {
      if (index == null) return jsonEquals(whole(c.data), seen) ? c.removeProblem(problem) : null;
      final same = [
        for (final other in c.data.problems)
          if (other.index case final at? when jsonEquals(c.data.entries[at].json, seen)) other,
      ];
      // Of several that are equal the one in its place.
      final gone = same.where((other) => other.index == index).firstOrNull ?? same.firstOrNull;
      return gone == null ? null : c.removeProblem(gone);
    });
  }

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
    _setTitle(typed, was: _titleWas);
  }

  /// Links the box to a web address or a page; empty for none.
  void setLink(String link) => _setLink(link);

  // An address left as it is stored isn't written anew.
  void _setLink(String link, {String? was}) => _replace(
    ModelField.link,
    (c, _) => link.trim() == c.data.linkText ? const ModelUnchanged() : c.setLink(link),
    was: was,
  );

  /// The address that is typed and not yet added: kept here, as the panel is
  /// gone by the time a view that is left is asked for it.
  String? linkDraft;
  CanvasController? _drafting;

  /// The stored address when its field was opened: what a new one replaces.
  /// Null when the field is closed.
  String? get linkWas => _linkWas;
  String? _linkWas;

  // The box's revision as the open field knows it.
  String? _linkRev;
  String? get _rev => switch (canvas?.page.node(boxId)) {
    BoxRecord(:final rev) => rev,
    _ => null,
  };

  /// The address field was opened.
  void openLink() {
    _linkWas = data.linkText;
    _linkRev = _rev;
    canvas
      ?..removeListener(_boxChanged)
      ..addListener(_boxChanged);
  }

  /// The panel was closed: what is typed stays, with what it replaces.
  void leaveLink() {
    if (linkDraft == null) dropLink();
  }

  // The field that waits for a page to be picked.
  Object? _linkHolder;

  /// [holder] waits for what replaces the address: its field stays open.
  void holdLink(Object holder) => _linkHolder = holder;

  void releaseLink(Object holder) {
    if (identical(_linkHolder, holder)) _linkHolder = null;
  }

  // Undo and redo close a field nothing was typed in: they write the box
  // without the name of a device, as its own edits and another device's don't.
  // Another device's undo does too, so a field that is waited for stays.
  void _boxChanged() {
    final node = canvas?.page.node(boxId);
    if (node is! BoxRecord || node.rev == _linkRev) return;
    _linkRev = node.rev;
    if (linkDraft != null || _linkHolder != null) return;
    if (node.device != null || (edits?.isCommitting ?? false)) return;
    dropLink();
    _tell();
  }

  void draftLink(String text) {
    if (_linkWas == null) openLink();
    linkDraft = text;
    if (_drafting != null) return;
    _drafting = canvas;
    // It must not be lost with the view.
    _drafting?.addEditorCommit(commitLink, boxId: boxId);
  }

  void _dropDraft() {
    linkDraft = null;
    _endCommit();
  }

  void _endCommit() {
    _drafting?.removeEditorCommit(commitLink);
    _drafting = null;
  }

  void dropLink() {
    _dropDraft();
    _linkWas = null;
    canvas?.removeListener(_boxChanged);
  }

  /// Adds the typed address, if it is one. Its field may still be open: what is
  /// typed on replaces this one. What is no address stays as it is typed, with
  /// nothing to commit until it is typed on: Redo waits for a registered editor.
  void commitLink() {
    final typed = linkDraft, was = _linkWas;
    final link = typed == null ? null : ModelLink.tryParse(typed);
    if (link == null) return _endCommit();
    _dropDraft();
    _linkWas = link.href;
    _setLink(typed!, was: was);
  }

  /// The view was left: what is typed is added, or forgotten if it is no address.
  void endLink() {
    commitLink();
    if (linkDraft != null) dropLink();
  }

  /// [setLink] for an address given in the open field.
  void saveLink(String link) => _setLink(link, was: _linkWas);

  // An edit of this box made [to] of [from]: a field that showed it replaces
  // that now.
  void _replaced(ModelField field, Object? from, Object? to) {
    if (field == ModelField.title && titleDraft != null && _titleWas?.trim() == from) _titleWas = to as String;
    if (field == ModelField.link && _linkWas == from) _linkWas = to as String;
    if (field == ModelField.fileUnit && jsonEquals(_fileUnitWas, from)) _fileUnitWas = to;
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
    if (view != null) _editLook((c, picture) => c.keepView(view, picture: picture), field: ModelField.view);
  }

  void fitOnPage() => _editLook((c, picture) => c.forgetView(picture: picture), field: ModelField.view);

  void setHidden(Iterable<String> keys, {required bool hidden}) {
    final parts = keys.toList();
    _editLook((c, picture) => c.setHidden(parts, hidden: hidden, picture: picture));
  }

  /// Shows every part that is hidden when the edit is written.
  void showAll() => _editLook((c, picture) => c.setHidden(c.data.hidden, hidden: false, picture: picture));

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
    if (pick == null || isAdding || !canEdit || !hasNoFile) return;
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
      if (modelHeldRefusal(module, description) case final refusal?) return say(refusal);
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
    dropLink();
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
