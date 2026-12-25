// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/noted_box_map.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_import_dialog_support.dart';
import 'map_import_support.dart';
import 'reader_support.dart';

Given survey() => Given('survey.kml', fixture('survey.kml'));
List<Given> lost() => shapefile('polygons-state-plane', without: {'prj'});

Future<void> press(ImportWorld w, LogicalKeyboardKey key) async {
  await w.t.sendKeyEvent(key);
  await w.settle();
}

/// Enter in a text field, which reaches it as its input action.
Future<void> enterInField(ImportWorld w) async {
  await w.t.testTextInput.receiveAction(TextInputAction.done);
  await w.settle();
}

/// Whether the focus is on [finder] or inside it.
bool hasFocus(WidgetTester t, Finder finder) {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  final target = finder.evaluate().single;
  var inside = context == target;
  context.visitAncestorElements((element) {
    inside = inside || element == target;
    return !inside;
  });
  return inside;
}

void main() {
  testWidgets('a drop shows the report, Add has the focus, and Enter adds', (t) async {
    final w = ImportWorld(t);
    await w.pump();
    await w.drop([survey()]);
    expect(find.text(MapImportText.reportTitle), findsOneWidget);
    expect(find.text('survey'), findsOneWidget);
    expect(find.text('Coordinates: WGS84, as in every KML file.'), findsOneWidget);
    expect(hasFocus(t, w.button(MapImportText.add)), isTrue);
    expect(w.page.store.puts, 0);

    await press(w, LogicalKeyboardKey.enter);
    expect(find.byType(Dialog), findsNothing);
    expect(w.end, isA<MapImportAdded>());
    expect(w.page.saved.layers.single.name, 'survey');
    expect(w.page.store.notices, ['1 layer added to the map.']);
    expect(w.importer.isImporting, isFalse);
  });

  testWidgets('Escape cancels at the report, and nothing is stored', (t) async {
    final w = ImportWorld(t);
    await w.pump();
    await w.drop([survey()]);
    await press(w, LogicalKeyboardKey.escape);
    expect(find.byType(Dialog), findsNothing);
    expect(w.end, isA<MapImportCanceled>());
    expect((w.page.store.puts, w.page.saved.layers.length), (0, 0));
    expect(w.page.store.notices, isEmpty);
  });

  testWidgets('while a file is read: progress with a label, and Cancel drops the read', (t) async {
    final handle = t.ensureSemantics();
    final gate = Completer<void>(), w = ImportWorld(t);
    await w.pump();
    await w.drop([Given('survey.kml', fixture('survey.kml'), onRead: (_) => gate.future)]);
    expect(find.text('Reading survey.kml…'), findsOneWidget);
    expect(find.bySemanticsLabel(MapImportText.progress), findsWidgets);
    expect(hasFocus(t, w.button(MapImportText.cancel)), isTrue);

    await w.tap(w.button(MapImportText.cancel));
    expect(find.byType(Dialog), findsNothing);
    expect(w.ended && !w.importer.isImporting, isTrue, reason: 'nothing waits for the read');
    gate.complete();
    await w.settle();
    expect(w.page.saved.layers, isEmpty);
    handle.dispose();
  });

  testWidgets('a tap beside the dialog doesn\'t cancel it', (t) async {
    final w = ImportWorld(t);
    await w.pump();
    await w.drop([survey()]);
    await t.tapAt(const Offset(5, 5));
    await w.settle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(w.ended, isFalse);
  });

  testWidgets('a refusal says why, with Close focused', (t) async {
    final w = ImportWorld(t);
    await w.pump();
    await w.drop([Given('bad.kml', fixture('malformed.kml'))]);
    expect(find.text(MapImportText.refusedTitle), findsOneWidget);
    expect(find.textContaining('bad.kml '), findsOneWidget);
    expect(hasFocus(t, w.button(MapImportText.close)), isTrue);
    await press(w, LogicalKeyboardKey.enter);
    expect(find.byType(Dialog), findsNothing);
    expect(w.end, isA<MapImportRefused>());
  });

  testWidgets('a second import while one runs is told so, and leaves the first', (t) async {
    final w = ImportWorld(t);
    await w.pump();
    await w.drop([survey()]);
    final other = survey();
    expect(await w.importer.import(w.context, w.page.target, [other.file]), isNull);
    expect(w.page.store.notices, [MapImportText.busy]);
    expect(other.reads, 0);
    expect(find.byType(Dialog), findsOneWidget);
    await press(w, LogicalKeyboardKey.escape);
    await w.drop([survey()]);
    expect(find.text(MapImportText.reportTitle), findsOneWidget);
  });

  testWidgets('the box goes while the dialog is open: it says so at once', (t) async {
    final w = ImportWorld(t);
    await w.pump();
    await w.drop([survey()]);
    w.page.delete();
    await w.settle();
    expect(find.text(MapImportText.gone), findsOneWidget);
    expect(w.button(MapImportText.add), findsNothing);
  });

  testWidgets('a dialog closed from outside adds nothing', (t) async {
    final gate = Completer<void>(), w = ImportWorld(t);
    await w.pump();
    w.page.store.putGate = gate;
    await w.drop([survey()]);
    await w.tap(w.button(MapImportText.add));
    expect(find.text(MapImportText.addingTitle), findsOneWidget);
    expect(find.text('Saving survey.kml…'), findsOneWidget);
    Navigator.of(w.context, rootNavigator: true).pop();
    await w.settle();
    gate.complete();
    await w.settle();
    expect(w.end, isA<MapImportCanceled>());
    expect(w.page.saved.layers, isEmpty);
  });

  group('picking', () {
    testWidgets('imports what was picked', (t) async {
      final w = ImportWorld(t, pickFiles: () async => [survey().file]);
      await w.pump();
      await w.pick();
      expect(find.text('survey'), findsOneWidget);
    });

    testWidgets('nothing picked is nothing', (t) async {
      final w = ImportWorld(t, pickFiles: () async => const []);
      await w.pump();
      await w.pick();
      expect(find.byType(Dialog), findsNothing);
      expect(w.end, isA<MapImportCanceled>());
      expect(w.page.store.notices, isEmpty);
    });

    testWidgets('a picker that fails is said', (t) async {
      final w = ImportWorld(t, pickFiles: () async => throw const FileSystemException('no'));
      await w.pump();
      await w.pick();
      expect(w.page.store.notices, ['Nothing was added to the map. The files couldn’t be picked.']);
      expect(w.importer.isImporting, isFalse);
    });

    testWidgets('while the picker is open, a second import is refused', (t) async {
      final open = Completer<List<OfferedFile>>();
      final w = ImportWorld(t, pickFiles: () => open.future);
      await w.pump();
      await w.pick();
      await w.drop([survey()]);
      expect(w.page.store.notices, [MapImportText.busy]);
      expect(find.byType(Dialog), findsNothing);
      open.complete(const []);
      await w.settle();
    });
  });

  group('the question', () {
    testWidgets('starts in the search, with nothing selected, and works from the keyboard', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop(lost());
      expect(find.text(MapImportText.questionTitle), findsOneWidget);
      expect(find.text(MapImportText.question('polygons-state-plane.shp')), findsOneWidget);
      expect(hasFocus(t, w.search), isTrue);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(w.isEnabled(MapImportText.next), isFalse);
      await enterInField(w);
      expect(find.text(MapImportText.questionTitle), findsOneWidget);

      await t.enterText(w.search, '2272');
      await w.settle();
      await press(w, LogicalKeyboardKey.arrowDown);
      expect(find.text('${findMapCrs('EPSG:2272')!.name}, EPSG:2272'), findsOneWidget);
      expect(find.textContaining('Longitude -77.00000 to'), findsOneWidget);
      expect(hasFocus(t, w.search), isTrue);
      await enterInField(w);
      expect(find.text(MapImportText.reportTitle), findsOneWidget);
      expect(hasFocus(t, w.button(MapImportText.add)), isTrue);
    });

    testWidgets('the arrows move through the list and keep the row in view', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop(lost());
      for (var i = 0; i < 12; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pump();
      }
      await w.settle();
      final twelfth = w.system(mapCrsList[11].id);
      expect(twelfth.hitTestable(), findsOneWidget);
      expect(find.descendant(of: twelfth, matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
      await press(w, LogicalKeyboardKey.arrowUp);
      expect(find.text('${mapCrsList[10].name}, ${mapCrsList[10].id}'), findsOneWidget);
    });

    testWidgets('a system that can\'t hold the coordinates says why, and Continue waits', (t) async {
      final handle = t.ensureSemantics();
      final w = ImportWorld(t);
      await w.pump();
      await w.drop(lost());
      await w.tap(w.system('EPSG:4326'));
      expect(find.textContaining('has a coordinate'), findsOneWidget);
      expect(w.isEnabled(MapImportText.next), isFalse);
      expect(
        t.getSemantics(w.system('EPSG:4326')),
        isSemantics(label: 'WGS 84\nEPSG:4326', isButton: true, isSelected: true, hasTapAction: true),
      );
      handle.dispose();
    });

    testWidgets('no match says so', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop(lost());
      await t.enterText(w.search, 'nowhere at all');
      await w.settle();
      expect(find.text(MapImportText.noMatch), findsOneWidget);
      await press(w, LogicalKeyboardKey.arrowDown);
      expect(t.takeException(), isNull);
    });

    testWidgets('one box answers for all of them', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop([
        ...shapefile('polygons-state-plane', without: {'prj'}, as: 'a'),
        ...shapefile('polygons-state-plane', without: {'prj'}, as: 'b'),
      ]);
      expect(find.text(MapImportText.forAll(2)), findsOneWidget);
      await w.tap(find.byType(Checkbox));
      await w.tap(w.system('EPSG:4326'));
      await t.enterText(w.search, '2272');
      await w.settle();
      await w.tap(w.system('EPSG:2272'));
      await w.tap(w.button(MapImportText.next));
      expect(find.text(MapImportText.question('b.shp')), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing, reason: 'nothing preselected again');
      expect(find.text(MapImportText.forAll(2)), findsNothing);
    });

    testWidgets('takes a .prj through the picker', (t) async {
      final w = ImportWorld(t, pickFiles: () async => [Given('x.prj', fixture('polygons-state-plane.prj')).file]);
      await w.pump();
      await w.drop(lost());
      await w.tap(w.button(MapImportText.usePrj));
      expect(find.text(MapImportText.reportTitle), findsOneWidget);
      expect(find.textContaining('from the .prj file'), findsOneWidget);
    });

    testWidgets('a refused .prj says why, and the question stays', (t) async {
      final w = ImportWorld(t, pickFiles: () async => [text('x.prj', nad27Prj).file]);
      await w.pump();
      await w.drop(lost());
      await w.tap(w.button(MapImportText.usePrj));
      expect(find.textContaining('NAD27'), findsOneWidget);
      expect(find.text(MapImportText.questionTitle), findsOneWidget);
      expect(hasFocus(t, w.search), isTrue);
    });

    testWidgets('a selected system the search takes away is no longer chosen', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop(lost());
      await t.enterText(w.search, '2272');
      await w.settle();
      await w.tap(w.system('EPSG:2272'));
      await t.enterText(w.search, 'epsg 2272');
      await w.settle();
      expect(w.isEnabled(MapImportText.next), isTrue, reason: 'it is still in the list');

      await t.enterText(w.search, '4326');
      await w.settle();
      expect(w.isEnabled(MapImportText.next), isFalse);
      await enterInField(w);
      expect(find.text(MapImportText.questionTitle), findsOneWidget);
    });

    testWidgets('a system taken away while it is checked is dropped', (t) async {
      Completer<void>? gate;
      final w = ImportWorld(
        t,
        run: <R>(job) async {
          await gate?.future;
          return job();
        },
      );
      await w.pump();
      await w.drop(lost());
      await t.enterText(w.search, '2272');
      await w.settle();
      gate = Completer<void>();
      await press(w, LogicalKeyboardKey.arrowDown);
      await t.enterText(w.search, 'nowhere at all');
      await w.settle();
      gate.complete();
      await w.settle();
      expect(t.takeException(), isNull);
      expect(w.isEnabled(MapImportText.next), isFalse);
      expect(find.textContaining('Longitude'), findsNothing);
      await t.enterText(w.search, '2272');
      await w.settle();
      await w.tap(w.system('EPSG:2272'));
      expect(w.isEnabled(MapImportText.next), isTrue);
    });

    testWidgets('has no .prj button without a picker', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop(lost());
      expect(find.text(MapImportText.usePrj), findsNothing);
    });

    testWidgets('places one system at a time, and ends on the one selected last', (t) async {
      final gates = <Completer<void>>[];
      var holds = false;
      final w = ImportWorld(
        t,
        run: <R>(job) async {
          if (holds) {
            final gate = Completer<void>();
            gates.add(gate);
            await gate.future;
          }
          return job();
        },
      );
      await w.pump();
      await w.drop(lost());
      holds = true;
      for (var i = 0; i < 3; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pump();
      }
      expect(gates, hasLength(1));
      expect(find.text(MapImportText.checking), findsOneWidget);
      expect(w.isEnabled(MapImportText.next), isFalse);
      gates[0].complete();
      await w.settle();
      expect(gates, hasLength(2));
      expect(find.text(MapImportText.checking), findsOneWidget, reason: 'the first answer is of another row');
      gates[1].complete();
      await w.settle();
      expect(find.text(MapImportText.checking), findsNothing);
      expect(find.text('${mapCrsList[2].name}, ${mapCrsList[2].id}'), findsOneWidget);
    });
  });

  group('the keyboard after a mouse click', () {
    final windows = TargetPlatformVariant.only(TargetPlatform.windows);
    Future<void> click(ImportWorld w, Finder finder) async {
      await w.t.tap(finder, kind: PointerDeviceKind.mouse);
      await w.settle();
    }

    Future<ImportWorld> asked(WidgetTester t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop([
        ...shapefile('polygons-state-plane', without: {'prj'}, as: 'a'),
        ...shapefile('polygons-state-plane', without: {'prj'}, as: 'b'),
      ]);
      await t.enterText(w.search, '2272');
      await w.settle();
      return w;
    }

    testWidgets('on a system: the arrows and Enter still work', (t) async {
      final w = await asked(t);
      await click(w, w.system('EPSG:2272'));
      expect(hasFocus(t, w.search), isTrue);
      await press(w, LogicalKeyboardKey.arrowDown);
      await enterInField(w);
      expect(find.text(MapImportText.reportTitle), findsOneWidget);
    }, variant: windows);

    for (final (name, target) in [
      ('a system', (ImportWorld w) => w.system('EPSG:2272')),
      ('the check box', (ImportWorld w) => find.byType(Checkbox)),
      ('the words', (ImportWorld w) => find.text(MapImportText.questionTitle)),
    ]) {
      testWidgets('on $name: Escape cancels', (t) async {
        final w = await asked(t);
        await click(w, target(w));
        await press(w, LogicalKeyboardKey.escape);
        expect(find.byType(Dialog), findsNothing);
        expect(w.end, isA<MapImportCanceled>());
      }, variant: windows);
    }

    testWidgets('Escape cancels wherever the focus went', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop([survey()]);
      FocusManager.instance.primaryFocus!.unfocus();
      await w.settle();
      await press(w, LogicalKeyboardKey.escape);
      expect(find.byType(Dialog), findsNothing);
    }, variant: windows);
  });

  testWidgets('the page closes while the picker is open: no dialog, and it is said', (t) async {
    final open = Completer<List<OfferedFile>>();
    final w = ImportWorld(t, pickFiles: () => open.future);
    await w.pump();
    await w.pick();
    w.page.c.dispose();
    open.complete([survey().file]);
    await w.settle();
    expect(t.takeException(), isNull);
    expect(find.byType(Dialog), findsNothing);
    expect(w.end, isA<MapImportRefused>());
    expect(w.page.store.notices, [MapImportText.notice(MapImportText.gone)]);
    expect(w.importer.isImporting, isFalse);
  });

  group('the view ends its import', () {
    final notice = MapImportText.notice(MapImportText.closed);

    /// As from a `dispose`: the tree takes no change then.
    Future<void> leave(ImportWorld w, [MapImportTarget? target]) async {
      w.t.binding.buildOwner!.lockState(() => w.importer.cancel(target ?? w.page.target));
      await w.settle();
    }

    void expectNothingFor(ImportWorld w) {
      expect(w.t.takeException(), isNull);
      expect(w.end, isA<MapImportRefused>().having((end) => end.reason, 'reason', MapImportText.closed));
      expect(w.page.store.notices, [notice]);
      expect(w.page.saved.layers, isEmpty);
    }

    void expectNothing(ImportWorld w) {
      expectNothingFor(w);
      expect(find.byType(Dialog), findsNothing);
      expect(w.importer.isImporting, isFalse);
    }

    testWidgets('at the report: the dialog closes and it is said', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop([survey()]);
      await leave(w);
      expectNothing(w);
      expect(w.page.store.puts, 0);
    });

    testWidgets('while a file is stored', (t) async {
      final gate = Completer<void>(), w = ImportWorld(t);
      await w.pump();
      w.page.store.putGate = gate;
      await w.drop([survey()]);
      await w.tap(w.button(MapImportText.add));
      await leave(w);
      gate.complete();
      await w.settle();
      expectNothing(w);
    });

    testWidgets('before the dialog is built', (t) async {
      final w = ImportWorld(t), file = survey();
      await w.pump();
      MapImportEnd? end;
      unawaited(w.importer.import(w.context, w.page.target, [file.file]).then((value) => end = value));
      w.importer.cancel();
      await w.settle();
      expect(find.byType(Dialog), findsNothing);
      expect((end as MapImportRefused?)?.reason, MapImportText.closed);
      expect(w.page.store.notices, [notice]);
      expect(file.reads, 0);
    });

    testWidgets('while the picker is open: no dialog follows', (t) async {
      final open = Completer<List<OfferedFile>>();
      final w = ImportWorld(t, pickFiles: () => open.future);
      await w.pump();
      await w.pick();
      await leave(w);
      open.complete([survey().file]);
      await w.settle();
      expectNothing(w);
    });

    testWidgets('after the box went: it is said, though the dialog showed why', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop([survey()]);
      w.page.delete();
      await w.settle();
      await leave(w);
      expect(find.byType(Dialog), findsNothing);
      expect(w.page.store.notices, [MapImportText.notice(MapImportText.gone)]);
    });

    testWidgets('an import into another map goes on', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop([survey()]);
      await leave(w, MapPage().target);
      await leave(w, CanvasMapImportTarget(w.page.c, 'another box', attachments: w.page.store));
      expect(find.text(MapImportText.reportTitle), findsOneWidget);
      expect(w.page.store.notices, isEmpty);
    });

    testWidgets('a target made anew for the same box ends it', (t) async {
      final w = ImportWorld(t);
      await w.pump();
      await w.drop([survey()]);
      await leave(w, CanvasMapImportTarget(w.page.c, w.page.id, attachments: w.page.store));
      expectNothing(w);
    });

    testWidgets('another map can import in the same turn', (t) async {
      final w = ImportWorld(t), other = MapPage();
      await w.pump();
      await w.drop([survey()]);
      w.importer.cancel(w.page.target);
      unawaited(w.importer.import(w.context, other.target, [survey().file]));
      await w.settle();
      expect(other.store.notices, isEmpty);
      expect(find.byType(Dialog), findsOneWidget);
      expect((w.end as MapImportRefused?)?.reason, MapImportText.closed);
      await w.tap(w.button(MapImportText.add));
      expect((other.saved.layers.length, w.page.saved.layers.length), (1, 0));
    });

    testWidgets('another map can import while the first picker is open, whose answer is dropped', (t) async {
      final open = Completer<List<OfferedFile>>(), other = MapPage(), third = MapPage();
      final w = ImportWorld(t, pickFiles: () => open.future);
      await w.pump();
      await w.pick();
      await leave(w);
      MapImportEnd? end;
      unawaited(w.importer.import(w.context, other.target, [survey().file]).then((value) => end = value));
      await w.settle();
      expect(find.text(MapImportText.reportTitle), findsOneWidget);

      open.complete([survey().file]);
      await w.settle();
      expect(find.byType(Dialog), findsOneWidget);
      expectNothingFor(w);
      // The dropped import doesn't free the one that runs.
      expect(w.importer.isImporting, isTrue);
      expect(await w.importer.import(w.context, third.target, [survey().file]), isNull);
      expect(third.store.notices, [MapImportText.busy]);
      await w.tap(w.button(MapImportText.add));
      expect(end, isA<MapImportAdded>());
    });

    testWidgets('a picker that fails after it is not said to have failed', (t) async {
      final open = Completer<List<OfferedFile>>();
      final w = ImportWorld(t, pickFiles: () => open.future);
      await w.pump();
      await w.pick();
      await leave(w);
      open.completeError(const FileSystemException('no'));
      await w.settle();
      expectNothing(w);
    });
  });

  group('large text never cuts anything off', () {
    for (final (name, window) in [
      ('wide', const Size(1000, 700)),
      ('phone', const Size(390, 800)),
      ('phone with the keyboard up', const Size(390, 420)),
    ]) {
      testWidgets(name, (t) async {
        final w = ImportWorld(t, pickFiles: () async => const []);
        await w.pump(window: window, textScale: 2, touch: window.width < 500);
        await w.drop([
          ...shapefile('polygons-state-plane', without: {'prj'}, as: 'a long name of parcels in the county'),
          ...shapefile('polygons-state-plane', without: {'prj'}, as: 'b'),
        ]);
        expect(t.takeException(), isNull);
        await t.enterText(w.search, 'pennsylvania south ft');
        await w.settle();
        await w.tap(w.system('EPSG:2272'));
        expect(t.takeException(), isNull);
        await w.tap(w.button(MapImportText.next));
        expect(find.text(MapImportText.reportTitle), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.ensureVisible(w.button(MapImportText.add));
        await t.pump();
        expect(w.button(MapImportText.add).hitTestable(), findsOneWidget);
        await w.tap(w.button(MapImportText.add));
        expect(w.end, isA<MapImportAdded>());

        await w.drop([Given('bad.kml', fixture('malformed.kml'))]);
        await w.tap(w.button(MapImportText.close));
        expect(t.takeException(), isNull);
      });
    }
  });
}
