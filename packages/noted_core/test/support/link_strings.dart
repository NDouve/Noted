// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

/// The expression the link filters used before `filterMarkdownLinks`, kept to
/// compare with. Far too slow for a long line of `[`.
final RegExp oldLink = RegExp(r'\[([^\]\n]*)\]\(([^)\s]+)\)');

/// [text] through [oldLink], as `flowAiText` did it.
String oldMarkdownPart(String text, String? Function(String address) target) => text.replaceAllMapped(oldLink, (m) {
  final to = target(m[2]!);
  return to == null ? m[1]! : '[${m[1]}]($to)';
});

/// What a filter may do with an address.
final Map<String, String? Function(String address)> linkTargets = {
  'kept': (a) => a,
  'replaced': (a) => 'x:$a',
  'dropped': (a) => null,
  'some kept, some replaced, some dropped': (a) => a.length.isEven ? a : (a.contains('noted:') ? null : 'noted:$a'),
};

const int linkStringCount = 100000;

/// [linkStringCount] short texts of the pieces a link is made of, the same
/// every time.
Iterable<String> linkStrings() sync* {
  const pieces = [
    ...['[', '[', '[', ']', '(', ')', ')', '](', '](', '](', '](', '](', 'noted:', 'NOTED:', 'a', 'b', 'c'],
    ...[' ', '\t', '\u00a0', '\u2028', '\n', '\r\n'],
  ];
  final random = Random(20261227);
  for (var i = 0; i < linkStringCount; i++) {
    yield [for (var n = random.nextInt(32); n >= 0; n--) pieces[random.nextInt(pieces.length)]].join();
  }
}
