// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

import 'reader_support.dart';

MapFeatures read(String xml, {MapLimits limits = MapLimits.desktop, MapReadMeter? meter}) {
  final features = readKml('a.kml', utf8.encode(xml), limits, meter: meter);
  expectWhole(features);
  return features;
}

/// A document of [body].
String doc(String body) => '<kml xmlns="http://www.opengis.net/kml/2.2"><Document>$body</Document></kml>';

String placemark(String body) => '<Placemark>$body</Placemark>';
String point([String coordinates = '1,2']) => '<Point><coordinates>$coordinates</coordinates></Point>';
String ring(String coordinates) => '<LinearRing><coordinates>$coordinates</coordinates></LinearRing>';

/// The values of a field, feature by feature.
List<String> column(MapFeatures features, String name) {
  final field = features.fields.indexWhere((field) => field.name == name);
  return [for (var f = 0; f < features.length; f++) features.values.valueOf(f, field)];
}

Matcher get damaged => throwsA(isA<MapFileException>().having((e) => e.problem, 'problem', MapFileProblem.damaged));

void main() {
  group('shapes', () {
    test('a polygon’s rings, each closed where it is left open', () {
      final features = read(
        doc(
          placemark(
            '<Polygon><innerBoundaryIs>${ring('1,1 2,1 2,2')}${ring('3,3 4,3 4,4 3,3')}</innerBoundaryIs>'
            '<outerBoundaryIs>${ring('0,0 9,0 9,9 0,0')}</outerBoundaryIs></Polygon>',
          ),
        ),
      );
      expect(features.kindOf(0), MapFeatureKind.polygon);
      expect(features.partStarts, [0, 4, 8, 12]);
      expect(features.coordinates.sublist(0, 8), [1, 1, 2, 1, 2, 2, 1, 1]);
    });

    test('a placemark that mixes kinds is a feature for each, with the same values', () {
      final features = read(
        doc(
          placemark(
            '<name>Site</name><description>D</description><MultiGeometry>${point()}'
            '<LineString><coordinates>1,1 2,2</coordinates></LineString><MultiGeometry>${point('3,4')}</MultiGeometry></MultiGeometry>',
          ),
        ),
      );
      expect(
        [for (var f = 0; f < features.length; f++) features.kindOf(f)],
        [MapFeatureKind.point, MapFeatureKind.line],
      );
      expect(features.featureParts, [0, 2, 3]);
      expect(features.coordinates, [1, 2, 3, 4, 1, 1, 2, 2]);
      expect(column(features, 'Name'), ['Site', 'Site']);
      expect(features.descriptions, ['D', 'D']);
    });

    test('a ring of its own is a line; no shape, or one without coordinates, is none', () {
      final features = read(
        doc(placemark(ring('0,0 1,0 1,1')) + placemark('') + placemark('<Point/>') + placemark(point(' '))),
      );
      expect(features.kinds, [MapFeatureKind.line.index, 0, 0, 0]);
      expect(features.vertexCount, 4);
    });

    test('shapes elsewhere than in a placemark don’t count', () {
      // One that did would show in the placemark after it.
      final features = read(
        doc('<PhotoOverlay>${point()}</PhotoOverlay><Folder>${point()}${placemark('')}</Folder>${placemark('')}'),
      );
      expect(features.kinds, [MapFeatureKind.empty.index, MapFeatureKind.empty.index]);
    });

    test('a hole without an outline, and a point with two positions, are refused', () {
      expect(
        () => read(doc(placemark('<Polygon><innerBoundaryIs>${ring('0,0 1,0 1,1')}</innerBoundaryIs></Polygon>'))),
        damaged,
      );
      expect(() => read(doc(placemark(point('1,2 3,4')))), damaged);
    });
  });

  group('coordinates', () {
    test('as they are written', () {
      final cases = <String, List<double>>{
        '1,2': [1, 2],
        '\n\t-1.5,+2.5,30\r\n': [-1.5, 2.5],
        '1 , 2 , 3 4,5': [1, 2, 4, 5],
        '1e1,.5,-0 5.,6': [10, 0.5, 5, 6],
        '180,-90 -180,90': [180, -90, -180, 90],
      };
      for (final MapEntry(key: text, value: xy) in cases.entries) {
        final features = read(doc(placemark('<LineString><coordinates>$text</coordinates></LineString>')));
        expect(features.coordinates, xy, reason: text);
      }
    });

    test('that can’t be read refuse the file', () {
      for (final text in [
        '1', '1,', ',1', '1,,2', '1,2,', '1,2,3,4', '1,2 3', 'a,b', 'NaN,1', '1,Infinity', '1e999,1', '1,2,1e999', //
        '0x1,1', '1;2', '180.1,0', '0,-90.1', '1,2,NaN', '1${'0' * 200},2', '${' ' * 5}--1,2',
      ]) {
        expect(
          () => read(doc(placemark('<LineString><coordinates>$text</coordinates></LineString>'))),
          damaged,
          reason: text,
        );
      }
    });

    test('in any number of pieces, cut anywhere', () {
      const text = '-29.75,10.5,3 -28.25,11 ';
      for (var cut = 0; cut <= text.length; cut++) {
        final pieces = '${text.substring(0, cut)}<!-- -->${text.substring(cut)}';
        final features = read(doc(placemark('<LineString><coordinates>$pieces</coordinates></LineString>')));
        expect(features.coordinates, [-29.75, 10.5, -28.25, 11], reason: '$cut');
      }
    });

    test('a number of over 100 characters is refused, whole or in pieces', () {
      final digits = '0.${'1' * 98}';
      expect(read(doc(placemark(point('$digits,2')))).vertexCount, 1);
      expect(() => read(doc(placemark(point('${digits}1,2')))), damaged);
      expect(() => read(doc(placemark(point('$digits<!---->1,2')))), damaged);
      expect(() => read(doc(placemark(point('0<!---->$digits,2')))), damaged);
    });

    test('a height is dropped and counted, unless it is zero', () {
      final features = read(doc(placemark(point('1,2,0')) + placemark(point('1,2,5'))));
      expect(features.notes, [(note: MapNote.zValues, count: 1, names: const <String>[])]);
    });
  });

  group('names and values', () {
    test('folders, also named after what is in them, and without names', () {
      final features = read(
        doc(
          '<Folder>${placemark(point())}<Folder><name>In</name>${placemark(point())}</Folder><name> Out </name></Folder>'
          '<name>Doc</name>${placemark(point())}<Folder>${placemark(point())}</Folder>',
        ),
      );
      expect(column(features, 'Folder'), ['Doc / Out', 'Doc / Out / In', 'Doc', 'Doc']);
      expect(read(doc(placemark(point()))).fields, [(name: 'Name', type: MapFieldType.text)]);
    });

    test('Data and SchemaData, their types from a Schema that comes later', () {
      final one = placemark(
        '<ExtendedData><Data name="Name"><displayName>x</displayName><value>1</value></Data>'
        '<SchemaData schemaUrl="#s"><SimpleData name="AREA">12.5</SimpleData><SimpleData name="KIND">a</SimpleData>'
        '</SchemaData></ExtendedData>',
      );
      final two = placemark(
        '<ExtendedData><Data name="KIND"><value>first</value></Data><Data name="KIND"><value>last</value></Data>'
        '<Data name=""><value>x</value></Data></ExtendedData>',
      );
      final features = read(
        doc(
          '$one$two<Schema name="s" id="s"><SimpleField type="double" name="AREA"/><SimpleField type="int" name="KIND"/></Schema>'
          '<Schema name="t" id="s"><SimpleField type="string" name="KIND"/></Schema>',
        ),
      );
      expect(features.fields, [
        (name: 'Name', type: MapFieldType.text),
        (name: 'Name 2', type: MapFieldType.text),
        (name: 'AREA', type: MapFieldType.number),
        (name: 'KIND', type: MapFieldType.text),
        (name: 'Field 5', type: MapFieldType.text),
      ]);
      expect(column(features, 'Name 2'), ['1', '']);
      expect(column(features, 'AREA'), ['12.5', '']);
      expect(column(features, 'KIND'), ['a', 'last']);
      expect(column(features, 'Field 5'), ['', 'x']);
    });

    test('other elements’ names aren’t a placemark’s', () {
      final features = read(doc(placemark('<name>Mine</name><atom:author><atom:name>Not</atom:name></atom:author>')));
      expect(column(features, 'Name'), ['Mine']);
    });

    test('a description is plain text, escaped, in CDATA or as elements', () {
      final features = read(
        doc(
          [
            '&lt;b&gt;a&lt;/b&gt;&lt;br&gt;b &amp;amp;lt;',
            '<![CDATA[<b>a</b><br>b &amp;lt;<script>x</script>]]>',
            '<b>a</b><br/>b &amp;amp;lt;<script>x</script>',
            '  ',
          ].map((text) => placemark('<description>$text</description>')).join(),
        ),
      );
      expect(features.descriptions, ['a\nb &lt;', 'a\nb &lt;', 'a\nb &lt;', null]);
    });

    test('long text is cut, never inside a character', () {
      final features = read(doc(placemark('<name>${'x' * 9999}😀</name><description>${'y' * 20000}</description>')));
      expect(features.values.valueOf(0, 0), 'x' * 9999);
      expect(features.descriptions!.single, hasLength(MapLimits.valueLength));
    });
  });

  group('styles', () {
    MapFeatureStyle? styleOf(MapFeatures features, [int feature = 0]) => switch (features.styleOf?[feature] ?? -1) {
      -1 => null,
      final index => features.styles[index],
    };

    String line(String color) => '<LineStyle><color>$color</color></LineStyle>';
    String map(String id, String url) =>
        '<StyleMap id="$id"><Pair><key>highlight</key><styleUrl>#no</styleUrl></Pair>'
        '<Pair><key>normal</key><styleUrl>$url</styleUrl></Pair></StyleMap>';

    test('a style map, before the style it names, and one’s own over it', () {
      final features = read(
        doc(
          '${placemark('<styleUrl>#m</styleUrl><Style><LineStyle><width>4</width></LineStyle></Style>')}'
          '${placemark('<styleUrl>#m</styleUrl>')}${map('m', '#s')}'
          '<Style id="s">${line('80112233')}<PolyStyle><color>ff0000ff</color></PolyStyle></Style>',
        ),
      );
      expect(styleOf(features), (line: 0x80332211, width: 4.0, fill: 0xFFFF0000));
      expect(styleOf(features, 1), (line: 0x80332211, width: null, fill: 0xFFFF0000));
    });

    test('a pair’s own style, and a placemark’s own map', () {
      final own = '<StyleMap><Pair><key>normal</key><Style>${line('ff0000ff')}</Style></Pair></StyleMap>';
      expect(styleOf(read(doc(placemark(own)))), (line: 0xFFFF0000, width: null, fill: null));
    });

    test('of two with one id the first counts', () {
      final features = read(
        doc(
          '<Style id="s">${line('ff0000ff')}</Style><Style id="s">${line('ff00ff00')}</Style>${placemark('<styleUrl>#s</styleUrl>')}',
        ),
      );
      expect(styleOf(features)!.line, 0xFFFF0000);
    });

    test('maps that go round, a style that isn’t there, and one in another file, are no style', () {
      final maps =
          '${map('a', '#b')}${map('b', '#c')}${map('c', '#b')}${map('self', '#self')}'
          '<Style id="s">${line('ff0000ff')}</Style>';
      expect(read(doc('$maps${placemark('<styleUrl>#s</styleUrl>')}')).styleOf, [0]);
      for (final url in ['#a', '#b', '#self', '#gone', '#', '', 'https://example.invalid/a.kml#s', 'other.kml#s']) {
        expect(read(doc('$maps${placemark('<styleUrl>$url</styleUrl>')}')).styleOf, isNull, reason: url);
      }
    });

    test('an area without fill or outline is clear; a line isn’t changed by that', () {
      final style =
          '<Style>${line('ff0000ff')}<PolyStyle><color>ff0000ff</color><fill>0</fill><outline>0</outline></PolyStyle></Style>';
      final area = '<Polygon><outerBoundaryIs>${ring('0,0 1,0 1,1 0,0')}</outerBoundaryIs></Polygon>';
      final features = read(doc(placemark('$style<MultiGeometry>$area${ring('0,0 1,1')}</MultiGeometry>')));
      expect(styleOf(features), (line: 0xFFFF0000, width: null, fill: 0xFFFF0000));
      expect(styleOf(features, 1), (line: 0, width: null, fill: 0));
    });

    test('what isn’t a color or a width is left out', () {
      final features = read(
        doc(placemark('<Style><LineStyle><color>red</color><width>-1</width></LineStyle></Style>')),
      );
      expect(features.styleOf, isNull);
    });
  });

  test('what isn’t shown is counted, with the hosts of links', () {
    String link(String tag, String href) => '<NetworkLink><$tag><href>$href</href></$tag></NetworkLink>';
    final features = read(
      doc(
        '${link('Link', 'https://a.example.invalid/x.kml')}${link('Url', 'http://a.example.invalid/y')}${link('Link', 'local.kml')}'
        '<GroundOverlay><Icon><href>g.png</href></Icon></GroundOverlay><ScreenOverlay/><PhotoOverlay/><gx:Tour/><Region/>'
        '<Style id="s"><IconStyle><Icon><href>https://example.invalid/i.png</href></Icon></IconStyle></Style>'
        '${placemark('<Model/><Region/>')}${placemark('<gx:Track/>')}',
      ),
    );
    expect(
      {for (final note in features.notes) note.note: note.count},
      {
        MapNote.groundOverlays: 1,
        MapNote.otherOverlays: 2,
        MapNote.networkLinks: 3,
        MapNote.icons: 1,
        MapNote.models: 1,
        MapNote.tracks: 1,
        MapNote.tours: 1,
        MapNote.regions: 2,
      },
    );
    expect(features.notes.singleWhere((note) => note.note == MapNote.networkLinks).names,['a.example.invalid']);
  });

  group('encodings', () {
    final xml = doc(placemark('<name>café 水 😀</name>'));
    Uint8List utf16(String text, Endian endian, {bool mark = true}) {
      final units = [if (mark) 0xFEFF, ...text.codeUnits];
      final data = ByteData(2 * units.length);
      for (final (i, unit) in units.indexed) {
        data.setUint16(2 * i, unit, endian);
      }
      return data.buffer.asUint8List();
    }

    MapFeatures bytes(List<int> bytes) => readKml('a.kml', Uint8List.fromList(bytes), MapLimits.desktop);

    test('UTF-8 with and without a mark, and UTF-16 with one', () {
      const said = '<?xml version="1.0" encoding=';
      for (final given in [
        utf8.encode(xml),
        [0xEF, 0xBB, 0xBF, ...utf8.encode('$said"utf-8"?>$xml')],
        utf16(xml, Endian.little),
        utf16("$said'UTF-16'?>$xml", Endian.big),
      ]) {
        expect(column(bytes(given), 'Name'), ['café 水 😀']);
      }
    });

    test('another one, or one that isn’t what it says, is refused', () {
      String said(String encoding) => '<?xml version="1.0" encoding="$encoding"?>${doc('')}';
      expect(
        () => bytes(utf8.encode(said('windows-1252'))),
        refuses(MapFileProblem.unsupported, 'says its text is windows-1252'),
      );
      expect(() => bytes(utf8.encode(said('UTF-16'))), refuses(MapFileProblem.unsupported, 'UTF-16'));
      expect(() => bytes(utf16(said('UTF-8'), Endian.little)), refuses(MapFileProblem.unsupported, 'UTF-8'));
      expect(
        () => bytes(latin1.encode(doc(placemark('<name>é</name>')))),
        refuses(MapFileProblem.unsupported, 'isn’t UTF-8'),
      );
      expect(() => bytes(utf16(xml, Endian.little, mark: false)), refuses(MapFileProblem.unsupported, 'a.kml'));
      expect(
        () => bytes(utf16(doc(''), Endian.little, mark: false)),
        refuses(MapFileProblem.unsupported, 'without its mark'),
      );
    });

    test('half a character is refused', () {
      for (final half in ['\uD83D', '\uDE00', '\uDE00\uD83D']) {
        expect(
          () => bytes(utf16(doc(placemark('<name>$half</name>')), Endian.big)),
          refuses(MapFileProblem.damaged, 'half a character'),
        );
      }
      expect(() => bytes([...utf16(xml, Endian.big), 0]), refuses(MapFileProblem.damaged, 'middle of a character'));
    });
  });

  group('XML', () {
    test('64 deep is read, 65 is refused', () {
      // The kml, the document and the placemark are the first three.
      String deep(int depth) => doc(placemark('<a>' * (depth - 3) + '</a>' * (depth - 3)));
      expect(read(deep(64)).length, 1);
      expect(() => read(deep(65)), refuses(MapFileProblem.damaged, 'nested too deeply'));
    });

    test('an entity declaration is refused', () {
      final bomb = '<!DOCTYPE kml [<!ENTITY a "aaaa"><!ENTITY b "&a;&a;">]>${doc(placemark('<name>&b;</name>'))}';
      expect(() => read(bomb), refuses(MapFileProblem.unsupported, 'document type declaration'));
    });

    test('a tag that doesn’t match, an end that is missing, a file of something else', () {
      expect(
        () => read('<kml><Document><Placemark></Document></kml>'),
        refuses(MapFileProblem.damaged, 'a.kml has XML that can’t be read.'),
      );
      expect(() => read('<kml><Document>'), damaged);
      for (final other in ['', 'text', '<html/>', '<gpx><Placemark/></gpx>', '<NetworkLink/>', '<name>a</name>']) {
        expect(() => read(other), refuses(MapFileProblem.unsupported, 'isn’t a KML file'), reason: other);
      }
    });

    test('a document, a folder or a placemark can be the root', () {
      expect(read('<Document>${placemark(point())}</Document>').length, 1);
      expect(read('<Folder>${placemark(point())}</Folder>').length, 1);
      expect(read(placemark('<name>a</name><Style/><StyleMap/>${point()}')).length, 1);
    });
  });

  group('caps', () {
    test('features, those of a placemark that mixes kinds included', () {
      final mixed = placemark('<MultiGeometry>${point()}${ring('0,0 1,1')}</MultiGeometry>');
      expect(read(doc(mixed), limits: smallLimits(features: 2)).length, 2);
      expect(
        () => read(doc(mixed), limits: smallLimits(features: 1)),
        refuses(MapFileProblem.tooLarge, 'has more than 1 features'),
      );
      final many = placemark('') * (MapLimits.desktop.features + 1);
      expect(
        () => read(doc(many)),
        refuses(MapFileProblem.tooLarge, 'a.kml has more than 200,000 features. A layer holds 200,000.'),
      );
      // Reading stops there: the damage in the placemark over the cap isn't met.
      expect(
        () => read(doc(placemark('') + placemark(point('x'))), limits: smallLimits(features: 1)),
        refuses(MapFileProblem.tooLarge, 'has more than 1 features'),
      );
    });

    test('vertices, those that close a ring included, and reading stops there', () {
      expect(read(doc(placemark(ring('0,0 1,0 1,1'))), limits: smallLimits(vertices: 4)).vertexCount, 4);
      expect(
        () => read(doc(placemark(ring('0,0 1,0 1,1'))), limits: smallLimits(vertices: 3)),
        refuses(MapFileProblem.tooLarge, 'more than 3 points'),
      );
      // The coordinate that can't be read comes after the cap.
      expect(
        () => read(doc(placemark(ring('0,0 1,0 1,1 2,2 x'))), limits: smallLimits(vertices: 2)),
        refuses(MapFileProblem.tooLarge, 'more than 2 points'),
      );
    });

    test('fields', () {
      String data(int count) => doc(
        placemark('<ExtendedData>${[for (var i = 0; i < count; i++) '<Data name="f$i"/>'].join()}</ExtendedData>'),
      );
      expect(read(data(253)).fields, hasLength(254));
      expect(() => read(data(254)), refuses(MapFileProblem.tooLarge, 'more than 255 fields'));
    });

    test('the length', () {
      expect(() => read(doc(''), limits: smallLimits(bytes: 20)), refuses(MapFileProblem.tooLarge, 'a.kml is 1 KB'));
    });
  });

  test('the work grows with the file, not faster', () {
    final builders = <String, String Function(int)>{
      'one long line': (n) => doc(placemark('<LineString><coordinates>${'1,2 ' * n}</coordinates></LineString>')),
      'coordinates in pieces': (n) =>
          doc(placemark('<LineString><coordinates>${'1<!---->,2 ' * n}</coordinates></LineString>')),
      'a chain of style maps': (n) => doc(
        [
          for (var i = 0; i < n; i++) ...[
            '<StyleMap id="s$i"><Pair><key>normal</key><styleUrl>#s${i + 1}</styleUrl></Pair></StyleMap>',
            placemark('<styleUrl>#s$i</styleUrl>'),
          ],
        ].join(),
      ),
      'open tags in a description': (n) => doc(placemark('<description>${'&lt;a "&gt;" ' * n}</description>')),
    };
    for (final MapEntry(key: name, value: build) in builders.entries) {
      int steps(int count) {
        final meter = MapReadMeter();
        read(build(count), meter: meter);
        return meter.steps;
      }

      expect(steps(2000), lessThan(2.2 * steps(1000)), reason: name);
    }
  });

  test('the result crosses from an isolate', () async {
    final kml = fixture('survey.kml');
    final there = await Isolate.run(() => readKml('a.kml', kml, MapLimits.desktop));
    expect(describe(there), describe(readKml('a.kml', kml, MapLimits.desktop)));
  });

  group('KMZ', () {
    final here = utf8.encode(doc(placemark('<name>here</name>'))),
        not = utf8.encode(doc(placemark('<name>not</name>')));
    MapFeatures kmz(List<(String, List<int>)> entries, {MapLimits limits = MapLimits.desktop}) =>
        readKmz('a.kmz', buildZip(entries), limits);

    test('doc.kml, else the first .kml at the top', () {
      expect(column(kmz([('a.kml', not), ('files/b.kml', not), ('Doc.KML', here)]), 'Name'), ['here']);
      expect(column(kmz([('files/doc.kml', not), ('b.kml', here), ('a.kml', not)]), 'Name'), ['here']);
    });

    test('a name that leaves the zip is never the one', () {
      for (final name in [
        '../doc.kml',
        '/doc.kml',
        r'..\doc.kml',
        'C:doc.kml',
        '__MACOSX/doc.kml',
        '._doc.kml',
        'doc.txt',
      ]) {
        expect(
          () => kmz([(name, not)]),
          refuses(MapFileProblem.unsupported, 'no .kml file at its top level'),
          reason: name,
        );
      }
    });

    test('two of the same name are refused, unless they aren’t read', () {
      expect(
        () => kmz([('doc.kml', here), ('doc.kml', not)]),
        refuses(MapFileProblem.damaged, 'two files named doc.kml'),
      );
      expect(
        kmz([
          ('doc.kml', here),
          ('a.png', [1]),
          ('a.png', [2]),
        ]).length,
        1,
      );
    });

    test('a bomb stops at the cap, whether it states its size or not', () {
      final bomb = Uint8List(1 << 22);
      expect(() => kmz([('doc.kml', bomb)], limits: smallLimits()), refuses(MapFileProblem.tooLarge, 'a.kmz is 4 MB'));
      final lying = buildZip([('doc.kml', bomb)], claimed: 1000);
      expect(() => readKmz('a.kmz', lying, smallLimits()), refuses(MapFileProblem.damaged, 'a.kmz can’t be read'));
      final most = buildZip([('doc.kml', bomb)], claimed: 1 << 20);
      expect(() => readKmz('a.kmz', most, smallLimits()), throwsA(isA<MapFileException>()));
    });

    test('what isn’t a zip, or is too long, is refused', () {
      expect(
        () => readKmz('a.kmz', utf8.encode(doc('')), MapLimits.desktop),
        refuses(MapFileProblem.damaged, 'a.kmz can’t be read.'),
      );
      expect(
        () => kmz([('doc.kml', here)], limits: smallLimits(zipBytes: 50)),
        refuses(MapFileProblem.tooLarge, 'a.kmz'),
      );
      final many = [for (var i = 0; i <= MapLimits.zipEntries; i++) ('$i', const <int>[])];
      expect(() => kmz(many), refuses(MapFileProblem.tooLarge, 'too many parts'));
    });
  });
}
