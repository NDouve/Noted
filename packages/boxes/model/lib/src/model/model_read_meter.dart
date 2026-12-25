// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Counts what a reader does and takes, so that a test can hold both to the
/// size of the file, without a clock.
final class ModelReadMeter {
  /// Tokens, elements, components and triangles looked at.
  int steps = 0;

  /// The bytes of every array that was made for the mesh.
  int taken = 0;
}
