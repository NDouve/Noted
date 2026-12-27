// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/foreign_files.dart' show ImportException;

import 'decimal_number.dart';
import 'model_limits.dart';
import 'model_mesh.dart';
import 'model_read_meter.dart';
import 'model_words.dart';
import 'vertex_joiner.dart';

/// The header and the count of a binary STL, and one of its triangles.
const int _head = 84;
const int _record = 50;

/// Reads a binary or text STL. Throws an [ImportException] for a file it
/// refuses.
ModelMesh readStl(Uint8List bytes, ModelLimits limits, {ModelReadMeter? meter}) {
  checkFileLength(bytes.length, limits.stlBytes);
  if (bytes.isEmpty) throw const ImportException('is empty');
  if (_isText(bytes)) return _TextStl(bytes, limits, meter).read();
  if (stlHeadRefusal(bytes, bytes.length, limits) case final refusal?) throw refusal;
  return _readBinary(bytes, ByteData.sublistView(bytes).getUint32(80, Endian.little), limits, meter);
}

/// What the first bytes of an STL ([head], 84 of them or all) and its [length]
/// already tell against it, or null. A text file's head tells nothing.
ImportException? stlHeadRefusal(Uint8List head, int length, ModelLimits limits) {
  if (length == 0) return const ImportException('is empty');
  // Too much white space to see how the file begins.
  if (head.length < length && String.fromCharCodes(head).trimLeft().length < 'solid '.length) return null;
  if (_isText(head)) return null;
  if (length < _head) return const ImportException('isn’t an STL file');
  if (head.length < _head) return null;
  final count = ByteData.sublistView(head).getUint32(80, Endian.little);
  if (_head + _record * count > length) return const ImportException('is cut off');
  if (count > limits.triangles) return tooManyTriangles(count, limits.triangles);
  return null;
}

/// Whether the file is text: it begins with "solid", as a binary one can too,
/// but has no zero in its first 84 bytes. A binary file always has one there: a
/// count without any is of 16,843,009 triangles or more, and such a file is
/// longer than any cap.
bool _isText(Uint8List bytes) {
  final tokens = _Tokens(bytes, null);
  if (!tokens.next() || !tokens.isWord('solid')) return false;
  for (var i = 0; i < bytes.length && i < _head; i++) {
    if (bytes[i] == 0) return false;
  }
  return true;
}

ModelMesh _readBinary(Uint8List bytes, int count, ModelLimits limits, ModelReadMeter? meter) {
  final data = ByteData.sublistView(bytes);
  final mesh = VertexJoiner(limits, meter);
  final triangle = mesh.triangle;
  for (var i = 0; i < count; i++) {
    // The first twelve bytes are the normal, which isn't used.
    final at = _head + _record * i + 12;
    for (var j = 0; j < 9; j++) {
      final value = data.getFloat32(at + 4 * j, Endian.little);
      if (!value.isFinite) throw const ImportException('has a number that can’t be read');
      triangle[j] = value;
    }
    mesh.addTriangle();
  }
  if (!mesh.endPart('0', '')) throw const ImportException('has no triangles');
  return mesh.finish(ModelFormat.stl, null, {if (_head + _record * count < bytes.length) ModelNote.trailing});
}

final class _TextStl {
  _TextStl(Uint8List bytes, this._limits, ModelReadMeter? meter)
    : _tokens = _Tokens(bytes, meter),
      _mesh = VertexJoiner(_limits, meter);

  final ModelLimits _limits;
  final _Tokens _tokens;
  final VertexJoiner _mesh;
  int _triangles = 0;

  ModelMesh read() {
    final notes = <String>{};
    for (var solid = 0; _tokens.next(); solid++) {
      if (!_tokens.isWord('solid')) throw const ImportException('has text after its last solid');
      final name = _tokens.solidName();
      while (true) {
        _need();
        if (_tokens.isWord('endsolid')) break;
        _facet();
      }
      _tokens.skipEndName();
      if (!_mesh.endPart('$solid', name)) notes.add(ModelNote.empty);
    }
    if (_mesh.partCount == 0) throw const ImportException('has no triangles');
    return _mesh.finish(ModelFormat.stl, null, notes);
  }

