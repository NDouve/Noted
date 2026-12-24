// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart';

import 'html_text.dart';
import 'kml_coordinates.dart';
import 'kml_parts.dart';
import 'map_features.dart';
import 'map_limits.dart';

/// Reads the KML in a KMZ: `doc.kml`, else the first `.kml` at its top level.
/// Nothing else in it is read.
MapFeatures readKmz(String file, Uint8List bytes, MapLimits limits, {MapReadMeter? meter}) {
  checkFileLength(file, bytes.length, limits.zipBytes);
  final Uint8List kml;
  try {
    final zip = ZipReader(bytes, limits.zip(entryBytes: limits.kmlBytes));
    final top = [
      for (final entry in zip.entries)
        if (!entry.invalidName && _topKml.hasMatch(entry.name)) entry,
    ];
    if (top.isEmpty) throw MapFileException.unsupported(file, 'has no .kml file at its top level.');
    final entry = top.firstWhere((entry) => entry.name.toLowerCase() == 'doc.kml', orElse: () => top.first);
    if (top.where((other) => other.name == entry.name).length > 1) {
      throw MapFileException.damaged(file, 'has two files named ${shownFileName(entry.name)}.');
    }
    checkFileLength(file, entry.size, limits.kmlBytes);
    kml = zip.read(entry.name)!;
  } on ImportException catch (e) {
    throw MapFileException.of(file, e);
  }
  return readKml(file, kml, limits, meter: meter);
}

/// A name in no folder, whichever way a zip writes its folders, and not the
/// details macOS writes beside a file (`._doc.kml`).
final RegExp _topKml = RegExp(r'^(?!\._)[^/\\:]+\.kml$', caseSensitive: false);

/// Reads a KML file whole. Nothing it links to is fetched.
MapFeatures readKml(String file, Uint8List bytes, MapLimits limits, {MapReadMeter? meter}) {
  checkFileLength(file, bytes.length, limits.kmlBytes);
  final xml = _textOf(file, bytes);
  final reader = _KmlReader(file, limits, meter);
  try {
    parseXml(xml, reader, maxDepth: MapLimits.xmlDepth);
  } on ImportException catch (e) {
    throw MapFileException.of(file, e);
  }
  return reader.finish();
}

/// The file's text. UTF-16 needs its mark; anything else is UTF-8.
String _textOf(String file, Uint8List bytes) {
  final mark = bytes.length < 2 ? 0 : bytes[0] << 8 | bytes[1];
  final wide = mark == 0xFEFF || mark == 0xFFFE;
  final String text;
  if (wide) {
    if (bytes.length.isOdd) throw MapFileException.damaged(file, 'ends in the middle of a character.');
    final data = ByteData.sublistView(bytes, 2);
    final units = Uint16List(data.lengthInBytes ~/ 2);
    final endian = mark == 0xFEFF ? Endian.big : Endian.little;
    for (var i = 0; i < units.length; i++) {
      units[i] = data.getUint16(2 * i, endian);
    }
    text = String.fromCharCodes(units);
    if (!identical(wellFormed(text), text)) throw MapFileException.damaged(file, 'has half a character in its text.');
  } else {
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      throw MapFileException.unsupported(file, 'isn’t UTF-8 text.');
    }
  }
  if (text.contains('\u0000')) {
    throw MapFileException.unsupported(file, 'has zero characters: it isn’t text, or it is UTF-16 without its mark.');
  }
  final declared = _declaration.matchAsPrefix(text)?[2];
  final fits = switch (declared?.toLowerCase()) {
    null => true,
    'utf-16' => wide,
    'utf-8' || 'utf8' || 'us-ascii' || 'ascii' => !wide,
    _ => false,
  };
  if (!fits) {
    throw MapFileException.unsupported(
      file,
      'says its text is ${shownFileName(declared!)}. A map reads UTF-8, and UTF-16 with its mark.',
    );
  }
  return text;
}

final RegExp _declaration = RegExp('\\s{0,99}<[?]xml\\s[^>]{0,200}?encoding\\s*=\\s*(["\'])([^"\'>]{0,100})\\1');

/// The host of a link, for the import report; empty for a link without one.
String _hostOf(String href) => href.length > 2000 ? '' : shownFileName(Uri.tryParse(href)?.host ?? '');

