// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An edit that waits for a picture, or a field that is open, while another
// device changes the same value: both versions are kept.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';
import 'package:noted_box_model/noted_box_model.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show NotedLink, notedPageLink;

import 'model_ui_support.dart';

const _both = 'The model changed elsewhere too. Both versions are kept.';
const _dropped = 'A change to a model was dropped: the box can\'t be changed now.';
const _old = 'https://example.org/old', _mine = 'https://example.org/mine', _theirs = 'https://example.org/theirs';
const _page = '0123456789abcdef';

class _Host implements NotedLinkHost {
  @override
  Future<NotedLinkResult> open(NotedLink link) async => NotedLinkResult.opened;

  @override
  Future<List<LinkablePage>> pages() async => const [];

  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async => const [];
}

/// A box in Focus view, with a link, whose pictures wait to be let through.
Future<ModelWorld> _open(
  WidgetTester t, {
  Map<String, Object?> more = const {},
  bool isPageHost = false,
  PickModelPage? pickPage,
}) async {
  if (isPageHost) {
    notedLinkHost = _Host();
    addTearDown(() => notedLinkHost = null);
  }
  final folder = ModelFolder();
  final w = ModelWorld(
    t,
    folder: folder,
    fake: FakeRenderers()..holdsPictures = true,
    data: modelData(folder, rackStl(), more: {'link': _old, ...more}),
    pickPage: pickPage ?? (context, host) async => const LinkablePage(_page, ['Pages', 'Rack']),
  );
  await w.pump(window: const Size(1100, 1500));
  await w.enter();
  return w;
}

/// Hides a part, which waits for its picture: what is asked next waits too.
Future<void> _hide(ModelWorld w) async {
  w.control.setHidden(['1'], hidden: true);
  await w.settle();
  expect(w.control.edits!.isWaiting, isTrue);
}

Future<void> _end(ModelWorld w, {required bool isFlushed}) async {
  if (isFlushed) {
    w.c.commitOpenEditors();
    await w.settle();
    // The late pictures write nothing.
    await w.finishAll(isLate: true);
  } else {
    await w.finishAll();
  }
}

ModelView _viewOf(ModelTurn turn) => ModelView.tryOf(turn: turn, center: (x: 20, y: 15, z: 5), span: 50)!;

final _field = find.widgetWithText(TextField, 'Web address');

// The open menu of a dropdown.
final _menu = find.byWidgetPredicate((widget) => widget.runtimeType.toString().startsWith('_DropdownMenu<'));

void _keptBoth(ModelWorld w) {
  expect(w.record.hasRecordedConflicts, isTrue);
  expect(w.control.notice, _both);
}

void _plain(ModelWorld w) {
  expect(w.record.hasRecordedConflicts, isFalse);
  expect(w.control.notice, isNot(_both));
}

