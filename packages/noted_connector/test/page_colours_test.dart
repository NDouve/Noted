// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The connector's pages carry their own copy of the colour tokens.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/pages.dart';

const _variables = {
  'bg': 'bg-app',
  'surface': 'surface',
  'border': 'border',
  'outline': 'outline-control',
  'text': 'text',
  'muted': 'text-muted',
  'accent': 'accent',
  'on-accent': 'on-accent',
  'warn': 'conflict',
  'error': 'error',
};

String _long(String hex) => hex.length == 4 ? '#${[for (final c in hex.substring(1).split('')) '$c$c'].join()}' : hex;

void main() {
  test("the pages' colour variables are the tokens, in both themes", () {
    final json = jsonDecode(File('../../docs/design/tokens.json').readAsStringSync()) as Map<String, Object?>;
    final tokens = {
      for (final t in ((json['color']! as Map)['tokens']! as List).cast<Map<String, Object?>>())
        t['name']! as String: (t['value']! as Map).cast<String, String>(),
    };
    final roots = RegExp(r':root\{([^}]*)\}').allMatches(ownerPage('t', '').body).map((m) => m[1]!).toList();
    expect(roots, hasLength(2));
    for (final (theme, root) in [('light', roots[0]), ('dark', roots[1])]) {
      final shown = {
        for (final m in RegExp(r'--([a-z-]+):(#[0-9a-fA-F]+)').allMatches(root)) m[1]!: _long(m[2]!.toLowerCase()),
      };
      expect(shown, {
        for (final e in _variables.entries) e.key: tokens[e.value]![theme]!.toLowerCase(),
      }, reason: theme);
    }
  });
}
