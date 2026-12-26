// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The source link in the panel: added, changed, removed and opened.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show NotedLink, notedPageLink;

import 'model_ui_support.dart';

const String _page = '0123456789abcdef';
const String _web = 'https://example.org/rack';

class _Host implements NotedLinkHost {
  List<LinkablePage> all = const [];

  @override
  Future<NotedLinkResult> open(NotedLink link) async => NotedLinkResult.opened;

  @override
  Future<List<LinkablePage>> pages() async => all;

  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async => const [];
}

final List<String> _opened = [];

Future<ModelWorld> _open(
  WidgetTester t, {
  Object? link,
  bool readOnly = false,
  bool gone = false,
  String? picks = _page,
  String pageId = 'p',
}) async {
  _opened.clear();
  notedLinkHost = _Host();
  addTearDown(() => notedLinkHost = null);
  final folder = ModelFolder();
  final data = modelData(folder, partsStl(), isThere: !gone, more: {'link': ?link});
  final w = ModelWorld(
    t,
    folder: folder,
    data: data,
    pageId: pageId,
    pickPage: (context, host) async => picks == null ? null : LinkablePage(picks, const ['Pages', 'Rack']),
    openLink: (url, {context}) async => _opened.add(url),
  );
  w.c.readOnly = readOnly;
  await w.pump(window: const Size(1100, 1500));
  await w.enter();
  return w;
}

Future<void> _press(ModelWorld w, String words) async {
  await w.tap(find.text(words));
}

Future<void> _type(ModelWorld w, String text) async {
  if (find.text('Add link').evaluate().isNotEmpty) await _press(w, 'Add link');
  await w.t.enterText(find.widgetWithText(TextField, 'Web address'), text);
  await w.settle();
}