void main() {
  final edits =
      <(String, void Function(ModelWorld), ModelOutcome Function(ModelCommands), Object? Function(ModelData))>[
        ('title', (w) => w.control.setTitle('Mine'), (c) => c.setTitle('Theirs'), (d) => d.title),
        ('link', (w) => w.control.setLink(_mine), (c) => c.setLink(_theirs), (d) => d.linkText),
        (
          'units',
          (w) => w.control.setUnits(ModelUnits.inch),
          (c) => ModelChanged(c.data.change({'units': 'ft'}), null),
          (d) => d.json['units'],
        ),
        (
          'file unit',
          (w) => w.control.setFileUnit(ModelFileUnit.inch),
          (c) => c.setFileUnit(ModelFileUnit.cm),
          (d) => d.fileUnit,
        ),
        (
          'background',
          (w) => w.control.setBackground(ModelBackground.dark),
          (c) => c.setBackground(ModelBackground.light),
          (d) => d.background,
        ),
        (
          'view',
          (w) {
            w.control.viewport.fit(ModelTurn.top);
            w.control.keepView();
          },
          (c) => c.keepView(_viewOf(ModelTurn.front)),
          (d) => d.view,
        ),
      ];
  for (final isFlushed in [false, true]) {
    final how = isFlushed ? 'put in by a flush' : 'put in with its picture';
    for (final (what, mine, theirs, of) in edits) {
      testWidgets('a waiting $what another device changed, $how: both are kept', (t) async {
        final w = await _open(t);
        await _hide(w);
        mine(w);
        await w.outside(theirs);
        final other = of(w.saved);
        await _end(w, isFlushed: isFlushed);
        _keptBoth(w);
        final versions = {
          of(w.saved),
          for (final conflict in w.record.conflicts)
            if (conflict.node?.decode() case {'noted': {'data': final Object data}}) of(ModelData.read(data)),
        };
        expect(versions, hasLength(2));
        expect(versions, contains(other));
        expect(w.saved.hidden, {'1'});
      });

      testWidgets('a waiting $what beside another change, $how: a plain edit', (t) async {
        final w = await _open(t);
        final before = of(w.saved);
        await _hide(w);
        mine(w);
        await w.outside((c) => c.setHidden(['7'], hidden: true));
        await _end(w, isFlushed: isFlushed);
        _plain(w);
        expect(of(w.saved), isNot(before));
        w.c.undo();
        await w.settle();
        expect(of(w.saved), before);
      });
    }

    testWidgets('a value the other device gave too is written once, $how', (t) async {
      final w = await _open(t);
      await _hide(w);
      w.control.setTitle('Same');
      await w.outside((c) => c.setTitle('Same'));
      await _end(w, isFlushed: isFlushed);
      expect(w.saved.title, 'Same');
      _plain(w);
    });

    testWidgets('two own links in a row behind a picture are two plain edits, $how', (t) async {
      final w = await _open(t);
      await _hide(w);
      w.control.setLink(_mine);
      w.control.setLink(_theirs);
      await _end(w, isFlushed: isFlushed);
      expect(w.saved.linkText, _theirs);
      _plain(w);
      w.c.undo();
      await w.settle();
      expect(w.saved.linkText, _mine);
      w.c.undo();
      await w.settle();
      expect(w.saved.linkText, _old);
    });

    testWidgets('a control pressed there and back behind a picture ends where it began, $how', (t) async {
      final w = await _open(t);
      await _hide(w);
      w.control.setUnits(ModelUnits.inch);
      w.control.setUnits(ModelUnits.mm);
      await _end(w, isFlushed: isFlushed);
      expect(w.saved.units, ModelUnits.mm);
      _plain(w);
      w.c.undo();
      await w.settle();
      expect(w.saved.units, ModelUnits.inch);
    });

    testWidgets('Remove behind a picture, over another device\'s address, $how: both are kept', (t) async {
      final w = await _open(t);
      await _hide(w);
      await w.tap(find.text('Remove'));
      await w.outside((c) => c.setLink(_theirs));
      await _end(w, isFlushed: isFlushed);
      _keptBoth(w);
    });

    testWidgets('a problem behind a picture is removed by what it is, not by its place, $how', (t) async {
      final w = await _open(
        t,
        more: {
          'measurements': [
            {'id': 'a', 'later': 1},
            {'id': 'b', 'later': 2},
          ],
        },
      );
      await _hide(w);
      w.control.removeProblem(w.saved.problems.first);
      await w.outsideData(
        w.saved.change({
          'measurements': [
            {'id': 'b', 'later': 2},
            {'id': 'a', 'later': 1},
          ],
        }),
      );
      await _end(w, isFlushed: isFlushed);
      expect(
        [for (final entry in w.saved.entries) entry.json],
        [
          {'id': 'b', 'later': 2},
        ],
      );
    });

    testWidgets('a problem another device removed takes no other with it, $how', (t) async {
      final w = await _open(
        t,
        more: {
          'measurements': [
            {'id': 'a', 'later': 1},
            {'id': 'b', 'later': 2},
          ],
        },
      );
      await _hide(w);
      w.control.removeProblem(w.saved.problems.first);
      await w.outsideData(
        w.saved.change({
          'measurements': [
            {'id': 'b', 'later': 2},
          ],
        }),
      );
      await _end(w, isFlushed: isFlushed);
      expect(w.saved.entries, hasLength(1));
      expect(w.folder.notices, [_dropped]);
    });
  }

  group('Change is opened, then another device gives an address:', () {
    Future<ModelWorld> changed(WidgetTester t) async {
      final w = await _open(t, isPageHost: true);
      await w.tap(find.text('Change'));
      await w.outside((c) => c.setLink(_theirs));
      return w;
    }

    testWidgets('saved untouched, it stays theirs', (t) async {
      final w = await changed(t);
      await w.tap(find.text('Save link'));
      expect(w.saved.linkText, _theirs);
      _plain(w);
      expect(_field, findsNothing);
      expect(w.c.canUndo, isFalse);
    });

    testWidgets('typed and saved, both are kept', (t) async {
      final w = await changed(t);
      await t.enterText(_field, _mine);
      await w.tap(find.text('Save link'));
      _keptBoth(w);
    });

    testWidgets('a page chosen, both are kept', (t) async {
      final w = await changed(t);
      await w.tap(find.text('Choose page'));
      _keptBoth(w);
    });

    testWidgets('typed and left, both are kept', (t) async {
      final w = await changed(t);
      await t.enterText(_field, _mine);
      await w.leave();
      _keptBoth(w);
    });

    testWidgets('left untouched, it stays theirs', (t) async {
      final w = await changed(t);
      await w.leave();
      expect(w.saved.linkText, _theirs);
      _plain(w);
    });

    testWidgets('a draft keeps what it replaces while the panel is closed', (t) async {
      final w = await changed(t);
      await t.enterText(_field, _mine);
      w.module.panel.toggle();
      await w.settle();
      w.module.panel.toggle();
      await w.settle();
      await w.tap(find.text('Save link'));
      _keptBoth(w);
    });

    testWidgets('a field closed untouched with the panel is forgotten', (t) async {
      final w = await changed(t);
      w.module.panel.toggle();
      await w.settle();
      w.module.panel.toggle();
      await w.settle();
      expect(_field, findsNothing);
      await w.tap(find.text('Change'));
      await t.enterText(_field, _mine);
      await w.tap(find.text('Save link'));
      expect(w.saved.linkText, _mine);
      _plain(w);
    });
  });

  for (final isLink in [false, true]) {
    testWidgets('a ${isLink ? 'link' : 'title'} typed while an own one waits is a plain edit after it', (t) async {
      final w = await _open(t);
      await _hide(w);
      if (isLink) {
        w.control.setLink(_theirs);
        await w.tap(find.text('Change'));
        await t.enterText(_field, _mine);
      } else {
        w.control.setTitle('First');
        await t.enterText(find.widgetWithText(TextField, 'Title'), 'Second');
      }
      await w.finishAll();
      w.c.commitOpenEditors();
      await w.settle();
      expect(isLink ? w.saved.linkText : w.saved.title, isLink ? _mine : 'Second');
      _plain(w);
      w.c.undo();
      await w.settle();
      expect(isLink ? w.saved.linkText : w.saved.title, isLink ? _theirs : 'First');
    });
  }

  testWidgets('an untouched field takes the own address that waited', (t) async {
    final w = await _open(t);
    await _hide(w);
    w.control.setLink(_mine);
    await w.tap(find.text('Change'));
    await w.finishAll();
    expect(find.widgetWithText(TextField, _mine), findsOneWidget);
    await w.tap(find.text('Save link'));
    expect(w.saved.linkText, _mine);
  });

  testWidgets('undo and redo close a field nothing was typed in', (t) async {
    final w = await _open(t);
    w.control.setLink(_mine);
    await w.settle();
    await w.tap(find.text('Change'));
    w.c.undo();
    await w.settle();
    expect(_field, findsNothing);
    await w.tap(find.text('Change'));
    w.c.redo();
    await w.settle();
    expect(_field, findsNothing);
    expect(w.saved.linkText, _mine);
  });

  testWidgets('a field stays open after what is typed in it was committed by a save', (t) async {
    final w = await _open(t);
    await w.tap(find.text('Change'));
    await t.enterText(_field, _mine);
    w.c.commitOpenEditors();
    await w.settle();
    expect(w.saved.linkText, _mine);
    await t.enterText(_field, '$_mine/2');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.linkText, '$_mine/2');
    _plain(w);
  });

  group('half an address is typed,', () {
    const half = 'https://exa mple';
    final typed = find.widgetWithText(TextField, half);

    Future<ModelWorld> halfTyped(WidgetTester t) async {
      final w = await _open(t);
      w.control.setTitle('Mine');
      await w.settle();
      await w.tap(find.text('Change'));
      await t.enterText(_field, half);
      await w.settle();
      return w;
    }

    testWidgets('then Undo: the field stays as it is, and Redo works', (t) async {
      final w = await halfTyped(t);
      w.c.undo();
      await w.settle();
      expect(w.saved.title, isNot('Mine'));
      expect(typed, findsOneWidget);
      expect(w.c.hasOpenEditorCommits, isFalse, reason: 'Redo is off while an editor has something to commit');
      w.c.redo();
      await w.settle();
      expect(w.saved.title, 'Mine');
      expect(typed, findsOneWidget);
      await t.enterText(_field, _mine);
      w.c.commitOpenEditors();
      await w.settle();
      expect(w.saved.linkText, _mine);
      _plain(w);
    });

    for (final isFlushed in [false, true]) {
      final how = isFlushed ? ' after a save' : '';
      testWidgets('then the panel is closed$how: it is there when the panel opens', (t) async {
        final w = await halfTyped(t);
        if (isFlushed) w.c.commitOpenEditors();
        w.module.panel.toggle();
        await w.settle();
        w.module.panel.toggle();
        await w.settle();
        expect(typed, findsOneWidget);
        expect(w.saved.linkText, _old);
      });

      testWidgets('then the view is left$how: it is forgotten', (t) async {
        final w = await halfTyped(t);
        if (isFlushed) w.c.commitOpenEditors();
        await w.leave();
        expect(w.c.hasOpenEditorCommits, isFalse);
        await w.enter();
        expect(_field, findsNothing);
        expect(w.saved.linkText, _old);
      });
    }
  });

  group('Change on a page link shows an empty field:', () {
    Future<ModelWorld> changed(WidgetTester t) async {
      final w = await _open(t, more: {'link': notedPageLink(_page)});
      await w.tap(find.text('Change'));
      expect(t.widget<TextField>(_field).controller!.text, isEmpty);
      return w;
    }

    testWidgets('saved untouched, the link stays', (t) async {
      final w = await changed(t);
      await w.tap(find.text('Save link'));
      expect(w.saved.linkText, notedPageLink(_page));
      expect(_field, findsNothing);
      expect(w.c.canUndo, isFalse);
    });

    for (final isFlushed in [false, true]) {
      testWidgets('typed in and cleared${isFlushed ? ', then a save of the page' : ''}, it is removed', (t) async {
        final w = await changed(t);
        await t.enterText(_field, 'x');
        await t.enterText(_field, '');
        if (isFlushed) w.c.commitOpenEditors();
        await w.settle();
        expect(w.saved.linkText, notedPageLink(_page));
        await w.tap(find.text('Save link'));
        expect(w.saved.linkText, isEmpty);
        expect(_field, findsNothing);
        w.c.undo();
        await w.settle();
        expect(w.saved.linkText, notedPageLink(_page));
      });
    }
  });

  group('while a page is picked,', () {
    late Completer<LinkablePage?> picked;

    Future<ModelWorld> picking(WidgetTester t, {String? typed}) async {
      picked = Completer();
      final w = await _open(t, isPageHost: true, pickPage: (context, host) => picked.future);
      await w.tap(find.text('Change'));
      if (typed != null) await t.enterText(_field, typed);
      await w.tap(find.text('Choose page'));
      return w;
    }

    Future<void> answer(ModelWorld w, LinkablePage? page) async {
      picked.complete(page);
      await w.settle();
    }

    const page = LinkablePage(_page, ['Pages', 'Rack']);

    testWidgets('another device\'s undo gives an address: both are kept', (t) async {
      final w = await picking(t);
      await w.outside((c) => c.setLink(_theirs), isUndo: true);
      await answer(w, page);
      _keptBoth(w);
      expect(_field, findsNothing);
    });

    testWidgets('another device\'s undo gives an address, and none is picked: it stays', (t) async {
      final w = await picking(t);
      await w.outside((c) => c.setLink(_theirs), isUndo: true);
      final record = w.record;
      await answer(w, null);
      expect(w.record, same(record));
      expect(w.saved.linkText, _theirs);
      // Nothing is held any more: the next undo closes the field.
      await w.outside((c) => c.setLink(_old), isUndo: true);
      expect(_field, findsNothing);
    });

    testWidgets('a picker that fails holds nothing', (t) async {
      picked = Completer();
      Future<LinkablePage?> fails(BuildContext context, NotedLinkHost host) async {
        await picked.future;
        throw StateError('no picker');
      }

      final w = await _open(t, isPageHost: true, pickPage: fails), errors = <Object>[];
      await w.tap(find.text('Change'));
      final choose = t.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Choose page'));
      runZonedGuarded(() => choose.onPressed!(), (error, _) => errors.add(error));
      await answer(w, null);
      expect(errors.single, isStateError);
      expect(_field, findsOneWidget);
      await w.outside((c) => c.setLink(_theirs), isUndo: true);
      expect(_field, findsNothing);
      expect(w.saved.linkText, _theirs);
    });

    testWidgets('the own typed address is saved: the page replaces it, a plain edit', (t) async {
      final w = await picking(t, typed: _mine);
      w.c.commitOpenEditors();
      await w.settle();
      expect(w.saved.linkText, _mine);
      await answer(w, page);
      expect(w.saved.linkText, notedPageLink(_page));
      _plain(w);
    });

    testWidgets('the panel is closed: nothing is written, and nothing is held', (t) async {
      final w = await picking(t);
      w.module.panel.toggle();
      await w.settle();
      w.module.panel.toggle();
      await w.settle();
      await w.tap(find.text('Change'));
      await w.outside((c) => c.setLink(_theirs), isUndo: true);
      expect(_field, findsNothing);
      final record = w.record;
      await answer(w, page);
      expect(w.record, same(record));
    });
  });

  group('while the menu of the file\'s unit is open,', () {
    Future<ModelWorld> opened(WidgetTester t, {bool isWaiting = false, bool hasUnit = true}) async {
      final w = await _open(t, more: {if (!hasUnit) 'fileUnit': null});
      if (isWaiting) {
        await _hide(w);
        w.control.setFileUnit(ModelFileUnit.cm);
      }
      await w.tap(find.byType(DropdownButton<ModelFileUnit>));
      expect(_menu, findsOneWidget);
      return w;
    }

    testWidgets('another device gives one: both are kept', (t) async {
      final w = await opened(t);
      await w.outside((c) => c.setFileUnit(ModelFileUnit.cm));
      await w.tap(find.text('Inches').last);
      _keptBoth(w);
    });

    testWidgets('the own one that waited is saved: the choice is a plain edit', (t) async {
      final w = await opened(t, isWaiting: true);
      w.c.commitOpenEditors();
      await w.settle();
      expect(w.saved.fileUnit, ModelFileUnit.cm);
      await w.tap(find.text('Inches').last);
      expect(w.saved.fileUnit, ModelFileUnit.inch);
      _plain(w);
      await w.finishAll(isLate: true);
    });

    testWidgets('another device gives one, and none is chosen: it stays', (t) async {
      final w = await opened(t);
      await w.outside((c) => c.setFileUnit(ModelFileUnit.cm));
      final record = w.record;
      await t.tapAt(const Offset(5, 5));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await w.settle();
      expect(_menu, findsNothing);
      expect(w.record, same(record));
      // The next menu starts from what is there now.
      await w.tap(find.byType(DropdownButton<ModelFileUnit>));
      await w.tap(find.text('Inches').last);
      expect(w.saved.fileUnit, ModelFileUnit.inch);
      _plain(w);
    });

    testWidgets('another device gives the one that is chosen: no conflict', (t) async {
      final w = await opened(t);
      await w.outside((c) => c.setFileUnit(ModelFileUnit.inch));
      final record = w.record;
      await w.tap(find.text('Inches').last);
      expect(w.record, same(record));
      _plain(w);
    });

    testWidgets('over none, another device gives one this version can\'t read: both are kept', (t) async {
      final w = await opened(t, hasUnit: false);
      await w.outsideData(w.saved.change({'fileUnit': 'furlong'}));
      await w.tap(find.text('Inches').last);
      _keptBoth(w);
    });

    testWidgets('over none, another device gives one that can be read: the menu closes, and it stays', (t) async {
      final w = await opened(t, hasUnit: false);
      await w.outside((c) => c.setFileUnit(ModelFileUnit.cm));
      expect(_menu, findsNothing);
      expect(w.saved.fileUnit, ModelFileUnit.cm);
      _plain(w);
    });

    testWidgets('over none, one is chosen: a plain edit, and its undo takes it out', (t) async {
      final w = await opened(t, hasUnit: false);
      expect(w.saved.json['fileUnit'], isNull);
      await w.tap(find.text('Inches').last);
      expect(w.saved.fileUnit, ModelFileUnit.inch);
      _plain(w);
      w.c.undo();
      await w.settle();
      expect(w.saved.json['fileUnit'], isNull);
      _plain(w);
    });
  });

  testWidgets('another device\'s page link under an open field isn\'t written over by a typed address', (t) async {
    final w = await _open(t);
    await w.tap(find.text('Change'));
    await w.outside((c) => c.setLink(notedPageLink(_page)));
    await t.enterText(_field, _mine);
    await w.tap(find.text('Save link'));
    _keptBoth(w);
  });

  for (final isFlushed in [false, true]) {
    testWidgets('Show all behind a part to hide shows that one too, ${isFlushed ? 'flushed' : 'with its picture'}', (t) async {
      final w = await _open(t, more: {
        'hidden': ['0'],
      });
      await _hide(w);
      w.control.showAll();
      await _end(w, isFlushed: isFlushed);
      expect(w.saved.hidden, isEmpty);
      expect(w.saved.picture, isFlushed ? isNull : isNotNull);
      if (!isFlushed) expect(w.fake.last.pictured.last.hidden, isEmpty, reason: 'the saved picture shows all');
      w.c.undo();
      await w.settle();
      expect(w.saved.hidden, {'0', '1'});
    });
  }
}
