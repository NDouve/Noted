// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The plaintext marker (design 2026-12-06-lane-encrypted-box, tests): text
// typed in an encrypted box, in the real app over a real notebook, never
// reaches anything outside the box's unlocked editor.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/export/export_flow.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';
import 'support/settle_saves.dart';

const _marker = 'NOTED-PLAINTEXT-7f3a';
const _passphrase = 'marker test passphrase';

// A fast stand-in for Argon2id (the module counts derivations, not this).
Future<List<int>> _derive(DeriveRequest r) async {
  final out = List<int>.filled(32, 0);
  final bytes = [...r.passphrase, ...r.salt];
  for (var i = 0; i < bytes.length; i++) {
    out[i % 32] = (out[i % 32] * 31 + bytes[i] + i) & 0xff;
  }
  return out;
}

// A slice of the box's body ciphertext (base64), for searching.
String _bodySlice(BoxRecord box) {
  final body = (box.data!.decode()! as Map)['body']! as Map;
  return (body['c']! as String).substring(10, 30);
}

void main() {
  testWidgets('typed text never leaves the unlocked editor', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    FlutterSecureStorage.setMockInitialValues({});

    // Everything printed or reported while the box is used.
    final printed = <String>[];
    final previousPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add(message ?? '');
    addTearDown(() => debugPrint = previousPrint);
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      printed.add(details.toString());
      previousOnError?.call(details);
    };
    addTearDown(() => FlutterError.onError = previousOnError);

    late Directory dir;
    late Directory elsewhere;
    late Notebook nb;
    late String first;
    String? savedAtCopy; // the page's file when the copy is made
    late EncryptedAccessService access;
    await t.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('noted_marker');
      access = EncryptedAccessService(
        currentPageId: () => nb.currentId,
        binderIdOfPage: (_) => null,
        binderTitle: (_) => null,
        searchScope: () => nb.searchScope(),
        disallowedBoxTypes: (id) => nb.disallowedBoxTypesFor(id),
        setCaptureExcluded: (_) async {},
        clipboard: SecureClipboard(platform: ClipboardPlatform.linux),
        platform: TargetPlatform.windows,
        web: false,
      );
      nb = Notebook(
        PageStore(Directory('${dir.path}/pages')..createSync()),
        buildModules(encryptedAccess: access, encryptedDerive: _derive),
        saveDelay: Duration.zero,
        bindersFile: File('${dir.path}/binders.json'),
        templatesDirectory: Directory('${dir.path}/templates'),
        recoveryDirectory: Directory('${dir.path}/recovery'),
        pickFolder: () async {
          savedAtCopy = File('${dir.path}/pages/$first.canvas').readAsStringSync();
          return elsewhere.path;
        },
      );
      elsewhere = Directory('${dir.path}/elsewhere')..createSync();
      await nb.loadChecked();
      first = nb.currentId!;
      await nb.setAiAccess(first, AiAccess.open);
    });
    appEncryptedAccess = access;
    addTearDown(() => appEncryptedAccess = null);
    final settings = AppSettings(File('${dir.path}/settings.json'), profileMarker: File('${dir.path}/binders.json'));
    await t.pumpWidget(NotedApp(notebook: nb, settings: settings));
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }

    // Create the box (a new scope: the passphrase twice) and type the marker.
    final canvas = t.state<PageCanvasState>(find.byType(PageCanvas));
    unawaited(canvas.commands[EncryptedCommands.insert]!.run());
    // Before the dialog, the scope's pages are read from disk (real IO): pump
    // with real time until it shows.
    final dialog = find.byKey(const ValueKey('enc-passphrase-dialog'));
    for (var i = 0; i < 100 && dialog.evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 50));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    expect(dialog, findsOneWidget);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('enc-passphrase')), _passphrase);
    await t.enterText(find.byKey(const ValueKey('enc-passphrase-confirm')), _passphrase);
    await t.tap(find.byKey(const ValueKey('enc-ok')));
    await t.pumpAndSettle();
    final c = nb.current!;
    final box = c.page.nodes.whereType<BoxRecord>().single;
    expect(box.typeId, encryptedBoxTypeId);
    // The page before anything was typed: the base of the two-device merge.
    final created = c.page;
    // The new box has the focus and the caret: type through the text input,
    // as the keyboard would.
    await t.pump(const Duration(milliseconds: 50));
    expect(t.testTextInput.hasAnyClients, isTrue, reason: 'the box\'s editor takes the keyboard');
    t.testTextInput.enterText(_marker);
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));
    expect(find.textContaining(_marker, findRichText: true), findsOneWidget, reason: 'on screen while unlocked');

    // Everything that takes the page out of Noted, while the editor is open: what
    // is typed is committed first, sealed. The folder is searched below.
    expect(nb.commitTyped(), isTrue);
    final typedPageText = nb.pageText();
    final typedFile = writePage(nb.current!.page);
    // Not awaited in runAsync: the autosave of what was typed asks the drive in the
    // test's zone, the copy waits for the same answer (0316), and it comes only when
    // that zone is pumped.
    var copied = false;
    unawaited(nb.saveCopyElsewhere().whenComplete(() => copied = true));
    for (var i = 0; i < 500 && !copied; i++) {
      // no-fixed-wait: one step of the wait for the copy
      await t.runAsync(() => realIoPause(10));
      await t.pump();
    }
    expect(copied, isTrue, reason: 'the copy ended');
    expect(savedAtCopy, isNotNull);
    expect(savedAtCopy, isNot(typedFile), reason: 'typed and not saved yet');
    expect(elsewhere.listSync().whereType<File>(), hasLength(1));
    expect(await checkBoxForExport(canvas.captureExportTarget(), box.id), isA<ExportBlocked>());

    // Autosave.
    await settleSaves(t, nb);
    expect(File('${dir.path}/pages/$first.canvas').readAsStringSync(), typedFile, reason: 'saved now');

    // Page undo of the edit, redo, then lock all.
    c.undo();
    await t.pump();
    c.redo();
    await t.pump();
    access.lockAllNow();
    await t.pumpAndSettle();
    expect(find.textContaining(_marker, findRichText: true), findsNothing);
    await settleSaves(t, nb);

    final leaks = <String>[];
    void check(String where, String text) {
      if (text.contains(_marker)) leaks.add(where);
    }

    // Page history after lock: every step back and forward is ciphertext.
    var steps = 0;
    while (c.canUndo && steps < 20) {
      c.undo();
      await t.pump();
      check('history back $steps', writePage(c.page));
      steps++;
    }
    while (c.canRedo) {
      c.redo();
      await t.pump();
      check('history forward', writePage(c.page));
    }
    expect(find.textContaining(_marker, findRichText: true), findsNothing, reason: 'undo never unlocks');
    await settleSaves(t, nb);

    // An export attempt is refused before anything is decoded.
    final target = t.state<PageCanvasState>(find.byType(PageCanvas)).captureExportTarget();
    expect(await checkBoxForExport(target, box.id), isA<ExportBlocked>());

    // Two devices: a rewrap on one against the edit here merges; another
    // change of the box on both is a conflict, its other version recorded.
    const codec = EncryptedCodec();
    final typed = c.page.node(box.id)! as BoxRecord;
    final createdBox = created.node(box.id)! as BoxRecord;
    final createdData = codec.decode(createdBox.data!.decode(), 1);
    final rewrapped = createdData.withWrap(scope: 'binder:elsewhere', kdf: createdData.kdf, wrap: createdData.wrap);
    final merged = mergePage(
      created,
      c.page,
      created.replaceNode(commitBox(createdBox, codec, rewrapped)),
      nb.modules.codecs,
      theirsTime: 5,
    );
    expect(merged.conflictedIds, isEmpty);
    check('merged page', writePage(merged.page));
    final other = codec.decode({...createdData.json, 'later': 1}, 1);
    final conflicted = mergePage(
      created,
      c.page,
      created.replaceNode(commitBox(createdBox, codec, other)),
      nb.modules.codecs,
      theirsTime: 5,
    );
    expect(conflicted.conflictedIds, {box.id});
    check('conflict page', writePage(conflicted.page));
    expect(typed.data!.text, isNot(contains(_marker)));

    // A template of the page, and Copy page text.
    await t.runAsync(() => nb.savePageAsTemplate(first, name: 'Marker template'));
    final pageText = nb.pageText();

    // What an AI reads of the page (it is Open).
    late List<String> mcp;
    await t.runAsync(() async {
      final tools = NotedTools(await NotedLibrary.load(dir));
      mcp = [
        tools.readPage(first).text,
        tools.readBox(box.id, pageId: first).text,
        // A search output repeats its query: its results are what an AI
        // learns from it, so they are checked (and must be empty).
        for (final q in [_marker, 'encrypted', _bodySlice(c.page.node(box.id)! as BoxRecord)])
          jsonEncode((jsonDecode(tools.search(q).text) as Map)['results']),
      ];
    });

    // The search index of this page.
    final index = SearchIndex()..setPage(c.page, 'here');

    await t.runAsync(() async {
      for (final e in dir.listSync(recursive: true)) {
        if (e is! File) continue;
        check(e.path, latin1.decode(await e.readAsBytes(), allowInvalid: true));
      }
    });
    check('printed', printed.join('\n'));
    check('page JSON', writePage(c.page));
    check('page text', pageText);
    check('page text while typing', typedPageText);
    for (final (i, o) in mcp.indexed) {
      check('mcp $i', o);
    }
    expect(index.search(SearchQuery.parse(_marker)), isEmpty);
    expect(index.search(SearchQuery.parse('encrypted')), isEmpty);
    expect(leaks, isEmpty);
    expect(mcp.sublist(2), everyElement('[]'), reason: 'MCP search finds nothing for the marker, "encrypted" or the ciphertext');
    // The box is ciphertext on disk.
    expect(jsonEncode((c.page.node(box.id)! as BoxRecord).data!.decode()), contains('"body"'));

    // Restored here, not only in tear-down: the binding checks foundation
    // debug variables before tear-downs run.
    debugPrint = previousPrint;
    await t.pumpWidget(const SizedBox());
    access.dispose();
    await settleNotebooks(tester: t, under: dir);
    await t.runAsync(() async {
      nb.dispose();
      await deleteTestFolder(dir);
    });
  });
}
