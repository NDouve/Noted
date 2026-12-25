// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show scheduleMicrotask;

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

import 'box_pick_list.dart' show pickRowLabel;
import 'canvas_controller.dart';

/// What a module can read of a [PageBox] now (Box API 0.32).
enum PageBoxState {
  /// The box is on the page and this device reads it. A sealed or conflicted
  /// box is live too: its current version.
  live,

  /// The box is no longer on the page.
  gone,

  /// The box is encrypted.
  encrypted,

  /// The page or its binder disallows the type.
  notAllowed,

  /// The type is switched off on this device.
  off,

  /// The type is unknown, the box is of a newer data version, or its data is
  /// bad.
  unreadable,
}

/// The boxes of an open page as a module may read them (Box API 0.32): the
/// one way a box uses another box's content. It can't change a box.
///
/// The data of a box in another state than [PageBoxState.live] is never
/// decoded. Decoded data is kept once for all readers, for the boxes whose
/// state or data somebody asked for.
final class PageBoxes {
  /// For [CanvasController.boxes].
  @internal
  PageBoxes(this._controller) {
    _seePage();
    if (_controller.isDisposed) {
      _changes.ended = true;
    } else {
      _controller.addListener(pageChanged);
    }
  }

  final CanvasController _controller;
  final _Changes _changes = _Changes();
  final Map<String, _Kept> _kept = {};
  int _localRevision = 0;

  /// What [changes] last told of, or will tell of.
  late NotedPage _page;
  late Set<String> _disallowed;
  late Set<String> _fileDisallowed;
  bool _telling = false;

  /// The user-facing name of a box type, for [PageBox.title]. The canvas sets
  /// it; host only.
  String? Function(String typeId)? typeName;

  /// Tells of every change of the page, a content commit included.
  ///
  /// It comes in a microtask after the change, so it needs no frame, never
  /// runs during a build, and comes at most once in a microtask turn. There can be
  /// several in a frame: a reader coalesces its own work for each frame. After
  /// the page is closed nothing is told.
  Listenable get changes => _changes;

  /// Goes up with every change made to the page on this device (an edit, undo
  /// and redo, an insert, a move, a delete, a conflict settled here), before
  /// [changes] tells of it. A page taken in from outside doesn't raise it, nor
  /// does what the host does by itself: a measured height or a reflow. Only
  /// the difference between two values means anything.
  int get localRevision => _localRevision;

  /// The box with [id]; null when the page has none.
  PageBox? operator [](String id) {
    final box = _record(id);
    return box == null ? null : PageBox._(this, id, box.typeId);
  }

  /// The boxes of a type in any state, in the page's order.
  List<PageBox> ofType(String typeId) => [
    if (!_changes.ended)
      for (final node in _controller.page.nodes)
        if (node is BoxRecord && node.typeId == typeId) PageBox._(this, node.id, typeId),
  ];

  BoxRecord? _record(String id) {
    if (_changes.ended) return null;
    final node = _controller.page.node(id);
    return node is BoxRecord ? node : null;
  }

  /// The state of [box] as far as it shows without its data: a newer version is
  /// found by `resolve`, which doesn't decode it.
  PageBoxState _stateBeforeData(BoxRecord box) {
    if (isEncryptedBox(box)) return PageBoxState.encrypted;
    final typeId = box.typeId;
    // The page's own header too: the notebook brings the set up to date only
    // after the header changed.
    if (_controller.fileDisallowedTypes.contains(typeId) ||
        fileDisallowedBoxTypes([_controller.page.meta]).contains(typeId)) {
      return PageBoxState.notAllowed;
    }
    if (_controller.disallowedTypes.contains(typeId)) return PageBoxState.off;
    final codecs = _controller.modules.codecs;
    if (!codecs.isEnabled(typeId)) {
      return codecs.codecs.any((c) => c.typeId == typeId) ? PageBoxState.off : PageBoxState.unreadable;
    }
    return PageBoxState.live;
  }

