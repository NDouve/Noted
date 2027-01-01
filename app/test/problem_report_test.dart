// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The version in About, and Help > Report a problem.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/app_version.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/problem_log.dart';
import 'package:noted/src/problem_report.dart';
import 'package:noted/src/problem_report_dialog.dart';
import 'package:noted/src/settings_menu.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/shell_world.dart';

/// A marker in everything of the user's.
const String _mark = 'Zq7Marker';

class Zq7MarkerException implements Exception {}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 4; i++) {
    await t.pump(const Duration(milliseconds: 50));
    await t.runAsync(() => realIoPause(20));
  }
  await t.pumpAndSettle();
}

Future<void> _help(WidgetTester t, String id) async {
  await t.tap(find.byKey(const ValueKey('menu-top-Help')));
  await t.pumpAndSettle();
  await t.tap(find.byKey(ValueKey('menu-$id')));
  await _settle(t);
}

Future<void> _tap(WidgetTester t, String key) async {
  await t.tap(find.byKey(ValueKey(key)));
  await _settle(t);
}

/// Presses Save… and, while the writer's file work runs, pumps until the line
/// under the report says [line].
Future<void> _save(WidgetTester t, String line) async {
  await _tap(t, 'problem-report-save');
  final status = find.byKey(const ValueKey('problem-report-status'));
  bool says() =>
      status.evaluate().isNotEmpty &&
      t.widget<SelectableText>(status).data!.contains(line);
  for (var i = 0; i < 500 && !says(); i++) {
    await t.runAsync(() => realIoPause(10));
    await t.pump();
  }
  await t.pumpAndSettle();
}

String _shown(WidgetTester t) => t
    .widget<SelectableText>(find.byKey(const ValueKey('problem-report-text')))
    .data!;

ProblemReportFacts _facts({List<Problem> problems = const []}) =>
    ProblemReportFacts(
      version: '1.2.3 (build 4), commit abc1234',
      buildMode: 'release',
      operatingSystem: 'linux',
      operatingSystemVersion: 'Linux 6.8.0-$_mark #1 SMP $_mark',
      flutterVersion: null,
      displayScale: 1.25,
      windowWidth: 1280,
      windowHeight: 800,
      brightness: 'dark',
      settings: (
        theme: 'system',
        toolbar: 'tabs',
        contextMenu: 'list',
        sidebarWidth: 264,
        autoLockSeconds: 300,
        clipboardSeconds: 30,
        pageFolderChanged: true,
        binderFolderChanged: false,
      ),
      microsoftSignIn: false,
      modules: const [(typeId: 'noted.note', dataVersion: 1, enabled: true)],
      binders: 3,
      bindersUnavailable: 1,
      problems: problems,
    );

