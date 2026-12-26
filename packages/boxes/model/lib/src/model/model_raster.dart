// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'model_camera.dart';
import 'model_geometry.dart';
import 'model_mesh.dart';

/// A mesh with the edges that are drawn as lines, ready for [ModelRaster].
final class ModelShape {
  factory ModelShape(ModelMesh mesh, SharpEdges edges) {
    final bounds = boundsOf(mesh);
    final ranges = <_PartRange>[];
    var edge = 0;
    for (final (i, part) in mesh.parts.indexed) {
      var low = mesh.vertexCount, high = 0;
      final end = 3 * (part.firstTriangle + part.triangles);
      for (var corner = 3 * part.firstTriangle; corner < end; corner++) {
        final vertex = mesh.corners[corner];
        if (vertex < low) low = vertex;
        if (vertex >= high) high = vertex + 1;
      }
      final firstEdge = edge;
      for (; edge < edges.length && edges.parts[edge] == i; edge++) {
        for (var end = 2 * edge; end < 2 * edge + 2; end++) {
          low = math.min(low, edges.ends[end]);
          high = math.max(high, edges.ends[end] + 1);
        }
      }
      ranges.add((part: part, firstVertex: low, endVertex: high, firstEdge: firstEdge, endEdge: edge));
    }
    assert(edge == edges.length, 'the edges of a part follow each other, in the order of the parts');
    return ModelShape._(mesh, edges, bounds, ranges);
  }

  ModelShape._(this.mesh, this.edges, this._bounds, this._parts);

  final ModelMesh mesh;
  final SharpEdges edges;
  final ModelBounds? _bounds;
  final List<_PartRange> _parts;

  /// Whether the vertices of each part come after those of the part before. They
  /// don't where parts are volumes of one mesh.
  bool get hasVerticesByPart {
    var end = 0;
    for (final part in _parts) {
      if (part.firstVertex < end) return false;
      end = part.endVertex;
    }
    return true;
  }

  /// The vertices of [parts], each once.
  static List<(int, int)> _verticesOf(List<_PartRange> parts) {
    final out = <(int, int)>[];
    final sorted = parts.toList()..sort((a, b) => a.firstVertex.compareTo(b.firstVertex));
    for (final part in sorted) {
      if (out.isNotEmpty && part.firstVertex <= out.last.$2) {
        final (first, end) = out.removeLast();
        out.add((first, math.max(end, part.endVertex)));
      } else {
        out.add((part.firstVertex, part.endVertex));
      }
    }
    return out;
  }

  int get bytes => mesh.bytes + edges.ends.lengthInBytes + edges.parts.lengthInBytes;
}

typedef _PartRange = ({ModelPart part, int firstVertex, int endVertex, int firstEdge, int endEdge});

enum _Step { vertices, triangles, edges }

/// Draws models without perspective, on the processor: each pixel has the
/// nearest surface at its middle, in one shade for each triangle, and sharp
/// edges are lines over it. It keeps its buffers from one drawing to the next.
///
/// A picture is one byte for each pixel, an index into [palette].
final class ModelRaster {
  /// The index of a pixel with nothing on it, of the darkest and the lightest
  /// surface, and of an edge.
  static const int nothing = 0;
  static const int darkest = 1;
  static const int lightest = darkest + _lightGray - _darkGray;
  static const int edge = lightest + 1;

  /// The grays of surfaces, which read on white and on a dark page.
  static const int _darkGray = 92;
  static const int _lightGray = 200;

  /// Red, green, blue and alpha of each index.
  static final Uint8List palette = Uint8List.fromList([
    ...const [0, 0, 0, 0],
    for (var gray = _darkGray; gray <= _lightGray; gray++) ...[gray, gray, gray, 255],
    ...const [42, 45, 50, 255],
  ]);

  /// The palette as the pixels of a picture lie in memory.
  static final Uint32List _colors = Uint32List.sublistView(palette);

  /// The longest side of a picture, in pixels.
  static const int mostSide = 8192;

  /// The most work for one drawing, as [pixelsTested] counts it. A model whose
  /// triangles cover each other this often is drawn as far as that goes.
  static const int mostWork = 1000000000;

