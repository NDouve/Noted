# Map fixtures
SPDX-License-Identifier: MPL-2.0


All payloads CC0-1.0. Expected importer outcomes are PROPOSED where module contract is PENDING; no Noted runtime claim.

| File | Expected result / purpose |
|---|---|
| `expected-bounds.json` | Bounds oracle for all shapefile sets; EPSG:2272 NAD83 Pennsylvania South US survey feet; coordinates are synthetic test grid, not locations of private properties. |
| `lines-utm.cpg` | lines-utm .cpg component; 3 aligned records, see expected-bounds.json. EPSG:32631; utf-8 attributes. |
| `lines-utm.dbf` | lines-utm .dbf component; 3 aligned records, see expected-bounds.json. EPSG:32631; utf-8 attributes. |
| `lines-utm.prj` | lines-utm .prj component; 3 aligned records, see expected-bounds.json. EPSG:32631; utf-8 attributes. |
| `lines-utm.shp` | lines-utm .shp component; 3 aligned records, see expected-bounds.json. EPSG:32631; utf-8 attributes. |
| `lines-utm.shx` | lines-utm .shx component; 3 aligned records, see expected-bounds.json. EPSG:32631; utf-8 attributes. |
| `malformed.kml` | Mismatched tag; reject atomically; no partially imported features. |
| `missing-prj.cpg` | missing-prj .cpg component; 2 aligned records, see expected-bounds.json. No CRS inference; ask user to choose CRS. |
| `missing-prj.dbf` | missing-prj .dbf component; 2 aligned records, see expected-bounds.json. No CRS inference; ask user to choose CRS. |
| `missing-prj.shp` | missing-prj .shp component; 2 aligned records, see expected-bounds.json. No CRS inference; ask user to choose CRS. |
| `missing-prj.shx` | missing-prj .shx component; 2 aligned records, see expected-bounds.json. No CRS inference; ask user to choose CRS. |
| `overlay.kmz` | 1 ground overlay, 160x100 RGB image, bounds [-29,1,-28,2]; no placemarks; if overlay unsupported, explicit diagnostic and preserve source. |
| `points-wgs84.cpg` | points-wgs84 .cpg component; 3 aligned records, see expected-bounds.json. EPSG:4326; utf-8 attributes. |
| `points-wgs84.dbf` | points-wgs84 .dbf component; 3 aligned records, see expected-bounds.json. EPSG:4326; utf-8 attributes. |
| `points-wgs84.prj` | points-wgs84 .prj component; 3 aligned records, see expected-bounds.json. EPSG:4326; utf-8 attributes. |
| `points-wgs84.shp` | points-wgs84 .shp component; 3 aligned records, see expected-bounds.json. EPSG:4326; utf-8 attributes. |
| `points-wgs84.shx` | points-wgs84 .shx component; 3 aligned records, see expected-bounds.json. EPSG:4326; utf-8 attributes. |
| `polygons-state-plane.cpg` | polygons-state-plane .cpg component; 3 aligned records, see expected-bounds.json. EPSG:2272; cp1252 attributes. |
| `polygons-state-plane.dbf` | polygons-state-plane .dbf component; 3 aligned records, see expected-bounds.json. EPSG:2272; cp1252 attributes. |
| `polygons-state-plane.prj` | polygons-state-plane .prj component; 3 aligned records, see expected-bounds.json. EPSG:2272; cp1252 attributes. |
| `polygons-state-plane.shp` | polygons-state-plane .shp component; 3 aligned records, see expected-bounds.json. EPSG:2272; cp1252 attributes. |
| `polygons-state-plane.shx` | polygons-state-plane .shx component; 3 aligned records, see expected-bounds.json. EPSG:2272; cp1252 attributes. |
| `survey.kml` | 4 placemarks, 5 geometry primitives (3 points, 1 line, 1 polygon with one hole); 2 folders, one style, reading=12; ignore NetworkLink without network; WGS84 bounds [-30,0,-28,2]. |
| `survey.kmz` | Same counts and bounds as survey.kml; embedded KML, no external fetch. |