/// Where the reader is: what the open element means, given those around it.
/// Everything under [skip] is skipped, so an element counts only where KML has
/// it.
enum _In {
  container,
  placemark,
  multiGeometry,
  point,
  line,
  ring,
  polygon,
  outer,
  inner,
  polygonRing,
  coordinates,
  style,
  lineStyle,
  polyStyle,
  iconStyle,
  icon,
  styleMap,
  pair,
  extendedData,
  data,
  schema,
  networkLink,
  link,

  // Elements whose text is read.
  name,
  description,
  descriptionTag,
  styleUrl,
  lineColor,
  lineWidth,
  polyColor,
  polyFill,
  polyOutline,
  pairKey,
  pairUrl,
  dataValue,
  simpleData,
  href,

  skip;

  bool get hasText => index >= name.index && this != skip;
}

final class _KmlReader implements XmlHandler {
  _KmlReader(this._file, this._limits, this._meter);

  final String _file;
  final MapLimits _limits;
  final MapReadMeter? _meter;

  final List<_In> _open = [];
  bool _opened = false;
  final StringBuffer _text = StringBuffer();

  // What is read so far, feature by feature.
  final List<int> _kinds = [];
  final IntBuffer _featureParts = IntBuffer()..add(0);
  final IntBuffer _partStarts = IntBuffer();
  final CoordinateBuffer _coordinates = CoordinateBuffer();
  final IntBuffer _rowOf = IntBuffer();

  // And placemark by placemark: a placemark is one row of values.
  final List<String> _names = [];
  final IntBuffer _folderOf = IntBuffer();
  final List<KmlSelector?> _styles = [];
  final List<String?> _descriptions = [];
  final IntBuffer _valueStart = IntBuffer()..add(0);
  final IntBuffer _valueField = IntBuffer();
  final List<String> _values = [];

  final List<KmlFolder> _openFolders = [];
  final KmlFolders _folders = KmlFolders();
  final Map<String, int> _fields = {};
  final Map<String, MapFieldType> _schemaTypes = {};
  final Map<String, KmlSelector> _shared = {};
  final Map<MapNote, int> _notes = {};
  final Set<String> _hosts = {};

  // The placemark being read.
  String _name = '';
  String? _description;
  KmlSelector? _own;
  String? _styleUrl;
  final Map<int, String> _row = {};
  final Map<MapFeatureKind, PlacemarkParts> _shapes = {
    for (final kind in [MapFeatureKind.point, MapFeatureKind.line, MapFeatureKind.polygon]) kind: PlacemarkParts(),
  };
  int _vertices = 0;
  bool _hasOuter = false;
  bool _hasHeight = false;
  CoordinateScanner? _scanner;

  // The style, style map, pair, field and link being read.
  String? _styleId;
  KmlStyle _style = KmlStyle();
  String? _mapId;
  KmlSelector? _normal;
  String _pairKey = '';
  String? _pairUrl;
  KmlStyle? _pairStyle;
  int? _field;
  String _host = '';

  Never _damaged(String reason) => throw MapFileException.damaged(_file, reason);

  void _note(MapNote note) => _notes[note] = (_notes[note] ?? 0) + 1;

  @override
  void start(String name, Map<String, String> attributes) {
    _meter?.steps++;
    _opened = true;
    final next = _enter(name, attributes);
    if (next.hasText && next != _In.descriptionTag) _text.clear();
    _open.add(next);
  }

  @override
  void text(String text) {
    if (_open.isEmpty) return;
    final here = _open.last;
    if (here == _In.coordinates) {
      _meter?.steps += text.length;
      _scanner!.add(text);
    } else if (here.hasText) {
      _text.write(text);
    }
  }

  @override
  void end(String name) {
    final left = _open.removeLast();
    // `<br/>` is one line break, not two.
    if (left == _In.descriptionTag && name.toLowerCase() != 'br') _text.write('</$name>');
    _leave(left);
  }