  /// The most work for the saved picture and for a picture made for a file,
  /// which have all of the model or aren't made: about 5 and 60 seconds on a
  /// desktop. Seen from above, a stack of 100 plates at 4,096 pixels takes
  /// under a tenth of [exportWork].
  static const int pictureWork = 1500000000;
  static const int exportWork = 20000000000;

  int _width = 0;
  int _height = 0;
  Float32List _depth = Float32List(0);
  Uint8List _shades = Uint8List(0);

  /// For each vertex its place in steps of 1/256 pixel, and its depth.
  Int32List _places = Int32List(0);
  Float32List _depths = Float32List(0);

  int get width => _width;
  int get height => _height;

  /// The picture, row by row from the top. The next drawing replaces it.
  Uint8List get shades => Uint8List.sublistView(_shades, 0, _width * _height);

  int get bytes => _depth.lengthInBytes + _shades.lengthInBytes + _places.lengthInBytes + _depths.lengthInBytes;

  /// The triangles of the last drawing that reached a pixel's middle with
  /// their surrounding rectangle, and the pixels looked at for them. A row
  /// counts as [_rowWork] pixels.
  int trianglesSetUp = 0;
  int pixelsTested = 0;

  /// Whether the last drawing has all of the model: see [mostWork].
  bool isComplete = true;

  /// The steps in a pixel, and to its middle.
  static const int _steps = 256;
  static const int _middle = 128;

  /// Triangles are cut to this many pixels from the picture's corner. A product
  /// of two distances in steps is then below 2^51 and exact, in JavaScript's
  /// numbers too.
  static const double _reach = 65536;

  /// Marks a vertex beyond that, or without a finite place.
  static const int _beyond = -0x80000000;

  static const int _rowWork = 8;

  /// How far a line may be behind a surface and still be seen, in pixels.
  static const double _lineBias = 1;

  /// What one [step] does at most: so much work, and so many vertices,
  /// triangles and edges. Together a few hundredths of a second.
  static const int stepWork = 8000000;
  static const int stepItems = 65536;

  /// Draws [shape] without the parts whose keys are in [hidden], in a picture
  /// of [width] by [height] pixels that covers the camera's view.
  void draw(
    ModelShape shape,
    ModelCamera camera,
    int width,
    int height, {
    Set<String> hidden = const {},
    bool edges = true,
    int mostWork = ModelRaster.mostWork,
  }) {
    start(shape, camera, width, height, hidden: hidden, edges: edges, mostWork: mostWork);
    while (!step()) {}
  }

  /// Begins what [draw] does. [step] does the rest, and may be left off at any
  /// time for another drawing.
  void start(
    ModelShape shape,
    ModelCamera camera,
    int width,
    int height, {
    Set<String> hidden = const {},
    bool edges = true,
    int mostWork = ModelRaster.mostWork,
  }) {
    RangeError.checkValueInInterval(width, 1, mostSide, 'width');
    RangeError.checkValueInInterval(height, 1, mostSide, 'height');
    _clearPicture(width, height);
    _spans.clear();
    _span = 0;
    final bounds = shape._bounds;
    // Also false for what isn't a number.
    if (bounds == null || !(camera.width > 0 && camera.height > 0)) return;
    final view = _View(camera, bounds, width, height);
    _mesh = shape.mesh;
    _view = view;
    _workLeft = mostWork;
    if (_depths.length < shape.mesh.vertexCount) {
      _places = Int32List(2 * shape.mesh.vertexCount);
      _depths = Float32List(shape.mesh.vertexCount);
    }
    final shown = [
      for (final part in shape._parts)
        if (!hidden.contains(part.part.key)) part,
    ];
    _edges = shape.edges;
    // Parts can share vertices, so these come before all triangles.
    for (final (from, end) in ModelShape._verticesOf(shown)) {
      _spans.add((_Step.vertices, from, end));
    }
    for (final (part: ModelPart(:firstTriangle, :triangles), firstVertex: _, endVertex: _, firstEdge: _, endEdge: _)
        in shown) {
      _spans.add((_Step.triangles, firstTriangle, firstTriangle + triangles));
    }
    if (edges) {
      for (final part in shown) {
        _spans.add((_Step.edges, part.firstEdge, part.endEdge));
      }
    }
    if (_spans.isNotEmpty) _at = _spans.first.$2;
  }

