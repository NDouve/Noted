// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';

/// Where the picture of a tracing image is.
enum PlanImageState {
  /// No image is to show.
  none,
  loading,
  shown,

  /// Its file isn't there, or not all of it.
  missing,

  /// Its bytes aren't the ones the plan names.
  damaged,

  /// It has too many pixels, or can't be decoded.
  broken;

  /// What is said where the picture would be; null when nothing is.
  String? get text => switch (this) {
    none || loading || shown => null,
    missing => 'The tracing image isn\'t here yet',
    damaged => 'The tracing image is damaged',
    broken => 'The tracing image can\'t be shown',
  };
}

/// The file a tracing image names; null when it isn't one. It decodes and
/// checks embedded bytes, so it is asked for once and kept.
AttachmentRef? imageRefOf(PlanImage image) => AttachmentRef.fromJson(image.file);

typedef LoadedPlanImage = ({ui.Image? picture, PlanImageState state});

/// Loads the display copy of the image in [ref]. No pixel is decoded before the
/// size in the header is checked. It never throws; the caller disposes the
/// picture.
Future<LoadedPlanImage> loadPlanImage(AttachmentRef? ref, AttachmentStore? store) async {
  // What a store says of a file, it doesn't say while a widget is built.
  await null;
  // A name no file of a page has is no file to wait for.
  if (ref == null || attachmentNameInvalid(ref)) return (picture: null, state: PlanImageState.broken);
  final AttachmentRead read;
  try {
    read = await loadDisplayCopyChecked(ref, store, maxPixels: exportRefusePixels);
  } on Object catch (e) {
    debugPrint('Noted: reading a tracing image failed: ${e.runtimeType}');
    return (picture: null, state: PlanImageState.missing);
  }
  final bytes = read.bytes;
  if (bytes == null) {
    return (
      picture: null,
      state: switch (read.state) {
        AttachmentState.syncing => PlanImageState.missing,
        AttachmentState.damaged => PlanImageState.damaged,
        AttachmentState.ok => PlanImageState.broken,
      },
    );
  }
  try {
    return (picture: await decodeWithinCap(bytes, ''), state: PlanImageState.shown);
  } on Object catch (e) {
    debugPrint('Noted: decoding a tracing image failed: ${e.runtimeType}');
    return (picture: null, state: PlanImageState.broken);
  }
}

/// The picture of the tracing image of one plan on the screen: loaded when its
/// file changes, and freed when it goes, is hidden, or isn't the one any more.
///
/// It tells its listeners when a load ends, not in [show].
final class PlanImageLoader extends ChangeNotifier {
  Map<String, Object?>? _file;
  AttachmentRef? _ref;
  AttachmentStore? _store;
  Listenable? _changes;
  ui.Image? _picture;
  PlanImageState _state = PlanImageState.none;

  // The load that counts; what an older one brings is freed.
  int _load = 0;
  bool _changedSince = false;
  bool _isDisposed = false;

  /// Whether a file is read or decoded now.
  @visibleForTesting
  bool get isBusy => _isBusy;
  bool _isBusy = false;

  /// How many files were read into a reference, which hashes embedded bytes, for
  /// the tests that count work.
  static int refs = 0;

  /// There while [state] is [PlanImageState.shown].
  ui.Image? get picture => _picture;
  PlanImageState get state => _state;

  /// Shows [image], from [store]; null for no picture.
  void show(PlanImage? image, AttachmentStore? store) {
    if (_isDisposed) return;
    final file = image?.file, isOther = !identical(store, _store);
    if (isOther) _follow(store);
    if (file != null && _file != null && _isSame(file, _file!)) {
      _file = file;
      if (isOther && _picture == null) _begin();
      return;
    }
    if (file == null && _file == null) return;
    _file = file;
    _free();
    _state = PlanImageState.none;
    _load++;
    _ref = null;
    _isBusy = false;
    if (image == null) return;
    refs++;
    _ref = imageRefOf(image);
    _begin();
  }

  // An edit makes a new map of the same texts.
  static bool _isSame(Map<String, Object?> a, Map<String, Object?> b) =>
      identical(a, b) || const ['name', 'size', 'hash', 'file', 'data'].every((key) => a[key] == b[key]);

  void _follow(AttachmentStore? store) {
    _store = store;
    // A getter can give a new one each time.
    final changes = store?.changes;
    if (identical(changes, _changes)) return;
    _changes?.removeListener(_filesChanged);
    _changes = changes?..addListener(_filesChanged);
  }

  // A file came or went.
  void _filesChanged() {
    switch (_state) {
      case PlanImageState.loading:
        _changedSince = true;
      case PlanImageState.missing || PlanImageState.damaged:
        _begin();
      case PlanImageState.none || PlanImageState.shown || PlanImageState.broken:
        break;
    }
  }

  Future<void> _begin() async {
    final load = ++_load, before = _state;
    // What was said stays until there is something else to say.
    if (before == PlanImageState.none) _state = PlanImageState.loading;
    _changedSince = false;
    _isBusy = true;
    var (:picture, :state) = await loadPlanImage(_ref, _store);
    if (load != _load || _isDisposed) return picture?.dispose();
    _isBusy = false;
    // A damaged file was set aside, so it is gone: it won't come by itself.
    if (state == PlanImageState.missing && before == PlanImageState.damaged) state = PlanImageState.damaged;
    _picture = picture;
    _state = state;
    notifyListeners();
    // Setting it aside is a change too, and no reason to look again.
    if (_changedSince && state == PlanImageState.missing) await _begin();
  }

  void _free() {
    _picture?.dispose();
    _picture = null;
  }

  @override
  void dispose() {
    _isDisposed = true;
    _changes?.removeListener(_filesChanged);
    _free();
    super.dispose();
  }
}
