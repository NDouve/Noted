// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show foldString;

import 'map_crs.dart';
import 'map_projector.dart';

/// A coordinate system the user can pick for a file without a `.prj`.
final class MapCrsEntry {
  MapCrsEntry._(int code, this.crs, String alsoFoundBy)
    : id = 'EPSG:$code',
      _words = _wordsOf('${crs.name} $alsoFoundBy EPSG $code');

  /// `EPSG:<code>`. Saved in documents, so an entry is never renumbered or taken
  /// out.
  final String id;
  final MapCrs crs;
  final Set<String> _words;

  String get name => crs.name;
}

/// Every system in the list, in the order it is shown.
final List<MapCrsEntry> mapCrsList = List.unmodifiable([
  _entry(4326, 'WGS 84', MapDatum.wgs84, _geographic, alsoFoundBy: 'WGS84 GPS longitude latitude degrees'),
  _entry(4269, 'NAD83', MapDatum.nad83, _geographic, alsoFoundBy: 'longitude latitude degrees'),
  _entry(
    3857,
    'WGS 84 / Web Mercator',
    MapDatum.wgs84,
    const MapProjection(MapProjectionMethod.webMercator),
    alsoFoundBy: 'WGS84 pseudo meters',
  ),
  for (var zone = 1; zone <= 60; zone++) _utm(32600 + zone, 'WGS 84', MapDatum.wgs84, zone),
  for (var zone = 1; zone <= 60; zone++) _utm(32700 + zone, 'WGS 84', MapDatum.wgs84, zone, south: true),
  for (var zone = 1; zone <= 23; zone++) _utm(26900 + zone, 'NAD83', MapDatum.nad83, zone),
  for (final zone in _statePlane) ...zone.entries(),
]);

final Map<String, MapCrsEntry> _byId = {for (final entry in mapCrsList) entry.id: entry};

/// The system saved as [id], or null for one this version doesn't have.
MapCrsEntry? findMapCrs(String id) => _byId[id];

/// The systems with a word that starts with each word of [text], in the list's
/// order; all of them for no words.
List<MapCrsEntry> searchMapCrs(String text) {
  final words = _wordsOf(text);
  return [
    for (final entry in mapCrsList)
      if (words.every((word) => entry._words.any((w) => w.startsWith(word)))) entry,
  ];
}

Set<String> _wordsOf(String text) =>
    foldString(text).split(RegExp('[^a-z0-9]+')).where((word) => word.isNotEmpty).toSet();

const MapProjection _geographic = MapProjection(MapProjectionMethod.geographic);

MapCrsEntry _entry(
  int code,
  String name,
  MapDatum datum,
  MapProjection projection, {
  double unit = 1,
  String alsoFoundBy = '',
}) => MapCrsEntry._(code, MapCrs(name: name, datum: datum, unit: unit, projection: projection), alsoFoundBy);

MapCrsEntry _utm(int code, String base, MapDatum datum, int zone, {bool south = false}) => _entry(
  code,
  '$base / UTM zone $zone${south ? 'S' : 'N'}',
  datum,
  MapProjection(
    MapProjectionMethod.transverseMercator,
    inverseFlattening: datum.inverseFlattening,
    longitude: zone * 6 - 183,
    scale: 0.9996,
    falseEasting: 500000,
    falseNorthing: south ? 10000000 : 0,
  ),
  alsoFoundBy: '${south ? 'south' : 'north'} meters ${base == 'WGS 84' ? 'WGS84' : ''}',
);

/// A zone's code in one unit, and its false easting and northing in that unit.
typedef _Grid = (int code, double easting, double northing);

/// A State Plane zone of NAD83. Its false origin isn't the same place in each
/// unit: the states rounded them, so each is kept as published.
final class _Zone {
  const _Zone.transverse(this.name, this.latitude, this.longitude, this.scale, {this.m, this.us, this.ft})
    : method = MapProjectionMethod.transverseMercator,
      parallel1 = 0,
      parallel2 = 0,
      azimuth = 0;

  const _Zone.lambert(
    this.name,
    this.latitude,
    this.longitude,
    this.parallel1,
    this.parallel2, {
    this.m,
    this.us,
    this.ft,
  }) : method = MapProjectionMethod.lambertConic,
       scale = 1,
       azimuth = 0;