  _In _enter(String name, Map<String, String> attributes) {
    if (_open.isEmpty) {
      if (name == 'Document' || name == 'Folder' || name == 'Placemark') return _enterContainer(name, attributes);
      if (name != 'kml') throw MapFileException.unsupported(_file, 'isn’t a KML file.');
      return _enterFolder();
    }
    return switch (_open.last) {
      _In.container => _enterContainer(name, attributes),
      _In.placemark => _enterPlacemark(name, attributes),
      _In.multiGeometry => _enterGeometry(name),
      _In.point || _In.line || _In.ring || _In.polygonRing when name == 'coordinates' => _In.coordinates,
      _In.polygon => switch (name) {
        'outerBoundaryIs' => _In.outer,
        'innerBoundaryIs' => _In.inner,
        _ => _In.skip,
      },
      _In.outer || _In.inner when name == 'LinearRing' => _enterShape(MapFeatureKind.polygon, _In.polygonRing),
      _In.style => switch (name) {
        'LineStyle' => _In.lineStyle,
        'PolyStyle' => _In.polyStyle,
        'IconStyle' => _In.iconStyle,
        _ => _In.skip,
      },
      _In.lineStyle => switch (name) {
        'color' => _In.lineColor,
        'width' => _In.lineWidth,
        _ => _In.skip,
      },
      _In.polyStyle => switch (name) {
        'color' => _In.polyColor,
        'fill' => _In.polyFill,
        'outline' => _In.polyOutline,
        _ => _In.skip,
      },
      _In.iconStyle when name == 'Icon' => _In.icon,
      _In.icon || _In.link when name == 'href' => _In.href,
      _In.styleMap when name == 'Pair' => _enterPair(),
      _In.pair => switch (name) {
        'key' => _In.pairKey,
        'styleUrl' => _In.pairUrl,
        'Style' => _enterStyle(attributes),
        _ => _In.skip,
      },
      _In.extendedData => switch (name) {
        'Data' => _enterField(attributes, _In.data),
        'SchemaData' => _In.extendedData,
        'SimpleData' => _enterField(attributes, _In.simpleData),
        _ => _In.skip,
      },
      _In.data when name == 'value' => _In.dataValue,
      _In.schema => _enterSimpleField(name, attributes),
      _In.networkLink when name == 'Link' || name == 'Url' => _In.link,
      _In.description || _In.descriptionTag => _enterDescriptionTag(name),
      _ => _In.skip,
    };
  }

  _In _enterContainer(String name, Map<String, String> attributes) {
    switch (name) {
      case 'Document' || 'Folder':
        return _enterFolder();
      case 'name':
        return _In.name;
      case 'Placemark':
        // Refused here as well as when it ends, so that reading stops at the
        // cap and not after a placemark of any length.
        if (_kinds.length == _limits.features) {
          throw MapFileException.tooManyFeatures(_file, null, _limits.features);
        }
        return _In.placemark;
      case 'Style':
        return _enterStyle(attributes);
      case 'StyleMap':
        return _enterStyleMap(attributes);
      case 'Schema':
        return _In.schema;
      case 'NetworkLink':
        _note(MapNote.networkLinks);
        _host = '';
        return _In.networkLink;
      case 'GroundOverlay':
        _note(MapNote.groundOverlays);
      case 'ScreenOverlay' || 'PhotoOverlay':
        _note(MapNote.otherOverlays);
      case 'Tour':
        _note(MapNote.tours);
      case 'Region':
        _note(MapNote.regions);
    }
    return _In.skip;
  }

  _In _enterFolder() {
    _openFolders.add(KmlFolder());
    return _In.container;
  }

  _In _enterPlacemark(String name, Map<String, String> attributes) {
    switch (name) {
      case 'name':
        return _In.name;
      case 'description':
        return _In.description;
      case 'styleUrl':
        return _In.styleUrl;
      case 'Style':
        return _enterStyle(attributes);
      case 'StyleMap':
        return _enterStyleMap(attributes);
      case 'ExtendedData':
        return _In.extendedData;
      case 'Region':
        _note(MapNote.regions);
        return _In.skip;
      default:
        return _enterGeometry(name);
    }
  }

  _In _enterGeometry(String name) {
    switch (name) {
      case 'Point':
        return _enterShape(MapFeatureKind.point, _In.point);
      case 'LineString':
        return _enterShape(MapFeatureKind.line, _In.line);
      case 'LinearRing':
        return _enterShape(MapFeatureKind.line, _In.ring);
      case 'Polygon':
        _hasOuter = false;
        _shapes[MapFeatureKind.polygon]!.mark();
        return _In.polygon;
      case 'MultiGeometry':
        return _In.multiGeometry;
      case 'Track' || 'MultiTrack':
        _note(MapNote.tracks);
      case 'Model':
        _note(MapNote.models);
    }
    return _In.skip;
  }

  _In _enterShape(MapFeatureKind kind, _In next) {
    final parts = _shapes[kind]!..open();
    _scanner = CoordinateScanner(
      onVertex: (longitude, latitude, height) {
        if (++_vertices > _limits.vertices) throw MapFileException.tooManyVertices(_file, _limits.vertices);
        if (height != 0) _hasHeight = true;
        parts.coordinates.add(longitude, latitude);
      },
      onDamaged: (reason) => _damaged(reason),
    );
    return next;
  }

