// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  const id = '0123456789abcdef';

  test('page and box links parse to their id', () {
    expect(parseNotedLink('noted:page/$id'), const NotedLink(NotedLinkKind.page, id));
    expect(parseNotedLink('noted:box/$id'), const NotedLink(NotedLinkKind.box, id));
    expect(parseNotedLink('  NOTED:box/$id\n'), const NotedLink(NotedLinkKind.box, id));
    expect(notedPageLink(id), 'noted:page/$id');
    expect(notedBoxLink(id), 'noted:box/$id');
    expect(parseNotedLink(notedBoxLink(id))!.href, 'noted:box/$id');
  });

  test('anything but exactly the two forms is not a Noted link', () {
    for (final bad in [
      '',
      'noted:',
      'noted:page',
      'noted:page/',
      'noted:page/abc',
      'noted:page/${id}0',
      'noted:page/${id.substring(1)}',
      'noted:page/0123456789ABCDEF',
      'noted:Page/$id',
      'noted:page/$id/',
      'noted:page/$id/../x',
      'noted:page/../$id',
      'noted:page//$id',
      'noted:page/$id?x',
      'noted:page/$id#x',
      'noted:page/$id x',
      'noted:page/$id\nx',
      'noted:other/$id',
      'noted:$id',
      'noted://page/$id',
      'xnoted:page/$id',
      'http://noted:page/$id',
    ]) {
      expect(parseNotedLink(bad), isNull, reason: bad);
    }
  });

  test('an export keeps only the text of a Noted link', () {
    expect(exportLinkTarget('noted:page/$id'), isNull);
    expect(exportLinkTarget('noted:box/$id'), isNull);
  });
}
