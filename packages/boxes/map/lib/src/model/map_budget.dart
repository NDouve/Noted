// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'map_limits.dart';

/// What a layer's data takes.
typedef MapCost = ({int bytes, int features, int vertices});

/// The memory of all open maps. Each map holds its layers through a share.
final class MapBudget {
  MapBudget(this.limits);

  final MapLimits limits;

  /// The shares, the one shown longest ago first.
  final List<MapShare> _shares = [];

  int get heldBytes => _shares.fold(0, (sum, share) => sum + share.heldBytes);

  /// A share for one map. [onEvicted] drops a layer's data that another map
  /// needs the room of; [onRoom] says that room came free. A share that reads
  /// a layer [instead] of another share's copy of it doesn't count that copy:
  /// for as long as it takes, the total may be over by that one layer.
  MapShare share({
    required void Function(String layer) onEvicted,
    void Function()? onRoom,
    (MapShare, String)? instead,
  }) {
    final share = MapShare._(this, onEvicted, onRoom, instead);
    _shares.add(share);
    return share;
  }

  void _freed(MapShare by) {
    for (final share in [..._shares]) {
      if (!identical(share, by)) share._onRoom?.call();
    }
  }
}

/// One map's part of the budget.
final class MapShare {
  MapShare._(this._budget, this._onEvicted, this._onRoom, this._instead);

  final MapBudget _budget;
  final (MapShare, String)? _instead;
  final void Function(String layer) _onEvicted;
  final void Function()? _onRoom;
  final Map<String, MapCost> _held = {};
  bool _onScreen = false;
  bool _focused = false;

  int get heldBytes => _held.values.fold(0, (sum, cost) => sum + cost.bytes);
  bool holds(String layer) => _held.containsKey(layer);

  /// Whether the map is on the screen, and in Focus view. A map that comes to
  /// the screen or leaves it was shown last.
  void show({required bool onScreen, bool focused = false}) {
    if (onScreen != _onScreen) {
      _budget._shares
        ..remove(this)
        ..add(this);
    }
    _onScreen = onScreen;
    _focused = onScreen && focused;
  }

  /// Holds [cost] for [layer], or says false and holds nothing for it. Room is
  /// taken from maps that are off the screen, the one shown longest ago first;
  /// for the map in Focus view also from others on the screen. Nothing is taken
  /// away unless that makes it fit.
  bool take(String layer, MapCost cost) {
    release(layer, tell: false);
    final victims = _victimsFor(cost);
    if (victims == null) return false;
    for (final (share, id) in victims) {
      share._held.remove(id);
    }
    _held[layer] = cost;
    for (final (share, id) in victims) {
      share._onEvicted(id);
    }
    return true;
  }

  /// Whether [take] would hold [cost].
  bool fits(MapCost cost) => _victimsFor(cost) != null;

  List<(MapShare, String)>? _victimsFor(MapCost cost) {
    final limits = _budget.limits;
    var bytes = cost.bytes, features = cost.features, vertices = cost.vertices;
    for (final held in _held.values) {
      bytes += held.bytes;
      features += held.features;
      vertices += held.vertices;
    }
    // What one map may show, whatever the others leave.
    if (bytes > limits.heldBytes || features > limits.mapFeatures || vertices > limits.mapVertices) return null;
    final replaced = switch (_instead) {
      (final share, final layer) => share._held[layer]?.bytes ?? 0,
      null => 0,
    };
    var over = _budget.heldBytes - replaced + cost.bytes - limits.allHeldBytes;
    final victims = <(MapShare, String)>[];
    if (over <= 0) return victims;
    final others = [
      for (final share in _budget._shares)
        if (!identical(share, this) && !share._onScreen) share,
      if (_focused)
        for (final share in _budget._shares)
          if (!identical(share, this) && share._onScreen && !share._focused) share,
    ];
    for (final share in others) {
      for (final MapEntry(key: id, value: held) in share._held.entries) {
        victims.add((share, id));
        over -= held.bytes;
        if (over <= 0) return victims;
      }
    }
    return null;
  }

  void release(String layer, {bool tell = true}) {
    if (_held.remove(layer) != null && tell) _budget._freed(this);
  }

  void dispose() {
    final had = _held.isNotEmpty;
    _held.clear();
    _budget._shares.remove(this);
    if (had) _budget._freed(this);
  }
}
