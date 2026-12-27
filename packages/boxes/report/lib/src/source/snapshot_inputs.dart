// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart';

import '../model/json_value.dart' show jsonEquals;
import '../model/report_source.dart';
import '../model/slicer_codec.dart';
import '../model/slicer_data.dart';
import '../model/visual_codec.dart';
import '../model/visual_data.dart';

/// Tells which Visuals of a page the user changed the content of: their own
/// data, their Sheet, or a Slicer that filters them. Another edit, or a change
/// that came from another device, gives no snapshot a reason to be written.
///
/// It watches every Visual of the page, also one that isn't built yet. For that
/// each Sheet that a Visual reads is decoded, once for each change of it; no
/// formula is calculated and no other Sheet is touched.
///
/// It starts with the first chart or Slicer that is built. The page doesn't tell
/// which box an earlier edit changed, so none of those counts.
final class SnapshotInputs {
  SnapshotInputs(this._boxes) : _revision = _boxes.localRevision {
    see();
  }

  final PageBoxes _boxes;
  int _revision;
  int _ownCommits = 0;
  Map<String, _Inputs> _last = const {};
  final Set<String> _edited = {};

  /// Does [commit], which writes a snapshot and is no edit of the user. Two
  /// devices that see different results, such as another `TODAY()`, would
  /// otherwise write for ever.
  void commitOwn(void Function() commit) {
    final before = _boxes.localRevision;
    commit();
    _ownCommits += _boxes.localRevision - before;
  }

  /// Compares the page with the last time, after each change of it.
  void see() {
    final revision = _boxes.localRevision - _ownCommits;
    final isLocal = revision > _revision;
    _revision = revision;
    final now = <String, _Inputs>{
      for (final box in _boxes.ofType(VisualCodec.id))
        if (box.data case final VisualData data) box.id: _Inputs(data, _sheetOf(data), _filtersOf(data)),
    };
    if (isLocal) {
      for (final MapEntry(key: id, value: inputs) in now.entries) {
        if (!inputs.areThoseOf(_last[id])) _edited.add(id);
      }
    }
    _last = now;
  }

  bool isEdited(String id) {
    see();
    return _edited.contains(id);
  }

  void settled(String id) => _edited.remove(id);

  /// The data of the Sheet, or why there is none.
  Object? _sheetOf(VisualData data) => switch (data.source) {
    SheetRef(:final box) => _boxes[box]?.data ?? _boxes[box]?.state ?? PageBoxState.gone,
    _ => null,
  };

  List<Object?> _filtersOf(VisualData data) => [
    for (final box in _boxes.ofType(SlicerCodec.id))
      if (box.data case final SlicerData slicer
          when slicer.isFiltering && slicer.filter != null && sameSource(slicer.source, data.source))
        [box.id, slicer.json['field'], slicer.json['pick']],
  ];
}

final class _Inputs {
  const _Inputs(this.data, this.sheet, this.filters);

  final VisualData data;
  final Object? sheet;
  final List<Object?> filters;

  bool areThoseOf(_Inputs? other) =>
      other != null && data == other.data && identical(sheet, other.sheet) && jsonEquals(filters, other.filters);
}
