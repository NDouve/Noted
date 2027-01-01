// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The passphrase of an encrypted box is changed while the page can't be saved: the page
// on screen and what recovery keeps are under the new one, and no step goes back. What
// a later start, a save that lands late and a Discard open is looked at as they open it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
// ignore: implementation_imports
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/boxes/encrypted/test/support.dart' show encryptedRecord, fakeKek, noteInner, sealBodyFor, sealedData;
import 'support/trouble_world.dart';

const _old = 'old passphrase', _new = 'new passphrase';

void main() {
  late TroubleWorld w;
  late Notebook nb;
  late String id;
  late EncryptedBoxData rewrapped;

  CanvasController c() => nb.current!;
  FailStore store() => w.storeFor(w.pages);

  // Which of the two passphrases opens the box in [page], and its text.
  Future<(String, String)> opened(NotedPage page) async {
    final d = const EncryptedCodec().decode((page.node('e')! as BoxRecord).data!.decode(), 1);
    final found = <(String, String)>[];
    for (final pass in [_old, _new]) {
      try {
        final body = jsonEncode(openBody(unwrapDataKey(await fakeKek(pass, d.kdf), d), d.body!, d.kid));
        found.add((pass, ['first', 'second', 'later'].singleWhere(body.contains)));
      } on SealException {
        continue;
      }
    }
    return found.single;
  }

  Future<(String, String)> onDisk() => opened(readPage(w.pageFile(id).readAsStringSync()));

  // The box is saved under the old passphrase, with a step of this window on its content.
  setUp(() async {
    debugAllowWeakKdf = true;
    w = TroubleWorld();
    await w.init();
    nb = w.make();
    await nb.load();
    id = nb.currentId!;
    final (first, dataKey) = await sealedData(passphrase: _old, scope: 'binder:b1', inner: noteInner('first'));
    final (here, _) = await sealedData(passphrase: _new, inner: noteInner('here'));
    final second = first.withBody(sealBodyFor(dataKey, first, 'second'));
    rewrapped = second.withWrap(
      scope: here.scope,
      kdf: here.kdf,
      wrap: wrapDataKey(await fakeKek(_new, here.kdf), dataKey.bytes, scope: here.scope, kid: first.kid, kdf: here.kdf),
    );
    c().insertBox(encryptedRecord('e', first));
    c().replaceBoxData({'e': second});
    await nb.flush();
    expect((await onDisk(), c().canUndo), ((_old, 'second'), true));
  });
  tearDown(() async {
    await w.dispose();
    debugAllowWeakKdf = false;
  });

  // What the button of the box asks of the page.
  void rewrap() => expect(c().commit('e', rewrapped, endContentHistory: true), isNotNull);

  // Undo takes the box away as it is, which is its own adding; no other version comes.
  Future<void> expectNoWayBack() async {
    expect(await opened(c().page), (_new, 'second'));
    while (c().canUndo) {
      c().undo();
      if (c().page.node('e') != null) expect(await opened(c().page), (_new, 'second'));
    }
    while (c().canRedo) {
      c().redo();
      if (c().page.node('e') != null) expect(await opened(c().page), (_new, 'second'));
    }
    expect(await opened(c().page), (_new, 'second'));
  }

  Future<void> expectKept() async {
    final texts = w.keptTexts();
    expect(texts, isNotEmpty);
    final newest = jsonDecode(texts.last) as Map<String, Object?>;
    expect(await opened(readPage(newest['page']! as String)), (_new, 'second'));
  }

  test('a refused save: kept under the new passphrase, and a later start saves that', () async {
    store().failWith = accessDenied();
    rewrap();
    await nb.flush();
    expect(nb.trouble.kind, TroubleKind.failing);
    await expectKept();
    expect(await onDisk(), (_old, 'second'));
    await expectNoWayBack();
    w.crash(nb);
    store().failWith = null;
    nb = w.make();
    await nb.load();
    await nb.recoverNowForTest();
    expect(nb.currentId, id);
    expect((await onDisk(), await opened(c().page)), ((_new, 'second'), (_new, 'second')));
    expect((c().canUndo, c().canRedo, w.recFiles().length), (false, false, 0));
  });

  test('a save that hangs and lands late: the file gets the new passphrase, and no step is back', () async {
    store().stall = Completer<void>();
    rewrap();
    final saving = nb.flush();
    await until(() => w.recFiles().isNotEmpty, what: 'the kept entry', within: const Duration(seconds: 40));
    await expectKept();
    await expectNoWayBack();
    store().stall!.complete();
    await saving;
    await nb.flush();
    expect(await onDisk(), (_new, 'second'));
    await expectNoWayBack();
  });

  test('recovery can\'t keep it either: the page on screen has it, and the next save too', () async {
    store().failWith = accessDenied();
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') throw const FileSystemException('full');
    };
    rewrap();
    await nb.flush();
    expect((nb.trouble.kind, w.recFiles().length), (TroubleKind.recoveryFailing, 0));
    await expectNoWayBack();
    nb.recoveryStoreForTest!.hook = null;
    store().failWith = null;
    await nb.flush();
    expect(await onDisk(), (_new, 'second'));
    await expectNoWayBack();
  });

  test('Discard opens what was saved, under the old passphrase, with no step; the change can be made again', () async {
    store().failWith = accessDenied();
    rewrap();
    await nb.flush();
    await quiet(nb, id);
    store().failWith = null;
    await nb.discardChanges();
    expect((await opened(c().page), await onDisk()), ((_old, 'second'), (_old, 'second')));
    expect((c().canUndo, c().canRedo, w.recFiles().length), (false, false, 0));
    rewrap();
    await nb.flush();
    expect(await onDisk(), (_new, 'second'));
    await expectNoWayBack();
  });
}
