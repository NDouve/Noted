// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two devices with one page, and a conflict copy that one of them merged and
// keeps until its re-check (0183). The other device then changes the page in
// the ordinary way; its file arrives; the re-check runs. Nothing the user did
// there may be taken back or put down as a conflict.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/real_io.dart';

final String _sep = Platform.pathSeparator;

Map<String, Object?> _doc(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

final BoxCodec<Object?> _codec = buildModules().codecs.codecFor('noted.note')!;

class _Device {
  _Device(Directory top, String name)
    : pages = Directory('${top.path}$_sep$name-pages')..createSync(),
      recovery = Directory('${top.path}$_sep$name-recovery') {
    nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: const Duration(hours: 1),
      recoveryDirectory: recovery,
      backoffFirst: const Duration(hours: 1),
      folderCheckInterval: Duration.zero,
      // The re-check runs only when a test asks for it.
      copyRetireAfter: const Duration(hours: 1),
    );
  }

  final Directory pages;
  final Directory recovery;
  late final Notebook nb;
  late String page;

  File get file => File('${pages.path}$_sep$page.canvas');
  String get text => file.readAsStringSync();

  Future<void> settle() => realIoUntil(
    () => (nb.inFlightForTest?.split('; ') ?? const []).every(
      (p) => p.isEmpty || p.contains('autosave timer'),
    ),
    'the notebook',
  );

  String newBox(String text, double y) {
    final id = nb.current!.createBoxAt(Bounds(10, y, 0, 0)).id;
    type(id, text);
    return id;
  }

  void type(String box, String text) =>
      nb.current!.commit(box, _codec.decode(_doc(text), 1));

  Future<void> save() async {
    await nb.flush();
    await settle();
  }

  Future<void> open() async {
    await nb.open(page);
    await settle();
  }

  Future<void> leave() async {
    final other = nb.tree.roots.where((p) => p.id != page).firstOrNull?.id;
    other == null ? await nb.createPage() : await nb.open(other);
    await settle();
  }

  /// A sync client puts [text] in the page's file, or in the file [name].
  Future<void> arrives(String text, {String? name}) async {
    final to = name == null ? file : File('${pages.path}$_sep$name');
    File('${pages.path}${_sep}t.tmp')
      ..writeAsStringSync(text)
      ..renameSync(to.path);
    await nb.filesChanged([to.path]);
    await settle();
  }

  Future<void> recheck() async {
    expect(
      await nb.recheckConsumedCopiesForTest(),
      isEmpty,
      reason: 'no re-check was skipped',
    );
    await settle();
  }

  /// The boxes in the file: what each shows, and what is recorded against it.
  List<String> get saved => _shows(readPage(text));

  /// The same, of the page as it is on screen.
  List<String> get onScreen => _shows(nb.current!.page);
}

List<String> _shows(NotedPage page) => [
  for (final n in page.nodes.whereType<BoxRecord>())
    [
      n.snapshotText,
      for (final c in n.conflicts)
        'conflict: ${c.node == null ? '(deleted)' : (readNode(c.node!, fallbackId: '') as BoxRecord).snapshotText}',
    ].join(', '),
];

void main() {
  late Directory top;
  late _Device a;
  late _Device b;
  late String box; // the box both devices have
  late String start; // the file as both first have it

  setUp(() async {
    top = Directory.systemTemp.createTempSync('noted_two_device');
    a = _Device(top, 'a');
    b = _Device(top, 'b');
    await a.nb.load();
    await a.settle();
    a.page = b.page = await a.nb.createPage();
    await a.open();
    box = a.newBox('T0.', 10);
    await a.save();
    start = a.text;
    b.file.writeAsStringSync(start);
    await b.nb.load();
    await b.settle();
    await b.open();
  });

  tearDown(() async {
    a.nb.dispose();
    b.nb.dispose();
    await deleteTestFolder(top);
  });

  // b has a box of its own, and then a conflict copy with the file both started
  // from, which it merges and keeps for the re-check. a gets b's file, b's
  // page is closed.
  Future<void> bKeepsACopy() async {
    b.newBox('other.', 100);
    await b.save();
    await b.leave();
    await b.arrives(start, name: '${b.page}-DESKTOP-1.canvas');
    expect(
      b.nb.consumedCopiesForTest,
      hasLength(1),
      reason: 'set-up: the copy waits for its re-check',
    );
    expect(b.saved, ['T0.', 'other.'], reason: 'set-up: the merge');
    await a.arrives(b.text);
    expect(a.onScreen, ['T0.', 'other.'], reason: 'set-up: a has what b has');
  }

  test('A: a box that Undo took away on one device does not come back from the other', () async {
    await bKeepsACopy();
    a.nb.current!.undo(); // the box a made
    expect(a.onScreen, ['other.'], reason: 'set-up: Undo took it');
    await a.save();
    await b.arrives(a.text);
    expect(b.saved, ['other.'], reason: 'set-up: b has taken in the Undo');

    await b.recheck();
    expect(b.saved, ['other.'], reason: 'b, after its re-check');
    await a.arrives(b.text);
    expect(a.onScreen, ['other.'], reason: 'a, once it has b\'s file');
    expect(a.saved, ['other.']);
  });

  test(
    'B: text typed over twice on one device is not a conflict on the other',
    () async {
      await bKeepsACopy();
      a.type(box, 'T1.');
      a.type(box, 'T2.');
      await a.save();
      await b.arrives(a.text);
      expect(b.saved, [
        'T2.',
        'other.',
      ], reason: 'set-up: b has taken in the typing');

      await b.recheck();
      expect(b.saved, ['T2.', 'other.'], reason: 'b, after its re-check');
      await a.arrives(b.text);
      expect(a.onScreen, ['T2.', 'other.'], reason: 'a, once it has b\'s file');
    },
  );

  // As the model found B: the copy kept is the one from Undo of a delete, over
  // an older file that sync put back.
  test('B, from Undo of a delete: text typed over is not a conflict', () async {
    await b.leave();
    a.type(box, 'T1.');
    a.type(box, 'T2.'); // not saved, and not yet at b
    final deleted = await b.nb.delete(b.page);
    await b.settle();
    await b.arrives(start); // sync puts the older file back
    // The Undo says that it merged, by throwing.
    await expectLater(
      b.nb.undoDelete(deleted),
      throwsA(
        isA<NotebookException>().having(
          (e) => e.message,
          'message',
          contains('was merged into it'),
        ),
      ),
    );
    await b.settle();
    expect(
      b.nb.consumedCopiesForTest,
      hasLength(1),
      reason: 'set-up: the restored version waits for its re-check',
    );
    expect(b.saved, ['T0.'], reason: 'set-up: after the Undo');
    await b.leave();

    await a.save();
    await b.arrives(a.text);
    expect(b.saved, ['T2.'], reason: 'set-up: b has taken in the typing');
    await b.recheck();
    expect(b.saved, ['T2.'], reason: 'b, after its re-check');
    await a.arrives(b.text);
    expect(a.onScreen, ['T2.'], reason: 'a, once it has b\'s file');
  });
}
