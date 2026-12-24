// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Whether a map's imagery is on the screen, and if not, why. It only watches
/// what the tile layer asks for: it sends nothing and draws no frame itself.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../map_model.dart' show mapTileSize, mercatorX, mercatorY;
import 'imagery_address.dart';
import 'imagery_tiles.dart' show ImageryView;

enum ImageryPhase {
  /// No tile of the view is asked for.
  none,

  /// Tiles of the view are asked for, and none is there yet.
  loading,

  /// At least one tile is on the screen.
  shown,

  /// No tile of the view came.
  failed,

  /// The service has no picture for any of the view.
  absent,
}

enum _Tile { asked, there, failed, absent }

/// What the tiles of one map are doing. It tells its listeners only when the
/// phase last [read] changes, and not for each tile.
final class ImageryStatus extends ChangeNotifier {
  final Map<ImageryTileMark, TileAddress> _tiles = {};
  ImageryView? _view;
  Size _size = Size.zero;
  ImageryPhase _last = ImageryPhase.none;
  bool _queued = false;
  bool _isDisposed = false;

  /// Told of each tile as it is asked for.
  VoidCallback? onAsked;

  /// Told, soon after, that tiles came, failed or were let go, whatever was
  /// last [read].
  VoidCallback? onChanged;

  /// The phase for [view], remembered to compare later changes with.
  ImageryPhase read(ImageryView? view, Size size) {
    _view = view;
    _size = size;
    return _last = phaseOf(view, size);
  }

  ImageryPhase phaseOf(ImageryView? view, Size size) {
    if (view == null) return ImageryPhase.none;
    final scale = mapTileSize * _pow2(view.zoom);
    final x = mercatorX(view.longitude), y = mercatorY(view.latitude);
    final halfW = size.width / 2 / scale, halfH = size.height / 2 / scale;
    var asked = false, failed = false, absent = false;
    for (final MapEntry(key: mark, value: tile) in _tiles.entries) {
      final side = 1 << tile.level;
      final top = tile.row / side, bottom = (tile.row + 1) / side;
      if (bottom <= y - halfH || top >= y + halfH) continue;
      // The nearest copy of the world: the layer repeats it.
      final apart = ((tile.column + 0.5) / side - x + 0.5) % 1 - 0.5;
      if (apart.abs() >= halfW + 0.5 / side) continue;
      switch (mark._state) {
        case _Tile.there:
          return ImageryPhase.shown;
        case _Tile.asked:
          asked = true;
        case _Tile.failed:
          failed = true;
        case _Tile.absent:
          absent = true;
      }
    }
    if (asked) return ImageryPhase.loading;
    if (failed) return ImageryPhase.failed;
    return absent ? ImageryPhase.absent : ImageryPhase.none;
  }

  static double _pow2(double zoom) => math.pow(2, zoom).toDouble();

  /// A tile is asked for. The mark says what became of it.
  ImageryTileMark add(TileAddress address) {
    final mark = ImageryTileMark._(this);
    _tiles[mark] = address;
    onAsked?.call();
    _changed();
    return mark;
  }

  // Later: tiles are asked for while a widget builds.
  void _changed() {
    if (_queued || _isDisposed) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (_isDisposed) return;
      onChanged?.call();
      final now = phaseOf(_view, _size);
      if (now == _last) return;
      _last = now;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _isDisposed = true;
    _tiles.clear();
    super.dispose();
  }
}

/// One tile of the layer, from when it is asked for until the layer lets it go.
final class ImageryTileMark {
  ImageryTileMark._(this._status);

  final ImageryStatus _status;
  _Tile _state = _Tile.asked;

  void arrived() => _set(_Tile.there);

  void failed({required bool isAbsent}) => _set(isAbsent ? _Tile.absent : _Tile.failed);

  void gone() {
    if (_status._tiles.remove(this) != null) _status._changed();
  }

  void _set(_Tile state) {
    _state = state;
    if (_status._tiles.containsKey(this)) _status._changed();
  }
}
