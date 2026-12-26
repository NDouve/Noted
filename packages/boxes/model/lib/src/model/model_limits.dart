// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The caps on model files (design section 4).
final class ModelLimits {
  const ModelLimits({
    required this.stlBytes,
    required this.threeMfBytes,
    required this.partBytes,
    required this.unpackedBytes,
    required this.triangles,
    required this.vertices,
    required this.heldBytes,
    required this.allHeldBytes,
  });

  static const int _mib = 1024 * 1024;

  static const ModelLimits desktop = ModelLimits(
    stlBytes: 256 * _mib,
    threeMfBytes: 128 * _mib,
    partBytes: 192 * _mib,
    unpackedBytes: 384 * _mib,
    triangles: 2000000,
    vertices: 3000000,
    heldBytes: 384 * _mib,
    allHeldBytes: 512 * _mib,
  );

  static const ModelLimits phone = ModelLimits(
    stlBytes: 64 * _mib,
    threeMfBytes: 48 * _mib,
    partBytes: 64 * _mib,
    unpackedBytes: 96 * _mib,
    triangles: 500000,
    vertices: 750000,
    heldBytes: 96 * _mib,
    allHeldBytes: 128 * _mib,
  );

  final int stlBytes;
  final int threeMfBytes;

  /// One part of a 3MF, and all that are read, unpacked.
  final int partBytes;
  final int unpackedBytes;

  /// In a model after its components are repeated, and in all the meshes of
  /// its file.
  final int triangles;
  final int vertices;

  /// The memory of one model, and of all open ones.
  final int heldBytes;
  final int allHeldBytes;

  static const int zipParts = 2000;
  static const int objects = 4096;
  static const int buildItems = 4096;
  static const int parts = 1000;
  static const int componentDepth = 16;
  static const int componentVisits = 20000;
  static const int xmlDepth = 64;
  static const int xmlAttributes = 64;
  static const int nameLength = 100;
}
