// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A command that waits (a file dialog, a file to store, a passphrase) hands the
// keyboard over at its end only if the user is still where they were.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/encrypted_access_service.dart';
import 'package:noted/src/secure_clipboard.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';
import 'support/typing.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

IncomingFile _file(String name, [List<int> bytes = const [97]]) => IncomingFile(name, Uint8List.fromList(bytes));

// Pumps until [done]. Storing a file takes real time, and on a slow machine a
// lot of it, so real time bounds the wait; [state] says what there is instead.
Future<void> _until(WidgetTester t, String what, bool Function() done, {String Function()? state}) async {
  final waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > const Duration(seconds: 30)) {
      fail('Waited 30 s for $what. ${state?.call() ?? ''}');
    }
    await pumpFrames(t, 2);
  }
}

// The window, with an open dialog that answers when the test says.
class _World {
  _World(this.w, this.picks);

  final ShellWorld w;
  final List<Completer<List<OfferedFile>>> picks;
  final List<String> notices = [];

  CanvasController get c => w.nb.current!;
  Set<String?> get ids => {for (final n in c.page.nodes) n.id};
  String saved(String id) => (c.page.node(id) as BoxRecord).snapshotText;

  // Runs [command] as its button does; it waits for [answer].
  Future<void> start(WidgetTester t, String command) async {
    unawaited(w.canvas(t).commands.invoke(command));
    await t.pump();
  }

  // Answers the dialog and, if [files] make a box ([added]), waits for it.
  Future<void> answer(WidgetTester t, List<IncomingFile> files, {bool? added}) async {
    final before = ids;
    final page = c;
    // A box can come and go between two looks.
    void watch() => _came.addAll({for (final n in page.page.nodes) n.id}.difference(before));
    _came.clear();
    page.addListener(watch);
    picks.removeAt(0).complete([for (final f in files) offered(f)]);
    await pumpFrames(t);
    if (added ?? files.isNotEmpty) {
      await _until(
        t,
        'the box of ${files.first.name}',
        () => _came.isNotEmpty || ids.difference(before).isNotEmpty,
        state: () => 'It never came. ${_state(before, page)}',
      );
      _came.addAll(ids.difference(before));
    }
    await pumpFrames(t);
    page.removeListener(watch);
  }

  final Set<String?> _came = {};

  String _state(Set<String?> before, CanvasController page) =>
      'Read-only: ${c.readOnly} (${w.nb.readOnlyReason}); the same page is open: ${identical(c, page)}; '
      'boxes before: $before, now: $ids; notices: $notices';

  // The box [answer] waited for on [page], which must still be there.
  String added(Set<String?> before, CanvasController page) {
    final now = ids.difference(before);
    if (now.isEmpty) fail('The box came and went: $_came. ${_state(before, page)}');
    return now.single!;
  }
}

Future<_World> _open(WidgetTester t, {bool note = true}) async {
  final picks = <Completer<List<OfferedFile>>>[];
  final w = await ShellWorld.open(
    t,
    picker: ({required imagesOnly}) {
      picks.add(Completer());
      return picks.last.future;
    },
  );
  final world = _World(w, picks);
  w.nb.attachmentNotices.listen(world.notices.add);
  if (note) {
    await w.addNote(t, 'n', 'NOTE');
    await w.editNote(t, 'n');
    expect(world.c.editingId, 'n');
    await pumpFrames(t);
  }
  return world;
}

final Finder _title = find.byKey(const ValueKey('page-title-field'));

String _fieldText(WidgetTester t, Finder field) =>
    t.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText))).controller.text;

String? _keyboardBox() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<BoxHost>()?.node.id;

