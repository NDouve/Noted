// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart' show FlutterError;
import 'package:flutter_test/flutter_test.dart';

/// Goldens here are made and checked on Linux only; the golden test skips other
/// platforms. Anti-aliasing can differ by a few pixels from one machine to
/// another: up to this share of pixels may differ.
const double goldenTolerance = 0.005;

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final base = goldenFileComparator as LocalFileComparator;
  goldenFileComparator = TolerantGoldenComparator(Uri.parse('${base.basedir}flutter_test_config.dart'));
  await testMain();
}

/// A [LocalFileComparator] that passes images differing in at most
/// [tolerance] (0.005 is 0.5 %) of their pixels.
final class TolerantGoldenComparator extends LocalFileComparator {
  TolerantGoldenComparator(super.testFile, {this.tolerance = goldenTolerance});

  final double tolerance;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(imageBytes, await getGoldenBytes(golden));
    if (result.passed) return true;
    if (result.diffPercent <= tolerance) {
      debugPrint('Golden $golden differs by ${(result.diffPercent * 100).toStringAsFixed(3)} %, within the tolerance.');
      return true;
    }
    throw FlutterError(await generateFailureOutput(result, golden, basedir));
  }
}
