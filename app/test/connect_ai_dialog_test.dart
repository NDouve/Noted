// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/local_ai_service.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/connect_ai_dialog.dart';
import 'package:noted/src/settings_menu.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError;
import 'package:noted_mcp/noted_mcp.dart' show AliasReader, LocalAccess, NotedToolbox;

import 'support/local_ai_world.dart';

// Settings, Connect an AI, over a real notebook, store of codes and grants file
// in scratch folders.

void main() {
  late LocalAiWorld w;

  // Real IO and frames in turn, since the service's own work goes on in the
  // test's zone, until [done].
  Future<void> until(WidgetTester t, bool Function() done, String what) async {
    for (var i = 0; !done(); i++) {
      if (i > 1000) fail('timed out waiting for $what');
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump();
    }
    await t.pumpAndSettle();
  }

  Future<void> settle(WidgetTester t) => until(t, () => w.ai.loaded && !w.ai.busy, 'the setup to settle');

  Future<void> boot(WidgetTester t) async {
    await t.runAsync(() async => w = await LocalAiWorld.boot());
    addTearDown(() async {
      await t.pumpWidget(const SizedBox()); // the dialog disposes its service
      w.ai = w.service();
      await t.runAsync(w.close);
    });
  }

  Future<void> show(WidgetTester t, {Size size = const Size(900, 1600), double text = 1}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildNotedTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)),
          child: child!,
        ),
        home: Scaffold(
          body: ConnectAiDialog(key: UniqueKey(), service: w.ai),
        ),
      ),
    );
    await settle(t);
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<void> tap(WidgetTester t, String k) async {
    await t.ensureVisible(key(k));
    await t.pumpAndSettle();
    await t.tap(key(k));
    await t.pump();
    await settle(t);
  }

  String text(WidgetTester t, String k) => t.widget<Text>(key(k)).data!;
  String now(WidgetTester t, String binder) => text(t, 'connect-ai-now-$binder');
  bool selected(WidgetTester t, String k) => t.widget<ChoiceChip>(key(k)).selected;

  testWidgets('first setup: what it says, Nothing at first, and Read after Save is what the disk holds', (t) async {
    await boot(t);
    await show(t);
    for (final said in [
      "Every AI app using this computer's Noted server gets this access.",
      'Reading includes Privileged pages. Guarded pages stay private.',
      'Pages set to Open can be read in every binder, as before.',
    ]) {
      expect(find.text(said), findsOneWidget);
    }
    expect(find.textContaining('Existing codes can allow other changes'), findsOneWidget);
    expect(find.textContaining('revokes it when you take the binder away'), findsOneWidget);
    expect(find.text('Read and file to Inbox'), findsNothing);
    expect(key('connect-ai-disconnect'), findsNothing);
    expect(selected(t, 'connect-ai-none-${w.first}'), isTrue);

    await tap(t, 'connect-ai-read-${w.first}');
    expect(w.onDisk, isEmpty);
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), 'Saved.');
    expect(now(t, w.first), 'Allowed now: read');
    expect(now(t, w.second), 'Allowed now: nothing');
    expect(w.onDisk, hasLength(1));
  });

  testWidgets('a change to Nothing takes the binder away, and a failure says what is still allowed', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first]));
    await show(t);
    expect(selected(t, 'connect-ai-read-${w.first}'), isTrue);
    await tap(t, 'connect-ai-none-${w.first}');
    w.mayRestrict = false;
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), contains('nothing was saved'));
    expect(now(t, w.first), 'Allowed now: read');
    w.mayRestrict = true;
    await tap(t, 'connect-ai-save');
    expect(now(t, w.first), 'Allowed now: nothing');
    expect(w.onDisk, isEmpty);
  });

  testWidgets('a phrase is hidden, shown on demand, and never shown again; both fallbacks are saved', (t) async {
    await boot(t);
    await show(t);
    final phrase = 'connect-ai-phrase-${w.first}';
    TextField field() => t.widget<TextField>(key(phrase));
    await tap(t, 'connect-ai-read-${w.first}');
    expect(key(phrase), findsNothing);
    await tap(t, 'connect-ai-phrase-needed-${w.first}');
    expect(find.text('This applies to Open pages and to calls with a code too.'), findsOneWidget);
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), 'Type the project phrase for Work.');
    await t.enterText(key(phrase), 'quiet harbour 41');
    expect(field().obscureText, isTrue);
    await tap(t, 'connect-ai-show-${w.first}');
    expect(field().obscureText, isFalse);
    await tap(t, 'connect-ai-save');
    expect(w.onDisk.single.binding!.fallback, LocalGrantFallback.nothing);
    expect(now(t, w.first), endsWith('Without the project phrase: nothing, not even Open pages'));
    expect((field().controller!.text, field().obscureText), ('', true));
    expect(find.textContaining('quiet harbour'), findsNothing);

    final hash = w.onDisk.single.binding!.hash;
    await tap(t, 'connect-ai-without-read-${w.first}');
    await tap(t, 'connect-ai-save');
    expect((w.onDisk.single.binding!.fallback, w.onDisk.single.binding!.hash), (LocalGrantFallback.readOnly, hash));
    expect(now(t, w.first), endsWith('Without the project phrase: read only'));
  });

  testWidgets("an unavailable folder can't be chosen, and says so", (t) async {
    await boot(t);
    final sections = w.world.nb.binders;
    w.ai = w.service(binders: () => sections);
    Directory(w.second).renameSync('${w.second}-away');
    await show(t);
    expect(text(t, 'connect-ai-why-${w.second}'), "This folder can't be read now.");
    expect(t.widget<ChoiceChip>(key('connect-ai-read-${w.second}')).onSelected, isNull);
    expect(t.widget<ChoiceChip>(key('connect-ai-read-${w.first}')).onSelected, isNotNull);
    Directory('${w.second}-away').renameSync(w.second);
  });

  testWidgets("a folder without an identity can't be chosen, and the reason is the drive's", (t) async {
    await boot(t);
    debugFileIdError = 1;
    addTearDown(() => debugFileIdError = null);
    await show(t);
    expect(text(t, 'connect-ai-why-${w.first}'), startsWith("This drive can't tell Noted whether the folder is still"));
    expect(text(t, 'connect-ai-why-${w.first}'), endsWith('Open pages and codes work as before.'));
    expect(t.widget<ChoiceChip>(key('connect-ai-read-${w.first}')).onSelected, isNull);
  });

  testWidgets('a replaced folder is allowed again only by its own box', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first]));
    final sections = w.world.nb.binders;
    w.ai = w.service(binders: () => sections);
    final was = w.onDisk.single.identity;
    Directory(w.first).renameSync('${w.first}-away');
    Directory(w.first).createSync();
    File('${w.first}-away/$binderFileName').copySync('${w.first}/$binderFileName');
    await show(t);
    expect(now(t, w.first), 'Allowed now: nothing');
    await tap(t, 'connect-ai-save');
    expect(w.onDisk.single.identity, was);
    await tap(t, 'connect-ai-again-${w.first}');
    await tap(t, 'connect-ai-save');
    expect(w.onDisk.single.identity, isNot(was));
    expect(now(t, w.first), 'Allowed now: read');
  });

  testWidgets('a damaged list is said, with Start over and no Save; then binders can be chosen', (t) async {
    await boot(t);
    w.file.parent.createSync();
    w.file.writeAsStringSync('{broken');
    await show(t);
    expect(
      text(t, 'connect-ai-problem'),
      allOf(contains("can't be read"), contains('No AI has access'), contains("project phrases don't hold now")),
    );
    expect(key('connect-ai-save'), findsNothing);
    await tap(t, 'connect-ai-start-over');
    expect(key('connect-ai-problem'), findsNothing);
    expect(key('connect-ai-save'), findsOneWidget);
    expect(text(t, 'connect-ai-message'), contains('The damaged file was kept'));
  });

  testWidgets('a list a newer Noted made offers no change', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first]));
    final json = jsonDecode(w.file.readAsStringSync()) as Map<String, Object?>;
    w.file.writeAsStringSync(jsonEncode({...json, 'format': 99}));
    await show(t);
    expect(text(t, 'connect-ai-problem'), startsWith('A newer Noted made'));
    for (final k in ['connect-ai-save', 'connect-ai-start-over', 'connect-ai-disconnect']) {
      expect(key(k), findsNothing);
    }
  });

  testWidgets('Disconnect all works at once, and asks first only when phrases go too', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first, w.second]));
    await show(t);
    await tap(t, 'connect-ai-disconnect');
    expect(w.onDisk, isEmpty);
    expect(text(t, 'connect-ai-message'), 'Disconnected. No binder is allowed.');
    expect(key('connect-ai-disconnect'), findsNothing);

    w.ai = w.service();
    await t.runAsync(() => w.allow([w.first], fallback: LocalGrantFallback.nothing, phrase: 'p1'));
    await show(t);
    await tap(t, 'connect-ai-disconnect');
    expect(find.textContaining('The project phrases go too'), findsOneWidget);
    expect(w.onDisk, hasLength(1));
    await tap(t, 'connect-ai-confirm-disconnect');
    expect(w.onDisk, isEmpty);
  });

  testWidgets('the server and its configuration: copied, or said to be missing', (t) async {
    await boot(t);
    await show(t);
    expect(key('connect-ai-no-server'), findsOneWidget);
    expect(key('connect-ai-copy'), findsNothing);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    w.ai = LocalAiService(
      access: w.access,
      grants: w.grants,
      binders: () => w.world.nb.binders,
      findServer: () => '/apps/noted_mcp',
    );
    await show(t);
    await tap(t, 'connect-ai-copy');
    expect(jsonDecode(copied!), {
      'mcpServers': {
        'noted': {'command': '/apps/noted_mcp', 'args': <Object?>[]},
      },
    });
    expect(text(t, 'connect-ai-message'), 'Configuration copied.');
  });

  testWidgets('it fits a narrow window at 200% text, and each control says what it is for', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first], fallback: LocalGrantFallback.nothing, phrase: 'p1'));
    final handle = t.ensureSemantics();
    await show(t, size: const Size(360, 640), text: 2);
    expect(t.takeException(), isNull);
    await tap(t, 'connect-ai-without-read-${w.first}');
    await tap(t, 'connect-ai-save');
    expect(t.takeException(), isNull);
    expect(w.onDisk.single.binding!.fallback, LocalGrantFallback.readOnly);
    expect(key('connect-ai-message').hitTestable(), findsOneWidget, reason: 'how it ended is in sight');
    expect(find.bySemanticsLabel(RegExp('Access to Work')), findsOneWidget);
    expect(find.byTooltip('Show phrase'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('Settings opens it, over the notebook given', (t) async {
    await boot(t);
    Future<void> menu({required bool notebook}) async {
      await t.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildNotedTheme(Brightness.light),
          home: Scaffold(
            body: SettingsMenu(settings: AppSettings(null), notebook: notebook ? w.world.nb : null),
          ),
        ),
      );
      await t.tap(key('settings-menu'));
      await t.pumpAndSettle();
    }

    await menu(notebook: false);
    expect(key('settings-connect-ai'), findsNothing);
    await menu(notebook: true);
    await t.tap(key('settings-connect-ai'));
    await t.pumpAndSettle();
    expect(key('connect-ai'), findsOneWidget);
    await until(t, () => key('connect-ai-now-${w.first}').evaluate().isNotEmpty, 'the binders to be listed');
    expect(now(t, w.first), 'Allowed now: nothing');
  });

  testWidgets('what the screen saves is what the AI server reads by, with no name in the call', (t) async {
    await boot(t);
    late String page;
    await t.runAsync(() async {
      final nb = w.world.nb;
      await nb.setBinderAiAccess(w.second, AiAccess.privileged);
      page = await nb.createPage(binderPath: w.second);
      await nb.flush();
      File('${w.world.data.path}/noted-running.lock').deleteSync();
    });
    final toolbox = NotedToolbox(w.world.data);
    final server = LocalAccess(w.world.aliasDir, AliasReader(w.world.aliasDir), toolbox, deriveKey: w.derive);
    Future<bool> reads({String? projectKey}) async {
      final out = await t.runAsync(
        () => server.answer(
          tool: 'read_page',
          args: {'page_id': page},
          code: null,
          alias: null,
          projectKey: projectKey,
          run: (code) => toolbox.readPage(page, code: code),
        ),
      );
      return !out!.isError;
    }

    expect(await reads(), isFalse);
    await show(t);
    await tap(t, 'connect-ai-read-${w.second}');
    await tap(t, 'connect-ai-save');
    expect(await reads(), isTrue);

    await tap(t, 'connect-ai-phrase-needed-${w.second}');
    await t.enterText(key('connect-ai-phrase-${w.second}'), 'quiet harbour 41');
    await tap(t, 'connect-ai-save');
    expect(await reads(), isFalse);
    expect(await reads(projectKey: 'quiet harbour 41'), isTrue);

    await tap(t, 'connect-ai-none-${w.second}');
    await tap(t, 'connect-ai-save');
    expect(await reads(projectKey: 'quiet harbour 41'), isFalse);
  });
}