void main() {
  for (final command in ['noted.textfile.insert', 'noted.image.insert']) {
    final name = command.contains('image') ? 'a.png' : 'a.txt';
    final bytes = command.contains('image') ? _png : const [97];

    testWidgets('$command: nothing done while it waits, the new box takes the keyboard', (t) async {
      final s = await _open(t);
      final before = s.ids;
      await s.start(t, command);
      await s.answer(t, [_file(name, bytes)]);
      final id = s.ids.difference(before).single!;
      expect(s.c.selectedId, id);
      expect(s.c.editingId, isNull);
      expect(_keyboardBox(), isNot('n'));
      await s.w.close(t);
    });

    testWidgets('$command: the title typed in while it waits keeps the keyboard', (t) async {
      final s = await _open(t);
      await s.start(t, command);
      await t.tap(_title);
      await t.pump();
      await typeText(t, 'Gro');
      final typed = _fieldText(t, _title);
      await s.answer(t, [_file(name, bytes)]);
      await typeText(t, 'w');
      expect(_fieldText(t, _title).length, typed.length + 1);
      expect(s.c.page.meta.title, 'Alpha', reason: 'a half typed title was committed');
      expect(s.saved('n'), 'NOTE');
      await s.w.close(t);
    });

    testWidgets('$command: the page list gone to while it waits keeps the keyboard', (t) async {
      final s = await _open(t);
      final before = s.ids;
      await s.start(t, command);
      final row = Focus.of(t.element(find.text('Beta').first));
      row.requestFocus();
      await pumpFrames(t);
      await s.answer(t, [_file(name, bytes)]);
      expect(s.ids.difference(before), hasLength(1));
      expect(FocusManager.instance.primaryFocus, row);
      await s.w.close(t);
    });

    testWidgets('$command: another note typed in while it waits keeps the keyboard', (t) async {
      final s = await _open(t);
      await s.w.addNote(t, 'm', 'OTHER', at: const Bounds(100, 300, 300, 40));
      final before = s.ids;
      await s.start(t, command);
      await s.w.editNote(t, 'm');
      await s.answer(t, [_file(name, bytes)]);
      final id = s.ids.difference(before).single!;
      await typeText(t, 'xyz');
      expect(s.c.editingId, 'm');
      expect(s.saved('m'), contains('xyz'));
      expect(s.saved('n'), 'NOTE');
      expect(s.saved(id), isNot(contains('xyz')));
      await s.w.close(t);
    });

    testWidgets('$command: the same note typed in while it waits keeps the keyboard', (t) async {
      final s = await _open(t);
      await s.start(t, command);
      await typeText(t, 'ab');
      await s.answer(t, [_file(name, bytes)]);
      await typeText(t, 'cd');
      expect(s.c.editingId, 'n');
      expect(s.saved('n'), contains('ab'));
      expect(s.saved('n'), contains('cd'));
      await s.w.close(t);
    });

    testWidgets('$command: a cancelled dialog leaves the note its caret', (t) async {
      final s = await _open(t);
      final before = s.ids;
      final caret = noteSelection(t);
      await s.start(t, command);
      await s.answer(t, const []);
      expect(s.ids, before);
      expect(s.c.editingId, 'n');
      expect(noteSelection(t), caret);
      await typeText(t, 'xyz');
      expect(s.saved('n'), contains('xyz'));
      await s.w.close(t);
    });
  }

  // Edit > Insert opens the box it adds, after the command.
  Future<void> fromMenu(WidgetTester t, _World s, String command) async {
    await t.tap(find.byKey(const ValueKey('menu-top-Edit')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-sub-Insert')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('menu-$command')));
    await _until(t, 'the file dialog', () => s.picks.isNotEmpty);
  }

  Future<String> answered(WidgetTester t, _World s, Set<String?> before, IncomingFile file) async {
    final page = s.c;
    await s.answer(t, [file]);
    // The menu opens the box some frames after the command is done.
    for (var i = 0; i < 5; i++) {
      await pumpFrames(t);
    }
    return s.added(before, page);
  }

  for (final command in ['noted.textfile.insert', 'noted.image.insert']) {
    final image = command.contains('image');
    final file = _file(image ? 'a.png' : 'a.txt', image ? _png : const [97]);

    testWidgets('$command from Edit > Insert: nothing done while it waits, the new box takes the keyboard', (t) async {
      final s = await _open(t);
      final before = s.ids;
      await fromMenu(t, s, command);
      final id = await answered(t, s, before, file);
      expect(s.c.selectedId, id);
      expect(_keyboardBox(), id);
      await s.w.close(t);
    });

    testWidgets('$command from Edit > Insert: the title gone to while it waits keeps the keyboard', (t) async {
      final s = await _open(t);
      final before = s.ids;
      await fromMenu(t, s, command);
      await t.tap(_title);
      await t.pump();
      await typeText(t, 'Gro');
      final typed = _fieldText(t, _title);
      await answered(t, s, before, file);
      expect(_keyboardBox(), isNull);
      await typeText(t, 'w');
      expect(_fieldText(t, _title).length, typed.length + 1);
      await s.w.close(t);
    });

    testWidgets('$command from Edit > Insert: the page list gone to while it waits keeps the keyboard', (t) async {
      final s = await _open(t);
      final before = s.ids;
      await fromMenu(t, s, command);
      final row = Focus.of(t.element(find.text('Beta').first));
      row.requestFocus();
      await pumpFrames(t);
      await answered(t, s, before, file);
      expect(FocusManager.instance.primaryFocus, row);
      await s.w.close(t);
    });

    testWidgets('$command from Edit > Insert: another note typed in while it waits keeps the keyboard', (t) async {
      final s = await _open(t);
      await s.w.addNote(t, 'm', 'OTHER', at: const Bounds(100, 300, 300, 40));
      final before = s.ids;
      await fromMenu(t, s, command);
      await s.w.editNote(t, 'm');
      final id = await answered(t, s, before, file);
      expect(_keyboardBox(), isNot(id));
      await typeText(t, 'xyz');
      expect(s.saved(id), isNot(contains('xyz')));
      await s.w.close(t);
    });
  }

  // Where the keyboard is when an insert starts. Only a user who has moved or
  // typed since keeps it, wherever that was.
  FocusNode row(WidgetTester t) => Focus.of(t.element(find.text('Beta').first));

  Future<void> caretInTitle(WidgetTester t) async {
    await t.tap(_title);
    await t.pump();
  }

  for (final command in ['noted.textfile.insert', 'noted.image.insert']) {
    final image = command.contains('image');
    final file = _file(image ? 'a.png' : 'a.txt', image ? _png : const [97]);

    for (final from in ['the title', 'the page list', 'another note']) {
      Future<_World> at(WidgetTester t) async {
        final s = await _open(t, note: from == 'another note');
        if (from == 'the title') await caretInTitle(t);
        if (from == 'the page list') {
          row(t).requestFocus();
          await pumpFrames(t);
        }
        return s;
      }

      testWidgets('$command from Edit > Insert, started in $from, nothing touched: the box is opened', (t) async {
        final s = await at(t);
        final title = _fieldText(t, _title);
        final before = s.ids;
        await fromMenu(t, s, command);
        final id = await answered(t, s, before, file);
        expect(_keyboardBox(), id);
        await typeText(t, 'x');
        expect(_fieldText(t, _title), title);
        if (from == 'another note') expect(s.saved('n'), 'NOTE');
        await s.w.close(t);
      });

      testWidgets('$command from Edit > Insert, started in $from, the user goes on: not opened', (t) async {
        final s = await at(t);
        final before = s.ids;
        await fromMenu(t, s, command);
        FocusNode? gone;
        if (from == 'the title') await typeText(t, 'Gro');
        if (from == 'the page list') {
          await caretInTitle(t);
          gone = FocusManager.instance.primaryFocus;
        }
        if (from == 'another note') await typeText(t, 'ab');
        final title = _fieldText(t, _title);
        final id = await answered(t, s, before, file);
        expect(_keyboardBox(), isNot(id));
        if (gone != null) expect(FocusManager.instance.primaryFocus, gone);
        await typeText(t, 'w');
        if (from == 'another note') {
          expect(s.saved('n'), contains('abw'));
        } else {
          expect(_fieldText(t, _title).length, title.length + 1);
        }
        await s.w.close(t);
      });
    }

    testWidgets('$command from the toolbar, started in the title, nothing touched: the keyboard leaves it', (t) async {
      final s = await _open(t, note: false);
      await caretInTitle(t);
      final before = s.ids;
      await s.start(t, command);
      await s.answer(t, [file]);
      for (var i = 0; i < 5; i++) {
        await pumpFrames(t);
      }
      expect(s.c.selectedId, s.ids.difference(before).single);
      final field = t.widget<EditableText>(find.descendant(of: _title, matching: find.byType(EditableText)));
      expect(field.focusNode.hasFocus, isFalse, reason: 'the title kept the keyboard');
      // The page has it: Delete is for the selected box.
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await pumpFrames(t);
      expect(s.ids, before);
      await s.w.close(t);
    });

    testWidgets('$command: the caret moved in the title while it waits keeps the keyboard', (t) async {
      final s = await _open(t, note: false);
      await caretInTitle(t);
      final title = _fieldText(t, _title);
      await s.start(t, command);
      await t.sendKeyEvent(LogicalKeyboardKey.home);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      await s.answer(t, [file]);
      await typeText(t, 'x');
      expect(_fieldText(t, _title).length, title.length + 1);
      await s.w.close(t);
    });
  }

  testWidgets('a box gone on from, selected again from the page list, gets Delete', (t) async {
    final s = await _open(t);
    final before = s.ids;
    await s.start(t, 'noted.image.insert');
    final row = Focus.of(t.element(find.text('Beta').first));
    row.requestFocus();
    await pumpFrames(t);
    await s.answer(t, [_file('a.png', _png)]);
    final id = s.ids.difference(before).single!;
    expect(FocusManager.instance.primaryFocus, row);
    s.c.select(null);
    await pumpFrames(t);
    s.c.select(id);
    await pumpFrames(t);
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await pumpFrames(t);
    expect(s.ids, before);
    await s.w.close(t);
  });

  testWidgets('in Focus view an insert ends it and the new editor gets the keyboard', (t) async {
    final s = await _open(t);
    expect(s.c.enterFocusView('n'), isTrue);
    await pumpFrames(t);
    await s.w.editNote(t, 'n');
    final before = s.ids;
    await s.start(t, 'noted.code.insert');
    await _until(t, 'the code box', () => s.ids.difference(before).isNotEmpty);
    await pumpFrames(t);
    final id = s.ids.difference(before).single!;
    expect(s.c.focusViewId, isNull);
    expect(_keyboardBox(), id);
    await typeText(t, 'KEYS');
    expect(s.saved('n'), 'NOTE');
    await s.w.close(t);
  });

  // A new note left empty goes as the dialog takes its focus: the user hasn't
  // gone on.
  for (final from in ['a note', 'a new note left empty']) {
  testWidgets('the encrypted box, after its passphrase dialog from $from, gets what is typed next', (t) async {
    late final ShellWorld w;
    final access = EncryptedAccessService(
      currentPageId: () => w.nb.currentId,
      binderIdOfPage: (_) => null,
      binderTitle: (_) => null,
      searchScope: () => w.nb.searchScope(),
      disallowedBoxTypes: (id) => w.nb.disallowedBoxTypesFor(id),
      setCaptureExcluded: (_) async {},
      clipboard: SecureClipboard(platform: ClipboardPlatform.linux),
      platform: TargetPlatform.linux,
      web: false,
    );
    // The window gives the encrypted box's dialogs their place.
    appEncryptedAccess = access;
    addTearDown(() => appEncryptedAccess = null);
    w = await ShellWorld.open(t, modules: () => buildModules(encryptedAccess: access));
    await w.addNote(t, 'n', 'NOTE');
    await w.editNote(t, 'n');
    await pumpFrames(t);
    final c = w.nb.current!;
    Set<String?> ids() => {for (final n in c.page.nodes) n.id};
    String? empty;
    if (from != 'a note') {
      empty = c.createBoxAt(const Bounds(400, 300, 360, 40)).id;
      await pumpFrames(t);
      expect(c.editingId, empty);
    }
    final before = ids()..remove(empty);
    unawaited(w.canvas(t).commands.invoke('noted.encrypted.insert'));
    final first = find.byKey(const ValueKey('enc-passphrase'));
    await _until(t, 'the passphrase dialog', () => first.evaluate().isNotEmpty);
    await t.enterText(first, 'correct horse battery');
    await t.enterText(find.byKey(const ValueKey('enc-passphrase-confirm')), 'correct horse battery');
    await t.tap(find.byKey(const ValueKey('enc-ok')));
    await _until(t, 'the encrypted box', () => ids().difference(before).difference({empty}).isNotEmpty);
    await pumpFrames(t);
    final id = ids().difference(before).single!;
    expect(c.editingId, id);
    expect(_keyboardBox(), id);
    final sealed = (c.page.node(id) as BoxRecord).data!.decode().toString();
    await typeText(t, 'KEYS');
    FocusManager.instance.primaryFocus!.unfocus();
    await pumpFrames(t);
    expect((c.page.node(id) as BoxRecord).data!.decode().toString(), isNot(sealed), reason: 'it sealed what was typed');
    expect((c.page.node('n') as BoxRecord).snapshotText, 'NOTE');
    // Its auto-lock timer ends with it.
    access.dispose();
    await w.close(t);
  });
  }

  testWidgets('a page that turns read-only while an insert waits gets nothing', (t) async {
    final s = await _open(t);
    final before = s.ids;
    await s.start(t, 'noted.image.insert');
    s.c.readOnly = true;
    await pumpFrames(t);
    await s.answer(t, [_file('a.png', _png)], added: false);
    expect(s.ids, before);
    await s.w.close(t);
  });
}