  /// Draws on, and says whether that was the last of it.
  bool step() {
    _pauseAt = _workLeft - stepWork;
    var items = stepItems;
    while (_span < _spans.length) {
      final (what, _, end) = _spans[_span];
      final to = math.min(end, _at + items), before = _at;
      _at = switch (what) {
        _Step.vertices => _placeVertices(_at, to),
        _Step.triangles => _drawTriangles(_at, to),
        _Step.edges => _drawEdges(_edges, _at, to),
      };
      items -= _at - before;
      if (_at == end) {
        _span++;
        if (_span < _spans.length) _at = _spans[_span].$2;
      } else if (!isComplete) {
        // Stopped at its cap.
        _span = _spans.length;
      } else {
        break;
      }
    }
    return _span == _spans.length;
  }

  /// Lets go of all buffers.
  void clear() {
    _width = _height = 0;
    _depth = Float32List(0);
    _shades = Uint8List(0);
    _places = Int32List(0);
    _depths = Float32List(0);
  }

  /// Writes the picture's red, green, blue and alpha to [out], four bytes for
  /// each pixel. Every pixel is opaque or has nothing.
  void writeRgba(Uint32List out) {
    final shades = _shades, colors = _colors, count = _width * _height;
    for (var i = 0; i < count; i++) {
      out[i] = colors[shades[i]];
    }
  }

  late ModelMesh _mesh;
  late _View _view;
  late SharpEdges _edges;
  int _workLeft = 0;

  /// Where [step] ends, as [_workLeft].
  int _pauseAt = 0;

  /// What there is to do, in order; [_at] is the next of the span at [_span].
  final List<(_Step, int, int)> _spans = [];
  int _span = 0;
  int _at = 0;

  void _clearPicture(int width, int height) {
    _width = width;
    _height = height;
    final count = width * height;
    if (_shades.length < count) {
      _depth = Float32List(count);
      _shades = Uint8List(count);
    }
    _depth.fillRange(0, count, double.negativeInfinity);
    _shades.fillRange(0, count, nothing);
    trianglesSetUp = 0;
    pixelsTested = 0;
    isComplete = true;
  }

  // Each of these gives the item it got to.

  int _placeVertices(int from, int end) {
    final p = _mesh.positions, places = _places, depths = _depths, v = _view;
    final centerX = v.centerX, centerY = v.centerY, centerZ = v.centerZ;
    final rightX = v.rightX, rightY = v.rightY, rightZ = v.rightZ;
    final downX = v.downX, downY = v.downY, downZ = v.downZ;
    final nearX = v.nearX, nearY = v.nearY, nearZ = v.nearZ;
    final middleX = v.middleX, middleY = v.middleY;
    for (var i = from; i < end; i++) {
      final x = p[3 * i] - centerX, y = p[3 * i + 1] - centerY, z = p[3 * i + 2] - centerZ;
      final right = middleX + x * rightX + y * rightY + z * rightZ;
      final down = middleY + x * downX + y * downY + z * downZ;
      depths[i] = x * nearX + y * nearY + z * nearZ;
      // Also false for what isn't a number.
      if (right > -_reach && right < _reach && down > -_reach && down < _reach) {
        places[2 * i] = _toSteps(right);
        places[2 * i + 1] = _toSteps(down);
      } else {
        places[2 * i] = _beyond;
      }
    }
    return end;
  }

  int _drawTriangles(int from, int end) {
    final corners = _mesh.corners, places = _places, depths = _depths;
    final lastX = _steps * _width - _middle, lastY = _steps * _height - _middle;
    for (var triangle = from; triangle < end; triangle++) {
      final a = corners[3 * triangle], b = corners[3 * triangle + 1], c = corners[3 * triangle + 2];
      final ax = places[2 * a], bx = places[2 * b], cx = places[2 * c];
      if (ax == _beyond || bx == _beyond || cx == _beyond) {
        if (_workLeft <= _pauseAt) return triangle;
        _drawCut(triangle);
        continue;
      }
      final ay = places[2 * a + 1], by = places[2 * b + 1], cy = places[2 * c + 1];
      // Most triangles of a large model are between the middles of pixels.
      var low = ax < bx ? ax : bx, high = ax < bx ? bx : ax;
      if (cx < low) low = cx;
      if (cx > high) high = cx;
      if (low > lastX || high < _middle || _firstPixel(low) > _lastPixel(high)) continue;
      low = ay < by ? ay : by;
      high = ay < by ? by : ay;
      if (cy < low) low = cy;
      if (cy > high) high = cy;
      if (low > lastY || high < _middle || _firstPixel(low) > _lastPixel(high)) continue;
      if (_workLeft <= 0) {
        isComplete = false;
        return triangle;
      }
      if (_workLeft <= _pauseAt) return triangle;
      _fill(triangle, ax, ay, depths[a], bx, by, depths[b], cx, cy, depths[c]);
    }
    return end;
  }

