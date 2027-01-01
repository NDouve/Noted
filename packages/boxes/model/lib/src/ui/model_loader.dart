// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/foreign_files.dart' show ImportException;
import 'package:noted_core/noted_core.dart' show isAttachmentFileName;

import '../../model_model.dart';
import '../model/model_budget.dart';
import '../render/create_model_renderer.dart';
import '../render/model_renderer.dart';
import 'model_words_ui.dart';

enum ModelLoad {
  /// Nothing is wanted: the picture shows.
  idle,
  loading,
  ready,

  /// The file isn't here, or not all of it.
  syncing,
  unavailable,
  damaged,
  tooLarge,
  refused,

  /// The renderer ended: [ModelLoader.retry] starts it again.
  stopped,
  noRoom,
  newer,
}

/// Gets one box's file and holds its renderer while it is wanted (design
/// sections 7 and 8). Nothing is read while it isn't.
final class ModelLoader extends ChangeNotifier {
  ModelLoader({required this.budget, required this.limits, required this.maker, this.isBrowser = kIsWeb}) {
    share = budget.share(onEvicted: _evicted, onRoom: _roomCame);
  }

  final ModelBudget budget;
  final ModelLimits limits;
  final ModelRendererMaker maker;
  final bool isBrowser;
  late final ModelShare share;

  ModelLoad state = ModelLoad.idle;

  /// Why there is no model, in words; null while there is nothing to say.
  String? message;

  ModelRenderer? renderer;
  ModelDescription? description;

  /// The content hash of the file [state] is about.
  String? hash;

  /// More about [message] than the drawing has room for.
  String? detail;

  // The file that was last found damaged: it stays so while it is missing, as
  // it was set aside.
  ({String file, String words, String? detail})? _damaged;

  /// Files asked for and read, for the tests.
  int reads = 0;

  ModelData? _data;
  AttachmentStore? _store;
  Listenable? _changes;
  int _generation = 0;
  int? _length;
  bool _isDisposed = false;

  // The folder changed while the file was asked for.
  bool _isChanged = false;

  // The generation whose damaged file is being checked again, and whether the
  // folder changed since that check began.
  int? _checking;
  bool _isCheckDue = false;

  bool get isReady => state == ModelLoad.ready;

  /// Takes the box's [data] and its folder. With [wanted] the file is read, if
  /// it isn't; without, the model is let go of. Never tells its listeners at
  /// once: this is called while the tree is built.
  void update(ModelData data, AttachmentStore? store, {required bool wanted}) {
    if (_isDisposed) return;
    final isOtherStore = !identical(store, _store);
    _data = data;
    _store = store;
    final changes = store?.changes;
    if (!identical(changes, _changes)) {
      _changes?.removeListener(_filesChanged);
      _changes = changes?..addListener(_filesChanged);
    }
    if (!wanted || data.file == null) {
      _letGo();
    } else if (data.fileHash != hash || (isOtherStore && !isReady && state != ModelLoad.loading)) {
      _letGo();
      _start();
    } else if (state == ModelLoad.idle) {
      _start();
    }
  }

  /// Takes a model that was read while the file was added.
  void adopt(String fileHash, ModelRenderer renderer, ModelDescription description) {
    if (_isDisposed) {
      unawaited(renderer.dispose());
      return;
    }
    _letGo();
    hash = fileHash;
    _hold(renderer, description);
  }

  void retry() {
    _letGo();
    _start();
    _tell();
  }

  /// The renderer failed while it drew or picked.
  void failed(ModelRenderer which) {
    if (!identical(which, renderer)) return;
    _drop();
    _say(ModelLoad.stopped, ModelText.stopped);
  }

  void _letGo() {
    _generation++;
    _drop();
    state = ModelLoad.idle;
    message = null;
    detail = null;
    hash = null;
  }

  void _drop() {
    final old = renderer;
    renderer = null;
    description = null;
    if (old != null) unawaited(old.dispose());
    share.release();
  }

  void _evicted() {
    _generation++;
    final old = renderer;
    renderer = null;
    description = null;
    if (old != null) unawaited(old.dispose());
    _say(ModelLoad.noRoom, ModelText.noRoom);
  }

  void _roomCame() {
    if (state == ModelLoad.noRoom) retry();
  }

  void _filesChanged() {
    switch (state) {
      case ModelLoad.syncing || ModelLoad.unavailable:
        retry();
      case ModelLoad.loading:
        _isChanged = true;
      case ModelLoad.damaged:
        unawaited(_checkAgain());
      case ModelLoad.tooLarge:
        unawaited(_retryIfResized());
      case _:
        break;
    }
  }

