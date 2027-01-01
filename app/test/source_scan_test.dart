// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';

import 'support/source_scan.dart';

void main() {
  test('a block comment ends with its own end, not with that of one inside it', () {
    const source = 'a /* one /* two */ it\'s "still" /* three /* four */ */ a comment */ b \'c\' /* open /* */';
    final (code, literals) = lexDart(source);
    expect(code.length, source.length);
    expect(code.split(RegExp(' +')), ['a', 'b', "'", "'", '']);
    expect(literals.map(literalValue), ['c']);
  });
}