  /// Fills the pixels whose middle is in a triangle, which has its corners in
  /// steps. A middle on an edge belongs to the triangle on one side of it, so
  /// neighbors leave no pixel out and share none.
  void _fill(int triangle, int ax, int ay, double az, int bx, int by, double bz, int cx, int cy, double cz) {
    var area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
    if (area == 0) return;
    if (area < 0) {
      // The other way round.
      area = -area;
      final x = bx, y = by, z = bz;
      bx = cx;
      by = cy;
      bz = cz;
      cx = x;
      cy = y;
      cz = z;
    }
    final width = _width, height = _height;
    var minX = ax < bx ? ax : bx, maxX = ax < bx ? bx : ax;
    if (cx < minX) minX = cx;
    if (cx > maxX) maxX = cx;
    var minY = ay < by ? ay : by, maxY = ay < by ? by : ay;
    if (cy < minY) minY = cy;
    if (cy > maxY) maxY = cy;
    if (maxX < _middle || maxY < _middle) return;
    final left = _firstPixel(minX), top = _firstPixel(minY);
    var right = _lastPixel(maxX), bottom = _lastPixel(maxY);
    if (right >= width) right = width - 1;
    if (bottom >= height) bottom = height - 1;
    if (left > right || top > bottom) return;
    trianglesSetUp++;

    // For each side a number that is 0 on it and grows inward, by its corner on
    // the other side: twice the area between the side and the pixel's middle.
    final x = _steps * left + _middle, y = _steps * top + _middle;
    var rowA = (cx - bx) * (y - by) - (cy - by) * (x - bx);
    var rowB = (ax - cx) * (y - cy) - (ay - cy) * (x - cx);
    var rowC = (bx - ax) * (y - ay) - (by - ay) * (x - ax);
    final acrossA = -_steps * (cy - by), acrossB = -_steps * (ay - cy), acrossC = -_steps * (by - ay);
    final downA = _steps * (cx - bx), downB = _steps * (ax - cx), downC = _steps * (bx - ax);
    // On the side itself only a top or left one counts.
    final leastA = acrossA > 0 || (acrossA == 0 && downA > 0) ? 0 : 1;
    final leastB = acrossB > 0 || (acrossB == 0 && downB > 0) ? 0 : 1;
    final leastC = acrossC > 0 || (acrossC == 0 && downC > 0) ? 0 : 1;

    final toB = (bz - az) / area, toC = (cz - az) / area;
    final acrossDepth = acrossB * toB + acrossC * toC;
    final shade = _shadeOf(triangle);
    final depth = _depth, shades = _shades;
    final columns = right - left;
    var tested = 0;
    var row = top * width + left;
    for (var i = top; i <= bottom; i++) {
      var from = 0, to = columns;
      if (columns >= 8) {
        // Where the row enters and leaves the triangle.
        if (acrossA > 0) {
          if (rowA < leastA) from = _over(leastA - rowA, acrossA);
        } else if (acrossA < 0) {
          to = rowA < leastA ? -1 : math.min(to, (rowA - leastA) ~/ -acrossA);
        } else if (rowA < leastA) {
          to = -1;
        }
        if (acrossB > 0) {
          if (rowB < leastB) from = math.max(from, _over(leastB - rowB, acrossB));
        } else if (acrossB < 0) {
          to = rowB < leastB ? -1 : math.min(to, (rowB - leastB) ~/ -acrossB);
        } else if (rowB < leastB) {
          to = -1;
        }
        if (acrossC > 0) {
          if (rowC < leastC) from = math.max(from, _over(leastC - rowC, acrossC));
        } else if (acrossC < 0) {
          to = rowC < leastC ? -1 : math.min(to, (rowC - leastC) ~/ -acrossC);
        } else if (rowC < leastC) {
          to = -1;
        }
        if (from <= to) {
          tested += to - from + 1;
          var z = az + (rowB + from * acrossB) * toB + (rowC + from * acrossC) * toC;
          final end = row + to;
          for (var pixel = row + from; pixel <= end; pixel++) {
            if (z > depth[pixel]) {
              depth[pixel] = z;
              shades[pixel] = shade;
            }
            z += acrossDepth;
          }
        }
      } else {
        tested += columns + 1;
        var a = rowA, b = rowB, c = rowC;
        final end = row + columns;
        for (var pixel = row; pixel <= end; pixel++) {
          if (a >= leastA && b >= leastB && c >= leastC) {
            final z = az + b * toB + c * toC;
            if (z > depth[pixel]) {
              depth[pixel] = z;
              shades[pixel] = shade;
            }
          }
          a += acrossA;
          b += acrossB;
          c += acrossC;
        }
      }
      rowA += downA;
      rowB += downB;
      rowC += downC;
      row += width;
    }
    pixelsTested += tested;
    _workLeft -= tested + _rowWork * (bottom - top + 1);
  }