  _In _enterStyle(Map<String, String> attributes) {
    _style = KmlStyle();
    _styleId = attributes['id'];
    return _In.style;
  }

  _In _enterStyleMap(Map<String, String> attributes) {
    _mapId = attributes['id'];
    _normal = null;
    return _In.styleMap;
  }

  _In _enterPair() {
    _pairKey = '';
    _pairUrl = null;
    _pairStyle = null;
    return _In.pair;
  }

  _In _enterField(Map<String, String> attributes, _In next) {
    final name = attributes['name'] ?? '';
    // The name and the folder are fields too.
    if (!_fields.containsKey(name) && _fields.length + 2 == MapLimits.fields) {
      throw MapFileException.tooManyFields(_file);
    }
    _field = _fields.putIfAbsent(name, () => _fields.length);
    return next;
  }

  _In _enterSimpleField(String name, Map<String, String> attributes) {
    final field = attributes['name'];
    if (name == 'SimpleField' && field != null) {
      final type = switch (attributes['type']?.toLowerCase()) {
        'int' || 'uint' || 'short' || 'ushort' || 'float' || 'double' => MapFieldType.number,
        _ => MapFieldType.text,
      };
      // Two schemas can use one name for two types.
      _schemaTypes[field] = (_schemaTypes[field] ?? type) == type ? type : MapFieldType.text;
    }
    return _In.skip;
  }

  /// HTML that isn't escaped, as some programs write it.
  _In _enterDescriptionTag(String name) {
    final tag = name.toLowerCase();
    if (tag == 'script' || tag == 'style') return _In.skip;
    _text.write('<$tag>');
    return _In.descriptionTag;
  }

  void _leave(_In left) {
    switch (left) {
      case _In.container:
        _openFolders.removeLast();
      case _In.placemark:
        _finishPlacemark();
      case _In.name:
        final name = cutText(_text.toString().trim(), MapLimits.valueLength);
        if (_open.last == _In.placemark) {
          _name = name;
        } else {
          _folders.rename(_openFolders.last, cutText(name, MapLimits.nameLength));
        }
      case _In.description:
        final text = textOfHtml(_text.toString(), meter: _meter);
        _description = text.isEmpty ? null : cutText(text, MapLimits.valueLength);
      case _In.styleUrl:
        _styleUrl = _text.toString().trim();
      case _In.coordinates:
        _scanner!.end();
      case _In.point:
        final parts = _shapes[MapFeatureKind.point]!;
        if (parts.openLength > 1) _damaged('has a point with more than one position.');
        parts.close(ring: false);
      case _In.line:
        _shapes[MapFeatureKind.line]!.close(ring: false);
      case _In.ring:
        if (_shapes[MapFeatureKind.line]!.close(ring: true)) _vertices++;
      case _In.polygonRing:
        final parts = _shapes[MapFeatureKind.polygon]!;
        if (_open.last == _In.outer && parts.openLength > 0) _hasOuter = true;
        if (parts.close(ring: true)) _vertices++;
      case _In.polygon:
        if (!_hasOuter && _shapes[MapFeatureKind.polygon]!.addedSinceMark) {
          _damaged('has an area with holes and no outline.');
        }
      case _In.lineColor:
        _style.line = kmlColor(_text.toString());
      case _In.lineWidth:
        final width = double.tryParse(_text.toString());
        if (width != null && width.isFinite && width >= 0) _style.width = width;
      case _In.polyColor:
        _style.fill = kmlColor(_text.toString());
      case _In.polyFill:
        _style.filled = kmlFlag(_text.toString());
      case _In.polyOutline:
        _style.outlined = kmlFlag(_text.toString());
      case _In.style:
        _finishStyle();
      case _In.pairKey:
        _pairKey = _text.toString().trim();
      case _In.pairUrl:
        _pairUrl = _text.toString().trim();
      case _In.pair:
        if (_pairKey == 'normal') _normal = KmlSelector(_pairUrl, _pairStyle);
      case _In.styleMap:
        _finishStyleMap();
      case _In.dataValue || _In.simpleData:
        _row[_field!] = cutText(_text.toString().trim(), MapLimits.valueLength);
      case _In.href:
        if (_open.last == _In.icon) {
          _note(MapNote.icons);
        } else {
          _host = _hostOf(_text.toString().trim());
        }
      case _In.networkLink:
        if (_host.isNotEmpty && _hosts.length < MapLimits.hosts) _hosts.add(_host);
      default:
        break;
    }
  }

