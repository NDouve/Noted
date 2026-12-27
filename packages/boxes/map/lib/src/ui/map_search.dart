// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:noted_core/noted_core.dart';

import '../../map_model.dart';
import 'map_search_fold.dart';

/// The most values decoded in one frame while the features are filtered.
const int mapSearchSlice = 4000;

/// The features of the layers whose values hold a text, found a slice a frame.
/// Without a text every feature matches and nothing is decoded. A feature is
/// named by its place in the whole list, the topmost layer's first.
final class MapFeatureSearch extends ChangeNotifier {
  List<MapSceneLayer> _layers = const [];
  String _query = '';
  final MapFoldedValues _folded = MapFoldedValues();

  @visibleForTesting
  MapFoldedValues get folded => _folded;

  // Matches, as places in the whole list; null when all of it matches.
  List<int>? _found;
  int _layer = 0;
  int _feature = 0;
  int _offset = 0;
  int? _callback;
  bool _isDisposed = false;

  /// Values read, and the most in one slice, for the tests that count work.
  int decoded = 0;
  int mostInSlice = 0;

  String get query => _query;
  bool get isSearching => _found != null && _layer < _layers.length;
  int get length => _found?.length ?? _total;
  int get _total => _layers.fold(0, (sum, layer) => sum + layer.prepared.features.length);

  /// The layer and feature of match [index].
  (MapSceneLayer, int) at(int index) {
    var place = _found?[index] ?? index;
    for (final layer in _layers) {
      final count = layer.prepared.features.length;
      if (place < count) return (layer, place);
      place -= count;
    }
    throw RangeError.index(index, this);
  }

  /// Takes the drawn layers, the first at the bottom, and the text. Nothing is
  /// done when neither changed. Tells nobody, since it is called while a widget
  /// builds; the slices do.
  void show(List<MapSceneLayer> scene, String query) {
    if (_isDisposed) return;
    // Case and accents are left aside, as the app's search does.
    final layers = scene.reversed.toList(), text = foldString(query).trim();
    final isSameLayers =
        layers.length == _layers.length &&
        [for (var i = 0; i < layers.length; i++) identical(layers[i].prepared, _layers[i].prepared)].every((e) => e);
    _layers = layers;
    if (isSameLayers && text == _query) return;
    if (!isSameLayers) _folded.clear();
    _query = text;
    _layer = _feature = _offset = 0;
    _cancel();
    _found = text.isEmpty ? null : [];
    if (_found != null) _schedule();
  }

  void _schedule() => _callback ??= SchedulerBinding.instance.scheduleFrameCallback(_slice);

  void _cancel() {
    if (_callback case final id?) SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    _callback = null;
  }

  void _slice(Duration _) {
    _callback = null;
    var spent = 0;
    while (_layer < _layers.length && spent < mapSearchSlice) {
      final features = _layers[_layer].prepared.features;
      if (_feature >= features.length) {
        _offset += features.length;
        _layer++;
        _feature = 0;
        continue;
      }
      // Counts a feature without fields too, so no frame walks them all.
      spent++;
      for (var field = 0; field < features.fields.length; field++) {
        spent++;
        decoded++;
        if (_folded.of(features.values.valueOf(_feature, field)).contains(_query)) {
          _found!.add(_offset + _feature);
          break;
        }
      }
      _feature++;
    }
    if (spent > mostInSlice) mostInSlice = spent;
    if (_layer < _layers.length) _schedule();
    notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _cancel();
    super.dispose();
  }
}