  const _Zone.oblique(this.name, this.latitude, this.longitude, this.scale, this.azimuth, {this.m})
    : method = MapProjectionMethod.obliqueMercator,
      parallel1 = 0,
      parallel2 = 0,
      us = null,
      ft = null;

  final String name;
  final MapProjectionMethod method;
  final double latitude, longitude, parallel1, parallel2, scale, azimuth;

  /// In meters, US survey feet and international feet.
  final _Grid? m, us, ft;

  Iterable<MapCrsEntry> entries() => [
    if (m case final grid?) _in(grid, 1, '', 'meters'),
    if (us case final grid?) _in(grid, 1200 / 3937, ' (ftUS)', 'US survey feet foot'),
    if (ft case final grid?) _in(grid, 0.3048, ' (ft)', 'international feet foot'),
  ];

  MapCrsEntry _in(_Grid grid, double unit, String suffix, String unitWords) => _entry(
    grid.$1,
    'NAD83 / $name$suffix',
    MapDatum.nad83,
    MapProjection(
      method,
      inverseFlattening: MapDatum.nad83.inverseFlattening,
      latitude: latitude,
      longitude: longitude,
      parallel1: parallel1,
      parallel2: parallel2,
      azimuth: azimuth,
      scale: scale,
      falseEasting: grid.$2 * unit,
      falseNorthing: grid.$3 * unit,
    ),
    unit: unit,
    alsoFoundBy: 'State Plane $unitWords',
  );
}

