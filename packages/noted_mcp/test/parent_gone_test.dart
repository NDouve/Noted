// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The pages under a page whose file is missing or can't be read are Guarded in
// every answer of the local server and of a remote connection, and are back
// once the file reads (0109).

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';
import 'support/memory_inbox_store.dart';

const _parent = 'a400000000000001', _child = 'a400000000000002', _grandchild = 'a400000000000003', _top = 'a400000000000004';
const _word = {_child: 'okapi', _grandchild: 'quagga', _top: 'walrus'};

NotedPage _page(String id, {String? parent}) => page(
  id,
  'Page ${id.substring(15)}',
  parent: parent,
  nodes: [box('b$id', 'noted.note', simpleNote(_word[id] ?? 'parent'), const Bounds(0, 0, 100, 40))],
);

final class _Remote implements GrantStore, AuditSink {
  _Remote(this.binder);
  final Binder binder;

  @override
  Future<GrantSnapshot?> read(String connectionId) async =>
      GrantSnapshot(Connection('c', 'Claude'), '1', newProjectSalt(), [Grant(binder.id, 'f', Permission.read)]);

  @override
  Future<void> record(AiMcpLogEntry entry, {String? binderId}) async {}
}

final class _Folders implements FolderSource {
  _Folders(this.binder, this.files);
  final Binder binder;
  final Map<String, List<int>> Function() files;

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async => [BinderFolder(binder.id, 'f', FolderState.listed, files(), granted: true)];
}

void main() {
  final binder = Binder.create(title: 'Trips', color: binderPalette.first).withAiAccess(AiAccess.open);
  final good = writePage(_page(_parent).withMeta(_page(_parent).meta.withAiAccess(AiAccess.open)));
  late Directory data, folder;
  File at(String name) => File('${folder.path}/$name');

  setUp(() {
    final root = Directory.systemTemp.createTempSync('noted_mcp_parent');
    addTearDown(() => root.deleteSync(recursive: true));
    data = Directory('${root.path}/data')..createSync();
    folder = Directory('${root.path}/b')..createSync();
    File('${data.path}/binders.json').writeAsStringSync(jsonEncode({'format': 1, 'binders': [folder.path]}));
    at(binderFileName).writeAsStringSync(binder.write());
    at('$_parent.canvas').writeAsStringSync(good);
    for (final p in [_page(_child, parent: _parent), _page(_grandchild, parent: _child), _page(_top)]) {
      at('${p.id}.canvas').writeAsStringSync(writePage(p));
    }
  });

  // What list, read and search say of each page, on both servers over the same
  // files: the ids each answer shows.
  Future<Map<String, Set<String>>> shown() async {
    final out = <String, Set<String>>{};
    final local = NotedTools(await NotedLibrary.load(data));
    out['local list'] = {
      for (final p in _word.keys)
        if (local.listPages().text.contains(p)) p,
    };
    out['local read'] = {
      for (final e in _word.entries)
        if (local.readPage(e.key).text.contains(e.value)) e.key,
    };
    out['local read box'] = {
      for (final e in _word.entries)
        if (local.readBox('b${e.key}').text.contains(e.value)) e.key,
    };
    out['local search'] = {
      for (final e in _word.entries)
        if (local.search(e.value).text.contains(e.key)) e.key,
    };
    final remote = RemoteTools(
      _Remote(binder),
      _Folders(binder, () => {for (final f in folder.listSync().whereType<File>()) f.uri.pathSegments.last: f.readAsBytesSync()}),
      MemoryInboxStore(),
      _Remote(binder),
    );
    Future<String> ask(String tool, Map<String, Object?> args) async => (await remote.call('c', tool, args)).text;
    final list = await ask('list_pages', {});
    out['remote list'] = {
      for (final p in _word.keys)
        if (list.contains(p)) p,
    };
    out['remote read'] = {
      for (final e in _word.entries)
        if ((await ask('read_page', {'page_id': e.key})).contains(e.value)) e.key,
    };
    out['remote read box'] = {
      for (final e in _word.entries)
        if ((await ask('read_box', {'box_id': 'b${e.key}'})).contains(e.value)) e.key,
    };
    out['remote search'] = {
      for (final e in _word.entries)
        if ((await ask('search', {'query': e.value})).contains(e.key)) e.key,
    };
    return out;
  }

  final bad = <String, void Function(File f)>{
    'missing': (f) => f.deleteSync(),
    'not downloaded': (f) {
      f.deleteSync();
      at('.$_parent.canvas.icloud').writeAsStringSync('');
    },
    'not text': (f) => f.writeAsBytesSync([0xC3, 0x28, 0xFF]),
    'not a page': (f) => f.writeAsStringSync('not a page'),
    'a field twice': (f) => f.writeAsStringSync('${good.trimRight().substring(0, good.trimRight().length - 1)},"nodes":[]}'),
    'there in two copies': (f) => at('other.canvas').writeAsStringSync(good),
  };
  for (final e in bad.entries) {
    test('a parent that is ${e.key}', () async {
      final all = _word.keys.toSet();
      expect((await shown()).values, everyElement(all));
      e.value(at('$_parent.canvas'));
      final held = await shown();
      expect(held, {for (final k in held.keys) k: {_top}});
      for (final extra in ['.$_parent.canvas.icloud', 'other.canvas']) {
        if (at(extra).existsSync()) at(extra).deleteSync();
      }
      at('$_parent.canvas').writeAsStringSync(good);
      expect((await shown()).values, everyElement(all), reason: 'the file reads again');
    });
  }
}
