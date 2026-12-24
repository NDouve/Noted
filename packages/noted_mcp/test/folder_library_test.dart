// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';

// NotedLibrary.fromFolders over files already read gives the pages, access and
// box types that a load of the same folders from disk gives.

const _p1 = 'a300000000000001', _p2 = 'a300000000000002', _p3 = 'a300000000000003', _p4 = 'a300000000000004';

String _page(String id, {String? parent, String? ai, String? off}) {
  final p = page(id, 'Page $id', parent: parent, ai: ai);
  return writePage(off == null ? p : p.withMeta(p.meta.withBoxType(off, false)));
}

// [text] with a second header.
String _twice(String text, Map<String, Object?> header) =>
    '${text.trimRight().substring(0, text.trimRight().length - 1)},"noted":${jsonEncode({'format': 1, ...header})}}';

void main() {
  final trips = Binder.create(title: 'Trips', color: binderPalette.first).withAiAccess(AiAccess.open);
  final work = Binder.create(title: 'Work', color: binderPalette.first).withAiAccess(AiAccess.privileged);
  final attic = Binder.create(title: 'Attic', color: binderPalette.first);

  // What of [lib] matters, without its folders' names.
  Object seen(NotedLibrary lib) => {
    'pages': {for (final p in lib.pages) p.id: '${p.access.name} ${p.locked} ${p.disallowed.toList()..sort()} ${p.location.binder?.title}'},
    'ambiguous': lib.ambiguous.toList()..sort(),
    'all ambiguous': lib.allAmbiguous,
    'binders': [for (final b in lib.binders) b.name],
    'unusable': lib.unusableBinders.length,
    'proposals': [
      for (final b in lib.binders) [for (final e in b.proposals) e.record?.id],
    ],
  };

  // [folders] as files on disk and as bytes, each loaded.
  Future<(NotedLibrary, NotedLibrary)> both(List<(Binder, Map<String, String>)> folders) async {
    final root = Directory.systemTemp.createTempSync('noted_mcp_folders');
    addTearDown(() => root.deleteSync(recursive: true));
    final data = Directory('${root.path}/data')..createSync();
    final dirs = <String>[];
    for (final (i, (_, files)) in folders.indexed) {
      final dir = Directory('${root.path}/b$i')..createSync();
      dirs.add(dir.path);
      for (final e in files.entries) {
        File('${dir.path}/${e.key}').writeAsStringSync(e.value);
      }
    }
    File('${data.path}/binders.json').writeAsStringSync(jsonEncode({'format': 1, 'binders': dirs}));
    return (
      await NotedLibrary.load(data),
      NotedLibrary.fromFolders([
        for (final (b, files) in folders)
          BinderFolder(b.id, 'f-${b.id}', FolderState.listed, {for (final e in files.entries) e.key: utf8.encode(e.value)}),
      ]),
    );
  }

  final tripsFile = {binderFileName: trips.write()}, workFile = {binderFileName: work.write()};
  final cases = <String, (List<(Binder, Map<String, String>)>, Map<String, String?>)>{
    'a page tree with every access': (
      [
        (
          trips,
          {
            ...tripsFile,
            '$_p1.canvas': _page(_p1, ai: 'privileged', off: 'noted.image'),
            '$_p2.canvas': _page(_p2, parent: _p1),
            '$_p3.canvas': _page(_p3, ai: 'guarded'),
          },
        ),
        (work, {...workFile, '$_p4.canvas': _page(_p4)}),
      ],
      {_p1: 'privileged', _p2: 'privileged', _p3: 'guarded', _p4: 'privileged'},
    ),
    'a page whose parent is missing': (
      [
        (trips, {...tripsFile, '$_p2.canvas': _page(_p2, parent: _p1), '$_p3.canvas': _page(_p3)}),
      ],
      {_p2: 'guarded', _p3: 'open'},
    ),
    'a copy in the same binder': (
      [
        (trips, {...tripsFile, '$_p1.canvas': _page(_p1), '$_p1 (1).canvas': _page(_p1), '$_p2.canvas': _page(_p2, parent: _p1)}),
      ],
      {_p2: 'guarded'},
    ),
    'a copy in another binder': (
      [
        (trips, {...tripsFile, '$_p1.canvas': _page(_p1), '$_p2.canvas': _page(_p2)}),
        (work, {...workFile, '$_p1.canvas': _page(_p1)}),
      ],
      {_p2: 'open'},
    ),
    'a parent refused for two headers, the restriction under the other id': (
      [
        (
          trips,
          {
            ...tripsFile,
            '$_p1.canvas': _twice(_page(_p1), {
              'pageId': _p4,
              'title': 'P',
              'order': 0,
              'boxTypes': {'noted.image': false},
            }),
            '$_p2.canvas': _page(_p2, parent: _p1),
          },
        ),
      ],
      {_p1: null, _p2: 'guarded'},
    ),
    'a parent that doesn\'t parse': (
      [
        (trips, {...tripsFile, '$_p1.canvas': 'not a page', '$_p2.canvas': _page(_p2, parent: _p1), '$_p3.canvas': _page(_p3)}),
      ],
      {_p1: null, _p2: 'guarded', _p3: 'open'},
    ),
    'a page that isn\'t downloaded': (
      [
        (trips, {...tripsFile, '.$_p1.canvas.icloud': 'x', '$_p2.canvas': _page(_p2, parent: _p1), '$_p3.canvas': _page(_p3)}),
      ],
      {_p1: null, _p2: 'guarded', _p3: 'open'},
    ),
    'a file that is no page': (
      [
        (trips, {...tripsFile, 'My notes.canvas': 'not a page', '$_p3.canvas': _page(_p3)}),
      ],
      {_p3: 'open'},
    ),
    'a binder file that can\'t be used': (
      [
        (trips, {binderFileName: '{', '$_p1.canvas': _page(_p1)}),
        (work, {...workFile, '$_p2.canvas': _page(_p2)}),
      ],
      {_p1: null, _p2: 'privileged'},
    ),
    'proposals in the binder file and its copies': (
      [
        (
          trips,
          {
            binderFileName: trips.withTrackerProposals([
              const TrackerProposalEntry('{"id":"t1","state":"rejected","decidedAt":1}', null),
            ]).write(),
            'noted-binder (1).json': trips.withTrackerProposals([
              const TrackerProposalEntry('{"id":"t2","state":"rejected","decidedAt":1}', null),
            ]).write(),
            'noted-binder (2).json': attic.withTrackerProposals([
              const TrackerProposalEntry('{"id":"t3","state":"rejected","decidedAt":1}', null),
            ]).write(),
          },
        ),
      ],
      {},
    ),
  };
  cases.forEach((name, c) {
    test('$name: as a load from disk', () async {
      final (disk, bytes) = await both(c.$1);
      expect(seen(bytes), seen(disk));
      c.$2.forEach((id, access) => expect(bytes.page(id)?.access.name, access, reason: id));
    });
  });

  test('proposals of another binder\'s copy don\'t count', () async {
    final (_, bytes) = await both(cases['proposals in the binder file and its copies']!.$1);
    expect([for (final e in bytes.binders.single.proposals) e.record?.id], ['t1', 't2']);
  });

  BinderFolder folder(Binder b, Map<String, String?> files, {bool granted = true, FolderState state = FolderState.listed, String? id}) =>
      BinderFolder(b.id, id ?? 'f-${b.id}', state, {
        for (final e in files.entries) e.key: e.value == null ? null : utf8.encode(e.value!),
      }, granted: granted);

  test('a page that can\'t be read keeps its id: a copy of it isn\'t served, and a page under it is Guarded', () {
    final lib = NotedLibrary.fromFolders([
      folder(trips, {...tripsFile, '$_p1.canvas': _page(_p1), '$_p2.canvas': _page(_p2, parent: _p1), '$_p3.canvas': _page(_p3)}),
      folder(work, {...workFile, '$_p1.canvas': null}),
    ]);
    expect(lib.ambiguous, {_p1});
    expect(
      [lib.page(_p1)?.access ?? AiAccess.guarded, lib.page(_p2)!.access, lib.page(_p3)!.access],
      [AiAccess.guarded, AiAccess.guarded, AiAccess.open],
    );
  });

  test('a page that isn\'t downloaded keeps its id: a copy of it isn\'t served', () async {
    final (disk, bytes) = await both([
      (trips, {...tripsFile, '$_p1.canvas': _page(_p1), '$_p3.canvas': _page(_p3)}),
      (work, {...workFile, '.$_p1.canvas.icloud': 'x'}),
    ]);
    expect(seen(bytes), seen(disk));
    expect(bytes.ambiguous, {_p1});
    expect(bytes.page(_p3)!.access, AiAccess.open);
  });

  test('a binder that isn\'t granted gives its page ids and nothing else', () {
    final lib = NotedLibrary.fromFolders([
      folder(trips, {...tripsFile, '$_p1.canvas': _page(_p1), '$_p2.canvas': _page(_p2)}),
      folder(work, {...workFile, '$_p1.canvas': _page(_p1), '$_p3.canvas': _page(_p3)}, granted: false),
      folder(attic, {binderFileName: '{'}, granted: false),
    ]);
    expect(lib.ambiguous, {_p1});
    expect(lib.page(_p2)!.access, AiAccess.open);
    expect(lib.page(_p3), isNull);
    expect([for (final b in lib.binders) b.name], ['Trips']);
    expect(lib.unusableBinders, isEmpty);
  });

  test('a page file that can\'t be read and has no id in its name may be any page: every page is Guarded', () {
    final lib = NotedLibrary.fromFolders([
      folder(trips, {...tripsFile, '$_p1.canvas': _page(_p1), 'My notes.canvas': null}),
    ]);
    expect(lib.allAmbiguous, isTrue);
    expect(lib.page(_p1)?.access ?? AiAccess.guarded, AiAccess.guarded);
  });

  test('a folder that couldn\'t be listed, granted or not, guards every page', () {
    for (final granted in [true, false]) {
      final lib = NotedLibrary.fromFolders([
        folder(trips, {...tripsFile, '$_p1.canvas': _page(_p1)}),
        folder(work, {}, granted: granted, state: FolderState.failed),
      ]);
      expect(lib.page(_p1)?.access ?? AiAccess.guarded, AiAccess.guarded, reason: '$granted');
    }
  });

  test('input no storage should give is refused whole', () {
    final files = {...tripsFile, '$_p1.canvas': _page(_p1)};
    for (final (why, folders) in [
      ('a folder twice', [folder(trips, files, id: 'f'), folder(work, workFile, id: 'f')]),
      ('a granted binder twice', [folder(trips, files, id: 'f'), folder(trips, files, id: 'g')]),
      ('no folder id', [folder(trips, files, id: '')]),
      ('files in a folder that is gone', [folder(trips, files, state: FolderState.absent)]),
      for (final name in ['', '.', '..', 'a/b.canvas', r'a\b.canvas', 'a\u0000.canvas'])
        (
          'the name "$name"',
          [
            folder(trips, {...files, name: 'x'}),
          ],
        ),
    ]) {
      expect(() => NotedLibrary.fromFolders(folders), throwsFormatException, reason: why);
    }
  });
}