  /// The decoded box, or null when it isn't live.
  LiveBox? _live(BoxRecord box) {
    if (_stateBeforeData(box) != PageBoxState.live) return null;
    var kept = _kept[box.id];
    if (kept == null || !kept.isOf(box)) {
      kept = _kept[box.id] = _Kept(box, _controller.modules.codecs.resolve(box));
    }
    final resolution = kept.resolution;
    return resolution is LiveBox ? resolution : null;
  }

  /// [box] is about to go in the page with [data], the module's own object, as
  /// its content. Host only.
  @internal
  void handOver(BoxRecord box, BoxCodec<Object?> codec, Object? data) {
    if (_kept.containsKey(box.id)) _kept[box.id] = _Kept(box, LiveBox(codec, data));
  }

  /// The page got a change made on this device. Host only.
  @internal
  void changedHere() {
    _localRevision++;
    _tell();
  }

  /// The page, or what it disallows, may have changed. Host only.
  @internal
  void pageChanged() {
    _kept.removeWhere((id, kept) {
      final box = _record(id);
      return box == null || !kept.isOf(box) || _stateBeforeData(box) != PageBoxState.live;
    });
    if (!identical(_page, _controller.page) ||
        !identical(_disallowed, _controller.disallowedTypes) ||
        !identical(_fileDisallowed, _controller.fileDisallowedTypes)) {
      _tell();
    }
  }

  void _seePage() {
    _page = _controller.page;
    _disallowed = _controller.disallowedTypes;
    _fileDisallowed = _controller.fileDisallowedTypes;
  }

  void _tell() {
    if (_telling || _changes.ended) return;
    _telling = true;
    scheduleMicrotask(() {
      _telling = false;
      if (_changes.ended) return;
      _seePage();
      _changes.tell();
    });
  }

  /// The controller is disposed: no box reads any more. Host only.
  @internal
  void dispose() {
    _changes.ended = true;
    _kept.clear();
  }
}

/// One box of the page (Box API 0.32). It holds nothing of the box: each
/// member reads the page as it is now.
final class PageBox {
  const PageBox._(this._boxes, this.id, this.typeId);

  final PageBoxes _boxes;
  final String id;
  final String typeId;

  BoxRecord? get _record => switch (_boxes._record(id)) {
    final box? when box.typeId == typeId => box,
    _ => null,
  };

  /// What the list of boxes under a point shows for it: its type and the first
  /// words of its snapshot. In another state than [PageBoxState.live] its type
  /// only, and empty once the box is gone. Reads [state], so it can decode.
  String get title {
    final box = _record;
    if (box == null) return '';
    return pickRowLabel(
      box,
      typeName: (id) => _boxes.typeName?.call(id),
      known: _boxes._controller.modules.codecs.codecFor(typeId) != null,
      words: state == PageBoxState.live,
    );
  }

  /// Decodes the box's data if nothing else forbids it, and nobody did yet.
  PageBoxState get state {
    final box = _record;
    if (box == null) return PageBoxState.gone;
    final state = _boxes._stateBeforeData(box);
    return state == PageBoxState.live && _boxes._live(box) == null ? PageBoxState.unreadable : state;
  }

  /// The content as the box's codec decoded it, the same object until it
  /// changes. Null in another state than [PageBoxState.live]. Never change it.
  Object? get data => switch (_record) {
    final box? => _boxes._live(box)?.data,
    _ => null,
  };
}

/// What was decoded, and the raw data it was decoded from.
final class _Kept {
  _Kept(BoxRecord box, this.resolution) : _raw = box.data, _version = box.dataVersion;

  final RawJson? _raw;
  final int _version;
  final BoxResolution resolution;

  bool isOf(BoxRecord box) => identical(_raw, box.data) && _version == box.dataVersion;
}

final class _Changes extends ChangeNotifier {
  bool ended = false;

  void tell() => notifyListeners();

  // A view can outlive its page for a frame.
  @override
  void addListener(VoidCallback listener) {
    if (!ended) super.addListener(listener);
  }
}