  /// Asks the store whether the damaged file is good now. It stays damaged
  /// meanwhile, and the changes during a check make one more due.
  Future<void> _checkAgain() async {
    final ref = AttachmentRef.fromJson(_data?.file), file = ref?.file, store = _store, generation = _generation;
    if (ref == null || file == null || store is! VerifyingAttachmentStore || !_isChecked(ref, store)) {
      return _retryIfResized();
    }
    _isCheckDue = true;
    if (_checking == generation) return;
    _checking = generation;
    while (_isCheckDue) {
      _isCheckDue = false;
      final found = await _try(() => store.verify(file, size: ref.size));
      if (generation != _generation) return;
      if (found?.state == AttachmentState.ok) return retry();
      final kept = found?.keptAs ?? found?.leftAt;
      if (found?.state != AttachmentState.damaged || kept == null || ModelText.keptAs(kept) == detail) continue;
      final words = _sayKept(ref, store, kept);
      _damaged = (file: _keyOf(ref), words: words, detail: detail);
      _say(ModelLoad.damaged, words);
    }
    _checking = null;
  }

  static String _keyOf(AttachmentRef ref) => '${ref.hash}|${ref.file}';

  // Says where the damaged file of [ref] is, in full; gives the box's words.
  String _sayKept(AttachmentRef ref, AttachmentStore store, String kept) {
    store.notify('"${ref.name}": ${detail = ModelText.keptAs(kept)}');
    return '${ModelText.damaged}. ${ModelText.keptCopy}';
  }

  Future<void> _retryIfResized() async {
    final file = _data?.file?['file'], store = _store, generation = _generation;
    if (file is! String || store is! SizedAttachmentStore) return;
    final length = await _try(() => store.length(file));
    if (generation == _generation && length != _length) retry();
  }

  static Future<T?> _try<T>(Future<T?> Function() ask) async {
    try {
      return await ask();
    } on Object catch (e) {
      debugPrint('Noted: asking for a model file failed: ${e.runtimeType}');
      return null;
    }
  }

  void _say(ModelLoad next, String? words) {
    state = next;
    message = words;
    _tell();
  }

  // The file may have been repaired after it was read.
  void _sayDamaged(String words) {
    _say(ModelLoad.damaged, words);
    if (_isChanged && state == ModelLoad.damaged) unawaited(_checkAgain());
  }