void main() {
  test('the report says what it was given', () {
    final report = buildProblemReport(
      _facts(
        problems: [
          Problem(
            DateTime.utc(2026, 1, 2, 3, 4, 5),
            'StateError',
            osError: 5,
            frames: const ['package:noted/a.dart:1'],
          ),
        ],
      ),
    );
    for (final line in [
      'Noted: 1.2.3 (build 4), commit abc1234',
      'System: Linux 6.8.0',
      'Flutter: unknown',
      'Display scale: 1.25',
      'Window: 1280 x 800',
      '  Default page folder: changed',
      '  Default binder folder: default',
      '  noted.note 1 on',
      'Binders: 3, unavailable: 1',
      '  2026-01-02T03:04:05Z StateError, errno = 5',
      '      package:noted/a.dart:1',
    ]) {
      expect(report, contains('$line\n'));
    }
    expect(report, isNot(contains(_mark)));
  });

  test('only a fixed system name and its numbers are taken from the version string', () {
    expect(
      describeSystem('windows', '"Windows 10 $_mark" 10.0 (Build 19045)'),
      'Windows 10.0 build 19045',
    );
    expect(
      describeSystem('macos', 'Version 14.2 (Build 23C64)'),
      'macOS 14.2 build 23C64',
    );
    expect(describeSystem('linux', 'Linux 6.18.44-$_mark'), 'Linux 6.18.44');
    expect(describeSystem('android', _mark), 'Android');
    expect(describeSystem(_mark, _mark), 'other');
  });

  test('the version is the pubspec line, with a commit only when the build has one', () {
    final v = AppVersion.parse('name: x\r\nversion: 1.2.3+4\r\n')!;
    expect(v.describe(commit: ''), '1.2.3 (build 4)');
    expect(v.describe(commit: 'abc1234'), '1.2.3 (build 4), commit abc1234');
  });

  testWidgets(
    'About, with no Microsoft account, shows the pubspec version and the licences',
    (t) async {
      final line = RegExp(
        r'^version: (\S+)\+(\S+)',
        multiLine: true,
      ).firstMatch(File('pubspec.yaml').readAsStringSync())!;
      final w = await ShellWorld.open(t);
      await _help(t, 'app.help.about');
      expect(
        t
            .widget<SelectableText>(find.byKey(const ValueKey('about-version')))
            .data,
        'Version ${line[1]} (build ${line[2]})',
      );
      await _tap(t, 'about-licences');
      expect(find.byType(LicensePage), findsOneWidget);
      await t.pageBack();
      await _settle(t);
      await _tap(t, 'about-close');
      await w.close(t);
    },
  );

  testWidgets(
    'the settings gear offers About in every build, and the report only on a phone or tablet',
    (t) async {
      final dir = Directory.systemTemp.createTempSync('noted_report_gear');
      final nb = Notebook(
        PageStore(Directory('${dir.path}/pages')..createSync()),
        buildModules(),
      );
      Future<void> open() async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SettingsMenu(settings: AppSettings(null), notebook: nb),
            ),
          ),
        );
        await t.tap(find.byKey(const ValueKey('settings-menu')));
        await t.pumpAndSettle();
      }

      await open();
      expect(find.byKey(const ValueKey('settings-about')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-report-problem')),
        findsNothing,
      );
      await t.pumpWidget(const SizedBox());

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await open();
        await _tap(t, 'settings-report-problem');
        expect(_shown(t), contains('Noted problem report'));
        expect(
          find.byKey(const ValueKey('problem-report-copy')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('problem-report-save')), findsNothing);
        // Only what is offered here is named.
        expect(
          find.text(
            'Noted never sends this by itself. Read it, then copy it and add it to your report.',
          ),
          findsOneWidget,
        );
        await t.pumpWidget(const SizedBox());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      await t.runAsync(() async {
        nb.dispose();
        await deleteTestFolder(dir);
      });
    },
  );

  testWidgets(
    'Help opens the report; Copy and Save give exactly the text shown',
    (t) async {
      String? clipboard;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final picker = problemReportSavePicker;
      addTearDown(() => problemReportSavePicker = picker);
      final w = await ShellWorld.open(t);
      String? suggested;
      // Outside the world's folder, which holds the settings: refused.
      final out = Directory.systemTemp.createTempSync('noted_report_out');
      addTearDown(() => out.deleteSync(recursive: true));
      final file = File('${out.path}/report.txt');
      problemReportSavePicker = (name) async {
        suggested = name;
        return file.path;
      };

      await _help(t, 'app.help.reportProblem');
      expect(
        find.text(
          'Noted never sends this by itself. Read it, then copy or save it and add it to your report.',
        ),
        findsOneWidget,
      );
      final text = _shown(t);
      expect(text, startsWith('Noted problem report\n'));
      await _tap(t, 'problem-report-copy');
      expect(clipboard, text);
      expect(find.text('Copied.'), findsOneWidget);
      await _save(t, 'Saved');
      expect(suggested, 'noted-problem-report.txt');
      expect(file.readAsStringSync(), text);
      expect(find.text('Saved report.txt.'), findsOneWidget);

      // A file that can't be written says so.
      final taken = Directory('${out.path}/folder.txt')..createSync();
      problemReportSavePicker = (_) async => taken.path;
      await _save(t, 'Could not write');
      expect(
        find.text('Could not write folder.txt. Nothing was saved.'),
        findsOneWidget,
      );
      expect(find.textContaining('export'), findsNothing);
      await _tap(t, 'problem-report-close');
      await w.close(t);
    },
  );

  testWidgets('a report is never saved onto a page file or into a binder', (
    t,
  ) async {
    final picker = problemReportSavePicker;
    addTearDown(() => problemReportSavePicker = picker);
    final w = await ShellWorld.open(t);
    // A binder away from the world's folder, so only its own rule refuses it.
    final folder = Directory.systemTemp.createTempSync('noted_report_binder');
    addTearDown(() => folder.deleteSync(recursive: true));
    final note = File('${folder.path}/notes.txt')..writeAsStringSync('mine\n');
    await t.runAsync(() => w.nb.addBinder(folder.path));
    await _settle(t);
    final page = Directory('${w.dir.path}/pages')
        .listSync()
        .whereType<File>()
        .firstWhere((f) => f.path.endsWith(PageStore.extension));

    await _help(t, 'app.help.reportProblem');
    for (final target in [page, note]) {
      final before = target.readAsBytesSync();
      problemReportSavePicker = (_) async => target.path;
      await _save(t, 'Choose a place');
      expect(target.readAsBytesSync(), before, reason: target.path);
      expect(
        find.text("Choose a place outside Noted's folders."),
        findsOneWidget,
      );
    }
    await _tap(t, 'problem-report-close');
    await w.close(t);
  });

  testWidgets('a report is never saved under a page file name, anywhere', (
    t,
  ) async {
    final picker = problemReportSavePicker;
    addTearDown(() => problemReportSavePicker = picker);
    final w = await ShellWorld.open(t);
    // Outside every folder Noted knows.
    final out = Directory.systemTemp.createTempSync('noted_report_canvas');
    addTearDown(() => out.deleteSync(recursive: true));
    await _help(t, 'app.help.reportProblem');
    // Windows writes the second name as the file without the dot and space.
    for (final name in ['Notes.CANVAS', 'Other.canvas. ']) {
      final page = File('${out.path}/$name')..writeAsStringSync('mine\n');
      problemReportSavePicker = (_) async => page.path;
      await _save(t, "doesn't end in .canvas");
      expect(page.readAsStringSync(), 'mine\n', reason: name);
      expect(
        find.text("Choose a name that doesn't end in .canvas."),
        findsOneWidget,
      );
    }
    expect(out.listSync(), hasLength(2));
    await _tap(t, 'problem-report-close');
    await w.close(t);
  });

  test('a saved report never speaks of exporting', () {
    for (final (writer, shown) in [
      ('Exported r.txt.', 'Saved r.txt.'),
      (
        'Could not write r.txt. Nothing was exported.',
        'Could not write r.txt. Nothing was saved.',
      ),
      (
        'r.txt was replaced by another app meanwhile. Nothing was exported. Also kept as a.',
        'r.txt was replaced by another app meanwhile. Nothing was saved. Also kept as a.',
      ),
      (
        'r.txt may have been exported, but another app changed it meanwhile. Check it before exporting again.',
        'r.txt may have been saved, but another app changed it meanwhile. Check it before saving again.',
      ),
    ]) {
      expect(problemReportSaveMessage(writer), shown);
    }
  });

  testWidgets('the line a button leaves is in view on a small window', (
    t,
  ) async {
    final picker = problemReportSavePicker;
    addTearDown(() => problemReportSavePicker = picker);
    final opener = problemReportOpener;
    addTearDown(() => problemReportOpener = opener);
    problemReportOpener = (_) async => false;
    final dir = Directory.systemTemp.createTempSync('noted_report_line');
    addTearDown(() => dir.deleteSync(recursive: true));
    problemReportSavePicker = (_) async => '${dir.path}/report.txt';
    t.view.physicalSize = const Size(480, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    for (final (button, line) in [
      ('problem-report-copy', 'Copied.'),
      ('problem-report-save', 'Saved report.txt.'),
      ('problem-report-issue', problemIssueUrl),
      ('problem-report-save', "Choose a place outside Noted's folders."),
    ]) {
      final refuse = line.startsWith('Choose');
      await t.pumpWidget(
        MaterialApp(
          theme: buildNotedTheme(Brightness.light),
          home: Scaffold(
            body: ProblemReportDialog(
              key: UniqueKey(),
              report: Future.value(buildProblemReport(_facts())),
              roots: () => refuse ? [dir.path] : const [],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      if (button == 'problem-report-save') {
        await _save(t, line);
      } else {
        await _tap(t, button);
      }
      final status = find.byKey(const ValueKey('problem-report-status'));
      expect(t.widget<SelectableText>(status).data, contains(line));
      final shown = t.getRect(status);
      final view = t.getRect(
        find
            .ancestor(of: status, matching: find.byType(SingleChildScrollView))
            .first,
      );
      expect(shown.top, greaterThanOrEqualTo(view.top), reason: line);
      expect(shown.bottom, lessThanOrEqualTo(view.bottom), reason: line);
      expect(view.bottom, lessThanOrEqualTo(600), reason: line);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a report longer than its box shows where it is, before any scroll', (t) async {
    final long = [for (var i = 0; i < 200; i++) 'line $i'].join('\n');
    await t.pumpWidget(
      MaterialApp(
        theme: buildNotedTheme(Brightness.light),
        home: Scaffold(
          body: ProblemReportDialog(report: Future.value(long), roots: () => const []),
        ),
      ),
    );
    await t.pumpAndSettle();
    final bar = find.ancestor(
      of: find.byKey(const ValueKey('problem-report-text')),
      matching: find.byType(Scrollbar),
    ).first;
    // The thumb's colour has some opacity: it is painted, not faded out.
    expect(
      find.descendant(of: bar, matching: find.byType(CustomPaint)).first,
      paints..something((method, arguments) {
        if (method != #drawRect && method != #drawRRect) return false;
        return (arguments.last as Paint).color.a > 0;
      }),
    );
  });

  testWidgets('the issue page is opened with nothing in its address', (
    t,
  ) async {
    final opener = problemReportOpener;
    addTearDown(() => problemReportOpener = opener);
    final opened = <Uri>[];
    var works = true;
    problemReportOpener = (url) async {
      opened.add(url);
      return works;
    };
    final w = await ShellWorld.open(t);
    await _help(t, 'app.help.reportProblem');
    await _tap(t, 'problem-report-issue');
    expect(
      [for (final u in opened) u.toString()],
      ['https://github.com/NDouve/Noted/issues/new'],
    );
    expect(opened.single.hasQuery, isFalse);
    expect(opened.single.hasFragment, isFalse);
    expect(find.byKey(const ValueKey('problem-report-status')), findsNothing);
    works = false;
    await _tap(t, 'problem-report-issue');
    expect(find.textContaining("Couldn't open the browser."), findsOneWidget);
    await _tap(t, 'problem-report-close');
    await w.close(t);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'the report fits a 480 wide window at 200% text, ${brightness.name}',
      (t) async {
        t.view.physicalSize = const Size(480, 600);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await t.pumpWidget(
          MaterialApp(
            theme: buildNotedTheme(brightness),
            home: Scaffold(
              body: ProblemReportDialog(
                report: Future.value(buildProblemReport(_facts())),
                roots: () => const [],
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(_shown(t), contains('Noted problem report'));
        await t.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'a report from a notebook full of marked names, with marked failures, holds none of them',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      late Directory dir;
      late Notebook nb;
      late AppSettings settings;
      await t.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('noted_report_$_mark');
        final pages = Directory('${dir.path}/$_mark-pages')..createSync();
        settings = AppSettings(
          File('${dir.path}/settings.json'),
          profileMarker: File('${dir.path}/binders.json'),
        );
        nb = Notebook(
          PageStore(pages),
          buildModules(),
          bindersFile: File('${dir.path}/binders.json'),
          settings: settings,
          saveDelay: Duration.zero,
        );
        await nb.loadChecked();
        await nb.rename(nb.currentId!, '$_mark title');
        await nb.setDefaultPageFolder(
          (await Directory('${dir.path}/$_mark-folder').create()).path,
        );
        await nb.setDefaultBinderFolder(
          (await Directory('${dir.path}/$_mark-binders').create()).path,
        );
        final binder = await nb.createBinder(name: '$_mark binder');
        final page = await nb.createPage(binderPath: binder.path);
        await nb.rename(page, '$_mark second');
        await nb.open(page);
        await File('${binder.path}/$_mark-file.pdf').writeAsString(_mark);
        // A second binder, in a folder with a marked name.
        await nb.addBinder(
          (await Directory('${dir.path}/$_mark-other').create()).path,
        );
      });
      BoxRecord box(String id, String type, Map<String, Object?> data) =>
          BoxRecord.create(
            id: id,
            typeId: type,
            dataVersion: 1,
            bounds: const Bounds(100, 200, 300, 200),
            data: RawJson.encode(data),
            snapshotText: '$_mark snapshot',
            rev: 'r-$id',
          );
      await t.pumpWidget(NotedApp(notebook: nb, settings: settings));
      await _settle(t);
      nb.current!.insertBox(
        shellNote('n1', '$_mark text https://$_mark.example'),
      );
      nb.current!.insertBox(
        box('f1', 'noted.file', {'name': '$_mark-attachment.zip'}),
      );
      nb.current!.insertBox(
        box('a1', 'noted.ai', {
          'label': '$_mark label',
          'alias': '$_mark-alias',
        }),
      );
      nb.current!.insertBox(box('u1', 'zz.$_mark', {'title': _mark}));
      await _settle(t);

      final flutter = FlutterError.onError;
      final printer = debugPrint;
      FlutterError.onError = (_) {};
      debugPrint = (String? _, {int? wrapWidth}) {};
      problemLog.clear();
      final restore = installProblemLog();
      try {
        final path = '${dir.path}/$_mark-file.pdf';
        FlutterError.onError!(
          FlutterErrorDetails(
            exception: FormatException('$_mark message', _mark),
            stack: StackTrace.fromString(
              '#0      $_mark ($path:1:2)\n#1      f (package:noted/main.dart:1:2)',
            ),
          ),
        );
        try {
          File('$path/$_mark').readAsStringSync();
        } on FileSystemException catch (e, s) {
          PlatformDispatcher.instance.onError!(e, s);
          debugPrint('Saving page $path failed: $e\n$s');
        }
        PlatformDispatcher.instance.onError!(
          Zq7MarkerException(),
          StackTrace.current,
        );
        debugPrint('$_mark: $path');
      } finally {
        restore();
        FlutterError.onError = flutter;
        debugPrint = printer;
      }
      addTearDown(problemLog.clear);

      await _help(t, 'app.help.reportProblem');
      final report = _shown(t);
      final lower = report.toLowerCase();
      expect(lower, isNot(contains(_mark.toLowerCase())));
      // Not an empty report that would hold nothing anyway.
      for (final part in [
        'FormatException\n      package:noted/main.dart:1\n',
        'PathNotFoundException, errno = ',
        'other error\n',
        'log: Saving page, errno = ',
        'Default page folder: changed',
        'Default binder folder: changed',
        'Binders: 2, unavailable: 0',
        'noted.note 1 on',
      ]) {
        expect(report, contains(part));
      }
      final env = Platform.environment;
      for (final private in [
        env['USER'],
        env['USERNAME'],
        Platform.localHostname,
        env['HOME'],
        env['USERPROFILE'],
      ]) {
        if (private == null || private.isEmpty) continue;
        expect(
          RegExp(
            '(?<![A-Za-z0-9])${RegExp.escape(private)}(?![A-Za-z0-9])',
            caseSensitive: false,
          ).hasMatch(report),
          isFalse,
          reason: private,
        );
      }
      for (final piece
          in dir.path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty)) {
        expect(report, isNot(contains('/$piece')));
        expect(report, isNot(contains('\\$piece')));
      }
      await _tap(t, 'problem-report-close');
      await t.pumpWidget(const SizedBox());
      await settleNotebooks(tester: t, under: dir);
      await t.runAsync(() async {
        nb.dispose();
        await deleteTestFolder(dir);
      });
    },
  );
}