  /// The first pixel of the picture whose middle is at [place] steps or after
  /// it, and the last whose middle is there or before it. Only numbers from 0
  /// are shifted: JavaScript's have no sign then.
  static int _firstPixel(int place) => place <= _middle ? 0 : (place + _middle - 1) >> 8;
  static int _lastPixel(int place) => (place - _middle) >> 8;

  /// [a] / [b] rounded up, both above 0.
  static int _over(int a, int b) => (a + b - 1) ~/ b;

  /// The index of a surface's shade, by its angle to the light. The side it is
  /// seen from makes no difference, so a file with triangles the wrong way
  /// round looks right.
  int _shadeOf(int triangle) {
    final p = _mesh.positions, corners = _mesh.corners, v = _view;
    final a = 3 * corners[3 * triangle], b = 3 * corners[3 * triangle + 1], c = 3 * corners[3 * triangle + 2];
    final ax = p[a], ay = p[a + 1], az = p[a + 2];
    final ux = p[b] - ax, uy = p[b + 1] - ay, uz = p[b + 2] - az;
    final wx = p[c] - ax, wy = p[c + 1] - ay, wz = p[c + 2] - az;
    final x = uy * wz - uz * wy, y = uz * wx - ux * wz, z = ux * wy - uy * wx;
    final length = math.sqrt(x * x + y * y + z * z);
    if (!(length > 0 && length < double.infinity)) return darkest;
    final light = (x * v.lightX + y * v.lightY + z * v.lightZ).abs() / length;
    return darkest + ((lightest - darkest) * (light < 1 ? light : 1) + 0.5).toInt();
  }

  // Triangles that reach far out of the picture.

  /// Beyond this many pixels a distance can be too large for a number.
  static const double _farthest = 1e300;

  /// x, y and depth of the corners that are left, and room for the next cut.
  /// Each of the four cuts adds one corner at most.
  Float64List _cut = Float64List(3 * 8);
  Float64List _next = Float64List(3 * 8);

  void _drawCut(int triangle) {
    final corners = _mesh.corners;
    for (var i = 0; i < 3; i++) {
      final vertex = corners[3 * triangle + i];
      _view.place(_mesh.positions, vertex, _cut, 3 * i);
      final x = _cut[3 * i], y = _cut[3 * i + 1], z = _cut[3 * i + 2];
      // Also false for what isn't a number.
      if (!(x.abs() < _farthest && y.abs() < _farthest && z.abs() < _farthest)) return;
    }
    var count = 3;
    for (var side = 0; side < 4 && count > 0; side++) {
      count = _cutSide(count, side >> 1, side.isEven ? 1 : -1);
    }
    if (count == 0 || _workLeft <= 0) {
      if (count > 0) isComplete = false;
      return;
    }
    final t = _cut;
    final ax = _toSteps(t[0]), ay = _toSteps(t[1]);
    for (var i = 1; i + 1 < count; i++) {
      final b = 3 * i, c = 3 * i + 3;
      _fill(
        triangle,
        ax,
        ay,
        t[2],
        _toSteps(t[b]),
        _toSteps(t[b + 1]),
        t[b + 2],
        _toSteps(t[c]),
        _toSteps(t[c + 1]),
        t[c + 2],
      );
    }
  }