void main() {
  testWidgets('an address is typed, added as one step, shown and opened', (t) async {
    final w = await _open(t);
    await _type(w, '  $_web ');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await w.settle();
    expect(w.saved.linkText, _web);
    expect(find.text(_web), findsOneWidget);
    await _press(w, 'Open');
    expect(_opened, [_web]);
    w.c.undo();
    await w.settle();
    expect(w.saved.linkText, '');
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a user and password in an address are not shown', (t) async {
    final w = await _open(t, link: 'https://me:secret@example.org/x');
    expect(find.text('https://example.org/x'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    await _press(w, 'Open');
    expect(_opened, ['https://me:secret@example.org/x']);
  });

  testWidgets('an address that is none is refused in words, and nothing is saved', (t) async {
    final w = await _open(t);
    await _type(w, 'file:///c/run.exe');
    await _press(w, 'Save link');
    expect(find.text('Type an address that starts with http:// or https://, or pick a page.'), findsOneWidget);
    expect(w.saved.linkText, '');
    await _type(w, _web);
    expect(find.text('Type an address that starts with http:// or https://, or pick a page.'), findsNothing);
  });

  testWidgets('a page is picked through the app\'s picker, and a cancelled one changes nothing', (t) async {
    final w = await _open(t);
    await _press(w, 'Add link');
    await _press(w, 'Choose page');
    expect(w.saved.linkText, 'noted:page/$_page');
    expect(find.text('Linked to a page'), findsOneWidget);
    await _press(w, 'Open');
    expect(_opened, ['noted:page/$_page']);
    expect(w.c.focusViewId, w.id, reason: 'another page takes the view away itself');
  });

  testWidgets('a picker left without a page changes nothing', (t) async {
    final w = await _open(t, picks: null);
    await _press(w, 'Add link');
    await _press(w, 'Choose page');
    expect(w.saved.linkText, '');
    expect(w.c.canUndo, isFalse);
  });

  testWidgets('a link is changed and removed, each undone', (t) async {
    final w = await _open(t, link: _web);
    await _press(w, 'Change');
    expect(find.widgetWithText(TextField, _web), findsOneWidget);
    await _type(w, 'https://example.org/other');
    await _press(w, 'Save link');
    expect(w.saved.linkText, 'https://example.org/other');
    await _press(w, 'Remove');
    expect(w.saved.linkText, '');
    w.c.undo();
    await w.settle();
    expect(w.saved.linkText, 'https://example.org/other');
    w.c.undo();
    await w.settle();
    expect(w.saved.linkText, _web);
  });

  testWidgets('Cancel and Escape leave the link as it was, and the view open', (t) async {
    final w = await _open(t, link: _web);
    await _press(w, 'Change');
    await _type(w, 'https://example.org/other');
    await _press(w, 'Cancel');
    await _press(w, 'Change');
    await t.tap(find.widgetWithText(TextField, _web));
    await w.settle();
    await w.key(LogicalKeyboardKey.escape);
    expect(find.byType(TextField).evaluate().length, 1, reason: 'the title only');
    expect(w.c.focusViewId, w.id);
    w.c.commitOpenEditors();
    await w.settle();
    expect(w.saved.linkText, _web);
  });

  testWidgets('an address typed and left is kept', (t) async {
    final w = await _open(t);
    await _type(w, _web);
    await w.leave();
    expect(w.saved.linkText, _web);
  });

  testWidgets('a typed address stays in the field while the panel is closed', (t) async {
    final w = await _open(t);
    await _type(w, _web);
    w.module.panel.toggle();
    await w.settle();
    w.module.panel.toggle();
    await w.settle();
    expect(find.widgetWithText(TextField, _web), findsOneWidget);
    w.c.commitOpenEditors();
    await w.settle();
    expect(w.saved.linkText, _web);
  });

  testWidgets('a half typed address is not saved on leaving', (t) async {
    final w = await _open(t, link: _web);
    await _press(w, 'Change');
    await _type(w, 'https://');
    await w.leave();
    expect(w.saved.linkText, _web);
  });

  testWidgets('a stored value that is no link is shown as text and cannot be opened', (t) async {
    final w = await _open(t, link: 'javascript:alert(1)');
    expect(find.text('javascript:alert(1)'), findsOneWidget);
    expect(find.text('This isn\'t a link that can be opened.'), findsOneWidget);
    expect(find.text('Open'), findsNothing);
    await _press(w, 'Remove');
    expect(w.saved.linkText, '');
  });

  testWidgets('the link works when the file cannot be shown', (t) async {
    final w = await _open(t, link: _web, gone: true);
    expect(w.control.hasModel, isFalse);
    await _press(w, 'Open');
    expect(_opened, [_web]);
    await _press(w, 'Remove');
    expect(w.saved.linkText, '');
  });

  testWidgets('a read-only page opens the link and changes none', (t) async {
    final w = await _open(t, link: _web, readOnly: true);
    for (final words in ['Change', 'Remove', 'Add link']) {
      expect(find.text(words), findsNothing);
    }
    await _press(w, 'Open');
    expect(_opened, [_web]);
  });

  testWidgets('a link to the open page leaves Focus view', (t) async {
    final w = await _open(t, link: 'noted:page/$_page', pageId: _page);
    await _press(w, 'Open');
    expect(w.c.focusViewId, isNull);
  });

  testWidgets('the address field takes the focus, and gives it back when left', (t) async {
    final w = await _open(t);
    for (final (opener, leave) in [('Add link', 'Cancel'), ('Change', 'Save link'), ('Change', 'Cancel')]) {
      final before = FocusManager.instance.primaryFocus;
      await _press(w, opener);
      final field = t.widget<EditableText>(find.byType(EditableText).last);
      expect(field.focusNode.hasPrimaryFocus, isTrue, reason: opener);
      t.testTextInput.enterText(_web);
      await w.settle();
      expect(field.controller.text, _web);
      await _press(w, leave);
      expect(FocusManager.instance.primaryFocus, same(before), reason: '$opener, $leave');
      if (find.text('Add link').evaluate().isNotEmpty) await _type(w, _web);
      if (find.text('Save link').evaluate().isNotEmpty) await _press(w, 'Save link');
    }
  });

  testWidgets('a link to a page shows its title, follows a rename, and is saved as before', (t) async {
    final w = await _open(t, link: notedPageLink(_page));
    final host = notedLinkHost! as _Host;
    expect(find.text('Linked to a page'), findsOneWidget);
    for (final title in ['Rack plan', 'Rack plan, second']) {
      host.all = [LinkablePage(_page, ['Pages', title])];
      w.control.say('built again');
      await w.settle();
      expect(find.text(title), findsOneWidget);
      expect(find.text('Linked to a page'), findsNothing);
    }
    expect(w.saved.linkText, notedPageLink(_page));
    expect(w.saved.link!.label, isNot(contains('Rack plan')));
    host.all = const [];
    w.control.closeNotice();
    await w.settle();
    expect(find.text('Linked to a page'), findsOneWidget);
    notedLinkHost = null;
    w.control.say('again');
    await w.settle();
    expect(find.text('Linked to a page'), findsOneWidget);
  });
}

