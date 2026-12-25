// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/attachment_copy.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/io_trace.dart' show IoTrace, TracingFile;
import 'support/notebook_folder.dart';
import 'support/trouble_world.dart' show FailStore;

// The bytes of an embedded image or file after "Move attachments to folder":
// some file on disk must hold them after a restart, whatever sync does to the
// folder file between the conversion's check and the save.
void main() {
  late Directory root, pages, rec;
  late List<Notebook> opened;
  late FailStore store;
  final bytes = Uint8List.fromList(utf8.encode('a file to attach'));
  final second = Uint8List.fromList(utf8.encode('another file, attached second'));
  final foreign = Uint8List.fromList(List<int>.filled(bytes.length, 0x41));

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_attachment_source');
    pages = await Directory('${root.path}/pages').create();
    rec = Directory('${root.path}/rec');
    store = FailStore(pages);
    opened = [];
  });

  tearDown(() async {
    store.failWith = null;
    attachmentPublishHook = null;
    noFileStampsForTest = false;
    Notebook.attachmentBeforeSweepForTest = null;
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  Notebook make({Duration saveDelay = const Duration(minutes: 5), PageStore? at}) {
    final nb = Notebook(
      at ?? store,
      buildModules(),
      saveDelay: saveDelay,
      bindersFile: File('${root.path}/app/binders.json'),
      templatesDirectory: Directory('${root.path}/app/templates'),
      recoveryDirectory: rec,
      folderCheckInterval: Duration.zero,
      cacheDirectory: Directory('${root.path}/cache'),
    );
    opened.add(nb);
    return nb;
  }

  File asset(String id, Uint8List b) => File('${pages.path}/$id.assets/${contentHash(b)}.txt');

  Future<String> attach(Notebook nb, Uint8List b, {String name = 'a.txt'}) async {
    final (data, size) = (await const FileModule().createFromFile(IncomingFile(name, b), nb.attachments!))!;
    const codec = FileCodec();
    final box = commitBox(createBox(codec, Bounds(10, 10, size.width, size.height)), codec, data);
    nb.current!.insertBox(box);
    return box.id;
  }

  Map<String, AttachmentRef> refs(Notebook nb) => {
    for (final b in nb.current!.page.nodes.whereType<BoxRecord>())
      if (b.typeId == 'noted.file') b.id: ((nb.current!.modules.codecs.resolve(b) as LiveBox).data as FileData).ref,
  };

  // A saved, empty page whose new attachments go into the page file.
  Future<(Notebook, String)> embeddedPage() async {
    final nb = make();
    await nb.load();
    final a = nb.currentId!;
    await nb.setAttachmentStorage(a, AttachmentStorage.embedded);
    await nb.flush();
    return (nb, a);
  }

  // The files that hold [b], raw or as base64 (a page, a conflict or recovered
  // copy, a recovery entry); the display cache doesn't count.
  List<String> holders(Uint8List b) {
    final coded = base64Encode(b);
    final hash = contentHash(b);
    return [
      for (final f in root.listSync(recursive: true).whereType<File>())
        if (!f.path.contains('/cache/'))
          if (f.readAsBytesSync() case final x when contentHash(x) == hash || utf8.decode(x, allowMalformed: true).contains(coded)) f.path,
    ];
  }

  // Quits, starts again and opens [a]: every box of [ids] is there, and some
  // file still holds the bytes of each.
  Future<void> survivesRestart(Notebook nb, String a, Map<String, Uint8List> ids) async {
    await nb.flush();
    opened.remove(nb);
    nb.dispose();
    store.failWith = null;
    final fresh = make(at: PageStore(pages));
    await fresh.load();
    await fresh.open(a);
    await fresh.flush();
    expect(refs(fresh).keys.toSet(), containsAll(ids.keys), reason: 'the boxes are on the page');
    for (final e in ids.entries) {
      expect(holders(e.value), isNotEmpty, reason: 'no file holds the bytes of ${e.key} after a restart');
    }
  }

  group('the last check of the folder files', () {
    // Two embedded boxes on the saved page.
    Future<(Notebook, String, Map<String, Uint8List>)> two() async {
      final (nb, a) = await embeddedPage();
      final x = await attach(nb, bytes);
      final y = await attach(nb, second, name: 'b.txt');
      await nb.flush();
      return (nb, a, {x: bytes, y: second});
    }

    test('without file stamps, the file unlinked while its last read runs (run diff 2026-12-21 R-1)', () async {
      noFileStampsForTest = true;
      final (nb, a, ids) = await two();
      final io = _UnlinkOnOpen(asset(a, bytes).path);
      var sweeps = 0;
      Notebook.attachmentBeforeSweepForTest = () {
        if (++sweeps == 2) io.armed = true;
      };
      final r = await IOOverrides.runWithIOOverrides(() => nb.convertAttachments(a, AttachmentStorage.folder), io);
      expect(io.unlinked, isTrue, reason: 'set-up: removed between the open and the read');
      await survivesRestart(nb, a, ids);
      expect((r.changed, r.failed), (1, 1), reason: 'a file that is gone after its read never counts');
    }, skip: Platform.isWindows ? 'an open file cannot be unlinked' : false);

    test('other bytes of the same length and time after the last hash (run diff 2026-12-21 R-2)', () async {
      final (nb, a, ids) = await two();
      final file = asset(a, bytes);
      final time = DateTime.utc(2026, 1, 2, 3, 4, 5);
      attachmentPublishHook = (tmp, target) async {
        final ok = await publishExclusive(tmp, target);
        if (target.endsWith('${contentHash(bytes)}.txt')) File(target).setLastModifiedSync(time);
        return ok;
      };
      var sweeps = 0, same = false;
      Notebook.attachmentBeforeSweepForTest = () {
        if (++sweeps != 2) return;
        final was = fileStamp(file.path);
        file.writeAsBytesSync(foreign);
        file.setLastModifiedSync(time);
        same = was != null && fileStamp(file.path) == was;
      };
      final r = await nb.convertAttachments(a, AttachmentStorage.folder);
      expect(same, isTrue, reason: 'set-up: the stamp did not change');
      await survivesRestart(nb, a, ids);
      expect((r.changed, r.failed), (1, 1), reason: 'the damaged file never counts');
    });
  });
}

/// Unlinks the file at [path] right after it is opened for reading, once
/// [armed]: the open handle still reads its bytes (POSIX).
base class _UnlinkOnOpen extends IOOverrides {
  _UnlinkOnOpen(this.path);
  final String path;
  bool armed = false;
  bool unlinked = false;

  static final IOOverrides _plain = _Plain();

  @override
  File createFile(String p) {
    final f = IOOverrides.runWithIOOverrides(() => File(p), _plain);
    return armed && !unlinked && p.replaceAll('\\', '/') == path ? _UnlinkedFile(f, this) : f;
  }
}

base class _Plain extends IOOverrides {}

class _UnlinkedFile extends TracingFile {
  _UnlinkedFile(this._real, this._io) : super(_real, IoTrace());
  final File _real;
  final _UnlinkOnOpen _io;

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    final f = _real.openSync(mode: mode);
    if (mode == FileMode.read && !_io.unlinked) {
      _io.unlinked = true;
      _real.deleteSync();
    }
    return f;
  }
}
