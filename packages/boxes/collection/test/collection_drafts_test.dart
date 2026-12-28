// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The draft over a cell (design §8): what writes it, what drops it, and that it
// is never lost nor written over a value it wasn't typed over.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_core/noted_core.dart';

import 'collection_ui_support.dart';
import 'model_test_support.dart';

void main() {
  Future<CollectionWorld> typing(
    WidgetTester t, {
    String text = 'typed',
    String record = 'r2',
    String field = 'text',
    CollectionData? data,
  }) async {
    final w = CollectionWorld(t, data ?? small);
    await w.pump();
    await w.click(record, field);
    await w.type(text);
    expect(w.draft, isNotNull);
    return w;
  }

  /// The texts of the last record, by field.
  Map<String, String> last(CollectionWorld w) => {
    for (final field in w.saved.fields)
      if (w.cell(w.order.last, field.id) case final text when text.isNotEmpty) field.id: text,
  };

  group('ends', () {
    testWidgets('with Enter, Tab and an arrow, which move on, a step each', (t) async {
      final w = await typing(t);
      expect(w.cell('r2', 'text'), 'Drill', reason: 'nothing is written while typing');
      await w.enter();
      expect((w.cell('r2', 'text'), w.active), ('typed', 'r3.text'));
      await w.type('two');
      await w.key(LogicalKeyboardKey.tab);
      expect((w.cell('r3', 'text'), w.active), ('two', 'r3.number'));
      await w.type('7');
      await w.key(LogicalKeyboardKey.arrowUp);
      expect((w.cell('r3', 'number'), w.active), ('7', 'r2.number'));
      w.c.undo();
      await t.pump();
      expect((w.cell('r3', 'number'), w.cell('r3', 'text')), ('12', 'two'));
    });

    testWidgets('with an arrow only after typing: F2 and a double click keep it for the caret', (t) async {
      final w = await typing(t);
      await w.enter();
      await w.key(LogicalKeyboardKey.f2);
      expect(w.draftText, 'Lamp');
      await w.key(LogicalKeyboardKey.arrowLeft);
      expect((w.draft != null, w.active), (true, 'r3.text'));
      await w.key(LogicalKeyboardKey.escape);
      await w.doubleClick('r1', 'text');
      expect(w.draftText, 'Jigsaw');
    });

    testWidgets('with Escape, which writes nothing', (t) async {
      final w = await typing(t);
      await w.key(LogicalKeyboardKey.escape);
      expect((w.draft, w.cell('r2', 'text'), w.c.canUndo), (null, 'Drill', false));
      await w.key(LogicalKeyboardKey.arrowDown);
      expect(w.active, 'r3.text', reason: 'the records have the keyboard');
    });

    testWidgets('with a click elsewhere in the box and beside it', (t) async {
      final w = await typing(t);
      await w.click('r1', 'text');
      expect((w.cell('r2', 'text'), w.active), ('typed', 'r1.text'));
      await w.type('first');
      await w.leaveBox();
      expect((w.cell('r1', 'text'), w.draft), ('first', null));
      expect(w.enabled(CollectionTool.addRecord), isFalse, reason: 'the box isn\'t worked in');
    });

    testWidgets('with the search, whose own text is not a draft', (t) async {
      final w = await typing(t);
      await t.tap(find.byKey(collectionSearchKey), kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.enterText(find.byKey(collectionSearchKey), 'typ');
      await t.pump(const Duration(milliseconds: 200));
      expect(w.cell('r2', 'text'), 'typed');
      expect(w.c.hasOpenEditorCommits, isFalse);
      w.c.commitOpenEditors();
      expect(w.saved.records, hasLength(3));
    });

    testWidgets('and writes nothing with the text it started with', (t) async {
      final w = CollectionWorld(t, small);
      await w.pump();
      await w.click('r2', 'text');
      await w.key(LogicalKeyboardKey.f2);
      await w.retype('Drill');
      w.outsideEdit((c) => c.commitText('r2', 'text', 'theirs'));
      await t.pump();
      await w.enter();
      expect((w.cell('r2', 'text'), w.saved.records.length, w.c.canUndo), ('theirs', 3, false));
    });
  });

  group('is written when', () {
    testWidgets('the box is taken away', (t) async {
      final w = await typing(t);
      await t.pumpWidget(const SizedBox());
      await t.pump();
      expect(w.cell('r2', 'text'), 'typed');
    });

    testWidgets('the host asks (a page switch, an exit), and nothing is open after', (t) async {
      final w = await typing(t);
      w.c.commitOpenEditors();
      expect((w.cell('r2', 'text'), w.c.hasOpenEditorCommits), ('typed', false));
      await t.pump();
      expect(w.draft, isNull);
    });

    testWidgets('the page turns read-only', (t) async {
      final w = await typing(t);
      w.c.readOnly = true;
      await t.pump();
      await t.pump();
      expect(w.cell('r2', 'text'), 'typed');
      await w.click('r1', 'text');
      await w.key(LogicalKeyboardKey.keyA, character: 'a');
      expect((w.draft, w.cell('r1', 'text')), (null, 'Jigsaw'));
    });

    testWidgets('the type is disallowed', (t) async {
      final w = await typing(t);
      w.c.disallowedTypes = {CollectionCodec.id};
      await t.pump();
      expect(find.byType(CollectionBoxView), findsNothing);
      expect(w.cell('r2', 'text'), 'typed');
    });

    for (final focusView in [false, true]) {
      testWidgets('sync deletes the box, ${focusView ? 'in Focus view' : 'on the page'}', (t) async {
        final w = await typing(t);
        if (focusView) {
          w.c.enterFocusView(w.id);
          await w.settle();
        }
        w.c.applyExternal(w.c.page.removeNode(w.id), save: false);
        expect(w.c.page.node(w.id), isNotNull, reason: 'the edit wins over the delete');
        expect(w.cell('r2', 'text'), 'typed');
        await t.pump();
      });
    }

    testWidgets('Undo comes, which then takes it back; Redo leaves it open', (t) async {
      final w = await typing(t);
      w.c.undo();
      await t.pump();
      expect((w.cell('r2', 'text'), w.draft), ('Drill', null));
      await w.click('r1', 'text');
      await w.type('other');
      w.c.redo();
      await t.pump();
      expect((w.cell('r2', 'text'), w.draftText), ('typed', 'other'));
      await w.enter();
      expect((w.cell('r1', 'text'), w.cell('r2', 'text')), ('other', 'typed'));
    });
  });

  testWidgets('Undo doesn\'t go over what another device wrote (0204)', (t) async {
    final w = await typing(t);
    await w.enter();
    w.outsideEdit((c) => c.commitText('r2', 'text', 'theirs'));
    await t.pump();
    w.c.undo();
    await t.pump();
    expect(w.cell('r2', 'text'), 'theirs');
  });

  testWidgets('Focus view keeps it, both ways', (t) async {
    final w = await typing(t);
    final state = w.state;
    w.c.enterFocusView(w.id);
    await w.settle();
    expect(w.state, same(state));
    expect((w.draftText, w.cell('r2', 'text')), ('typed', 'Drill'));
    await t.tap(find.byKey(const ValueKey('leave-focus-view')), kind: PointerDeviceKind.mouse);
    await w.settle();
    expect(w.c.focusViewId, isNull);
    expect((w.draftText, w.cell('r2', 'text')), ('typed', 'Drill'));
    await w.enter();
    expect(w.cell('r2', 'text'), 'typed');
  });

  group('and an outside change', () {
    testWidgets('to another value: it shows, and the draft stays on its cell', (t) async {
      final w = await typing(t);
      w.outsideEdit((c) => c.commitText('r3', 'text', 'theirs'));
      await t.pump();
      expect((w.editor.data == w.saved, w.draftText), (true, 'typed'));
      await w.enter();
      expect((w.cell('r3', 'text'), w.cell('r2', 'text')), ('theirs', 'typed'));
    });

    testWidgets('that moves its record: it is written there', (t) async {
      final w = await typing(t);
      w.outsideEdit((c) => c.moveRecords({'r2'}));
      await t.pump();
      await w.enter();
      expect((w.order, w.cell('r2', 'text')).toString(), (['r2', 'r1', 'r3'], 'typed').toString());
    });

    testWidgets('to its own value: it goes to "Recovered text", and the strip says so first', (t) async {
      final w = await typing(t, field: 'number', text: '99');
      w.outsideEdit((c) => c.commitText('r2', 'number', '5'));
      await t.pump();
      expect(find.textContaining('Your text will go to a new record'), findsOneWidget);
      await w.enter();
      expect((w.cell('r2', 'number'), w.order.length), ('5', 4));
      expect(last(w), {'text': 'Recovered text', 'number': '99'});
      expect(w.editor.activeRecord, w.order.last, reason: 'the new record is shown');
      expect(w.notice, collectionRecoveredNotice);
    });

    testWidgets('that deletes its record; in the first field it is alone there', (t) async {
      final w = await typing(t);
      w.outsideEdit((c) => c.deleteRecords({'r2'}));
      await t.pump();
      expect(w.draftText, 'typed');
      await w.enter();
      expect((w.order.length, last(w)).toString(), (3, {'text': 'typed'}).toString());
    });

    testWidgets('that deletes its field', (t) async {
      final w = await typing(t, field: 'number', text: '99');
      w.outsideEdit((c) => c.deleteField('number'));
      await t.pump();
      expect(w.draftText, '99');
      await w.enter();
      expect(last(w), {'text': '99'});
    });

    testWidgets('and an emptied text writes nothing', (t) async {
      final w = await typing(t);
      await w.retype('');
      w.outsideEdit((c) => c.commitText('r2', 'text', 'theirs'));
      await t.pump();
      await w.enter();
      expect((w.cell('r2', 'text'), w.order.length), ('theirs', 3));
    });

    testWidgets('that isn\'t shown yet: the write is on the page\'s data; any other command stops', (t) async {
      final w = await typing(t);
      w.outsideEdit((c) => c.commitText('r3', 'text', 'theirs'));
      w.c.commitOpenEditors();
      expect((w.cell('r3', 'text'), w.cell('r2', 'text')), ('theirs', 'typed'));
      await t.pump();
      w.outsideEdit((c) => c.commitText('r3', 'text', 'again'));
      w.state.run(CollectionTool.deleteRecords);
      expect(w.saved.records, hasLength(3));
      await t.pump();
      expect(find.text('The collection changed. Try again.'), findsOneWidget);
      expect(w.editor.data, w.saved);
    });

    testWidgets('a checkbox isn\'t turned over a value that isn\'t shown yet', (t) async {
      final w = CollectionWorld(t, small);
      await w.pump();
      await w.click('r3', 'checkbox');
      w.outsideEdit((c) => c.commitText('r3', 'checkbox', 'perhaps', forced: true));
      w.state.toggle('r3', 'checkbox');
      expect(w.cell('r3', 'checkbox'), 'perhaps');
      await t.pump();
      expect(find.text('The collection changed. Try again.'), findsOneWidget);
    });

    testWidgets('a picked choice goes over nothing it wasn\'t picked for', (t) async {
      final w = CollectionWorld(t, small);
      await w.pump();
      await w.click('r2', 'choice');
      await w.key(LogicalKeyboardKey.f2);
      w.outsideEdit((c) => c.commitText('r2', 'choice', 'Lamp'));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('collection-choice-saw')), kind: PointerDeviceKind.mouse);
      await w.settle();
      expect(w.cell('r2', 'choice'), 'Lamp');
      expect(last(w), {'text': 'Recovered text', 'choice': 'Saw'});
    });
  });

  group('forced by the host', () {
    testWidgets('a text that doesn\'t fit the type is kept', (t) async {
      final w = await typing(t, field: 'number', text: 'about 12');
      await w.enter();
      expect(w.draft, isNotNull, reason: 'Enter refuses it');
      w.c.commitOpenEditors();
      expect(cellAt(w.saved, 'r2', 'number'), isA<KeptCell>().having((c) => c.text, 'text', 'about 12'));
    });

    testWidgets('a typed choice sets the one it names', (t) async {
      final w = await typing(t, field: 'choice', text: 'LAMP');
      w.c.commitOpenEditors();
      expect(w.cell('r2', 'choice'), 'Lamp');
    });

    testWidgets('another text is kept in a blank cell, and makes no choice', (t) async {
      final w = CollectionWorld(t, changed(on(small).clear(['r2'], ['choice'])).data);
      await w.pump();
      await w.click('r2', 'choice');
      await w.type('Router');
      w.c.commitOpenEditors();
      expect(cellAt(w.saved, 'r2', 'choice'), isA<KeptCell>().having((c) => c.text, 'text', 'Router'));
      expect(w.saved.field('choice')!.choices, hasLength(3));
    });

    testWidgets('another text beside a value goes to "Recovered text", and the value stays', (t) async {
      final w = await typing(t, field: 'choice', text: 'Router');
      w.c.commitOpenEditors();
      expect(w.cell('r2', 'choice'), 'Drill');
      expect(last(w), {'text': 'Recovered text', 'choice': 'Router'});
    });

    testWidgets('it is written over a cap that Enter stops at', (t) async {
      final w = await typing(t);
      final long = 'x' * 32768;
      await w.retype(long);
      await w.enter();
      expect(find.text('A value holds 32,767 characters.'), findsOneWidget);
      expect((w.cell('r2', 'text'), w.draftText), ('Drill', long));
      await w.click('r1', 'text');
      expect(w.active, 'r2.text', reason: 'the draft stays where it is');
      w.c.commitOpenEditors();
      expect(w.cell('r2', 'text'), long);
    });
  });

  /// Another device's record over the box, which this version can't write.
  BoxRecord arrived(CollectionWorld w, int version, RawJson data) => BoxRecord.create(
    id: w.id,
    typeId: CollectionCodec.id,
    dataVersion: version,
    bounds: w.record.bounds,
    data: data,
    snapshotText: 'theirs',
    rev: 'later',
  );

  group('when sync brings a box that can\'t be written:', () {
    // Their version, or ours, as the page keeps it beside the box's (0051).
    BoxRecord other(CollectionWorld w) => readNode(w.record.conflicts.single.node!, fallbackId: w.id) as BoxRecord;

    testWidgets('a newer version: the canvas takes the text first, and keeps both', (t) async {
      final w = await typing(t);
      final newer = RawJson.encode({'v': 2});
      w.c.applyExternal(w.c.page.replaceNode(arrived(w, 2, newer)), save: false);
      await w.settle();
      expect(w.c.page.nodes, hasLength(1));
      expect(w.record.data!.text, contains('"typed"'));
      expect((other(w).dataVersion, other(w).data!.text), (2, newer.text), reason: 'byte for byte');
      expect(find.text('Copy text'), findsNothing);
    });

    testWidgets('unreadable data: the text goes to a new box below it', (t) async {
      final w = await typing(t);
      final data = RawJson.encode({'v': 1, 'fields': 3});
      w.c.applyExternal(w.c.page.replaceNode(arrived(w, 1, data)), save: false);
      await w.settle();
      expect(w.record.data!.text, data.text, reason: 'the box is left as it is');
      expect(w.c.page.nodes, hasLength(2));
      final added = w.c.page.nodes.last as BoxRecord;
      expect(added.bounds.y, greaterThan(w.record.bounds.bottom));
      final kept = const CollectionCodec().decode(added.data!.decode(), added.dataVersion);
      final record = kept.records.single;
      expect([for (final f in kept.fields) textAt(kept, record.id, f.id)], ['Recovered text', 'typed']);
      expect(find.text('Copy text'), findsNothing);
      w.c.undo();
      expect(w.c.page.nodes, hasLength(1));
    });

    // Opens the dialog that names a [what].
    Future<void> openName(CollectionWorld w, String what) async {
      await w.click('r2', 'choice');
      await w.run(switch (what) {
        'field' => CollectionTool.renameField,
        'view' => CollectionTool.renameView,
        'new field' => CollectionTool.addField,
        _ => CollectionTool.fieldSettings,
      });
      await w.settle();
      if (what != 'choice') return;
      await w.t.tap(find.text(w.saved.field('choice')!.choices.first.name).last);
      await w.settle();
    }

    // No draft of the box: the dialog is over the page, and stays.
    for (final what in ['field', 'view', 'new field', 'choice']) {
      testWidgets('a newer version while a $what is named: a notice has the name', (t) async {
        final w = CollectionWorld(t, small);
        await w.pump();
        await openName(w, what);
        await t.enterText(find.byKey(collectionNameFieldKey), 'Typed name');
        w.c.applyExternal(w.c.page.replaceNode(arrived(w, 2, RawJson.encode({'v': 2}))), save: false);
        await w.settle();
        await t.tap(find.byKey(const ValueKey('collection-name-done')));
        await w.settle();
        await t.pump(const Duration(minutes: 5));
        await t.pump(const Duration(seconds: 1));
        expect(find.byKey(const ValueKey('typed-text-notice')), findsOneWidget);
        expect(find.text('Typed name'), findsOneWidget);
        expect((w.record.dataVersion, w.record.data!.text), (2, '{"v":2}'), reason: 'it stays as it came');
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('nothing typed, no new box', (t) async {
      final w = CollectionWorld(t, small);
      await w.pump();
      await w.click('r2', 'text');
      await w.key(LogicalKeyboardKey.f2);
      w.c.applyExternal(w.c.page.replaceNode(arrived(w, 2, RawJson.encode({'v': 2}))), save: false);
      await w.settle();
      expect(w.c.page.nodes, hasLength(1));
    });

    // Recorded with it, for the user to choose (0051).
    testWidgets('a sealed box: no new box, the text is recorded in it', (t) async {
      final w = await typing(t);
      final sealed = readNode(
        RawJson.trusted(
          '{"id":"${w.id}","type":"text","x":20,"y":20,"width":900,"height":420,"text":"sealed",'
          '"noted":{"type":"${CollectionCodec.id}","v":1,"rev":"s1","data":"sealed","label":"snapshot",'
          '"seal":{"box":"${w.id}","rev":"s1","at":1000,"by":"steward"}}}',
        ),
        fallbackId: w.id,
      ) as BoxRecord;
      expect(sealed.isSealed, isTrue);
      w.c.applyExternal(w.c.page.replaceNode(sealed), save: false);
      await w.settle();
      await t.pump(const Duration(seconds: 1));
      expect(w.c.page.nodes, hasLength(1));
      expect((w.record.isSealed, w.record.data!.text), (true, '"sealed"'));
      expect(other(w).data!.text, contains('"typed"'));
      expect(find.text('Copy text'), findsNothing);
    });
  });
}
