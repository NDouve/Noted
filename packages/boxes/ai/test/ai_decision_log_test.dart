// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

// Insert → PM decision log (0239): an AI box whose first block, written by
// the user, gives the entry format.

void main() {
  test('the preset is an AI box with the format as a user-written first block', () {
    final modules = ModuleRegistry()..register(AiModule());
    final c = CanvasController(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)), modules);
    insertDecisionLog(c);
    final box = c.page.nodes.single as BoxRecord;
    expect(box.typeId, aiBoxTypeId);
    final data = const AiCodec().decode(box.data!.decode(), 1);
    final first = ((data.json['document']! as Map)['children']! as List).first as Map;
    expect(aiBlockText(first), decisionLogFormat);
    expect(isAiWritten(first), isFalse, reason: 'written by the user, so the AI can only append');
    expect(c.canUndo, isTrue);
  });
}
