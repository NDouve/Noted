// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Where imagery tiles are. The only host and path Noted fetches them from:
/// nothing here comes from a page.
library;

const String imageryHost = 'basemap.nationalmap.gov';

const String _tilePath = '/arcgis/rest/services/USGSImageryOnly/MapServer/tile';

/// The last level the service has; closer views enlarge its tiles.
const int imageryMaxLevel = 16;

/// The width and height of a tile, in pixels.
const int imageryTileSide = 256;

/// One tile of the service: a level, and a row and column within it.
final class TileAddress {
  const TileAddress._(this.level, this.row, this.column);

  /// The tile, or null if the service can't have one there.
  static TileAddress? at(int level, int row, int column) {
    if (level < 0 || level > imageryMaxLevel) return null;
    final side = 1 << level;
    if (row < 0 || row >= side || column < 0 || column >= side) return null;
    return TileAddress._(level, row, column);
  }

  final int level;
  final int row;
  final int column;

  Uri get uri => Uri(scheme: 'https', host: imageryHost, path: '$_tilePath/$level/$row/$column');

  @override
  bool operator ==(Object other) =>
      other is TileAddress && other.level == level && other.row == row && other.column == column;

  @override
  int get hashCode => Object.hash(level, row, column);

  // Without the numbers: they tell which area was looked at.
  @override
  String toString() => 'TileAddress';
}