  /// Leaves of [_cut] what is within [_reach] on one side of an [axis]; the
  /// result is its number of corners. Two triangles cut the side they share at
  /// the same place.
  int _cutSide(int count, int axis, int sign) {
    final from = _cut, out = _next;
    var kept = 0;
    for (var i = 0; i < count; i++) {
      final a = 3 * i, b = 3 * (i + 1 == count ? 0 : i + 1);
      final insideA = sign * from[a + axis] <= _reach, insideB = sign * from[b + axis] <= _reach;
      if (insideA) {
        out[3 * kept] = from[a];
        out[3 * kept + 1] = from[a + 1];
        out[3 * kept + 2] = from[a + 2];
        kept++;
      }
      if (insideA == insideB) continue;
      // Always from the outer corner, so that the direction makes no difference.
      final outer = insideA ? b : a, inner = insideA ? a : b;
      final part = (sign * _reach - from[outer + axis]) / (from[inner + axis] - from[outer + axis]);
      for (var j = 0; j < 3; j++) {
        out[3 * kept + j] = from[outer + j] + part * (from[inner + j] - from[outer + j]);
      }
      out[3 * kept + axis] = sign * _reach;
      kept++;
    }
    _cut = out;
    _next = from;
    return kept;
  }

  // Lines.

  final Float64List _ends = Float64List(6);

  int _drawEdges(SharpEdges edges, int from, int end) {
    final ends = edges.ends, places = _places, depths = _depths, line = _ends;
    for (var i = from; i < end; i++) {
      if (_workLeft <= 0) {
        isComplete = false;
        return i;
      }
      if (_workLeft <= _pauseAt) return i;
      for (var side = 0; side < 2; side++) {
        final vertex = ends[2 * i + side];
        if (places[2 * vertex] == _beyond) {
          _view.place(_mesh.positions, vertex, line, 3 * side);
        } else {
          line[3 * side] = places[2 * vertex] / _steps;
          line[3 * side + 1] = places[2 * vertex + 1] / _steps;
          line[3 * side + 2] = depths[vertex];
        }
      }
      _drawLine(line[0], line[1], line[2], line[3], line[4], line[5]);
    }
    return end;
  }

  /// Draws a line, a pixel wide, where no surface is in front of it. Where a
  /// surface that ends there is steep, the line's own pixel can be covered by
  /// it: then the pixels beside it are looked at.
  void _drawLine(double ax, double ay, double az, double bx, double by, double bz) {
    final width = _width, height = _height;
    final dx = bx - ax, dy = by - ay, dz = bz - az;
    // Also false for what isn't a number.
    if (!(dx.abs() < double.infinity && dy.abs() < double.infinity && dz.abs() < double.infinity)) return;
    // The part of it over the picture.
    var from = 0.0, to = 1.0;
    if (dx == 0) {
      if (!(ax >= 0 && ax < width)) return;
    } else {
      final atLeft = -ax / dx, atRight = (width - ax) / dx;
      from = math.max(from, dx > 0 ? atLeft : atRight);
      to = math.min(to, dx > 0 ? atRight : atLeft);
    }
    if (dy == 0) {
      if (!(ay >= 0 && ay < height)) return;
    } else {
      final atTop = -ay / dy, atBottom = (height - ay) / dy;
      from = math.max(from, dy > 0 ? atTop : atBottom);
      to = math.min(to, dy > 0 ? atBottom : atTop);
    }
    if (!(from <= to)) return;
    final isWide = dx.abs() >= dy.abs();
    final along = isWide ? dx : dy, start = isWide ? ax : ay;
    final last = (isWide ? width : height) - 1, lastBeside = (isWide ? height : width) - 1;
    final firstPlace = _within(start + from * along, last), lastPlace = _within(start + to * along, last);
    final step = firstPlace <= lastPlace ? 1 : -1;
    final beside = isWide ? width : 1;
    final depth = _depth, shades = _shades, bias = _view.lineBias;
    final count = (lastPlace - firstPlace).abs() + 1;
    _workLeft -= count + _rowWork;
    for (var i = 0, place = firstPlace; i < count; i++, place += step) {
      // At the pixel's middle, but not past the ends.
      var at = along == 0 ? 0.0 : (place + 0.5 - start) / along;
      if (at < from) at = from;
      if (at > to) at = to;
      final other = _within(isWide ? ay + at * dy : ax + at * dx, lastBeside);
      final pixel = isWide ? other * width + place : place * width + other;
      final z = az + at * dz + bias;
      if (z >= depth[pixel] ||
          (other > 0 && z >= depth[pixel - beside]) ||
          (other < lastBeside && z >= depth[pixel + beside])) {
        shades[pixel] = edge;
      }
    }
  }

