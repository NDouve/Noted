// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_helpers.dart';

import 'support/notebook_folder.dart';

// Box labels and sealed boxes in the running app (task 6): the steward's
// set_box_label op at Organize, and a sealed box refusing AI writes (open
// page, closed page, the publish re-check), steward writes and labels,
// Writer codes and settings, merge requests; Save a copy elsewhere keeps
// seals.

void main() {
  late Directory root;
  late Directory data;
  late Notebook nb;
  late AiAccessService service;
  late String binderPath;
  late String p1; // opened first
  late String p2; // closed unless a test opens it

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_sealed_app');
    data = await Directory('${root.path}/data').create();
    service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
    nb = Notebook(
      PageStore(await Directory('${data.path}/pages').create()),
      buildModules(aiAccess: service),
      saveDelay: Duration.zero,
      bindersFile: File('${data.path}/binders.json'),
      aiAccess: service,
      // Save a copy elsewhere's folder.
      pickFolder: () async => '${root.path}${Platform.pathSeparator}Elsewhere',
    );
    nb.aiApprover = (r) async => true;
    await nb.load();
    final folder = await Directory('${root.path}/Work').create();
    binderPath = (await nb.addBinder(folder.path)).path;
    await nb.setBinderAiAccess(binderPath, AiAccess.open);
    p1 = await nb.createPage(binderPath: binderPath);
    p2 = await nb.createPage(binderPath: binderPath);
    await nb.open(p1);
  });
  tearDown(() async {
    await nb.flush();
    nb.dispose();
    service.dispose();
    await deleteTestFolder(root);
  });

  Future<AiLinkResponse> tool(
    String code,
    String op, [
    Map<String, Object?> args = const {},
  ]) => nb.handleAiLink(
    AiLinkSteward(
      code: code,
      session: 's',
      app: 'Test',
      stewardOp: op,
      args: args,
    ),
  );

  Future<String> connected() async {
    await nb.insertSteward();
    final box = nb.current!.page.nodes
        .whereType<BoxRecord>()
        .firstWhere((b) => b.typeId == stewardBoxTypeId)
        .id;
    final code = await nb.connectSteward(box, 'Mine');
    expect((await tool(code, 'steward_info')).ok, isTrue);
    return code;
  }

  File fileOf(String page) => File('$binderPath/$page.canvas');

  BoxRecord savedBox(String page, String box) =>
      readPage(fileOf(page).readAsStringSync()).node(box)! as BoxRecord;

  // Seals box [box] in closed page [page]'s file, as a synced sealed version
  // would arrive (nothing in the app seals an existing box).
  void sealOnDisk(String page, String box) {
    final p = readPage(fileOf(page).readAsStringSync());
    final b = p.node(box)! as BoxRecord;
    fileOf(page).writeAsStringSync(
      writePage(
        p.replaceNode(b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward'))),
      ),
    );
  }

  String err(AiLinkResponse r) {
    expect(r, isA<AiLinkError>(), reason: '$r');
    return (r as AiLinkError).message;
  }

  group('set_box_label', () {
    test('labels a box the steward organizes, as one undo step on the open page and in the file of a closed one', () async {
      final code = await connected();
      final created = await tool(code, 'create_box', {
        'page_id': p1,
        'content': '# Plan',
      });
      final id = (created as AiLinkStewardDone).result['box']! as String;
      final rev = (nb.current!.page.node(id)! as BoxRecord).rev;
      final r = await tool(code, 'set_box_label', {
        'page_id': p1,
        'box_id': id,
        'label': 'digest',
      });
      expect(r, isA<AiLinkStewardDone>(), reason: '$r');
      final box = nb.current!.page.node(id)! as BoxRecord;
      expect(box.label, BoxLabel.digest);
      expect(box.rev, rev, reason: 'header only');
      nb.current!.undo();
      expect((nb.current!.page.node(id)! as BoxRecord).label, isNull);

      final closed = await tool(code, 'create_box', {
        'page_id': p2,
        'content': 'x',
      });
      final id2 = (closed as AiLinkStewardDone).result['box']! as String;
      final rev2 = savedBox(p2, id2).rev;
      expect(
        (await tool(code, 'set_box_label', {
          'page_id': p2,
          'box_id': id2,
          'label': 'source',
        })).ok,
        isTrue,
      );
      expect(savedBox(p2, id2).label, BoxLabel.source);
      expect(savedBox(p2, id2).rev, rev2, reason: 'header only');
    });

    test(
      'a box the steward holds no level in, or a bad label, is refused',
      () async {
        final code = await connected();
        nb.current!.insertBox(
          createBox(
            nb.modules.codecs.codecFor('noted.note')!,
            const Bounds(10, 400, 100, 40),
          ).withId('mine'),
        );
        final r = await tool(code, 'set_box_label', {
          'page_id': p1,
          'box_id': 'mine',
          'label': 'digest',
        });
        expect((r as AiLinkError).code, AiLinkCode.notPermitted);
        expect((nb.current!.page.node('mine')! as BoxRecord).label, isNull);
        final bad = await tool(code, 'set_box_label', {
          'page_id': p1,
          'box_id': 'mine',
          'label': 'gold',
        });
        expect(err(bad), stewardLabelArgText);
      },
    );
  });

  group('a sealed box refuses the steward', () {
    test('edit_box, set_box_label and move_box, closed and open; its levels are not offered', () async {
      final code = await connected();
      final created = await tool(code, 'create_box', {
        'page_id': p2,
        'content': 'x',
      });
      final id = (created as AiLinkStewardDone).result['box']! as String;
      sealOnDisk(p2, id);
      final before = fileOf(p2).readAsStringSync();
      expect(
        err(
          await tool(code, 'edit_box', {
            'page_id': p2,
            'box_id': id,
            'content': 'y',
            'mode': 'append',
          }),
        ),
        sealedBoxText,
      );
      expect(
        err(
          await tool(code, 'set_box_label', {
            'page_id': p2,
            'box_id': id,
            'label': 'digest',
          }),
        ),
        sealedBoxText,
      );
      final move = await tool(code, 'move_box', {
        'page_id': p2,
        'box_id': id,
        'x': 5.0,
        'y': 5.0,
      });
      expect(
        move.ok,
        isFalse,
        reason: 'the owner and levels in a sealed box grant nothing',
      );
      expect(fileOf(p2).readAsStringSync(), before);

      await nb.open(p2);
      expect(
        err(
          await tool(code, 'edit_box', {
            'page_id': p2,
            'box_id': id,
            'content': 'y',
            'mode': 'append',
          }),
        ),
        sealedBoxText,
      );
      expect(
        err(
          await tool(code, 'set_box_label', {
            'page_id': p2,
            'box_id': id,
            'label': 'digest',
          }),
        ),
        sealedBoxText,
      );
      expect(nb.stewardLevelsOffered(id, parseAiToken(code)!.id), isEmpty);
      expect(nb.stewardLevelOf(id, parseAiToken(code)!.id), StewardLevel.read);
      await nb.flush();
      expect(
        readPage(fileOf(p2).readAsStringSync()).node(id)!.toRaw().text,
        readPage(before).node(id)!.toRaw().text,
      );
    });

    test(
      'edit_flow_box on a sealed flow box is refused, closed and open',
      () async {
        final code = await connected();
        final made = await tool(code, 'create_flow_box', {
          'page_id': p2,
          'ops': <Object?>[],
        });
        final id = (made as AiLinkStewardDone).result['box']! as String;
        final ops = [
          {'op': 'addItem', 'id': 'i1', 'title': 'One'},
        ];
        sealOnDisk(p2, id);
        final before = fileOf(p2).readAsStringSync();
        expect(
          err(
            await tool(code, 'edit_flow_box', {
              'page_id': p2,
              'box_id': id,
              'ops': ops,
            }),
          ),
          sealedBoxText,
        );
        expect(fileOf(p2).readAsStringSync(), before);
        await nb.open(p2);
        expect(
          err(
            await tool(code, 'edit_flow_box', {
              'page_id': p2,
              'box_id': id,
              'ops': ops,
            }),
          ),
          sealedBoxText,
        );
        expect(
          nb.current!.page.node(id)!.toRaw().text,
          readPage(before).node(id)!.toRaw().text,
        );
      },
    );

    test('request_writer_code for a sealed AI box is refused', () async {
      final code = await connected();
      final made = await tool(code, 'create_ai_box', {'page_id': p2});
      final id = (made as AiLinkStewardDone).result['box']! as String;
      sealOnDisk(p2, id);
      final r = await tool(code, 'request_writer_code', {
        'page_id': p2,
        'box_id': id,
        'label': 'Research',
        'permission': 'append',
        'closed_writes': false,
        'alias': testAlias(),
      });
      expect(err(r), contains(sealedBoxText));
      expect(
        BoxSettings.read(
              settingsOfData(
                (savedBox(p2, id).data!.decode()! as Map)
                    .cast<String, Object?>(),
              ),
            )?.access?.codes ??
            const [],
        isEmpty,
      );
    });
  });

  group('a sealed AI box refuses AI writes', () {
    Future<String> writer(String box) async {
      final code = await service.issue(
        AiCodeTarget.box(box),
        role: AiCodeRole.writer,
        label: 'Chat',
      );
      await service.setWriterPermission(box, AiWriterPermission.full);
      return code;
    }

    Future<AiLinkResponse> write(String code, String box) => nb.handleAiLink(
      AiLinkWriteBox(
        code: code,
        session: 's2',
        app: 'Chat',
        box: box,
        mode: AiLinkMode.append,
        content: 'x',
      ),
    );

    test('on the open page and on a closed page, with the seal text; nothing changes', () async {
      // The code and its settings are set up before the box is sealed (its
      // settings can't change after).
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      nb.current!.insertBox(
        createBox(codec, const Bounds(10, 300, 200, 80)).withId('aiS'),
      );
      await nb.flush();
      final code = await writer('aiS');
      await nb.open(p2);
      sealOnDisk(p1, 'aiS');
      final file = fileOf(p1).readAsStringSync();
      expect(err(await write(code, 'aiS')), sealedBoxText);
      expect(fileOf(p1).readAsStringSync(), file);

      await nb.open(p1);
      final before = nb.current!.page.node('aiS')!.toRaw().text;
      expect(err(await write(code, 'aiS')), sealedBoxText);
      expect(nb.current!.page.node('aiS')!.toRaw().text, before);
      // Its settings can't change either.
      await expectLater(
        service.setWriterPermission('aiS', AiWriterPermission.append),
        throwsA(isA<Object>()),
      );
    });

    test('a box sealed while a closed write waited is refused at the publish re-check', () async {
      final codec = nb.modules.codecs.codecFor(aiBoxTypeId)!;
      nb.current!.insertBox(
        createBox(codec, const Bounds(10, 300, 200, 80)).withId('aiT'),
      );
      await nb.flush();
      final code = await writer('aiT');
      expect(
        (await write(code, 'aiT')).ok,
        isTrue,
        reason: 'writable before the seal',
      );
      await nb.open(p2);
      String? sealedText;
      nb.syncHook = (point, path) async {
        if (point != 'closed-before-write' || sealedText != null) return;
        sealOnDisk(p1, 'aiT');
        sealedText = fileOf(p1).readAsStringSync();
      };
      expect(err(await write(code, 'aiT')), sealedBoxText);
      expect(sealedText, isNotNull, reason: 'the hook ran');
      expect(fileOf(p1).readAsStringSync(), sealedText);
    });
  });

  test(
    'a sealed box is not offered to the page AI to merge; an unsealed one is',
    () async {
      final code = await service.issue(
        AiCodeTarget.page(p1),
        role: AiCodeRole.reader,
        label: 'Review chat',
      );
      service.store.approveCode(parseAiToken(code)!.id);
      service.store.recordUse(parseAiToken(code)!.id);
      final codec = nb.modules.codecs.codecFor('noted.note')!;
      BoxRecord conflicted(String id, {required bool sealed}) {
        final mine = createBox(codec, const Bounds(10, 10, 100, 40)).withId(id);
        final other = createBox(
          codec,
          const Bounds(10, 10, 100, 40),
        ).withId(id);
        final m = sealed
            ? mine.withSeal(BoxSeal(rev: mine.rev, at: 1, by: 'steward'))
            : mine;
        return m.withConflict(
          BoxConflict.other(node: other.toRaw(), at: 2000, device: 'PC-B'),
        );
      }

      nb.current!.insertBox(conflicted('nS', sealed: true));
      nb.current!.insertBox(conflicted('nU', sealed: false));
      await nb.flush();
      final merge = nb.aiMerge!;
      expect(merge.available(p1, 'nU'), isTrue);
      final open = merge.ask(p1, 'nU')..ignore();
      await expectLater(merge.ask(p1, 'nS'), throwsA(isA<Object>()));
      final listed = await nb.handleAiLink(
        AiLinkMergeRequests(code: code, session: 's', app: 'Chat'),
      );
      expect([for (final i in (listed as AiLinkMerges).items) i.box], ['nU']);
      merge.cancel(p1, 'nU');
      await expectLater(open, throwsA(isA<Object>()));
    },
  );

  test('Save a copy elsewhere keeps seals and labels', () async {
    final codec = nb.modules.codecs.codecFor('noted.note')!;
    final b = createBox(
      codec,
      const Bounds(10, 10, 100, 40),
    ).withId('nK').withLabel(BoxLabel.snapshot);
    nb.current!.insertBox(
      b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')),
    );
    await nb.flush();
    final elsewhere = await Directory('${root.path}/Elsewhere').create();
    await nb.saveCopyElsewhere();
    final copy = elsewhere.listSync().whereType<File>().singleWhere(
      (f) => f.path.endsWith('.canvas'),
    );
    final box = readPage(copy.readAsStringSync()).node('nK')! as BoxRecord;
    expect(box.isSealed, isTrue);
    expect(box.isCertifiedSeal, isTrue);
    expect(box.label, BoxLabel.snapshot);
  });
}