  /// Reads a facet, whose first word is the token.
  void _facet() {
    _word('facet');
    if (_triangles == _limits.triangles) throw tooManyTriangles(null, _limits.triangles);
    _triangles++;
    _next('normal');
    // The normal isn't used, and programs write "nan" there for a triangle
    // without an area.
    for (var i = 0; i < 3; i++) {
      _need();
    }
    _next('outer');
    _next('loop');
    for (var corner = 0; corner < 3; corner++) {
      _need();
      if (_tokens.isWord('endloop')) throw const ImportException('has a triangle without three corners');
      _word('vertex');
      for (var axis = 0; axis < 3; axis++) {
        _need();
        final value = _tokens.number();
        if (value == null) throw const ImportException('has a number that can’t be read');
        _mesh.triangle[3 * corner + axis] = value;
      }
    }
    _need();
    if (_tokens.isWord('vertex')) throw const ImportException('has a triangle with more than three corners');
    _word('endloop');
    _next('endfacet');
    _mesh.addTriangle();
  }

  void _need() {
    if (!_tokens.next()) throw const ImportException('is cut off');
  }

  void _next(String word) {
    _need();
    _word(word);
  }

  void _word(String word) {
    if (_tokens.isWord(word)) return;
    throw ImportException(_tokens.atEnd ? 'is cut off' : 'has text that isn’t part of an STL');
  }
}

/// The words of a text, one at a time, as places in its bytes.
final class _Tokens {
  _Tokens(this._bytes, this._meter)
    : _to = _bytes.length >= 3 && _bytes[0] == 0xEF && _bytes[1] == 0xBB && _bytes[2] == 0xBF ? 3 : 0;

  final Uint8List _bytes;
  final ModelReadMeter? _meter;
  int _from = 0;
  int _to;

  /// Whether the token goes up to the end of the file.
  bool get atEnd => _to == _bytes.length;

  /// Goes to the next token; false when there is none.
  bool next() {
    _meter?.steps++;
    var i = _to;
    while (i < _bytes.length && _isSpace(_bytes[i])) {
      i++;
    }
    _from = i;
    while (i < _bytes.length && !_isSpace(_bytes[i])) {
      i++;
    }
    _to = i;
    return _from < _to;
  }

  /// Whether the token is [word], in capitals or not.
  bool isWord(String word) {
    if (_to - _from != word.length) return false;
    for (var i = 0; i < word.length; i++) {
      if (_bytes[_from + i] | 0x20 != word.codeUnitAt(i)) return false;
    }
    return true;
  }

  double? number() => parseDecimal(_bytes, _from, _to);

  /// The rest of the line after `solid`. In a file that is one long line it
  /// ends where the solid's content begins.
  String solidName() {
    final from = _to;
    var to = from;
    while (_nextOnLine() && !isWord('endsolid')) {
      final word = _from, end = _to;
      if (isWord('facet') && _nextOnLine() && isWord('normal')) {
        _from = word;
        break;
      }
      _to = to = end;
    }
    // Whatever stopped it is read again.
    if (_from < _to) _to = _from;
    // A character takes at most four bytes, and spaces before it don't count.
    var start = from;
    while (start < to && _isSpace(_bytes[start])) {
      start++;
    }
    const most = 4 * 20 * ModelLimits.nameLength;
    return shownPartName(
      utf8.decode(Uint8List.sublistView(_bytes, start, to - start > most ? start + most : to), allowMalformed: true),
    );
  }

  /// Goes past the name after `endsolid`: the rest of the line, unless another
  /// solid with facets begins on it.
  void skipEndName() {
    int? solid;
    while (_nextOnLine()) {
      if (isWord('solid')) solid = _from;
      if (solid == null || !isWord('facet')) continue;
      final end = _to;
      if (_nextOnLine() && isWord('normal')) {
        _to = solid;
        return;
      }
      _to = end;
    }
  }

  /// Goes to the next token if it is on this line. If not, there is no token,
  /// and [next] goes on from here.
  bool _nextOnLine() {
    var i = _to;
    while (i < _bytes.length && _bytes[i] != 0x0A && _bytes[i] != 0x0D && _isSpace(_bytes[i])) {
      i++;
    }
    if (i == _bytes.length || _isSpace(_bytes[i])) {
      _from = _to = i;
      return false;
    }
    return next();
  }
}

bool _isSpace(int c) => c == 0x20 || (c >= 0x09 && c <= 0x0D);
