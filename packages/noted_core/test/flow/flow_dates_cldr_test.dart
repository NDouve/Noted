// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// Checks the week-start table against CLDR. Set CLDR_SUPPLEMENTAL to the path
// of `common/supplemental/supplementalData.xml` from the CLDR release named
// by flowWeekStartCldrVersion; without it the test is skipped.
void main() {
  final path = Platform.environment['CLDR_SUPPLEMENTAL'];
  test(
    'the week-start table matches CLDR weekData firstDay',
    () {
      final xml = File(path!).readAsStringSync();
      final week = RegExp(r'<weekData>([\s\S]*?)</weekData>').firstMatch(xml)!.group(1)!;
      final found = <String, Set<String>>{};
      final entry = RegExp(r'<firstDay\s+day="(\w+)"\s+territories="([^"]*)"\s*/>');
      for (final m in entry.allMatches(week)) {
        final day = m.group(1)!;
        if (day == 'mon') continue;
        (found[day] ??= {}).addAll(m.group(2)!.split(RegExp(r'\s+')).where((t) => t.isNotEmpty));
      }
      expect(found, flowWeekStartTable);
    },
    skip: path == null ? 'CLDR_SUPPLEMENTAL is not set' : false,
  );
}
