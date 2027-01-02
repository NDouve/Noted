// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// VIS-01: every text and control pair of the design tokens has its contrast, in
// both themes, computed from tokens.json itself.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// The grounds text and controls stand on.
const _grounds = [
  'bg-app',
  'bg-sidebar',
  'bg-canvas',
  'surface',
  'surface-hover',
  'surface-panel',
  'accent-soft',
  'conflict-soft',
];
const _binders = ['binder-green', 'binder-orange', 'binder-blue', 'binder-purple', 'binder-teal'];
// Hovered rows and error containers are surface-hover.
const _status = ['surface', 'surface-hover', 'bg-canvas', 'bg-app', 'bg-sidebar', 'surface-panel'];

/// (foreground, background) of every pair that is read.
final List<(String, String)> _text = [
  for (final ground in _grounds) ...[('text', ground), ('text-muted', ground)],
  for (final ground in _grounds)
    if (ground != 'conflict-soft') ('accent', ground),
  ('on-accent', 'accent'),
  ('on-accent', 'error'),
  ('on-conflict', 'conflict'),
  for (final ground in ['conflict-soft', 'surface', 'surface-hover', 'bg-canvas', 'surface-panel']) ('conflict', ground),
  for (final ground in _status) ...[('error', ground), ('success', ground)],
  // Tooltips and the snackbar, on the inverted surface.
  ('surface', 'text'),
];

/// The pairs of controls and marks.
final List<(String, String)> _controls = [
  for (final ground in _grounds) ...[('outline-control', ground), ('accent', ground)],
  for (final binder in _binders)
    for (final ground in ['bg-canvas', 'bg-sidebar']) (binder, ground),
  ('ink-default', 'bg-canvas'),
  ('ink-default', 'surface'),
];

const Map<String, String> _noContrastRole = {
  'border': 'a hairline, not what identifies a control',
  'border-box': 'the quiet frame of a box, quieter than its content',
  'text-disabled': 'inactive controls, which WCAG exempts',
  'overlay-scrim': 'a translucent scrim',
  'brand-blue-start': 'the brand mark, decorative',
  'brand-blue-end': 'the brand mark, decorative',
  'menu-shadow-color': 'a shadow',
  'ink-blue': "the user's ink: fixed, and lifted in code where too faint",
  'ink-orange': "the user's ink: fixed, and lifted in code where too faint",
  'ink-green': "the user's ink: fixed, and lifted in code where too faint",
  'ink-purple': "the user's ink: fixed, and lifted in code where too faint",
  'paper-line': 'page decoration, below text contrast on purpose',
  'paper-line-strong': 'page decoration, below text contrast on purpose',
  'paper-dot': 'page decoration, below text contrast on purpose',
  'paper-margin': 'page decoration, below text contrast on purpose',
};

Color _parse(String hex) {
  final h = hex.substring(1);
  return Color(int.parse(h.length == 6 ? 'ff$h' : '${h.substring(6)}${h.substring(0, 6)}', radix: 16));
}

void main() {
  final json = jsonDecode(File('../../docs/design/tokens.json').readAsStringSync()) as Map<String, Object?>;
  final tokens = {
    for (final t in ((json['color']! as Map)['tokens']! as List).cast<Map<String, Object?>>())
      t['name']! as String: (t['value']! as Map).cast<String, String>(),
  };

  test('every colour token is in a pair, or has a reason not to be', () {
    final paired = {
      for (final (fg, bg) in [..._text, ..._controls]) ...[fg, bg],
    };
    expect(tokens.keys.toSet().difference({...paired, ..._noContrastRole.keys}), isEmpty);
    expect({...paired, ..._noContrastRole.keys}.difference(tokens.keys.toSet()), isEmpty);
  });

  for (final theme in ['light', 'dark']) {
    Color of(String name) => _parse(tokens[name]![theme]!);
    for (final (kind, pairs, least) in [('text', _text, 4.5), ('control', _controls, 3.0)]) {
      test('VIS-01: $kind pairs reach $least:1 in $theme', () {
        final failed = [
          for (final (fg, bg) in pairs)
            if (contrastRatio(of(fg), of(bg)) < least)
              '$fg on $bg: ${contrastRatio(of(fg), of(bg)).toStringAsFixed(2)}',
        ];
        expect(failed, isEmpty);
      });
    }
    test('VIS-01: the label of a hovered primary button reaches 4.5:1 in $theme', () {
      // Its hover is on-accent at 12% over the accent.
      final fill = Color.alphaBlend(of('on-accent').withValues(alpha: 0.12), of('accent'));
      expect(contrastRatio(of('on-accent'), fill), greaterThanOrEqualTo(4.5));
    });
    test("VIS-01: the snackbar's action reaches 4.5:1 in $theme", () {
      // The other theme's accent on this theme's text.
      final action = _parse(tokens['accent']![theme == 'light' ? 'dark' : 'light']!);
      expect(contrastRatio(action, of('text')), greaterThanOrEqualTo(4.5));
    });
  }
}