  /// The pixel at [place], or the nearest from 0 to [last].
  static int _within(double place, int last) => place <= 0 ? 0 : (place >= last ? last : place.toInt());

  /// The nearest step to [place], which is within [_reach].
  static int _toSteps(double place) => (_steps * place + (_steps * _reach + 0.5)).toInt() - _steps * _reach.toInt();
}

/// Where a camera puts the model's points on a picture, in pixels. Depths go
/// from -1 to 1 through the model.
final class _View {
  factory _View(ModelCamera camera, ModelBounds bounds, int width, int height) {
    final right = camera.turn.toRight, up = camera.turn.toTop, viewer = camera.turn.toViewer;
    final across = camera.scale * (width / camera.width), down = -camera.scale * (height / camera.height);
    final center = camera.center;
    var deepest = 0.0;
    for (final x in [bounds.min.x, bounds.max.x]) {
      for (final y in [bounds.min.y, bounds.max.y]) {
        for (final z in [bounds.min.z, bounds.max.z]) {
          final depth = (x - center.x) * viewer.x + (y - center.y) * viewer.y + (z - center.z) * viewer.z;
          deepest = math.max(deepest, depth.abs());
        }
      }
    }
    final near = deepest > 0 ? 1 / deepest : 0.0;
    // To the right, up and to the viewer.
    const lightX = -0.2, lightY = 0.35, lightZ = 1.0;
    final length = math.sqrt(lightX * lightX + lightY * lightY + lightZ * lightZ);
    double light(double right, double up, double viewer) => (lightX * right + lightY * up + lightZ * viewer) / length;
    return _View._(
      centerX: center.x,
      centerY: center.y,
      centerZ: center.z,
      middleX: width / 2,
      middleY: height / 2,
      rightX: right.x * across,
      rightY: right.y * across,
      rightZ: right.z * across,
      downX: up.x * down,
      downY: up.y * down,
      downZ: up.z * down,
      nearX: viewer.x * near,
      nearY: viewer.y * near,
      nearZ: viewer.z * near,
      lightX: light(right.x, up.x, viewer.x),
      lightY: light(right.y, up.y, viewer.y),
      lightZ: light(right.z, up.z, viewer.z),
      // More than the rounding of the depths, however large the model is shown.
      lineBias: math.max(ModelRaster._lineBias / math.max(1.0, deepest * across), 5e-7),
    );
  }

  const _View._({
    required this.centerX,
    required this.centerY,
    required this.centerZ,
    required this.middleX,
    required this.middleY,
    required this.rightX,
    required this.rightY,
    required this.rightZ,
    required this.downX,
    required this.downY,
    required this.downZ,
    required this.nearX,
    required this.nearY,
    required this.nearZ,
    required this.lightX,
    required this.lightY,
    required this.lightZ,
    required this.lineBias,
  });

  final double centerX;
  final double centerY;
  final double centerZ;
  final double middleX;
  final double middleY;
  final double rightX;
  final double rightY;
  final double rightZ;
  final double downX;
  final double downY;
  final double downZ;
  final double nearX;
  final double nearY;
  final double nearZ;

  /// The direction to the light, of length 1, in the model's axes.
  final double lightX;
  final double lightY;
  final double lightZ;

  /// [ModelRaster._lineBias] in depth.
  final double lineBias;

  void place(Float64List positions, int vertex, Float64List out, int at) {
    final x = positions[3 * vertex] - centerX;
    final y = positions[3 * vertex + 1] - centerY;
    final z = positions[3 * vertex + 2] - centerZ;
    out[at] = middleX + x * rightX + y * rightY + z * rightZ;
    out[at + 1] = middleY + x * downX + y * downY + z * downZ;
    out[at + 2] = x * nearX + y * nearY + z * nearZ;
  }
}
