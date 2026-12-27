// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/widgets.dart' show FlutterError;
import 'package:flutter_test/flutter_test.dart';

/// Goldens here are made on Linux, where up to this share of pixels may differ.
/// Windows draws text differently, up to 4.5 % of a small picture: there they
/// catch only what is broken, not what is a little off.
final double goldenTolerance = Platform.isWindows ? 0.05 : 0.005;

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final base = goldenFileComparator as LocalFileComparator;
  goldenFileComparator = TolerantGoldenComparator(Uri.parse('${base.basedir}flutter_test_config.dart'));
  await testMain();
}

/// A [LocalFileComparator] that passes images differing in at most
/// [tolerance] (0.005 is 0.5 %) of their pixels.
final class TolerantGoldenComparator extends LocalFileComparator {
  TolerantGoldenComparator(super.testFile, {double? tolerance}) : tolerance = tolerance ?? goldenTolerance;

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
