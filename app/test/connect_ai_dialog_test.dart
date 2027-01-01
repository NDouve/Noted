// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/ai/local_ai_service.dart';
import 'package:noted/src/ai/local_server.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_theme.dart';
import 'package:noted/src/connect_ai_dialog.dart';
import 'package:noted/src/notebook.dart' show NotebookInbox;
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

  // The dialog reads the list itself as it opens, and that read isn't `busy`. A
  // service a test already used says `loaded` from before, so [settle] would
  // return while that read is under way, and it could end after a later change's
  // read and put the old rows back. In the app each dialog has a new service.
  void unread() => w.ai.loaded = false;

  Future<void> show(WidgetTester t, {Size size = const Size(900, 1600), double text = 1}) async {
    unread();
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

  // Over a page, as Settings opens it.
  Future<void> open(WidgetTester t) async {
    t.view.physicalSize = const Size(900, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    unread();
    await t.pumpWidget(
      MaterialApp(
        theme: buildNotedTheme(Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => ConnectAiDialog(service: w.ai),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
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
      "Read and file to Inbox also lets AI apps add entries to the binder's Inbox, even while Noted is closed.",
      'Pages set to Open can be read in every binder, as before.',
    ]) {
      expect(find.text(said), findsOneWidget);
    }
    expect(find.text('Codes you already made keep working.'), findsOneWidget);
    expect(find.textContaining('Reader code'), findsNothing);
    expect(find.text('Read and file to Inbox'), findsNWidgets(2));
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

  testWidgets('Read and file to Inbox is saved and shown, and back to Read', (t) async {
    await boot(t);
    await show(t);
    await tap(t, 'connect-ai-file-${w.first}');
    await tap(t, 'connect-ai-save');
    expect(w.onDisk.single.permission, LocalGrantPermission.readAndFile);
    expect(now(t, w.first), 'Allowed now: read and file to Inbox');
    w.ai = w.service();
    await show(t);
    expect(selected(t, 'connect-ai-file-${w.first}'), isTrue);
    expect(key('connect-ai-inbox-${w.first}'), findsNothing);
    await tap(t, 'connect-ai-read-${w.first}');
    await tap(t, 'connect-ai-save');
    expect(w.onDisk.single.permission, LocalGrantPermission.read);
    expect(now(t, w.first), 'Allowed now: read');
  });

  testWidgets('a binder whose Inbox.md is the user\'s own file says that nothing can be filed there', (t) async {
    await boot(t);
    final path = w.world.nb.binders.first.path;
    await t.runAsync(() async {
      File('$path/Inbox.md').writeAsStringSync('My own list\n');
      await w.world.nb.refreshInbox(path);
    });
    final own = LocalAiService.of(w.world.nb)!;
    addTearDown(own.dispose);
    await t.runAsync(own.refresh);
    expect(own.rows.first.inboxProblem, contains('no Noted header'));
    w.ai = w.service(inboxProblem: (p) => inboxFilingProblem(w.world.nb.inboxData(p)));
    await show(t);
    expect(key('connect-ai-inbox-${w.first}'), findsNothing);
    await tap(t, 'connect-ai-file-${w.first}');
    expect(text(t, 'connect-ai-inbox-${w.first}'), contains('choose Use Inbox.md as the inbox'));
    await tap(t, 'connect-ai-file-${w.second}');
    expect(key('connect-ai-inbox-${w.second}'), findsNothing);
  });

  // What is in the way of a filing, and the reason the screen gives.
  final inTheWay = <String, (String, void Function(File inbox))>{
    'too large': (
      'Inbox.md is too large',
      (f) => f.writeAsBytesSync([...inboxNewFileBytes(), ...List.filled(inboxFileMaxBytes, 0x61)]),
    ),
    'of a newer Noted': (
      'Inbox.md is from a newer Noted. Update Noted.',
      (f) => f.writeAsStringSync(
        utf8.decode(inboxNewFileBytes()).replaceFirst('$inboxFormatVersion:', '${inboxFormatVersion + 1}:'),
      ),
    ),
    'not UTF-8': ('UTF-8', (f) => f.writeAsBytesSync([...inboxNewFileBytes(), 0xFF, 0x0A])),
    'a folder': ("Inbox.md isn't a regular file", (f) => Directory(f.path).createSync()),
    'not downloaded': (
      'Inbox.md is still downloading',
      (f) => File('${f.parent.path}/.Inbox.md.icloud').writeAsStringSync('stub'),
    ),
  };
  for (final MapEntry(key: name, value: (reason, make)) in inTheWay.entries) {
    testWidgets('an Inbox.md that can\'t take entries says why: $name', (t) async {
      await boot(t);
      final path = w.world.nb.binders.first.path;
      await t.runAsync(() async {
        make(File('$path/Inbox.md'));
        await w.world.nb.refreshInbox(path);
      });
      w.ai = w.service(inboxProblem: (p) => inboxFilingProblem(w.world.nb.inboxData(p)));
      await show(t);
      await tap(t, 'connect-ai-file-${w.first}');
      expect(key('connect-ai-inbox-${w.first}'), findsOneWidget);
      expect(
        text(t, 'connect-ai-inbox-${w.first}'),
        allOf(startsWith('Nothing can be filed here yet: '), contains(reason), endsWith('.')),
      );
    });
  }

  testWidgets('a missing or an empty inbox is no reason, and a warning is announced', (t) async {
    await boot(t);
    final [one, two] = [for (final b in w.world.nb.binders.take(2)) b.path];
    await t.runAsync(() async {
      File('$two/Inbox.md').writeAsBytesSync(inboxNewFileBytes());
      await w.world.nb.refreshInbox(one);
      await w.world.nb.refreshInbox(two);
    });
    expect(inboxFilingProblem(w.world.nb.inboxData(one)), isNull);
    expect(inboxFilingProblem(w.world.nb.inboxData(two)), isNull);
    w.ai = w.service(inboxProblem: (_) => 'why.');
    await show(t);
    await tap(t, 'connect-ai-file-${w.first}');
    expect(
      find.ancestor(
        of: key('connect-ai-inbox-${w.first}'),
        matching: find.byWidgetPredicate((x) => x is Semantics && x.properties.liveRegion == true),
      ),
      findsOneWidget,
    );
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
    expect(
      find.text("A phrase you choose and put in a project's instructions; only chats that send it get this access."),
      findsOneWidget,
    );
    expect(find.text('Without the phrase'), findsOneWidget);
    Text label(String k) => t.widget<ChoiceChip>(key('connect-ai-without-$k-${w.first}')).label as Text;
    expect((label('nothing').data, label('read').data), ('Nothing', 'Read, no changes'));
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
    expect(now(t, w.first), endsWith('Without the project phrase: read, no changes'));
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

  testWidgets('Disconnect all always asks first, in the error colour, and then nothing is allowed', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first, w.second]));
    await show(t);
    final red = buildNotedTheme(Brightness.light).colorScheme.error;
    Color? colour(String k) => t.widget<OutlinedButton>(key(k)).style!.foregroundColor!.resolve({});
    expect(colour('connect-ai-disconnect'), red);
    await tap(t, 'connect-ai-disconnect');
    expect(
      find.text('AI apps lose this access. Project phrases are removed, so Open pages and codes work without them.'),
      findsOneWidget,
    );
    expect(colour('connect-ai-confirm-yes'), red);
    await tap(t, 'connect-ai-confirm-no');
    expect(w.onDisk, hasLength(2));
    await tap(t, 'connect-ai-disconnect');
    await tap(t, 'connect-ai-confirm-yes');
    expect(w.onDisk, isEmpty);
    expect(text(t, 'connect-ai-message'), 'Disconnected. No binder is allowed.');
    expect(key('connect-ai-disconnect'), findsNothing);
  });

  testWidgets('Save after a Disconnect all that failed in part allows nothing again', (t) async {
    for (final unconfirmed in [false, true]) {
      await boot(t);
      await t.runAsync(() => w.allow([w.first, w.second]));
      await show(t);
      await tap(t, 'connect-ai-phrase-needed-${w.first}');
      w.access.failRevoke = !unconfirmed;
      if (unconfirmed) w.onStep = (s) => s == 'renamed' ? throw StateError('stopped') : null;
      await tap(t, 'connect-ai-disconnect');
      await tap(t, 'connect-ai-confirm-yes');
      w.access.failRevoke = false;
      w.onStep = null;
      expect(text(t, 'connect-ai-message'), isNot(startsWith('Disconnected')));
      expect(selected(t, 'connect-ai-none-${w.first}'), isTrue);
      await tap(t, 'connect-ai-save');
      expect(w.onDisk, isEmpty, reason: 'unconfirmed: $unconfirmed');
    }
  });

  testWidgets('only what the user touched is sent, and nothing set before another window changed the list', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first]));
    await show(t);
    final other = w.service();
    addTearDown(other.dispose);
    Future<void> elsewhere(LocalChoice choice) => t.runAsync(() async {
      await other.refresh();
      expect(await other.save({w.first: choice}), isNull);
    });

    // A phrase was added there; here Read was pressed for the same binder.
    await elsewhere(
      const LocalChoice(permission: LocalGrantPermission.read, fallback: LocalGrantFallback.nothing, phrase: 'p1'),
    );
    await tap(t, 'connect-ai-read-${w.first}');
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), contains('changed meanwhile'));
    await tap(t, 'connect-ai-read-${w.second}');
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), 'Saved.');
    expect(w.onDisk, hasLength(2));
    expect(w.onDisk.first.binding, isNotNull);

    // Taken away there; the binder wasn't touched here.
    await elsewhere(const LocalChoice(permission: null));
    await tap(t, 'connect-ai-none-${w.second}');
    await tap(t, 'connect-ai-save');
    expect(selected(t, 'connect-ai-none-${w.first}'), isTrue);
    await tap(t, 'connect-ai-none-${w.second}');
    await tap(t, 'connect-ai-save');
    expect(w.onDisk, isEmpty);
  });

  testWidgets("a list another window changed: an untouched binder follows it, and the user's own changes go", (t) async {
    await boot(t);
    await show(t);
    await tap(t, 'connect-ai-read-${w.second}');
    await t.runAsync(() async {
      final other = w.service();
      await other.refresh();
      expect(await other.save({w.first: const LocalChoice(permission: LocalGrantPermission.read)}), isNull);
      other.dispose();
      await w.ai.refresh();
    });
    await t.pumpAndSettle();
    expect(selected(t, 'connect-ai-read-${w.first}'), isTrue);
    expect(selected(t, 'connect-ai-none-${w.second}'), isTrue);
    expect(text(t, 'connect-ai-message'), startsWith("What you set for Home isn't kept"));
    await tap(t, 'connect-ai-read-${w.second}');
    await tap(t, 'connect-ai-save');
    expect(w.onDisk, hasLength(2));
  });

  // Another window's change, while this one makes a key.
  void whileDeriving(void Function() change) => w.onDerive = () {
    w.onDerive = null;
    change();
  };
  String dropped(String titles) => "What you set for $titles isn't kept, because the list or a folder changed";

  testWidgets('a grant taken away while another binder fails its check: what was set is dropped, and said', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first]));
    await show(t);
    await tap(t, 'connect-ai-phrase-needed-${w.first}');
    await t.enterText(key('connect-ai-phrase-${w.first}'), 'p1');
    await tap(t, 'connect-ai-read-${w.second}');
    await tap(t, 'connect-ai-phrase-needed-${w.second}');
    whileDeriving(() => expect(w.grants.removeAll(), LocalGrantSave.saved));
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), startsWith('Type the project phrase for Home. ${dropped('Work, Home')}'));
    expect(selected(t, 'connect-ai-none-${w.first}'), isTrue);
    expect(selected(t, 'connect-ai-none-${w.second}'), isTrue);

    await tap(t, 'connect-ai-read-${w.second}');
    await tap(t, 'connect-ai-save');
    expect(w.onDisk.single.binderId, w.row(w.second).binderId);
  });

  testWidgets('a folder replaced behind a failed save that could not tell its identity is not allowed', (t) async {
    await boot(t);
    final sections = w.world.nb.binders;
    w.ai = w.service(binders: () => sections);
    addTearDown(() => debugFileIdError = null);
    await show(t);
    await tap(t, 'connect-ai-read-${w.first}');
    await tap(t, 'connect-ai-read-${w.second}');
    await tap(t, 'connect-ai-phrase-needed-${w.first}');
    await t.enterText(key('connect-ai-phrase-${w.first}'), 'p1');
    await tap(t, 'connect-ai-phrase-needed-${w.second}');
    // The drive can't say which folder it is any more, and Home has no phrase.
    whileDeriving(() => debugFileIdError = 1);
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), startsWith('Type the project phrase for Home. ${dropped('Work, Home')}'));
    Directory(w.first).renameSync('${w.first}-away');
    Directory(w.first).createSync();
    File('${w.first}-away/$binderFileName').copySync('${w.first}/$binderFileName');
    debugFileIdError = null;
    await t.runAsync(w.ai.refresh);
    await t.pumpAndSettle();
    await tap(t, 'connect-ai-save');
    expect(w.onDisk, isEmpty);
  });

  testWidgets('a refresh by itself drops what was set on another folder, and says so', (t) async {
    await boot(t);
    final sections = w.world.nb.binders;
    w.ai = w.service(binders: () => sections);
    await show(t);
    await tap(t, 'connect-ai-read-${w.first}');
    await tap(t, 'connect-ai-read-${w.second}');
    Directory(w.first).renameSync('${w.first}-away');
    Directory(w.first).createSync();
    File('${w.first}-away/$binderFileName').copySync('${w.first}/$binderFileName');
    await t.runAsync(w.ai.refresh);
    await t.pumpAndSettle();
    expect(text(t, 'connect-ai-message'), startsWith(dropped('Work')));
    expect(selected(t, 'connect-ai-none-${w.first}'), isTrue);
    expect(selected(t, 'connect-ai-read-${w.second}'), isTrue);
    await tap(t, 'connect-ai-save');
    expect(w.onDisk.single.binderId, w.row(w.second).binderId);
  });

  testWidgets('a failure that changed nothing keeps what was set; a success says only that', (t) async {
    await boot(t);
    await show(t);
    await tap(t, 'connect-ai-read-${w.first}');
    w.mayRestrict = false;
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), isNot(contains("isn't kept")));
    expect(selected(t, 'connect-ai-read-${w.first}'), isTrue);
    w.mayRestrict = true;
    await tap(t, 'connect-ai-save');
    expect(text(t, 'connect-ai-message'), 'Saved.');
    expect(w.onDisk, hasLength(1));
  });

  testWidgets('closing asks first while something set is not saved', (t) async {
    await boot(t);
    await open(t);
    await tap(t, 'connect-ai-read-${w.first}');
    await tap(t, 'connect-ai-none-${w.first}');
    expect(t.widget<PopScope>(find.byWidgetPredicate((x) => x is PopScope).first).canPop, isTrue, reason: 'as it was');
    await tap(t, 'connect-ai-read-${w.first}');
    await tap(t, 'connect-ai-phrase-needed-${w.first}');
    await t.enterText(key('connect-ai-phrase-${w.first}'), 'p1');
    await tap(t, 'connect-ai-close');
    expect(key('connect-ai-unsaved'), findsOneWidget);
    await tap(t, 'connect-ai-unsaved-no');
    expect(selected(t, 'connect-ai-read-${w.first}'), isTrue);
    // Escape and a click beside it too.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(key('connect-ai-unsaved'), findsOneWidget);
    await tap(t, 'connect-ai-unsaved-no');
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
    await tap(t, 'connect-ai-unsaved-yes');
    expect(key('connect-ai'), findsNothing);
    expect(w.onDisk, isEmpty);
    w.ai = w.service();
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await settle(t);
    await tap(t, 'connect-ai-close');
    expect(key('connect-ai'), findsNothing, reason: 'nothing set: no question');
  });

  testWidgets('the keyboard is on Save, or Close without one, after a change took its button away', (t) async {
    await boot(t);
    await t.runAsync(() => w.allow([w.first]));
    await show(t);
    bool focused(String k) => Focus.of(t.element(find.descendant(of: key(k), matching: find.byType(Text)))).hasFocus;
    Future<void> press(String k) async {
      Focus.of(t.element(find.descendant(of: key(k), matching: find.byType(Text)))).requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      await settle(t);
    }

    await press('connect-ai-save');
    expect(focused('connect-ai-save'), isTrue);
    await press('connect-ai-disconnect');
    await press('connect-ai-confirm-yes');
    expect(key('connect-ai-disconnect'), findsNothing);
    expect(focused('connect-ai-save'), isTrue);

    w.ai = w.service(binders: () => const []);
    w.file.writeAsStringSync('{broken');
    await show(t);
    await press('connect-ai-start-over');
    expect(key('connect-ai-save'), findsNothing);
    expect(focused('connect-ai-close'), isTrue);
  });

  testWidgets('how to install the server is a link; one that does not open says so', (t) async {
    await boot(t);
    final was = openServerGuide;
    addTearDown(() => openServerGuide = was);
    var opened = 0;
    openServerGuide = () async => ++opened == 1;
    await show(t);
    await tap(t, 'connect-ai-guide');
    expect((opened, key('connect-ai-message').evaluate().length), (1, 0));
    await tap(t, 'connect-ai-guide');
    expect(text(t, 'connect-ai-message'), "Noted couldn't open docs/mcp.md in the browser.");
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
      findServer: () async => (state: LocalServerState.ready, path: '/apps/noted_mcp'),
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
    await t.ensureVisible(key('connect-ai-guide'));
    await t.pumpAndSettle();
    expect(key('connect-ai-message').hitTestable(), findsOneWidget, reason: 'wherever the list is scrolled');
    expect(
      t.getBottomLeft(key('connect-ai-message')).dy,
      lessThanOrEqualTo(t.getTopLeft(key('connect-ai-save')).dy),
    );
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
