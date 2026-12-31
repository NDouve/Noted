// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:noted_core/noted_core.dart';

import 'support/alias_world.dart';
import 'support/gate_store.dart';
import 'support/real_io.dart';

// An AI write made on the strength of this computer's grants and kept in
// recovery is added later only under the same grants and in the same folder
// (verification R-14, R-15); else it is held for the user, as under a Writer
// that was withdrawn.

void main() {
  late AliasWorld w;
  late LocalGrantStore grants;
  late String chosen, code, codeId, before;
  final gates = <GateStore>[];

  setUp(() async {
    gates.clear();
    w = await AliasWorld.boot(
      pages: (d) {
        final g = GateStore(d);
        gates.add(g);
        return g;
      },
    );
    grants = LocalGrantStore(w.aliasDir, restrict: (_) => true, restrictFolder: (_) => true);
    expect(grants.publish(const [], salt: newProjectSalt(), replaces: null), LocalGrantSave.saved);
    chosen = folderIdentity(w.binderPath)!;
    code = await w.service.connect(w.box, role: AiCodeRole.writer, label: 'Chat');
    codeId = parseAiToken(code)!.id;
    await w.nb.open(w.p2); // the box's page is closed
    await w.nb.flush();
    before = w.pageText(w.p1);
  });
  tearDown(() => w.close());

  String awayPath() => '${w.root.path}/Work away';
  void gone() => Directory(w.binderPath).renameSync(awayPath());
  Future<void> back({bool asCopy = false}) async {
    if (asCopy) {
      Directory(w.binderPath).createSync();
      for (final f in Directory(awayPath()).listSync().whereType<File>()) {
        f.copySync('${w.binderPath}/${f.uri.pathSegments.last}');
      }
      expect(folderIdentity(w.binderPath), isNot(chosen));
    } else {
      Directory(awayPath()).renameSync(w.binderPath);
    }
    await w.nb.checkFolders();
  }

  void change() => expect(grants.removeAll(), LocalGrantSave.saved);

  // A write to the closed page whose folder goes during the save.
  Future<void> keep({bool named = true}) async {
    var ran = false;
    for (final g in gates) {
      g.beforeReplaceOnce = () async {
        if (ran) return;
        ran = true;
        gone();
      };
    }
    final r = await w.nb.handleAiLink(
      AiLinkWriteBox(
        code: code,
        session: 's',
        app: 'Chat',
        box: w.box,
        mode: AiLinkMode.append,
        content: 'grebe',
        grants: named ? grants.read().grants!.revision : null,
        grantsFolder: named ? chosen : null,
      ),
    );
    expect(ran, isTrue);
    expect((r as AiLinkError).code, AiLinkCode.saveFailed);
    expect(r.message, contains("don't retry an append"));
    for (final g in gates) {
      g.beforeReplaceOnce = null;
    }
  }

  List<File> entries() => [
    for (final f in Directory('${w.root.path}/recovery').listSync().whereType<File>())
      if (f.path.endsWith('.entry')) f,
  ];
  Map<String, Object?> ai() => ((jsonDecode(entries().single.readAsStringSync()) as Map)['ai']! as Map).cast();
  List<String> reasons() => [for (final h in w.nb.heldAiWrites) h.reason];

  Future<void> pass() async {
    await w.nb.recoverNowForTest();
    await realIoUntil(() => !w.nb.isBusy(w.p1) && w.nb.inFlightForTest == null, 'the replay to end');
  }

  Future<void> expectLands() async {
    for (var i = 0; i < 100 && entries().isNotEmpty; i++) {
      await pass();
    }
    expect(entries(), isEmpty);
    expect('grebe'.allMatches((readPage(w.pageText(w.p1)).node(w.box)! as BoxRecord).data!.text), hasLength(1));
    expect(w.nb.heldAiWrites, isEmpty);
  }

  Future<void> expectHeld() async {
    await pass();
    expect(reasons(), ['withdrawn']);
    expect(w.pageText(w.p1), before);
    expect(entries(), hasLength(1));
  }

  test('the same grants and folder: it is added, and the entry says what it was made under', () async {
    await keep();
    expect(ai(), {
      'code': codeId,
      'hash': isA<String>(),
      'box': w.box,
      'mode': 'append',
      'grants': grants.read().grants!.revision,
      'folder': chosen,
    });
    await back();
    await expectLands();
  });

  test('a write that names no grants, as in an older entry: no key, and added whatever the grants do', () async {
    await keep(named: false);
    expect(ai().keys, ['code', 'hash', 'box', 'mode']);
    change();
    await back();
    await expectLands();
  });

  test('the binder is disconnected while the folder is away: held, also after a restart, and the user can add it', () async {
    await keep();
    final kept = entries().single.readAsBytesSync();
    change();
    await back();
    await expectHeld();
    expect(entries().single.readAsBytesSync(), kept);

    await w.restart();
    await expectHeld();
    expect(w.nb.current!.readOnly, isFalse);

    await w.nb.addHeldAiWrite(w.nb.heldAiWrites.single.gen);
    await expectLands();
  });

  test('a grants file that can not be read: held; readable again at the same revision: added', () async {
    await keep();
    final good = grants.file.readAsBytesSync();
    grants.file.writeAsStringSync('{ not json');
    await back();
    await expectHeld();
    grants.file.writeAsBytesSync(good);
    await expectLands();
  });

  test('a revision in the entry that can not be read: held', () async {
    await keep();
    final f = entries().single;
    final m = (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>();
    await w.nb.flush();
    f.writeAsStringSync(jsonEncode({...m, 'ai': {...ai(), 'grants': 5}}));
    Directory(awayPath()).renameSync(w.binderPath);
    await w.restart();
    await expectHeld();
  });

  test('changed right before the replay\'s write, over a page another computer changed: held, nothing written', () async {
    await keep();
    final file = File('${awayPath()}/${w.p1}.canvas');
    final p = readPage(file.readAsStringSync());
    before = writePage(p.withMeta(p.meta.withTitle('Theirs')));
    file.writeAsStringSync(before);
    var ran = false;
    for (final g in gates) {
      g.beforeReplaceOnce = () async {
        if (ran) return;
        ran = true;
        change();
      };
    }
    await back();
    await pass();
    expect(ran, isTrue);
    await expectHeld();
  });

  test('a copy takes the folder\'s place: held, also after a restart, and the user can add it', () async {
    await keep();
    await back(asCopy: true);
    await expectHeld();
    await w.restart();
    await expectHeld();
    await w.nb.addHeldAiWrite(w.nb.heldAiWrites.single.gen);
    await expectLands();
  });

  test('the page is moved while its write is held: the entry goes with it, as it was', () async {
    await keep();
    final made = ai();
    final old = entries().single.path;
    change();
    await back();
    await expectHeld();
    final other = await Directory('${w.root.path}/Home').create();
    final to = await w.nb.addBinder(other.path);
    await w.nb.moveToLocation(w.p1, binderPath: to.path);
    await pass();
    expect(entries().single.path, isNot(old));
    expect(ai(), made);
    expect(reasons(), ['withdrawn']);
    expect(File('${other.path}/${w.p1}.canvas').readAsStringSync(), isNot(contains('grebe')));
  });
}
