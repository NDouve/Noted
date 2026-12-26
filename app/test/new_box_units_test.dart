// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The units a new box that measures starts with: this device's setting, and
// that it is only ever used for a new, empty plan.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/encrypted_access_service.dart' show appEncryptedAccess;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/settings_menu.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

const String _metric = '{"v":1,"units":"metric"}';
const String _imperial = '{"v":1,"units":"imperial","display":{"feetInches":true}}';

String _textOf(CanvasNode box) => (box as BoxRecord).data!.text;

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_new_box_units');
    file = File('${dir.path}/settings.json');
  });
  tearDown(() => deleteTestFolder(dir));

  group('the setting', () {
    test('is Metric until Imperial is chosen, and nothing is written', () {
      expect(AppSettings(null).newBoxUnits, UnitSystem.metric);
      expect(AppSettings(file).newBoxUnits, UnitSystem.metric);
      expect(file.existsSync(), isFalse);
    });

    test('is saved, told and read again', () {
      final settings = AppSettings(file);
      var told = 0;
      settings.addListener(() => told++);
      settings.newBoxUnits = UnitSystem.imperial;
      settings.newBoxUnits = UnitSystem.imperial;
      expect((settings.newBoxUnits, told), (UnitSystem.imperial, 1));
      expect(jsonDecode(file.readAsStringSync()), {'format': 1, 'theme': 'system', 'newBoxUnits': 'imperial'});
      expect(AppSettings(file).newBoxUnits, UnitSystem.imperial);
      settings.theme = ThemeSetting.dark;
      expect(AppSettings(file).newBoxUnits, UnitSystem.imperial);
      settings.newBoxUnits = UnitSystem.metric;
      expect(AppSettings(file).newBoxUnits, UnitSystem.metric);
    });

    test('that is damaged reads as Metric, and the other fields are kept', () {
      for (final damaged in ['"furlong"', '"Imperial"', '7', 'null', 'true', '["imperial"]', '{"imperial":1}']) {
        file.writeAsStringSync('{"format":1,"newBoxUnits":$damaged,"future":true}');
        final settings = AppSettings(file);
        expect(settings.newBoxUnits, UnitSystem.metric, reason: damaged);
        settings.newBoxUnits = UnitSystem.imperial;
        final saved = jsonDecode(file.readAsStringSync()) as Map;
        expect((saved['newBoxUnits'], saved['future']), ('imperial', true), reason: damaged);
      }
      file.writeAsStringSync('{ nope');
      expect(AppSettings(file).newBoxUnits, UnitSystem.metric);
    });
  });

  test('the app gives it to the Plan box, at once', () async {
    final settings = AppSettings(file);
    final nb = buildAppNotebook(
      settings: settings,
      pagesDirectory: Directory('${dir.path}/pages')..createSync(),
      bindersFile: File('${dir.path}/binders.json'),
    );
    addTearDown(() {
      nb.dispose();
      appEncryptedAccess = null;
    });
    final codec = nb.modules.codecs.codecFor(PlanCodec.id)!;
    expect(jsonEncode(codec.encode(codec.create())), _metric);
    settings.newBoxUnits = UnitSystem.imperial;
    expect(jsonEncode(codec.encode(codec.create())), _imperial);
    settings.newBoxUnits = UnitSystem.metric;
    expect(jsonEncode(codec.encode(codec.create())), _metric);
  });

  testWidgets('it decides what Insert makes, and changes no plan there is', (t) async {
    final settings = AppSettings(null);
    final page = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
    final c = CanvasController(page, buildModules(newBoxUnits: () => settings.newBoxUnits));
    addTearDown(c.dispose);
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final key = GlobalKey<PageCanvasState>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PageCanvas(key: key, controller: c)),
      ),
    );
    Future<BoxRecord> insert() async {
      final had = {for (final node in c.page.nodes) node.id};
      key.currentState!.commands[PlanCommandIds.insert]!.run();
      await t.pump();
      await t.pump();
      return c.page.nodes.whereType<BoxRecord>().singleWhere((node) => !had.contains(node.id));
    }

    final first = await insert();
    settings.newBoxUnits = UnitSystem.imperial;
    final second = await insert();
    expect((_textOf(first), _textOf(second)), (_metric, _imperial));
    expect(second.snapshotText, contains('imperial'));
    settings.newBoxUnits = UnitSystem.metric;
    await t.pump();
    expect((_textOf(c.page.node(first.id)!), _textOf(c.page.node(second.id)!)), (_metric, _imperial));
    // A box that comes from elsewhere, as a pasted one does.
    settings.newBoxUnits = UnitSystem.imperial;
    final other = createBox(const PlanCodec(), const Bounds(900, 40, 480, 360));
    c.insertBoxes([other]);
    await t.pump();
    expect(_textOf(c.page.node(other.id)!), _metric);
    await t.pumpWidget(const SizedBox());
  });

  test('a plan that is opened again and one from a template keep their units', () async {
    final settings = AppSettings(null);
    Notebook open() => Notebook(
      PageStore(Directory('${dir.path}/pages')..createSync()),
      buildModules(newBoxUnits: () => settings.newBoxUnits),
      saveDelay: Duration.zero,
      bindersFile: File('${dir.path}/app/binders.json'),
    );
    // What is saved, and what the page shows it as.
    (String, PlanUnits) only(Notebook nb) {
      final box = nb.current!.page.nodes.single as BoxRecord;
      final live = nb.modules.codecs.resolve(box) as LiveBox;
      return (_textOf(box), (live.data! as PlanData).units);
    }

    const metric = (_metric, PlanUnits.metric);
    var nb = open();
    await nb.load();
    final page = nb.currentId!;
    nb.current!.insertBox(createBox(nb.modules.codecs.codecFor(PlanCodec.id)!, const Bounds(40, 40, 480, 360)));
    final template = await nb.savePageAsTemplate(page, name: 'Plan');
    await nb.flush();
    nb.dispose();

    settings.newBoxUnits = UnitSystem.imperial;
    nb = open();
    await nb.load();
    await nb.open(page);
    expect(only(nb), metric);
    final made = await nb.createPageFromTemplate(template);
    expect((nb.currentId, only(nb)), (made, metric));
    await nb.flush();
    nb.dispose();
  });

  testWidgets('the gear menu offers it, and shows the one in use', (t) async {
    final settings = AppSettings(null);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: SettingsMenu(settings: settings))));
    Future<void> open() async {
      await t.tap(find.byKey(const ValueKey('settings-menu')));
      await t.pumpAndSettle();
      expect(find.text('Units for new plans, 3D models and photo comparisons'), findsOneWidget);
    }

    bool isChecked(UnitSystem s) => find
        .descendant(of: find.byKey(ValueKey('new-box-units-${s.value}')), matching: find.byIcon(Icons.check_rounded))
        .evaluate()
        .isNotEmpty;

    await open();
    expect([for (final s in UnitSystem.values) isChecked(s)], [true, false]);
    await t.tap(find.text('Imperial'));
    await t.pumpAndSettle();
    expect(settings.newBoxUnits, UnitSystem.imperial);
    await open();
    expect([for (final s in UnitSystem.values) isChecked(s)], [false, true]);
    await t.tap(find.text('Metric'));
    await t.pumpAndSettle();
    expect(settings.newBoxUnits, UnitSystem.metric);
  });
}
