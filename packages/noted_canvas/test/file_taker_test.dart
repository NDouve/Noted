// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'context_menu_world.dart' show TModule, tbox, tpage;

// Who takes files dropped on the canvas: the box in Focus view, while it can be
// changed (Box API 0.31).
void main() {
  const type = 'test.text', other = 'test.other';
  late ModuleRegistry modules;

  CanvasController make({List<CanvasNode>? nodes}) {
    modules = ModuleRegistry()
      ..register(const TModule(type), isDefault: true)
      ..register(const TModule(other));
    final c = CanvasController(
      tpage(
        nodes ??
            [
              tbox('a', type, const Bounds(0, 0, 100, 40), 'alpha'),
              tbox('b', other, const Bounds(0, 100, 100, 40), 'bravo'),
            ],
      ),
      modules,
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<void> take(List<OfferedFile> files) async {}
  Future<void> second(List<OfferedFile> files) async {}

  test('a taker counts only while its own box is in Focus view', () {
    final c = make()..addFileTaker('a', take);
    expect(c.fileTaker, isNull);
    c.enterFocusView('b');
    expect(c.fileTaker, isNull);
    c.enterFocusView('a');
    expect(c.fileTaker, take);
    c.leaveFocusView();
    expect(c.fileTaker, isNull);
  });

  test('not on a read-only page', () {
    final c = make()
      ..addFileTaker('a', take)
      ..enterFocusView('a')
      ..readOnly = true;
    expect(c.focusViewId, 'a', reason: 'the box is still shown');
    expect(c.fileTaker, isNull);
    c.readOnly = false;
    expect(c.fileTaker, take);
  });

  test('not for a disallowed type', () {
    final c = make()
      ..addFileTaker('a', take)
      ..enterFocusView('a')
      ..disallowedTypes = {type};
    expect(c.fileTaker, isNull);
  });

  test('not for a type switched off since, before anything told the canvas', () {
    final c = make()
      ..addFileTaker('b', take)
      ..enterFocusView('b');
    modules.setEnabled(other, false);
    expect(c.focusViewId, 'b');
    expect(c.fileTaker, isNull);
  });

  test('not after its removal; a removal of another box\'s or another taker changes nothing', () {
    final c = make()
      ..addFileTaker('a', take)
      ..enterFocusView('a')
      ..removeFileTaker('b', take)
      ..removeFileTaker('a', second);
    expect(c.fileTaker, take);
    c.removeFileTaker('a', take);
    expect(c.fileTaker, isNull);
    c.removeFileTaker('a', take); // not registered: no effect
  });

  test('the last of several counts, and the one before it once that is removed', () {
    // An editor rebuilt elsewhere in the tree registers before the old one goes.
    final c = make()
      ..addFileTaker('a', take)
      ..addFileTaker('a', second)
      ..enterFocusView('a');
    expect(c.fileTaker, second);
    c.removeFileTaker('a', take);
    expect(c.fileTaker, second);
    c
      ..addFileTaker('a', take)
      ..removeFileTaker('a', take);
    expect(c.fileTaker, second);
  });

  test('one registered again counts as the last, and one removal ends it', () {
    final c = make()
      ..addFileTaker('a', take)
      ..addFileTaker('a', second)
      ..addFileTaker('a', take)
      ..enterFocusView('a');
    expect(c.fileTaker, take);
    c.removeFileTaker('a', take);
    expect(c.fileTaker, second);
  });

  test('not for a sealed box, nor after dispose', () {
    const id = 'a000000000000001';
    final node = readNode(
      RawJson.trusted(
        '{"id":"$id","type":"text","x":0,"y":0,"width":100,"height":40,"text":"x","noted":{"type":"$type","v":1,'
        '"rev":"s1","data":"x","seal":{"box":"$id","rev":"s1","at":1000,"by":"steward"}}}',
      ),
      fallbackId: id,
    ) as BoxRecord;
    expect(node.isSealed, isTrue);
    final c = make(nodes: [node])..addFileTaker(id, take);
    expect(c.enterFocusView(id), isTrue);
    expect(c.fileTaker, isNull);

    final gone = CanvasController(tpage([tbox('s', type, const Bounds(0, 0, 100, 40), 'x')]), modules)
      ..addFileTaker('s', take)
      ..enterFocusView('s');
    expect(gone.fileTaker, take);
    gone.dispose();
    expect(gone.fileTaker, isNull);
  });
}
