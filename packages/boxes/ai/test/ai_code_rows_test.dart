// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_ai/src/ai_code_rows.dart';
import 'package:noted_core/noted_core.dart';

AiCode _code({
  String role = 'writer',
  DateTime? revoked,
  Map<String, Object?> extra = const {},
}) => AiCode(
  id: 'c1',
  target: AiCodeTarget.box('b1'),
  roleName: role,
  label: 'Chat',
  hash: 'h',
  created: DateTime.utc(2026, 11, 1),
  approved: DateTime.utc(2026, 11, 2),
  revoked: revoked,
  extra: extra,
);

Future<void> _pump(WidgetTester t, AiCode c, {required bool boxCode, String prefix = 'ai'}) =>
    t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiCodeRow(
            code: c,
            now: DateTime.utc(2026, 12, 1),
            keyPrefix: prefix,
            boxCode: boxCode,
            onRevoke: () {},
          ),
        ),
      ),
    );

void main() {
  final copy = {aiCodeInDocumentKey: true, aiCodeCopiedKey: true};

  testWidgets('an AI box row shows a copied code as not active', (t) async {
    await _pump(t, _code(extra: copy), boxCode: true);
    expect(find.text('Copied, not active'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-approval-c1')), findsNothing);
  });

  testWidgets('a settings-panel row ignores the copy mark', (t) async {
    await _pump(t, _code(extra: copy), boxCode: false, prefix: 'settings');
    expect(find.text('Copied, not active'), findsNothing);
    expect(find.byKey(const ValueKey('settings-approval-c1')), findsOneWidget);
  });

  testWidgets('a revoked document code shows no date, only in an AI box row', (t) async {
    final c = _code(revoked: DateTime.utc(2026, 11, 20, 12), extra: {aiCodeInDocumentKey: true});
    await _pump(t, c, boxCode: true);
    expect(find.text('Revoked'), findsOneWidget);
    await _pump(t, c, boxCode: false, prefix: 'settings');
    expect(find.text('Revoked 2026-11-20'), findsOneWidget);
  });

  test('the organize role reads Steward', () {
    expect(aiRoleLabel(_code(role: 'organize')), 'Steward');
  });
}
