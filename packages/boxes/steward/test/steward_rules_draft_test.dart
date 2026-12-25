// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _FakeBox implements BoxContext<StewardBoxData> {
  _FakeBox(this.data);

  @override
  final String boxId = 'stw';
  @override
  StewardBoxData data;
  @override
  Rect bounds = const Rect.fromLTWH(0, 0, 300, 300);
  @override
  final bool readOnly = false;
  @override
  final bool autoHeight = false;
  @override
  final bool autofocus = false;
  @override
  final bool offscreen = false;
  @override
  final ValueNotifier<BoxFind?> find = ValueNotifier<BoxFind?>(null);

  final List<StewardBoxData> commits = [];

  @override
  void commit(StewardBoxData data) => commits.add(data);

  @override
  void requestBounds(Rect bounds) {}

  @override
  AttachmentStore? get attachments => null;

  @override
  void insertFilesBeside(List<IncomingFile> files) {}
}

Future<void> _show(WidgetTester t, _FakeBox box) => t.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: Builder(builder: (c) => const StewardBoxModule().buildEditor(c, box)),
    ),
  ),
);

void main() {
  const codec = StewardBoxCodec();
  final field = find.byKey(const ValueKey('steward-rules'));

  testWidgets('what is typed survives a settings-only update, and is committed with it', (t) async {
    final saved = codec.create();
    final box = _FakeBox(saved);
    await _show(t, box);
    await t.tap(field);
    await t.enterText(field, 'Keep notes short');
    await t.pump();
    // Focus stays in the field; another device flips closed writes, and the
    // record comes in with the rules committed as they were typed.
    box.data = box.commits.single.withClosedWrites(true);
    await _show(t, box);
    expect(t.widget<TextField>(field).controller!.text, 'Keep notes short');
    expect(box.commits, hasLength(1));
    await t.enterText(field, 'Keep notes shorter');
    expect(stewardRulesText(box.commits.last), 'Keep notes shorter');
    expect(box.commits.last.closedWrites, isTrue);
  });

  testWidgets('an incoming rules change while a draft exists takes the incoming data, which holds the draft', (t) async {
    final saved = codec.create();
    final box = _FakeBox(saved);
    await _show(t, box);
    await t.tap(field);
    await t.enterText(field, 'Mine');
    await t.pump();
    final merged = box.commits.last.withRules(stewardRulesFromText('Mine and theirs'));
    box.data = merged;
    await _show(t, box);
    expect(t.widget<TextField>(field).controller!.text, 'Mine and theirs');
  });

  testWidgets('another device puts back the rules the box opened with: they are not typed over', (t) async {
    final saved = codec.create().withRules(stewardRulesFromText('Old rules'));
    final box = _FakeBox(saved);
    await _show(t, box);
    await t.enterText(field, 'New rules');
    await t.pump();
    expect(stewardRulesText(box.commits.single), 'New rules');
    // The record held the new rules, and was changed back elsewhere.
    box.data = box.commits.single.withRules(stewardRulesFromText('Old rules'));
    await _show(t, box);
    expect(box.commits, hasLength(1), reason: 'nothing is written over the change');
    expect(t.widget<TextField>(field).controller!.text, 'Old rules');
  });
}