/// The zones of the State Plane Coordinate System of 1983, by name, with the
/// EPSG codes.
// dart format off
const List<_Zone> _statePlane = [
  _Zone.transverse('Alabama East', 30.5, -85 - 50 / 60, 0.99996, m: (26929, 200000, 0)),
  _Zone.transverse('Alabama West', 30, -87.5, 0.999933333, m: (26930, 600000, 0)),
  _Zone.oblique('Alaska zone 1', 57, -133 - 40 / 60, 0.9999, -36 - 52 / 60 - 11.6315 / 3600, m: (26931, 5000000, -5000000)),
  _Zone.transverse('Alaska zone 2', 54, -142, 0.9999, m: (26932, 500000, 0)),
  _Zone.transverse('Alaska zone 3', 54, -146, 0.9999, m: (26933, 500000, 0)),
  _Zone.transverse('Alaska zone 4', 54, -150, 0.9999, m: (26934, 500000, 0)),
  _Zone.transverse('Alaska zone 5', 54, -154, 0.9999, m: (26935, 500000, 0)),
  _Zone.transverse('Alaska zone 6', 54, -158, 0.9999, m: (26936, 500000, 0)),
  _Zone.transverse('Alaska zone 7', 54, -162, 0.9999, m: (26937, 500000, 0)),
  _Zone.transverse('Alaska zone 8', 54, -166, 0.9999, m: (26938, 500000, 0)),
  _Zone.transverse('Alaska zone 9', 54, -170, 0.9999, m: (26939, 500000, 0)),
  _Zone.lambert('Alaska zone 10', 51, -176, 53 + 50 / 60, 51 + 50 / 60, m: (26940, 1000000, 0)),
  _Zone.transverse('Arizona Central', 31, -111 - 55 / 60, 0.9999, m: (26949, 213360, 0), ft: (2223, 700000, 0)),
  _Zone.transverse('Arizona East', 31, -110 - 10 / 60, 0.9999, m: (26948, 213360, 0), ft: (2222, 700000, 0)),
  _Zone.transverse('Arizona West', 31, -113.75, 0.999933333, m: (26950, 213360, 0), ft: (2224, 700000, 0)),
  _Zone.lambert('Arkansas North', 34 + 20 / 60, -92, 36 + 14 / 60, 34 + 56 / 60, m: (26951, 400000, 0), us: (3433, 1312333.3333, 0)),
  _Zone.lambert('Arkansas South', 32 + 40 / 60, -92, 34 + 46 / 60, 33 + 18 / 60, m: (26952, 400000, 400000), us: (3434, 1312333.3333, 1312333.3333)),
  _Zone.lambert('California zone 1', 39 + 20 / 60, -122, 41 + 40 / 60, 40, m: (26941, 2000000, 500000), us: (2225, 6561666.667, 1640416.667)),
  _Zone.lambert('California zone 2', 37 + 40 / 60, -122, 39 + 50 / 60, 38 + 20 / 60, m: (26942, 2000000, 500000), us: (2226, 6561666.667, 1640416.667)),
  _Zone.lambert('California zone 3', 36.5, -120.5, 38 + 26 / 60, 37 + 4 / 60, m: (26943, 2000000, 500000), us: (2227, 6561666.667, 1640416.667)),
  _Zone.lambert('California zone 4', 35 + 20 / 60, -119, 37.25, 36, m: (26944, 2000000, 500000), us: (2228, 6561666.667, 1640416.667)),
  _Zone.lambert('California zone 5', 33.5, -118, 35 + 28 / 60, 34 + 2 / 60, m: (26945, 2000000, 500000), us: (2229, 6561666.667, 1640416.667)),
  _Zone.lambert('California zone 6', 32 + 10 / 60, -116.25, 33 + 53 / 60, 32 + 47 / 60, m: (26946, 2000000, 500000), us: (2230, 6561666.667, 1640416.667)),
  _Zone.lambert('Colorado Central', 37 + 50 / 60, -105.5, 39.75, 38 + 27 / 60, m: (26954, 914401.8289, 304800.6096), us: (2232, 3000000, 1000000)),
  _Zone.lambert('Colorado North', 39 + 20 / 60, -105.5, 40 + 47 / 60, 39 + 43 / 60, m: (26953, 914401.8289, 304800.6096), us: (2231, 3000000, 1000000)),
  _Zone.lambert('Colorado South', 36 + 40 / 60, -105.5, 38 + 26 / 60, 37 + 14 / 60, m: (26955, 914401.8289, 304800.6096), us: (2233, 3000000, 1000000)),
  _Zone.lambert('Connecticut', 40 + 50 / 60, -72.75, 41 + 52 / 60, 41 + 12 / 60, m: (26956, 304800.6096, 152400.3048), us: (2234, 1000000, 500000)),
  _Zone.transverse('Delaware', 38, -75 - 25 / 60, 0.999995, m: (26957, 200000, 0), us: (2235, 656166.667, 0)),
  _Zone.transverse('Florida East', 24 + 20 / 60, -81, 0.999941177, m: (26958, 200000, 0), us: (2236, 656166.667, 0)),
  _Zone.lambert('Florida North', 29, -84.5, 30.75, 29 + 35 / 60, m: (26960, 600000, 0), us: (2238, 1968500, 0)),
  _Zone.transverse('Florida West', 24 + 20 / 60, -82, 0.999941177, m: (26959, 200000, 0), us: (2237, 656166.667, 0)),
  _Zone.transverse('Georgia East', 30, -82 - 10 / 60, 0.9999, m: (26966, 200000, 0), us: (2239, 656166.667, 0)),
  _Zone.transverse('Georgia West', 30, -84 - 10 / 60, 0.9999, m: (26967, 700000, 0), us: (2240, 2296583.333, 0)),
  _Zone.transverse('Hawaii zone 1', 18 + 50 / 60, -155.5, 0.999966667, m: (26961, 500000, 0)),
  _Zone.transverse('Hawaii zone 2', 20 + 20 / 60, -156 - 40 / 60, 0.999966667, m: (26962, 500000, 0)),
  _Zone.transverse('Hawaii zone 3', 21 + 10 / 60, -158, 0.99999, m: (26963, 500000, 0), us: (3759, 1640416.6667, 0)),
  _Zone.transverse('Hawaii zone 4', 21 + 50 / 60, -159.5, 0.99999, m: (26964, 500000, 0)),
  _Zone.transverse('Hawaii zone 5', 21 + 40 / 60, -160 - 10 / 60, 1, m: (26965, 500000, 0)),
  _Zone.transverse('Idaho Central', 41 + 40 / 60, -114, 0.999947368, m: (26969, 500000, 0), us: (2242, 1640416.667, 0)),
  _Zone.transverse('Idaho East', 41 + 40 / 60, -112 - 10 / 60, 0.999947368, m: (26968, 200000, 0), us: (2241, 656166.667, 0)),
  _Zone.transverse('Idaho West', 41 + 40 / 60, -115.75, 0.999933333, m: (26970, 800000, 0), us: (2243, 2624666.667, 0)),
  _Zone.transverse('Illinois East', 36 + 40 / 60, -88 - 20 / 60, 0.999975, m: (26971, 300000, 0), us: (3435, 984250, 0)),
  _Zone.transverse('Illinois West', 36 + 40 / 60, -90 - 10 / 60, 0.999941177, m: (26972, 700000, 0), us: (3436, 2296583.3333, 0)),
  _Zone.transverse('Indiana East', 37.5, -85 - 40 / 60, 0.999966667, m: (26973, 100000, 250000), us: (2965, 328083.333, 820208.333)),
  _Zone.transverse('Indiana West', 37.5, -87 - 5 / 60, 0.999966667, m: (26974, 900000, 250000), us: (2966, 2952750, 820208.333)),
  _Zone.lambert('Iowa North', 41.5, -93.5, 43 + 16 / 60, 42 + 4 / 60, m: (26975, 1500000, 1000000), us: (3417, 4921250, 3280833.3333)),
  _Zone.lambert('Iowa South', 40, -93.5, 41 + 47 / 60, 40 + 37 / 60, m: (26976, 500000, 0), us: (3418, 1640416.6667, 0)),
  _Zone.lambert('Kansas North', 38 + 20 / 60, -98, 39 + 47 / 60, 38 + 43 / 60, m: (26977, 400000, 0), us: (3419, 1312333.3333, 0)),
  _Zone.lambert('Kansas South', 36 + 40 / 60, -98.5, 38 + 34 / 60, 37 + 16 / 60, m: (26978, 400000, 400000), us: (3420, 1312333.3333, 1312333.3333)),
  _Zone.lambert('Kentucky North', 37.5, -84.25, 37 + 58 / 60, 38 + 58 / 60, m: (2205, 500000, 0), us: (2246, 1640416.667, 0)),
  _Zone.lambert('Kentucky Single Zone', 36 + 20 / 60, -85.75, 37 + 5 / 60, 38 + 40 / 60, m: (3088, 1500000, 1000000), us: (3089, 4921250, 3280833.333)),
  _Zone.lambert('Kentucky South', 36 + 20 / 60, -85.75, 37 + 56 / 60, 36 + 44 / 60, m: (26980, 500000, 500000), us: (2247, 1640416.667, 1640416.667)),
  _Zone.lambert('Louisiana North', 30.5, -92.5, 32 + 40 / 60, 31 + 10 / 60, m: (26981, 1000000, 0), us: (3451, 3280833.3333, 0)),
  _Zone.lambert('Louisiana Offshore', 25.5, -91 - 20 / 60, 27 + 50 / 60, 26 + 10 / 60, m: (32199, 1000000, 0), us: (3453, 3280833.3333, 0)),
  _Zone.lambert('Louisiana South', 28.5, -91 - 20 / 60, 30 + 42 / 60, 29 + 18 / 60, m: (26982, 1000000, 0), us: (3452, 3280833.3333, 0)),
  _Zone.transverse('Maine East', 43 + 40 / 60, -68.5, 0.9999, m: (26983, 300000, 0), us: (26847, 984250, 0)),
  _Zone.transverse('Maine West', 42 + 50 / 60, -70 - 10 / 60, 0.999966667, m: (26984, 900000, 0), us: (26848, 2952750, 0)),
  _Zone.lambert('Maryland', 37 + 40 / 60, -77, 39 + 27 / 60, 38 + 18 / 60, m: (26985, 400000, 0), us: (2248, 1312333.333, 0)),
  _Zone.lambert('Massachusetts Island', 41, -70.5, 41 + 29 / 60, 41 + 17 / 60, m: (26987, 500000, 0), us: (2250, 1640416.667, 0)),
  _Zone.lambert('Massachusetts Mainland', 41, -71.5, 42 + 41 / 60, 41 + 43 / 60, m: (26986, 200000, 750000), us: (2249, 656166.667, 2460625)),
  _Zone.lambert('Michigan Central', 43 + 19 / 60, -84 - 22 / 60, 45 + 42 / 60, 44 + 11 / 60, m: (26989, 6000000, 0), ft: (2252, 19685039.37, 0)),
  _Zone.lambert('Michigan North', 44 + 47 / 60, -87, 47 + 5 / 60, 45 + 29 / 60, m: (26988, 8000000, 0), ft: (2251, 26246719.16, 0)),
  _Zone.lambert('Michigan South', 41.5, -84 - 22 / 60, 43 + 40 / 60, 42 + 6 / 60, m: (26990, 4000000, 0), ft: (2253, 13123359.58, 0)),
  _Zone.lambert('Minnesota Central', 45, -94.25, 47 + 3 / 60, 45 + 37 / 60, m: (26992, 800000, 100000), us: (26850, 2624666.6667, 328083.3333)),
  _Zone.lambert('Minnesota North', 46.5, -93 - 6 / 60, 48 + 38 / 60, 47 + 2 / 60, m: (26991, 800000, 100000), us: (26849, 2624666.6667, 328083.3333)),
  _Zone.lambert('Minnesota South', 43, -94, 45 + 13 / 60, 43 + 47 / 60, m: (26993, 800000, 100000), us: (26851, 2624666.6667, 328083.3333)),
  _Zone.transverse('Mississippi East', 29.5, -88 - 50 / 60, 0.99995, m: (26994, 300000, 0), us: (2254, 984250, 0)),
  _Zone.transverse('Mississippi West', 29.5, -90 - 20 / 60, 0.99995, m: (26995, 700000, 0), us: (2255, 2296583.333, 0)),
  _Zone.transverse('Missouri Central', 35 + 50 / 60, -92.5, 0.999933333, m: (26997, 500000, 0)),
  _Zone.transverse('Missouri East', 35 + 50 / 60, -90.5, 0.999933333, m: (26996, 250000, 0)),
  _Zone.transverse('Missouri West', 36 + 10 / 60, -94.5, 0.999941177, m: (26998, 850000, 0)),
  _Zone.lambert('Montana', 44.25, -109.5, 49, 45, m: (32100, 600000, 0), ft: (2256, 1968503.937, 0)),
  _Zone.lambert('Nebraska', 39 + 50 / 60, -100, 43, 40, m: (32104, 500000, 0), us: (26852, 1640416.6667, 0)),
  _Zone.transverse('Nevada Central', 34.75, -116 - 40 / 60, 0.9999, m: (32108, 500000, 6000000), us: (3422, 1640416.6667, 19685000)),
  _Zone.transverse('Nevada East', 34.75, -115 - 35 / 60, 0.9999, m: (32107, 200000, 8000000), us: (3421, 656166.6667, 26246666.6667)),
  _Zone.transverse('Nevada West', 34.75, -118 - 35 / 60, 0.9999, m: (32109, 800000, 4000000), us: (3423, 2624666.6667, 13123333.3333)),
  _Zone.transverse('New Hampshire', 42.5, -71 - 40 / 60, 0.999966667, m: (32110, 300000, 0), us: (3437, 984250, 0)),
  _Zone.transverse('New Jersey', 38 + 50 / 60, -74.5, 0.9999, m: (32111, 150000, 0), us: (3424, 492125, 0)),
  _Zone.transverse('New Mexico Central', 31, -106.25, 0.9999, m: (32113, 500000, 0), us: (2258, 1640416.667, 0)),
  _Zone.transverse('New Mexico East', 31, -104 - 20 / 60, 0.999909091, m: (32112, 165000, 0), us: (2257, 541337.5, 0)),
  _Zone.transverse('New Mexico West', 31, -107 - 50 / 60, 0.999916667, m: (32114, 830000, 0), us: (2259, 2723091.667, 0)),
  _Zone.transverse('New York Central', 40, -76 - 35 / 60, 0.9999375, m: (32116, 250000, 0), us: (2261, 820208.333, 0)),
  _Zone.transverse('New York East', 38 + 50 / 60, -74.5, 0.9999, m: (32115, 150000, 0), us: (2260, 492125, 0)),
  _Zone.lambert('New York Long Island', 40 + 10 / 60, -74, 41 + 2 / 60, 40 + 40 / 60, m: (32118, 300000, 0), us: (2263, 984250, 0)),
  _Zone.transverse('New York West', 40, -78 - 35 / 60, 0.9999375, m: (32117, 350000, 0), us: (2262, 1148291.667, 0)),
  _Zone.lambert('North Carolina', 33.75, -79, 36 + 10 / 60, 34 + 20 / 60, m: (32119, 609601.22, 0), us: (2264, 2000000, 0)),
  _Zone.lambert('North Dakota North', 47, -100.5, 48 + 44 / 60, 47 + 26 / 60, m: (32120, 600000, 0), ft: (2265, 1968503.937, 0)),
  _Zone.lambert('North Dakota South', 45 + 40 / 60, -100.5, 47 + 29 / 60, 46 + 11 / 60, m: (32121, 600000, 0), ft: (2266, 1968503.937, 0)),
  _Zone.lambert('Ohio North', 39 + 40 / 60, -82.5, 41 + 42 / 60, 40 + 26 / 60, m: (32122, 600000, 0), us: (3734, 1968500, 0)),
  _Zone.lambert('Ohio South', 38, -82.5, 40 + 2 / 60, 38 + 44 / 60, m: (32123, 600000, 0), us: (3735, 1968500, 0)),
  _Zone.lambert('Oklahoma North', 35, -98, 36 + 46 / 60, 35 + 34 / 60, m: (32124, 600000, 0), us: (2267, 1968500, 0)),
  _Zone.lambert('Oklahoma South', 33 + 20 / 60, -98, 35 + 14 / 60, 33 + 56 / 60, m: (32125, 600000, 0), us: (2268, 1968500, 0)),
  _Zone.lambert('Oregon North', 43 + 40 / 60, -120.5, 46, 44 + 20 / 60, m: (32126, 2500000, 0), ft: (2269, 8202099.738, 0)),
  _Zone.lambert('Oregon South', 41 + 40 / 60, -120.5, 44, 42 + 20 / 60, m: (32127, 1500000, 0), ft: (2270, 4921259.843, 0)),
  _Zone.lambert('Pennsylvania North', 40 + 10 / 60, -77.75, 41 + 57 / 60, 40 + 53 / 60, m: (32128, 600000, 0), us: (2271, 1968500, 0)),
  _Zone.lambert('Pennsylvania South', 39 + 20 / 60, -77.75, 40 + 58 / 60, 39 + 56 / 60, m: (32129, 600000, 0), us: (2272, 1968500, 0)),
  _Zone.lambert('Puerto Rico & Virgin Is.', 17 + 50 / 60, -66 - 26 / 60, 18 + 26 / 60, 18 + 2 / 60, m: (32161, 200000, 200000)),
  _Zone.transverse('Rhode Island', 41 + 5 / 60, -71.5, 0.99999375, m: (32130, 100000, 0), us: (3438, 328083.3333, 0)),
  _Zone.lambert('South Carolina', 31 + 50 / 60, -81, 34 + 50 / 60, 32.5, m: (32133, 609600, 0), ft: (2273, 2000000, 0)),
  _Zone.lambert('South Dakota North', 43 + 50 / 60, -100, 45 + 41 / 60, 44 + 25 / 60, m: (32134, 600000, 0), us: (4457, 1968500, 0)),
  _Zone.lambert('South Dakota South', 42 + 20 / 60, -100 - 20 / 60, 44 + 24 / 60, 42 + 50 / 60, m: (32135, 600000, 0), us: (3455, 1968500, 0)),
  _Zone.lambert('Tennessee', 34 + 20 / 60, -86, 36 + 25 / 60, 35.25, m: (32136, 600000, 0), us: (2274, 1968500, 0)),
  _Zone.lambert('Texas Central', 29 + 40 / 60, -100 - 20 / 60, 31 + 53 / 60, 30 + 7 / 60, m: (32139, 700000, 3000000), us: (2277, 2296583.333, 9842500)),
  _Zone.lambert('Texas North', 34, -101.5, 36 + 11 / 60, 34 + 39 / 60, m: (32137, 200000, 1000000), us: (2275, 656166.667, 3280833.333)),
  _Zone.lambert('Texas North Central', 31 + 40 / 60, -98.5, 33 + 58 / 60, 32 + 8 / 60, m: (32138, 600000, 2000000), us: (2276, 1968500, 6561666.667)),
  _Zone.lambert('Texas South', 25 + 40 / 60, -98.5, 27 + 50 / 60, 26 + 10 / 60, m: (32141, 300000, 5000000), us: (2279, 984250, 16404166.667)),
  _Zone.lambert('Texas South Central', 27 + 50 / 60, -99, 30 + 17 / 60, 28 + 23 / 60, m: (32140, 600000, 4000000), us: (2278, 1968500, 13123333.333)),
  _Zone.lambert('Utah Central', 38 + 20 / 60, -111.5, 40 + 39 / 60, 39 + 1 / 60, m: (32143, 500000, 2000000), us: (3566, 1640416.6667, 6561666.6667), ft: (2281, 1640419.948, 6561679.79)),
  _Zone.lambert('Utah North', 40 + 20 / 60, -111.5, 41 + 47 / 60, 40 + 43 / 60, m: (32142, 500000, 1000000), us: (3560, 1640416.6667, 3280833.3333), ft: (2280, 1640419.948, 3280839.895)),
  _Zone.lambert('Utah South', 36 + 40 / 60, -111.5, 38 + 21 / 60, 37 + 13 / 60, m: (32144, 500000, 3000000), us: (3567, 1640416.6667, 9842500), ft: (2282, 1640419.948, 9842519.685)),
  _Zone.transverse('Vermont', 42.5, -72.5, 0.999964286, m: (32145, 500000, 0), us: (5646, 1640416.6667, 0)),
  _Zone.lambert('Virginia North', 37 + 40 / 60, -78.5, 39 + 12 / 60, 38 + 2 / 60, m: (32146, 3500000, 2000000), us: (2283, 11482916.667, 6561666.667)),
  _Zone.lambert('Virginia South', 36 + 20 / 60, -78.5, 37 + 58 / 60, 36 + 46 / 60, m: (32147, 3500000, 1000000), us: (2284, 11482916.667, 3280833.333)),
  _Zone.lambert('Washington North', 47, -120 - 50 / 60, 48 + 44 / 60, 47.5, m: (32148, 500000, 0), us: (2285, 1640416.667, 0)),
  _Zone.lambert('Washington South', 45 + 20 / 60, -120.5, 47 + 20 / 60, 45 + 50 / 60, m: (32149, 500000, 0), us: (2286, 1640416.667, 0)),
  _Zone.lambert('West Virginia North', 38.5, -79.5, 40.25, 39, m: (32150, 600000, 0), us: (26853, 1968500, 0)),
  _Zone.lambert('West Virginia South', 37, -81, 38 + 53 / 60, 37 + 29 / 60, m: (32151, 600000, 0), us: (26854, 1968500, 0)),
  _Zone.lambert('Wisconsin Central', 43 + 50 / 60, -90, 45.5, 44.25, m: (32153, 600000, 0), us: (2288, 1968500, 0)),
  _Zone.lambert('Wisconsin North', 45 + 10 / 60, -90, 46 + 46 / 60, 45 + 34 / 60, m: (32152, 600000, 0), us: (2287, 1968500, 0)),
  _Zone.lambert('Wisconsin South', 42, -90, 44 + 4 / 60, 42 + 44 / 60, m: (32154, 600000, 0), us: (2289, 1968500, 0)),
  _Zone.transverse('Wyoming East', 40.5, -105 - 10 / 60, 0.9999375, m: (32155, 200000, 0), us: (3736, 656166.6667, 0)),
  _Zone.transverse('Wyoming East Central', 40.5, -107 - 20 / 60, 0.9999375, m: (32156, 400000, 100000), us: (3737, 1312333.3333, 328083.3333)),
  _Zone.transverse('Wyoming West', 40.5, -110 - 5 / 60, 0.9999375, m: (32158, 800000, 100000), us: (3739, 2624666.6667, 328083.3333)),
  _Zone.transverse('Wyoming West Central', 40.5, -108.75, 0.9999375, m: (32157, 600000, 0), us: (3738, 1968500, 0)),
];
