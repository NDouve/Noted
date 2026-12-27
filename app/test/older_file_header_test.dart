// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An older page file that sync puts back (0315) brings nothing, its header
// neither: the page's title, AI access and settings stay as they are here.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/versions_world.dart';

const _minute = Duration(minutes: 1);

void main() {
  late VersionsDevice d;
  late String old;
  late Map<String, String> was;

  Map<String, String> header() => {
    for (final (k, v) in readPage(d.file.readAsStringSync()).meta.fields.entries) k: v.text,
  };

  setUp(() async {
    d = VersionsDevice(versionsFolder());
    await d.start();
    await d.newPage();
    await d.nb.setAiAccess(d.page, AiAccess.open);
    await d.nb.rename(d.page, 'Earlier');
    await d.nb.setBoxType(d.page, 'noted.drawing', true);
    old = await d.save('OLD');
    await d.nb.setAiAccess(d.page, AiAccess.guarded);
    await d.nb.rename(d.page, 'Later');
    await d.nb.setBoxType(d.page, 'noted.drawing', false);
    await d.save('NEW');
    was = header();
    expect(was, isNot({for (final (k, v) in readPage(old).meta.fields.entries) k: v.text}), reason: 'control');
  });

  test('open', () async {
    await d.arrives(old);
    expect(d.nb.current!.page.meta.title, 'Later');
    await d.saved();
    await d.pass(_minute);
    expect(header(), was);
    expect(d.texts(), ['NEW', 'OLD']);
  });

  test('closed', () async {
    await d.leave();
    await d.arrives(old);
    await d.pass(_minute);
    expect(header(), was);
    expect(d.texts(), ['NEW', 'OLD']);
  });

  test('after a restart', () async {
    await d.leave();
    await d.quit();
    await d.arrives(old, seen: false);
    await d.start();
    await d.pass(_minute);
    expect(header(), was);
    expect(d.texts(), ['NEW', 'OLD']);
  });

  test('beside an edit elsewhere of another box, made from the older version', () async {
    final second = d.nb.current!.createBoxAt(const Bounds(500, 10, 0, 0)).id;
    await d.nb.setAiAccess(d.page, AiAccess.open);
    final wasOpen = await d.saved();
    await d.nb.setAiAccess(d.page, AiAccess.guarded);
    await d.nb.rename(d.page, 'Newest');
    await d.save('PRIVATE');
    was = header();
    await d.leave();
    await d.arrives(typedInto(wasOpen, second, 'EDIT'));
    await d.pass(_minute);
    expect(header(), was);
    expect(d.texts(), ['PRIVATE']);
    expect(textsOf(readPage(d.file.readAsStringSync()), second), ['EDIT']);
  });
}
