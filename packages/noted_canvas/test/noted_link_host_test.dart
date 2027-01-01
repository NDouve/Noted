// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _TextCodec extends BoxCodec<String> {
  const _TextCodec();
  @override
  String get typeId => 'test.text';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _TextModule extends BoxModule<String> {
  const _TextModule();
  @override
  BoxCodec<String> get codec => const _TextCodec();
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => Text(box.data);
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => Text(box.data);
}

class _Host implements NotedLinkHost {
  _Host(this.result);
  NotedLinkResult result;
  final List<NotedLink> opened = [];
  @override
  Future<NotedLinkResult> open(NotedLink link) async {
    opened.add(link);
    return result;
  }

  @override
  Future<List<LinkablePage>> pages() async => const [];
  @override
  Future<List<LinkableBox>> boxesOn(String pageId) async => const [];
}

BoxRecord textBox(String id, double x, double y) => BoxRecord.create(
  id: id,
  typeId: 'test.text',
  dataVersion: 1,
  bounds: Bounds(x, y, 200, 60),
  data: RawJson.encode(id),
  snapshotText: id,
  rev: 'r',
);

const _id = '0123456789abcdef';

void main() {
  tearDown(() => notedLinkHost = null);

  group('openNotedLink', () {
    Future<ScaffoldMessengerState> pump(WidgetTester t) async {
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      return ScaffoldMessenger.of(t.element(find.byType(Scaffold)));
    }

    testWidgets('a page or box link goes to the host and shows nothing when it opens', (t) async {
      final m = await pump(t);
      final host = _Host(NotedLinkResult.opened);
      notedLinkHost = host;
      expect(await openNotedLink('noted:page/$_id', messenger: m), isTrue);
      expect(await openNotedLink('noted:box/$_id', messenger: m), isTrue);
      await t.pump();
      expect(host.opened, [const NotedLink(NotedLinkKind.page, _id), const NotedLink(NotedLinkKind.box, _id)]);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a page the user chose to stay on shows nothing', (t) async {
      final m = await pump(t);
      notedLinkHost = _Host(NotedLinkResult.cancelled);
      expect(await openNotedLink('noted:page/$_id', messenger: m), isTrue);
      await t.pump();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a page or box that is gone shows a short message', (t) async {
      final m = await pump(t);
      final host = _Host(NotedLinkResult.pageGone);
      notedLinkHost = host;
      expect(await openNotedLink('noted:page/$_id', messenger: m), isTrue);
      await t.pump();
      expect(find.text("That page isn't there."), findsOneWidget);
      host.result = NotedLinkResult.boxGone;
      expect(await openNotedLink('noted:box/$_id', messenger: m), isTrue);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(find.text("That box isn't there."), findsOneWidget);
    });

    testWidgets('other noted: forms and other links are not opened here', (t) async {
      final m = await pump(t);
      final host = _Host(NotedLinkResult.opened);
      notedLinkHost = host;
      for (final href in [
        'noted:other/$_id',
        'noted:page/$_id/..',
        'noted:page/abc',
        'noted:$_id',
        'https://example.com',
        '',
      ]) {
        expect(await openNotedLink(href, messenger: m), isFalse, reason: href);
      }
      expect(host.opened, isEmpty);
    });

    testWidgets('without a host a page link is left to the usual question', (t) async {
      final m = await pump(t);
      expect(await openNotedLink('noted:page/$_id', messenger: m), isFalse);
    });

    testWidgets('a host that fails says the link can\'t be opened', (t) async {
      final m = await pump(t);
      notedLinkHost = _ThrowingHost();
      expect(await openNotedLink('noted:page/$_id', messenger: m), isTrue);
      await t.pump();
      expect(find.text("This link can't be opened."), findsOneWidget);
    });
  });

  testWidgets('a reveal request selects the box on its own page and leaves another page\'s alone', (t) async {
    final modules = ModuleRegistry()..register(const _TextModule(), alwaysOn: true, isDefault: true);
    final requests = ValueNotifier<BoxRevealRequest?>(null);
    t.view.physicalSize = const Size(1000, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var p = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    for (final b in [textBox('a', 0, 0), textBox('c', 2400, 1800)]) {
      p = p.insertNode(b);
    }
    final c = CanvasController(p, modules);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c, revealRequests: requests))));
    await t.pump();
    requests.value = const BoxRevealRequest(pageId: 'other', boxId: 'c');
    await t.pump();
    expect(c.selectedId, isNull);
    expect(requests.value, isNotNull);
    requests.value = const BoxRevealRequest(pageId: 'p', boxId: 'c');
    await t.pump();
    await t.pump();
    expect(requests.value, isNull);
    expect(c.selectedId, 'c');
    // A box that isn't on the page changes nothing.
    requests.value = const BoxRevealRequest(pageId: 'p', boxId: 'zz');
    await t.pump();
    await t.pump();
    expect(c.selectedId, 'c');
  });
}

class _ThrowingHost extends _Host {
  _ThrowingHost() : super(NotedLinkResult.opened);
  @override
  Future<NotedLinkResult> open(NotedLink link) async => throw StateError('x');
}