  // After the frame while one is built.
  void _tell() {
    if (_isDisposed) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_isDisposed) notifyListeners();
      });
    } else {
      notifyListeners();
    }
  }

  void _start() {
    hash = _data!.fileHash;
    state = ModelLoad.loading;
    message = null;
    _length = null;
    _isChanged = false;
    unawaited(_load(_data!, _store, ++_generation));
  }

  Future<void> _load(ModelData data, AttachmentStore? store, int generation) async {
    // Not while a widget is built.
    await null;
    if (generation != _generation) return;
    _tell();
    final format = data.format, ref = AttachmentRef.fromJson(data.file);
    if (format == null) return _say(ModelLoad.newer, ModelText.newer);
    if (isBrowser && format == ModelFormat.threeMf) return _say(ModelLoad.refused, ModelText.browser3mf);
    if (ref == null) return _say(ModelLoad.unavailable, ModelText.unavailable);
    // A box from a device with higher caps says so before its file is read.
    if (data.summary.triangles > limits.triangles) {
      return _tooLarge(data, tooManyTriangles(data.summary.triangles, limits.triangles));
    }
    final cap = format == ModelFormat.stl ? limits.stlBytes : limits.threeMfBytes;
    reads++;
    final Uint8List bytes;
    try {
      final embedded = ref.bytes;
      if (embedded != null) {
        bytes = embedded;
      } else if (ref.isDamaged) {
        return _say(ModelLoad.damaged, '${ModelText.damaged}. The page still holds it unchanged.');
      } else {
        final file = ref.file!;
        if (store is! SizedAttachmentStore || !isAttachmentFileName(file)) {
          return _say(ModelLoad.unavailable, ModelText.unavailable);
        }
        // The length before any byte.
        final length = await store.length(file);
        if (generation != _generation) return;
        _length = length;
        final key = _keyOf(ref);
        final isWhole = length != null && length >= ref.size;
        // The store that checks puts a kept copy back where a file is missing.
        final isAsked = isWhole || _isChecked(ref, store);
        if ((length ?? 0) > cap || (!isWhole && isAsked && ref.size > cap)) {
          return _say(ModelLoad.tooLarge, ModelText.tooLarge);
        }
        final read = isAsked ? await _read(ref, store) : _found(AttachmentState.syncing, null);
        if (generation != _generation) return;
        if (!isWhole && read.state == ModelLoad.syncing) {
          if (_damaged case final damaged? when damaged.file == key) {
            detail = damaged.detail;
            return _sayDamaged(damaged.words);
          }
          // Set aside before this view, or this run of the app.
          final Object any = store;
          if (length == null && any is SetAsideAttachmentStore) {
            final copy = await _try(() => any.damagedCopy(file));
            if (generation != _generation) return;
            if (copy != null) {
              detail = ModelText.keptAs(copy);
              return _sayDamaged('${ModelText.damaged}. ${ModelText.keptCopy}');
            }
          }
          // It may have come after the store looked.
          if (_isChanged) return retry();
        }
        if (read.bytes == null) {
          if (read.state == ModelLoad.damaged) {
            _damaged = (file: key, words: read.words!, detail: detail);
            return _sayDamaged(read.words!);
          }
          return _say(read.state, read.words);
        }
        _damaged = null;
        bytes = read.bytes!;
      }
      if (bytes.length > cap) return _say(ModelLoad.tooLarge, ModelText.tooLarge);
    } on Object catch (e) {
      debugPrint('Noted: reading a model file failed: ${e.runtimeType}');
      if (generation == _generation) _say(ModelLoad.unavailable, ModelText.unavailable);
      return;
    }
    if (format == ModelFormat.stl) {
      final refusal = stlHeadRefusal(bytes, bytes.length, limits);
      if (refusal != null) return _refuse(data, refusal);
    }
    // A renderer copies the bytes on this thread: progress shows first.
    SchedulerBinding.instance.scheduleFrame();
    await SchedulerBinding.instance.endOfFrame;
    if (generation != _generation) return;
    final made = renderer = maker();
    try {
      final read = await made.load(bytes, format, limits);
      if (generation != _generation) return;
      _hold(made, read);
    } on ImportException catch (e) {
      if (generation != _generation) return;
      _drop();
      _refuse(data, e);
    } on Object catch (e) {
      if (generation != _generation) return;
      debugPrint('Noted: loading a model failed: ${e.runtimeType}');
      _drop();
      _say(ModelLoad.stopped, ModelText.stopped);
    }
  }

  void _refuse(ModelData data, ImportException e) => isOverCap(e)
      ? _tooLarge(data, e)
      : _say(ModelLoad.refused, '${modelFileName(data)} ${e.reason}.');

  void _tooLarge(ModelData data, ImportException e) =>
      _say(ModelLoad.tooLarge, '${ModelText.tooLarge}\n${modelFileName(data)} ${e.reason}.');

  /// Whether [store] checks the file of [ref] by the hash in its name.
  static bool _isChecked(AttachmentRef ref, AttachmentStore? store) =>
      store is VerifyingAttachmentStore && !namedByOtherHash(ref);

  Future<({Uint8List? bytes, ModelLoad state, String? words})> _read(AttachmentRef ref, AttachmentStore store) async {
    // A verifying store says where it kept a damaged copy (0132).
    if (store is VerifyingAttachmentStore && !namedByOtherHash(ref)) {
      final found = await store.readVerified(ref.file!, size: ref.size);
      if (found.state == AttachmentState.damaged) {
        final kept = found.keptAs ?? found.leftAt;
        if (kept != null) return (bytes: null, state: ModelLoad.damaged, words: _sayKept(ref, store, kept));
        const words = '${ModelText.damaged}. It was left where it is.';
        store.notify('"${ref.name}": $words');
        return (bytes: null, state: ModelLoad.damaged, words: words);
      }
      return _found(found.state, found.bytes);
    }
    final read = await readAttachment(ref, store);
    return _found(read.state, read.bytes);
  }

  static ({Uint8List? bytes, ModelLoad state, String? words}) _found(AttachmentState state, Uint8List? bytes) =>
      switch (state) {
        AttachmentState.ok when bytes != null => (bytes: bytes, state: ModelLoad.ready, words: null),
        AttachmentState.damaged => (bytes: null, state: ModelLoad.damaged, words: '${ModelText.damaged}.'),
        _ => (bytes: null, state: ModelLoad.syncing, words: ModelText.syncing),
      };

  void _hold(ModelRenderer made, ModelDescription read) {
    renderer = made;
    description = read;
    if (read.heldBytes > limits.heldBytes) {
      _drop();
      return _say(ModelLoad.tooLarge, ModelText.tooLarge);
    }
    if (!share.take(read.heldBytes)) {
      _drop();
      return _say(ModelLoad.noRoom, ModelText.noRoom);
    }
    _say(ModelLoad.ready, null);
  }

  @override
  void dispose() {
    _isDisposed = true;
    _generation++;
    _changes?.removeListener(_filesChanged);
    final old = renderer;
    renderer = null;
    if (old != null) unawaited(old.dispose());
    share.dispose();
    super.dispose();
  }
}
