// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, idWriter, token, writeStore;
import 'fixture.dart';

// A box type the page or binder disallows behaves like a switched-off module
// for merge requests (0166): never decoded, listed unavailable. Reads and
// search still show it (0111, they only show what a switched-off module still
// renders), and the closed write refuses it. The note type is always on.

const _pageId = 'f0000000000000b1';
const _childId = 'f0000000000000b2';
const _secret = 'OFF-SECRET-4417';

void main() {
  late Directory root;
  late Directory data;
  late List<String> decoded;

  Object? counting(RawJson r) {
    decoded.add(r.text);
    return r.decode();
  }

  const at = Bounds(0, 0, 100, 40);

  Map<String, Object?> imageData(String alt) => {
    'image': {'name': 'cat.png', 'size': 3, 'hash': 'h', 'file': 'h.png'},
    'width': 1,
    'height': 1,
    'alt': alt,
  };

  List<CanvasNode> boxes() => [
    box('note', 'noted.note', simpleNote('zebra note $_secret'), at),
    box('ai', aiBoxTypeId, aiBoxData('zebra ai $_secret'), at),
    box('img', 'noted.image', imageData(_secret), at),
    box('file', 'noted.file', {
      'file': {'name': '$_secret.pdf', 'size': 9, 'hash': 'f'},
    }, at),
  ];

  String pagePath(Directory dir, String id) => '${dir.path}/$id.canvas';

  // A page in the data folder's own pages folder that disallows [types].
  void writePageIn(Directory dir, String id, {Iterable<String> off = const [], String? parent, List<CanvasNode>? nodes}) {
    var p = page(id, 'Off page', ai: 'open', parent: parent, nodes: nodes ?? boxes());
    var meta = p.meta;
    for (final t in off) {
      meta = meta.withBoxType(t, false);
    }
    p = p.withMeta(meta);
    File(pagePath(dir, id)).writeAsStringSync(writePage(p));
  }

  Directory pages() => Directory('${data.path}/pages');

  Future<NotedTools> tools() async => NotedTools(await NotedLibrary.load(data), decode: counting);

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_off');
    data = writeFixture(root);
    decoded = [];
  });
  tearDown(() => root.deleteSync(recursive: true));

  group('reads and search still show a disallowed box (0111)', () {
    test('a disallowed AI box is decoded, read and found by search; only merge requests gate it', () async {
      writePageIn(pages(), _pageId, off: [aiBoxTypeId, 'noted.image', 'noted.file']);
      final t = await tools();
      expect(t.library.page(_pageId)!.disallowed, containsAll([aiBoxTypeId, 'noted.image', 'noted.file']));
      final out = t.readPage(_pageId).text;
      expect(out, contains('zebra ai'));
      expect(out, contains('[image: $_secret]'));
      expect(out, contains('[file: $_secret.pdf]'));
      expect(t.readBox('ai', pageId: _pageId).text, contains('zebra ai'));
      expect(t.readGrantedBox(AiLinkBoxGrant(page: _pageId, box: 'ai')).text, contains('zebra ai'));
      expect(t.search('zebra').text, contains('box ai'));
    });

    test('a page that allows the types has an empty disallowed set (guard)', () async {
      writePageIn(pages(), _pageId);
      final t = await tools();
      expect(t.library.page(_pageId)!.disallowed, isEmpty);
    });

    test('the note type is always on: a stored false for it is ignored', () async {
      writePageIn(pages(), _pageId, off: ['noted.note']);
      final t = await tools();
      expect(t.library.page(_pageId)!.disallowed, isNot(contains('noted.note')));
    });

    test('a binder disallows the type, the page and its subpage inherit; a page cannot allow it again', () async {
      final trips = Directory('${root.path}/Trips');
      final file = File('${trips.path}/$binderFileName');
      file.writeAsStringSync(Binder.parse(file.readAsStringSync()).withBoxType('noted.image', false).write());
      writePageIn(trips, _pageId);
      // The subpage says "allowed": lower levels can only tighten.
      var child = page(_childId, 'Child', ai: 'open', parent: _pageId, nodes: boxes());
      child = child.withMeta(child.meta.withBoxType('noted.image', true));
      File(pagePath(trips, _childId)).writeAsStringSync(writePage(child));
      final t = await tools();
      for (final id in [_pageId, _childId]) {
        expect(t.library.page(id)!.disallowed, {'noted.image'}, reason: id);
      }
    });
  });


  group('strict reading of the page tree', () {
    void listFolders({List<Directory> standalone = const [], List<Directory> binders = const []}) {
      File('${data.path}/binders.json').writeAsStringSync(
        jsonEncode({
          'format': 1,
          'binders': [for (final b in binders) b.path],
          'standaloneFolders': [for (final s in standalone) s.path],
        }),
      );
    }

    void save(Directory dir, NotedPage p) => File(pagePath(dir, p.id)).writeAsStringSync(writePage(p));

    NotedPage withOff(NotedPage p, String type) => p.withMeta(p.meta.withBoxType(type, false));

    test('a parent with two copies: a type disallowed by either copy is off for the subpage', () async {
      final a = Directory('${root.path}/CopyA')..createSync();
      final b = Directory('${root.path}/CopyB')..createSync();
      final parent = page(_pageId, 'Parent', ai: 'open');
      save(a, parent); // the first copy allows everything
      save(b, withOff(parent, 'noted.image'));
      save(a, page(_childId, 'Child', ai: 'open', parent: _pageId, nodes: boxes()));
      listFolders(standalone: [a, b]);
      final library = await NotedLibrary.load(data);
      expect(library.page(_childId)!.disallowed, contains('noted.image'));
    });

    test('a type a binder disallows reaches a subpage in another folder through a shared folder', () async {
      final shared = Directory('${root.path}/Shared')..createSync();
      final other = Directory('${root.path}/Other')..createSync();
      File('${shared.path}/$binderFileName').writeAsStringSync(
        Binder.create(title: 'Shared', color: binderPalette.first)
            .withAiAccess(AiAccess.open)
            .withBoxType('noted.image', false)
            .write(),
      );
      save(shared, page(_pageId, 'Parent', ai: 'open'));
      save(other, page(_childId, 'Child', ai: 'open', parent: _pageId, nodes: boxes()));
      listFolders(standalone: [shared, other], binders: [shared]);
      final library = await NotedLibrary.load(data);
      expect(library.page(_pageId)!.disallowed, contains('noted.image'));
      expect(library.page(_childId)!.disallowed, contains('noted.image'));
    });

    test('a shared folder whose binder file cannot be read: every switchable type is off, the note stays', () async {
      final shared = Directory('${root.path}/Shared')..createSync();
      File('${shared.path}/$binderFileName').writeAsStringSync('{ not a binder');
      save(shared, page(_pageId, 'Shared page', ai: 'open', nodes: boxes()));
      listFolders(standalone: [shared], binders: [shared]);
      final library = await NotedLibrary.load(data);
      final off = library.page(_pageId)!.disallowed;
      expect(off, containsAll([aiBoxTypeId, 'noted.image', 'noted.file', 'noted.drawing']));
      expect(off, isNot(contains('noted.note')));
      // Reads still show the box (0111).
      final t = NotedTools(library, openPages: false, decode: counting);
      expect(t.readGrantedBox(AiLinkBoxGrant(page: _pageId, box: 'ai')).text, contains('zebra ai'));
    });

    test('a same-folder conflict copy of the parent that disallows AI counts for the subpage (copy not served)', () async {
      final dir = Directory('${root.path}/Same')..createSync();
      final parent = page(_pageId, 'Parent', ai: 'open');
      save(dir, parent); // the served copy allows everything
      File('${dir.path}/parent-conflict-copy.canvas').writeAsStringSync(writePage(withOff(parent, aiBoxTypeId)));
      final mine = box('cn', aiBoxTypeId, aiBoxData('mine'), at);
      final theirs = box('cn', aiBoxTypeId, aiBoxData('theirs $_secret'), at);
      save(
        dir,
        page(
          _childId,
          'Child',
          ai: 'open',
          parent: _pageId,
          nodes: [mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'PC-B'))],
        ),
      );
      listFolders(standalone: [dir]);
      final library = await NotedLibrary.load(data);
      expect(library.page(_childId)!.disallowed, contains(aiBoxTypeId));
      final t = NotedTools(library, granted: {_pageId, _childId}, decode: counting);
      expect(t.conflictVersions(_childId, 'cn'), isNull);
      expect(decoded, isEmpty);
    });
  });


  group('merge requests', () {
    Future<NotedTools> conflicted({required bool off}) async {
      final mine = box('cn', aiBoxTypeId, aiBoxData('mine'), at);
      final theirs = box('cn', aiBoxTypeId, aiBoxData('theirs $_secret'), at);
      writePageIn(
        pages(),
        _pageId,
        off: off ? [aiBoxTypeId] : const [],
        nodes: [mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5, device: 'PC-B'))],
      );
      return tools();
    }

    test('a conflicted AI box of a disallowed type has no versions: unavailable, no decode', () async {
      final t = await conflicted(off: true);
      expect(t.conflictVersions(_pageId, 'cn'), isNull);
      expect(decoded, isEmpty);
    });

    test('the same conflict on a page that allows the type shows both versions (guard)', () async {
      final t = await conflicted(off: false);
      final v = t.conflictVersions(_pageId, 'cn')!;
      expect(v.theirs, contains(_secret));
    });
  });

  group('closed write', () {
    NotedToolbox toolbox({bool refuses = false}) => NotedToolbox(
      data,
      session: 's',
      app: 'Test App 1.2',
      greetingTimeout: const Duration(milliseconds: 500),
      responseTimeout: const Duration(seconds: 5),
      boxDecode: counting,
      beforeClosedHold: refuses ? (_) async => fail('the hold was taken') : null,
      beforeClosedReplace: refuses ? (_) async => fail('the page was replaced') : null,
    );

    void allow(String id) => writeStore(
      data,
      [codeOf(idWriter, AiCodeTarget.box(id, page: _pageId), role: 'writer')],
      {
        id: {'closedWrites': true, 'writerPermission': 'append'},
      },
    );

    test('a write to an AI box of a type the page disallows is refused: no hold, no decode, bytes identical', () async {
      writePageIn(pages(), _pageId, off: [aiBoxTypeId]);
      allow('ai');
      final path = pagePath(pages(), _pageId);
      final before = File(path).readAsBytesSync();
      final out = await toolbox(refuses: true).writeBox(boxId: 'ai', code: token(idWriter), mode: 'append', content: 'more');
      expect(out.isError, isTrue);
      expect(out.text, startsWith('This box does not take writes from an AI right now'));
      expect(File(path).readAsBytesSync(), before);
      expect(decoded, isEmpty);
    });

    test('a page that allows the AI box is written (guard)', () async {
      writePageIn(pages(), _pageId);
      allow('ai');
      final out = await toolbox().writeBox(boxId: 'ai', code: token(idWriter), mode: 'append', content: 'more');
      expect(out.isError, isFalse, reason: out.text);
    });

    test('a write to the AI box leaves a disallowed image box byte for byte', () async {
      writePageIn(pages(), _pageId, off: ['noted.image']);
      allow('ai');
      final path = pagePath(pages(), _pageId);
      final before = File(path).readAsStringSync();
      final out = await toolbox().writeBox(boxId: 'ai', code: token(idWriter), mode: 'append', content: 'more');
      expect(out.isError, isFalse, reason: out.text);
      final after = File(path).readAsStringSync();
      expect(after, isNot(before));
      String nodeOf(String text, String id) {
        final nodes = JsonSpanReader.objectEntrySpans(text).firstWhere((e) => e.$1 == 'nodes');
        final array = text.substring(nodes.$2, nodes.$3);
        for (final (s, e) in JsonSpanReader.arrayItemSpans(array)) {
          if (array.substring(s, e).contains('"id":"$id"')) return array.substring(s, e);
        }
        fail('box $id not in the file');
      }

      expect(nodeOf(after, 'img'), nodeOf(before, 'img'));
      expect(nodeOf(after, 'note'), nodeOf(before, 'note'));
      expect(decoded.where((d) => d.contains('cat.png')), isEmpty);
    });
  });
}
