// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'three_mf_settings.dart';

/// Some triangles of a mesh: from the first number and before the second.
typedef TriangleRange = (int, int);

/// How the triangles of an object are divided: its [volumes], and what is in
/// none of them.
final class ThreeMfDivision {
  const ThreeMfDivision._(this.volumes, this.rest, {this.fits = true});

  /// Divides [triangles] triangles. Volumes that overlap, run backwards or go
  /// past the mesh don't fit: which of them is meant can't be known, so the
  /// object stays whole.
  factory ThreeMfDivision(List<ThreeMfVolume> volumes, int triangles) {
    final whole = [if (triangles > 0) (0, triangles)];
    if (volumes.isEmpty) return ThreeMfDivision._(const [], whole);
    final sorted = [...volumes]..sort((a, b) => a.first.compareTo(b.first));
    final rest = <TriangleRange>[];
    var next = 0;
    for (final volume in sorted) {
      if (volume.first < next || volume.last < volume.first || volume.last >= triangles) {
        return ThreeMfDivision._(const [], whole, fits: false);
      }
      if (volume.first > next) rest.add((next, volume.first));
      next = volume.last + 1;
    }
    if (next < triangles) rest.add((next, triangles));
    return ThreeMfDivision._(volumes, rest);
  }

  final List<ThreeMfVolume> volumes;
  final List<TriangleRange> rest;
  final bool fits;
}
