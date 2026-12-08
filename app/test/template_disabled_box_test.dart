// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A template saved from a page keeps no owner and no steward level of any box,
// also of a type the page disallows (run-diff-7 R-2): enabling the type on a
// page made from the template gives the steward no access.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

void main() {
  const codec = FlowCodec();
  late Directory root;
  late Notebook nb;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_template_disabled');
    nb = Notebook(
      PageStore(await Directory('${root.path}/pages').create()),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders.json'),
    );
    await nb.load();
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  });

  test('a template made with the flow type disallowed carries no owner and no level, and keeps the content', () async {
    final owned = (stewardNewFlowData([
      {'op': 'addItem', 'id': 'p1', 'title': 'Core'},
    ], code: 'CODE1') as FlowOpsApplied).data;
    final data = owned.withTop({
      flowSettingsKey: boxSettingsWithStewardLevel(
        owned.top[flowSettingsKey],
        'CODE2',
        StewardLevel.organize,
      ),
    });
    final c = nb.current!;
    final box = commitBox(
      createBox(codec, const Bounds(40, 40, 600, 300)),
      codec,
      data,
    );
    c.insertBox(box);
    final pageId = nb.currentId!;
    await nb.setBoxType(pageId, flowTypeId, false);
    expect(nb.disallowedBoxTypesFor(pageId), contains(flowTypeId));
    await nb.flush();
    final before =
        jsonDecode((c.page.node(box.id)! as BoxRecord).data!.text)!
            as Map<String, Object?>;

    final template = await nb.savePageAsTemplate(pageId, name: 'T');
    final made = template.instantiatePage(order: 0);
    for (final page in [template.page, made]) {
      final b = page.nodes.whereType<BoxRecord>().single;
      expect(b.typeId, flowTypeId);
      final json = jsonDecode(b.data!.text)! as Map<String, Object?>;
      // Enabling the type: no owner, and no level for either code.
      final s = BoxSettings.read(json[flowSettingsKey]);
      expect(s?.ownerCode, isNull);
      expect(stewardLevelFor(flowTypeId, s?.json, 'CODE1'), StewardLevel.read);
      expect(stewardLevelFor(flowTypeId, s?.json, 'CODE2'), StewardLevel.read);
      expect(b.data!.text, isNot(contains('CODE')));
      // The content is the source's, member for member.
      expect(
        {...json}..remove(flowSettingsKey),
        {...before}..remove(flowSettingsKey),
      );
    }
    // The source box is untouched.
    expect(BoxSettings.read(before[flowSettingsKey])!.ownerCode, 'CODE1');
  });
}
