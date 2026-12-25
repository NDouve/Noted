// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

import 'model_files.dart';

final String _model = modelXml(resources: objectXml(1, meshXml(box(1, 1, 1))), build: item(1));

/// A model whose build item is in the part at [path].
String _refersTo(String path) => modelXml(build: item(1, path: path));

ModelMesh _read(Uint8List bytes, [ModelLimits limits = ModelLimits.desktop]) => readThreeMf(bytes, limits);

Uint8List _utf16(String text, Endian endian) {
  final data = ByteData(2 * text.length + 2)..setUint16(0, 0xFEFF, endian);
  for (var i = 0; i < text.length; i++) {
    data.setUint16(2 * i + 2, text.codeUnitAt(i), endian);
  }
  return data.buffer.asUint8List();
}

void main() {
  test('the start part is what the relationships name, else the usual one', () {
    expect(_read(threeMf(_model, start: 'Other/a.model')).triangleCount, 12);
    // Relative to the root, without a slash.
    expect(_read(threeMf(_model, start: 'a.model', rels: relationships('a.model'))).triangleCount, 12);
    // Relationships to something else, and none.
    final thumbnail = relationships('/a.png', type: 'http://schemas.openxmlformats.org/package/2006/x');
    expect(_read(threeMf(_model, rels: thumbnail)).triangleCount, 12);
    expect(_read(buildZip([('3D/3dmodel.model', bytesOf(_model))])).triangleCount, 12);
    // One of another namespace isn't one.
    final foreign = relationships('/no.model').replaceAll('<Relationship ', '<v:Relationship xmlns:v="urn:v" ');
    expect(_read(threeMf(_model, rels: foreign)).triangleCount, 12);
    expect(() => _read(buildZip([('a.txt', bytesOf('a'))])), refuses('has no model in it'));
    expect(() => _read(threeMf(_model, rels: relationships('/no.model'))), refuses('has no part “no.model”'));
    expect(() => _read(threeMf(_model, rels: relationships('http://a.example/3D/3dmodel.model'))), refuses('isn’t a'));
    expect(
      () => _read(threeMf(_model, rels: relationships('/3D/3dmodel.model', more: ' TargetMode="External"'))),
      refuses('isn’t a part of it'),
    );
  });

  test('parts are found without regard to capitals, if only one is meant', () {
    Uint8List zip(Map<String, String> more, String path) => threeMf(_refersTo(path), more: more);
    expect(_read(zip({'3D/A.Model': _model}, '/3d/a.model')).triangleCount, 12);
    // The very same comes first.
    final two = {'3D/A.model': _model, '3D/a.model': modelXml(resources: objectXml(1, meshXml(box(2, 2, 2))))};
    expect(sizeOf(_read(zip(two, '/3D/a.model'))), [2, 2, 2]);
    expect(sizeOf(_read(zip(two, '/3D/A.model'))), [1, 1, 1]);
    expect(() => _read(zip(two, '/3d/a.model')), refuses('has no part “3d/a.model”'));
  });

  test('a part that is there twice is refused when it is read', () {
    final twice = [('3D/3dmodel.model', bytesOf(_model)), ('a.txt', bytesOf('a')), ('a.txt', bytesOf('b'))];
    expect(_read(buildZip(twice)).triangleCount, 12);
    expect(() => _read(buildZip([...twice, twice.first])), refuses('has the part “3D/3dmodel.model” twice'));
  });

  test('a path names a part of the package and nothing else', () {
    final more = {'a.model': _model, '3D/b c.model': _model, 'ü.model': _model};
    expect(_read(threeMf(_refersTo('/3D/b c.model'), more: more)).triangleCount, 12);
    expect(_read(threeMf(_refersTo('/ü.model'), more: more)).triangleCount, 12);
    for (final path in [
      ...['a.model', '', '/', '//a.model', '/a.model/', '/./a.model', '/../a.model', '/3D/../a.model', '../a.model'],
      ...['/%2e%2e/a.model', '/3D/%2E%2E/a.model', '/a%2Emodel', r'/3D\..\a.model', r'\a.model', r'/3D\a.model'],
      ...['file:///a.model', 'http://a.example/a.model', '/C:/a.model', 'C:/a.model', '/a.model?x', '/a.model#x'],
      ...['/a&#9;.model', '/${'a' * 1001}'],
    ]) {
      // All of them, as they are, are also names of entries in the zip.
      final names = {...more, path: _model, if (path.length > 1) path.substring(1): _model};
      expect(() => _read(threeMf(_refersTo(path), more: names)), refuses('which isn’t a part of it'), reason: path);
    }
    expect(() => _read(threeMf(_refersTo('/no.model'))), refuses('has no part “no.model”, which it refers to'));
    // The refusal can't turn the line it is in.
    expect(() => _read(threeMf(_refersTo('/a\u202Eb.model'))), refuses('has no part “a b.model”'));
  });

  test('encrypted: an entry, the key store, however it is written', () {
    final entries = [('3D/3dmodel.model', bytesOf(_model)), ('3D/other.model', bytesOf('?'))];
    for (final mark in [0x801, 0x841]) {
      // Also one that isn't used: what it is can't be known.
      for (final (name, _) in entries) {
        expect(() => _read(buildZip(entries, encrypted: {name}, mark: mark)), refuses('is encrypted'));
      }
    }
    for (final name in ['Secure/keystore.xml', 'secure/KeyStore.xml']) {
      expect(() => _read(buildZip([...entries, (name, bytesOf('<a/>'))])), refuses('is encrypted'));
    }
  });

  test('text is UTF-8, or UTF-16 with its mark', () {
    final model = modelXml(
      resources: objectXml(1, meshXml(box(1, 1, 1)), name: 'Dübel 😀'),
      build: item(1),
    );
    Uint8List zip(List<int> bytes) => buildZip([('3D/3dmodel.model', bytes)]);
    for (final bytes in [
      utf8.encode(model),
      utf8.encode('\uFEFF$model'),
      _utf16(model, Endian.little),
      _utf16(model, Endian.big),
    ]) {
      expect(namesOf(_read(zip(bytes))), ['Dübel 😀']);
    }
    expect(() => _read(zip([...bytesOf(model), 0xFF])), refuses('has text that can’t be read'));
    expect(() => _read(zip([..._utf16(model, Endian.little), 0])), refuses('has text that can’t be read'));
  });

  group('caps', () {
    test('the file, before anything of it is read', () {
      final bytes = threeMf(_model);
      expect(_read(bytes, smallLimits(threeMfBytes: bytes.length)).triangleCount, 12);
      expect(() => _read(bytes, smallLimits(threeMfBytes: bytes.length - 1)), refuses('The most this device reads'));
      expect(() => _read(Uint8List(200), smallLimits(threeMfBytes: 199)), refuses('The most this device reads'));
    });

    test('one part, and all that are read together', () {
      final length = bytesOf(_model).length, rels = bytesOf(relationships('/3D/3dmodel.model')).length;
      final one = threeMf(_model);
      expect(_read(one, smallLimits(partBytes: length)).triangleCount, 12);
      expect(() => _read(one, smallLimits(partBytes: length - 1)), refuses('is too large'));
      expect(_read(one, smallLimits(unpackedBytes: length + rels)).triangleCount, 12);
      expect(() => _read(one, smallLimits(unpackedBytes: length + rels - 1)), refuses('is too large'));
    });

    test('a zip bomb stops at the cap, whatever its headers say', () {
      final bomb = bytesOf('<model>${' ' * (1 << 22)}');
      final entries = [('3D/3dmodel.model', bomb)];
      expect(() => _read(buildZip(entries), smallLimits(partBytes: 1 << 20)), refuses('is too large'));
      expect(() => _read(buildZip(entries, claimed: 100), smallLimits(partBytes: 1 << 20)), refuses('can’t be read'));
    });

    test('parts of the zip', () {
      Uint8List zip(int count) => buildZip([
        ('3D/3dmodel.model', bytesOf(_model)),
        for (var i = 1; i < count; i++) ('$i', const []),
      ], deflate: false);
      expect(_read(zip(ModelLimits.zipParts)).triangleCount, 12);
      expect(() => _read(zip(ModelLimits.zipParts + 1)), refuses('has too many parts'));
    });
  });

  test('a zip as miniz writes it is read, in both of its forms', () {
    final entries = [
      ('[Content_Types].xml', bytesOf('<Types/>')),
      ('_rels/.rels', bytesOf(relationships('/3D/3dmodel.model'))),
      ('3D/3dmodel.model', bytesOf(_model)),
      ('Metadata/Slic3r_PE_model.config', bytesOf(prusaSettings(1, 'Hook', [(0, 11, 'Hook', 'ModelPart')]))),
    ];
    for (final zip64 in [false, true]) {
      final mesh = _read(minizZip(entries, zip64: zip64));
      expect([mesh.triangleCount, ...sizeOf(mesh), ...namesOf(mesh)], [12, 1, 1, 1, 'Hook']);
    }
    // The cap on parts holds in the longer form too.
    final many = [...entries, for (var i = 0; i < ModelLimits.zipParts; i++) ('$i', const <int>[])];
    expect(() => _read(minizZip(many, zip64: true)), refuses('has too many parts'));
  });

  test('what isn’t a zip is refused', () {
    expect(() => _read(Uint8List(0)), refuses('can’t be read'));
    expect(() => _read(binaryStl(box(1, 1, 1))), refuses('can’t be read'));
    final whole = threeMf(_model);
    expect(() => _read(Uint8List.sublistView(whole, 0, whole.length - 30)), refuses('can’t be read'));
  });
}