  void _finishStyle() {
    switch (_open.isEmpty ? null : _open.last) {
      case _In.pair:
        _pairStyle = _style;
      case _In.placemark:
        _own = KmlSelector(null, _style);
      default:
        _share(_styleId, KmlSelector(null, _style));
    }
  }

  void _finishStyleMap() {
    final normal = _normal;
    if (normal == null) return;
    if (_open.isNotEmpty && _open.last == _In.placemark) {
      _own = normal;
    } else {
      _share(_mapId, normal);
    }
  }

  /// The first of two styles with one id counts.
  void _share(String? id, KmlSelector style) {
    if (id != null) _shared.putIfAbsent(id, () => style);
  }

  void _finishPlacemark() {
    final row = _names.length;
    _names.add(_name);
    _folderOf.add(_openFolders.isEmpty ? -1 : _folders.idOf(_openFolders));
    _descriptions.add(_description);
    final own = _own;
    _styles.add(own == null && _styleUrl == null ? null : KmlSelector(_styleUrl ?? own?.url, own?.own));
    for (final MapEntry(:key, :value) in _row.entries) {
      _valueField.add(key);
      _values.add(value);
    }
    _valueStart.add(_values.length);

    // A feature is of one kind. A placemark that mixes them becomes one feature
    // for each, with the same values.
    var found = false;
    for (final MapEntry(key: kind, value: parts) in _shapes.entries) {
      if (parts.isEmpty) continue;
      found = true;
      parts.moveTo(_partStarts, _coordinates);
      _addFeature(kind, row);
    }
    if (!found) _addFeature(MapFeatureKind.empty, row);
    // Closing a ring adds a vertex that wasn't counted against the cap.
    if (_vertices > _limits.vertices) throw MapFileException.tooManyVertices(_file, _limits.vertices);
    if (_hasHeight) _note(MapNote.zValues);

    _name = '';
    _description = null;
    _own = null;
    _styleUrl = null;
    _row.clear();
    _hasHeight = false;
  }

  void _addFeature(MapFeatureKind kind, int row) {
    if (_kinds.length == _limits.features) throw MapFileException.tooManyFeatures(_file, null, _limits.features);
    _kinds.add(kind.index);
    _featureParts.add(_partStarts.length);
    _rowOf.add(row);
  }

  MapFeatures finish() {
    if (!_opened) throw MapFileException.unsupported(_file, 'isn’t a KML file.');
    final names = FieldNames();
    final hasFolders = _folders.hasNames;
    final fields = <MapField>[
      (name: names.unique('Name', 0), type: MapFieldType.text),
      if (hasFolders) (name: names.unique('Folder', 1), type: MapFieldType.text),
    ];
    for (final name in _fields.keys) {
      fields.add((name: names.unique(name, fields.length), type: _schemaTypes[name] ?? MapFieldType.text));
    }
    _partStarts.add(_coordinates.length);
    final rowOf = _rowOf.take();
    final styles = KmlStyleTable(_shared, _meter);
    final styleOf = Int32List(_kinds.length);
    var styled = false;
    for (var f = 0; f < styleOf.length; f++) {
      styleOf[f] = styles.indexOf(_styles[rowOf[f]], MapFeatureKind.values[_kinds[f]]);
      styled = styled || styleOf[f] >= 0;
    }
    final described = _descriptions.any((text) => text != null);
    return MapFeatures(
      kinds: Uint8List.fromList(_kinds),
      featureParts: _featureParts.take(),
      partStarts: _partStarts.take(),
      coordinates: _coordinates.take(),
      fields: fields,
      values: KmlValues(
        rowOf: rowOf,
        names: _names,
        folderOf: hasFolders ? _folderOf.take() : null,
        folders: _folders,
        valueStart: _valueStart.take(),
        valueField: _valueField.take(),
        values: _values,
      ),
      styleOf: styled ? styleOf : null,
      styles: styled ? styles.styles : const [],
      descriptions: described ? [for (final row in rowOf) _descriptions[row]] : null,
      notes: [
        for (final note in MapNote.values)
          if (_notes[note] case final count?)
            (note: note, count: count, hosts: note == MapNote.networkLinks ? _hosts.toList() : const []),
      ],
    );
  }
}
