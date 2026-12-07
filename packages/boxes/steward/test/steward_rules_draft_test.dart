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

  testWidgets('a draft survives a settings-only update and is committed', (t) async {
    final saved = codec.create();
    final box = _FakeBox(saved);
    await _show(t, box);
    await t.tap(field);
    await t.enterText(field, 'Keep notes short');
    await t.pump();
    // Focus stays in the field; another device flips closed writes and the
    // record syncs in with the old saved rules.
    box.data = saved.withClosedWrites(true);
    await _show(t, box);
    expect(t.widget<TextField>(field).controller!.text, 'Keep notes short');
    expect(box.commits, isNotEmpty);
    expect(stewardRulesText(box.commits.last), 'Keep notes short');
    expect(box.commits.last.closedWrites, isTrue, reason: 'the last commit is the settings-only branch post-frame one');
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
}
