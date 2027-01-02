// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/ai/ai_access_service.dart';
import 'package:noted/src/ai/ai_approval_dialog.dart';
import 'package:noted/src/ai/ai_link_authority.dart';
import 'package:noted/src/ai/approval_attention.dart';
import 'package:noted/src/home.dart' show Home;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_lock.dart' show RecoveryLock;
import 'package:noted/src/recovery_store.dart'
    show LandedMarkOutcome, RecoveryAiOrigin, RecoveryEntry, RecoveryLanded, RecoveryStore;
import 'package:noted/src/save_trouble.dart' show KeepKind, TroubleKind, UserQuestion;
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_note/noted_box_note.dart' show NoteModule;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;
import 'support/alias_helpers.dart';
import 'support/ended_app.dart';
import 'support/lost_publish.dart';
import 'support/marked_file.dart';
import 'support/raw_fields.dart';
import 'support/notebook_folder.dart';
import 'support/real_io.dart' show realIoScale, realIoUntil;

import 'support/same_path.dart';
import 'support/trouble_world.dart' show FailStore, accessDenied, until;
import 'support/user_move.dart';

/// A box type that takes AI writes: `{"by": code id|null, "text": text}`.
class _Codec extends BoxCodec<Map<String, Object?>> {
  const _Codec(this.typeId, {this.writes = true});

  @override
  final String typeId;
  final bool writes;

  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {'by': null, 'text': ''};

  /// While true, a box both sides added to merges, as the AI box's codec does.
  static bool joins = false;

  @override
  MergeResult<Map<String, Object?>> merge(Map<String, Object?> base, Map<String, Object?> mine, Map<String, Object?> theirs) => joins
      ? Merged({...mine, 'text': '${mine['text']}${'${theirs['text']}'.substring('${base['text']}'.length)}'})
      : super.merge(base, mine, theirs);

  /// How often any [_Codec] decoded, for the tests that say a box of a type the
  /// page disallows is never decoded.
  static int decodes = 0;

  /// Run at every decode while set.
  static void Function()? onDecode;

  @override
  Map<String, Object?> decode(Object? json, int storedVersion) => _decode(json);

  static Map<String, Object?> _decode(Object? json) {
    decodes++;
    onDecode?.call();
    return Map<String, Object?>.from(json! as Map);
  }
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => data['text']! as String;
  @override
  AiExposure aiExposure(Map<String, Object?> data) => AiText(data['text']! as String);
  @override
  Map<String, Object?>? aiWrite(Map<String, Object?> data, AiWrite write) {
    if (!writes) return null;
    final old = data['text']! as String;
    return {
      ...data,
      'by': write.connectionId,
      'mode': write.mode.name,
      'text': write.mode == AiWriteMode.replace ? write.content : '$old${write.content}',
    };
  }
}

class _Module extends BoxModule<Map<String, Object?>> {
  const _Module(this.codec);

  @override
  final BoxCodec<Map<String, Object?>> codec;
  @override
  Widget buildEditor(BuildContext context, BoxContext<Map<String, Object?>> box) => Text('${box.data['text']}');
  @override
  Widget buildView(BuildContext context, BoxContext<Map<String, Object?>> box) => Text('${box.data['text']}');
}

/// An editor's undo step: puts [text] back.
class _PutText implements BoxEdit {
  const _PutText(this.text);
  final String text;

  @override
  (Object?, BoxEdit) apply(Object? data) {
    final d = data! as Map<String, Object?>;
    return ({...d, 'text': text}, _PutText(d['text']! as String));
  }
}

/// A store whose reads of a page fail with [failReads] once armed, after
/// [allow] reads have gone through.
class _ReadFailStore extends PageStore {
  _ReadFailStore(super.directory);

  Object? failReads;
  int allow = 0;

  /// The drive is gone: neither the folder nor the one that holds it exists.
  bool missing = false;

  @override
  Directory get directory => missing ? Directory('${super.directory.path}/../no-drive/pages') : super.directory;

  @override
  Future<String> readText(String pageId) {
    final f = failReads;
    if (f != null) {
      if (allow > 0) {
        allow--;
      } else {
        throw f;
      }
    }
    return super.readText(pageId);
  }
}

/// A store that deletes its folder right after it has loaded a page for the
/// [vanishOnLoad]th time.
class _VanishingStore extends PageStore {
  _VanishingStore(super.directory);

  int loads = 0;
  int? vanishOnLoad;

  @override
  Future<NotedPage> load(String pageId) async {
    final page = await super.load(pageId);
    loads++;
    if (loads == vanishOnLoad) directory.deleteSync(recursive: true);
    return page;
  }
}

/// Completes [tried] when the entry log's lock file is about to be opened: a row
/// is then being written, and waits while the lock can't be taken.
base class _EntryLockWatch extends IOOverrides {
  final Completer<void> tried = Completer<void>();

  @override
  File createFile(String path) {
    if (path.endsWith('ai-entries.jsonl.lock') && !tried.isCompleted) tried.complete();
    return super.createFile(path);
  }
}

/// A store that runs [beforeWrite] once, right before the next compare-and-swap
/// replace: a sync client landing a newer version of the file at that moment.
class _SyncingStore extends PageStore {
  _SyncingStore(super.directory);

  void Function()? beforeWrite;

  /// While set, every save fails with it.
  Object? failWrites;

  /// The page ids asked of [readText], in order.
  final List<String> readIds = [];

  /// Told of every page text read, before it starts.
  void Function()? beforeRead;

  /// Told of every page text read, once it is done.
  void Function()? onRead;

  @override
  Future<String> readText(String pageId) async {
    readIds.add(pageId);
    beforeRead?.call();
    final text = await super.readText(pageId);
    onRead?.call();
    return text;
  }

  /// As [_VanishingStore]: the folder is deleted right after the
  /// [vanishOnLoad]th load.
  int loads = 0;
  int? vanishOnLoad;

  @override
  Future<NotedPage> load(String pageId) async {
    final page = await super.load(pageId);
    loads++;
    if (loads == vanishOnLoad) directory.deleteSync(recursive: true);
    return page;
  }

  /// Awaited once inside the folder lock, after the write check and before the
  /// replace starts: the wait of a slow temporary-file write.
  Future<void> Function()? pauseBeforeWrite;

  /// Awaited once, after the next replace is done (the file holds the page) and
  /// before the notebook hears of it; it may throw.
  Future<void> Function()? afterWrite;

  /// Run once, in the next replace's aside cleanup (before the aside is
  /// renamed): the file already holds the page.
  Future<void> Function(String path)? beforeAsideDeleteOnce;

  @override
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore, void Function(FileStamp?)? onPublishStamp,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    final f = beforeWrite;
    beforeWrite = null;
    f?.call();
    final fail = failWrites;
    if (fail != null) throw fail;
    final p = pauseBeforeWrite;
    pauseBeforeWrite = null;
    if (p != null) await p();
    final a = beforeAsideDeleteOnce;
    beforeAsideDeleteOnce = null;
    final r = await super.saveIfUnchanged(
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      onPublishStamp: onPublishStamp,
      beforeAsideDelete: a ?? beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      stillAllowed: stillAllowed, stillRedundant: stillRedundant,
      expect: expect,
    );
    final after = afterWrite;
    afterWrite = null;
    if (after != null) await after();
    return r;
  }
}

void main() {
  late Directory root;
  late Directory pages;
  late Directory folder;
  late Directory data;
  late AiAccessService service;
  late ModuleRegistry modules;
  late List<Notebook> opened;
  late List<AiApprovalRequest> asked;
  // How the user answers a question; null: the question stays open.
  late Future<bool> Function(AiApprovalRequest) answer;
  var timings = const AiLinkTimings(approval: Duration(seconds: 5));
  // What the taskbar flash was told, in order (task 6).
  late List<bool> flashes;
  late ApprovalAttention attention;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_aiwrite');
    pages = await Directory('${root.path}/pages').create();
    folder = await Directory('${root.path}/Work').create();
    data = await Directory('${root.path}/data').create();
    opened = [];
    asked = [];
    answer = (_) async => true;
    flashes = [];
    attention = ApprovalAttention(flash: flashes.add);
    timings = const AiLinkTimings(approval: Duration(seconds: 5));
    service = AiAccessService(dataFolder: data);
    modules = _modules();
  });

  tearDown(() async {
    for (final nb in opened) {
      await nb.flush();
      // Before the dispose: a save left behind when its page was left (it hung)
      // is no longer reported after it, and would write into the deleted folder.
      await settleNotebooks(notebooks: [nb]);
      nb.dispose();
    }
    service.dispose();
    await deleteTestFolder(root);
  });

  Notebook make({PageStore? store, Directory? recovery, RecoveryLock? lock, Duration? backoff, Duration? saveDelay, Duration? leaveLimit}) {
    final nb = Notebook(
      store ?? PageStore(pages),
      modules,
      backoffFirst: backoff ?? const Duration(seconds: 2),
      backoffMax: backoff ?? const Duration(seconds: 30),
      saveDelay: saveDelay ?? Duration.zero,
      leaveSaveLimit: leaveLimit ?? const Duration(seconds: 5),
      bindersFile: File('${root.path}/app/binders.json'),
      deviceName: 'TestPC',
      aiAccess: service,
      aiTimings: timings,
      recoveryDirectory: recovery,
      recoveryLock: lock,
    );
    nb.aiAttention = attention;
    nb.aiApprover = (r) {
      asked.add(r);
      return answer(r);
    };
    opened.add(nb);
    return nb;
  }

  BoxRecord box(String id, {String text = '', String type = 'test.ai'}) => BoxRecord.create(
    id: id,
    typeId: type,
    dataVersion: 1,
    bounds: const Bounds(40, 40, 200, 80),
    data: RawJson.encode({'by': null, 'text': text}),
    snapshotText: text,
    rev: 'r-$id',
  );

  // The data of box [id] on the open page.
  Map<String, Object?> dataOf(Notebook nb, String id) =>
      ((nb.current!.page.node(id)! as BoxRecord).data!.decode()! as Map).cast<String, Object?>();

  Future<String> issue(
    String boxId, {
    AiCodeRole role = AiCodeRole.writer,
    String label = 'Work chat',
  }) async {
    final code = await service.issue(AiCodeTarget.box(boxId), role: role, label: label);
    // Most tests are about something else than the Writer permission.
    if (role == AiCodeRole.writer) await service.setWriterPermission(boxId, AiWriterPermission.full);
    return code;
  }

  AiLinkWriteBox req(
    String boxId,
    String code, {
    String content = 'hello',
    AiLinkMode mode = AiLinkMode.replace,
    String session = 's1',
    String? app = 'Claude Code',
  }) => AiLinkWriteBox(code: code, session: session, app: app, box: boxId, mode: mode, content: content);

  Future<AiLinkCode?> codeOf(Notebook nb, AiLinkRequest r) async {
    final response = await nb.handleAiLink(r);
    return response is AiLinkError ? response.code : null;
  }

  // A notebook with page `a` (Guarded: nothing chosen) and a box `ba` with a
  // Writer code.
  Future<({Notebook nb, String a, String code})> withBox() async {
    final nb = make();
    await nb.load();
    final a = nb.currentId!;
    nb.current!.insertBox(box('ba', text: 'old'));
    await nb.flush();
    return (nb: nb, a: a, code: await issue('ba'));
  }

  AiCode stored(String codeText) => service.store.codes().singleWhere((c) => c.id == parseAiToken(codeText)!.id);

  group('busy', () {
    test('a notebook that is still loading answers busy and changes nothing', () async {
      timings = const AiLinkTimings(deadline: Duration(milliseconds: 800));
      final nb = make();
      final code = await issue('ba');
      // load() is never called.
      expect(await codeOf(nb, req('ba', code)), AiLinkCode.busy);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('an unreadable codes file answers busy until it can be read', () async {
      final t = await withBox();
      final file = service.store.file;
      final good = file.readAsStringSync();
      file.writeAsStringSync('{ damaged');
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.busy);
      expect(await codeOf(t.nb, req('ba', 'nonsense')), AiLinkCode.busy);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      expect(file.readAsStringSync(), '{ damaged', reason: 'the damaged file is left alone');
      file.writeAsStringSync(good);
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);
    });

    test('a codes file another process holds locked answers busy', () async {
      final t = await withBox();
      final lock = File('${service.store.file.path}.lock').openSync(mode: FileMode.append)
        ..lockSync(FileLock.exclusive);
      try {
        expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.busy);
      } finally {
        lock.unlockSync();
        lock.closeSync();
      }
      expect(dataOf(t.nb, 'ba')['text'], 'old');
    }, skip: !Platform.isWindows ? 'file locks are per process on POSIX' : false);
  });

  test('each wire mode reaches the codec as its own AiWriteMode (replace_ai is replaceAiText)', () async {
    final t = await withBox();
    final expected = {
      AiLinkMode.append: AiWriteMode.append,
      AiLinkMode.replaceAi: AiWriteMode.replaceAiText,
      AiLinkMode.replace: AiWriteMode.replace,
    };
    expect(expected.keys, AiLinkMode.values);
    for (final e in expected.entries) {
      expect((await t.nb.handleAiLink(req('ba', t.code, content: 'x', mode: e.key))).ok, isTrue, reason: e.key.name);
      expect(dataOf(t.nb, 'ba')['mode'], e.value.name);
    }
  });

  // Area 2 R-2, with the AI box's own codec.
  for (final (what, last) in [
    ('Noted can not read', '{"type":"paragraph","data":{"delta":{"insert":"recover me"}}}'),
    // R-3 of 2026-12-23.
    ('with a formula in an empty insert', '{"type":"paragraph","data":{"delta":[{"insert":"","attributes":{"formula":"x+1"}}]}}'),
  ]) {
  test('a last paragraph $what stays through an append and a replace_ai, on the open and a closed page', () async {
    final t = await withBox();
    BoxRecord note(String id) => BoxRecord.create(
      id: id,
      typeId: aiBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(40, 200, 200, 80),
      data: RawJson.trusted('{"document":{"type":"page","children":[$last]}}'),
      snapshotText: 'recover me',
      rev: 'r-$id',
    );
    Future<String> connected(String id) async {
      t.nb.current!.insertBox(note(id));
      await t.nb.flush();
      final code = await service.connect(id, role: AiCodeRole.writer, label: 'Work chat');
      await service.setWriterPermission(id, AiWriterPermission.full);
      return code;
    }

    // A box for each mode: after an append, the box holds AI text and replace_ai
    // no longer looks at its last paragraph.
    const modes = [AiLinkMode.append, AiLinkMode.replaceAi];
    final open = {for (final m in modes) m: await connected('open-${m.name}')};
    await t.nb.createPage();
    final closed = {for (final m in modes) m: await connected('shut-${m.name}')};
    await t.nb.flush();
    final shut = t.nb.currentId!;
    await t.nb.open(t.a);
    for (final (where, page, codes) in [('open', t.a, open), ('shut', shut, closed)]) {
      for (final mode in modes) {
        final id = '$where-${mode.name}';
        final r = await t.nb.handleAiLink(req(id, codes[mode]!, content: 'added to $id', mode: mode));
        expect(r is AiLinkError ? '${r.code} ${r.message}' : null, isNull, reason: id);
        await t.nb.flush();
        final box = readPage(File('${pages.path}/$page.canvas').readAsStringSync()).node(id)! as BoxRecord;
        expect(box.data!.text, contains(last), reason: id);
        expect(box.data!.text, contains('added to $id'), reason: id);
      }
    }
  });
  }

  test('a request that is this protocol but malformed answers bad_request', () async {
    final t = await withBox();
    final r = await t.nb.handleAiLink(const AiLinkMalformed('write_box needs a box.'));
    expect((r as AiLinkError).code, AiLinkCode.badRequest);
    expect(r.message, 'write_box needs a box.');
  });

  test('without codes at all, every code is bad_code', () async {
    final nb = Notebook(PageStore(pages), modules, saveDelay: Duration.zero);
    addTearDown(nb.dispose);
    expect(await codeOf(nb, req('ba', 'noted_${'0' * 16}_${'A' * 43}')), AiLinkCode.badCode);
  });

  group('accepted', () {
    test('a write to the open page shows at once, is one undo step and is saved', () async {
      final t = await withBox();
      final c = t.nb.current!;
      var notified = 0;
      c.addListener(() => notified++);
      final before = (c.page.node('ba')! as BoxRecord);

      final r = await t.nb.handleAiLink(req('ba', t.code, content: 'new text'));
      expect(r, isA<AiLinkWritten>());
      expect((r as AiLinkWritten).box, 'ba');
      expect(r.encode(), isNot(contains(t.a)), reason: 'the answer names no page');
      expect(notified, greaterThan(0), reason: 'the canvas is told');
      expect(dataOf(t.nb, 'ba')['text'], 'new text');
      expect(dataOf(t.nb, 'ba')['by'], stored(t.code).id, reason: 'the code id is the writer');
      final after = c.page.node('ba')! as BoxRecord;
      expect(after.snapshotText, 'new text');
      expect(after.rev, isNot(before.rev));
      expect(after.device, 'TestPC');
      expect(File('${pages.path}/${t.a}.canvas').readAsStringSync(), contains('new text'));

      c.undo();
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      expect(c.page.node('ba'), isNotNull);
      c.redo();
      expect(dataOf(t.nb, 'ba')['text'], 'new text');
    });

    for (final how in ['a write', 'a replace of a revision', 'an append with an entry id']) {
      test('$how to a box being edited: the typing is an undo step below it', () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final t = await withBox();
        final c = t.nb.current!;
        // An open session, as the note editor of an AI box holds one: its text
        // is in the page, its undo step is recorded when it ends.
        c.commit('ba', {'by': null, 'text': 'old typed'});
        late final VoidCallback end;
        end = () {
          c.removeEditorCommit(end);
          c.recordContentStep('ba', const _PutText('old'));
        };
        c.addEditorCommit(end, boxId: 'ba');
        await t.nb.flush();
        final revision = boxContentRevision((c.page.node('ba')! as BoxRecord).data!.decode());

        final r = await t.nb.handleAiLink(
          AiLinkWriteBox(
            code: t.code,
            session: 's1',
            app: 'Claude Code',
            box: 'ba',
            mode: how.startsWith('an append') ? AiLinkMode.append : AiLinkMode.replace,
            content: ' ai',
            expectRevision: how.contains('revision') ? revision : null,
            entryId: how.contains('entry') ? 'entry-1' : null,
          ),
        );
        expect(r, isA<AiLinkWritten>());
        expect(dataOf(t.nb, 'ba')['text'], contains(' ai'));
        c.undo();
        expect(dataOf(t.nb, 'ba')['text'], 'old typed');
        c.undo();
        expect(dataOf(t.nb, 'ba')['text'], 'old');
      });
    }

    test('append adds to the text', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: ' more', mode: AiLinkMode.append));
      expect(dataOf(t.nb, 'ba')['text'], 'old more');
    });

    test('whatever the page access: Open, Privileged and Guarded all take the write', () async {
      final t = await withBox();
      for (final access in AiAccess.values) {
        await t.nb.setAiAccess(t.a, access);
        final r = await t.nb.handleAiLink(req('ba', t.code, content: access.name));
        expect(r.ok, isTrue, reason: access.name);
        expect(dataOf(t.nb, 'ba')['text'], access.name);
      }
    });

    test('a write while the edits kept for another page with its id are on screen lands in the listed page only', () async {
      final nb = make(recovery: Directory('${root.path}/app/recovery'), backoff: const Duration(hours: 1));
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      final file = File('${pages.path}/$a.canvas');
      // Kept for a page with the same id, in a folder that is not there.
      final base = readPage(file.readAsStringSync());
      await nb.recoveryStoreForTest!.write(
        folder: '${root.path}/away',
        page: base
            .replaceNode(box('ba', text: 'kept text'))
            .insertNode(
              BoxRecord.create(
                id: 'note',
                typeId: aiBoxTypeId,
                dataVersion: 1,
                bounds: const Bounds(40, 200, 200, 80),
                data: RawJson.trusted('{"document":{"type":"page","children":[]}}'),
                snapshotText: '',
                rev: 'r-note',
              ),
            ),
        baseText: writePage(base),
        time: DateTime.utc(2026),
      );
      await nb.recoverNowForTest();
      // Said also while the listed page is open.
      await nb.openKept(nb.recoveryDamaged.single.path);
      final shown = nb.currentId;
      expect(dataOf(nb, 'ba')['text'], 'kept text');
      // Whether a code is good is read from the listed page's box, never from this one.
      expect(nb.aiOpenBoxSettings('note'), isNull);
      final r = await nb.handleAiLink(req('ba', code, content: 'from the link'));
      expect(r is AiLinkError ? '${r.code} ${r.message}' : null, isNull);
      expect(file.readAsStringSync(), allOf(contains('from the link'), isNot(contains('kept text'))));
      expect(nb.currentId, shown);
      expect(dataOf(nb, 'ba')['text'], 'kept text');
      expect(nb.recoveryDamaged, hasLength(1), reason: 'the edits stay kept');
    });

    test('a box on a subpage is found', () async {
      final t = await withBox();
      await t.nb.createPage(parentId: t.a);
      t.nb.current!.insertBox(box('bs'));
      final code = await issue('bs');
      expect((await t.nb.handleAiLink(req('bs', code))).ok, isTrue);
    });

    test('a write to a closed page is on disk and survives a restart', () async {
      final t = await withBox();
      final other = await t.nb.createPage();
      expect(t.nb.currentId, other);

      final r = await t.nb.handleAiLink(req('ba', t.code, content: 'closed write'));
      expect(r.ok, isTrue);
      expect(File('${pages.path}/${t.a}.canvas').readAsStringSync(), contains('closed write'));

      t.nb.dispose();
      opened.clear();
      final again = make();
      await again.load();
      await again.open(t.a);
      expect(dataOf(again, 'ba')['text'], 'closed write');
      final rec = again.current!.page.node('ba')! as BoxRecord;
      expect(rec.snapshotText, 'closed write');
      expect(rec.device, 'TestPC');
      expect(rec.rev, isNot('r-ba'));
    });

    // Area-2 2026-12-21, R-5.
    for (final open in [true, false]) {
      test('a write to ${open ? 'the open' : 'a closed'} page whose file has a byte order mark keeps the mark', () async {
        final t = await withBox();
        final file = File('${pages.path}/${t.a}.canvas');
        if (!open) await t.nb.createPage();
        addByteOrderMark(file);
        await t.nb.checkFile(file.path);
        for (final content in ['one', 'two']) {
          final r = await t.nb.handleAiLink(req('ba', t.code, content: content));
          expect(r.ok, isTrue);
          final box = readMarkedPage(file).node('ba')! as BoxRecord;
          expect(box.snapshotText, content);
        }
        expect(t.nb.trouble.isTrouble, isFalse);
      });
    }

    // Area-2 2026-12-21, R-4.
    for (final open in [true, false]) {
      test('a write to ${open ? 'the open' : 'a closed'} page whose file has a field twice is refused, the file as it was', () async {
        final t = await withBox();
        final file = File('${pages.path}/${t.a}.canvas');
        if (!open) await t.nb.createPage();
        await t.nb.flush();
        final text = addPageField(file, '"nodes":[]');
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'lost'));
        expect(r.ok, isFalse);
        await t.nb.checkFile(file.path);
        await t.nb.handleAiLink(req('ba', t.code, content: 'lost'));
        await t.nb.flush();
        expect(file.readAsStringSync(), text);
      });
    }

    test('a page in a binder is found, and a hint of the wrong page does not matter', () async {
      final nb = make();
      await nb.load();
      final s = await nb.addBinder(folder.path);
      final p = await nb.createPage(binderPath: s.path);
      nb.current!.insertBox(box('bb'));
      await nb.open(nb.tree.roots.first.id);
      expect(nb.currentId, isNot(p));
      final code = await service.issue(
        AiCodeTarget.box('bb', page: 'a-page-that-moved-away'),
        role: AiCodeRole.writer,
        label: 'Binder chat',
      );
      await service.setWriterPermission('bb', AiWriterPermission.full);
      final r = await nb.handleAiLink(req('bb', code, content: 'in binder'));
      expect(r.ok, isTrue);
      expect(File('${folder.path}/$p.canvas').readAsStringSync(), contains('in binder'));
    });
  });

  group('approval', () {
    test('the first use of a code asks, once; the code is then approved for every session', () async {
      final t = await withBox();
      expect(stored(t.code).approved, isNull);
      expect((await t.nb.handleAiLink(req('ba', t.code, content: 'one'))).ok, isTrue);
      expect(asked, hasLength(1));
      expect(asked.single.message, 'An app that says it is "Claude Code" wants to read and write the AI box (code "Work chat"). Allow?');
      expect(asked.single.perWrite, isFalse);
      expect(asked.single.closedApp, isFalse);
      expect((await t.nb.handleAiLink(req('ba', t.code, content: 'two'))).ok, isTrue);
      expect(asked, hasLength(1), reason: 'same code: not asked again');
      expect(stored(t.code).approved, isNotNull);

      // Another session, another app: the code is approved, so no question.
      expect((await t.nb.handleAiLink(req('ba', t.code, session: 's2', app: 'Cursor'))).ok, isTrue);
      expect(asked, hasLength(1));
    });

    test('a revoked code is gone, and a new code of the box asks again', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code));
      await service.revoke(stored(t.code).id);
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.badCode);
      final fresh = await issue('ba');
      expect((await t.nb.handleAiLink(req('ba', fresh))).ok, isTrue);
      expect(asked, hasLength(2));
    });

    test('a revoked code stays in the file marked, is bad_code, and its use is not logged', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code));
      final id = stored(t.code).id;
      final before = service.activityFor(AiCodeTargetKind.box, 'ba').length;
      await service.revoke(id);
      expect(stored(t.code).isRevoked, isTrue);
      expect(stored(t.code).revoked, isNotNull);
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.badCode);
      expect(asked, hasLength(1), reason: 'no question for a revoked code');
      final activity = service.activityFor(AiCodeTargetKind.box, 'ba');
      expect(activity, hasLength(before), reason: 'an unknown/revoked code is not logged');
      expect(activity.every((e) => e.extra['revoked'] == true), isTrue, reason: 'its history is marked');
    });

    test('a new Writer retires the old one by marking it revoked', () async {
      final t = await withBox();
      final fresh = await issue('ba');
      expect(stored(t.code).isRevoked, isTrue);
      expect(stored(fresh).isRevoked, isFalse);
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.badCode);
    });

    test('the question names what it reaches: the box by its first line, cut short and on one line', () async {
      final nb = make();
      await nb.load();
      nb.current!.insertBox(box('bl', text: '  \n"Quoted"   title ${'x' * 80}\nsecond'));
      await nb.flush();
      final code = await issue('bl', label: 'Chat');
      await nb.handleAiLink(req('bl', code));
      expect(asked.single.message, 'An app that says it is "Claude Code" wants to read and write the AI box (code "Chat"). Allow?');
      final name = asked.single.reachName!;
      expect(name, startsWith('"Quoted" title xxx'));
      expect(name, endsWith('…'));
      expect(name.characters.length, 61, reason: '60 characters and the ellipsis');
      expect(name, isNot(contains('second')));
    });

    test('combining-mark runs are dropped and the cut is by grapheme, not by code unit', () async {
      final nb = make();
      await nb.load();
      const flag = '\u{1F1EB}\u{1F1F7}'; // one grapheme of two code points
      final zalgo = 'Z${'́' * 40}ok ${flag * 70}';
      nb.current!.insertBox(box('bz', text: zalgo));
      await nb.flush();
      final code = await issue('bz', label: 'Chat');
      await nb.handleAiLink(req('bz', code));
      final name = asked.single.reachName!;
      expect(name, startsWith('Zok '));
      expect(name.characters.length, 61);
      expect(name, endsWith('…'));
      expect(name.characters.skip(4).take(60).every((c) => c == flag || c == '…'), isTrue, reason: 'no flag cut in half');
    });

    test('a slow lookup of what the code reaches does not hold the question: the old wording is used', () async {
      final code = await issue('ba');
      final authority = AiLinkAuthority(
        service: service,
        host: _NeverNamesHost(),
        approver: (r) async {
          asked.add(r);
          return true;
        },
        timings: const AiLinkTimings(reachLookup: Duration(milliseconds: 50)),
      );
      final sw = Stopwatch()..start();
      await authority.handle(AiLinkDescribeCode(code: code, session: 's', app: 'Claude Code'));
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      expect(asked.single.reach, isNull);
      expect(asked.single.reachName, isNull);
      expect(asked.single.message, 'An app that says it is "Claude Code" wants to read and write Work chat. Allow?');
    });

    test('old sessions in the file are ignored: an unapproved code with a session still asks', () async {
      final t = await withBox();
      service.store.addSession(
        stored(t.code).id,
        AiCodeSession(id: 's1', app: 'Claude Code', approved: DateTime.now().toUtc()),
      );
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);
      expect(asked, hasLength(1));
    });

    test('a read asks "read"', () async {
      final t = await withBox();
      final reader = await issue('ba', role: AiCodeRole.reader, label: 'Review chat');
      await t.nb.handleAiLink(AiLinkAccess(code: reader, session: 's9', app: 'Cursor', action: AiLinkAction.readBox, target: 'ba'));
      expect(asked.single.message, 'An app that says it is "Cursor" wants to read the AI box (code "Review chat"). Allow?');
    });

    test('a request without an app name still reads well', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, app: null));
      expect(asked.single.message, 'An AI app wants to read and write the AI box (code "Work chat"). Allow?');
    });

    test('control characters in the app name become spaces', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, app: 'Evil\n\u0007App x'));
      expect(asked.single.message, 'An app that says it is "Evil  App x" wants to read and write the AI box (code "Work chat"). Allow?');
    });

    test('deny: not_approved, nothing written, nothing remembered', () async {
      timings = const AiLinkTimings(denyCooldown: Duration.zero);
      final t = await withBox();
      answer = (_) async => false;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.notApproved);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      expect(stored(t.code).approved, isNull);
      expect(stored(t.code).lastUsed, isNull);
      answer = (_) async => true;
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);
      expect(asked, hasLength(2), reason: 'no pause configured: asked again');
    });

    test('after a Deny, further requests of that code are refused without a question for a while', () async {
      timings = const AiLinkTimings(denyCooldown: Duration(milliseconds: 500));
      final t = await withBox();
      answer = (_) async => false;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.notApproved);
      answer = (_) async => true;
      expect(await codeOf(t.nb, req('ba', t.code, session: 'other')), AiLinkCode.notApproved);
      expect(asked, hasLength(1), reason: 'not asked during the pause');
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect((await t.nb.handleAiLink(req('ba', t.code, session: 'other'))).ok, isTrue);
      expect(asked, hasLength(2));
    });

    test('no answer is not a Deny: no pause', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 100));
      final t = await withBox();
      answer = (_) => Completer<bool>().future;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      answer = (_) async => true;
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);
    });

    test('only one question is on screen at a time; the rest wait their turn', () async {
      final t = await withBox();
      final second = await issue('ba', role: AiCodeRole.reader, label: 'Second');
      var open = 0;
      var most = 0;
      answer = (_) async {
        open++;
        if (open > most) most = open;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        open--;
        return true;
      };
      final a = t.nb.handleAiLink(req('ba', t.code));
      final b = t.nb.handleAiLink(
        AiLinkAccess(code: second, session: 's2', app: 'B', action: AiLinkAction.readBox, target: 'ba'),
      );
      expect((await a).ok && (await b).ok, isTrue);
      expect(asked, hasLength(2));
      expect(most, 1);
    });

    test('too many waiting questions get busy, and an approved code is still answered', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up')); // approved
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      Future<AiLinkResponse> ask(String code, String session) => t.nb.handleAiLink(
        AiLinkAccess(code: code, session: session, app: 'B', action: AiLinkAction.readBox, target: 'ba'),
      );
      final waiting = [
        for (var i = 0; i < aiMaxPendingPrompts; i++) ask(await issue('ba', role: AiCodeRole.reader, label: 'R$i'), 'n$i'),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await codeOf(t.nb, AiLinkAccess(code: await issue('ba', role: AiCodeRole.reader, label: 'late'), session: 'n9', action: AiLinkAction.readBox, target: 'ba')), AiLinkCode.busy);
      expect((await t.nb.handleAiLink(AiLinkDescribeCode(code: t.code, session: 's1'))).ok, isTrue);
      expect((await t.nb.handleAiLink(req('ba', t.code, content: 'still works'))).ok, isTrue);
      gate.complete(false);
      for (final w in waiting) {
        await w;
      }
    });

    test('a code waiting for a question does not hold up other codes', () async {
      final t = await withBox();
      final other = await issue('ba', role: AiCodeRole.reader, label: 'Other');
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      // The first code's question is open; its next request joins it.
      final first = t.nb.handleAiLink(req('ba', t.code, session: 'h1'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final joined = t.nb.handleAiLink(req('ba', t.code, session: 'h2'));
      // Another code still gets its question (queued behind the first).
      final second = t.nb.handleAiLink(
        AiLinkAccess(code: other, session: 'o1', app: 'B', action: AiLinkAction.readBox, target: 'ba'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete(true);
      expect((await first).ok, isTrue);
      expect((await joined).ok, isTrue);
      expect((await second).ok, isTrue);
      expect(asked, hasLength(2));
    });

    test('two requests from one new session share one question and one place', () async {
      final t = await withBox();
      final other = await issue('ba', role: AiCodeRole.reader, label: 'Other');
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      final a = t.nb.handleAiLink(req('ba', t.code, session: 'p1', content: 'a'));
      final b = t.nb.handleAiLink(req('ba', t.code, session: 'p1', content: 'b'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final c = t.nb.handleAiLink(
        AiLinkAccess(code: other, session: 'o1', app: 'B', action: AiLinkAction.readBox, target: 'ba'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete(true);
      expect((await a).ok && (await b).ok, isTrue);
      expect((await c).ok, isTrue, reason: 'the shared question took one place only');
      expect(asked, hasLength(2));
    });

    test('a per-write question with no room to ask answers busy, not a refusal', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up')); // approves the code
      await service.setAskBeforeWrite('ba', true);
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      // This code's own place is taken by the first write's question.
      final pending = t.nb.handleAiLink(req('ba', t.code, content: 'first'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await codeOf(t.nb, req('ba', t.code, content: 'later')), AiLinkCode.busy);
      gate.complete(false);
      await pending;
    });

    test('one deadline covers the question and the load, below the client\'s', () async {
      timings = const AiLinkTimings(deadline: Duration(milliseconds: 700));
      expect(const AiLinkTimings().deadline, lessThan(const Duration(seconds: 55)));
      final nb = make(); // never loaded
      final code = await issue('ba');
      answer = (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return true;
      };
      final watch = Stopwatch()..start();
      expect(await codeOf(nb, req('ba', code)), AiLinkCode.busy);
      expect(watch.elapsedMilliseconds, inInclusiveRange(600, 5000), reason: 'the load only got what the question left');
    });

    test('a question nobody answers ends at the deadline, not at its own longer timeout', () async {
      timings = const AiLinkTimings(approval: Duration(seconds: 30), deadline: Duration(milliseconds: 400));
      final t = await withBox();
      answer = (_) => Completer<bool>().future;
      final watch = Stopwatch()..start();
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      // Far below the question's own 30 s, with room for a slow CI machine.
      expect(watch.elapsedMilliseconds, lessThan(5000));
      await asked.single.expired;
    });

    test('a write is not applied once the client has gone', () async {
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up')); // asks session and write
      var open = true;
      answer = (r) async {
        if (r.perWrite) open = false; // the client drops while the question is open
        return true;
      };
      final before = dataOf(t.nb, 'ba')['text'];
      final r = await t.nb.handleAiLink(req('ba', t.code, content: 'too late'), () => open);
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(dataOf(t.nb, 'ba')['text'], before);
    });

    test('format characters in an app name are dropped', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, app: 'Cla\u202Eude​ \u2066Code\u2069'));
      expect(asked.single.message, 'An app that says it is "Claude Code" wants to read and write the AI box (code "Work chat"). Allow?');
    });

    test('no answer in time: not_approved, and the question is told to close', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 200));
      final t = await withBox();
      answer = (_) => Completer<bool>().future;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      await asked.single.expired;
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      expect(stored(t.code).sessions, isEmpty);
    });

    test('nobody to ask: not_approved', () async {
      final t = await withBox();
      t.nb.aiApprover = null;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.notApproved);
    });

    test('revoked while the question is open: refused, nothing written or remembered', () async {
      final t = await withBox();
      final id = stored(t.code).id;
      answer = (_) async {
        await service.revoke(id);
        return true;
      };
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.badCode);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      expect(service.store.codes().single.isRevoked, isTrue, reason: 'kept, marked revoked');
      expect(service.store.codes().single.approved, isNull, reason: 'a revoked code is not approved');
    });

    test('expired while the question is open: refused', () async {
      final t = await withBox();
      final id = stored(t.code).id;
      answer = (_) async {
        service.store.update((d) => d.put(d.code(id)!.withExpires(DateTime.now().subtract(const Duration(hours: 1)))));
        return true;
      };
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.expired);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
    });

    test('two requests of one new session ask once', () async {
      final t = await withBox();
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      final a = t.nb.handleAiLink(req('ba', t.code, content: 'a'));
      final b = t.nb.handleAiLink(req('ba', t.code, content: 'b', mode: AiLinkMode.append));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(asked, hasLength(1));
      gate.complete(true);
      expect((await a).ok && (await b).ok, isTrue);
      expect(asked, hasLength(1));
    });
  });

  group('ask before each write', () {
    test('asks with a preview; allow writes, deny does not', () async {
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      expect((await t.nb.handleAiLink(req('ba', t.code, content: 'first'))).ok, isTrue);
      expect(asked, hasLength(2), reason: 'the session, then the write');
      final write = asked.last;
      expect(write.perWrite, isTrue);
      expect(write.message, 'An app that says it is "Claude Code" wants to write to the AI box (code "Work chat"). Allow?');
      expect(write.preview, 'Replace with: first');

      answer = (r) async => !r.perWrite;
      expect(await codeOf(t.nb, req('ba', t.code, content: 'second', mode: AiLinkMode.append)), AiLinkCode.notApproved);
      expect(asked.last.preview, 'Add: second');
      expect(dataOf(t.nb, 'ba')['text'], 'first');

      await service.setAskBeforeWrite('ba', false);
      answer = (_) async => true;
      final count = asked.length;
      expect((await t.nb.handleAiLink(req('ba', t.code, content: 'third'))).ok, isTrue);
      expect(asked, hasLength(count), reason: 'no longer asked');
    });

    test('a long preview is shortened', () async {
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      await t.nb.handleAiLink(req('ba', t.code, content: 'x ${'word ' * 100}'));
      expect(asked.last.preview!.length, lessThan(230));
      expect(asked.last.preview, endsWith('…'));
    });

    test('is not asked about a write that would be refused', () async {
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      t.nb.current!.readOnly = true;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.locked);
      expect(asked.where((a) => a.perWrite), isEmpty);
    });

    test('revoked while the question is open: refused', () async {
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      final id = stored(t.code).id;
      answer = (r) async {
        if (r.perWrite) await service.revoke(id);
        return true;
      };
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.badCode);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
    });

    test('no answer in time: not_approved', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 200));
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      answer = (r) => r.perWrite ? Completer<bool>().future : Future.value(true);
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
    });
  });

  group('missed approvals (task 6)', () {
    List<AiActivityEntry> missed() => service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).toList();

    Map<String, List<int>> pageFiles() => {
      for (final f in pages.listSync(recursive: true).whereType<File>()) f.path: f.readAsBytesSync(),
    };

    test('a code approval nobody answers: timeout, one record, the flash is kept, no cooldown, a repeat is merged', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 150));
      final t = await withBox();
      answer = (_) => Completer<bool>().future;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      expect(flashes, [true, true], reason: 'on when asked, renewed at the miss; never off');
      expect(attention.missed, isTrue);
      final m = missed();
      expect(m, hasLength(1));
      expect(m.single.result, 'timeout');
      expect(m.single.extra['asked'], 'connect');
      expect(m.single.extra['id'], matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(m.single.app, 'Claude Code');
      expect(m.single.label, 'Work chat');
      expect(m.single.target, const AiCodeTarget.box('ba'));
      // The request's own log line says timeout too, apart from the record.
      expect(service.activity('ba').where((e) => e.op == 'write_box').single.result, 'timeout');
      // No cooldown: asked again at once. The repeat raises the count.
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      expect(asked, hasLength(2));
      expect(missed(), hasLength(1));
      expect(missed().single.extra['count'], 2);
    });

    testWidgets('with the real dialog as approver a miss is a timeout, the dialog closes itself and there is one record', (t) async {
      final key = GlobalKey<NavigatorState>();
      await t.pumpWidget(MaterialApp(navigatorKey: key, home: const SizedBox()));
      timings = const AiLinkTimings(approval: Duration(milliseconds: 2500));
      final box = (await t.runAsync(withBox))!;
      box.nb.aiApprover = (r) => showAiApprovalDialog(key, r);
      Future<AiLinkCode?>? pending;
      var done = false;
      await t.runAsync(() async => pending = codeOf(box.nb, req('ba', box.code)).whenComplete(() => done = true));
      for (var i = 0; i < 200 && !done; i++) {
        // no-fixed-wait: polls the answer, with the loop's condition
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(await t.runAsync(() => pending!), AiLinkCode.timeout);
      for (var i = 0; i < 40 && (find.byType(AiApprovalDialog).evaluate().isNotEmpty || missed().isEmpty); i++) {
        // no-fixed-wait: polls the dialog and the record, with the loop's condition
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(AiApprovalDialog), findsNothing, reason: 'the dialog closed itself');
      expect(missed(), hasLength(1));
      expect(missed().single.extra['asked'], 'connect');
      expect(attention.missed, isTrue);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a miss after a dismiss starts a new row, not a count on the dismissed one', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 100));
      final t = await withBox();
      answer = (_) => Completer<bool>().future;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      final first = service.missedApprovals.single.extra['id']! as String;
      expect(service.dismissMissed(first), isTrue);
      expect(service.missedApprovals, isEmpty);
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      expect(service.missedApprovals, hasLength(1));
      expect(service.missedApprovals.single.extra['id'], isNot(first));
      expect(service.missedApprovals.single.extra.containsKey('count'), isFalse);
    });

    // Regression guard: the not_approved answer was already a Deny's before this
    // change; the new part is that no record is written and the flash stops.
    test('a Deny is not a miss: not_approved, no record, the flash stops', () async {
      final t = await withBox();
      answer = (_) async => false;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.notApproved);
      expect(missed(), isEmpty);
      expect(flashes, [true, false]);
      expect(attention.missed, isFalse);
    });

    test('an Allow stops the flash', () async {
      final t = await withBox();
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);
      expect(flashes, [true, false]);
    });

    // Regression guard: passes without the change (no approver was never a miss).
    test('nobody to ask: not_approved, no record, no flash', () async {
      final t = await withBox();
      t.nb.aiApprover = null;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.notApproved);
      expect(missed(), isEmpty);
      expect(flashes, isEmpty);
    });

    test('requests that join one question each answer timeout, and there is one record', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 300));
      final t = await withBox();
      answer = (_) => Completer<bool>().future;
      final all = await Future.wait([
        codeOf(t.nb, req('ba', t.code)),
        codeOf(t.nb, req('ba', t.code, session: 'two')),
        codeOf(t.nb, req('ba', t.code, session: 'three')),
      ]);
      expect(all, everyElement(AiLinkCode.timeout));
      expect(asked, hasLength(1));
      expect(missed(), hasLength(1));
      expect(missed().single.extra.containsKey('count'), isFalse);
    });

    test('ask before each write nobody answers: timeout, the page file is byte-identical, the record names the box and the length, not the text', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 200));
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      // Approve the code first so only the per-write question is left.
      answer = (r) => r.perWrite ? Completer<bool>().future : Future.value(true);
      await t.nb.flush();
      final before = pageFiles();
      expect(await codeOf(t.nb, req('ba', t.code, content: 'a secret sentence')), AiLinkCode.timeout);
      expect(pageFiles(), before);
      final m = missed();
      expect(m, hasLength(1));
      expect(m.single.extra['asked'], 'replace, 17 characters, to old');
      expect(jsonEncode(m.single.toJson()), isNot(contains('secret')));
      expect(attention.missed, isTrue);
    });

    test('the record names the mode: an append and a replace of one length are two rows, repeats of one mode merge', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 150));
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      answer = (r) => r.perWrite ? Completer<bool>().future : Future.value(true);
      Future<AiLinkCode?> send(AiLinkMode mode) => codeOf(t.nb, req('ba', t.code, content: 'a secret sentence', mode: mode));
      expect(await send(AiLinkMode.append), AiLinkCode.timeout);
      expect(await send(AiLinkMode.replace), AiLinkCode.timeout);
      expect(await send(AiLinkMode.replaceAi), AiLinkCode.timeout);
      expect(await send(AiLinkMode.append), AiLinkCode.timeout);
      final m = missed();
      // A merged repeat is the latest entry, so compare as a map.
      expect({for (final e in m) e.extra['asked']: e.extra['count']}, {
        'append, 17 characters, to old': 2,
        'replace, 17 characters, to old': null,
        "replace the AI's part, 17 characters, to old": null,
      });
      expect(m, hasLength(3));
      expect(jsonEncode(m.map((e) => e.toJson()).toList()), isNot(contains('secret')));
    });

    test('a question whose deadline passes before it is shown: busy, no record, no flash kept', () async {
      final code = await issue('ba');
      final log = service.log;
      final authority = AiLinkAuthority(
        service: service,
        host: _NeverNamesHost(),
        approver: (r) async {
          asked.add(r);
          return true;
        },
        attention: attention,
        // No time is left when its turn comes.
        timings: const AiLinkTimings(deadline: Duration.zero),
      );
      final r = await authority.handle(AiLinkDescribeCode(code: code, session: 's', app: 'Claude Code'));
      expect((r as AiLinkError).code, AiLinkCode.busy);
      expect(asked, isEmpty);
      expect(log.entries().where((e) => e.op == AiActivityOp.approvalMissed), isEmpty);
      expect(attention.missed, isFalse);
    });

    test('too little time left to ask: busy, no record, and no flash is kept', () async {
      timings = const AiLinkTimings(approval: Duration(seconds: 5), deadline: Duration(seconds: 3));
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      answer = (r) => r.perWrite ? Completer<bool>().future : Future.value(true);
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.busy);
      expect(asked.where((r) => r.perWrite), isEmpty);
      expect(missed(), isEmpty);
      expect(attention.missed, isFalse);
      expect(flashes.last, isFalse);
    });

    test('an unreadable activity log loses the record, and the flash still runs', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 100));
      final t = await withBox();
      File('${data.path}/$aiActivityFileName').writeAsStringSync('{"format":2,"entries":[]}');
      answer = (_) => Completer<bool>().future;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      expect(attention.missed, isTrue);
      expect(flashes, [true, true]);
      expect(File('${data.path}/$aiActivityFileName').readAsStringSync(), '{"format":2,"entries":[]}');
    });
  });

  group('a page that can not be read now (B-4)', () {
    // A closed page `c` holding box `ba`, in a store whose reads can be made to
    // fail; the code is approved.
    Future<({Notebook nb, _ReadFailStore store, String c, String hinted})> unreadable() async {
      final store = _ReadFailStore(pages);
      final nb = make(store: store, recovery: Directory('${root.path}/rec'));
      await nb.load();
      final c = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final hinted = await service.issue(AiCodeTarget.box('ba', page: c), role: AiCodeRole.writer, label: 'Hinted');
      await service.setWriterPermission('ba', AiWriterPermission.full);
      await nb.createPage(); // c is closed
      await nb.handleAiLink(req('ba', hinted, content: 'warm up'));
      return (nb: nb, store: store, c: c, hinted: hinted);
    }

    final unreadablePage = const FileSystemException('locked');

    test('the box lookup: the page named by the code can not be read: busy, not no_box', () async {
      final t = await unreadable();
      t.store.failReads = unreadablePage;
      expect(await codeOf(t.nb, req('ba', t.hinted, content: 'x')), AiLinkCode.busy);
      await expectLater(t.nb.aiPageOfBox('ba', hint: t.c), throwsA(isA<AiLookupBusy>()));
      t.store.failReads = null;
      expect((await t.nb.handleAiLink(req('ba', t.hinted, content: 'x'))).ok, isTrue);
    });

    test('a hint that can not be read does not hide the box on the open page', () async {
      final t = await unreadable();
      final old = t.nb.currentId!;
      await t.nb.open(t.c); // the box's page is open; the hint is another one
      t.store.failReads = unreadablePage;
      expect(await t.nb.aiPageOfBox('ba', hint: old), t.c);
    });

    test('the drive that holds the page is gone: busy; only its folder is gone: no_box', () async {
      final t = await unreadable();
      final gone = PathNotFoundException('${pages.path}/${t.c}.canvas', const OSError('not found', 3));
      t.store.failReads = gone;
      t.store.missing = true;
      expect(await codeOf(t.nb, req('ba', t.hinted, content: 'x')), AiLinkCode.busy);
      expect(await t.nb.aiLegacyCodeAsks(stored(t.hinted), 'ba'), isTrue);
      t.store.missing = false;
      expect(await codeOf(t.nb, req('ba', t.hinted, content: 'x')), AiLinkCode.noBox);
    });

    test('the check before a question: the page can not be read: busy, not no_box', () async {
      final t = await unreadable();
      await service.setAskBeforeWrite('ba', true);
      // Armed when the lookup of the box starts: it reads the page, the check does not.
      t.nb.aiLookupHook = (_) async {
        t.store.failReads = unreadablePage;
        t.store.allow = 1;
      };
      expect(await codeOf(t.nb, req('ba', t.hinted, content: 'x')), AiLinkCode.busy);
      expect(asked.where((r) => r.perWrite), isEmpty);
    });

    test('the write to a closed page: the page can not be read: busy, not no_box', () async {
      final t = await unreadable();
      t.nb.aiLookupHook = (_) async {
        t.store.failReads = unreadablePage;
        t.store.allow = 1; // the lookup reads the page, the write does not
      };
      expect(await codeOf(t.nb, req('ba', t.hinted, content: 'x')), AiLinkCode.busy);
      t.nb.aiLookupHook = null;
      t.store.failReads = null;
      expect((await t.nb.handleAiLink(req('ba', t.hinted, content: 'x'))).ok, isTrue);
    });

    test('an older build\'s code asks before a write when its page can not be read', () async {
      final t = await unreadable();
      t.store.failReads = unreadablePage;
      expect(await t.nb.aiLegacyCodeAsks(stored(t.hinted), 'ba'), isTrue);
      t.store.failReads = null;
      expect(await t.nb.aiLegacyCodeAsks(stored(t.hinted), 'ba'), isFalse);
    });
  });

  group('activity and use', () {
    test('every request is logged with op, app, label and result, never the content', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'a secret sentence'));
      answer = (_) async => false;
      final unasked = await issue('ba', role: AiCodeRole.reader, label: 'Other chat');
      await t.nb.handleAiLink(
        AiLinkAccess(code: unasked, session: 'other', app: 'Other app', action: AiLinkAction.readBox, target: 'ba'),
      );
      final reader = await issue('ba', role: AiCodeRole.reader, label: 'Reader');
      answer = (_) async => true;
      await t.nb.handleAiLink(req('ba', reader)); // wrong role
      await t.nb.handleAiLink(
        AiLinkAccess(code: t.code, session: 's1', app: 'Claude Code', action: AiLinkAction.readBox, target: 'ba'),
      );
      await t.nb.handleAiLink(AiLinkDescribeCode(code: t.code, session: 's1', app: 'Claude Code'));

      final entries = service.activity('ba');
      expect(entries.map((e) => (e.op, e.result, e.app, e.label)), [
        ('write_box', 'ok', 'Claude Code', 'Work chat'),
        ('read_box', 'not_approved', 'Other app', 'Other chat'),
        ('write_box', 'wrong_role', 'Claude Code', 'Reader'),
        ('read_box', 'ok', 'Claude Code', 'Work chat'),
        ('describe_code', 'ok', 'Claude Code', 'Work chat'),
      ]);
      expect(entries.first.code, stored(t.code).id);
      expect(entries.first.target, const AiCodeTarget.box('ba'));
      expect(File(service.log.file.path).readAsStringSync(), isNot(contains('secret sentence')));
    });

    test('a refused code is logged only when it is a known code (expired), a bad one not at all', () async {
      final t = await withBox();
      await codeOf(t.nb, req('ba', 'noted_${'0' * 16}_${'A' * 43}'));
      expect(service.log.entries(), isEmpty);
      service.store.update((d) => d.put(d.code(stored(t.code).id)!.withExpires(DateTime.now().subtract(const Duration(hours: 1)))));
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.expired);
      expect(service.log.entries().single.result, 'expired');
    });

    test('a used code records when, and the listeners are told', () async {
      final t = await withBox();
      var told = 0;
      service.addListener(() => told++);
      expect(stored(t.code).lastUsed, isNull);
      await t.nb.handleAiLink(req('ba', t.code));
      expect(stored(t.code).lastUsed, isNotNull);
      expect(told, greaterThan(0));
    });
  });

  group('ordering and races', () {
    test('queued writes are applied in the order they came', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up')); // the session is allowed
      final all = await Future.wait([
        t.nb.handleAiLink(req('ba', t.code, content: 'one', mode: AiLinkMode.replace)),
        t.nb.handleAiLink(req('ba', t.code, content: ' two', mode: AiLinkMode.append)),
        t.nb.handleAiLink(req('ba', t.code, content: ' three', mode: AiLinkMode.append)),
      ]);
      expect(all.every((r) => r.ok), isTrue);
      expect(dataOf(t.nb, 'ba')['text'], 'one two three');

      await t.nb.createPage();
      await Future.wait([
        t.nb.handleAiLink(req('ba', t.code, content: 'A', mode: AiLinkMode.replace)),
        t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append)),
      ]);
      await t.nb.open(t.a);
      expect(dataOf(t.nb, 'ba')['text'], 'AB');
    });

    for (final writeFirst in [true, false]) {
      test('a write to a closed page racing open() is not lost (${writeFirst ? 'write' : 'open'} first)', () async {
        final t = await withBox();
        await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
        await t.nb.createPage(); // t.a is closed now
        final Future<AiLinkResponse> w;
        final Future<void> o;
        if (writeFirst) {
          w = t.nb.handleAiLink(req('ba', t.code, content: 'raced'));
          o = t.nb.open(t.a);
        } else {
          o = t.nb.open(t.a);
          w = t.nb.handleAiLink(req('ba', t.code, content: 'raced'));
        }
        expect((await w).ok, isTrue);
        await o;
        expect(t.nb.currentId, t.a);
        expect(dataOf(t.nb, 'ba')['text'], 'raced', reason: 'the open page shows it');

        t.nb.current!.insertBox(box('user', text: 'mine'));
        await t.nb.flush();
        final onDisk = readPage(File('${pages.path}/${t.a}.canvas').readAsStringSync());
        expect(onDisk.node('user'), isNotNull);
        expect(((onDisk.node('ba')! as BoxRecord).data!.decode()! as Map)['text'], 'raced');
      });
    }

    // Holds the lookup of the write whose content is [of] until `hold`
    // completes; every lookup is recorded in `seen`.
    // [reached]: that write is at its lookup, which a slow machine needs a while for.
    ({Completer<void> hold, List<String> seen, Future<void> reached}) holdLookup(Notebook nb, {String of = 'A'}) {
      final hold = Completer<void>();
      final reached = Completer<void>();
      final seen = <String>[];
      nb.aiLookupHook = (r) async {
        seen.add(r.content);
        if (r.content == of) {
          if (!reached.isCompleted) reached.complete();
          await hold.future;
        }
      };
      return (hold: hold, seen: seen, reached: reached.future);
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 100));

    test('a write whose lookup is slow is applied before the one behind it', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
      await t.nb.createPage(); // t.a is closed now
      final h = holdLookup(t.nb);
      final order = <String>[];
      final a = t.nb.handleAiLink(req('ba', t.code, content: 'A')).then((r) {
        order.add('A');
        return r;
      });
      final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append)).then((r) {
        order.add('B');
        return r;
      });
      await h.reached;
      await settle();
      expect(h.seen, ['A'], reason: 'B does not start its lookup before A is done');
      h.hold.complete();
      expect((await a).ok && (await b).ok, isTrue);
      expect(order, ['A', 'B']);
      await t.nb.open(t.a);
      expect(dataOf(t.nb, 'ba')['text'], 'AB');
    });

    test('writes of a code that is not approved yet are applied in the order they came', () async {
      final t = await withBox();
      await t.nb.createPage(); // t.a is closed now
      final h = holdLookup(t.nb);
      final a = t.nb.handleAiLink(req('ba', t.code, content: 'A'));
      final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append));
      await h.reached;
      await settle();
      expect(asked, hasLength(1), reason: 'one shared question');
      expect(h.seen, ['A'], reason: 'B reaches the lookup only after A is done');
      h.hold.complete();
      expect((await a).ok && (await b).ok, isTrue);
      await t.nb.open(t.a);
      expect(dataOf(t.nb, 'ba')['text'], 'AB');
    });

    test('a write waits for the save of the one before it before its question is shown', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
      await service.setAskBeforeWrite('ba', true);
      await t.nb.createPage(); // t.a is closed now
      final save = Completer<void>();
      var held = false;
      t.nb.syncHook = (p, _) async {
        if (p == 'closed-reread' && !held) {
          held = true;
          await save.future;
        }
      };
      int writeQuestions() => asked.where((r) => r.perWrite).length;
      final a = t.nb.handleAiLink(req('ba', t.code, content: 'A'));
      await until(() => held);
      expect(writeQuestions(), 1);
      final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append));
      await settle();
      expect(writeQuestions(), 1, reason: "B's question waits for A's save");
      save.complete();
      expect((await a).ok && (await b).ok, isTrue);
      expect(writeQuestions(), 2);
      await t.nb.open(t.a);
      expect(dataOf(t.nb, 'ba')['text'], 'AB');
    });

    test('a write that came after one that gave up still waits for the first (C while A is held)', () async {
      timings = const AiLinkTimings(approval: Duration(seconds: 5), deadline: Duration(milliseconds: 300));
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
      await t.nb.createPage(); // t.a is closed now
      final h = holdLookup(t.nb);
      final order = <String>[];
      Future<AiLinkResponse> send(String tag, AiLinkMode mode) =>
          t.nb.handleAiLink(req('ba', t.code, content: tag, mode: mode)).then((r) {
            order.add(tag);
            return r;
          });
      final a = send('A', AiLinkMode.replace);
      await settle();
      final b = send('B', AiLinkMode.append);
      expect(((await b) as AiLinkError).code, AiLinkCode.busy, reason: 'B gave up at its deadline');
      // C comes after B gave up and before A is released.
      final c = send('C', AiLinkMode.append);
      await settle();
      h.hold.complete();
      final cr = await c;
      expect((await a).ok, isTrue);
      if (cr.ok) {
        expect(order.indexOf('A'), lessThan(order.indexOf('C')), reason: 'C is never applied before A');
      } else {
        expect((cr as AiLinkError).code, AiLinkCode.busy);
      }
      await t.nb.open(t.a);
      expect(dataOf(t.nb, 'ba')['text'], cr.ok ? 'AC' : 'A');
    });

    test("a new code's write waits for a held write of the old code on the same box", () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
      await t.nb.createPage(); // t.a is closed now
      final h = holdLookup(t.nb);
      final order = <String>[];
      final a = t.nb.handleAiLink(req('ba', t.code, content: 'A')).then((r) {
        order.add('A');
        return r;
      });
      await h.reached; // A holds the old code's turn before the code is replaced
      // A new Writer code replaces the old one; its question is allowed.
      final fresh = await issue('ba', label: 'New chat');
      final b = t.nb.handleAiLink(req('ba', fresh, content: 'B', mode: AiLinkMode.append)).then((r) {
        order.add('B');
        return r;
      });
      await h.reached;
      await settle();
      expect(asked, hasLength(2), reason: "the old code's question, then the new code's");
      expect(h.seen, ['A'], reason: "B's lookup waits for A, though its code was approved later");
      h.hold.complete();
      expect((await b).ok, isTrue);
      await a;
      expect(order, ['A', 'B']);
    });

    for (final turnOn in [true, false]) {
      test('Ask before each write turned ${turnOn ? 'on' : 'off'} while a write waits its turn is respected', () async {
        final t = await withBox();
        await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
        await service.setAskBeforeWrite('ba', !turnOn);
        await t.nb.createPage(); // t.a is closed now
        final h = holdLookup(t.nb);
        final a = t.nb.handleAiLink(req('ba', t.code, content: 'A'));
        final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append));
        await h.reached; // A is decided, under the setting before the change
        await service.setAskBeforeWrite('ba', turnOn);
        h.hold.complete();
        final ra = await a;
        final rb = await b;
        expect(rb.ok, isTrue);
        if (turnOn) {
          // A was decided before the change: it is not written unasked (0264,
          // rule 4); it answers busy and B, decided after, is asked.
          expect(ra.ok, isFalse);
          expect((ra as AiLinkError).message, aiAskChangedText);
        } else {
          expect(ra.ok, isTrue);
        }
        expect(asked.where((r) => r.perWrite).map((r) => r.preview), [turnOn ? 'Add: B' : 'Replace with: A']);
        await t.nb.open(t.a);
        expect(dataOf(t.nb, 'ba')['text'], turnOn ? 'warm upB' : 'AB');
      });
    }

    test('a write to another box is not held by a question open on this one', () async {
      final t = await withBox();
      t.nb.current!.insertBox(box('bb', text: 'old'));
      await t.nb.flush();
      final other = await issue('bb', label: 'Other chat');
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
      await t.nb.handleAiLink(req('bb', other, content: 'warm up'));
      await service.setAskBeforeWrite('ba', true);
      final gate = Completer<bool>();
      answer = (r) => r.perWrite ? gate.future : Future.value(true);
      final x = t.nb.handleAiLink(req('ba', t.code, content: 'X'));
      await until(() => asked.any((r) => r.perWrite));
      expect((await t.nb.handleAiLink(req('bb', other, content: 'Y'))).ok, isTrue);
      expect(dataOf(t.nb, 'bb')['text'], 'Y');
      expect(dataOf(t.nb, 'ba')['text'], 'warm up');
      gate.complete(true);
      expect((await x).ok, isTrue);
    });

    group('a write that ends early hands the box to the next', () {
      test('its lookup throws', () async {
        final t = await withBox();
        await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
        await t.nb.createPage(); // t.a is closed now
        final hold = Completer<void>();
        t.nb.aiLookupHook = (r) async {
          if (r.content == 'A') {
            await hold.future;
            throw StateError('lookup failed');
          }
        };
        final a = t.nb.handleAiLink(req('ba', t.code, content: 'A')).then<Object?>((_) => null, onError: (Object e) => e);
        final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append));
        await settle();
        hold.complete();
        expect(await a, isA<StateError>());
        expect((await b).ok, isTrue);
        await t.nb.open(t.a);
        expect(dataOf(t.nb, 'ba')['text'], 'warm upB');
      });

      test('its client is gone', () async {
        final t = await withBox();
        await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
        await t.nb.createPage(); // t.a is closed now
        final h = holdLookup(t.nb);
        var open = true;
        final a = t.nb.handleAiLink(req('ba', t.code, content: 'A'), () => open);
        final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append));
        await settle();
        open = false;
        h.hold.complete();
        expect(((await a) as AiLinkError).code, AiLinkCode.busy);
        expect((await b).ok, isTrue);
        await t.nb.open(t.a);
        expect(dataOf(t.nb, 'ba')['text'], 'warm upB');
      });
    });

    test('a write whose client has gone when its turn comes is not started', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
      await t.nb.createPage(); // t.a is closed now
      final h = holdLookup(t.nb);
      var open = true;
      final a = t.nb.handleAiLink(req('ba', t.code, content: 'A'));
      final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append), () => open);
      await h.reached;
      await settle();
      open = false;
      h.hold.complete();
      expect((await a).ok, isTrue);
      expect(((await b) as AiLinkError).code, AiLinkCode.busy);
      expect(h.seen, ['A'], reason: 'nothing of B started');
      await t.nb.open(t.a);
      expect(dataOf(t.nb, 'ba')['text'], 'A');
    });

    test('a denied write leaves nothing behind that holds the box', () async {
      timings = const AiLinkTimings(
        approval: Duration(seconds: 5),
        deadline: Duration(seconds: 3),
        denyCooldown: Duration(milliseconds: 1500), // the retry below must land inside it, so it is generous
      );
      final t = await withBox();
      answer = (_) async => false;
      expect(await codeOf(t.nb, req('ba', t.code, content: 'denied')), AiLinkCode.notApproved);
      expect(await codeOf(t.nb, req('ba', t.code, content: 'again')), AiLinkCode.notApproved);
      expect(asked, hasLength(1), reason: 'the retry in the pause is refused without a question');
      // The pause ends on its own clock: retry until a write is let through (bounded), not after a fixed wait.
      answer = (_) async => true;
      final deadline = DateTime.now().add(const Duration(seconds: 15) * realIoScale);
      var allowed = await t.nb.handleAiLink(req('ba', t.code, content: 'allowed'));
      while (!allowed.ok && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        allowed = await t.nb.handleAiLink(req('ba', t.code, content: 'allowed'));
      }
      expect(allowed.ok, isTrue, reason: 'the pause ended and the write was let through');
      final watch = Stopwatch()..start();
      expect((await t.nb.handleAiLink(req('ba', t.code, content: ' more', mode: AiLinkMode.append))).ok, isTrue);
      expect(watch.elapsedMilliseconds, lessThan(2000), reason: 'not held until its deadline');
      expect(dataOf(t.nb, 'ba')['text'], 'allowed more');
    });

    test('a code revoked while its question is open refuses the write and frees the box', () async {
      timings = const AiLinkTimings(approval: Duration(seconds: 5), deadline: Duration(seconds: 3));
      final t = await withBox();
      final id = stored(t.code).id;
      answer = (_) async {
        await service.revoke(id);
        return true;
      };
      expect(await codeOf(t.nb, req('ba', t.code, content: 'revoked')), AiLinkCode.badCode);
      final next = await issue('ba', label: 'Second chat');
      answer = (_) async => true;
      final watch = Stopwatch()..start();
      expect((await t.nb.handleAiLink(req('ba', next, content: 'next'))).ok, isTrue);
      expect(watch.elapsedMilliseconds, lessThan(2000));
      expect(dataOf(t.nb, 'ba')['text'], 'next');
    });

    test('a write that ended before any question does not turn the next one away', () async {
      final t = await withBox();
      await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
      await service.setAskBeforeWrite('ba', true);
      await t.nb.createPage(); // t.a is closed now
      final file = File('${pages.path}/${t.a}.canvas');
      final clean = file.readAsStringSync();
      final hold = Completer<void>();
      t.nb.aiLookupHook = (r) async {
        if (r.content == 'A') {
          await hold.future;
          // The box conflicted while A waited: A is refused before any question.
          final page = readPage(clean);
          final theirs = BoxRecord.create(
            id: 'ba',
            typeId: 'test.ai',
            dataVersion: 1,
            bounds: const Bounds(40, 40, 200, 80),
            data: RawJson.encode({'by': null, 'text': 'elsewhere'}),
            snapshotText: 'elsewhere',
            rev: 'r-other',
          );
          final mine = page.node('ba')! as BoxRecord;
          file.writeAsStringSync(
            writePage(page.replaceNode(mine.withConflict(BoxConflict.other(node: theirs.toRaw(), at: 5)))),
          );
        } else {
          file.writeAsStringSync(clean); // the conflict is resolved before B starts
        }
      };
      final a = t.nb.handleAiLink(req('ba', t.code, content: 'A'));
      await settle();
      final b = t.nb.handleAiLink(req('ba', t.code, content: 'B', mode: AiLinkMode.append));
      await settle();
      hold.complete();
      expect(((await a) as AiLinkError).code, AiLinkCode.conflict);
      expect((await b).ok, isTrue);
      expect(asked.where((r) => r.perWrite).map((r) => r.preview), ['Add: B'], reason: 'B was asked, not turned away');
    });

    group('too little time to ask', () {
      test('at its turn: busy, no question shown', () async {
        timings = const AiLinkTimings(approval: Duration(seconds: 5), deadline: Duration(seconds: 3));
        final t = await withBox();
        await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
        await service.setAskBeforeWrite('ba', true);
        expect(await codeOf(t.nb, req('ba', t.code, content: 'late')), AiLinkCode.busy);
        expect(asked.where((r) => r.perWrite), isEmpty);
        expect(dataOf(t.nb, 'ba')['text'], 'warm up');
      });

      test("while its question waits behind another code's", () async {
        timings = const AiLinkTimings(
          approval: Duration(seconds: 5),
          deadline: Duration(milliseconds: 5600),
          reachLookup: Duration(milliseconds: 100),
        );
        // The least time a question needs is 5.1 s (reachLookup + 5 s), so the
        // 1 s the other question takes leaves too little of the 5.6 s.
        final t = await withBox();
        await t.nb.handleAiLink(req('ba', t.code, content: 'warm up'));
        await service.setAskBeforeWrite('ba', true);
        final other = await issue('ba', role: AiCodeRole.reader, label: 'Other');
        final gate = Completer<bool>();
        answer = (r) => r.perWrite ? Future.value(true) : gate.future;
        final reading = t.nb.handleAiLink(
          AiLinkAccess(code: other, session: 'o1', app: 'B', action: AiLinkAction.readBox, target: 'ba'),
        );
        await until(() => asked.any((r) => r.label == 'Other')); // its question is open
        final write = codeOf(t.nb, req('ba', t.code, content: 'late'));
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        gate.complete(true);
        expect(await write, AiLinkCode.busy);
        await reading;
        expect(asked.where((r) => r.perWrite), isEmpty);
        expect(dataOf(t.nb, 'ba')['text'], 'warm up');
      }, timeout: const Timeout(Duration(seconds: 30)));
    });

    test('a request before the notebook has loaded waits for it', () async {
      final first = await withBox();
      first.nb.dispose();
      opened.clear();
      final nb = make();
      final r = nb.handleAiLink(req('ba', first.code, content: 'early'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await nb.load();
      expect((await r).ok, isTrue);
      await nb.open(first.a);
      expect(dataOf(nb, 'ba')['text'], 'early');
    });

    test('a bad code is refused without waiting for the load', () async {
      final nb = make();
      expect(await codeOf(nb, req('ba', 'garbage')), AiLinkCode.badCode);
    });
  });

  group('save failures', () {
    test('an open page that can not be saved answers save_failed and keeps the change for recovery', () async {
      final rec = Directory('${root.path}/rec');
      final nb = make(recovery: rec);
      await nb.load();
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await userDelete(pages, recursive: true); // the folder goes away

      final r = await nb.handleAiLink(req('ba', code, content: 'new'));
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, contains("don't retry an append"));
      expect(dataOf(nb, 'ba')['text'], 'new', reason: 'still on screen');
      expect(rec.existsSync() && rec.listSync().isNotEmpty, isTrue, reason: 'kept for recovery');
    });

    test('a closed page that can not be saved is kept for recovery', () async {
      final rec = Directory('${root.path}/rec');
      final store = _VanishingStore(pages);
      final nb = make(store: store, recovery: rec);
      await nb.load();
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage();
      // The folder disappears after the write has read the page (the lookup
      // loads it once, the write once; naming the box for the approval question
      // takes one more, and whether to ask, read before and after the wait, two).
      store.vanishOnLoad = store.loads + 5;

      final r = await nb.handleAiLink(req('ba', code, content: 'new'));
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, contains("don't retry an append"));
      expect(rec.existsSync() && rec.listSync().isNotEmpty, isTrue, reason: 'kept for recovery');
    });

    test('an open page with changes that could not be saved takes no AI write (state 2)', () async {
      final store = FailStore(pages);
      final nb = make(store: store, recovery: Directory('${root.path}/rec'));
      await nb.load();
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      store.failWith = accessDenied();
      nb.current!.createBoxAt(const Bounds(5, 5, 10, 10));
      await nb.flush();
      expect(nb.trouble.isTrouble, isTrue);

      final r = await nb.handleAiLink(req('ba', code, content: 'new'));
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, contains("couldn't be saved, so nothing was written"));
      expect(dataOf(nb, 'ba')['text'], 'old', reason: 'the editor is untouched');
    });

    test('a hung save: a queued AI write finds its box once the cut frees the chain, and another AI call answers on the new chain', () async {
      final store = FailStore(pages);
      final nb = make(store: store, recovery: Directory('${root.path}/rec'));
      await nb.load();
      final c = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      final a = await nb.createPage(); // a is open; c is closed
      await nb.addStandaloneFolder(folder.path);
      nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
      store
        ..stall = Completer<void>()
        ..stallId = a;
      unawaited(nb.flush()); // the save of a hangs
      await until(() => store.attempts > 0, what: 'the save to start');
      final first = nb.handleAiLink(req('ba', code, content: 'one')); // queued behind it
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await nb.createPage(folderPath: folder.path); // leaving a cuts the hung save
      // An AI link call that reads a page runs on the new chain (the AI writes
      // themselves queue one after another, so the hung one holds the next).
      final saved = await nb.aiSavedPage(a).timeout(const Duration(seconds: 3));
      expect(saved, isNotNull);
      final second = nb.handleAiLink(req('ba', code, content: 'two'));
      store.stall!.complete();
      expect((await first).ok, isTrue);
      await until(() => !nb.isBusy(c), what: 'the page to be free');
      final r2 = await second;
      expect(r2.ok, isTrue, reason: 'free again: ${r2 is AiLinkError ? '${r2.code} ${r2.message}' : ''}');
    });

    test('a write queued behind a hung save of the open page, whose chain is then cut, still lands when the save is released', () async {
      final store = FailStore(pages);
      final nb = make(store: store, recovery: Directory('${root.path}/rec'), leaveLimit: const Duration(milliseconds: 200));
      await nb.load();
      final c = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await service.setAskBeforeWrite('ba', true);
      final a = await nb.createPage(); // a is open; c is closed
      await nb.addStandaloneFolder(folder.path);
      final allow = Completer<bool>();
      answer = (r) => r.perWrite ? allow.future : Future.value(true);
      final write = nb.handleAiLink(req('ba', code, content: 'new', mode: AiLinkMode.append));
      await until(() => asked.any((r) => r.perWrite), what: 'the per-write question');
      // The open page's save hangs, then the user allows: the write queues behind it.
      nb.current!.createBoxAt(const Bounds(60, 60, 0, 0));
      store
        ..stall = Completer<void>()
        ..stallId = a;
      unawaited(nb.flush());
      await until(() => store.attempts > 0, what: 'the save to start');
      allow.complete(true);
      await until(() => nb.unsavedDescription?.contains('AI write to page') ?? false, what: 'the write to queue behind the save');
      // Leaving the page gives up on the hung save (its limit is short): the
      // write's job is on the old chain, its page held for it.
      await nb.createPage(folderPath: folder.path);
      await until(() => nb.isBusy(c), what: 'the closed page held for its own queued job');
      store.stall!.complete();
      final r = await write.timeout(const Duration(seconds: 10));
      expect(r.ok, isTrue, reason: 'the write queued before the cut waits on its own queue: ${r is AiLinkError ? '${r.code} ${r.message}' : ''}');
      expect(File('${pages.path}/$c.canvas').readAsStringSync(), contains('new'), reason: 'the append is in the page file');
    });

    test('a closed page is called kept only if recovery holds the change', () async {
      final rec = Directory('${root.path}/rec');
      File(rec.path).writeAsStringSync('in the way'); // recovery can not write
      final store = _VanishingStore(pages);
      final nb = make(store: store, recovery: rec);
      await nb.load();
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage();
      store.vanishOnLoad = store.loads + 5;

      final r = await nb.handleAiLink(req('ba', code, content: 'new'));
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, isNot(contains("don't retry an append")));
      expect(r.message, contains('could not be saved or kept'));
    });

    test('R-1: the file replaced at the replace itself is merged, not overwritten', () async {
      final store = _SyncingStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage(); // a is closed now
      final file = File('${pages.path}/$a.canvas');
      // After the last reread and the rules, right before the file is replaced.
      store.beforeWrite = () {
        final disk = readPage(file.readAsStringSync());
        file.writeAsStringSync(writePage(disk.insertNode(box('bx', text: 'sync'))));
      };

      final r = await nb.handleAiLink(req('ba', code, content: 'ai'));

      expect(r.ok, isTrue);
      final saved = readPage(file.readAsStringSync());
      String text(String id) => ((saved.node(id)! as BoxRecord).data!.decode()! as Map)['text']! as String;
      expect(text('ba'), 'ai');
      expect(text('bx'), 'sync');
    });

    // Verification R-4: the write is not tried again in the same request; the
    // answer is the unsure one, and the AI's retry lands once.
    test('R-2: a closed page put back to its older version during the append\'s cleanup: unsure, nothing is lost, and the retry lands once', () async {
      final store = _SyncingStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      nb.current!.insertBox(box('bx', text: 'kept'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage(); // a is closed now
      final file = File('${pages.path}/$a.canvas');
      final older = file.readAsStringSync();
      store.beforeAsideDeleteOnce = (_) async => file.writeAsStringSync(older);
      String text(NotedPage p, String id) => ((p.node(id)! as BoxRecord).data!.decode()! as Map)['text']! as String;

      final r = await nb.handleAiLink(req('ba', code, content: ' tail', mode: AiLinkMode.append));

      expect(r, isA<AiLinkError>(), reason: '$r');
      expect((r as AiLinkError).message, aiPublicationUnsureText);
      final put = readPage(file.readAsStringSync());
      expect(text(put, 'ba'), 'old', reason: 'the older version is what the file holds');
      expect(text(put, 'bx'), 'kept');

      final again = await nb.handleAiLink(req('ba', code, content: ' tail', mode: AiLinkMode.append));
      expect(again.ok, isTrue, reason: again is AiLinkError ? again.message : '');
      final saved = readPage(file.readAsStringSync());
      expect(text(saved, 'ba'), 'old tail', reason: 'in the file, once');
      expect(text(saved, 'bx'), 'kept');
      expect(
        (jsonDecode(again.encode()) as Map)['revision'],
        boxContentRevision((saved.node('ba')! as BoxRecord).data!.decode()),
      );
    });

    // 0117, 0124: the code or the Writer permission withdrawn after the gate,
    // while the write waits inside the folder lock, is checked again right
    // before the replace.
    group('authority withdrawn while the write waits for the replace', () {
      Future<void> run(
        String name,
        AiLinkMode mode,
        Future<void> Function(String codeId) withdraw,
        AiLinkCode expected, {
        AiWriterPermission permission = AiWriterPermission.full,
      }) async {
        test(name, () async {
          final store = _SyncingStore(pages);
          final nb = make(store: store);
          await nb.load();
          final a = nb.currentId!;
          nb.current!.insertBox(box('ba', text: 'old'));
          await nb.flush();
          final code = await issue('ba');
          await service.setWriterPermission('ba', permission);
          await nb.createPage(); // a is closed now
          final file = File('${pages.path}/$a.canvas');
          final before = file.readAsBytesSync();
          var paused = false;
          store.pauseBeforeWrite = () async {
            paused = true;
            await withdraw(stored(code).id);
          };

          final r = await nb.handleAiLink(req('ba', code, content: 'ai', mode: mode));

          expect(paused, isTrue, reason: 'the write reached the wait');
          expect(r, isA<AiLinkError>());
          expect((r as AiLinkError).code, expected);
          expect(file.readAsBytesSync(), before);
          expect(Directory(pages.path).listSync().whereType<File>().where((f) => f.path.endsWith('.tmp')), isEmpty);
        });
      }

      run('a replace, the code revoked', AiLinkMode.replace, (id) => service.revoke(id), AiLinkCode.badCode);
      run('an append, the code revoked', AiLinkMode.append, (id) => service.revoke(id), AiLinkCode.badCode, permission: AiWriterPermission.append);
      run(
        'a replace, the permission cut to Append only',
        AiLinkMode.replace,
        (_) => service.setWriterPermission('ba', AiWriterPermission.append),
        AiLinkCode.notPermitted,
      );
      run(
        'a replace, the code expired',
        AiLinkMode.replace,
        (id) => service.setExpires(id, DateTime.now().subtract(const Duration(minutes: 1))),
        AiLinkCode.expired,
      );
    });

    group('a closed page whose file changes while the write is made', () {
      late ({Notebook nb, String a, String code}) t;
      late File file;

      setUp(() async {
        t = await withBox();
        await t.nb.createPage(); // t.a is closed now
        file = File('${pages.path}/${t.a}.canvas');
      });

      NotedPage disk() => readPage(file.readAsStringSync());

      // Runs [change] the first [times] times the write reaches [point].
      void inject(String point, void Function(int n) change, {int times = 1}) {
        var n = 0;
        t.nb.syncHook = (p, _) async {
          if (p == point && n < times) change(n++);
        };
      }

      String textOf(NotedPage p, String id) => ((p.node(id)! as BoxRecord).data!.decode()! as Map)['text']! as String;

      for (final point in ['closed-reread', 'closed-before-write']) {
        test('another box added at $point: both edits are saved', () async {
          inject(point, (_) => file.writeAsStringSync(writePage(disk().insertNode(box('bx', text: 'sync')))));
          final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
          expect(r.ok, isTrue);
          final saved = disk();
          expect(textOf(saved, 'ba'), 'ai');
          expect(textOf(saved, 'bx'), 'sync');
        });
      }

      // 0190, R-2: a closed page that is not downloaded is never read and never
      // taken for gone: the write is answered busy, and nothing is written.
      for (final point in ['closed-reread', 'closed-before-write']) {
        for (final stub in [true, false]) {
          test('the page evicted ${stub ? 'to a stub only' : 'but present'} at $point: busy, nothing is read or written, the download is asked for', () async {
            addTearDown(() {
              storedReadObserver = null;
              debugDatalessPaths = null;
            });
            final asked = <String>[];
            t.nb.askDownload = (p) async {
              asked.add(p);
              return null;
            };
            final before = file.readAsStringSync();
            final stubFile = File('${pages.path}/.${t.a}.canvas.icloud');
            final reads = <String>[];
            var evicted = false;
            t.nb.syncHook = (p, _) async {
              if (p != point || evicted) return;
              evicted = true;
              if (stub) {
                file.deleteSync();
                stubFile.writeAsStringSync(before); // the bytes are kept to show they are untouched
              } else {
                debugMarkDataless(file.path);
              }
              storedReadObserver = reads.add;
            };
            final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
            expect(evicted, isTrue);
            expect(r, isA<AiLinkError>());
            expect((r as AiLinkError).code, AiLinkCode.busy, reason: r.message);
            expect(r.message, contains('still downloading'));
            expect(reads, isEmpty, reason: 'nothing was read after the eviction');
            expect(asked, contains(isPath(file.path)));
            expect(stub ? stubFile.readAsStringSync() : file.readAsStringSync(), before, reason: 'nothing was written');
            expect(stub ? file.existsSync() : true, stub ? isFalse : isTrue);
            // Back again: the next write goes through.
            if (stub) {
              stubFile.deleteSync();
              file.writeAsStringSync(before);
            } else {
              debugUnmarkDataless(file.path);
            }
            t.nb.syncHook = null;
            final again = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
            expect(again.ok, isTrue, reason: again is AiLinkError ? again.message : '');
          });
        }
      }

      test('the box becoming conflicted in between: refused, the other writer\'s file stays', () async {
        late String theirs;
        inject('closed-reread', (_) {
          BoxRecord version(String text, String rev) => BoxRecord.create(
            id: 'ba',
            typeId: 'test.ai',
            dataVersion: 1,
            bounds: const Bounds(40, 40, 200, 80),
            data: RawJson.encode({'by': null, 'text': text}),
            snapshotText: text,
            rev: rev,
          );
          theirs = writePage(
            disk().replaceNode(
              version('theirs', 'r-theirs').withConflict(
                BoxConflict.other(node: version('elsewhere', 'r-other').toRaw(), at: 5),
              ),
            ),
          );
          file.writeAsStringSync(theirs);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.conflict);
        expect(file.readAsStringSync(), theirs);
      });

      // Discovery 2026-12-22, RV-1.
      test('a merge that would drop a recorded version of the file: refused, the other writer\'s file stays', () async {
        late String theirs;
        inject('closed-reread', (_) {
          theirs = writePage(disk().replaceNode(withRawRecords(disk().node('ba')! as BoxRecord, '[$newerRecord]')));
          file.writeAsStringSync(theirs);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, contains('recorded version'));
        expect(file.readAsStringSync(), theirs);
      });

      test('the file becoming unreadable in between: refused, the file is untouched', () async {
        inject('closed-reread', (_) => file.writeAsStringSync('{ not json'));
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, contains("can't be read"));
        expect(file.readAsStringSync(), '{ not json');
      });

      test('a newer format appearing just before the write: refused, the file is untouched', () async {
        late String newer;
        inject('closed-before-write', (_) {
          newer = writePage(disk()).replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99');
          file.writeAsStringSync(newer);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(file.readAsStringSync(), newer);
      });

      test('a file that keeps changing is refused after a few rounds, and nothing is lost', () async {
        var last = '';
        inject('closed-before-write', (n) {
          last = writePage(disk().insertNode(box('bx$n', text: 'sync')));
          file.writeAsStringSync(last);
        }, times: 100);
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.busy);
        expect(r.message, contains('keeps changing'));
        expect(file.readAsStringSync(), last);
        expect(textOf(disk(), 'ba'), 'old');
      });

      // Runs [change] once when the write reaches [point] (it may await).
      void injectAsync(String point, Future<void> Function() change) {
        var done = false;
        t.nb.syncHook = (p, _) async {
          if (p == point && !done) {
            done = true;
            await change();
          }
        };
      }

      test('the code revoked just before the write, the file unchanged: refused, nothing written', () async {
        injectAsync('closed-before-write', () => service.revoke(stored(t.code).id));
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect(r.ok, isFalse);
        expect(textOf(disk(), 'ba'), 'old');
      });

      test('the Writer permission lowered just before the write, the file unchanged: refused', () async {
        injectAsync(
          'closed-before-write',
          () => service.setWriterPermission('ba', AiWriterPermission.append),
        );
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.notPermitted);
        expect(textOf(disk(), 'ba'), 'old');
      });

      test('the page deleted while the write waits: refused, the file is not recreated', () async {
        injectAsync('closed-reread', () async {
          await t.nb.delete(t.a);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.noBox);
        expect(file.existsSync(), isFalse);
      });

      test('the page deleted just before the write: refused, the file is not recreated', () async {
        injectAsync('closed-before-write', () async {
          await t.nb.delete(t.a);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.noBox);
        expect(file.existsSync(), isFalse);
      });

      test('the box type disallowed by the other writer: refused, their file stays', () async {
        late String theirs;
        inject('closed-reread', (_) {
          theirs = writePage(disk().withMeta(disk().meta.withBoxType('test.ai', false)));
          file.writeAsStringSync(theirs);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.notWritable);
        expect(file.readAsStringSync(), theirs);
      });

      // Run 2026-11-14-02, task 3: a box of a type the page disallows is never
      // decoded, so the gate checks the type before it resolves the box.
      test('the type disallowed and the box appended to by the other writer at the reread: refused, never decoded', () async {
        late String theirs;
        inject('closed-reread', (_) {
          final d = disk();
          final b = d.node('ba')! as BoxRecord;
          final next = b.withContent(
            data: RawJson.encode({'by': null, 'text': 'old theirs'}),
            dataVersion: 1,
            snapshotText: 'old theirs',
            newRev: 'r-theirs',
          );
          theirs = writePage(d.replaceNode(next).withMeta(d.meta.withBoxType('test.ai', false)));
          file.writeAsStringSync(theirs);
          _Codec.decodes = 0;
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.notWritable);
        expect(file.readAsStringSync(), theirs);
        expect(_Codec.decodes, 0, reason: 'the merge and the gate leave the box alone');
      });

      test('a page that already disallows the type when read: refused with no decode at all', () async {
        await t.nb.setBoxType(t.a, 'test.ai', false);
        final before = file.readAsStringSync();
        _Codec.decodes = 0;
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.notWritable);
        expect(file.readAsStringSync(), before);
        expect(_Codec.decodes, 0);
      });

      test('a file holding another page id: refused, the file is untouched', () async {
        late String other;
        inject('closed-reread', (_) {
          other = file.readAsStringSync().replaceAll(RegExp('"pageId"\\s*:\\s*"${t.a}"'), '"pageId":"other"');
          file.writeAsStringSync(other);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, allOf(contains("can't be read"), contains('a different page')));
        expect(file.readAsStringSync(), other);
      });

      test('a newer format appearing at the reread: refused, the file is untouched', () async {
        late String newer;
        inject('closed-reread', (_) {
          newer = writePage(disk()).replaceFirst(RegExp(r'"format"\s*:\s*1'), '"format":99');
          file.writeAsStringSync(newer);
        });
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(file.readAsStringSync(), newer);
      });

      test('the folder vanishing at the reread still goes to recovery', () async {
        final rec = Directory('${root.path}/rec');
        final nb = make(recovery: rec);
        await nb.load();
        nb.current!.insertBox(box('bb', text: 'old'));
        await nb.flush();
        final code = await issue('bb');
        await nb.createPage();
        nb.syncHook = (p, _) async {
          if (p == 'closed-reread' && pages.existsSync()) pages.deleteSync(recursive: true);
        };
        final r = await nb.handleAiLink(req('bb', code, content: 'new'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, contains("don't retry an append"));
        expect(rec.existsSync() && rec.listSync().isNotEmpty, isTrue, reason: 'kept for recovery');
      });

      test('the folder vanishing at the reread: the entry holds the loaded page as its base', () async {
        final rec = Directory('${root.path}/rec');
        final nb = make(recovery: rec);
        await nb.load();
        nb.current!.insertBox(box('bb', text: 'old'));
        await nb.flush();
        final code = await issue('bb');
        final a = nb.currentId!;
        final before = File('${pages.path}/$a.canvas').readAsStringSync();
        await nb.createPage();
        nb.syncHook = (p, _) async {
          if (p == 'closed-reread' && pages.existsSync()) pages.deleteSync(recursive: true);
        };
        await nb.handleAiLink(req('bb', code, content: 'new'));
        final entry = (await nb.pendingRecovery()).entries.single;
        expect(entry.pageId, a);
        expect(entry.baseText, before);
      });

      test('the page forgotten with its vanishing folder at the reread: recovery, not noBox', () async {
        final rec = Directory('${root.path}/rec');
        final nb = make(recovery: rec);
        await nb.load();
        nb.current!.insertBox(box('bb', text: 'old'));
        await nb.flush();
        final code = await issue('bb');
        final a = nb.currentId!;
        await nb.createPage();
        nb.syncHook = (p, _) async {
          if (p == 'closed-reread' && pages.existsSync()) {
            pages.deleteSync(recursive: true);
            nb.debugRelocate(a, null); // what _folderGone does to the page
          }
        };
        final r = await nb.handleAiLink(req('bb', code, content: 'new'));
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect((await nb.pendingRecovery()).entries.single.pageId, a);
      });

      // Area 3, R-3: an empty folder there again is no place to make the page anew.
      for (final point in ['closed-reread', 'closed-before-write']) {
        test('the folder vanishing at $point, an empty one there again once the write was decided: recovery only, the page is not recreated', () async {
          addTearDown(() => _Codec.onDecode = null);
          final rec = Directory('${root.path}/rec');
          final nb = make(recovery: rec);
          await nb.load();
          nb.current!.insertBox(box('bb', text: 'old'));
          await nb.flush();
          final code = await issue('bb');
          final a = nb.currentId!;
          await nb.createPage();
          var restored = false;
          nb.syncHook = (p, _) async {
            if (p == point && !restored && pages.existsSync()) pages.deleteSync(recursive: true);
            // The rules are run on the box between the last look at the folder and
            // the write: the first decode after the last reread.
            if (p == 'closed-before-write' && !pages.existsSync()) {
              _Codec.onDecode = () {
                _Codec.onDecode = null;
                pages.createSync();
                restored = true;
              };
            }
          };
          final r = await nb.handleAiLink(req('bb', code, content: 'new'));
          nb.syncHook = null;
          expect(restored, isTrue);
          expect((r as AiLinkError).code, AiLinkCode.saveFailed);
          expect(r.message, aiKeptText);
          expect(File('${pages.path}/$a.canvas').existsSync(), isFalse, reason: 'not recreated');
          expect((await nb.pendingRecovery()).entries.single.pageId, a);
        });
      }

      test('the folder vanishing at the reread and there again without the page: refused as noBox', () async {
        final nb = make(recovery: Directory('${root.path}/rec'));
        await nb.load();
        nb.current!.insertBox(box('bb', text: 'old'));
        await nb.flush();
        final code = await issue('bb');
        final a = nb.currentId!;
        await nb.createPage();
        nb.syncHook = (p, _) async {
          if (p == 'closed-reread' && pages.existsSync()) pages.deleteSync(recursive: true);
          if (p == 'closed-before-write' && !pages.existsSync()) pages.createSync();
        };
        final r = await nb.handleAiLink(req('bb', code, content: 'new'));
        nb.syncHook = null;
        expect((r as AiLinkError).code, AiLinkCode.noBox);
        expect(File('${pages.path}/$a.canvas').existsSync(), isFalse);
      });

      test('the page moved while the write waits: refused as noBox, the old file untouched', () async {
        final other = await Directory('${root.path}/Other').create();
        late String before;
        t.nb.syncHook = (p, _) async {
          if (p == 'closed-before-write') {
            before = file.readAsStringSync();
            t.nb.debugRelocate(t.a, other.path);
          }
        };
        final r = await t.nb.handleAiLink(req('ba', t.code, content: 'ai'));
        expect((r as AiLinkError).code, AiLinkCode.noBox);
        expect(file.readAsStringSync(), before);
        expect(textOf(disk(), 'ba'), 'old');
      });
    });

    test('one page failing to save does not fail a write to another', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final b = await nb.createPage();
      nb.current!.insertBox(box('bb', text: 'old'));
      await nb.flush();
      final codeA = await issue('ba');
      final codeB = await issue('bb');
      await userDelete(File('${pages.path}/$b.canvas'));
      Directory('${pages.path}/$b.canvas').createSync();
      expect(await codeOf(nb, req('bb', codeB)), AiLinkCode.saveFailed);
      await nb.open(a);
      expect((await nb.handleAiLink(req('ba', codeA, content: 'fine'))).ok, isTrue);
    });
  });

  group('rejected', () {
    test('a malformed, wrong or unknown code', () async {
      final t = await withBox();
      final good = parseAiToken(t.code)!;
      final wrongKey = 'noted_${good.id}_${'A' * 43}';
      final unknownId = 'noted_${'0' * 16}_${good.key}';
      for (final bad in ['', 'garbage', 'noted_', wrongKey, unknownId, '${t.code}-x']) {
        expect(await codeOf(t.nb, req('ba', bad)), AiLinkCode.badCode, reason: bad);
      }
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      expect(asked, isEmpty, reason: 'nobody is asked about a bad code');
    });

    test('the code is checked before the box is looked up', () async {
      final t = await withBox();
      expect(await codeOf(t.nb, req('no-such-box', 'garbage')), AiLinkCode.badCode);
      final code = await issue('no-such-box');
      expect(await codeOf(t.nb, req('no-such-box', code)), AiLinkCode.noBox);
    });

    test('a revoked code fails at once', () async {
      final t = await withBox();
      expect((await t.nb.handleAiLink(req('ba', t.code, content: 'one'))).ok, isTrue);
      await service.revoke(stored(t.code).id);
      expect(await codeOf(t.nb, req('ba', t.code, content: 'two')), AiLinkCode.badCode);
      expect(dataOf(t.nb, 'ba')['text'], 'one');
    });

    test('an old Writer code stops working when a new one is issued', () async {
      final t = await withBox();
      final next = await issue('ba');
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.badCode);
      expect((await t.nb.handleAiLink(req('ba', next))).ok, isTrue);
    });

    test('an expired code', () async {
      final t = await withBox();
      await service.setExpires(stored(t.code).id, DateTime.now().subtract(const Duration(minutes: 1)));
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.expired);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      await service.setExpires(stored(t.code).id, DateTime.now().add(const Duration(hours: 1)));
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);
    });

    test('a Reader code, a page code or a code of a role this build does not know cannot write', () async {
      final t = await withBox();
      final reader = await issue('ba', role: AiCodeRole.reader);
      expect(await codeOf(t.nb, req('ba', reader)), AiLinkCode.wrongRole);
      final pageCode = await service.issue(AiCodeTarget.page(t.a), role: AiCodeRole.reader, label: 'Page');
      expect(await codeOf(t.nb, req('ba', pageCode)), AiLinkCode.wrongRole);
      final future = newAiToken();
      service.store.update(
        (d) => d.put(
          AiCode(
            id: future.id,
            target: const AiCodeTarget.box('ba'),
            roleName: 'organize',
            label: 'Newer',
            hash: future.hash,
            created: DateTime.now().toUtc(),
          ),
        ),
      );
      expect(await codeOf(t.nb, req('ba', future.token)), AiLinkCode.wrongRole);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      expect(asked, isEmpty, reason: 'refused before anyone is asked');
    });

    test('a box that is not the code\'s own gives the answer of a box that is not there', () async {
      final t = await withBox();
      t.nb.current!.insertBox(box('bother', text: 'theirs'));
      expect(await codeOf(t.nb, req('bother', t.code)), AiLinkCode.noBox);
      expect(await codeOf(t.nb, req('nope', t.code)), AiLinkCode.noBox);
      expect(dataOf(t.nb, 'bother')['text'], 'theirs');
      expect(asked, isEmpty);
    });

    test('a code for a box that does not exist', () async {
      final t = await withBox();
      final code = await issue('nope');
      expect(await codeOf(t.nb, req('nope', code)), AiLinkCode.noBox);
    });

    test('a conflicted box', () async {
      final t = await withBox();
      final other = box('bc', text: 'theirs');
      t.nb.current!.insertBox(
        box('bc', text: 'mine').withConflict(BoxConflict.other(node: other.toRaw(), at: 5)),
      );
      final code = await issue('bc');
      expect(await codeOf(t.nb, req('bc', code)), AiLinkCode.conflict);
      expect(dataOf(t.nb, 'bc')['text'], 'mine');
    });

    test('a box with a recorded version this build can not read, on the open and a closed page (area 2 R-6)', () async {
      final t = await withBox();
      t.nb.current!.insertBox(withRawRecords(box('bc', text: 'mine'), '[$newerRecord]'));
      await t.nb.flush();
      final file = File('${pages.path}/${t.nb.currentId}.canvas');
      final before = file.readAsStringSync();
      expect(before, contains(newerRecord));
      final code = await issue('bc');
      for (final closed in [false, true]) {
        if (closed) {
          await t.nb.createPage();
          await t.nb.flush();
        }
        for (final mode in [AiLinkMode.append, AiLinkMode.replaceAi, AiLinkMode.replace]) {
          expect(await codeOf(t.nb, req('bc', code, mode: mode)), isNot(AiLinkCode.saveFailed));
        }
        final r = await t.nb.handleAiLink(req('bc', code, mode: AiLinkMode.append)) as AiLinkError;
        expect(r.code, AiLinkCode.conflict, reason: 'closed: $closed');
        // U-1 of 2026-12-23: there is no conflict to settle.
        expect(r.message, "The box holds another version that can't be read here, so it cannot be written to. Nothing was changed.", reason: 'closed: $closed');
      }
      await t.nb.flush();
      expect(file.readAsStringSync(), before);
    });

    test('a box type that takes no AI writes', () async {
      final t = await withBox();
      t.nb.current!.insertBox(box('bn', type: 'test.noai'));
      expect(await codeOf(t.nb, req('bn', await issue('bn'))), AiLinkCode.notWritable);
    });

    test('a box whose module is switched off, or not installed', () async {
      final t = await withBox();
      modules.codecs.setEnabled('test.ai', false);
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.notWritable);
      modules.codecs.setEnabled('test.ai', true);
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);

      final foreign = BoxRecord.create(
        id: 'bf',
        typeId: 'other.thing',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 10, 10),
        data: RawJson.encode({'by': null}),
        snapshotText: 'x',
        rev: 'r',
      );
      t.nb.current!.insertBox(foreign);
      expect(await codeOf(t.nb, req('bf', await issue('bf'))), AiLinkCode.notWritable);
    });

    test('a box type the page does not allow, here or by a parent or the binder', () async {
      final t = await withBox();
      final c = t.nb.current!;
      c.updateMeta(c.page.meta.withBoxType('test.ai', false));
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.notWritable);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
      c.updateMeta(c.page.meta.withBoxType('test.ai', null));
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);

      // Disallowed by the parent page: the subpage's box can't be written.
      final sub = await t.nb.createPage(parentId: t.a);
      t.nb.current!.insertBox(box('bs'));
      final code = await issue('bs');
      await t.nb.open(t.a);
      t.nb.current!.updateMeta(t.nb.current!.page.meta.withBoxType('test.ai', false));
      expect(t.nb.tree[sub], isNotNull);
      expect(await codeOf(t.nb, req('bs', code)), AiLinkCode.notWritable);
    });

    Future<({Notebook nb, String page, String binderId})> lockedBinder() async {
      final first = make();
      await first.load();
      final s = await first.addBinder(folder.path);
      final p = await first.createPage(binderPath: s.path);
      first.current!.insertBox(box('bl', text: 'old'));
      await first.flush();
      final binderId = s.binder!.id;
      first.dispose();
      opened.clear();
      File('${folder.path}/$binderFileName').writeAsStringSync('{ not json');
      final nb = make();
      await nb.load();
      expect(nb.isReadOnlyPage(p), isTrue);
      return (nb: nb, page: p, binderId: binderId);
    }

    test('a page of a binder that can not be read, closed or open', () async {
      final t = await lockedBinder();
      final code = await issue('bl');
      expect(t.nb.currentId, isNot(t.page));
      expect(await codeOf(t.nb, req('bl', code)), AiLinkCode.locked);
      await t.nb.open(t.page);
      expect(await codeOf(t.nb, req('bl', code)), AiLinkCode.locked);
      expect(dataOf(t.nb, 'bl')['text'], 'old');
    });

    test('a read-only open page', () async {
      final t = await withBox();
      t.nb.current!.readOnly = true;
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.locked);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
    });

    test('a box in a locked binder is still readable by its box code', () async {
      final t = await lockedBinder();
      final code = await issue('bl', role: AiCodeRole.reader);
      final r = await t.nb.handleAiLink(
        AiLinkAccess(code: code, session: 's1', app: 'A', action: AiLinkAction.readBox, target: 'bl'),
      );
      expect((r as AiLinkGranted).grant, isA<AiLinkBoxGrant>());
      expect((r.grant as AiLinkBoxGrant).page, t.page);
    });

    test('a page code in a locked binder reaches no page', () async {
      final t = await lockedBinder();
      final code = await service.issue(AiCodeTarget.page(t.page), role: AiCodeRole.reader, label: 'P');
      final r = await t.nb.handleAiLink(
        AiLinkAccess(code: code, session: 's1', app: 'A', action: AiLinkAction.listPages),
      );
      expect(((r as AiLinkGranted).grant as AiLinkPagesGrant).pages, isEmpty);
    });
  });

  group('access', () {
    Future<AiLinkResponse> access(
      Notebook nb,
      String code,
      AiLinkAction action, {
      String? target,
    }) => nb.handleAiLink(AiLinkAccess(code: code, session: 's1', app: 'A', action: action, target: target));

    List<String> granted(AiLinkResponse r) => ((r as AiLinkGranted).grant as AiLinkPagesGrant).pages.toList()..sort();

    test('a box code grants its own box, whatever the page access, with the page', () async {
      final t = await withBox();
      for (final role in [AiCodeRole.reader, AiCodeRole.writer]) {
        final code = await issue('ba', role: role);
        final r = await access(t.nb, code, AiLinkAction.readBox, target: 'ba');
        expect((r as AiLinkGranted).grant.toJson(), {'kind': 'box', 'box': 'ba', 'page': t.a});
      }
      // Also when the page is closed.
      await t.nb.createPage();
      final code = await issue('ba', role: AiCodeRole.reader);
      final r = await access(t.nb, code, AiLinkAction.readBox, target: 'ba');
      expect((r as AiLinkGranted).grant.toJson(), {'kind': 'box', 'box': 'ba', 'page': t.a});
    });

    test('a box code reaches nothing but its box: other boxes, pages, lists and search are refused', () async {
      final t = await withBox();
      t.nb.current!.insertBox(box('other'));
      final code = await issue('ba', role: AiCodeRole.reader);
      expect(await codeOf(t.nb, AiLinkAccess(code: code, session: 's1', action: AiLinkAction.readBox, target: 'other')), AiLinkCode.noBox);
      for (final action in [AiLinkAction.readPage, AiLinkAction.listPages, AiLinkAction.search]) {
        expect(await codeOf(t.nb, AiLinkAccess(code: code, session: 's1', action: action, target: 'x')), AiLinkCode.wrongRole, reason: action.wire);
      }
    });

    test('a box code for a box that is gone', () async {
      final t = await withBox();
      final code = await issue('gone', role: AiCodeRole.reader);
      expect(await codeOf(t.nb, AiLinkAccess(code: code, session: 's1', action: AiLinkAction.readBox, target: 'gone')), AiLinkCode.noBox);
    });

    test('a page code covers its page and subpages, minus Guarded and tightened ones', () async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      final sub = await nb.createPage(parentId: a);
      final subsub = await nb.createPage(parentId: sub);
      final sub2 = await nb.createPage(parentId: a);
      final elsewhere = await nb.createPage();
      await nb.setAiAccess(elsewhere, AiAccess.open);
      await nb.setAiAccess(a, AiAccess.open);
      await nb.setAiAccess(sub, AiAccess.privileged);
      await nb.setAiAccess(sub2, AiAccess.guarded);
      final code = await service.issue(AiCodeTarget.page(a), role: AiCodeRole.reader, label: 'Pages');

      final r = await access(nb, code, AiLinkAction.listPages);
      expect(granted(r), ([a, sub, subsub]..sort()), reason: 'Open and Privileged, not the Guarded subpage, not other pages');

      // Tightening the page itself takes the whole subtree out.
      await nb.setAiAccess(a, AiAccess.guarded);
      expect(granted(await access(nb, code, AiLinkAction.readPage, target: sub)), isEmpty);
      await nb.setAiAccess(a, AiAccess.privileged);
      await nb.setAiAccess(sub, AiAccess.guarded);
      expect(granted(await access(nb, code, AiLinkAction.search, target: 'q')), [a]);
    });

    test('a page code for a page that does not exist grants nothing', () async {
      final t = await withBox();
      final code = await service.issue(AiCodeTarget.page('nope'), role: AiCodeRole.reader, label: 'P');
      expect(granted(await access(t.nb, code, AiLinkAction.listPages)), isEmpty);
    });

    test('a binder code covers its pages, minus Guarded ones; a standalone page is out', () async {
      final nb = make();
      await nb.load();
      final standalone = nb.currentId!;
      final s = await nb.addBinder(folder.path);
      final p1 = await nb.createPage(binderPath: s.path);
      final p2 = await nb.createPage(binderPath: s.path);
      final p2sub = await nb.createPage(parentId: p2);
      await nb.setAiAccess(standalone, AiAccess.open);
      await nb.setBinderAiAccess(s.path, AiAccess.privileged);
      final code = await service.issue(AiCodeTarget.binder(s.binder!.id), role: AiCodeRole.reader, label: 'Binder');

      expect(granted(await access(nb, code, AiLinkAction.listPages)), ([p1, p2, p2sub]..sort()));
      await nb.setAiAccess(p2, AiAccess.guarded);
      expect(granted(await access(nb, code, AiLinkAction.listPages)), [p1]);
      await nb.setBinderAiAccess(s.path, AiAccess.guarded);
      expect(granted(await access(nb, code, AiLinkAction.listPages)), isEmpty, reason: 'Guarded binder');
      await nb.setBinderAiAccess(s.path, AiAccess.open);
      expect(granted(await access(nb, code, AiLinkAction.listPages)), [p1], reason: 'Open pages are included');
    });

    test('a binder that can not be read grants nothing', () async {
      final first = make();
      await first.load();
      final s = await first.addBinder(folder.path);
      await first.createPage(binderPath: s.path);
      await first.setBinderAiAccess(s.path, AiAccess.privileged);
      final binderId = s.binder!.id;
      await first.flush();
      first.dispose();
      opened.clear();
      File('${folder.path}/$binderFileName').writeAsStringSync('{ not json');
      final nb = make();
      await nb.load();
      final code = await service.issue(AiCodeTarget.binder(binderId), role: AiCodeRole.reader, label: 'Binder');
      expect(granted(await access(nb, code, AiLinkAction.listPages)), isEmpty);
    });

    test('an access is logged and asks the session once', () async {
      final t = await withBox();
      final code = await service.issue(AiCodeTarget.page(t.a), role: AiCodeRole.reader, label: 'Pages');
      await access(t.nb, code, AiLinkAction.listPages);
      await access(t.nb, code, AiLinkAction.search, target: 'budget');
      expect(asked.single.message, 'An app that says it is "A" wants to read the page and its subpages (code "Pages"). Allow?');
      final entries = service.activityFor(AiCodeTargetKind.page, t.a);
      expect(entries.map((e) => (e.op, e.result)), [('list_pages', 'ok'), ('search', 'ok')]);
    });

    test('describe_code answers what the code is, with no title', () async {
      final t = await withBox();
      final box = await t.nb.handleAiLink(AiLinkDescribeCode(code: t.code, session: 's1', app: 'A'));
      expect(box.encode(), jsonEncode({'ok': true, 'kind': 'box', 'id': 'ba', 'role': 'writer', 'expires': null}));
      final s = await t.nb.addBinder(folder.path);
      final binderCode = await service.issue(
        AiCodeTarget.binder(s.binder!.id),
        role: AiCodeRole.reader,
        label: 'B',
        expires: DateTime.utc(2099, 1, 2),
      );
      final r = await t.nb.handleAiLink(AiLinkDescribeCode(code: binderCode, session: 's1'));
      expect(r, isA<AiLinkDescribed>());
      expect((r as AiLinkDescribed).kind, 'binder');
      expect(r.id, s.binder!.id);
      expect(r.role, 'reader');
      expect(r.expires, '2099-01-02T00:00:00.000Z');
      expect(r.encode(), isNot(contains(s.path)));
    });

    test('a code of a role this build does not know, on a page, grants nothing', () async {
      final t = await withBox();
      final future = newAiToken();
      service.store.update(
        (d) => d.put(
          AiCode(
            id: future.id,
            target: AiCodeTarget.page(t.a),
            roleName: 'organize',
            label: 'Newer',
            hash: future.hash,
            created: DateTime.now().toUtc(),
          ),
        ),
      );
      expect(await codeOf(t.nb, AiLinkAccess(code: future.token, session: 's1', action: AiLinkAction.listPages)), AiLinkCode.wrongRole);
    });
  });

  group('the service', () {
    test('lists and revokes a box\'s connections, and one new Writer replaces the old', () async {
      final t = await withBox();
      final reader = await issue('ba', role: AiCodeRole.reader, label: 'Reader');
      expect(service.connections('ba').map((c) => c.label), ['Work chat', 'Reader']);
      final writer2 = await issue('ba', label: 'Second');
      // The old Writer stays in the list, marked revoked.
      expect(service.connections('ba').map((c) => (c.label, c.isRevoked)), [
        ('Work chat', true),
        ('Reader', false),
        ('Second', false),
      ]);
      expect(service.connections('other'), isEmpty);
      await service.revoke(stored(reader).id);
      expect(service.connections('ba').map((c) => (c.label, c.isRevoked)), [
        ('Work chat', true),
        ('Reader', true),
        ('Second', false),
      ]);
      expect(parseAiToken(writer2), isNotNull);
      expect(t.code, isNot(writer2));
    });

    test('connect records the page the box is on', () async {
      final nb = make();
      await nb.load();
      nb.current!.insertBox(box('ba'));
      final s = AiAccessService(dataFolder: Directory('${root.path}/data2'), pageOfBox: nb.aiPageOfBox);
      addTearDown(s.dispose);
      await s.connect('ba', role: AiCodeRole.writer, label: 'x');
      expect(s.connections('ba').single.target.page, nb.currentId);
    });

    test('settings: ask before write, activity, an unreadable file as a problem', () async {
      var told = 0;
      service.addListener(() => told++);
      expect(service.askBeforeWrite('ba'), isFalse);
      await service.setAskBeforeWrite('ba', true);
      expect(service.askBeforeWrite('ba'), isTrue);
      expect(told, 1);
      expect(service.problem, isNull);
      service.store.file.writeAsStringSync('{ damaged');
      expect(service.problem, isNotNull);
      expect(service.connections('ba'), isEmpty);
      await expectLater(issue('ba'), throwsA(isA<AiAccessException>()));
      expect(service.store.file.readAsStringSync(), '{ damaged');
    });

    test('a page or binder: issue, list, sessions, activity, rename, revoke', () async {
      final code = await service.issue(AiCodeTarget.page('p1'), role: AiCodeRole.reader, label: 'Notes chat');
      final listed = service.codesFor(AiCodeTargetKind.page, 'p1').single;
      expect(listed.label, 'Notes chat');
      expect(service.codesFor(AiCodeTargetKind.binder, 'p1'), isEmpty);
      await service.rename(listed.id, 'Renamed');
      expect(service.codesFor(AiCodeTargetKind.page, 'p1').single.label, 'Renamed');
      service.store.addSession(listed.id, AiCodeSession(id: 's', app: 'App', approved: DateTime.now().toUtc()));
      expect(service.codesFor(AiCodeTargetKind.page, 'p1').single.sessions, hasLength(1));
      await service.revokeSession(listed.id, 's');
      expect(service.codesFor(AiCodeTargetKind.page, 'p1').single.sessions, isEmpty);
      expect(service.activityFor(AiCodeTargetKind.page, 'p1'), isEmpty);
      await service.revoke(listed.id);
      expect(service.codesFor(AiCodeTargetKind.page, 'p1').single.isRevoked, isTrue);
      expect(parseAiToken(code), isNotNull);
      await expectLater(
        service.issue(AiCodeTarget.page('p1'), role: AiCodeRole.writer, label: 'x'),
        throwsA(isA<AiAccessException>()),
        reason: 'a Writer is for a box',
      );
    });

    test('notices a change another instance made to the files', () async {
      final polled = AiAccessService(dataFolder: Directory('${root.path}/data3'), pollInterval: const Duration(milliseconds: 50));
      addTearDown(polled.dispose);
      var told = 0;
      polled.addListener(() => told++);
      final other = AiAccessService(dataFolder: Directory('${root.path}/data3'));
      addTearDown(other.dispose);
      await other.issue(AiCodeTarget.box('b'), role: AiCodeRole.reader, label: 'x');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(told, greaterThan(0));
      expect(polled.connections('b'), hasLength(1));
    });
  });

  group('Writer permission', () {
    test('append allows only append; edit adds replace_ai; full adds replace', () async {
      final t = await withBox();
      await service.setWriterPermission('ba', AiWriterPermission.append);
      await t.nb.handleAiLink(req('ba', t.code, mode: AiLinkMode.append)); // approves
      final asks = asked.length;
      expect(await codeOf(t.nb, req('ba', t.code, mode: AiLinkMode.replaceAi)), AiLinkCode.notPermitted);
      expect(await codeOf(t.nb, req('ba', t.code, mode: AiLinkMode.replace)), AiLinkCode.notPermitted);
      expect(await codeOf(t.nb, req('ba', t.code, content: '', mode: AiLinkMode.replace)), AiLinkCode.notPermitted);
      expect(dataOf(t.nb, 'ba')['text'], 'oldhello');

      await service.setWriterPermission('ba', AiWriterPermission.edit);
      expect(await codeOf(t.nb, req('ba', t.code, mode: AiLinkMode.replaceAi)), isNull);
      expect(dataOf(t.nb, 'ba')['mode'], 'replaceAiText');
      expect(await codeOf(t.nb, req('ba', t.code, mode: AiLinkMode.replace)), AiLinkCode.notPermitted);

      await service.setWriterPermission('ba', AiWriterPermission.full);
      expect(await codeOf(t.nb, req('ba', t.code, content: 'new', mode: AiLinkMode.replace)), isNull);
      expect(dataOf(t.nb, 'ba')['text'], 'new');
      expect(await codeOf(t.nb, req('ba', t.code, content: '', mode: AiLinkMode.replace)), isNull);
      expect(dataOf(t.nb, 'ba')['text'], '');
      expect(asked, hasLength(asks), reason: 'no question for a write that is not permitted');
    });

    test('not_permitted is logged, says what to do, and is refused before anyone is asked', () async {
      final t = await withBox();
      await service.setWriterPermission('ba', AiWriterPermission.append);
      final r = await t.nb.handleAiLink(req('ba', t.code, mode: AiLinkMode.replace));
      expect((r as AiLinkError).code, AiLinkCode.notPermitted);
      expect(r.message, contains('Writer permission'));
      expect(asked, isEmpty);
      expect(service.activity('ba').single.result, 'not_permitted');
      expect(stored(t.code).approved, isNull);
    });

    test('a permission lowered while the question is open is respected', () async {
      final t = await withBox();
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      final pending = t.nb.handleAiLink(req('ba', t.code, mode: AiLinkMode.replace));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await service.setWriterPermission('ba', AiWriterPermission.append);
      gate.complete(true);
      expect(((await pending) as AiLinkError).code, AiLinkCode.notPermitted);
      expect(dataOf(t.nb, 'ba')['text'], 'old');
    });
  });

  group('approvals asked while Noted was closed', () {
    void log(
      String code, {
      String result = 'pending_approval',
      DateTime? at,
      String app = 'Claude Code',
      String box = 'ba',
    }) {
      final entry = AiMcpLogEntry(
        time: at ?? DateTime.now().toUtc().add(const Duration(seconds: 1)),
        code: code,
        target: AiCodeTarget.box(box),
        op: 'write_box',
        app: app,
        label: 'Work chat',
        result: result,
      );
      service.mcpLog.writeAsStringSync('${entry.encode()}\n', mode: FileMode.append);
    }

    Future<void> run(Notebook nb) => nb.askPendingAiApprovals();

    test('asks once about an unapproved code with a pending entry; Allow approves it', () async {
      final t = await withBox();
      log(stored(t.code).id);
      log(stored(t.code).id); // a second entry is not a second question
      await run(t.nb);
      expect(asked, hasLength(1));
      expect(asked.single.closedApp, isTrue);
      expect(
        asked.single.message,
        'An app that says it is "Claude Code" wants to read and write the AI box (code "Work chat"). It asked while Noted was closed. Allow?',
      );
      expect(stored(t.code).approved, isNotNull);
      // Approved: a request needs no further question.
      expect((await t.nb.handleAiLink(req('ba', t.code))).ok, isTrue);
      expect(asked, hasLength(1));
      await run(t.nb);
      expect(asked, hasLength(1));
    });

    test('Deny leaves the code unapproved and is not asked again in this run', () async {
      final t = await withBox();
      log(stored(t.code).id);
      answer = (_) async => false;
      await run(t.nb);
      await run(t.nb);
      expect(asked, hasLength(1));
      expect(stored(t.code).approved, isNull);
    });

    test('ignores other results, unknown, expired and approved codes and entries older than the code', () async {
      final t = await withBox();
      final id = stored(t.code).id;
      log(id, at: DateTime.now().toUtc().subtract(const Duration(days: 1)));
      log(id, result: 'ok');
      log(id, result: 'expired');
      log('0123456789abcdef');
      await run(t.nb);
      expect(asked, isEmpty);

      log(id);
      service.store.update((d) => d.put(d.code(id)!.withExpires(DateTime.now().subtract(const Duration(hours: 1)))));
      await run(t.nb);
      expect(asked, isEmpty, reason: 'expired');
      service.store.update((d) => d.put(d.code(id)!.withExpires(null)));

      service.store.approveCode(id);
      await run(t.nb);
      expect(asked, isEmpty, reason: 'approved');
    });

    test('a Deny is remembered on the code: the next launch does not ask again, a newer entry does', () async {
      final t = await withBox();
      final id = stored(t.code).id;
      log(id, at: DateTime.now().toUtc()); // the attempt, before the answer
      answer = (_) async => false;
      await run(t.nb);
      expect(AiAccessService.pendingAnswered(stored(t.code)), isNotNull);
      // The next launch: a new notebook on the same data.
      final next = make();
      await next.load();
      await run(next);
      expect(asked, hasLength(1), reason: 'the old entry was answered');
      log(id, at: DateTime.now().toUtc().add(const Duration(minutes: 5)));
      final later = make();
      await later.load();
      await run(later);
      expect(asked, hasLength(2), reason: 'a newer attempt is asked about');
      // The field is kept like the other fields of the record.
      expect(service.store.read().code(id)!.extra['pendingAnswered'], isA<String>());
    });

    test('a question nobody answers is not an answer: the next launch asks again', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 150));
      final t = await withBox();
      log(stored(t.code).id);
      answer = (_) => Completer<bool>().future;
      await run(t.nb);
      expect(AiAccessService.pendingAnswered(stored(t.code)), isNull);
      expect(service.log.entries().where((e) => e.op == AiActivityOp.approvalMissed).map((e) => e.extra['asked']), ['connect'], reason: 'a start-up question nobody answered is a miss too');
      await asked.single.expired;
      final next = make();
      await next.load();
      await run(next);
      expect(asked, hasLength(2));
    });

    test('a live request that joins a startup question waits only for its own deadline', () async {
      timings = const AiLinkTimings(approval: Duration(seconds: 5), deadline: Duration(milliseconds: 500));
      final t = await withBox();
      log(stored(t.code).id);
      answer = (_) => Completer<bool>().future; // nobody answers
      final startup = run(t.nb);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final watch = Stopwatch()..start();
      expect(await codeOf(t.nb, req('ba', t.code)), AiLinkCode.timeout);
      // Deadline 500 ms against an approval of 5 s; slack for a loaded runner.
      expect(watch.elapsedMilliseconds, lessThan(4000));
      await startup;
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('the startup question is capped at the approval time, so live questions are not starved', () async {
      timings = const AiLinkTimings(approval: Duration(milliseconds: 300), deadline: Duration(seconds: 20));
      final t = await withBox();
      final other = await issue('ba', role: AiCodeRole.reader, label: 'Other');
      log(stored(t.code).id);
      var first = true;
      answer = (r) {
        if (first) {
          first = false;
          return Completer<bool>().future; // the startup question: never answered
        }
        return Future.value(true);
      };
      final startup = run(t.nb);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final watch = Stopwatch()..start();
      final live = await t.nb.handleAiLink(
        AiLinkAccess(code: other, session: 'o', app: 'B', action: AiLinkAction.readBox, target: 'ba'),
      );
      expect(live.ok, isTrue);
      expect(watch.elapsedMilliseconds, lessThan(3000));
      await startup;
    }, timeout: const Timeout(Duration(seconds: 30)));

    test('a code revoked while the question is open is not approved', () async {
      final t = await withBox();
      final id = stored(t.code).id;
      log(id);
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      final done = run(t.nb);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await service.revoke(id);
      gate.complete(true);
      await done;
      expect(service.store.codes().single.isRevoked, isTrue);
      expect(service.store.codes().single.approved, isNull);
    });

    test('a revoked code that is still in the file is not asked about at startup', () async {
      final t = await withBox();
      final id = stored(t.code).id;
      log(id);
      await service.revoke(id);
      await run(t.nb);
      expect(asked, isEmpty);
      expect(service.store.codes().single.approved, isNull);
    });

    test('with no log, or a log of bad lines, nothing is asked', () async {
      final t = await withBox();
      await run(t.nb);
      service.mcpLog.writeAsStringSync('not json\n{"time":1}\n');
      await run(t.nb);
      expect(asked, isEmpty);
    });

    test('a live request and a pending entry of one code share one question', () async {
      final t = await withBox();
      log(stored(t.code).id);
      final gate = Completer<bool>();
      answer = (_) => gate.future;
      final live = t.nb.handleAiLink(req('ba', t.code));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final startup = run(t.nb);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete(true);
      expect((await live).ok, isTrue);
      await startup;
      expect(asked, hasLength(1));
      expect(stored(t.code).approved, isNotNull);
    });
  });

  // Held edits, test 4 (run 2026-11-16-01, task 3).
  group('a binder folder that stops holding its binder', () {
    Future<({Notebook nb, String a, String code, File file})> inBinder() async {
      final nb = make();
      await nb.load();
      final b = await nb.addBinder(folder.path);
      final a = await nb.createPage(binderPath: b.path);
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage(); // [a] is closed now
      await nb.flush();
      return (nb: nb, a: a, code: code, file: File('${folder.path}/$a.canvas'));
    }

    void otherBinder() => File('${folder.path}/$binderFileName')
        .writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[1]).write());

    test('a closed write queued at the folder, then another binder\'s file: refused locked, nothing written', () async {
      final t = await inBinder();
      final before = t.file.readAsStringSync();
      final release = Completer<void>();
      final holding = t.nb.folderLocks.run(folder, () => release.future);
      final writing = codeOf(t.nb, req('ba', t.code, content: 'late'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      otherBinder();
      release.complete();
      await holding;
      expect(await writing, AiLinkCode.locked);
      expect(t.file.readAsStringSync(), before);
      // Held now: nothing of the folder is open to AI.
      expect(await codeOf(t.nb, req('ba', t.code, content: 'later')), AiLinkCode.locked);
      expect(t.file.readAsStringSync(), before);
    });
  });

  // Run 2026-12-05-02, task 3: an AI write kept in recovery is authorized again
  // at replay (amends 0229's last limit).
  group('an AI write kept in recovery is checked again at replay', () {
    Directory recDir() => Directory('${root.path}/rec');

    // A notebook with closed page `a` (box `ba`), whose folder vanishes while
    // an AI write to it is made: the write is kept in recovery. The folder is
    // not back yet.
    Future<({Notebook nb, String a, String code, String codeId, List<int> bytes, File file, _SyncingStore store})> kept({
      AiLinkMode mode = AiLinkMode.replace,
      AiWriterPermission permission = AiWriterPermission.full,
      Future<void> Function(Notebook nb, String a, File file)? beforeAi,
      Duration? backoff,
      RecoveryLock? lock,
    }) async {
      final store = _SyncingStore(pages);
      final nb = make(store: store, recovery: recDir(), lock: lock, backoff: backoff);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await service.setWriterPermission('ba', permission);
      await nb.createPage(); // a is closed now
      final file = File('${pages.path}/$a.canvas');
      final bytes = file.readAsBytesSync();
      await beforeAi?.call(nb, a, file);
      store.vanishOnLoad = store.loads + 5;
      final r = await nb.handleAiLink(req('ba', code, content: 'new', mode: mode));
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      expect(r.message, contains("don't retry an append"));
      return (nb: nb, a: a, code: code, codeId: stored(code).id, bytes: bytes, file: file, store: store);
    }

    // The folder comes back (with the page file as it was, unless [bytes] is null), and the folder check sees it.
    Future<void> folderBack(Notebook nb, File file, List<int>? bytes) async {
      pages.createSync(recursive: true);
      if (bytes != null) file.writeAsBytesSync(bytes);
      await nb.checkFolders();
    }

    List<File> entryFiles() =>
        recDir().listSync().whereType<File>().where((f) => f.path.endsWith('.entry')).toList()..sort((x, y) => x.path.compareTo(y.path));

    Future<void> idle(Notebook nb) => until(
      () => nb.inFlightForTest == null,
      what: 'the replay passes to end',
      within: const Duration(seconds: 30) * realIoScale,
    );

    // One replay pass whose result can be looked at. A pass skips a page that
    // another one holds (the folder check's, or the backoff timer's on a slow
    // machine), so that one ends first, and any that began meanwhile after.
    Future<void> replay(Notebook nb) async {
      await idle(nb);
      await nb.recoverNowForTest();
      await idle(nb);
    }

    // Replay passes until the entries are retired (a landed entry is retired by the pass after the one that published it).
    // A pass skips a page another pass (the folder check, the backoff) holds, so it keeps trying for a while instead
    // of counting passes: on a slow machine that other pass may still be running.
    // Done only when the replay's pages are idle, no entry is set aside (writing a landed mark renames the `.entry`
    // away for a moment, so a missing `.entry` alone does not mean retired) and no `.entry` is left, seen twice in a
    // row. With [retires] false an entry is meant to stay (held), so only idle is waited for. At the deadline it fails
    // and says what was still going on.
    Future<void> replayAll(Notebook nb, {bool retires = true}) async {
      final end = DateTime.now().add(const Duration(seconds: 30) * realIoScale);
      List<String> pageIds() => [
        for (final d in [pages, folder])
          if (d.existsSync())
            for (final f in d.listSync().whereType<File>())
              if (f.path.endsWith('.canvas')) f.uri.pathSegments.last.replaceAll('.canvas', ''),
      ];
      List<String> asides() => [
        for (final f in recDir().listSync().whereType<File>())
          if (f.path.endsWith(asideSuffix) || f.path.endsWith(verifiedSuffix)) f.uri.pathSegments.last,
      ];
      String active() {
        final busy = [
          for (final id in pageIds())
            if (nb.isBusy(id)) id,
        ];
        return [
          if (busy.isNotEmpty) 'busy pages $busy',
          if (nb.inFlightForTest != null) 'in flight: ${nb.inFlightForTest}',
          if (asides().isNotEmpty) 'entries set aside: ${asides()}',
        ].join('; ');
      }

      var quiet = 0;
      while (true) {
        if (active().isEmpty && (!retires || entryFiles().isEmpty)) {
          if (++quiet >= 2) return;
        } else {
          quiet = 0;
        }
        if (!DateTime.now().isBefore(end)) {
          final left = [for (final f in entryFiles()) f.uri.pathSegments.last];
          fail('replay did not finish in time: entries $left; ${active().isEmpty ? 'idle' : active()}');
        }
        await nb.recoverNowForTest();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    // A replay of [page] begun after this call, to its end. A pass skips a page
    // that a background pass (the folder check, a change of the codes, the
    // backoff) is replaying, and that one may have begun before the test's last
    // change: it ends first, then a pass runs, then the page is free again (a
    // background pass that took it in between began after the change too).
    Future<void> replayPass(Notebook nb, String page) async {
      Future<void> free() =>
          until(() => !nb.isBusy(page), what: 'the replay of the page to end', within: const Duration(seconds: 30) * realIoScale);
      await free();
      await nb.recoverNowForTest();
      await free();
    }

    // Discard kept changes once no replay of [page] runs. A background pass makes it refuse as busy, which is
    // right (test 28) but not what these tests are about.
    Future<void> discardWhenIdle(Notebook nb, String page) async {
      for (var i = 0; ; i++) {
        await until(() => !nb.isBusy(page), what: 'replays of the page to end', within: const Duration(seconds: 30) * realIoScale);
        try {
          await nb.discardKept();
          return;
        } on NotebookException {
          if (i >= 50) rethrow;
        }
      }
    }

    String textIn(List<int> pageBytes, [String id = 'ba']) =>
        ((readPage(utf8.decode(pageBytes)).node(id)! as BoxRecord).data!.decode()! as Map)['text']! as String;

    List<String> reasons(Notebook nb) => [for (final h in nb.heldAiWrites) h.reason];

    // A restart: a new notebook over the same folders.
    Future<Notebook> restart(Notebook old) async {
      await old.flush();
      old.dispose();
      opened.remove(old);
      final nb = make(store: PageStore(pages), recovery: recDir());
      await nb.load();
      await nb.flush();
      await idle(nb);
      return nb;
    }

    // The page `a` opened, and whether it is editable (not a preview, not read-only).
    Future<bool> opensEditable(Notebook nb, String a) async {
      await nb.open(a);
      return nb.current!.page.id == a && nb.trouble.kind != TroubleKind.preview && !nb.current!.readOnly;
    }

    test('1. a code revoked after the keep: the page and the entry are unchanged, the row is listed, the page opens editable', () async {
      final t = await kept();
      final entry = entryFiles().single;
      final entryBytes = entry.readAsBytesSync();
      expect(jsonDecode(entry.readAsStringSync())['ai'], {'code': t.codeId, 'hash': stored(t.code).hash, 'box': 'ba', 'mode': 'replace'});
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);

      await replayPass(t.nb, t.a);

      expect(t.file.readAsBytesSync(), t.bytes, reason: 'the withdrawn write is not published');
      expect(entry.readAsBytesSync(), entryBytes, reason: 'the entry is kept as it was');
      expect(reasons(t.nb), ['withdrawn']);
      expect(t.nb.heldAiWrites.single.pageId, t.a);
      expect(await opensEditable(t.nb, t.a), isTrue);
      expect(t.file.readAsBytesSync(), t.bytes);
    });

    test('1b. replayPass: a replay begun before it does not count, it runs one more', () async {
      final t = await kept(backoff: const Duration(minutes: 1));
      final reached = Completer<void>();
      final go = Completer<void>();
      t.nb.syncHook = (point, _) async {
        if (point != 'recover-reread' || reached.isCompleted) return;
        reached.complete();
        await go.future;
        throw const FileSystemException('the folder was away');
      };
      final back = folderBack(t.nb, t.file, null);
      final older = t.nb.recoverNowForTest();
      await reached.future;
      final pass = replayPass(t.nb, t.a);
      await t.nb.recoverNowForTest(); // a pass asked for after it has met the held page
      go.complete();
      await pass;
      expect(reasons(t.nb), ['the page was deleted or moved']);
      await back;
      await older;
    });

    test('2. a valid code: the entry replays and retires as before', () async {
      final t = await kept();
      await folderBack(t.nb, t.file, t.bytes);

      await replayAll(t.nb);

      expect(textIn(t.file.readAsBytesSync()), 'new');
      expect(entryFiles(), isEmpty);
      expect(t.nb.heldAiWrites, isEmpty);
    });

    test('2a. the page\'s file is back before it is listed, and its binder disallows the box type: held, nothing decoded or written', () async {
      final nb = make(recovery: recDir());
      await nb.load();
      final s = await nb.addBinder(folder.path);
      final p = await nb.createPage(binderPath: s.path);
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage(binderPath: s.path); // p is closed now
      await nb.setBinderBoxType(s.path, 'test.ai', false);
      await nb.flush();
      final file = File('${folder.path}/$p.canvas');
      final bytes = file.readAsBytesSync();
      final page = readPage(utf8.decode(bytes));
      await userDelete(file);
      await nb.filesChanged({file.path});
      await nb.checkFolders();
      await idle(nb);
      expect(nb.binderOfPage(p), isNull, reason: 'set-up');
      await nb.recoveryStoreForTest!.write(
        folder: folder.path,
        page: page.replaceNode(box('ba', text: 'new')),
        baseText: utf8.decode(bytes),
        time: DateTime.now(),
        ai: RecoveryAiOrigin(code: stored(code).id, hash: stored(code).hash, box: 'ba', mode: 'replace'),
      );
      file.writeAsBytesSync(bytes);
      _Codec.decodes = 0;
      await replay(nb);
      expect(_Codec.decodes, 0);
      expect(file.readAsBytesSync(), bytes);
      expect(entryFiles(), hasLength(1));
      expect(reasons(nb), hasLength(1));
    });

    for (final off in [false, true]) {
      test('2a. the same for a subpage in the copy of a binder, whose page above is ${off ? 'off in its own folder: held, nothing decoded' : 'on: the edit lands'}', () async {
        const above = 'aaaaaaaaaaaaaaaa';
        final m = PageMeta.create(id: above, title: 'Above', order: 0);
        final first = Directory('${folder.path}-first')..createSync();
        addTearDown(() => deleteTestFolder(first));
        File('${first.path}/$above.canvas').writeAsStringSync(writePage(NotedPage.create(m)));
        final nb = make(recovery: recDir());
        await nb.load();
        final one = await nb.addBinder(first.path);
        File('${folder.path}/$above.canvas').writeAsStringSync(writePage(NotedPage.create(off ? m.withBoxType('test.ai', false) : m)));
        final s = await nb.addBinder(folder.path);
        final p = await nb.createPage(binderPath: s.path);
        nb.current!.insertBox(box('ba', text: 'old'));
        await nb.flush();
        final code = await issue('ba');
        await nb.createPage(binderPath: s.path); // p is closed now
        await nb.flush();
        final file = File('${folder.path}/$p.canvas');
        final was = readPage(file.readAsStringSync());
        final page = was.withMeta(was.meta.withParent(above));
        await userDelete(file);
        await nb.filesChanged({file.path});
        await nb.checkFolders();
        await idle(nb);
        expect((nb.binderOfPage(p), nb.binderOfPage(above)), (null, one.path), reason: 'set-up');
        await nb.recoveryStoreForTest!.write(
          folder: folder.path,
          page: page.replaceNode(box('ba', text: 'new')),
          baseText: writePage(page),
          time: DateTime.now(),
          ai: RecoveryAiOrigin(code: stored(code).id, hash: stored(code).hash, box: 'ba', mode: 'replace'),
        );
        file.writeAsStringSync(writePage(page));
        _Codec.decodes = 0;
        await replay(nb);
        expect(file.readAsStringSync(), contains(off ? 'old' : 'new'));
        expect(entryFiles(), hasLength(off ? 1 : 0));
        if (off) expect((_Codec.decodes, reasons(nb).length), (0, 1));
      });
    }

    // R-2 (2026-12-20): the replay's write is not marked landed while the file
    // does not hold it; the entry retires only once it does, and lands once.
    test('2b. the older version put back during the replay\'s cleanup: no early landed mark, the append lands once', () async {
      final t = await kept(mode: AiLinkMode.append);
      await folderBack(t.nb, t.file, t.bytes);
      t.store.beforeAsideDeleteOnce = (_) async => t.file.writeAsBytesSync(t.bytes);

      // The page kept beside it is merged, and that copy waits in recovery for
      // its own re-check (R-1); run it now instead of after copyRetireAfter.
      await replayAll(t.nb, retires: false);
      for (var i = 0; i < 50 && t.nb.consumedCopiesForTest.isNotEmpty; i++) {
        await t.nb.recheckConsumedCopiesForTest();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await replayAll(t.nb);

      expect(textIn(t.file.readAsBytesSync()), 'oldnew');
      expect(entryFiles(), isEmpty);
      expect(t.nb.heldAiWrites, isEmpty);
    });

    group('3. the code part', () {
      test('an expired code holds the entry', () async {
        final t = await kept();
        await service.setExpires(t.codeId, DateTime.now().subtract(const Duration(minutes: 1)));
        await folderBack(t.nb, t.file, t.bytes);
        await replayPass(t.nb, t.a);
        expect(t.file.readAsBytesSync(), t.bytes);
        expect(reasons(t.nb), ['expired']);
        expect(entryFiles(), hasLength(1));
      });

      test('Full cut to Append holds a replace entry', () async {
        final t = await kept();
        await service.setWriterPermission('ba', AiWriterPermission.append);
        await folderBack(t.nb, t.file, t.bytes);
        await replayPass(t.nb, t.a);
        expect(t.file.readAsBytesSync(), t.bytes);
        expect(reasons(t.nb), ['not permitted']);
      });

      test('an append entry under Append replays', () async {
        final t = await kept(mode: AiLinkMode.append, permission: AiWriterPermission.append);
        await folderBack(t.nb, t.file, t.bytes);
        await replayAll(t.nb);
        expect(textIn(t.file.readAsBytesSync()), 'oldnew');
        expect(entryFiles(), isEmpty);
      });

      test('a new code of the box does not authorize the old entry', () async {
        final t = await kept();
        await issue('ba'); // retires the old Writer
        await folderBack(t.nb, t.file, t.bytes);
        await replayPass(t.nb, t.a);
        expect(t.file.readAsBytesSync(), t.bytes);
        expect(reasons(t.nb), ['withdrawn']);
      });
    });

    test('4. revoked in the guard, after the temporary file is written: nothing is published, the entry is held', () async {
      // No background pass: only this test's pass replays (and is paused).
      final t = await kept(backoff: const Duration(minutes: 1));
      // The hook goes in before the folder comes back: the folder check can start the replay itself.
      var paused = false;
      t.store.pauseBeforeWrite = () async {
        paused = true;
        await service.revoke(t.codeId);
      };
      await folderBack(t.nb, t.file, t.bytes);

      await replayPass(t.nb, t.a);
      // The folder check may have started the pass that reaches the publish; wait for it to end.
      await until(() => paused && !t.nb.isBusy(t.a), what: 'the replay to reach the publish and end');

      expect(paused, isTrue, reason: 'the replay reached the publish');
      expect(t.file.readAsBytesSync(), t.bytes);
      expect(Directory(pages.path).listSync().whereType<File>().where((f) => f.path.endsWith('.tmp')), isEmpty);
      expect(reasons(t.nb), ['withdrawn']);
      expect(entryFiles(), hasLength(1));
    });

    test('5. a codes file that can not be read: not held, a transient problem, replays once readable', () async {
      final t = await kept();
      await folderBack(t.nb, t.file, t.bytes);
      final codes = service.store.file;
      final good = codes.readAsStringSync();
      codes.writeAsStringSync('{ not json');

      await replayPass(t.nb, t.a);

      expect(t.file.readAsBytesSync(), t.bytes);
      expect(t.nb.heldAiWrites, isEmpty, reason: 'unreadable is not held');
      expect(entryFiles(), hasLength(1));
      expect(t.nb.recoveryProblems.join('\n'), contains('AI codes'));
      codes.writeAsStringSync(good);
      await replayAll(t.nb);
      expect(textIn(t.file.readAsBytesSync()), 'new');
      expect(entryFiles(), isEmpty);
    });

    test('6. the page file deleted with its folder there: never recreated, the entry held; also after a restart', () async {
      final t = await kept();
      await folderBack(t.nb, t.file, null); // the folder is back, the page file is not

      await replayPass(t.nb, t.a);

      expect(t.file.existsSync(), isFalse);
      expect(reasons(t.nb), ['the page was deleted or moved']);
      expect(entryFiles(), hasLength(1));

      final again = await restart(t.nb);
      expect(t.file.existsSync(), isFalse);
      expect(reasons(again), ['the page was deleted or moved']);
      expect(entryFiles(), hasLength(1));
    });

    group('7. the target part', () {
      BoxRecord version(String text, String rev) => BoxRecord.create(
        id: 'ba',
        typeId: 'test.ai',
        dataVersion: 1,
        bounds: const Bounds(40, 40, 200, 80),
        data: RawJson.encode({'by': null, 'text': text}),
        snapshotText: text,
        rev: rev,
      );

      final cases = <String, (String, NotedPage Function(NotedPage disk))>{
        'the box type disallowed on the page': ('type not allowed', (d) => d.withMeta(d.meta.withBoxType('test.ai', false))),
        'the box deleted': ('box deleted', (d) => d.removeNode('ba')),
        // Task 6: a box sealed in the file (a synced sealed version) holds the
        // AI write at the replay re-check (0235).
        'the box sealed in the file': (
          'box sealed',
          (d) {
            final b = d.node('ba')! as BoxRecord;
            return d.replaceNode(b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')));
          },
        ),
        'the box conflicted in the file': (
          'box changed',
          (d) => d.replaceNode(
            version('theirs', 'r-theirs').withConflict(BoxConflict.other(node: version('elsewhere', 'r-other').toRaw(), at: 5)),
          ),
        ),
        'the box with an unreadable recorded version in the file (area 2 R-6)': (
          'version unreadable',
          (d) => d.replaceNode(withRawRecords(d.node('ba')! as BoxRecord, '[$newerRecord]')),
        ),
      };
      for (final c in cases.entries) {
        test('${c.key}: held, the page is unchanged, also after a restart', () async {
          final t = await kept();
          final theirs = utf8.encode(writePage(c.value.$2(readPage(utf8.decode(t.bytes)))));
          await folderBack(t.nb, t.file, theirs);

          await replayPass(t.nb, t.a);

          expect(t.file.readAsBytesSync(), theirs);
          expect(reasons(t.nb), [c.value.$1]);
          expect(entryFiles(), hasLength(1));

          final again = await restart(t.nb);
          expect(t.file.readAsBytesSync(), theirs);
          expect(reasons(again), [c.value.$1]);
        });
      }
    });

    group('8. keeps leave an AI-origin entry alone', () {
      test('a user closed keep beside a held entry keeps the user edits and leaves the AI entry untouched', () async {
        final t = await kept();
        final ai = entryFiles().single;
        final aiBytes = ai.readAsBytesSync();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        final base = readPage(utf8.decode(t.bytes));
        final mine = base.withMeta(base.meta.withTitle('mine'));

        final out = await t.nb.keepClosedForTest(mine, base, pages.path);

        expect(out.kind, KeepKind.kept, reason: out.why);
        expect(ai.readAsBytesSync(), aiBytes);
        final files = entryFiles();
        expect(files, hasLength(2));
        final user = files.firstWhere((f) => !samePath(f.path, ai.path));
        expect(readPage(jsonDecode(user.readAsStringSync())['page'] as String).meta.title, 'mine');
        expect(jsonDecode(user.readAsStringSync()).containsKey('ai'), isFalse);
        expect(reasons(t.nb), ['withdrawn']);
      });

      test('a session keep of the open page beside a held entry is not refused and leaves the AI entry untouched', () async {
        final t = await kept();
        final ai = entryFiles().single;
        final aiBytes = ai.readAsBytesSync();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        expect(await opensEditable(t.nb, t.a), isTrue);
        await userDelete(pages, recursive: true); // the folder goes away again
        t.nb.current!.createBoxAt(const Bounds(5, 5, 10, 10));
        await t.nb.flush();

        expect(ai.readAsBytesSync(), aiBytes);
        final files = entryFiles();
        expect(files, hasLength(2), reason: 'the session entry is beside the AI entry');
        final user = files.firstWhere((f) => !samePath(f.path, ai.path));
        expect(readPage(jsonDecode(user.readAsStringSync())['page'] as String).nodes.length, 2);
        expect(t.nb.trouble.kind, isNot(TroubleKind.recoveryFailing), reason: 'the keep was not refused');
      });

      test('an AI keep folds no entry of the user', () async {
        late List<int> userBytes;
        late File userEntry;
        final t = await kept(
          beforeAi: (nb, a, file) async {
            final base = readPage(file.readAsStringSync());
            final out = await nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, pages.path);
            expect(out.kind, KeepKind.kept, reason: out.why);
            userEntry = entryFiles().single;
            userBytes = userEntry.readAsBytesSync();
          },
        );
        final files = entryFiles();
        expect(files, hasLength(2));
        expect(userEntry.readAsBytesSync(), userBytes, reason: 'the user entry is not folded or replaced');
        final ai = files.firstWhere((f) => !samePath(f.path, userEntry.path));
        expect(jsonDecode(ai.readAsStringSync())['ai']['code'], t.codeId);
        expect(readPage(jsonDecode(ai.readAsStringSync())['page'] as String).meta.title, isNot('mine'));
      });
    });

    test('9. a preview with a user entry and a held AI entry lands the user entry and reopens editable', () async {
      final t = await kept();
      final ai = entryFiles().single;
      final aiBytes = ai.readAsBytesSync();
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);
      final base = readPage(utf8.decode(t.bytes));
      final out = await t.nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, pages.path);
      expect(out.kind, KeepKind.kept, reason: out.why);

      expect(await opensEditable(t.nb, t.a), isTrue);
      await replayPass(t.nb, t.a);

      expect(t.nb.current!.page.meta.title, 'mine');
      expect(readPage(t.file.readAsStringSync()).meta.title, 'mine');
      expect(textIn(t.file.readAsBytesSync()), 'old', reason: 'the AI write is not in the page');
      expect(ai.readAsBytesSync(), aiBytes);
      expect(entryFiles(), hasLength(1));
      expect(reasons(t.nb), ['withdrawn']);
    });

    group('10. moves and re-keys keep the origin', () {
      // The page `a` moved into a binder while its AI entry is held.
      Future<({dynamic t, Directory binder, Map<String, dynamic> before})> held() async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        await replayPass(t.nb, t.a);
        final before = jsonDecode(entryFiles().single.readAsStringSync()) as Map<String, dynamic>;
        return (t: t, binder: folder, before: before);
      }

      test('_rekeyBegin without an entry at the destination: an exact copy with the same ai, the old file gone', () async {
        final h = await held();
        final nb = h.t.nb as Notebook;
        final b = await nb.addBinder(h.binder.path);

        await nb.moveToLocation(h.t.a as String, binderPath: b.path);

        final files = entryFiles();
        expect(files, hasLength(1));
        final now = jsonDecode(files.single.readAsStringSync()) as Map<String, dynamic>;
        expect(now['ai'], h.before['ai']);
        expect(now['page'], h.before['page']);
        expect(now['folder'], isNot(h.before['folder']));
        expect(reasons(nb), ['withdrawn']);
      });

      test('_rekeyBegin with an entry at the destination: the AI entry waits in place; _twoKeys then re-keys it once the destination is free', () async {
        final h = await held();
        final nb = h.t.nb as Notebook;
        final b = await nb.addBinder(h.binder.path);
        final aiFile = entryFiles().single;
        final aiBytes = aiFile.readAsBytesSync();
        // An entry of the user's at the destination.
        final base = readPage(utf8.decode(h.t.bytes as List<int>));
        final out = await nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, h.binder.path);
        expect(out.kind, KeepKind.kept, reason: out.why);

        await nb.moveToLocation(h.t.a as String, binderPath: b.path);

        expect(aiFile.readAsBytesSync(), aiBytes, reason: 'the AI entry waits in place');
        // The user's entry lands in the moved page; then the AI entry is re-keyed.
        await replay(nb);
        await replay(nb);
        final left = entryFiles();
        expect(left, hasLength(1));
        final now = jsonDecode(left.single.readAsStringSync()) as Map<String, dynamic>;
        expect(now['ai'], h.before['ai']);
        expect(now['folder'], isNot(h.before['folder']));
        expect(reasons(nb), ['withdrawn']);
      });
      // Held by a refusal replay recorded (the box is gone), not by the code.
      Future<({Notebook nb, String a, Directory binder, Map<String, dynamic> before, List<int> bytes})> heldByReplay() async {
        final t = await kept();
        final theirs = utf8.encode(writePage(readPage(utf8.decode(t.bytes)).removeNode('ba')));
        await folderBack(t.nb, t.file, theirs);
        await replayPass(t.nb, t.a);
        expect(reasons(t.nb), ['box deleted']);
        final before = jsonDecode(entryFiles().single.readAsStringSync()) as Map<String, dynamic>;
        return (nb: t.nb, a: t.a, binder: folder, before: before, bytes: theirs);
      }

      test('_rekeyBegin carries the recorded refusal to the new generation', () async {
        final h = await heldByReplay();
        final b = await h.nb.addBinder(h.binder.path);

        await h.nb.moveToLocation(h.a, binderPath: b.path);

        expect(entryFiles(), hasLength(1));
        expect(reasons(h.nb), ['box deleted']);
      });

      test('_twoKeys carries the recorded refusal (and an approval) to the copy', () async {
        final h = await heldByReplay();
        final b = await h.nb.addBinder(h.binder.path);
        final aiFile = entryFiles().single;
        final base = readPage(utf8.decode(h.bytes));
        final out = await h.nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, h.binder.path);
        expect(out.kind, KeepKind.kept, reason: out.why);
        await h.nb.moveToLocation(h.a, binderPath: b.path);
        expect(aiFile.existsSync(), isTrue, reason: 'the AI entry waits in place');

        await replay(h.nb);
        await replay(h.nb);

        final left = entryFiles();
        expect(left, hasLength(1));
        expect(jsonDecode(left.single.readAsStringSync())['folder'], isNot(h.before['folder']));
        expect(reasons(h.nb), ['box deleted']);
      });
    });

    group('11. Add to the page and Delete', () {
      test('Add to the page on a closed page: lands, retires, the page is editable', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        await replayPass(t.nb, t.a);
        final h = t.nb.heldAiWrites.single;

        await t.nb.addHeldAiWrite(h.gen);

        expect(textIn(t.file.readAsBytesSync()), 'new');
        expect(entryFiles(), isEmpty);
        expect(t.nb.heldAiWrites, isEmpty);
        expect(await opensEditable(t.nb, t.a), isTrue);
        expect(dataOf(t.nb, 'ba')['text'], 'new');
      });

      test('Add to the page on the open page: flushed and reopened, lands, the page is editable', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        expect(await opensEditable(t.nb, t.a), isTrue);
        final h = t.nb.heldAiWrites.single;

        await t.nb.addHeldAiWrite(h.gen);
        await replayPass(t.nb, t.a);

        expect(t.nb.current!.page.id, t.a);
        expect(t.nb.trouble.kind, isNot(TroubleKind.preview));
        expect(t.nb.current!.readOnly, isFalse);
        expect(dataOf(t.nb, 'ba')['text'], 'new');
        await t.nb.flush();
        expect(textIn(t.file.readAsBytesSync()), 'new');
        expect(entryFiles(), isEmpty);
        expect(t.nb.heldAiWrites, isEmpty);
      });

      test('Add to the page with the page open, an unsaved edit, and saves and recovery failing: the edit stays, the page is not reopened, the entry stays held', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        expect(await opensEditable(t.nb, t.a), isTrue);
        final h = t.nb.heldAiWrites.single;
        final controller = t.nb.current!;
        final moved = Directory('${root.path}/rec-away');
        await userMove(recDir(), moved.path);
        File(recDir().path).writeAsStringSync('in the way');
        // After the move: that can take a moment, and an autosave in it would keep the edit.
        t.store.failWrites = const FileSystemException('denied');
        controller.insertBox(box('bz', text: 'mine'));

        await t.nb.addHeldAiWrite(h.gen);

        expect(identical(t.nb.current, controller), isTrue, reason: 'the page was not reopened');
        expect(t.nb.current!.page.node('bz'), isNotNull, reason: 'the unsaved edit is still there');
        File(recDir().path).deleteSync();
        await userMove(moved, recDir().path);
        t.store.failWrites = null;
        await replayPass(t.nb, t.a);
        expect(t.nb.heldAiWrites, hasLength(1), reason: 'the entry stays held');
      });

      test('Delete refuses while the page is busy, and holds it while the entry is deleted', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        final h = t.nb.heldAiWrites.single;
        var asked = 0;
        t.nb.questioner = (q, title) async {
          asked++;
          return true;
        };
        t.nb.setBusyForTest(t.a, true);
        await expectLater(t.nb.deleteHeldAiWrite(h.gen), throwsA(isA<NotebookException>()));
        expect(asked, 0, reason: 'nothing is asked while the page is busy');
        expect(entryFiles(), hasLength(1));
        t.nb.setBusyForTest(t.a, false);

        expect(await t.nb.deleteHeldAiWrite(h.gen), isTrue);
        expect(entryFiles(), isEmpty);
        expect(t.nb.stuckStateForTest(t.a), isNot(contains('discarding')), reason: 'the hold is released');
      });

      test('Add to the page does not recreate a page file that is gone', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, null);
        await replayPass(t.nb, t.a);
        await t.nb.addHeldAiWrite(t.nb.heldAiWrites.single.gen);
        expect(t.file.existsSync(), isFalse);
        expect(reasons(t.nb), ['the page was deleted or moved']);
      });

      test('Delete asks first and removes only that generation', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        final base = readPage(utf8.decode(t.bytes));
        final out = await t.nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, pages.path);
        expect(out.kind, KeepKind.kept, reason: out.why);
        final h = t.nb.heldAiWrites.single;
        final asked = <UserQuestion>[];
        var yes = false;
        t.nb.questioner = (q, title) async {
          asked.add(q);
          return yes;
        };

        expect(await t.nb.deleteHeldAiWrite(h.gen), isFalse);
        expect(entryFiles(), hasLength(2), reason: 'not confirmed: nothing is deleted');
        yes = true;
        expect(await t.nb.deleteHeldAiWrite(h.gen), isTrue);

        expect(asked, [UserQuestion.discardHeldAiWrite, UserQuestion.discardHeldAiWrite]);
        final left = entryFiles();
        expect(left, hasLength(1));
        expect(jsonDecode(left.single.readAsStringSync()).containsKey('ai'), isFalse, reason: "the user's entry stays");
        expect(t.nb.heldAiWrites, isEmpty);
      });
    });

    test('17. a landed AI write overwritten by sync before it was settled: the version conflict is recorded and the entry retires', () async {
      final t = await kept();
      // The hook goes in before the folder comes back: the folder check can start the replay itself.
      var restored = false;
      t.nb.syncHook = (point, path) async {
        if (point == 'recover-published' && !restored) {
          restored = true;
          File(path).writeAsBytesSync(t.bytes);
        }
      };
      await folderBack(t.nb, t.file, t.bytes);
      await replayAll(t.nb);

      expect(restored, isTrue);
      expect(entryFiles(), isEmpty, reason: 'the entry is retired');
      expect(t.nb.heldAiWrites, isEmpty);
      final box = readPage(t.file.readAsStringSync()).node('ba')! as BoxRecord;
      expect(box.conflicts, hasLength(1), reason: 'the landed version is kept as a conflict');
      expect(box.conflicts.single.node!.text, contains('new'));
    });

    // Run 2026-12-07-01, task 1 (Codex R-1): writing the landed mark sets the entry aside, so for a moment no `.entry`
    // exists while the replay is still running. The helper must not take that for "retired".
    test('17b. replayAll waits while the landed mark is being written (no .entry exists, the page is busy)', () async {
      final t = await kept();
      var restored = false;
      t.nb.syncHook = (point, path) async {
        if (point == 'recover-published' && !restored) {
          restored = true;
          File(path).writeAsBytesSync(t.bytes);
        }
      };
      final gate = Completer<void>();
      final reached = Completer<String>();
      addTearDown(() {
        debugAfterMoveAside = null;
        if (!gate.isCompleted) gate.complete();
      });
      debugAfterMoveAside = (target) async {
        if (!target.endsWith('.entry') || reached.isCompleted) return;
        reached.complete(target);
        await gate.future;
      };
      await folderBack(t.nb, t.file, t.bytes);
      final entry = await reached.future.timeout(const Duration(seconds: 30 * 4));

      // The producer is blocked inside the mark's replacement.
      expect(entryFiles(), isEmpty, reason: 'the entry is set aside');
      expect(
        recDir().listSync().whereType<File>().where((f) => f.path.endsWith(asideSuffix) || f.path.endsWith(verifiedSuffix)),
        isNotEmpty,
        reason: 'its bytes are under the aside name',
      );
      expect(t.nb.isBusy(t.a), isTrue);
      expect(restored, isFalse);
      expect(entry, endsWith('.entry'));
      expect(textIn(t.file.readAsBytesSync()), 'new', reason: 'the AI write is already on the page');

      var returned = false;
      final waiting = replayAll(t.nb).then((_) => returned = true);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(returned, isFalse, reason: 'replayAll took the missing .entry for done while the producer is blocked');

      gate.complete();
      await waiting;
      expect(restored, isTrue, reason: 'the recover-published hook ran');
      expect(entryFiles(), isEmpty, reason: 'the entry is retired');
      expect(t.nb.heldAiWrites, isEmpty);
      final box = readPage(t.file.readAsStringSync()).node('ba')! as BoxRecord;
      expect(box.conflicts, hasLength(1), reason: 'the landed version is kept as a conflict');
      expect(box.conflicts.single.node!.text, contains('new'));
    });

    test('12. a partial pass or the replay of another page keeps the held state', () async {
      final t = await kept();
      final theirs = utf8.encode(writePage(readPage(utf8.decode(t.bytes)).removeNode('ba')));
      await folderBack(t.nb, t.file, theirs);
      await replayPass(t.nb, t.a);
      expect(reasons(t.nb), ['box deleted']);

      // A pass over another location only.
      await t.nb.addStandaloneFolder(folder.path);
      await t.nb.recoverNowForTest(onlyLoc: folder.path);
      expect(reasons(t.nb), ['box deleted'], reason: 'a partial pass leaves the record');
      // Opening another page replays that page only.
      final other = await t.nb.createPage(folderPath: folder.path);
      await t.nb.open(other);
      expect(reasons(t.nb), ['box deleted']);
      expect(t.file.readAsBytesSync(), theirs);
    });

    test('13. deleting a page with a held entry asks first', () async {
      final t = await kept();
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);
      await replayPass(t.nb, t.a);
      final asked = <UserQuestion>[];
      var yes = false;
      t.nb.questioner = (q, title) async {
        asked.add(q);
        return yes;
      };

      await expectLater(t.nb.delete(t.a), throwsA(isA<Object>()));
      expect(asked, [UserQuestion.deleteHeldAiWrite]);
      expect(t.file.existsSync(), isTrue, reason: 'not confirmed: the page stays');
      expect(entryFiles(), hasLength(1));

      yes = true;
      await t.nb.delete(t.a);
      expect(t.file.existsSync(), isFalse);
      expect(entryFiles(), isEmpty);
      expect(t.nb.heldAiWrites, isEmpty);
    });

    test('13b. deleting a page with waiting edits and a held entry asks one question that names both', () async {
      final t = await kept();
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);
      final base = readPage(utf8.decode(t.bytes));
      final out = await t.nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, pages.path);
      expect(out.kind, KeepKind.kept, reason: out.why);
      final asked = <UserQuestion>[];
      t.nb.questioner = (q, title) async {
        asked.add(q);
        return false;
      };

      await expectLater(t.nb.delete(t.a), throwsA(isA<Object>()));

      expect(asked, [UserQuestion.deleteKeptAndHeldAiWrite]);
      expect(t.file.existsSync(), isTrue);
    });

    test('13c. deleting a page whose AI entry is pending (not held) asks the kept-changes question', () async {
      final t = await kept(backoff: const Duration(hours: 1));
      // The pass that the folder check starts can't write the page, so the entry stays pending. It is waited
      // for: a delete while it has the page is refused before anything is asked.
      var tried = 0;
      t.nb.syncHook = (point, _) async {
        if (point != 'recover-before-publish') return;
        tried++;
        throw const FileSystemException('refused');
      };
      await folderBack(t.nb, t.file, t.bytes);
      await realIoUntil(() => tried > 0 && !t.nb.isBusy(t.a), 'the pass to give the page back');
      final asked = <UserQuestion>[];
      t.nb.questioner = (q, title) async {
        asked.add(q);
        return false;
      };

      await expectLater(t.nb.delete(t.a), throwsA(isA<Object>()));

      expect(t.nb.heldAiWrites, isEmpty);
      expect(asked, [UserQuestion.deleteKept]);
      expect(entryFiles(), hasLength(1));
    });

    // Area 3, R-6: an entry whose `ai` key is there but can't be read is an AI
    // write whose authority nobody can check. It is held, not an ordinary entry.
    group('15. a damaged `ai` marker', () {
      const damagedReason = "its AI write details can't be read";

      // The entry with [value] as its `ai` key (by default the key without its `box`).
      void damage(File entry, [Object? Function(Map<String, dynamic> ai)? value]) {
        final json = jsonDecode(entry.readAsStringSync()) as Map<String, dynamic>;
        final ai = json['ai'] as Map<String, dynamic>;
        json['ai'] = value == null ? ({...ai}..remove('box')) : value(ai);
        entry.writeAsStringSync(jsonEncode(json));
      }

      // [kept] with its entry damaged, the folder back with [page] (null: without the page file) and one pass done.
      Future<({Notebook nb, String a, File file, File entry, List<int> entryBytes})> damaged({bool page = true}) async {
        final t = await kept();
        final entry = entryFiles().single;
        damage(entry);
        final bytes = entry.readAsBytesSync();
        await folderBack(t.nb, t.file, page ? t.bytes : null);
        await replayPass(t.nb, t.a);
        return (nb: t.nb, a: t.a, file: t.file, entry: entry, entryBytes: bytes);
      }

      test('the page was deleted on another device: it is not recreated, also after a restart', () async {
        final t = await damaged(page: false);

        expect(t.file.existsSync(), isFalse, reason: 'the page is not recreated');
        expect(t.entry.readAsBytesSync(), t.entryBytes);
        expect(reasons(t.nb), [damagedReason]);
        expect(t.nb.recoveryDamaged, isEmpty, reason: 'one row, not two');

        final again = await restart(t.nb);
        await replay(again);

        expect(t.file.existsSync(), isFalse);
        expect(t.entry.readAsBytesSync(), t.entryBytes);
        expect(reasons(again), [damagedReason]);
        expect(again.heldAiWrites.single.pageId, t.a);
      });

      test('the page is there: nothing lands, it opens editable and keeps no retry going, and Add does nothing', () async {
        final t = await damaged();
        final before = t.file.readAsBytesSync();
        t.nb.cancelBackoffForTest();
        await replayPass(t.nb, t.a);
        expect(t.nb.backoffScheduledForTest, isFalse);
        expect(textIn(before), 'old');
        final h = t.nb.heldAiWrites.single;
        expect(h.canAdd, isFalse);

        await t.nb.addHeldAiWrite(h.gen);
        await replayPass(t.nb, t.a);

        expect(await opensEditable(t.nb, t.a), isTrue);
        await t.nb.flush();
        expect(t.file.readAsBytesSync(), before);
        expect(t.entry.readAsBytesSync(), t.entryBytes);
        expect(reasons(t.nb), [damagedReason]);
      });

      test('Delete asks first and removes only that file', () async {
        final t = await damaged();
        final base = readPage(utf8.decode(t.file.readAsBytesSync()));
        final out = await t.nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, pages.path);
        expect(out.kind, KeepKind.kept, reason: out.why);
        expect(entryFiles(), hasLength(2), reason: 'the edit does not take the slot of the damaged one');
        final asked = <UserQuestion>[];
        var yes = false;
        t.nb.questioner = (q, title) async {
          asked.add(q);
          return yes;
        };
        final h = t.nb.heldAiWrites.single;

        expect(await t.nb.deleteHeldAiWrite(h.gen), isFalse);
        expect(t.entry.readAsBytesSync(), t.entryBytes);
        yes = true;
        t.nb.setBusyForTest(t.a, true);
        await expectLater(t.nb.deleteHeldAiWrite(h.gen), throwsA(isA<NotebookException>()));
        t.nb.setBusyForTest(t.a, false);
        expect(asked, [UserQuestion.discardHeldAiWrite], reason: 'nothing is asked while the page is busy');
        expect(await t.nb.deleteHeldAiWrite(h.gen), isTrue);

        expect(t.entry.existsSync(), isFalse);
        expect(t.nb.heldAiWrites, isEmpty);
        await replayAll(t.nb);
        expect(readPage(utf8.decode(t.file.readAsBytesSync())).meta.title, 'mine', reason: 'the waiting edit still lands');
        expect(textIn(t.file.readAsBytesSync()), 'old');
      });

      test('the file replaced while Delete asks: it is kept, and the user is told', () async {
        final t = await damaged();
        t.nb.questioner = (q, title) async {
          damage(t.entry, (ai) => {...ai, 'mode': 'later'});
          return true;
        };
        final h = t.nb.heldAiWrites.single;

        await expectLater(
          t.nb.deleteHeldAiWrite(h.gen),
          throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('changed'))),
        );

        expect((jsonDecode(t.entry.readAsStringSync()) as Map)['ai'], containsPair('mode', 'later'));
        expect(reasons(t.nb), [damagedReason]);
        expect(t.nb.heldAiWrites.single.gen, isNot(h.gen), reason: 'the row now stands for the file as it is');
      });

      test('deleting its page asks first, and the write goes with the page', () async {
        final t = await damaged();
        final asked = <UserQuestion>[];
        var yes = false;
        t.nb.questioner = (q, title) async {
          asked.add(q);
          return yes;
        };

        await expectLater(t.nb.delete(t.a), throwsA(isA<Object>()));
        expect(asked, [UserQuestion.deleteHeldAiWrite]);
        expect(t.file.existsSync(), isTrue, reason: 'not confirmed: the page stays');
        expect(t.entry.readAsBytesSync(), t.entryBytes);

        yes = true;
        await t.nb.delete(t.a);
        expect(asked, hasLength(2), reason: 'asked once per delete');
        expect(t.file.existsSync(), isFalse);
        expect(entryFiles(), isEmpty);
        expect(t.nb.heldAiWrites, isEmpty);
      });

      test('its page moved since: deleting the page still asks, and the write goes with it', () async {
        final t = await damaged();
        final b = await t.nb.addBinder(folder.path);
        await t.nb.moveToLocation(t.a, binderPath: b.path);
        expect(t.entry.readAsBytesSync(), t.entryBytes, reason: 'the move leaves it alone');
        final asked = <UserQuestion>[];
        t.nb.questioner = (q, title) async {
          asked.add(q);
          return true;
        };

        await t.nb.delete(t.a);

        expect(asked, [UserQuestion.deleteHeldAiWrite]);
        expect(entryFiles(), isEmpty);
        expect(t.nb.heldAiWrites, isEmpty);
      });

      test('its page moved, and the drive of the old folder stops: it is not read synchronously, and the write stays', () async {
        final t = await damaged();
        final b = await t.nb.addBinder(folder.path);
        await t.nb.moveToLocation(t.a, binderPath: b.path);
        t.nb.questioner = (q, title) async => true;
        final rec = t.nb.recoveryStoreForTest!;
        // New edits that wait end the look, so nothing says that it doesn't answer.
        final io = _StoppedPath(t.file.path, () => unawaited(rec.transaction(edits: true, (tx) async {})));
        t.nb.syncHook = (point, path) async {
          if (point == 'delete-before-unlink') io.stopped = true;
        };

        await IOOverrides.runWithIOOverrides(() => t.nb.delete(t.a), io);

        expect((io.asked, io.blocked), (1, 0));
        expect(t.entry.readAsBytesSync(), t.entryBytes);
      });

      test('its page moved before a restart: nothing says so any more, so the write stays and nothing is asked', () async {
        final t = await damaged();
        final b = await t.nb.addBinder(folder.path);
        await t.nb.moveToLocation(t.a, binderPath: b.path);
        final again = await restart(t.nb);
        await replay(again);
        final asked = <UserQuestion>[];
        again.questioner = (q, title) async {
          asked.add(q);
          return true;
        };

        await again.delete(t.a);

        expect(asked, isEmpty);
        expect(t.entry.readAsBytesSync(), t.entryBytes);
        expect(reasons(again), [damagedReason], reason: 'its own Delete is still there');
        again.questioner = (q, title) async => true;
        expect(await again.deleteHeldAiWrite(again.heldAiWrites.single.gen), isTrue);
        expect(entryFiles(), isEmpty);
      });

      // V-1: what was agreed to is looked at again before it goes.
      for (final (moment, late) in [('while the question is open', false), ('after the answer, before the page goes', true)]) {
        test('its page moved, and a file of it is back in the old folder $moment: the write stays, and the user is told', () async {
          final t = await damaged();
          final old = t.file.readAsBytesSync();
          final b = await t.nb.addBinder(folder.path);
          await t.nb.moveToLocation(t.a, binderPath: b.path);
          final notices = <String>[];
          final sub = t.nb.attachmentNotices.listen(notices.add);
          addTearDown(sub.cancel);
          final asked = <UserQuestion>[];
          t.nb.questioner = (q, title) async {
            asked.add(q);
            if (!late) t.file.writeAsBytesSync(old);
            return true;
          };
          t.nb.syncHook = (point, path) async {
            if (late && point == 'delete-before-unlink') t.file.writeAsBytesSync(old);
          };

          await t.nb.delete(t.a);
          await pumpEventQueue();

          expect(asked, [UserQuestion.deleteHeldAiWrite]);
          expect(File('${b.path}${Platform.pathSeparator}${t.a}.canvas').existsSync(), isFalse, reason: 'the page is deleted');
          expect(t.file.readAsBytesSync(), old);
          expect(t.entry.readAsBytesSync(), t.entryBytes);
          expect(notices, contains(contains("couldn't be deleted")));
        });
      }

      test('a page whose changes were saved while the question was open: the page on screen since is not dropped with it', () async {
        final store = _SyncingStore(pages);
        final nb = make(store: store, recovery: recDir(), saveDelay: const Duration(hours: 1));
        await nb.load();
        final other = nb.currentId!;
        final a = await nb.createPage();
        await nb.flush();
        expect(await opensEditable(nb, a), isTrue);
        store.failWrites = const FileSystemException('disk full');
        nb.current!.insertBox(box('typed', text: 'typed just now'));
        await nb.flush();
        expect(nb.trouble.isTrouble, isTrue);
        final asked = <UserQuestion>[];
        nb.questioner = (q, title) async {
          asked.add(q);
          if (asked.length > 1) return true;
          store.failWrites = null;
          await nb.retrySave();
          await nb.open(other);
          nb.current!.insertBox(box('elsewhere', text: 'typed on another page'));
          return true;
        };

        await nb.delete(a);
        await nb.flush();

        expect(asked, [UserQuestion.deleteKept]);
        expect(File('${pages.path}/$a.canvas').existsSync(), isFalse);
        expect(File('${pages.path}/$other.canvas').readAsStringSync(), contains('typed on another page'));
      });

      test('deleting its page with waiting edits asks one question that names both', () async {
        final t = await damaged();
        final base = readPage(utf8.decode(t.file.readAsBytesSync()));
        final out = await t.nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, pages.path);
        expect(out.kind, KeepKind.kept, reason: out.why);
        final asked = <UserQuestion>[];
        t.nb.questioner = (q, title) async {
          asked.add(q);
          return false;
        };

        await expectLater(t.nb.delete(t.a), throwsA(isA<Object>()));

        expect(asked, [UserQuestion.deleteKeptAndHeldAiWrite]);
        expect(t.file.existsSync(), isTrue);
      });

      // R-1: the answer covers what was there when it was asked.
      for (final revoked in [false, true]) {
        test('an edit that goes to recovery as the page closes is asked about again (${revoked ? 'a withdrawn write' : 'a damaged marker'} was agreed to)', () async {
          final t = await kept();
          if (revoked) {
            await service.revoke(t.codeId);
          } else {
            damage(entryFiles().single);
          }
          await folderBack(t.nb, t.file, t.bytes);
          await replayPass(t.nb, t.a);
          final held = entryFiles().single;
          final heldBytes = held.readAsBytesSync();
          expect(await opensEditable(t.nb, t.a), isTrue);
          final asked = <UserQuestion>[];
          var second = false;
          t.nb.questioner = (q, title) async {
            asked.add(q);
            return asked.length.isOdd || second;
          };
          t.store.failWrites = const FileSystemException('disk full');
          t.nb.current!.insertBox(box('typed', text: 'typed just now'));

          await expectLater(t.nb.delete(t.a), throwsA(isA<LeaveCancelled>()));

          expect(asked, [UserQuestion.deleteHeldAiWrite, UserQuestion.deleteKeptAndHeldAiWrite]);
          expect(t.file.readAsBytesSync(), t.bytes, reason: 'the page stays');
          expect(held.readAsBytesSync(), heldBytes);
          expect(
            t.nb.recoveryStoreForTest!.entriesOfPage(t.a).where((e) => e.ai == null).single.page.node('typed'),
            isNotNull,
            reason: 'the edit is kept',
          );

          // Everything is there when it is asked now: one question.
          asked.clear();
          t.store.failWrites = null;
          await t.nb.createPage(); // the other page went with the folder
          second = true;
          await t.nb.delete(t.a);
          expect(asked, [UserQuestion.deleteKeptAndHeldAiWrite]);
          expect(t.file.existsSync(), isFalse);
          expect(entryFiles(), isEmpty);
        });
      }

      // R-2: only what is kept for the page in its own folder goes with it (0184).
      for (final (what, ai) in [
        ('a folder that holds another binder', true),
        ('a folder with no binder file', true),
        ('a folder that is not in the notebook', true),
        ('a binder that has the same page as well', true),
        ('a folder that holds another binder', false),
      ]) {
        test('deleting a page leaves ${ai ? 'a damaged AI write' : 'an edit'} kept for $what alone, and asks nothing', () async {
          final nb = make(recovery: recDir());
          await nb.load();
          final sep = Platform.pathSeparator;
          final first = await nb.addBinder(folder.path);
          final a = await nb.createPage(binderPath: first.path);
          await nb.createPage(); // a is closed now
          await nb.flush();
          final page = File('${folder.path}$sep$a.canvas');
          final text = page.readAsStringSync();
          final elsewhere = await Directory('${root.path}${sep}Second').create();
          Future<File> keepFor(String where) async {
            final kept = readPage(text);
            await nb.recoveryStoreForTest!.write(
              folder: where,
              page: kept.withMeta(kept.meta.withTitle('kept')),
              baseText: text,
              time: DateTime.utc(2026),
              ai: ai ? const RecoveryAiOrigin(code: 'c', hash: 'h', box: 'ba', mode: 'replace') : null,
            );
            final entry = entryFiles().single;
            if (ai) damage(entry);
            return entry;
          }

          final File entry, deletes;
          final copy = File('${elsewhere.path}$sep$a.canvas');
          switch (what) {
            case 'a folder that is not in the notebook':
              entry = await keepFor(elsewhere.path);
              deletes = page;
            case 'a binder that has the same page as well':
              copy.writeAsStringSync(text);
              final other = await nb.addBinder(elsewhere.path);
              expect(nb.binderOfPage(a), first.path);
              entry = await keepFor(other.path);
              deletes = page;
            default:
              // The page was never seen to leave this folder: it can't be read as this binder's now.
              final other = await nb.addBinder(elsewhere.path);
              entry = await keepFor(other.path);
              final marker = File('${elsewhere.path}$sep$binderFileName');
              if (what == 'a folder with no binder file') {
                await userDelete(marker);
              } else {
                marker.writeAsStringSync(Binder.create(title: 'Other', color: binderPalette[1]).write());
              }
              await nb.checkBinderFile(marker.path);
              deletes = page;
          }
          await replay(nb);
          final bytes = entry.readAsBytesSync();
          final asked = <UserQuestion>[];
          nb.questioner = (q, title) async {
            asked.add(q);
            return true;
          };

          await nb.delete(a);

          expect(deletes.existsSync(), isFalse, reason: 'the page is deleted');
          expect(asked, isEmpty);
          expect(entry.readAsBytesSync(), bytes);
          if (ai) expect(reasons(nb), [damagedReason]);
        });
      }

      // V-1: a page file that is absent from the other folder is no evidence of a move (0124).
      for (final ai in [true, false]) {
        for (final back in [true, false]) {
          test('deleting a page while the copy in another binder is absent${back ? ', and back before an answer' : ' throughout'}: ${ai ? 'a damaged AI write' : 'an edit'} kept for that binder stays, and nothing is asked', () async {
            final nb = make(recovery: recDir());
            await nb.load();
            final sep = Platform.pathSeparator;
            final first = await nb.addBinder(folder.path);
            final a = await nb.createPage(binderPath: first.path);
            await nb.createPage(); // a is closed now
            await nb.flush();
            final page = File('${folder.path}$sep$a.canvas');
            final text = page.readAsStringSync();
            final elsewhere = await Directory('${root.path}${sep}Second').create();
            final copy = File('${elsewhere.path}$sep$a.canvas')..writeAsStringSync(text);
            final other = await nb.addBinder(elsewhere.path);
            expect(nb.binderOfPage(a), first.path);
            await replay(nb);
            final kept = readPage(text);
            await nb.recoveryStoreForTest!.write(
              folder: other.path,
              page: kept.withMeta(kept.meta.withTitle('kept')),
              baseText: text,
              time: DateTime.utc(2026),
              ai: ai ? const RecoveryAiOrigin(code: 'c', hash: 'h', box: 'ba', mode: 'replace') : null,
            );
            final entry = entryFiles().single;
            if (ai) {
              damage(entry);
              await replay(nb);
              expect(reasons(nb), [damagedReason]);
            }
            final bytes = entry.readAsBytesSync();
            await userDelete(copy); // a sync client replacing it
            final asked = <UserQuestion>[];
            nb.questioner = (q, title) async {
              asked.add(q);
              if (back) copy.writeAsStringSync(text);
              return true;
            };

            await nb.delete(a);

            expect(page.existsSync(), isFalse, reason: 'the page is deleted');
            expect(entry.existsSync(), isTrue);
            expect(entry.readAsBytesSync(), bytes);
            expect(asked, isEmpty);
            if (ai) expect(reasons(nb), [damagedReason]);
          });
        }
      }

      // R-5: Delete says so when the entry is still there.
      for (final (what, change) in [
        ('can no longer be read', (File f) => f.writeAsStringSync('not an entry')),
        (
          'holds another generation',
          (File f) => f.writeAsStringSync(jsonEncode({...jsonDecode(f.readAsStringSync()) as Map, 'time': '2026-01-01T00:00:00.000Z'})),
        ),
      ]) {
        test('Delete on a withdrawn write whose entry $what: it is kept, the user is told, and the list follows the file', () async {
          final t = await kept();
          await service.revoke(t.codeId);
          await folderBack(t.nb, t.file, t.bytes);
          await replayPass(t.nb, t.a);
          final entry = entryFiles().single;
          final h = t.nb.heldAiWrites.single;
          late List<int> bytes;
          t.nb.questioner = (q, title) async {
            change(entry);
            bytes = entry.readAsBytesSync();
            return true;
          };

          await expectLater(
            t.nb.deleteHeldAiWrite(h.gen),
            throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains("wasn't deleted"))),
          );

          expect(entry.readAsBytesSync(), bytes);
          expect([for (final w in t.nb.heldAiWrites) w.gen], isNot(contains(h.gen)));
          expect(t.nb.heldAiWrites.length + t.nb.recoveryDamaged.length, 1, reason: 'still listed, as the file is now');
        });
      }

      // 2026-12-23 run-diff R-3: the same text, base and time under another authority is not what was confirmed.
      void otherAuthority(File f, bool present) {
        final json = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        final ai = json.remove('ai') as Map<String, dynamic>;
        if (present) json['ai'] = {...ai, 'code': 'another'};
        f.writeAsStringSync(jsonEncode(json));
      }

      for (final present in [true, false]) {
        test('Delete on a withdrawn write whose entry ${present ? 'holds another authority' : 'lost its authority'} meanwhile: its content is kept, and the user is told', () async {
          final t = await kept();
          await service.revoke(t.codeId);
          await folderBack(t.nb, t.file, t.bytes);
          await replay(t.nb);
          final entry = entryFiles().single;
          t.nb.questioner = (q, title) async {
            otherAuthority(entry, present);
            return true;
          };

          await expectLater(
            t.nb.deleteHeldAiWrite(t.nb.heldAiWrites.single.gen),
            throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('has changed'))),
          );

          if (present) {
            expect(jsonDecode(entryFiles().single.readAsStringSync())['ai']['code'], 'another');
          } else {
            await replayAll(t.nb); // an ordinary kept edit now: it lands
            expect(textIn(t.file.readAsBytesSync()), 'new');
          }
        });
      }

      // The delete that waits for the lock remembers what was agreed to.
      for (final (what, change) in <(String, void Function(File)?)>[
        ('is as it was: it goes', null),
        ('holds another authority: it is kept', (f) => otherAuthority(f, true)),
        ('is an ordinary edit: it is kept', (f) => otherAuthority(f, false)),
      ]) {
        test('deleting a page and its withdrawn write without the recovery lock, whose entry, once it is back, $what', () async {
          final lock = _SwitchLock(File('${root.path}/recovery.lock'));
          final t = await kept(lock: lock);
          final entry = entryFiles().single;
          await service.revoke(t.codeId);
          await folderBack(t.nb, t.file, t.bytes);
          await t.nb.recoverNowForTest();
          t.nb.questioner = (q, title) async => lock.broken = true;
          await t.nb.delete(t.a);
          expect(t.file.existsSync(), isFalse, reason: 'the page is deleted');
          expect(entry.existsSync(), isTrue, reason: 'nothing is deleted without the lock');

          change?.call(entry);
          final bytes = entry.readAsBytesSync();
          lock.broken = false;
          await t.nb.checkFolders();
          await t.nb.recoverNowForTest();
          await t.nb.recoverNowForTest();

          expect(entry.existsSync(), change != null);
          if (change != null) expect(entry.readAsBytesSync(), bytes);
        });
      }

      test('a delete that waited for the lock takes the entry agreed to, not one of the same edits with another authority', () async {
        final lock = _SwitchLock(File('${root.path}/recovery.lock'));
        final t = await kept(lock: lock);
        final entry = entryFiles().single;
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        await t.nb.recoverNowForTest();
        t.nb.questioner = (q, title) async => lock.broken = true;
        await t.nb.delete(t.a);

        final other = entry.copySync(entry.path.replaceFirst('.entry', '_dup2.entry'));
        otherAuthority(other, true);
        final bytes = other.readAsBytesSync();
        lock.broken = false;
        await t.nb.checkFolders();
        await t.nb.recoverNowForTest();
        await t.nb.recoverNowForTest();

        expect(entry.existsSync(), isFalse);
        expect(other.readAsBytesSync(), bytes);
      });

      // The same two entries, listed before the lock is back, so that each step
      // below is the first to delete what waits. With [undo] the page is back.
      Future<({Notebook nb, String a, File entry, File other, List<int> bytes, BinderSection binder})> bothListed({required bool undo}) async {
        final lock = _SwitchLock(File('${root.path}/recovery.lock'));
        final t = await kept(lock: lock);
        final binder = await t.nb.addBinder(folder.path);
        final entry = entryFiles().single;
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        await t.nb.recoverNowForTest();
        t.nb.questioner = (q, title) async => lock.broken = true;
        final deleted = await t.nb.delete(t.a);
        if (undo) await t.nb.undoDelete(deleted);
        final other = entry.copySync(entry.path.replaceFirst('.entry', '_dup2.entry'));
        otherAuthority(other, true);
        final bytes = other.readAsBytesSync();
        await t.nb.refreshRecoveryIndexForTest();
        final rec = t.nb.recoveryStoreForTest!;
        expect([for (final e in rec.landedEntries) e.file.uri.pathSegments.last], [entry.uri.pathSegments.last]);
        expect({for (final e in rec.entriesOfPage(t.a)) e.gen}, hasLength(1), reason: 'one generation');
        expect(rec.entriesOfPage(t.a), hasLength(2));
        lock.broken = false;
        return (nb: t.nb, a: t.a, entry: entry, other: other, bytes: bytes, binder: binder);
      }

      test('a quit deletes the entry that waited for the lock, not one of the same edits with another authority', () async {
        final t = await bothListed(undo: false);
        expect(await t.nb.prepareToExit(), isTrue);
        expect(t.entry.existsSync(), isFalse);
        expect(t.other.readAsBytesSync(), t.bytes);
      });

      test('opening the page deletes the entry that waited for the lock, not one of the same edits with another authority', () async {
        final t = await bothListed(undo: true);
        await t.nb.open(t.a);
        expect(t.entry.existsSync(), isFalse);
        expect(t.other.readAsBytesSync(), t.bytes);
      });

      test('moving the page deletes the entry that waited for the lock, not one of the same edits with another authority', () async {
        final t = await bothListed(undo: true);
        // The binder holds an entry of the page already, so an AI write waits in place.
        final e = t.nb.recoveryStoreForTest!.entriesOfPage(t.a).first;
        await t.nb.recoveryStoreForTest!.write(
          folder: folder.path,
          page: e.page,
          baseText: e.baseText,
          time: DateTime.utc(2026),
          ai: const RecoveryAiOrigin(code: 'c', hash: 'h', box: 'ba', mode: 'replace'),
        );
        await t.nb.moveToLocation(t.a, binderPath: t.binder.path);
        expect(File('${folder.path}/${t.a}.canvas').existsSync(), isTrue, reason: 'the page moved');
        expect(t.entry.existsSync(), isFalse);
        expect(t.other.readAsBytesSync(), t.bytes);
      });

      // 2026-12-30 verification R-8: an AI write and an ordinary entry of the same
      // edits, base and time have one generation. [ordinary]: the keys added to
      // the ordinary one. The AI entry is in the first slot with [aiFirst].
      ({File ai, File ordinary}) twins(Map<String, Object?> ordinary, {required bool aiFirst}) {
        final first = entryFiles().single;
        final second = first.copySync(first.path.replaceFirst('.entry', '_dup2.entry'));
        final o = aiFirst ? second : first;
        final json = (jsonDecode(o.readAsStringSync()) as Map<String, dynamic>)..remove('ai');
        o.writeAsStringSync(jsonEncode({...json, ...ordinary}));
        return (ai: aiFirst ? first : second, ordinary: o);
      }

      // Lists the folder and marks the ordinary twin done, as a delete that
      // failed leaves it: in the index and on disk.
      Future<void> markOrdinaryDone(Notebook nb) async {
        await nb.refreshRecoveryIndexForTest();
        final rec = nb.recoveryStoreForTest!;
        RecoveryEntry ordinary() => rec.indexEntries.singleWhere((e) => e.ai == null);
        expect(await rec.writeLandedMark(ordinary(), const RecoveryLanded.done()), LandedMarkOutcome.published);
        rec.markLanded(ordinary().gen);
        expect(ordinary().isDone, isTrue);
      }

      for (final aiFirst in [false, true]) {
        final slot = aiFirst ? 'after' : 'before';

        test('a done entry $slot a withdrawn write of the same generation, after a restart: the deleted page stays gone', () async {
          final t = await kept();
          await service.revoke(t.codeId);
          final e = twins({'landed': {'done': true}}, aiFirst: aiFirst);
          final bytes = e.ai.readAsBytesSync();
          pages.createSync(recursive: true); // the folder is back, the page file is not

          final again = await restart(t.nb);
          await again.recoverNowForTest();
          await again.recoverNowForTest();

          expect(t.file.existsSync(), isFalse, reason: 'a done entry is never replayed');
          expect(e.ordinary.existsSync(), isFalse, reason: 'it is only deleted');
          expect(e.ai.readAsBytesSync(), bytes);
          expect(again.heldAiWrites, hasLength(1));
        });

        for (final (what, keys, text) in <(String, Map<String, Object?> Function(String), String?)>[
          ('a waiting entry', (_) => const {}, 'new'),
          ('a settled entry', (page) => {'landed': {'out': page}}, 'old'),
          ('a superseded entry', (page) => {'landed': {'out': page, 'superseded': true}}, 'old'),
          (
            'a merged copy',
            (_) => {
              'consumed': {
                'copyTime': 1,
                'own': {'deleted': <String>[], 'resolved': <String, Object?>{}, 'dismissed': <String>[]},
              },
            },
            null,
          ),
        ]) {
          test('$what $slot a withdrawn write of the same generation lands or goes alone', () async {
            final t = await kept();
            await service.revoke(t.codeId);
            final e = twins(keys(utf8.decode(t.bytes)), aiFirst: aiFirst);
            final bytes = e.ai.readAsBytesSync();
            pages.createSync(recursive: true);
            t.file.writeAsBytesSync(t.bytes);

            final again = await restart(t.nb);
            for (var i = 0; i < 3; i++) {
              await again.recoverNowForTest();
              await again.recheckConsumedCopiesForTest();
            }

            if (text != null) {
              expect(textIn(t.file.readAsBytesSync()), text);
              expect(e.ordinary.existsSync(), isFalse);
            }
            expect(e.ai.readAsBytesSync(), bytes, reason: 'neither marked nor deleted');
            expect(again.heldAiWrites, hasLength(1));
          });
        }

        test('an entry whose mark can\'t be read, $slot an AI write of the same generation: only that entry waits', () async {
          final t = await kept();
          final e = twins({'landed': {'out': utf8.decode(t.bytes), 'theirs': 'no page'}}, aiFirst: aiFirst);
          final bytes = e.ordinary.readAsBytesSync();
          pages.createSync(recursive: true);
          t.file.writeAsBytesSync(t.bytes);

          final again = await restart(t.nb);
          await until(() => !e.ai.existsSync(), what: 'the AI write to land', within: const Duration(seconds: 30) * realIoScale);

          expect(textIn(t.file.readAsBytesSync()), 'new');
          expect(e.ordinary.readAsBytesSync(), bytes);
          expect(again.heldAiWrites, isEmpty);
        });

        test('a keep of a closed page deletes the done entry $slot a withdrawn write of the same generation, not the write', () async {
          final t = await kept();
          await service.revoke(t.codeId);
          final e = twins(const {}, aiFirst: aiFirst);
          final bytes = e.ai.readAsBytesSync();
          final base = readPage(utf8.decode(t.bytes));
          await markOrdinaryDone(t.nb);

          final k = await t.nb.keepClosedForTest(base, base, pages.path);

          expect(k.kind, KeepKind.kept);
          expect(e.ai.readAsBytesSync(), bytes);
          expect(entryFiles(), hasLength(2), reason: 'the write and the kept page');
          expect(entryFiles().where((f) => f.readAsStringSync().contains('"done":true')), isEmpty);
        });

        test('a keep of the open page deletes the done entry $slot a withdrawn write of the same generation, not the write', () async {
          final t = await kept();
          await service.revoke(t.codeId);
          await folderBack(t.nb, t.file, t.bytes);
          expect(await opensEditable(t.nb, t.a), isTrue);
          // The done entry is one this window kept itself.
          final write = entryFiles().single;
          final ai = (jsonDecode(write.readAsStringSync()) as Map<String, dynamic>)['ai'];
          write.deleteSync();
          t.store.failWrites = const FileSystemException('denied');
          t.nb.current!.insertBox(box('by', text: 'mine'));
          await t.nb.flush();
          final own = entryFiles().single;
          own.writeAsStringSync(jsonEncode({...jsonDecode(own.readAsStringSync()) as Map<String, dynamic>, 'ai': ai}));
          final e = twins(const {}, aiFirst: aiFirst);
          final bytes = e.ai.readAsBytesSync();
          await markOrdinaryDone(t.nb);
          t.nb.current!.insertBox(box('bz', text: 'mine'));
          await t.nb.flush();

          expect(e.ai.readAsBytesSync(), bytes);
          expect(entryFiles(), hasLength(2), reason: 'the write and the kept edit');
          expect(entryFiles().where((f) => f.readAsStringSync().contains('"done":true')), isEmpty);
          t.store.failWrites = null;
        });
      }

      test('discarding the changes of the open page deletes the entry this window kept, not a withdrawn write of the same generation', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        expect(await opensEditable(t.nb, t.a), isTrue);
        final write = entryFiles().single;
        final ai = (jsonDecode(write.readAsStringSync()) as Map<String, dynamic>)['ai'];
        write.deleteSync();
        t.store.failWrites = const FileSystemException('denied');
        t.nb.current!.insertBox(box('by', text: 'mine'));
        await t.nb.flush();
        final own = entryFiles().single;
        final twin = own.copySync(own.path.replaceFirst('.entry', '_dup2.entry'));
        twin.writeAsStringSync(jsonEncode({...jsonDecode(twin.readAsStringSync()) as Map<String, dynamic>, 'ai': ai}));
        final bytes = twin.readAsBytesSync();
        await t.nb.refreshRecoveryIndexForTest();
        await t.nb.discardChanges();
        t.store.failWrites = null;

        expect(own.existsSync(), isFalse);
        expect(twin.readAsBytesSync(), bytes);
      });

      test('moving a page with two withdrawn writes of one generation: neither is lost, each under its own authority', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        final first = entryFiles().single;
        final other = first.copySync(first.path.replaceFirst('.entry', '_dup2.entry'));
        otherAuthority(other, true);
        List<String> held() => [for (final f in entryFiles()) jsonEncode((jsonDecode(f.readAsStringSync()) as Map)['ai'])]..sort();
        final before = held();
        expect(before.toSet(), hasLength(2));
        await folderBack(t.nb, t.file, t.bytes);
        await t.nb.recoverNowForTest();
        final binder = await t.nb.addBinder((Directory('${root.path}/Other')..createSync()).path);
        await t.nb.moveToLocation(t.a, binderPath: binder.path);
        await t.nb.recoverNowForTest();
        await t.nb.recoverNowForTest();

        expect(File('${root.path}/Other/${t.a}.canvas').existsSync(), isTrue, reason: 'the page moved');
        expect(held(), before);
        expect(t.nb.heldAiWrites, hasLength(2));
      });

      // Two AI writes of one generation under two authorities, both withdrawn.
      for (final second in [false, true]) {
        for (final add in [true, false]) {
          test('${add ? 'Add to the page' : 'Delete'} on the ${second ? 'second' : 'first'} of two withdrawn writes of one generation takes that one alone', () async {
            final t = await kept();
            await service.revoke(t.codeId);
            final first = entryFiles().single;
            final other = first.copySync(first.path.replaceFirst('.entry', '_dup2.entry'));
            otherAuthority(other, true);
            await folderBack(t.nb, t.file, t.bytes);
            await t.nb.recoverNowForTest();
            expect(t.nb.heldAiWrites, hasLength(2));
            expect({for (final h in t.nb.heldAiWrites) h.gen}, hasLength(2), reason: 'each has a name of its own');
            final chosen = second ? other : first, left = second ? first : other;
            final bytes = left.readAsBytesSync();
            final at = [for (final e in t.nb.recoveryStoreForTest!.indexEntries) e.file.path].indexOf(chosen.path);
            final gen = t.nb.heldAiWrites[at].gen;

            if (add) {
              await t.nb.addHeldAiWrite(gen);
              await until(() => !chosen.existsSync(), what: 'the added write to land', within: const Duration(seconds: 30) * realIoScale);
              await t.nb.recoverNowForTest();
              expect(textIn(t.file.readAsBytesSync()), 'new');
            } else {
              t.nb.questioner = (q, title) async => true;
              expect(await t.nb.deleteHeldAiWrite(gen), isTrue);
              expect(chosen.existsSync(), isFalse);
            }

            expect(left.readAsBytesSync(), bytes);
            expect(t.nb.heldAiWrites, hasLength(1));
          });
        }
      }

      for (final relisted in [false, true]) {
        test('deleting a page whose withdrawn write holds another authority since it was agreed to${relisted ? ', and was listed again' : ''}: it is kept', () async {
          final t = await kept();
          final entry = entryFiles().single;
          await service.revoke(t.codeId);
          await folderBack(t.nb, t.file, t.bytes);
          await replay(t.nb);
          late List<int> bytes;
          var asked = 0;
          t.nb.questioner = (q, title) async {
            if (++asked > 1) return false;
            otherAuthority(entry, true);
            bytes = entry.readAsBytesSync();
            if (relisted) await replay(t.nb);
            return true;
          };

          if (relisted) {
            await expectLater(t.nb.delete(t.a), throwsA(isA<LeaveCancelled>()));
            expect(asked, 2, reason: 'asked about what is there now');
          } else {
            await t.nb.delete(t.a);
          }

          expect(entry.readAsBytesSync(), bytes);
        });
      }
      for (final marker in [false, true]) {
        test('deleting a page whose ${marker ? 'damaged' : 'withdrawn'} write changed since it was agreed to: it is kept, and the user is told', () async {
          final t = await kept();
          final entry = entryFiles().single;
          if (marker) {
            damage(entry);
          } else {
            await service.revoke(t.codeId);
          }
          await folderBack(t.nb, t.file, t.bytes);
          await replayPass(t.nb, t.a);
          final told = <String>[];
          final sub = t.nb.attachmentNotices.listen(told.add);
          t.nb.questioner = (q, title) async {
            entry.writeAsStringSync('not an entry');
            return true;
          };

          await t.nb.delete(t.a);
          await Future<void>.delayed(Duration.zero);
          await sub.cancel();

          expect(t.file.existsSync(), isFalse);
          expect(entry.readAsStringSync(), 'not an entry');
          expect(told, contains(contains("couldn't be deleted")));
        });
      }

      testWidgets('the row has its sentence and only Delete', (tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        late ({Notebook nb, String a, File file, File entry, List<int> entryBytes}) t;
        await tester.runAsync(() async => t = await damaged());
        await tester.pumpWidget(MaterialApp(home: Home(notebook: t.nb)));
        await tester.pump();
        final h = t.nb.heldAiWrites.single;

        expect(find.text('AI write held: "${h.title}"'), findsOneWidget);
        expect(find.byTooltip('AI write to "${h.title}". Held because its AI write details can\'t be read. Delete it.'), findsOneWidget);
        expect(find.byKey(ValueKey('held-ai-write-add-${h.gen}')), findsNothing);
        expect(find.byKey(ValueKey('held-ai-write-delete-${h.gen}')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    });

    group('14. a restart gives the same answer', () {
      test('a held entry (code): the same row, page bytes and editability', () async {
        final t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        await replayPass(t.nb, t.a);
        final live = (rows: reasons(t.nb), page: t.file.readAsBytesSync(), editable: await opensEditable(t.nb, t.a));

        final again = await restart(t.nb);

        expect(reasons(again), live.rows);
        expect(t.file.readAsBytesSync(), live.page);
        expect(await opensEditable(again, t.a), live.editable);
        expect(entryFiles(), hasLength(1));
      });

      test('a held entry (target): the same row, page bytes and editability', () async {
        final t = await kept();
        await folderBack(t.nb, t.file, utf8.encode(writePage(readPage(utf8.decode(t.bytes)).removeNode('ba'))));
        await replayPass(t.nb, t.a);
        final live = (rows: reasons(t.nb), page: t.file.readAsBytesSync(), editable: await opensEditable(t.nb, t.a));

        final again = await restart(t.nb);

        expect(reasons(again), live.rows);
        expect(t.file.readAsBytesSync(), live.page);
        expect(await opensEditable(again, t.a), live.editable);
      });

      test('an allowed entry replays the same as live', () async {
        final t = await kept();
        final entryBytes = entryFiles().single.readAsBytesSync();
        final entryPath = entryFiles().single.path;
        await folderBack(t.nb, t.file, t.bytes);
        await replayAll(t.nb);
        final live = textIn(t.file.readAsBytesSync());
        expect(entryFiles(), isEmpty);
        // The same world again, replayed by a new notebook at load.
        await t.nb.flush();
        t.nb.dispose();
        opened.remove(t.nb);
        await endedWork(t.nb);
        t.file.writeAsBytesSync(t.bytes);
        File(entryPath).writeAsBytesSync(entryBytes);
        final again = make(store: PageStore(pages), recovery: recDir());
        await again.load();
        await again.flush();
        await replayAll(again);
        expect(textIn(t.file.readAsBytesSync()), live);
        expect(entryFiles(), isEmpty);
        expect(again.heldAiWrites, isEmpty);
      });
    });

    testWidgets('16. the row under "Can\'t open": its text, its tooltip and its two buttons; Delete asks first', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late ({Notebook nb, String a, String code, String codeId, List<int> bytes, File file, _SyncingStore store}) t;
      await tester.runAsync(() async {
        t = await kept();
        await service.revoke(t.codeId);
        await folderBack(t.nb, t.file, t.bytes);
        await replayPass(t.nb, t.a);
      });
      final asked = <UserQuestion>[];
      t.nb.questioner = (q, title) async {
        asked.add(q);
        return false;
      };
      await tester.pumpWidget(MaterialApp(home: Home(notebook: t.nb)));
      await tester.pump();
      final h = t.nb.heldAiWrites.single;

      expect(find.text('AI write held: "${h.title}"'), findsOneWidget);
      expect(find.byTooltip('AI write to "${h.title}". Held because its code was withdrawn. Add it to the page, or delete it.'), findsOneWidget);
      expect(find.text('Add to the page'), findsOneWidget);
      expect(find.byKey(ValueKey('held-ai-write-add-${h.gen}')), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('held-ai-write-delete-${h.gen}')));
      await tester.pump();

      expect(asked, [UserQuestion.discardHeldAiWrite], reason: 'Delete asks first');
      expect(entryFiles(), hasLength(1), reason: 'not confirmed: nothing is deleted');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('16b. a row held for a reason the code is not behind has no Add button; each reason has its sentence', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late ({Notebook nb, String a, String code, String codeId, List<int> bytes, File file, _SyncingStore store}) t;
      await tester.runAsync(() async {
        t = await kept();
        final theirs = utf8.encode(writePage(readPage(utf8.decode(t.bytes)).removeNode('ba')));
        await folderBack(t.nb, t.file, theirs);
        await replayPass(t.nb, t.a);
      });
      await tester.pumpWidget(MaterialApp(home: Home(notebook: t.nb)));
      await tester.pump();
      final h = t.nb.heldAiWrites.single;

      expect(h.reason, 'box deleted');
      expect(find.byTooltip('AI write to "${h.title}". Held because its box was deleted. Delete it.'), findsOneWidget);
      expect(find.byKey(ValueKey('held-ai-write-add-${h.gen}')), findsNothing);
      expect(find.byKey(ValueKey('held-ai-write-delete-${h.gen}')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    test('16c. the sentence and the Add button follow the reason', () {
      HeldAiWrite of(String r) => HeldAiWrite(gen: 'g', pageId: 'p', title: 't', reason: r);
      const sentences = {
        'withdrawn': ('AI write to "t". Held because its code was withdrawn. Add it to the page, or delete it.', true),
        'expired': ('AI write to "t". Held because its code expired. Add it to the page, or delete it.', true),
        'not permitted': ('AI write to "t". Held because its box no longer allows this change. Add it to the page, or delete it.', true),
        'box deleted': ('AI write to "t". Held because its box was deleted. Delete it.', false),
        'type not allowed': ("AI write to \"t\". Held because its box can't be written on this page now. Delete it.", false),
        'box changed': ('AI write to "t". Held because its box has a sync conflict. Delete it.', false),
        'version unreadable': ("AI write to \"t\". Held because its box holds another version that can't be read here. Delete it.", false),
        HeldAiWrite.damagedReason: ("AI write to \"t\". Held because its AI write details can't be read. Delete it.", false),
        'the page was deleted or moved': ('AI write to "t". Held because its page was deleted or moved. Delete it.', false),
      };
      sentences.forEach((reason, want) {
        expect(of(reason).tooltip, want.$1, reason: reason);
        expect(of(reason).canAdd, want.$2, reason: reason);
      });
    });

    test('18a. a held entry does not keep the backoff going', () async {
      final t = await kept();
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);
      await replayPass(t.nb, t.a);
      t.nb.cancelBackoffForTest();
      await replayPass(t.nb, t.a);
      expect(t.nb.heldAiWrites, hasLength(1));
      expect(t.nb.backoffScheduledForTest, isFalse);
    });

    test('18b. an AI entry waiting behind a held entry at its destination does not keep the backoff going', () async {
      final t = await kept();
      // The entry kept for the page (in the folder the page is listed in) becomes a held one: its code is not stored.
      final held = entryFiles().single;
      final json = jsonDecode(held.readAsStringSync()) as Map<String, dynamic>;
      final ai = json['ai'] as Map<String, dynamic>;
      final origin = RecoveryAiOrigin.fromJson(ai)!;
      ai['code'] = 'gone';
      held.writeAsStringSync(jsonEncode(json));
      // An entry with the stored code, keyed to another folder: it waits to be re-keyed behind it.
      folder.createSync(recursive: true);
      await t.nb.addStandaloneFolder(folder.path);
      await RecoveryStore(recDir()).write(
        folder: folder.path,
        page: readPage(json['page'] as String),
        baseText: json['base'] as String?,
        time: DateTime.now(),
        ai: origin,
      );
      expect(entryFiles(), hasLength(2));
      t.nb.cancelBackoffForTest();

      await replayPass(t.nb, t.a);
      await replayPass(t.nb, t.a);

      expect(entryFiles(), hasLength(2), reason: 'both wait where they are');
      expect(t.nb.backoffScheduledForTest, isFalse, reason: 'nothing can change by trying again');
    });

    test('19. a log or poll write of the codes file starts no pass; a change that can move a held entry\'s answer does', () async {
      final t = await kept();
      t.nb.aiPassesForTest = 0;

      service.changed(); // as a log write or a poll does: nothing in the codes changed
      service.changed();
      expect(t.nb.aiPassesForTest, 0, reason: 'no pass for a notification alone');

      await service.revoke(t.codeId);
      expect(t.nb.aiPassesForTest, 1, reason: 'a revoke can hold the entry');
      expect(t.nb.heldAiWrites, hasLength(1));
      service.changed();
      expect(t.nb.aiPassesForTest, 1, reason: 'the same codes again: no pass');
    });

    test('20. Discard kept changes on an unlandable preview deletes the user entry and leaves the AI entry', () async {
      final t = await kept(backoff: const Duration(milliseconds: 20));
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);
      expect(await opensEditable(t.nb, t.a), isTrue);
      t.store.failWrites = const FileSystemException('denied');
      t.nb.current!.insertBox(box('bz', text: 'mine'));
      await t.nb.flush();
      expect(entryFiles(), hasLength(2), reason: 'the AI entry and the kept edit');
      await t.nb.createPage();
      await t.nb.open(t.a);
      await until(() => t.nb.trouble.canDiscardKept, what: 'Discard kept changes');
      t.nb.questioner = (q, title) async => true;

      await discardWhenIdle(t.nb, t.a);

      final left = entryFiles();
      expect(left, hasLength(1));
      expect(jsonDecode(left.single.readAsStringSync()).containsKey('ai'), isTrue, reason: 'the AI write is never discarded here');
      expect(t.nb.heldAiWrites, hasLength(1));
      t.store.failWrites = null;
    });

    test('21. a landed AI write whose page file is gone at settlement is not recreated: the entry is held', () async {
      final t = await kept();
      // The hook goes in before the folder comes back: the folder check can start the replay itself.
      var gone = false;
      t.nb.syncHook = (point, path) async {
        if (point == 'recover-published' && !gone) {
          gone = true;
          File(path).deleteSync();
        }
      };
      await folderBack(t.nb, t.file, t.bytes);

      await replayAll(t.nb, retires: false);
      await until(() => t.nb.heldAiWrites.isNotEmpty, what: 'the hold');

      expect(gone, isTrue);
      expect(t.file.existsSync(), isFalse, reason: 'an AI write never creates a page file');
      expect(reasons(t.nb), ['the page was deleted or moved']);
      expect(entryFiles(), hasLength(1));
    });

    test('22. Discard kept changes on a preview deletes the pending AI entry shown; nothing is published afterwards', () async {
      final t = await kept(backoff: const Duration(milliseconds: 20));
      t.store.failWrites = const FileSystemException('denied');
      await folderBack(t.nb, t.file, t.bytes);
      expect(entryFiles(), hasLength(1));
      expect(t.nb.heldAiWrites, isEmpty, reason: 'the code is valid: pending, not held');
      await t.nb.createPage();
      await t.nb.open(t.a);
      expect(t.nb.trouble.kind, TroubleKind.preview);
      await t.nb.retrySave(); // starts the backoff, which ends in the unlandable preview
      await until(() => t.nb.trouble.canDiscardKept, what: 'Discard kept changes', within: const Duration(seconds: 30) * realIoScale);
      t.nb.questioner = (q, title) async => true;

      await discardWhenIdle(t.nb, t.a);

      expect(entryFiles(), isEmpty, reason: 'the discarded AI write is gone');
      t.store.failWrites = null;
      await replayPass(t.nb, t.a);
      expect(textIn(t.file.readAsBytesSync()), 'old', reason: 'nothing is published');
      await until(() => t.nb.trouble.kind != TroubleKind.preview, what: 'the page to reopen', within: const Duration(seconds: 30) * realIoScale);
      expect(await opensEditable(t.nb, t.a), isTrue);
    });

    // The user's edits before the AI write, and after it over [made]: the box that was
    // added first is gone again.
    for (final (changed, after) in [
      for (final changed in [false, true])
        for (final after in [null, 'the page before the AI write', 'the page with the AI write']) (changed, after),
    ]) {
      test('22a. Discard kept changes, and the user\'s older entry ${changed ? 'has changed' : 'can not be deleted'}: the pending AI write goes and never publishes${after == null ? '' : ', and newer edits over $after stay'}', () async {
        final t = await kept(backoff: const Duration(seconds: 1));
        t.store.failWrites = const FileSystemException('denied');
        await folderBack(t.nb, t.file, t.bytes);
        await idle(t.nb);
        final rec = t.nb.recoveryStoreForTest!;
        final ai = rec.indexEntries.single;
        final before = utf8.decode(t.bytes), added = box('bx', text: 'undone since');
        final older = readPage(before).insertNode(added);
        final first = await rec.write(folder: ai.folder, page: older, baseText: before, time: ai.time.subtract(const Duration(seconds: 1)), freshSlot: true);
        if (after != null) {
          final over = after.endsWith('before the AI write') ? older : ai.page.insertNode(added);
          final newer = NotedPage.fromParts(over.top, over.meta, [for (final n in over.nodes) if (n.id != 'bx') n]).insertNode(box('by', text: 'last'));
          await rec.write(folder: ai.folder, page: newer, baseText: writePage(over), time: ai.time.add(const Duration(seconds: 1)), freshSlot: true);
        }
        final mine = after == null ? 1 : 2;
        await t.nb.createPage();
        await t.nb.open(t.a);
        await t.nb.retrySave();
        await until(() => t.nb.trouble.canDiscardKept, what: 'Discard kept changes', within: const Duration(seconds: 30) * realIoScale);
        t.nb.questioner = (q, title) async {
          if (changed) {
            final json = jsonDecode(first.file.readAsStringSync()) as Map<String, dynamic>;
            first.file.writeAsStringSync(jsonEncode({...json, 'time': first.time.subtract(const Duration(seconds: 1)).toIso8601String()}));
          }
          return true;
        };
        var refused = 0;
        rec.hook = (point) async {
          if (!changed && point == 'delete' && refused++ == 0) throw const FileSystemException('denied');
        };
        String? said;
        for (var i = 0; i < 50 && (said == null || said.startsWith('Noted is still trying')); i++) {
          await until(() => !t.nb.isBusy(t.a), what: 'replays of the page to end');
          said = await t.nb.discardKept().then((_) => 'discarded', onError: (Object e) => (e as NotebookException).message);
        }

        expect(said, startsWith("Couldn't remove"));
        expect([for (final f in entryFiles()) (jsonDecode(f.readAsStringSync()) as Map).containsKey('ai')], List.filled(mine, false), reason: 'the AI write is gone, the edits stay');
        rec.hook = null;
        t.store.failWrites = null;
        final next = await restart(t.nb);
        await replayAll(next);
        final page = t.file.readAsStringSync();
        expect(textIn(t.file.readAsBytesSync()), 'old', reason: 'nothing is published');
        expect(page.contains('undone since'), after == null, reason: 'the box that was added first');
        expect(page.contains('last'), after != null);
        expect(page, isNot(contains('"conflicts"')));
      });
    }

    test('22b. Retry pressed while a replay of the page runs still starts the backoff, which ends in the unlandable preview', () async {
      final t = await kept(backoff: const Duration(seconds: 2) * realIoScale); // longer than the set-up, whose failed writes start it too
      t.store.failWrites = const FileSystemException('denied');
      // The first replay fails and starts the backoff by itself, so the one after it is held open: Retry is pressed
      // while that runs, before the write has failed for as long as the offer takes.
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      var failed = false;
      var reached = false;
      t.store.beforeWrite = () => failed = true;
      t.nb.syncHook = (point, path) async {
        if (point == 'recover-reread' && failed && !reached) {
          reached = true;
          await gate.future;
        }
      };
      final back = folderBack(t.nb, t.file, t.bytes);
      await until(() => reached && t.nb.isBusy(t.a), what: 'the replay to start');
      await t.nb.createPage();
      await t.nb.open(t.a);
      expect(t.nb.trouble.kind, TroubleKind.preview);
      t.nb.cancelBackoffForTest();
      expect(t.nb.backoffScheduledForTest, isFalse);
      // Earlier ticks must not have made it discardable already, so the end state below comes from the press's wait.
      expect(t.nb.trouble.canDiscardKept, isFalse);

      await t.nb.retrySave();

      expect(t.nb.backoffScheduledForTest, isTrue, reason: 'the press leaves a wait running');
      gate.complete();
      await back;
      t.nb.syncHook = null;
      await until(() => t.nb.trouble.canDiscardKept, what: 'Discard kept changes', within: const Duration(seconds: 30) * realIoScale);
      t.store.failWrites = null;
    });

    test('23. deleting a held entry retries one that waited behind it', () async {
      final t = await kept();
      final held = entryFiles().single;
      final json = jsonDecode(held.readAsStringSync()) as Map<String, dynamic>;
      final ai = json['ai'] as Map<String, dynamic>;
      final origin = RecoveryAiOrigin.fromJson(ai)!;
      ai['code'] = 'gone';
      held.writeAsStringSync(jsonEncode(json));
      folder.createSync(recursive: true);
      await t.nb.addStandaloneFolder(folder.path);
      await RecoveryStore(recDir()).write(
        folder: folder.path,
        page: readPage(json['page'] as String),
        baseText: json['base'] as String?,
        time: DateTime.now(),
        ai: origin,
      );
      await replayPass(t.nb, t.a);
      final waiting = entryFiles().where((f) => !samePath(f.path, held.path)).single;
      expect(jsonDecode(waiting.readAsStringSync())['folder'], isPath(folder.path), reason: 'it waits behind the held entry');
      t.nb.questioner = (q, title) async => true;

      expect(await t.nb.deleteHeldAiWrite(t.nb.heldAiWrites.single.gen), isTrue);

      // One listing per check: the replay can add or retire an entry between
      // two listings, and a file can go between listing and reading.
      await until(() {
        final files = entryFiles();
        if (files.length != 1) return false;
        try {
          return !samePath(jsonDecode(files.single.readAsStringSync())['folder'] as String, folder.path);
        } on FileSystemException {
          return false;
        }
      }, what: 'the waiting entry to be re-keyed');
    });

    test('24. an approved entry re-keyed through _twoKeys lands (the approval is carried)', () async {
      final t = await kept();
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);
      await replayPass(t.nb, t.a);
      final b = await t.nb.addBinder(folder.path);
      final base = readPage(utf8.decode(t.bytes));
      final out = await t.nb.keepClosedForTest(base.withMeta(base.meta.withTitle('mine')), base, folder.path);
      expect(out.kind, KeepKind.kept, reason: out.why);
      await t.nb.moveToLocation(t.a, binderPath: b.path);
      expect(entryFiles(), hasLength(2), reason: 'the AI entry waits in place behind the user entry');
      await t.nb.addHeldAiWrite(t.nb.heldAiWrites.single.gen);

      for (var i = 0; i < 6 && entryFiles().isNotEmpty; i++) {
        await replayPass(t.nb, t.a);
      }

      expect(entryFiles(), isEmpty);
      expect(textIn(File('${folder.path}/${t.a}.canvas').readAsBytesSync()), 'new', reason: 'the approved write landed');
    });

    test('25. a code that expires makes the next notification start a pass', () async {
      final t = await kept();
      await service.setExpires(t.codeId, DateTime.now().add(const Duration(milliseconds: 300)));
      t.nb.aiPassesForTest = 0;
      service.changed();
      expect(t.nb.aiPassesForTest, 0);
      await Future<void>.delayed(const Duration(milliseconds: 400));

      service.changed();

      expect(t.nb.aiPassesForTest, 1, reason: 'the answer changed with the clock');
      expect(reasons(t.nb), ['expired']);
    });

    test('26. Add to the page whose page is gone while it leaves: no editor stays frozen', () async {
      final t = await kept();
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);
      expect(await opensEditable(t.nb, t.a), isTrue);
      final h = t.nb.heldAiWrites.single;
      t.nb.current!.insertBox(box('bz', text: 'mine'));
      // The page is no longer open when the leave ends.
      t.store.beforeWrite = () => unawaited(t.nb.createPage().then((_) {}));
      await t.nb.addHeldAiWrite(h.gen);
      final c = t.nb.current;
      expect(c == null || !c.readOnly || t.nb.trouble.kind == TroubleKind.preview, isTrue, reason: 'the shown editor is not left frozen');
    });

    test('27. a pending (not held) AI entry is no foreign entry for the open page: its edit is kept in recovery', () async {
      final t = await kept();
      await service.setWriterPermission('ba', AiWriterPermission.append); // the mode of the entry is not permitted: held
      await folderBack(t.nb, t.file, t.bytes);
      expect(await opensEditable(t.nb, t.a), isTrue);
      expect(reasons(t.nb), ['not permitted']);
      t.store.failWrites = const FileSystemException('denied');
      await service.setWriterPermission('ba', AiWriterPermission.full); // pending again, while the page is open
      expect(t.nb.heldAiWrites, isEmpty);
      t.nb.current!.insertBox(box('bz', text: 'mine'));

      await t.nb.flush();

      expect(t.nb.trouble.kind, TroubleKind.failing, reason: 'the edit is in recovery, not refused');
      expect(entryFiles(), hasLength(2), reason: 'the AI entry and the kept edit');
      t.store.failWrites = null;
    });

    test('28. Discard kept changes refuses when a replay of the page starts while the question is open', () async {
      final t = await kept(backoff: const Duration(milliseconds: 20));
      t.store.failWrites = const FileSystemException('denied');
      await folderBack(t.nb, t.file, t.bytes);
      await t.nb.createPage();
      await t.nb.open(t.a);
      expect(t.nb.trouble.kind, TroubleKind.preview);
      for (var i = 0; i < 40 && !t.nb.trouble.canDiscardKept; i++) {
        await t.nb.retrySave();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(t.nb.trouble.canDiscardKept, isTrue);
      final gate = Completer<void>();
      var reached = false;
      var asked = false;
      t.nb.questioner = (q, title) async {
        // A replay of the page starts and is held while the question is open.
        t.nb.syncHook = (point, path) async {
          if (point == 'recover-reread' && !reached) {
            reached = true;
            await gate.future;
          }
        };
        unawaited(t.nb.recoverNowForTest());
        await until(() => reached, what: 'the replay to start');
        asked = true;
        return true;
      };

      // A background pass running when Discard is chosen refuses before the question; that is not this case, so
      // try again once it ends, until a call gets as far as the question.
      Object? refused;
      for (var i = 0; i < 50 && !asked; i++) {
        await until(() => !t.nb.isBusy(t.a), what: 'replays of the page to end');
        try {
          await t.nb.discardKept();
          refused = null;
        } on NotebookException catch (e) {
          refused = e;
        }
      }
      expect(asked, isTrue, reason: 'a discard got as far as the question');
      expect(refused, isA<NotebookException>(), reason: 'refused after the question');

      expect(entryFiles(), hasLength(1), reason: 'nothing is deleted under the replay');
      gate.complete();
      t.nb.syncHook = null;
      t.store.failWrites = null;
    });

    test('15. an entry without the ai key replays as before, whatever the codes say', () async {
      final t = await kept();
      final entry = entryFiles().single;
      final json = jsonDecode(entry.readAsStringSync()) as Map<String, dynamic>..remove('ai');
      entry.writeAsStringSync(jsonEncode(json));
      await service.revoke(t.codeId);
      await folderBack(t.nb, t.file, t.bytes);

      await replayAll(t.nb);

      expect(textIn(t.file.readAsBytesSync()), 'new');
      expect(entryFiles(), isEmpty);
      expect(t.nb.heldAiWrites, isEmpty);
    });
  });
  // Content revisions (run 2026-12-13-01, task 7): `expect_revision` on a
  // replace is compared with the box as the file holds it, in the same
  // synchronous step as the authorization, on the open page and the closed one.
  group('expect_revision (task 7)', () {
    // As the AI sends it over the link: the request line is parsed, so the
    // tests go through the wire fields.
    AiLinkWriteBox reqRev(
      String boxId,
      String code, {
      String content = 'hello',
      AiLinkMode mode = AiLinkMode.replace,
      String? expect,
    }) =>
        AiLinkRequest.parse(
              jsonEncode({
                'noted': 'ai-link/3',
                'op': 'write_box',
                'code': code,
                'session': 's1',
                'app': 'Claude Code',
                'box': boxId,
                'mode': mode.wire,
                'content': content,
                'expect_revision': ?expect,
              }),
            )
            as AiLinkWriteBox;

    File fileOf(String pageId) => File('${pages.path}/$pageId.canvas');

    // The content revision of box [boxId] in the file of page [pageId].
    String savedRevision(String pageId, [String boxId = 'ba']) =>
        boxContentRevision((readPage(fileOf(pageId).readAsStringSync()).node(boxId)! as BoxRecord).data!.decode());

    String savedText(String pageId, [String boxId = 'ba']) =>
        ((readPage(fileOf(pageId).readAsStringSync()).node(boxId)! as BoxRecord).data!.decode()! as Map)['text']! as String;

    Map<String, Object?> json(AiLinkResponse r) => (jsonDecode(r.encode()) as Map).cast<String, Object?>();

    Future<AiLinkResponse> write(Notebook nb, String code, String mode, String content, {String? expect}) =>
        nb.handleAiLink(reqRev('ba', code, content: content, mode: AiLinkMode.fromWire(mode)!, expect: expect));

    void expectStale(AiLinkResponse r, {String? revision}) {
      expect(r, isA<AiLinkError>(), reason: 'the write was refused');
      expect((r as AiLinkError).wireCode, 'stale');
      expect(aiStaleRevisionIn(r.message), revision, reason: r.message);
    }

    test('open page: a matching revision lands, and the answer names the saved revision', () async {
      final t = await withBox();
      final r = await write(t.nb, t.code, 'replace', 'new', expect: savedRevision(t.a));
      expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
      expect(dataOf(t.nb, 'ba')['text'], 'new');
      expect(json(r)['revision'], savedRevision(t.a), reason: 'the revision of the file, after the flush');
      expect(json(r)['revision'], isNot(matches(RegExp(r'^\s*$'))));
    });

    // A merged conflict copy is retired once the file holds its boxes, or this
    // app's own edits of them, an AI write among them (R-6 of 2026-12-23).
    for (final closed in [false, true]) {
      test('${closed ? 'closed' : 'open'} page: two replaces of a box a merged copy brought: the copy retires, no conflict', () async {
        final nb = make(recovery: Directory('${root.path}/rec-copy')..createSync());
        await nb.load();
        final a = nb.currentId!;
        nb.current!.insertBox(box('bb', text: 'other'));
        await nb.flush();
        final away = await nb.createPage();
        final copy = File('${pages.path}/$a-DESKTOP-ABC.canvas')
          ..writeAsStringSync(writePage(readPage(fileOf(a).readAsStringSync()).insertNode(box('ba', text: 'old'))));
        await nb.checkFile(copy.path);
        expect(savedText(a), 'old');
        expect(nb.consumedCopiesForTest, hasLength(1));
        final code = await issue('ba');
        if (!closed) await nb.open(a);
        for (final text in ['one', 'two']) {
          final r = await write(nb, code, 'replace', text, expect: savedRevision(a));
          expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        }
        await nb.flush();
        if (!closed) await nb.open(away);
        final file = fileOf(a).readAsStringSync();
        await until(() => !nb.isBusy(a), what: 'the page to be free');
        expect(await nb.recheckConsumedCopiesForTest(), isEmpty);
        expect(savedText(a), 'two');
        expect(fileOf(a).readAsStringSync(), file, reason: 'the page is not written again');
        expect(nb.consumedCopiesForTest, isEmpty);
      });
    }

    test('open page: a replace and a replace_ai after an append the AI never saw are stale, and write nothing', () async {
      final t = await withBox();
      final read = savedRevision(t.a);
      expect((await write(t.nb, t.code, 'append', ' more')).ok, isTrue);
      expect(dataOf(t.nb, 'ba')['text'], 'old more');
      final now = savedRevision(t.a);
      expect(now, isNot(read));
      for (final mode in ['replace', 'replace_ai']) {
        expectStale(await write(t.nb, t.code, mode, 'lost update', expect: read), revision: now);
      }
      expect(dataOf(t.nb, 'ba')['text'], 'old more');
      expect(savedText(t.a), 'old more');
    });

    test('open page: unsaved typing is stale, and the answer names no revision', () async {
      final nb = make(saveDelay: const Duration(hours: 1));
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      final read = savedRevision(a);
      // The user types; the autosave has not run.
      nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed'}});
      expect(savedText(a), 'old');

      final r = await write(nb, code, 'replace', 'ai text', expect: read);

      expectStale(r);
      expect((r as AiLinkError).message, aiStaleUnsavedText);
      expect(dataOf(nb, 'ba')['text'], 'typed', reason: 'the typing is kept');
      expect(savedText(a), 'old', reason: 'nothing was saved by the refusal');
    });

    // A sync client puts another version of box 'ba' in the file of page [id];
    // the app is not told (no watcher event is delivered).
    void syncWrites(String id, String text) {
      final disk = readPage(fileOf(id).readAsStringSync());
      final b = disk.node('ba')! as BoxRecord;
      fileOf(id).writeAsStringSync(
        writePage(
          disk.replaceNode(
            b.withContent(
              data: RawJson.encode({'by': 'sync', 'text': text}),
              dataVersion: 1,
              snapshotText: text,
              newRev: 'sync-rev',
            ),
          ),
        ),
      );
    }

    test('open page: the file was replaced before its change is delivered: stale, nothing saved or kept', () async {
      final rec = Directory('${root.path}/rec-open-stale')..createSync();
      final nb = make(recovery: rec);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      final read = savedRevision(a);
      syncWrites(a, 'old plus sync');
      final onDisk = fileOf(a).readAsBytesSync();

      final r = await write(nb, code, 'replace', 'lost update', expect: read);
      await nb.flush();

      expectStale(r, revision: savedRevision(a));
      expect(fileOf(a).readAsBytesSync(), onDisk, reason: 'the other writer\'s file is untouched');
      expect(dataOf(nb, 'ba')['text'], isNot('lost update'), reason: 'the replacement is not on the screen either');
      expect(rec.listSync(), isEmpty, reason: 'nothing kept for recovery');
    });

    test('open page: the file is replaced while the save is under way: the condition is checked again, stale, nothing published', () async {
      final store = _SyncingStore(pages);
      final rec = Directory('${root.path}/rec-open-publish')..createSync();
      final nb = make(store: store, recovery: rec);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      final read = savedRevision(a);
      // The file is replaced after the request's own check of the file, at the
      // save: the save is the first thing to look at it again.
      store.beforeWrite = () => syncWrites(a, 'old plus sync');

      final r = await write(nb, code, 'replace', 'lost update', expect: read);
      await nb.flush();

      expectStale(r, revision: savedRevision(a));
      expect(savedText(a), isNot('lost update'), reason: 'the replacement was never published');
      expect(dataOf(nb, 'ba')['text'], isNot('lost update'));
      expect(rec.listSync(), isEmpty, reason: 'nothing kept for recovery');
    });

    // Runs [f] once, when the page file of [nb] is next read by a check: the
    // wait of the write's own look at the file.
    void onFileRead(Notebook nb, Future<void> Function() f) {
      nb.syncHook = (point, _) async {
        if (point != 'check-read') return;
        nb.syncHook = null;
        await f();
      };
    }

    test('open page: typing during the read of the saved file survives: stale, the typing is not overwritten', () async {
      final store = _SyncingStore(pages);
      final nb = make(store: store, saveDelay: const Duration(hours: 1));
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      final read = savedRevision(a);
      onFileRead(nb, () async {
        nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed meanwhile'}});
      });

      final r = await write(nb, code, 'replace', 'lost update', expect: read);

      expectStale(r);
      expect(dataOf(nb, 'ba')['text'], 'typed meanwhile', reason: 'the typing is kept');
      expect(savedText(a), 'old');
    });

    test('open page: the code revoked during the read of the saved file: refused, nothing written', () async {
      final store = _SyncingStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      final read = savedRevision(a);
      onFileRead(nb, () => service.revoke(stored(code).id));

      final r = await write(nb, code, 'replace', 'lost update', expect: read);

      expect(r, isA<AiLinkError>(), reason: 'the revoked code writes nothing');
      expect(dataOf(nb, 'ba')['text'], 'old');
      expect(savedText(a), 'old');
    });

    test('open page: the file replaced at the save, with the real AI box module: stale, nothing on screen, saved or kept', () async {
      final store = _SyncingStore(pages);
      final rec = Directory('${root.path}/rec-open-ai')..createSync();
      final nb = make(store: store, recovery: rec);
      await nb.load();
      final a = nb.currentId!;
      Map<String, Object?> doc(String text) => {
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
      nb.current!.insertBox(
        BoxRecord.create(
          id: 'ba',
          typeId: aiBoxTypeId,
          dataVersion: 1,
          bounds: const Bounds(40, 40, 200, 80),
          data: RawJson.encode(doc('old')),
          snapshotText: 'old',
          rev: 'r-ba',
        ),
      );
      await nb.flush();
      final code = await service.connect('ba', role: AiCodeRole.writer, label: 'Work chat');
      await service.setWriterPermission('ba', AiWriterPermission.full);
      final read = savedRevision(a);
      late List<int> onDisk;
      store.beforeWrite = () {
        final disk = readPage(fileOf(a).readAsStringSync());
        final b = disk.node('ba')! as BoxRecord;
        // The other writer keeps the box's settings, where the code lives.
        final settings = (b.data!.decode()! as Map)['settings'];
        fileOf(a).writeAsStringSync(
          writePage(
            disk.replaceNode(
              b.withContent(data: RawJson.encode({...doc('old plus sync'), 'settings': ?settings}), dataVersion: 1, snapshotText: 'old plus sync', newRev: 'sync-rev'),
            ),
          ),
        );
        onDisk = fileOf(a).readAsBytesSync();
      };

      final r = await write(nb, code, 'replace', 'lost update', expect: read);
      await nb.flush();

      expectStale(r, revision: savedRevision(a));
      expect(fileOf(a).readAsBytesSync(), onDisk, reason: 'nothing was written: the other writer\'s file is as it was');
      expect(writePage(nb.current!.page), isNot(contains('lost update')), reason: 'the rejected text is not on screen');
      // The box is the file's own record: no conflict made by the merge, and no
      // new revision or device stamp.
      final shown = nb.current!.page.node('ba')! as BoxRecord;
      expect(shown.isConflicted, isFalse, reason: 'no conflict: nobody edited the box');
      expect(nb.current!.hasConflicts, isFalse);
      expect(shown.rev, 'sync-rev', reason: 'the file\'s own revision');
      expect(shown.device, (readPage(fileOf(a).readAsStringSync()).node('ba')! as BoxRecord).device);
      // A fresh notebook over the files shows the same.
      nb.dispose();
      opened.clear();
      final again = make(store: _SyncingStore(pages));
      await again.load();
      await again.open(a);
      final fresh = again.current!.page.node('ba')! as BoxRecord;
      expect(fresh.isConflicted, isFalse);
      expect(fresh.rev, 'sync-rev');
      expect(again.current!.hasConflicts, isFalse);
      expect(rec.listSync(), isEmpty, reason: 'nothing kept for recovery');
    });

    // The open page's replace is published first and shown after (design
    // 2026-12-13-01, revision 3.1): the user's edits of any box, made at any
    // moment of the write, are on the screen and in the file afterwards.
    group('on the open page, published first and then shown', () {
      late Directory rec;

      // The open page `a` with boxes 'ba' (with a full Writer code) and 'bb',
      // saved, and the revision an AI read of 'ba'.
      Future<({Notebook nb, String a, String code, String read, _SyncingStore store})> openTwo({Duration? delay, Duration? leaveLimit}) async {
        rec = Directory('${root.path}/rec-first')..createSync();
        final store = _SyncingStore(pages);
        // The autosave's own delay (500 ms) unless the test sets one.
        final nb = make(store: store, saveDelay: delay ?? const Duration(milliseconds: 500), recovery: rec, leaveLimit: leaveLimit);
        await nb.load();
        final a = nb.currentId!;
        nb.current!.insertBox(box('ba', text: 'old'));
        nb.current!.insertBox(box('bb', text: 'b-old'));
        await nb.flush();
        final code = await issue('ba');
        return (nb: nb, a: a, code: code, read: savedRevision(a), store: store);
      }

      void type(Notebook nb, String id, String text) => nb.current!.replaceBoxData({id: {'by': null, 'text': text}});

      // What a fresh notebook over the same files shows of page [a].
      Future<NotedPage> reloaded(Notebook nb, String a, {bool recovery = false}) async {
        await nb.flush();
        nb.dispose();
        opened.remove(nb);
        final again = make(recovery: recovery ? rec : null);
        await again.load();
        await again.open(a);
        return again.current!.page;
      }

      String textOn(NotedPage page, String id) => ((page.node(id)! as BoxRecord).data!.decode()! as Map)['text']! as String;

      for (final delay in [const Duration(hours: 1), const Duration(milliseconds: 500)]) {
        test('typing in another box before a replace that turns out stale is saved, autosave after $delay', () async {
          final t = await openTwo(delay: delay);
          type(t.nb, 'bb', 'b-typed');
          t.store.beforeWrite = () => syncWrites(t.a, 'old plus sync');

          final r = await write(t.nb, t.code, 'replace', 'lost update', expect: t.read);

          expect(dataOf(t.nb, 'bb')['text'], 'b-typed');
          final now = savedRevision(t.a);
          final after = await reloaded(t.nb, t.a);
          expect(textOn(after, 'bb'), 'b-typed', reason: 'the typing in the other box is saved');
          expect(textOn(after, 'ba'), 'old plus sync');
          expectStale(r, revision: now);
        });
      }

      test('typing in another box while the file changes under the write: stale, the typing is saved', () async {
        final t = await openTwo();
        t.store.beforeWrite = () {
          type(t.nb, 'bb', 'b-typed');
          syncWrites(t.a, 'old plus sync');
        };

        final r = await write(t.nb, t.code, 'replace', 'lost update', expect: t.read);

        final now = savedRevision(t.a);
        final after = await reloaded(t.nb, t.a);
        expect(textOn(after, 'bb'), 'b-typed');
        expect(textOn(after, 'ba'), 'old plus sync');
        expectStale(r, revision: now);
      });

      test('typing in another box while the replace is being written: both are saved', () async {
        final t = await openTwo();
        t.store.pauseBeforeWrite = () async {
          type(t.nb, 'bb', 'b-typed');
          // Longer than the autosave's delay, so its timer runs during the write.
          await Future<void>.delayed(const Duration(milliseconds: 900));
        };

        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);

        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        expect(dataOf(t.nb, 'ba')['text'], 'ai text');
        expect(dataOf(t.nb, 'bb')['text'], 'b-typed');
        final after = await reloaded(t.nb, t.a);
        expect(textOn(after, 'ba'), 'ai text');
        expect(textOn(after, 'bb'), 'b-typed');
      });

      test('typing in the AI box while the replace is being written: stale, the typing stays and is saved', () async {
        final t = await openTwo();
        t.store.pauseBeforeWrite = () async {
          type(t.nb, 'ba', 'user sentence');
          await Future<void>.delayed(const Duration(milliseconds: 900));
        };

        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);

        expectStale(r);
        expect(dataOf(t.nb, 'ba')['text'], 'user sentence');
        final after = await reloaded(t.nb, t.a);
        expect(textOn(after, 'ba'), 'user sentence');
        expect((after.node('ba')! as BoxRecord).isConflicted, isFalse);
      });

      test('typing in the AI box, and the file changes under the write: stale, the sentence and the other version are both kept', () async {
        final t = await openTwo();
        t.store.beforeWrite = () {
          type(t.nb, 'ba', 'old, user sentence');
          syncWrites(t.a, 'old plus sync');
        };

        final r = await write(t.nb, t.code, 'replace', 'lost update', expect: t.read);

        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.stale);
        final after = writePage(await reloaded(t.nb, t.a));
        expect(after, contains('user sentence'));
        expect(after, contains('old plus sync'));
        expect(after, isNot(contains('lost update')));
      });

      test('an append, then a replace naming the revision it returned: the user typed in the box during the append\'s save: stale, the typing is kept', () async {
        final t = await openTwo();
        t.store.pauseBeforeWrite = () async {
          type(t.nb, 'ba', 'old, user sentence');
          await Future<void>.delayed(const Duration(milliseconds: 900));
        };
        final appended = await write(t.nb, t.code, 'append', ' more');
        expect(appended.ok, isTrue, reason: appended is AiLinkError ? appended.message : '');
        final returned = json(appended)['revision']! as String;

        final r = await write(t.nb, t.code, 'replace', 'lost update', expect: returned);

        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.stale);
        expect(dataOf(t.nb, 'ba')['text'], contains('user sentence'), reason: 'the typing is on the screen');
        final after = writePage(await reloaded(t.nb, t.a));
        expect(after, contains('user sentence'), reason: 'and in the file');
        expect(after, isNot(contains('lost update')));
      });

      test('an append, then a replace naming the revision it returned: sync changed the box before the append\'s publish: stale, nothing written', () async {
        final t = await openTwo();
        _Codec.joins = true;
        addTearDown(() => _Codec.joins = false);
        t.store.beforeWrite = () => syncWrites(t.a, 'old plus sync');
        final appended = await write(t.nb, t.code, 'append', ' more');
        expect(appended.ok, isTrue, reason: appended is AiLinkError ? appended.message : '');
        final returned = json(appended)['revision']! as String;
        expect(fileOf(t.a).readAsStringSync(), contains('plus sync'), reason: 'merged into the append');

        final r = await write(t.nb, t.code, 'replace', 'lost update', expect: returned);

        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.stale, reason: r.message);
        expect(writePage(t.nb.current!.page), isNot(contains('lost update')));
        expect(fileOf(t.a).readAsStringSync(), isNot(contains('lost update')));
      });

      test('the box is deleted in the file under the write: no_box, and the refused text is nowhere, also after the next save', () async {
        final t = await openTwo();
        t.store.beforeWrite = () {
          final disk = readPage(fileOf(t.a).readAsStringSync());
          fileOf(t.a).writeAsStringSync(writePage(disk.removeNode('ba')));
        };

        final r = await write(t.nb, t.code, 'replace', 'lost update', expect: t.read);

        expect(writePage(t.nb.current!.page), isNot(contains('lost update')), reason: 'not on the screen');
        type(t.nb, 'bb', 'b-typed');
        await t.nb.flush();
        expect(fileOf(t.a).readAsStringSync(), isNot(contains('lost update')), reason: 'not in the file');
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.noBox);
      });

      test('a stale replace leaves no conflict mark in the page tree', () async {
        final t = await openTwo();
        t.store.beforeWrite = () => syncWrites(t.a, 'old plus sync');
        final r = await write(t.nb, t.code, 'replace', 'lost update', expect: t.read);
        await t.nb.flush();
        expect(t.nb.current!.hasConflicts, isFalse);
        expect(t.nb.hasConflict(t.a), isFalse);
        expectStale(r, revision: savedRevision(t.a));
      });

      test('the code is revoked while the replace waits to be written: refused, nothing changed or kept', () async {
        final t = await openTwo();
        final before = fileOf(t.a).readAsBytesSync();
        t.store.pauseBeforeWrite = () => service.revoke(stored(t.code).id);
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        await t.nb.flush();
        expect(r, isA<AiLinkError>());
        expect(dataOf(t.nb, 'ba')['text'], 'old');
        expect(fileOf(t.a).readAsBytesSync(), before);
        expect(rec.listSync(), isEmpty);
      });

      test('another code is revoked while the replace is written: the replace lands (regression guard)', () async {
        final t = await openTwo();
        final second = await issue('ba', role: AiCodeRole.reader, label: 'Other chat');
        t.store.pauseBeforeWrite = () => service.revoke(stored(second).id);
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        expect(savedText(t.a), 'ai text');
      });

      test('the page is left and its saves are cut off while the replace waits: busy, nothing written', () async {
        final t = await openTwo(leaveLimit: const Duration(milliseconds: 200));
        final other = await t.nb.createPage();
        await t.nb.open(t.a);
        await t.nb.flush();
        final held = Completer<void>();
        final waiting = Completer<void>();
        t.store.pauseBeforeWrite = () {
          waiting.complete();
          return held.future;
        };
        final w = write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        await waiting.future.timeout(const Duration(seconds: 20));
        await t.nb.open(other).timeout(const Duration(seconds: 20));
        held.complete();
        final r = await w.timeout(const Duration(seconds: 20));
        expect((r as AiLinkError).code, AiLinkCode.busy);
        await t.nb.flush();
        expect(savedText(t.a), 'old');
      });

      test('the page is deleted while the replace waits: refused, and the page stays deleted (regression guard)', () async {
        final t = await openTwo();
        final held = Completer<void>();
        final waiting = Completer<void>();
        t.store.pauseBeforeWrite = () {
          waiting.complete();
          return held.future;
        };
        final w = write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        await waiting.future.timeout(const Duration(seconds: 20));
        final deleting = t.nb.delete(t.a);
        await pumpEventQueue();
        held.complete();
        final r = await w.timeout(const Duration(seconds: 20));
        await deleting.timeout(const Duration(seconds: 20));
        expect(r, isA<AiLinkError>(), reason: 'the delete had begun');
        expect(fileOf(t.a).existsSync(), isFalse);
        await t.nb.flush();
        expect(fileOf(t.a).existsSync(), isFalse, reason: 'nothing brought it back');
      });

      test('an older recovery entry that the page file replaced stays settled after a replace: a restart brings nothing back', () async {
        final t = await openTwo();
        // An added box is kept in recovery by a failed save, then saved, while
        // its entry can't be deleted; the user deletes the box again.
        t.nb.current!.insertBox(box('bx', text: 'kept-then-deleted'));
        t.store.failWrites = accessDenied();
        await t.nb.flush();
        t.store.failWrites = null;
        t.nb.recoveryStoreForTest!.hook = (p) async {
          if (p == 'delete') throw const FileSystemException('the delete of the entry fails');
        };
        await t.nb.retrySave();
        t.nb.current!.delete('bx');
        await t.nb.flush();
        expect(t.nb.supersededCountForTest, 1, reason: 'the entry is marked, not deleted');
        final mark = t.nb.recoveryStoreForTest!.indexEntries.single.landed;
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: savedRevision(t.a));
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        // The mark is trusted only for the text it names, so it now names the file
        // as the replace left it. The entry is still there at the restart.
        expect(t.nb.recoveryStoreForTest!.indexEntries.single.landed, isNot(mark), reason: 'the mark follows the replace');
        final page = await reloaded(t.nb, t.a, recovery: true);
        expect(page.node('bx'), isNull, reason: 'the deleted box is not brought back');
        expect((page.node('ba')! as BoxRecord).snapshotText, 'ai text');
      });

      test('the box is moved before the replace is published: the move is not a difference (0264, rule 3), both stay', () async {
        final t = await openTwo();
        t.store.pauseBeforeWrite = () async => t.nb.current!.requestBounds('ba', const Bounds(300, 300, 200, 80));
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        final ba = (await reloaded(t.nb, t.a)).node('ba')! as BoxRecord;
        expect(ba.bounds, const Bounds(300, 300, 200, 80));
        expect(ba.snapshotText, 'ai text');
      });

      test('AI boxes are disallowed in Page settings while the replace waits: the unsaved restriction is a difference, stale, nothing written', () async {
        final t = await openTwo();
        t.store.pauseBeforeWrite = () async {
          final c = t.nb.current!;
          c.updateMeta(c.page.meta.withBoxType('test.ai', false));
        };
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.stale);
        await t.nb.flush();
        expect(writePage(t.nb.current!.page), isNot(contains('ai text')));
        expect(fileOf(t.a).readAsStringSync(), isNot(contains('ai text')));
      });

      test('typing in the AI box after the replace is in the file and before it is shown: both are kept, as a conflict', () async {
        final t = await openTwo();
        t.store.afterWrite = () async {
          expect(savedText(t.a), 'ai text', reason: 'the file holds it already');
          expect(dataOf(t.nb, 'ba')['text'], 'old', reason: 'the screen does not yet');
          type(t.nb, 'ba', 'user sentence');
        };
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        expect((t.nb.current!.page.node('ba')! as BoxRecord).isConflicted, isTrue);
        expect(t.nb.hasConflict(t.a), isTrue);
        final after = await reloaded(t.nb, t.a);
        expect((after.node('ba')! as BoxRecord).isConflicted, isTrue);
        expect(writePage(after), allOf(contains('user sentence'), contains('ai text')));
      });

      test('the box is deleted on screen after the replace is in the file: the merge brings it back as a conflict, nothing vanishes', () async {
        final t = await openTwo();
        t.store.afterWrite = () async => t.nb.current!.delete('ba');
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        final ba = (await reloaded(t.nb, t.a)).node('ba');
        expect(ba, isA<BoxRecord>(), reason: 'the version in the file did not vanish');
        expect((ba! as BoxRecord).isConflicted, isTrue, reason: 'deleted here, changed in the file');
        expect((ba as BoxRecord).snapshotText, 'ai text');
      });

      test('the page is left after the replace is in the file: the typing and the replace are both saved', () async {
        final t = await openTwo();
        final other = await t.nb.createPage();
        await t.nb.open(t.a);
        Future<void>? leave;
        final outside = Zone.current; // the user acts outside the save job
        t.store.afterWrite = () async {
          type(t.nb, 'bb', 'b-typed');
          leave = outside.run(() => t.nb.open(other));
          await until(() => t.nb.current!.readOnly, what: 'the leave to freeze the page');
        };
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        await leave;
        expect(t.nb.currentId, other);
        final after = await reloaded(t.nb, t.a);
        expect(textOn(after, 'ba'), 'ai text');
        expect(textOn(after, 'bb'), 'b-typed');
        expect((after.node('ba')! as BoxRecord).isConflicted, isFalse);
        expect(rec.listSync(), isEmpty);
      });

      test('the page is left before the replace is published: locked, nothing of it written', () async {
        final t = await openTwo();
        final other = await t.nb.createPage();
        await t.nb.open(t.a);
        Future<void>? leave;
        final outside = Zone.current; // the user acts outside the save job
        t.store.pauseBeforeWrite = () async {
          type(t.nb, 'bb', 'b-typed');
          leave = outside.run(() => t.nb.open(other));
          await until(() => t.nb.current!.readOnly, what: 'the leave to freeze the page');
        };
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.locked);
        await leave;
        final after = await reloaded(t.nb, t.a);
        expect(textOn(after, 'ba'), 'old');
        expect(textOn(after, 'bb'), 'b-typed');
      });

      test('a replace that cannot be written changes nothing, and an append to another box of the page still lands', () async {
        final t = await openTwo();
        final codeB = await issue('bb', label: 'Other chat');
        // The append comes in while the replace is being written.
        late final Future<AiLinkResponse> other;
        final outside = Zone.current;
        t.store.beforeWrite = () {
          other = outside.run(() => t.nb.handleAiLink(reqRev('bb', codeB, content: ' tail', mode: AiLinkMode.append)));
          throw const FileSystemException('disk error');
        };
        final first = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        final answers = [first, await other];
        expect(answers[0], isA<AiLinkError>());
        expect((answers[0] as AiLinkError).code, AiLinkCode.saveFailed);
        expect((answers[0] as AiLinkError).message, contains('nothing was written'));
        expect(answers[1].ok, isTrue, reason: 'the other box is written, not "kept"');
        expect(dataOf(t.nb, 'ba')['text'], 'old');
        expect(savedText(t.a), 'old');
        expect(savedText(t.a, 'bb'), 'b-old tail');
        expect(t.nb.trouble.isTrouble, isFalse);
        expect(rec.listSync(), isEmpty, reason: 'the AI still has the text');
      });

      // R-2 (2026-12-20): unlike the replacements after the write returned
      // (above), here the older version lands at the page while the write is
      // still cleaning up its aside, the only copy of the version it replaced.
      for (final mode in ['replace', 'append']) {
        test('R-2: the older version put back during the $mode\'s cleanup: nothing is lost, and the write is answered only as it is in the file', () async {
          final t = await openTwo();
          final older = fileOf(t.a).readAsStringSync();
          t.store.beforeAsideDeleteOnce = (_) async => fileOf(t.a).writeAsStringSync(older);
          if (mode == 'replace') {
            // A replace is not tried again in the same request (verification
            // R-4): the answer is unsure, and the AI's retry follows.
            final first = await write(t.nb, t.code, mode, ' tail', expect: t.read);
            expect(first, isA<AiLinkError>(), reason: '$first');
            expect((first as AiLinkError).message, aiPublicationUnsureText);
            expect(savedText(t.a), 'old', reason: 'the older version is what the file holds');
            expect(savedText(t.a, 'bb'), 'b-old');
          }
          final r = await write(t.nb, t.code, mode, ' tail', expect: mode == 'replace' ? t.read : null);
          final want = mode == 'replace' ? ' tail' : 'old tail';
          // The write is made on the page as the file holds it, and is
          // answered with the revision the file holds: once, never twice.
          expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
          expect(json(r)['revision'], savedRevision(t.a));
          expect(savedText(t.a), want);
          expect(dataOf(t.nb, 'ba')['text'], want);
          expect(savedText(t.a, 'bb'), 'b-old');
          // The kept copy of the replaced version is merged and goes.
          await until(() => pages.listSync().length == 1, what: 'the kept copy to be merged');
          final after = await reloaded(t.nb, t.a);
          expect(textOn(after, 'ba'), want);
          expect(textOn(after, 'bb'), 'b-old');
          expect((after.node('ba')! as BoxRecord).isConflicted, isFalse);
        });
      }

      test('an error after the replace landed: the file is read, and the write is answered and shown as landed', () async {
        final t = await openTwo();
        t.store.afterWrite = () async => throw const FileSystemException('late error');
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
        expect(json(r)['revision'], savedRevision(t.a));
        expect(dataOf(t.nb, 'ba')['text'], 'ai text');
        expect(t.nb.trouble.isTrouble, isFalse);
        expect(rec.listSync(), isEmpty);
      });

      test('an error at the publish, and the file cannot be read after it: the answer says to read the box again', () async {
        final t = await openTwo();
        t.store.afterWrite = () async {
          fileOf(t.a).deleteSync();
          throw const FileSystemException('late error');
        };
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, contains('Read the box again'));
        expect(dataOf(t.nb, 'ba')['text'], 'old');
      });

      test('a landed replace is one undo step, leaves nothing to save, and Undo is saved (regression guard)', () async {
        final t = await openTwo();
        final r = await write(t.nb, t.code, 'replace', 'ai text', expect: t.read);
        expect(r.ok, isTrue);
        expect(t.nb.unsavedDescription, isNull);
        final shown = t.nb.current!.page.node('ba')! as BoxRecord;
        expect(shown.rev, (readPage(fileOf(t.a).readAsStringSync()).node('ba')! as BoxRecord).rev);
        t.nb.current!.undo();
        expect(dataOf(t.nb, 'ba')['text'], 'old');
        expect(dataOf(t.nb, 'bb')['text'], 'b-old', reason: 'one step, of this box alone');
        expect(textOn(await reloaded(t.nb, t.a), 'ba'), 'old');
      });
    });

    test('open page: an append that names a stale revision is refused, and writes nothing (0264)', () async {
      final t = await withBox();
      final read = savedRevision(t.a);
      expect((await write(t.nb, t.code, 'append', ' first')).ok, isTrue);
      final now = savedRevision(t.a);
      expectStale(await write(t.nb, t.code, 'append', ' tail', expect: read), revision: now);
      expect(dataOf(t.nb, 'ba')['text'], 'old first');
      expect(savedText(t.a), 'old first');
    });

    test('closed page: a matching revision lands, the answer names the saved revision, and a reload shows it', () async {
      final t = await withBox();
      await t.nb.createPage(); // t.a is closed now
      final r = await write(t.nb, t.code, 'replace', 'closed new', expect: savedRevision(t.a));
      expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
      expect(json(r)['revision'], savedRevision(t.a));
      expect(savedText(t.a), 'closed new');

      t.nb.dispose();
      opened.clear();
      final again = make();
      await again.load();
      await again.open(t.a);
      expect(dataOf(again, 'ba')['text'], 'closed new');
    });

    for (final closed in [false, true]) {
      test('R-6: ${closed ? 'closed' : 'open'} page: sync keeps the replace but adds a box before the publication is confirmed: unsure, never stale or a success', () async {
        final t = await withBox();
        if (closed) await t.nb.createPage();
        final read = savedRevision(t.a);
        addTearDown(() => t.nb.asideFinalReadHookForTest = null);
        t.nb.asideFinalReadHookForTest = (_) async {
          t.nb.asideFinalReadHookForTest = null;
          final disk = readPage(fileOf(t.a).readAsStringSync());
          fileOf(t.a).writeAsStringSync(writePage(disk.insertNode(box('bz', text: 'synced'))));
        };
        final r = await write(t.nb, t.code, 'replace', 'new', expect: read);
        expect(t.nb.asideFinalReadHookForTest, isNull, reason: 'the file changed after the publication');
        expect(savedText(t.a), 'new', reason: 'the replace is in the file');
        expect(readPage(fileOf(t.a).readAsStringSync()).node('bz'), isNotNull);
        // Nothing confirmed the write, so a success would be a guess.
        expect(r, isA<AiLinkError>(), reason: 'never a success');
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, aiPublicationUnsureText);
        // Both boxes stay, once the app has taken the file in.
        await t.nb.checkFile(fileOf(t.a).path);
        await t.nb.flush();
        expect(savedText(t.a), 'new');
        expect(savedText(t.a, 'bz'), 'synced');
      });
    }

    // Verification R-4 (V-4): the original bytes are back when the publication
    // is checked, and the request's own replacement returns at the next
    // reread. No second round after an unconfirmed publication, so the
    // request is never refused as stale against its own write.
    test('V-4: closed page: the original back at the check, the replace back at the next reread: unsure, never stale', () async {
      final t = await withBox();
      await t.nb.createPage();
      final read = savedRevision(t.a);
      final original = fileOf(t.a).readAsStringSync();
      addTearDown(() {
        t.nb.asideFinalReadHookForTest = null;
        t.nb.syncHook = null;
      });
      String? candidate;
      t.nb.asideFinalReadHookForTest = (_) async {
        t.nb.asideFinalReadHookForTest = null;
        candidate = fileOf(t.a).readAsStringSync();
        fileOf(t.a).writeAsStringSync(original);
        t.nb.syncHook = (point, p) async {
          if (point != 'closed-reread') return;
          t.nb.syncHook = null;
          fileOf(t.a).writeAsStringSync(candidate!);
        };
      };
      final r = await write(t.nb, t.code, 'replace', 'new', expect: read);
      expect(candidate, isNotNull, reason: 'the publication was checked');
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).wireCode, isNot('stale'), reason: r.message);
      expect(r.code, AiLinkCode.saveFailed);
      expect(r.message, aiPublicationUnsureText);
    });

    test('closed page: a replace after an append the AI never saw is stale with the file\'s revision, and writes nothing', () async {
      final t = await withBox();
      await t.nb.createPage();
      final read = savedRevision(t.a);
      expect((await write(t.nb, t.code, 'append', ' more')).ok, isTrue);
      final now = savedRevision(t.a);
      final before = fileOf(t.a).readAsBytesSync();
      for (final mode in ['replace', 'replace_ai']) {
        expectStale(await write(t.nb, t.code, mode, 'lost update', expect: read), revision: now);
      }
      expect(fileOf(t.a).readAsBytesSync(), before);
    });

    test('closed page: the file changes at the publish itself, so the replace is judged on the file that is there: stale, box unchanged', () async {
      final store = _SyncingStore(pages);
      final nb = make(store: store);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage();
      final read = savedRevision(a);
      var fired = false;
      store.beforeWrite = () {
        fired = true;
        final disk = readPage(fileOf(a).readAsStringSync());
        final b = disk.node('ba')! as BoxRecord;
        fileOf(a).writeAsStringSync(
          writePage(
            disk.replaceNode(
              b.withContent(
                data: RawJson.encode({'by': 'sync', 'text': 'old plus sync'}),
                dataVersion: 1,
                snapshotText: 'old plus sync',
                newRev: 'sync-rev',
              ),
            ),
          ),
        );
      };

      final r = await write(nb, code, 'replace', 'lost update', expect: read);

      expect(fired, isTrue, reason: 'the change reached the file at the publish');
      expectStale(r, revision: savedRevision(a));
      expect(savedText(a), 'old plus sync', reason: 'the other writer\'s box is what the file keeps');
      expect(Directory(pages.path).listSync().whereType<File>().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('closed page: the file no longer has the box: no_box, not stale (regression guard: the target check answers first)', () async {
      final t = await withBox();
      await t.nb.createPage();
      final read = savedRevision(t.a);
      final disk = readPage(fileOf(t.a).readAsStringSync());
      fileOf(t.a).writeAsStringSync(writePage(disk.removeNode('ba')));
      final before = fileOf(t.a).readAsBytesSync();
      final r = await write(t.nb, t.code, 'replace', 'lost update', expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).wireCode, 'no_box');
      expect(fileOf(t.a).readAsBytesSync(), before);
    });

    test('closed page: a replace after a move still lands (regression guard: a move never made it stale)', () async {
      final t = await withBox();
      await t.nb.createPage();
      final read = savedRevision(t.a);
      final disk = readPage(fileOf(t.a).readAsStringSync());
      fileOf(t.a).writeAsStringSync(
        writePage(disk.replaceNode((disk.node('ba')! as BoxRecord).withBounds(const Bounds(300, 300, 200, 80)))),
      );
      final r = await write(t.nb, t.code, 'replace', 'after the move', expect: read);
      expect(r.ok, isTrue, reason: r is AiLinkError ? r.message : '');
      expect(savedText(t.a), 'after the move');
    });

    test('a stale write is refused before the user is asked (ask before each write)', () async {
      final t = await withBox();
      await service.setAskBeforeWrite('ba', true);
      final read = savedRevision(t.a);
      expect((await write(t.nb, t.code, 'append', ' more')).ok, isTrue);
      asked.clear();
      final r = await write(t.nb, t.code, 'replace', 'lost update', expect: read);
      expectStale(r, revision: savedRevision(t.a));
      expect(asked, isEmpty, reason: 'no question about a write that cannot land');
    });

    test('a write without expect_revision lands as before, and its answer carries the revision (regression guard for the landing)', () async {
      final t = await withBox();
      final r = await write(t.nb, t.code, 'replace', 'plain');
      expect(r.ok, isTrue);
      expect(json(r)['revision'], savedRevision(t.a));
    });
  });

  // A retried append lands once (run 2026-12-13-02, task 1): a local log of
  // what each try of an `entry_id` came to.
  // 0264, run 2026-12-16-01, task 7b: an append that names `expect_revision` is
  // judged like any write, on the file being replaced, and an entry that landed
  // answers "Already written." before `stale` does.
  group('append with expect_revision (0264, task 7b)', () {
    File fileOf(String pageId) => File('${pages.path}/$pageId.canvas');
    BoxRecord savedBox(String pageId) => readPage(fileOf(pageId).readAsStringSync()).node('ba')! as BoxRecord;
    String savedText(String pageId) => (savedBox(pageId).data!.decode()! as Map)['text']! as String;
    String savedRevision(String pageId) => boxContentRevision(savedBox(pageId).data!.decode());

    const tail = ' wombat';
    int copies(String text) => tail.allMatches(text).length;

    AiLinkWriteBox appendReq(String code, {String? id, String content = tail, String? expect}) =>
        AiLinkRequest.parse(
              jsonEncode({
                'noted': 'ai-link/3',
                'op': 'write_box',
                'code': code,
                'session': 's1',
                'app': 'Claude Code',
                'box': 'ba',
                'mode': 'append',
                'content': content,
                'entry_id': ?id,
                'expect_revision': ?expect,
              }),
            )!
            as AiLinkWriteBox;

    Future<AiLinkResponse> append(Notebook nb, String code, {String? id, String content = tail, String? expect}) =>
        nb.handleAiLink(appendReq(code, id: id, content: content, expect: expect));

    void expectStale(AiLinkResponse r, {String? revision}) {
      expect(r, isA<AiLinkError>(), reason: 'the append was refused');
      expect((r as AiLinkError).wireCode, 'stale', reason: r.message);
      if (revision != null) expect(aiStaleRevisionIn(r.message), revision, reason: r.message);
    }

    void expectWritten(AiLinkResponse r, {bool? duplicate, String? revision}) {
      expect(r, isA<AiLinkWritten>(), reason: r is AiLinkError ? r.message : '');
      if (duplicate != null) expect((r as AiLinkWritten).duplicate, duplicate);
      if (revision != null) expect((r as AiLinkWritten).revision, revision);
    }

    File appLog() => File('${data.path}/ai-entries.jsonl');
    List<Object?> states() => [
      if (appLog().existsSync())
        for (final l in appLog().readAsLinesSync())
          if (l.trim().isNotEmpty) (jsonDecode(l) as Map)['state'],
    ];

    // A row an earlier try of entry `e1` left, its time a minute ago.
    void earlier(String codeText, String state, {String? before, String? after}) {
      appLog().writeAsStringSync(
        '${jsonEncode({
          't': DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String(),
          'code': parseAiToken(codeText)!.id,
          'box': 'ba',
          'entry': 'e1',
          'content': aiKeyHash(tail).substring(0, 16),
          'attempt': 'earlier',
          'state': state,
          'before': ?before,
          'after': ?after,
        })}\n',
        mode: FileMode.append,
      );
    }

    // The open page `a` with boxes 'ba' (a full Writer code) and 'bb'; with
    // [closed], the page is not the open one.
    Future<({Notebook nb, String a, String code})> page(bool closed, {PageStore? store, Duration? saveDelay}) async {
      final nb = make(store: store, recovery: Directory('${root.path}/rec'), saveDelay: saveDelay);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      nb.current!.insertBox(box('bb', text: 'b-old'));
      await nb.flush();
      final code = await issue('ba');
      if (closed) await nb.createPage();
      return (nb: nb, a: a, code: code);
    }

    // A sync client puts another version of box 'ba' in the file of page [id];
    // the app is not told.
    void syncWrites(String id, String text) {
      final disk = readPage(fileOf(id).readAsStringSync());
      final b = disk.node('ba')! as BoxRecord;
      fileOf(id).writeAsStringSync(
        writePage(
          disk.replaceNode(
            b.withContent(data: RawJson.encode({'by': 'sync', 'text': text}), dataVersion: 1, snapshotText: text, newRev: 'sync-rev'),
          ),
        ),
      );
    }

    test('open page: the file was replaced before the app took it in (the screen still shows the box as read): stale, file untouched, a reload shows the same box', () async {
      final t = await page(false);
      final read = savedRevision(t.a);
      syncWrites(t.a, 'old plus sync');
      final bytes = fileOf(t.a).readAsBytesSync();
      final onFile = savedRevision(t.a);

      final r = await append(t.nb, t.code, expect: read);

      expectStale(r, revision: onFile);
      expect(fileOf(t.a).readAsBytesSync(), bytes, reason: 'the other writer\'s file is untouched');
      expect(dataOf(t.nb, 'ba')['text'], isNot(contains('wombat')));
      // Reload equivalence: the same box bytes and revision as before the call.
      await t.nb.flush();
      t.nb.dispose();
      opened.remove(t.nb);
      final again = make();
      await again.load();
      await again.open(t.a);
      expect(boxContentRevision((again.current!.page.node('ba')! as BoxRecord).data!.decode()), onFile);
      expect(fileOf(t.a).readAsBytesSync(), bytes);
    });

    test('closed page: an append that names a stale revision is refused with the file\'s revision, and writes nothing', () async {
      final t = await page(true);
      final read = savedRevision(t.a);
      expectWritten(await append(t.nb, t.code, content: ' first'));
      final now = savedRevision(t.a);
      final bytes = fileOf(t.a).readAsBytesSync();
      expectStale(await append(t.nb, t.code, expect: read), revision: now);
      expect(fileOf(t.a).readAsBytesSync(), bytes);
    });

    for (final closed in [false, true]) {
      final where = closed ? 'closed page' : 'open page';

      test('$where: an append that names the current revision lands, and one without a revision is unchanged (guard)', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        final first = await append(t.nb, t.code, expect: read);
        expectWritten(first);
        expect(savedText(t.a), 'old wombat');
        expect((first as AiLinkWritten).revision, savedRevision(t.a));
        // The answer's revision chains the next one.
        expectWritten(await append(t.nb, t.code, content: ' two', expect: first.revision));
        expectWritten(await append(t.nb, t.code, content: ' three'));
        expect(savedText(t.a), 'old wombat two three');
      });

      test('$where: a retry with the entry_id and the old revision after the first landed: "Already written", written once', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        final first = await append(t.nb, t.code, id: 'e1', expect: read);
        expectWritten(first, duplicate: false);
        final at = (first as AiLinkWritten).revision;
        expect(states(), ['started', 'landed'], reason: 'a first try leaves a started and a landed row');
        expectWritten(await append(t.nb, t.code, id: 'e1', expect: read), duplicate: true, revision: at);
        expect(copies(savedText(t.a)), 1);
        expect(states(), ['started', 'landed']);
      });

      test('$where: only the started row is in the log and the append is in the file (settled as landed): "Already written", not stale', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        expectWritten(await append(t.nb, t.code, content: tail));
        earlier(t.code, 'started', before: read, after: savedRevision(t.a));
        final bytes = fileOf(t.a).readAsBytesSync();
        expectWritten(await append(t.nb, t.code, id: 'e1', expect: read), duplicate: true, revision: savedRevision(t.a));
        expect(fileOf(t.a).readAsBytesSync(), bytes);
        expect(copies(savedText(t.a)), 1);
        expect(states().last, 'landed', reason: 'the settled try got its landed row');
      });

      test('$where: ask before each write: the retry of a landed entry is not asked about', () async {
        final t = await page(closed);
        await service.setAskBeforeWrite('ba', true);
        final read = savedRevision(t.a);
        expectWritten(await append(t.nb, t.code, id: 'e1', expect: read), duplicate: false);
        expect(asked.where((a) => a.perWrite), hasLength(1), reason: 'the first try was asked');
        expectWritten(await append(t.nb, t.code, id: 'e1', expect: read), duplicate: true);
        expect(asked.where((a) => a.perWrite), hasLength(1), reason: 'the retry was not');
        expect(copies(savedText(t.a)), 1);
      });

      test('$where: a first try that never finished and settles as not landed, over a box that is stale now: stale, nothing written', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        expectWritten(await append(t.nb, t.code, content: ' other'));
        earlier(t.code, 'started', before: savedRevision(t.a), after: 'aaaaaaaaaaaaaaaa');
        final bytes = fileOf(t.a).readAsBytesSync();
        expectStale(await append(t.nb, t.code, id: 'e1', expect: read));
        expect(fileOf(t.a).readAsBytesSync(), bytes);
        expect(copies(savedText(t.a)), 0);
      });

      test('$where: ask before each write: a log that holds only a started row, with the append in the file: "Already written", no question (R-11)', () async {
        final t = await page(closed);
        // The append landed; the app stopped before its landed row.
        expectWritten(await append(t.nb, t.code, content: tail));
        earlier(t.code, 'started', before: 'bbbbbbbbbbbbbbbb', after: savedRevision(t.a));
        await service.setAskBeforeWrite('ba', true);
        final r = await append(t.nb, t.code, id: 'e1');
        expectWritten(r, duplicate: true, revision: savedRevision(t.a));
        expect(asked.where((a) => a.perWrite), isEmpty);
        expect(copies(savedText(t.a)), 1);
      });

      test('$where: ask before each write: a started row that did not land: the question is asked, and the append lands', () async {
        final t = await page(closed);
        earlier(t.code, 'started', before: savedRevision(t.a), after: 'aaaaaaaaaaaaaaaa');
        await service.setAskBeforeWrite('ba', true);
        expectWritten(await append(t.nb, t.code, id: 'e1'), duplicate: false);
        expect(asked.where((a) => a.perWrite), hasLength(1));
      });

      test('$where: ask before each write: a started row that cannot be told: busy, no question', () async {
        final t = await page(closed);
        earlier(t.code, 'started', before: 'bbbbbbbbbbbbbbbb', after: 'aaaaaaaaaaaaaaaa');
        await service.setAskBeforeWrite('ba', true);
        final bytes = fileOf(t.a).readAsBytesSync();
        final r = await append(t.nb, t.code, id: 'e1');
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.busy);
        expect(r.message, aiEntryUnsureText, reason: 'the AI is told the first try may have landed');
        expect(asked.where((a) => a.perWrite), isEmpty);
        expect(fileOf(t.a).readAsBytesSync(), bytes);
      });
    }

    test('open page: a stale append with an entry_id leaves no started row', () async {
      final t = await page(false);
      final read = savedRevision(t.a);
      expectWritten(await append(t.nb, t.code, content: ' other'));
      expectStale(await append(t.nb, t.code, id: 'e1', expect: read));
      expect(states(), isEmpty);
    });

    for (final mode in ['append', 'replace', 'replace_ai']) {
      test('a conditional $mode whose folder is gone at the publish: save_failed, nothing is kept for recovery, the file is unchanged', () async {
        final store = _SyncingStore(pages);
        final t = await page(true, store: store);
        final read = savedRevision(t.a);
        final bytes = fileOf(t.a).readAsBytesSync();
        final away = Directory('${pages.path}-away');
        store.beforeWrite = () => pages.renameSync(away.path);
        final r = await t.nb.handleAiLink(
          AiLinkRequest.parse(
                jsonEncode({
                  'noted': 'ai-link/3',
                  'op': 'write_box',
                  'code': t.code,
                  'session': 's1',
                  'app': 'Claude Code',
                  'box': 'ba',
                  'mode': mode,
                  'content': ' wombat',
                  'entry_id': ?(mode == 'append' ? 'e1' : null),
                  'expect_revision': read,
                }),
              )!
              as AiLinkWriteBox,
        );
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.saveFailed);
        expect(r.message, isNot(aiKeptText));
        final rec = Directory('${root.path}/rec');
        expect(!rec.existsSync() || rec.listSync(recursive: true).whereType<File>().isEmpty, isTrue, reason: 'nothing kept');
        expect(File('${away.path}/${t.a}.canvas').readAsBytesSync(), bytes, reason: 'the file is as it was');
        if (mode == 'append') expect(states(), ['started', 'void'], reason: 'the entry settled as not landed');
      });
    }

    for (final closed in [false, true]) {
      test('${closed ? 'closed' : 'open'} page: ask before each write: a new entry_id with an old revision is stale, and no question is asked', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        expectWritten(await append(t.nb, t.code, content: ' other'));
        await service.setAskBeforeWrite('ba', true);
        final bytes = fileOf(t.a).readAsBytesSync();
        expectStale(await append(t.nb, t.code, id: 'e9', expect: read));
        expect(asked.where((a) => a.perWrite), isEmpty);
        expect(fileOf(t.a).readAsBytesSync(), bytes);
      });

      test('${closed ? 'closed' : 'open'} page: ask before each write: a started row that did not land, over a stale revision: stale, no question', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        expectWritten(await append(t.nb, t.code, content: ' other'));
        earlier(t.code, 'started', before: savedRevision(t.a), after: 'aaaaaaaaaaaaaaaa');
        await service.setAskBeforeWrite('ba', true);
        expectStale(await append(t.nb, t.code, id: 'e1', expect: read));
        expect(asked.where((a) => a.perWrite), isEmpty);
      });
    }

    // R-2: a sync client replaced the file and the app has not taken it in (the
    // screen still shows the box as it was): the revision is judged on the file.
    for (final ask in [false, true]) {
      for (final id in [null, 'e1']) {
        final what = '${ask ? 'ask before each write, ' : ''}${id == null ? 'no entry_id' : 'with an entry_id'}';

        test('open page, file replaced and not yet taken in ($what): an append that names the file\'s revision lands, with one question when asked', () async {
          final t = await page(false);
          if (ask) await service.setAskBeforeWrite('ba', true);
          syncWrites(t.a, 'old plus sync');
          final onFile = savedRevision(t.a);
          expectWritten(await append(t.nb, t.code, id: id, expect: onFile));
          expect(savedText(t.a), 'old plus sync wombat');
          expect(asked.where((a) => a.perWrite), hasLength(ask ? 1 : 0));
        });

        test('open page, file replaced and not yet taken in ($what): an append that names the screen\'s old revision is stale, with no question', () async {
          final t = await page(false);
          final read = savedRevision(t.a);
          if (ask) await service.setAskBeforeWrite('ba', true);
          syncWrites(t.a, 'old plus sync');
          final onFile = savedRevision(t.a);
          final bytes = fileOf(t.a).readAsBytesSync();
          expectStale(await append(t.nb, t.code, id: id, expect: read), revision: onFile);
          expect(asked.where((a) => a.perWrite), isEmpty);
          expect(fileOf(t.a).readAsBytesSync(), bytes);
        });
      }
    }

    // The user's typing that is not saved yet is never overwritten or lost by a
    // conditional append that is refused as stale.
    for (final id in [null, 'e1']) {
      test('open page, typing in the same box not saved yet (${id == null ? 'no entry_id' : 'with an entry_id'}): stale, the typing is kept on the screen and in the file, the AI text is in neither', () async {
        final t = await page(false, saveDelay: const Duration(hours: 1));
        final read = savedRevision(t.a);
        t.nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed'}});
        expect(savedText(t.a), 'old', reason: 'the typing is not saved yet');

        final r = await append(t.nb, t.code, id: id, expect: read);

        expectStale(r);
        // Without an entry_id the user is told to read again in a moment.
        if (id == null) expect((r as AiLinkError).message, aiStaleUnsavedText);
        expect(dataOf(t.nb, 'ba')['text'], 'typed');
        await t.nb.flush();
        expect(savedText(t.a), 'typed');
        expect(dataOf(t.nb, 'ba')['text'], isNot(contains('wombat')));
        expect(savedText(t.a), isNot(contains('wombat')));
      });
    }

    // Rule 3's order: the gates on the saved page answer before the unsaved
    // typing's `stale`.
    test('open page, typing not saved yet and the page read-only: locked, not stale', () async {
      final t = await page(false, saveDelay: const Duration(hours: 1));
      final read = savedRevision(t.a);
      t.nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed'}});
      t.nb.current!.readOnly = true;
      final r = await append(t.nb, t.code, expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.locked);
    });

    test('open page, typing not saved yet and an old revision (no entry_id): stale says to read again in a moment, no revision named', () async {
      final t = await page(false, saveDelay: const Duration(hours: 1));
      final read = savedRevision(t.a);
      expectWritten(await append(t.nb, t.code, content: ' other'));
      await t.nb.flush();
      t.nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed'}});
      final r = await append(t.nb, t.code, expect: read);
      expectStale(r);
      expect((r as AiLinkError).message, aiStaleUnsavedText);
      expect(aiStaleRevisionIn(r.message), isNull);
    });

    for (final id in [null, 'e1']) {
      test('open page, ask before each write, typing not saved yet and an old revision (${id == null ? 'no entry_id' : 'with an entry_id'}): stale names no revision, and no question is asked', () async {
        final t = await page(false, saveDelay: const Duration(hours: 1));
        final read = savedRevision(t.a);
        expectWritten(await append(t.nb, t.code, content: ' other'));
        await t.nb.flush();
        await service.setAskBeforeWrite('ba', true);
        asked.clear();
        t.nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed'}});
        final r = await append(t.nb, t.code, id: id, expect: read);
        expectStale(r);
        expect((r as AiLinkError).message, aiStaleUnsavedText);
        expect(aiStaleRevisionIn(r.message), isNull);
        expect(asked.where((a) => a.perWrite), isEmpty);
      });
    }

    // The open job's judge: typing that arrives after the job's flush, before
    // its snapshot, with an old revision: stale names no revision.
    test('open page, with an entry_id: typing arrives after the job\'s flush, before its snapshot, with an old revision: stale names no revision, nothing written', () async {
      final t = await page(false, saveDelay: const Duration(hours: 1));
      final read = savedRevision(t.a);
      expectWritten(await append(t.nb, t.code, content: ' other'));
      await t.nb.flush();
      var typed = false;
      t.nb.syncHook = (point, _) async {
        if (point != 'check-read' || typed) return;
        typed = true;
        t.nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed'}});
      };
      final r = await append(t.nb, t.code, id: 'e1', expect: read);
      t.nb.syncHook = null;
      expect(typed, isTrue);
      expectStale(r);
      expect((r as AiLinkError).message, aiStaleUnsavedText);
      expect(aiStaleRevisionIn(r.message), isNull);
      expect(states(), isNot(contains('landed')));
      expect(copies(savedText(t.a)), 0, reason: 'the incoming append is not in the file');
    });

    test('open page, typing not saved yet and the box now asks before each write: busy with the ask text, not stale', () async {
      final t = await page(false, saveDelay: const Duration(hours: 1));
      final read = savedRevision(t.a);
      t.nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'typed'}});
      t.nb.aiLookupHook = (_) async {
        t.nb.aiLookupHook = null;
        await service.setAskBeforeWrite('ba', true);
      };
      final r = await append(t.nb, t.code, expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).wireCode, 'busy');
      expect(r.message, aiAskChangedText);
    });

    test('open page, ask before each write: typing in another box not saved yet: the refusal as stale saves it, and the AI text is nowhere', () async {
      final t = await page(false, saveDelay: const Duration(hours: 1));
      final read = savedRevision(t.a);
      expectWritten(await append(t.nb, t.code, content: ' other'));
      await service.setAskBeforeWrite('ba', true);
      t.nb.current!.replaceBoxData({'bb': {'by': null, 'text': 'typed in b'}});
      String bText() => ((readPage(fileOf(t.a).readAsStringSync()).node('bb')! as BoxRecord).data!.decode()! as Map)['text']! as String;
      expect(bText(), 'b-old');

      expectStale(await append(t.nb, t.code, expect: read));

      expect(asked.where((a) => a.perWrite), isEmpty);
      expect(dataOf(t.nb, 'bb')['text'], 'typed in b');
      expect(bText(), 'typed in b', reason: 'the page was saved before the answer');
      expect(dataOf(t.nb, 'ba')['text'], isNot(contains('wombat')));
      expect(savedText(t.a), isNot(contains('wombat')));
    });

    // An unsaved change to the box that is not its content (a label stands for
    // a move or a resize) is not unsaved typing: the revision is judged on the
    // file.
    for (final ask in [false, true]) {
      test('open page${ask ? ', ask before each write' : ''}: an unsaved label on the box and a file replaced by sync: an append naming the file\'s revision lands', () async {
        final t = await page(false, saveDelay: const Duration(hours: 1));
        if (ask) await service.setAskBeforeWrite('ba', true);
        expect(t.nb.current!.setLabel('ba', BoxLabel.digest), isTrue);
        syncWrites(t.a, 'old plus sync');
        final onFile = savedRevision(t.a);
        expectWritten(await append(t.nb, t.code, expect: onFile));
        expect(savedText(t.a), 'old plus sync wombat');
        expect((readPage(fileOf(t.a).readAsStringSync()).node('ba')! as BoxRecord).label, BoxLabel.digest);
      });
    }

    // R-1 (round 2): the replace may have happened before the error, and the
    // folder is gone when the app looks: the try is not voided.
    // With the folder still there it is the same: the replace landed, and the
    // answer must not say that nothing was changed.
    for (final gone in [true, false]) {
      for (final id in ['e1', null]) {
        test('closed page: a conditional append whose publish fails after the replace, with the folder ${gone ? 'gone' : 'still there'}${id == null ? ' (no entry_id)' : ''}: ${gone ? 'unsure' : 'landed'}, ${id == null ? '' : 'the try stays unfinished, and the retry with the same entry_id writes nothing twice'}', () async {
          final store = _SyncingStore(pages);
          final t = await page(true, store: store);
          final read = savedRevision(t.a);
          final dir = pages;
          final away = Directory('${dir.path}-away-late');
          store.afterWrite = () async {
            if (gone) dir.renameSync(away.path);
            throw const FileSystemException('the coordinator failed after the replace');
          };

          final r = await append(t.nb, t.code, id: id, expect: read);

          if (!gone) {
            // The file is read back and holds the candidate: landed (0264, rule 6).
            expectWritten(r);
            expect(copies(savedText(t.a)), 1);
            if (id != null) expect(states(), ['started', 'landed']);
            return;
          }
          expect(r, isA<AiLinkError>());
          expect((r as AiLinkError).code, AiLinkCode.saveFailed);
          expect(r.message, id == null ? aiReplaceUnsureText : aiEntryUnsureText);
          if (id == null) return;
          expect(states(), ['started'], reason: 'the try was not voided');

          // The folder is back, holding the published append.
          if (gone) away.renameSync(dir.path);
          final now = savedRevision(t.a);
          expectWritten(await append(t.nb, t.code, id: 'e1', expect: now), duplicate: true);
          expect(copies(savedText(t.a)), 1);
        });
      }
    }

    // Rule 4 (0264, revision 5): Ask is read on the record being judged. Ask is
    // off when the authority decides and on by the time the job judges: the
    // answer is busy before any row, and the retry is asked.
    for (final kind in ['open conditional', 'closed conditional', 'closed conditional, entry_id', 'closed unconditional, entry_id']) {
      test('ask turned on after the authority decided ($kind): busy with the ask text, no row, nothing written, and the retry is asked', () async {
        final t = await page(kind.startsWith('closed'));
        final conditional = !kind.contains('unconditional');
        final id = kind.contains('entry_id') ? 'e1' : null;
        final read = savedRevision(t.a);
        final bytes = fileOf(t.a).readAsBytesSync();
        t.nb.aiLookupHook = (_) async {
          t.nb.aiLookupHook = null;
          await service.setAskBeforeWrite('ba', true);
        };
        final r = await append(t.nb, t.code, id: id, expect: conditional ? read : null);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).wireCode, 'busy');
        expect(r.message, aiAskChangedText);
        expect(states(), isEmpty, reason: 'no unfinished try');
        expect(fileOf(t.a).readAsBytesSync(), bytes);
        expect(asked.where((a) => a.perWrite), isEmpty);
        expectWritten(await append(t.nb, t.code, id: id, expect: conditional ? read : null));
        expect(asked.where((a) => a.perWrite), hasLength(1), reason: 'the retry is asked');
        expect(copies(savedText(t.a)), 1);
      });
    }

    // The same at each wait between the decision and the change to the file or
    // the screen, placed by a hook and never by a delay. `queue`: behind a write
    // to another box (open page only: a decision that reads the saved files
    // waits for that write's save). `read`: a page read after the lookup. `row`:
    // the entry log's write. `temp file`: the last wait, under the folder lock.
    for (final (kind, points) in [
      ('open', ['lookup', 'queue']),
      ('open, entry_id', ['lookup', 'queue', 'read', 'row']),
      ('open conditional', ['check-start', 'temp file']),
      ('open conditional, entry_id', ['check-start', 'row', 'temp file']),
      ('closed', ['lookup', 'read', 'closed-reread', 'closed-before-write', 'temp file']),
      ('closed, entry_id', ['read', 'row', 'closed-reread', 'closed-before-write', 'temp file']),
      ('closed conditional', ['read', 'closed-reread', 'closed-before-write', 'temp file']),
      ('closed conditional, entry_id', ['read', 'closed-reread', 'closed-before-write', 'row', 'temp file']),
    ]) {
      for (final point in points) {
        test('ask turned on while a write decided without a question waits ($kind; $point): never written unasked', () async {
          final store = _SyncingStore(pages);
          final t = await page(kind.startsWith('closed'), store: store);
          final id = kind.contains('entry_id') ? 'e1' : null;
          final read = kind.contains('conditional') ? savedRevision(t.a) : null;
          var turned = false;
          void turnOn() {
            if (turned) return;
            turned = true;
            service.store.setAskBeforeWrite('ba', true);
          }

          // Another box's write holds the queue until Ask is on.
          Future<AiLinkResponse>? ahead;
          final release = Completer<void>();
          if (point == 'queue') {
            final other = await issue('bb', label: 'Other chat');
            final holding = Completer<void>();
            store.pauseBeforeWrite = () {
              holding.complete();
              return release.future;
            };
            ahead = t.nb.handleAiLink(req('bb', other, content: 'first'));
            await holding.future;
          }
          // Armed at the lookup, which comes after the decision not to ask.
          final watch = _EntryLockWatch();
          final looked = Completer<void>();
          t.nb.aiLookupHook = (_) async {
            t.nb.aiLookupHook = null;
            expect(service.store.askBeforeWrite('ba'), isFalse);
            switch (point) {
              case 'lookup':
                turnOn();
              case 'read':
                store.onRead = turnOn;
              case 'row':
                unawaited(watch.tried.future.then((_) => turnOn()));
              case 'temp file':
                store.pauseBeforeWrite = () async => turnOn();
              case 'check-start' || 'closed-reread' || 'closed-before-write':
                t.nb.syncHook = (p, _) async {
                  if (p == point) turnOn();
                };
            }
            looked.complete();
          };

          final sent = IOOverrides.runWithIOOverrides(() => append(t.nb, t.code, id: id, expect: read), watch);
          await looked.future;
          if (point == 'queue') {
            turnOn();
            release.complete();
            expectWritten(await ahead!);
          }
          final r = await sent;
          store.onRead = null;
          t.nb.syncHook = null;

          expect(turned, isTrue, reason: 'the write reached the wait');
          expect(r, isA<AiLinkError>(), reason: 'written unasked');
          expect((r as AiLinkError).message, aiAskChangedText);
          expect(asked.where((a) => a.perWrite), isEmpty);
          expect(savedText(t.a), 'old');
          if (kind.startsWith('open')) expect(dataOf(t.nb, 'ba')['text'], 'old');
          expect(states(), anyOf(isEmpty, ['started', 'void']));

          expectWritten(await append(t.nb, t.code, id: id, expect: read));
          expect(asked.where((a) => a.perWrite), hasLength(1), reason: 'the retry is asked');
          expect(copies(savedText(t.a)), 1);
        });
      }
    }

    // Rule 6: a failure before the last check said yes voids the try; the retry
    // lands once.
    for (final closed in [true, false]) {
      test('${closed ? 'closed' : 'open'} page: the save fails before the last check: the try is void, nothing is written, the retry lands', () async {
        final store = _SyncingStore(pages);
        final t = await page(closed, store: store);
        final read = savedRevision(t.a);
        store.beforeWrite = () => throw const FileSystemException('disk error before the replace');
        final r = await append(t.nb, t.code, id: 'e1', expect: read);
        expect(r, isA<AiLinkError>());
        expect(states(), ['started', 'void']);
        expect(savedText(t.a), 'old');
        expectWritten(await append(t.nb, t.code, id: 'e1', expect: read));
        expect(copies(savedText(t.a)), 1);
        expect(states(), ['started', 'void', 'started', 'landed']);
      });
    }

    // Rule 5 and 7 of the one-snapshot design: a file that changes between the
    // snapshot and the publish is judged again on the new file: stale, its
    // bytes untouched, the first round's row void.
    test('closed page: the file changes between the snapshot and the publish: stale on the new file, the other writer\'s bytes kept, the first row void', () async {
      final store = _SyncingStore(pages);
      final t = await page(true, store: store);
      final read = savedRevision(t.a);
      store.beforeWrite = () => syncWrites(t.a, 'old plus sync');
      final r = await append(t.nb, t.code, id: 'e1', expect: read);
      expectStale(r, revision: savedRevision(t.a));
      expect(savedText(t.a), 'old plus sync');
      expect(states(), ['started', 'void']);
    });

    // The screen shows the page's AI box disallowed, the file does not: the
    // difference is stale with no revision, never judged.
    test('open page: a restriction typed on screen while the replace waits: stale with no revision, nothing written', () async {
      final store = _SyncingStore(pages);
      final t = await page(false, store: store);
      final read = savedRevision(t.a);
      store.pauseBeforeWrite = () async => t.nb.current!.updateMeta(t.nb.current!.page.meta.withBoxType('test.ai', false));
      final r = await append(t.nb, t.code, expect: read);
      expectStale(r);
      expect(aiStaleRevisionIn((r as AiLinkError).message), isNull);
      expect(copies(savedText(t.a)), 0);
    });

    // Writes the file of page [id] with its meta changed by [change], as a sync
    // client would: the app is not told.
    void syncMeta(String id, PageMeta Function(PageMeta) change) {
      final disk = readPage(fileOf(id).readAsStringSync());
      fileOf(id).writeAsStringSync(writePage(disk.withMeta(change(disk.meta))));
    }

    // Test 4 (R-3): under Ask with an unfinished entry, the file says the box
    // type is not allowed and the screen does not: one read of the page, refused,
    // and the box is never decoded.
    test('open page, ask before each write, an unfinished entry: a type restriction in the file: one read, not writable, nothing decoded', () async {
      final store = _SyncingStore(pages);
      final t = await page(false, store: store);
      final read = savedRevision(t.a);
      await service.setAskBeforeWrite('ba', true);
      earlier(t.code, 'started', before: read, after: 'aaaaaaaaaaaaaaaa');
      syncMeta(t.a, (m) => m.withBoxType('test.ai', false));
      final bytes = fileOf(t.a).readAsBytesSync();
      var reads = 0;
      store.onRead = () => reads++;
      _Codec.decodes = 0;
      final r = await append(t.nb, t.code, id: 'e1', expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.notWritable);
      expect(_Codec.decodes, 0);
      expect(reads, 1, reason: 'the precheck is one read of the saved page');
      expect(asked.where((a) => a.perWrite), isEmpty);
      expect(fileOf(t.a).readAsBytesSync(), bytes);
    });

    // Test 5a/5c: the saved parentId puts the page under a parent that
    // disallows the box type; the index still has it at the top.
    for (final closed in [true, false]) {
      test('${closed ? 'closed' : 'open'} page: the saved parentId moves the page under a restricting parent: not writable, nothing decoded, file untouched', () async {
        final t = await page(closed);
        final parent = closed ? t.nb.currentId! : await t.nb.createPage();
        await t.nb.setBoxType(parent, 'test.ai', false);
        await t.nb.flush();
        if (!closed) await t.nb.open(t.a);
        final read = savedRevision(t.a);
        syncMeta(t.a, (m) => m.withParent(parent));
        final bytes = fileOf(t.a).readAsBytesSync();
        _Codec.decodes = 0;
        final r = await append(t.nb, t.code, expect: read);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.notWritable, reason: r.message);
        expect(_Codec.decodes, 0);
        expect(fileOf(t.a).readAsBytesSync(), bytes);
      });
    }

    // The parent came with the same sync: its file is beside the page, and the
    // index has never heard of it.
    test('closed page whose saved parent is a file the app has not seen yet that disallows the box type: not writable, nothing decoded, file untouched', () async {
      final t = await page(true);
      const parent = 'abcdef0123456789';
      final blank = readPage(fileOf(t.nb.currentId!).readAsStringSync());
      final raw = (jsonDecode(writePage(blank.withMeta(blank.meta.withBoxType('test.ai', false)))) as Map).cast<String, Object?>();
      fileOf(parent).writeAsStringSync(jsonEncode(raw).replaceAll(t.nb.currentId!, parent));
      expect(readPage(fileOf(parent).readAsStringSync()).id, parent);
      final read = savedRevision(t.a);
      syncMeta(t.a, (m) => m.withParent(parent));
      final bytes = fileOf(t.a).readAsBytesSync();
      _Codec.decodes = 0;
      final r = await append(t.nb, t.code, expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.notWritable, reason: r.message);
      expect(_Codec.decodes, 0);
      expect(fileOf(t.a).readAsBytesSync(), bytes);
    });

    // The standalone folders share one tree: the parent may have come to another of them.
    test('closed page whose saved parent is a file the app has not seen yet, in another folder of pages in no binder: not writable, nothing decoded, file untouched', () async {
      final t = await page(true);
      await t.nb.addStandaloneFolder(folder.path);
      await t.nb.flush();
      const parent = 'abcdef0123456789';
      final off = PageMeta.create(id: parent, title: '', order: 9).withBoxType('test.ai', false);
      File('${folder.path}/$parent.canvas').writeAsStringSync(writePage(NotedPage.create(off)));
      syncMeta(t.a, (m) => m.withParent(parent));
      final read = savedRevision(t.a);
      final bytes = fileOf(t.a).readAsBytesSync();
      _Codec.decodes = 0;
      final r = await append(t.nb, t.code, expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.notWritable, reason: r.message);
      expect(_Codec.decodes, 0);
      expect(fileOf(t.a).readAsBytesSync(), bytes);
    });

    // The parents are read again under the folder lock: that read must not wait
    // for the write that makes it (a reading gives way to a live write for 10 s).
    for (final open in [false, true]) {
      test('${open ? 'open' : 'closed'} subpage: a conditional append lands without waiting for itself', () async {
        final nb = make(recovery: Directory('${root.path}/rec'));
        await nb.load();
        final parent = nb.currentId!;
        final child = await nb.createPage(parentId: parent);
        nb.current!.insertBox(box('ba', text: 'old'));
        await nb.flush();
        final code = await issue('ba');
        if (!open) await nb.open(parent);
        var waited = false;
        NotebookSteward.stewardPageReadHookForTest = (step) async {
          if (step == 'waiting') waited = true;
        };
        addTearDown(() => NotebookSteward.stewardPageReadHookForTest = null);
        expectWritten(await append(nb, code, id: 'e1', expect: savedRevision(child)));
        expect(copies(savedText(child)), 1);
        expect(waited, isFalse, reason: 'no read of the write waited for the write');
      });
    }

    // 0304: a conditional append published and not confirmed is neither stale
    // nor sent again: its try stays started, and the retry settles from the file.
    for (final closed in [true, false]) {
      test('${closed ? 'closed' : 'open'} page: a conditional append whose publication is not confirmed: unsure, the try stays started, the retry is a duplicate', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        addTearDown(() => t.nb.asideFinalReadHookForTest = null);
        t.nb.asideFinalReadHookForTest = (_) async {
          t.nb.asideFinalReadHookForTest = null;
          final disk = readPage(fileOf(t.a).readAsStringSync());
          fileOf(t.a).writeAsStringSync(writePage(disk.insertNode(box('bz', text: 'synced'))));
        };
        final r = await append(t.nb, t.code, id: 'e1', expect: read);
        expect(t.nb.asideFinalReadHookForTest, isNull);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).message, aiPublicationUnsureText);
        expect(states(), ['started']);
        expectWritten(await append(t.nb, t.code, id: 'e1', expect: read), duplicate: true);
        expect(copies(savedText(t.a)), 1);
      });

      test('${closed ? 'closed' : 'open'} page whose file starts with a byte order mark: a publish that fails after the replace is read back as landed', () async {
        final store = _SyncingStore(pages);
        final t = await page(closed, store: store);
        final f = fileOf(t.a);
        f.writeAsStringSync('\u{FEFF}${f.readAsStringSync()}');
        if (!closed) await t.nb.checkFile(f.path);
        final read = savedRevision(t.a);
        store.afterWrite = () async => throw const FileSystemException('failed after the replace');
        expectWritten(await append(t.nb, t.code, id: 'e1', expect: read), duplicate: false, revision: savedRevision(t.a));
        expect(states(), ['started', 'landed']);
        expect(f.readAsBytesSync().take(3), [0xEF, 0xBB, 0xBF]);
        expect(copies(savedText(t.a)), 1);
      });

      // Another file is found at the page's place after a yes: whether it holds
      // this write can't be told (0304, 0308).
      test('${closed ? 'closed' : 'open'} page: another file takes the page\'s place during the publish of a conditional append: unsure, the try stays started, both versions kept', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        final older = fileOf(t.a).readAsBytesSync();
        String? newer;
        addTearDown(() => debugAfterMoveAside = null);
        debugAfterMoveAside = (target) async {
          debugAfterMoveAside = null;
          final disk = readPage(utf8.decode(older));
          newer = writePage(disk.insertNode(box('bz', text: 'synced')));
          File(target).writeAsStringSync(newer!);
        };
        final r = await append(t.nb, t.code, id: 'e1', expect: read);
        expect(newer, isNotNull);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).message, aiPublicationUnsureText);
        expect(states(), ['started']);
        expect(fileOf(t.a).readAsStringSync(), newer);
      });
    }

    // A write without `expect_revision` to a closed page whose replace lands and
    // then fails with the folder still there (a network folder that lost the
    // answer): never told as "nothing was changed", which the AI would send again.
    for (final (mode, id) in [('append', null), ('append', 'e1'), ('replace', null)]) {
      final what = 'closed page: an unconditional $mode${id == null ? '' : ' with an entry_id'}';
      Future<AiLinkResponse> send(Notebook nb, String code) => mode == 'append'
          ? append(nb, code, id: id)
          : nb.handleAiLink(AiLinkWriteBox(code: code, session: 's1', box: 'ba', mode: AiLinkMode.replace, content: tail));

      for (final (name, error) in <(String, Exception)>[
        ('a file error', const FileSystemException('late error')),
        ('a notebook error', const NotebookException('late error')),
      ]) {
        test('$what that lands and then fails with $name is answered as written', () async {
          final store = _SyncingStore(pages);
          final t = await page(true, store: store);
          store.afterWrite = () async => throw error;
          expectWritten(await send(t.nb, t.code), duplicate: false, revision: savedRevision(t.a));
          expect(copies(savedText(t.a)), 1);
          expect(states(), id == null ? isEmpty : ['started', 'landed']);
          if (id != null) {
            expectWritten(await send(t.nb, t.code), duplicate: true);
            expect(copies(savedText(t.a)), 1);
          }
          // The app took the page in as saved: opened, it shows the write.
          await t.nb.open(t.a);
          expect(copies(dataOf(t.nb, 'ba')['text']! as String), 1);
        });
      }

      test('$what that fails after the replace, with another version in the file since: unsure, and sent again it is there once', () async {
        final store = _SyncingStore(pages);
        final t = await page(true, store: store);
        final before = fileOf(t.a).readAsStringSync();
        store.afterWrite = () async {
          expect(copies(savedText(t.a)), 1, reason: 'it landed');
          fileOf(t.a).writeAsStringSync(before);
          throw const FileSystemException('late error');
        };
        final r = await send(t.nb, t.code);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).message, id == null ? aiReplaceUnsureText : aiEntryUnsureText);
        expect(states(), id == null ? isEmpty : ['started']);
        expect(copies(savedText(t.a)), 0);
        expectWritten(await send(t.nb, t.code), duplicate: false);
        expect(copies(savedText(t.a)), 1);
      });

      test('$what that lands, its folder gone right after and nothing to keep it in: unsure', () async {
        final store = _SyncingStore(pages);
        File('${root.path}/rec').writeAsStringSync('in the way'); // recovery can not write
        final (:nb, :a, :code) = await page(true, store: store);
        store.afterWrite = () async {
          expect(copies(savedText(a)), 1, reason: 'it landed');
          pages.deleteSync(recursive: true);
          throw const FileSystemException('late error');
        };
        final r = await send(nb, code);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).message, id == null ? aiReplaceUnsureText : aiEntryUnsureText);
        expect(states(), id == null ? isEmpty : ['started']);
      });

      // Another file at the page's place after a yes leaves open whether the write
      // was there first; the next round then refuses.
      test('$what whose first round may have landed and whose next is refused: unsure, not the refusal', () async {
        final t = await page(true);
        addTearDown(() => debugAfterMoveAside = null);
        debugAfterMoveAside = (target) async {
          debugAfterMoveAside = null;
          File(target).writeAsStringSync('{"nodes": ['); // half written by a sync
        };
        final r = await send(t.nb, t.code);
        expect(debugAfterMoveAside, isNull);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).message, id == null ? aiReplaceUnsureText : aiEntryUnsureText);
        expect(states(), id == null ? isEmpty : ['started']);
      });
    }

    // The page came with a conflict in another box that the app hasn't heard of:
    // a write taken in after its error says so in the page list, as a save would.
    test('closed page: an append that lands and then fails, on a page synced in with a conflict: the page is listed as conflicted', () async {
      final store = _SyncingStore(pages);
      final t = await page(true, store: store);
      final disk = readPage(fileOf(t.a).readAsStringSync());
      fileOf(t.a).writeAsStringSync(
        writePage(disk.insertNode(box('bc', text: 'mine').withConflict(BoxConflict.other(node: box('bc', text: 'theirs').toRaw(), at: 5)))),
      );
      expect(t.nb.hasConflict(t.a), isFalse);
      store.afterWrite = () async => throw const FileSystemException('late error');
      expectWritten(await append(t.nb, t.code), duplicate: false);
      expect(store.afterWrite == null, isTrue);
      expect(t.nb.hasConflict(t.a), isTrue);
    });

    test('closed page: an append without a revision whose every publish try meets a sharing violation: void, and sent again after another append it lands', () async {
      final t = await page(true);
      final bytes = fileOf(t.a).readAsBytesSync();
      var refused = 0;
      void restore() {
        debugPublishAsAndroid = null;
        nonLinkPublisher = null;
        debugSharingAsWindows = null;
        debugSharingRetryDelays = null;
      }

      addTearDown(restore);
      debugSharingAsWindows = true;
      debugSharingRetryDelays = const [Duration.zero, Duration.zero];
      debugPublishAsAndroid = true;
      nonLinkPublisher = (from, to, hook, {retainLink = false}) {
        hook?.call();
        if (to.endsWith('${t.a}.canvas') && File(from).readAsStringSync().contains('wombat')) {
          refused++;
          throw FileSystemException('held', to, const OSError('', 32));
        }
        if (File(to).existsSync()) return false;
        File(from).renameSync(to);
        return true;
      };
      final r = await append(t.nb, t.code, id: 'e1');
      restore();
      expect(refused, 3, reason: 'every try of the publish was refused');
      expect((r as AiLinkError).message, AiLinkCode.saveFailed.defaultMessage);
      expect(fileOf(t.a).readAsBytesSync(), bytes);
      expect(states(), ['started', 'void']);
      expectWritten(await append(t.nb, t.code, id: 'e2', content: 'another entry'), duplicate: false);
      expectWritten(await append(t.nb, t.code, id: 'e1'), duplicate: false);
      expect(copies(savedText(t.a)), 1);
    });

    // Every try of the publish refused by the system with a sharing violation and
    // the original put back: nothing was installed, so the try is void.
    for (final closed in [true, false]) {
      for (final mode in ['append', 'replace']) {
        test('${closed ? 'closed' : 'open'} page: a conditional $mode whose every publish try meets a sharing violation: nothing was written, and sent again it lands once', () async {
          final t = await page(closed);
          final read = savedRevision(t.a);
          final bytes = fileOf(t.a).readAsBytesSync();
          var refused = 0;
          void restore() {
            debugPublishAsAndroid = null;
            nonLinkPublisher = null;
            debugSharingAsWindows = null;
            debugSharingRetryDelays = null;
          }

          addTearDown(restore);
          debugSharingAsWindows = true;
          debugSharingRetryDelays = const [Duration.zero, Duration.zero];
          debugPublishAsAndroid = true;
          nonLinkPublisher = (from, to, hook, {retainLink = false}) {
            hook?.call();
            // The new page's temporary file; the original going back is let through.
            if (to.endsWith('${t.a}.canvas') && File(from).readAsStringSync().contains('wombat')) {
              refused++;
              throw FileSystemException('held', to, const OSError('', 32));
            }
            if (File(to).existsSync()) return false;
            File(from).renameSync(to);
            return true;
          };
          Future<AiLinkResponse> send() => mode == 'append'
              ? append(t.nb, t.code, id: 'e1', expect: read)
              : t.nb.handleAiLink(
                  AiLinkWriteBox(code: t.code, session: 's1', box: 'ba', mode: AiLinkMode.replace, content: tail, expectRevision: read),
                );
          final r = await send();
          restore();
          expect(refused, 3, reason: 'every try of the publish was refused');
          expect(r, isA<AiLinkError>());
          expect((r as AiLinkError).code, AiLinkCode.saveFailed);
          expect(r.message, contains('nothing was written'));
          expect(fileOf(t.a).readAsBytesSync(), bytes);
          expect(states(), mode == 'append' ? ['started', 'void'] : isEmpty);
          expectWritten(await send());
          expect(copies(savedText(t.a)), 1);
          expect(states(), mode == 'append' ? ['started', 'void', 'started', 'landed'] : isEmpty);
        });
      }
    }

    // A page above that was read and isn't a page Noted understands stays so:
    // the refusal says it, and names no page. One that is only away does not.
    for (final closed in [true, false]) {
      for (final kind in ['not a page', 'not text', 'another page', 'from a newer Noted', 'not downloaded']) {
        test('${closed ? 'closed' : 'open'} page whose saved parent is $kind: refused, ${kind == 'not downloaded' ? 'try again' : 'and told that it can not be read now'}', () async {
          final t = await page(closed);
          final parent = closed ? t.nb.currentId! : await t.nb.createPage();
          await t.nb.createPage();
          if (!closed) await t.nb.open(t.a);
          syncMeta(t.a, (m) => m.withParent(parent));
          if (!closed) await t.nb.checkFile(fileOf(t.a).path);
          final read = savedRevision(t.a);
          final bytes = fileOf(t.a).readAsBytesSync();
          final path = '${pages.path}${Platform.pathSeparator}$parent.canvas';
          switch (kind) {
            case 'not a page':
              File(path).writeAsStringSync('{"nodes": [');
            case 'not text':
              File(path).writeAsBytesSync([0x7B, 0xFF, 0xFE, 0x7D]);
            case 'from a newer Noted':
              final text = File(path).readAsStringSync();
              final newer = text.replaceFirst(RegExp(r'"format":\s*\d+'), '"format": 9999');
              File(path).writeAsStringSync(newer);
              expect(() => readPage(newer), throwsA(isA<UnsupportedPageFormatException>()));
            case 'another page':
              File(path).writeAsStringSync(File(path).readAsStringSync().replaceAll(parent, 'abcdef0123456789'));
            default:
              debugMarkDataless(path);
              addTearDown(() => debugUnmarkDataless(path));
          }
          final r = await append(t.nb, t.code, id: 'e1', expect: read);
          expect(r, isA<AiLinkError>());
          expect((r as AiLinkError).code, AiLinkCode.busy);
          if (kind == 'not downloaded') {
            expect(r.message, isNot(aiPageAboveUnreadableText));
          } else {
            expect(r.message, "A page above this one can't be read in Noted now, so nothing was changed. Sending this again only helps once it can be read.");
          }
          expect(r.message, isNot(contains(parent)));
          expect(states(), isEmpty);
          expect(fileOf(t.a).readAsBytesSync(), bytes);
        });
      }
    }

    // Codex run-diff-15 R-3: without expect_revision, an unfinished entry under
    // Ask is settled by a second read of the page; one that disallows the box
    // type is not decoded.
    test('closed page, ask before each write, an unfinished entry, no revision: a type restriction that arrives before the settling read: nothing decoded, not asked', () async {
      final store = _SyncingStore(pages);
      final t = await page(true, store: store);
      final read = savedRevision(t.a);
      await service.setAskBeforeWrite('ba', true);
      earlier(t.code, 'started', before: read, after: 'aaaaaaaaaaaaaaaa');
      // Three reads see the page as it was (the lookups and the precheck); the
      // settling read comes after them.
      var reads = 0;
      store.beforeRead = () {
        if (++reads != 4) return;
        syncMeta(t.a, (m) => m.withBoxType('test.ai', false));
        _Codec.decodes = 0;
      };
      final r = await append(t.nb, t.code, id: 'e1');
      expect(reads, greaterThan(3), reason: 'the page was read again');
      expect(r, isA<AiLinkError>());
      expect(_Codec.decodes, 0);
      expect(asked.where((a) => a.perWrite), isEmpty);
      expect(copies(savedText(t.a)), 0);
    });

    // Codex 2026-12-17 R-1: the saved parent is a standalone page in another
    // standalone folder (the standalone folders share one tree): it is read from
    // its own folder, and its restriction applies.
    test('closed page whose saved parent is a standalone page in another folder that disallows the box type: not writable, nothing decoded, file untouched', () async {
      final t = await page(true);
      final second = await Directory('${root.path}/second').create();
      final loc = await t.nb.addStandaloneFolder(second.path);
      final parent = await t.nb.createPage(folderPath: loc);
      await t.nb.flush();
      final parentFile = File('${second.path}/$parent.canvas');
      expect(parentFile.existsSync(), isTrue, reason: 'the parent is in the other folder');
      final pd = readPage(parentFile.readAsStringSync());
      parentFile.writeAsStringSync(writePage(pd.withMeta(pd.meta.withBoxType('test.ai', false))));
      final read = savedRevision(t.a);
      syncMeta(t.a, (m) => m.withParent(parent));
      final bytes = fileOf(t.a).readAsBytesSync();
      _Codec.decodes = 0;
      final r = await append(t.nb, t.code, expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.notWritable, reason: r.message);
      expect(_Codec.decodes, 0);
      expect(fileOf(t.a).readAsBytesSync(), bytes);
    });

    // Codex 2026-12-17 R-2: the saved parent's file is replaced by one that
    // disallows the box type after the snapshot, while the write waits for the
    // folder lock (the watcher has not told the index): busy, the try void.
    for (final open in [false, true]) {
      test('${open ? 'open' : 'closed'} page: the saved parent disallows the box type after the snapshot, before the last check: busy, the try is void, nothing written', () async {
        final nb = make(recovery: Directory('${root.path}/rec'));
        await nb.load();
        final parent = nb.currentId!;
        final child = await nb.createPage(parentId: parent);
        nb.current!.insertBox(box('ba', text: 'old'));
        await nb.flush();
        final code = await issue('ba');
        if (!open) await nb.open(parent);
        final file = File('${pages.path}/$child.canvas');
        final read = boxContentRevision((readPage(file.readAsStringSync()).node('ba')! as BoxRecord).data!.decode());
        final bytes = file.readAsBytesSync();
        final parentFile = File('${pages.path}/$parent.canvas');
        var fired = false;
        nb.syncHook = (point, _) async {
          if (point != 'ancestor-gate' || fired) return;
          fired = true;
          final pd = readPage(parentFile.readAsStringSync());
          parentFile.writeAsStringSync(writePage(pd.withMeta(pd.meta.withBoxType('test.ai', false))));
        };
        final r = await append(nb, code, id: 'e1', expect: read);
        nb.syncHook = null;
        expect(fired, isTrue);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).wireCode, 'busy', reason: r.message);
        expect(states(), ['started', 'void']);
        expect(file.readAsBytesSync(), bytes);
      });
    }

    // Codex 2026-12-29 R-3: the saved parent, or the parent's own parent, is not
    // in the folder when the snapshot is taken; it arrives by sync while the
    // write waits for the folder lock, before the index knows it.
    for (final open in [false, true]) {
      for (final above in ['parent', 'grandparent']) {
        for (final restricts in [true, false]) {
          test('${open ? 'open' : 'closed'} page: a missing $above that ${restricts ? 'disallows' : 'allows'} the box type arrives before the last check: busy, the try is void, nothing written', () async {
            final nb = make(recovery: Directory('${root.path}/rec'));
            await nb.load();
            final parent = nb.currentId!;
            final child = await nb.createPage(parentId: parent);
            nb.current!.insertBox(box('ba', text: 'old'));
            await nb.flush();
            final code = await issue('ba');
            if (!open) await nb.open(parent);
            const missing = '00000000000000aa';
            syncMeta(above == 'parent' ? child : parent, (m) => m.withParent(missing));
            final file = File('${pages.path}/$child.canvas');
            final read = savedRevision(child);
            final bytes = file.readAsBytesSync();
            var fired = false;
            nb.syncHook = (point, _) async {
              if (point != 'ancestor-gate' || fired) return;
              fired = true;
              var meta = PageMeta.create(id: missing, title: 'Above', order: 0);
              if (restricts) meta = meta.withBoxType('test.ai', false);
              File('${pages.path}/$missing.canvas').writeAsStringSync(writePage(NotedPage.create(meta)));
            };
            final r = await append(nb, code, id: 'e1', expect: read);
            nb.syncHook = null;
            expect(fired, isTrue);
            expect(r, isA<AiLinkError>());
            expect((r as AiLinkError).wireCode, 'busy', reason: r.message);
            expect(states(), ['started', 'void']);
            expect(file.readAsBytesSync(), bytes);
            // Sent again, it is judged under the page that is there now.
            final again = await append(nb, code, id: 'e1', expect: read);
            if (restricts) {
              expect((again as AiLinkError).code, AiLinkCode.notWritable, reason: again.message);
              expect(file.readAsBytesSync(), bytes);
            } else {
              expectWritten(again);
            }
          });
        }
      }
    }

    // Test 5b: the binder's file disallows the box type; the in-memory binder
    // does not know yet.
    test('closed page in a binder: the binder file disallows the box type: not writable, nothing decoded, file untouched', () async {
      final nb = make(recovery: Directory('${root.path}/rec'));
      await nb.load();
      final s = await nb.addBinder(folder.path);
      final p = await nb.createPage(binderPath: s.path);
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage(binderPath: s.path); // p is closed now
      final file = File('${folder.path}/$p.canvas');
      final read = boxContentRevision((readPage(file.readAsStringSync()).node('ba')! as BoxRecord).data!.decode());
      final binderFile = File('${folder.path}/$binderFileName');
      binderFile.writeAsStringSync(Binder.parse(binderFile.readAsStringSync()).withBoxType('test.ai', false).write());
      final bytes = file.readAsBytesSync();
      _Codec.decodes = 0;
      final r = await append(nb, code, expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, AiLinkCode.notWritable, reason: r.message);
      expect(_Codec.decodes, 0);
      expect(file.readAsBytesSync(), bytes);
    });

    // Codex 2026-12-17 R-2: the binder file, same id, is replaced by one that
    // disallows the box type while the write waits for the folder lock: the check
    // under the lock reads it, and the write is busy and its try void.
    test('closed page in a binder: the binder file disallows the box type after the snapshot, before the last check: busy, the try is void, nothing written', () async {
      final nb = make(recovery: Directory('${root.path}/rec'));
      await nb.load();
      final s = await nb.addBinder(folder.path);
      final p = await nb.createPage(binderPath: s.path);
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.createPage(binderPath: s.path); // p is closed now
      final file = File('${folder.path}/$p.canvas');
      final read = boxContentRevision((readPage(file.readAsStringSync()).node('ba')! as BoxRecord).data!.decode());
      final binderFile = File('${folder.path}/$binderFileName');
      final bytes = file.readAsBytesSync();
      var fired = false;
      nb.syncHook = (point, _) async {
        if (point != 'binder-gate' || fired) return;
        fired = true;
        binderFile.writeAsStringSync(Binder.parse(binderFile.readAsStringSync()).withBoxType('test.ai', false).write());
      };
      final r = await append(nb, code, id: 'e1', expect: read);
      nb.syncHook = null;
      expect(fired, isTrue);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).wireCode, 'busy', reason: r.message);
      expect(states(), ['started', 'void']);
      expect(file.readAsBytesSync(), bytes);
    });

    // Test 6: the index changes between the snapshot and the last check: the
    // write is busy and its try is void.
    test('closed page: a parent restricted in the index between the snapshot and the last check: busy, the try is void, nothing written', () async {
      final store = _SyncingStore(pages);
      final nb = make(store: store, recovery: Directory('${root.path}/rec'));
      await nb.load();
      final parent = nb.currentId!;
      final child = await nb.createPage(parentId: parent);
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      await nb.open(parent);
      final file = File('${pages.path}/$child.canvas');
      final read = boxContentRevision((readPage(file.readAsStringSync()).node('ba')! as BoxRecord).data!.decode());
      final bytes = file.readAsBytesSync();
      store.pauseBeforeWrite = () async => nb.setBoxType(parent, 'test.ai', false);
      final r = await append(nb, code, id: 'e1', expect: read);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).wireCode, 'busy');
      expect(states(), ['started', 'void']);
      expect(file.readAsBytesSync(), bytes);
    });

    // Test 9: sealed in the file, not on the screen: refused with the seal text.
    for (final closed in [true, false]) {
      test('${closed ? 'closed' : 'open'} page: the box is sealed in the file and not on the screen: not writable with the seal text', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        final disk = readPage(fileOf(t.a).readAsStringSync());
        final b = disk.node('ba')! as BoxRecord;
        fileOf(t.a).writeAsStringSync(writePage(disk.replaceNode(b.withSeal(BoxSeal(rev: b.rev, at: 1, by: 'steward')))));
        final bytes = fileOf(t.a).readAsBytesSync();
        final r = await append(t.nb, t.code, expect: read);
        expect(r, isA<AiLinkError>());
        expect((r as AiLinkError).code, AiLinkCode.notWritable);
        expect(r.message, sealedBoxText);
        expect(fileOf(t.a).readAsBytesSync(), bytes);
      });
    }

    // Test 11: the page is opened between the first read of the closed path and
    // its re-read: the write is made once, and the open page shows it.
    test('closed page opened between the first read and the re-read: written once, and the open page shows it', () async {
      final t = await page(true);
      final read = savedRevision(t.a);
      var opened = false;
      Future<void>? opening;
      // The open is queued behind the write's job (a job never queues another).
      t.nb.syncHook = (point, _) async {
        if (point != 'closed-before-write' || opened) return;
        opened = true;
        opening = Zone.root.run(() => t.nb.open(t.a));
      };
      final r = await append(t.nb, t.code, id: 'e1', expect: read);
      t.nb.syncHook = null;
      expect(opened, isTrue);
      expectWritten(r);
      await opening;
      await t.nb.flush();
      expect(t.nb.currentId, t.a);
      expect(copies(savedText(t.a)), 1);
      expect(copies(dataOf(t.nb, 'ba')['text']! as String), 1);
    });

    // Revision 6, rule 1 (0027): a parent the location doesn't hold, or a parent
    // loop, ends the chain where the page tree ends it; the write is not busy.
    for (final closed in [true, false]) {
      test('${closed ? 'closed' : 'open'} page whose saved parent is not in the folder (an orphan): a conditional append lands', () async {
        final t = await page(closed);
        final read = savedRevision(t.a);
        syncMeta(t.a, (m) => m.withParent('0000000000000000'));
        final bytes = fileOf(t.a).readAsBytesSync();
        final r = await append(t.nb, t.code, expect: savedRevision(t.a));
        expectWritten(r);
        expect(fileOf(t.a).readAsBytesSync(), isNot(bytes));
        expect(copies(savedText(t.a)), 1);
        expect(read, isNotEmpty);
      });
    }

    // Codex 2026-12-17 R-4: a saved parentId that is not a page id ends the chain
    // before any path is built from it: nothing outside the folder is read.
    for (final bad in ['../outside', '/outside', 'C:/outside', 'a/b', '..']) {
      test('closed page whose saved parentId is "$bad": the chain ends there, nothing outside the folder is read, the append lands', () async {
        final store = _SyncingStore(pages);
        final t = await page(true, store: store);
        final read = savedRevision(t.a);
        // A page file outside the folder that would restrict AI boxes.
        final outside = File('${root.path}/outside.canvas');
        final disk = readPage(fileOf(t.a).readAsStringSync());
        outside.writeAsStringSync(writePage(disk.withMeta(disk.meta.withBoxType('test.ai', false))));
        syncMeta(t.a, (m) => m.withParent(bad));
        store.readIds.clear();
        expectWritten(await append(t.nb, t.code, expect: savedRevision(t.a)));
        expect(store.readIds, isNot(contains(bad)), reason: 'the parentId was never given to the store');
        expect(copies(savedText(t.a)), 1);
        expect(read, isNotEmpty);
      });
    }

    test('closed page in a parent loop: a conditional append lands', () async {
      final t = await page(true);
      final other = t.nb.currentId!;
      final read = savedRevision(t.a);
      syncMeta(t.a, (m) => m.withParent(other));
      syncMeta(other, (m) => m.withParent(t.a));
      expectWritten(await append(t.nb, t.code, expect: read));
      expect(copies(savedText(t.a)), 1);
    });

    // The screen shows a conflict that sync has already resolved in the file:
    // the file decides, so the append that names the file's revision lands.
    test('open page: the screen shows a conflict the file has resolved since: an append naming the file\'s revision lands', () async {
      final t = await page(false);
      final disk = readPage(fileOf(t.a).readAsStringSync());
      final ba = disk.node('ba')! as BoxRecord;
      final other = box('bx', text: 'theirs');
      fileOf(t.a).writeAsStringSync(writePage(disk.replaceNode(ba.withConflict(BoxConflict.other(node: other.toRaw(), at: 5)))));
      t.nb.dispose();
      opened.remove(t.nb);
      final nb = make(saveDelay: const Duration(hours: 1));
      await nb.load();
      await nb.open(t.a);
      expect((nb.current!.page.node('ba')! as BoxRecord).isConflicted, isTrue, reason: 'the screen shows the conflict');
      // Sync resolves it in the file; the app is not told.
      final now = readPage(fileOf(t.a).readAsStringSync());
      final resolved = (now.node('ba')! as BoxRecord).withoutConflicts();
      fileOf(t.a).writeAsStringSync(
        writePage(now.replaceNode(resolved.withContent(data: RawJson.encode({'by': 'sync', 'text': 'resolved'}), dataVersion: 1, snapshotText: 'resolved', newRev: 'sync-rev'))),
      );
      final onFile = savedRevision(t.a);

      expectWritten(await append(nb, t.code, expect: onFile));
      expect(savedText(t.a), 'resolved wombat');
    });

    // The box's type is disallowed on the page: its box is never decoded, not
    // even to see whether the user has typing in it.
    for (final ask in [false, true]) {
      for (final id in [null, 'e1']) {
        if (!ask && id != null) continue;
        test('open page, the box type disallowed on the page${ask ? ', ask before each write' : ''}${id == null ? '' : ', with an entry_id'}: a conditional append is refused as not writable, and nothing is decoded', () async {
          final t = await page(false);
          final read = savedRevision(t.a);
          if (ask) await service.setAskBeforeWrite('ba', true);
          await t.nb.setBoxType(t.a, 'test.ai', false);
          _Codec.decodes = 0;
          final r = await append(t.nb, t.code, id: id, expect: read);
          expect(r, isA<AiLinkError>());
          expect((r as AiLinkError).code, AiLinkCode.notWritable);
          expect(_Codec.decodes, 0);
          expect(asked.where((a) => a.perWrite), isEmpty);
        });
      }
    }

    // R-3: the saved input is absent at the re-reads (the folder was removed),
    // and an empty folder is back by the time the replace gets its lock.
    test('closed page: a conditional append whose folder is gone at both re-reads and comes back without the page: nothing is created', () async {
      final t = await page(true);
      final read = savedRevision(t.a);
      // [pages] is reassigned by the setup of every test: this one's is kept.
      final dir = pages;
      final away = Directory('${dir.path}-away');
      final lock = Completer<void>();
      final background = <Future<void>>[];
      addTearDown(() => Future.wait(background));
      t.nb.syncHook = (p, _) async {
        if (p != 'closed-reread' || !dir.existsSync()) return;
        dir.renameSync(away.path);
        // Another job holds the folder, and an empty folder is back by the time
        // it is let go.
        background.add(t.nb.folderLocks.run(dir, () => lock.future));
        background.add(
          Future<void>.delayed(const Duration(milliseconds: 1200), () {
            dir.createSync(recursive: true);
            lock.complete();
          }),
        );
      };
      final r = await append(t.nb, t.code, expect: read);
      expect(r, isA<AiLinkError>(), reason: 'refused');
      expect((r as AiLinkError).code, AiLinkCode.saveFailed);
      await Future.wait(background);
      expect(dir.existsSync(), isTrue, reason: 'the folder came back');
      expect(File('${dir.path}/${t.a}.canvas').existsSync(), isFalse, reason: 'the page was not created again');
      expect(File('${away.path}/${t.a}.canvas').existsSync(), isTrue);
    });
  });

  group('entry_id', () {
    Directory recDir() => Directory('${root.path}/rec');
    File fileOf(String pageId) => File('${pages.path}/$pageId.canvas');
    BoxRecord savedBox(String pageId, [String id = 'ba']) => readPage(fileOf(pageId).readAsStringSync()).node(id)! as BoxRecord;
    String savedText(String pageId, [String id = 'ba']) => (savedBox(pageId, id).data!.decode()! as Map)['text']! as String;
    String savedRevision(String pageId) => boxContentRevision(savedBox(pageId).data!.decode());

    // [savedText] while a save may be under way: null in the moment a replace
    // has moved the file aside.
    String? savedNow(String pageId) {
      try {
        return savedText(pageId);
      } on FileSystemException {
        return null;
      }
    }

    const entry = ' wombat';
    int copies(String text) => entry.allMatches(text).length;

    AiLinkRequest appendReq(String code, {String? id = 'e1', String content = entry, String mode = 'append', String box = 'ba'}) =>
        AiLinkRequest.parse(
          jsonEncode({
            'noted': 'ai-link/3',
            'op': 'write_box',
            'code': code,
            'session': 's1',
            'app': 'Claude Code',
            'box': box,
            'mode': mode,
            'content': content,
            'entry_id': ?id,
          }),
        )!;
    Future<AiLinkResponse> append(Notebook nb, String code, {String? id = 'e1', String content = entry, bool Function()? clientOpen}) =>
        nb.handleAiLink(appendReq(code, id: id, content: content), clientOpen);

    void expectLanded(AiLinkResponse r) {
      expect(r, isA<AiLinkWritten>(), reason: r is AiLinkError ? r.message : '');
      expect((r as AiLinkWritten).duplicate, isFalse, reason: 'written now');
    }

    void expectDuplicate(AiLinkResponse r, {String? revision}) {
      expect(r, isA<AiLinkWritten>(), reason: r is AiLinkError ? r.message : '');
      expect((r as AiLinkWritten).duplicate, isTrue, reason: 'not written again');
      if (revision != null) expect(r.revision, revision);
    }

    void expectError(AiLinkResponse r, AiLinkCode code, [String? message]) {
      expect(r, isA<AiLinkError>(), reason: 'refused');
      expect((r as AiLinkError).code, code, reason: r.message);
      if (message != null) expect(r.message, message);
    }

    File appLog() => File('${data.path}/ai-entries.jsonl');
    List<Map<String, Object?>> rows() => [
      if (appLog().existsSync())
        for (final l in appLog().readAsLinesSync())
          if (l.trim().isNotEmpty) (jsonDecode(l) as Map).cast<String, Object?>(),
    ];
    List<Object?> states() => [for (final r in rows()) r['state']];

    // A row an earlier run of the app (or the server, on a line of its access
    // log) left about the entry, its time [ago].
    void earlier(
      String codeText,
      String state, {
      String? before,
      String? saved,
      String? after,
      String? page,
      bool byServer = false,
      Duration ago = const Duration(minutes: 1),
    }) {
      final time = DateTime.now().toUtc().subtract(ago).toIso8601String();
      final id = parseAiToken(codeText)!.id;
      (byServer ? service.mcpLog : appLog()).writeAsStringSync(
        '${jsonEncode({
          if (byServer) ...{
            'time': time,
            'target': {'kind': 'box', 'id': 'ba'},
            'op': 'write_entry',
            'result': 'ok',
          },
          't': time,
          'code': id,
          'box': 'ba',
          'entry': 'e1',
          'content': aiKeyHash(entry).substring(0, 16),
          'attempt': 'earlier',
          'state': state,
          'before': ?before,
          'saved': ?saved,
          'after': ?after,
          'page': ?page,
        })}\n',
        mode: FileMode.append,
      );
    }

    // As [withBox]; with [closed], the page is not the open one.
    Future<({Notebook nb, String a, String code})> page(bool closed, {PageStore? store, Duration? leaveLimit}) async {
      final nb = make(store: store, recovery: recDir(), leaveLimit: leaveLimit);
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      nb.current!.insertBox(box('bb', text: 'b-old'));
      await nb.flush();
      final code = await issue('ba');
      if (closed) await nb.createPage();
      return (nb: nb, a: a, code: code);
    }

    // The app closed and started again: nothing it only remembered is left.
    Future<Notebook> restart(Notebook old) async {
      await old.flush();
      old.dispose();
      opened.remove(old);
      service.dispose();
      service = AiAccessService(dataFolder: data);
      final nb = make(recovery: recDir());
      await nb.load();
      await nb.flush();
      return nb;
    }

    for (final closed in [false, true]) {
      final where = closed ? 'closed page' : 'open page';

      test('$where: a retried append lands once, and answers with the revision it landed at', () async {
        final t = await page(closed);
        final first = await append(t.nb, t.code);
        expectLanded(first);
        final at = (first as AiLinkWritten).revision;
        expect(at, savedRevision(t.a));
        expect(states(), ['started', 'landed']);
        expectDuplicate(await append(t.nb, t.code), revision: at);
        // Another append in between: the answer still names the revision the
        // entry landed at, never text this AI may not have read.
        expectLanded(await append(t.nb, t.code, id: 'e2', content: ' other'));
        expectDuplicate(await append(t.nb, t.code), revision: at);
        expect(savedText(t.a), 'old wombat other');
        final again = await restart(t.nb);
        expectDuplicate(await append(again, t.code), revision: at);
        expect(copies(savedText(t.a)), 1);
        expect([for (final e in service.log.entries()) if (e.op == 'write_box') e.extra['duplicate'] == true], [false, true, false, true, true]);
      });

      test('$where: first written by the closed server, then retried through the app: a duplicate', () async {
        final t = await page(closed);
        earlier(t.code, 'landed', after: 'aaaaaaaaaaaaaaaa', byServer: true);
        expectDuplicate(await append(t.nb, t.code), revision: 'aaaaaaaaaaaaaaaa');
        expect(savedText(t.a), 'old');
      });

      for (final byServer in [false, true]) {
        final who = byServer ? 'the server' : 'the app';
        test('$where: $who stopped between the started row and the publish: the retry lands', () async {
          final t = await page(closed);
          earlier(t.code, 'started', before: savedRevision(t.a), after: 'aaaaaaaaaaaaaaaa', byServer: byServer);
          expectLanded(await append(t.nb, t.code));
          expect(savedText(t.a), 'old wombat');
        });

        test('$where: $who stopped between the publish and the landed row: a duplicate, and the row is added', () async {
          final t = await page(closed);
          earlier(t.code, 'started', before: 'bbbbbbbbbbbbbbbb', after: savedRevision(t.a), byServer: byServer);
          expectDuplicate(await append(t.nb, t.code), revision: savedRevision(t.a));
          expect(savedText(t.a), 'old');
          expect(rows().last['state'], 'landed');
          expect(rows().last['attempt'], 'earlier');
        });

        test('$where: $who stopped, and the box changed since: it cannot be told, nothing is written', () async {
          final t = await page(closed);
          earlier(t.code, 'started', before: 'bbbbbbbbbbbbbbbb', after: 'aaaaaaaaaaaaaaaa', byServer: byServer);
          final file = fileOf(t.a).readAsStringSync();
          expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiEntryUnsureText);
          expect(fileOf(t.a).readAsStringSync(), file);
        });
      }

      // Area 3, R-4: another page's content is never this box's.
      test('$where: the file holds another page with the box as the try would have left it: not settled; the page back, the retry lands once', () async {
        final t = await page(closed);
        await t.nb.flush();
        final file = fileOf(t.a);
        final mine = file.readAsStringSync();
        final p = readPage(mine);
        final after = (p.node('ba')! as BoxRecord).withContent(
          data: RawJson.encode({'by': null, 'text': 'old$entry'}),
          dataVersion: 1,
          snapshotText: 'old$entry',
          newRev: 'r-other',
        );
        earlier(t.code, 'started', before: savedRevision(t.a), after: boxContentRevision(after.data!.decode()), page: t.a);
        final other = writePage(p.replaceNode(after)).replaceAll(RegExp('"pageId"\\s*:\\s*"${t.a}"'), '"pageId":"other"');
        expect(readPage(other).id, 'other');
        file.writeAsStringSync(other);
        final r = await append(t.nb, t.code);
        expect(r, isA<AiLinkError>(), reason: 'never a duplicate of what another page holds');
        if (!closed) expectError(r, AiLinkCode.saveFailed, aiEntryUnsureText);
        expect(states(), ['started']);
        expect(file.readAsStringSync(), other);
        file.writeAsStringSync(mine);
        await t.nb.checkFile(file.path);
        expectLanded(await append(t.nb, t.code));
        expectDuplicate(await append(t.nb, t.code));
        expect(savedText(t.a), 'old$entry');
      });

      test('$where: every row of a try names its page', () async {
        final t = await page(closed);
        expectLanded(await append(t.nb, t.code));
        expect([for (final r in rows()) r['page']], [t.a, t.a]);
      });

      for (final moved in [false, true]) {
        for (final byServer in [false, true]) {
          final who = byServer ? 'the server' : 'the app', what = moved ? 'moved to a binder' : 'renamed';
          // The page's id is in its file: a new title, or another binder, keeps it.
          Future<String> changed(Notebook nb, String id) async {
            if (moved) {
              final b = await nb.addBinder(folder.path);
              expect(await nb.moveToLocation(id, binderPath: b.path), isTrue, reason: 'set-up');
            } else {
              await nb.rename(id, 'Another title');
            }
            await nb.flush();
            return moved ? '${folder.path}/$id.canvas' : fileOf(id).path;
          }

          String textAt(String path) =>
              ((readPage(File(path).readAsStringSync()).node('ba')! as BoxRecord).data!.decode()! as Map)['text']! as String;

          test('$where: $who stopped after the publish, and the page was $what since: a duplicate', () async {
            final t = await page(closed);
            earlier(t.code, 'started', before: 'bbbbbbbbbbbbbbbb', after: savedRevision(t.a), page: t.a, byServer: byServer);
            final path = await changed(t.nb, t.a);
            expectDuplicate(await append(t.nb, t.code));
            expect(textAt(path), 'old');
          });

          test('$where: $who stopped before the publish, and the page was $what since: the retry lands once', () async {
            final t = await page(closed);
            earlier(t.code, 'started', before: savedRevision(t.a), after: 'aaaaaaaaaaaaaaaa', page: t.a, byServer: byServer);
            final path = await changed(t.nb, t.a);
            expectLanded(await append(t.nb, t.code));
            expectDuplicate(await append(t.nb, t.code));
            expect(textAt(path), 'old$entry');
          });
        }
      }

      for (final at in ['before', 'after']) {
        test('$where: the try was for another page, the box here as it was $at it: it cannot be told, nothing is written', () async {
          final t = await page(closed);
          final now = savedRevision(t.a);
          earlier(
            t.code,
            'started',
            before: at == 'before' ? now : 'bbbbbbbbbbbbbbbb',
            after: at == 'after' ? now : 'aaaaaaaaaaaaaaaa',
            page: 'another',
          );
          final file = fileOf(t.a).readAsStringSync();
          expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiEntryUnsureText);
          expect(fileOf(t.a).readAsStringSync(), file);
        });
      }

      test('$where: other content under the same id is refused', () async {
        final t = await page(closed);
        expectLanded(await append(t.nb, t.code));
        final file = fileOf(t.a).readAsStringSync();
        expectError(await append(t.nb, t.code, content: ' else'), AiLinkCode.badRequest, aiEntryOtherContentText);
        expect(fileOf(t.a).readAsStringSync(), file);
      });

      test('$where: after 24 hours the id counts as new', () async {
        final t = await page(closed);
        earlier(t.code, 'landed', after: 'aaaaaaaaaaaaaaaa', ago: const Duration(hours: 23, minutes: 59));
        expectDuplicate(await append(t.nb, t.code));
        service.entries.clock = () => DateTime.now().add(const Duration(minutes: 2));
        expectLanded(await append(t.nb, t.code));
        expect(savedText(t.a), 'old wombat');
      });

      test('$where: a started row that cannot be written: busy, and the page is unchanged', () async {
        final t = await page(closed);
        final file = fileOf(t.a).readAsStringSync();
        final way = Directory('${appLog().path}.lock')..createSync(); // the lock can't be taken
        expectError(await append(t.nb, t.code), AiLinkCode.busy, aiEntryLogText);
        expect(fileOf(t.a).readAsStringSync(), file);
        if (!closed) expect(dataOf(t.nb, 'ba')['text'], 'old');
        way.deleteSync();
        expectLanded(await append(t.nb, t.code));
      });

      for (final which in ['ai-entries.jsonl', aiMcpLogFileName]) {
        test('$where: $which is there but cannot be read: busy, never taken as empty', () async {
          final t = await page(closed);
          final way = Directory('${data.path}/$which')..createSync();
          expectError(await append(t.nb, t.code), AiLinkCode.busy, aiEntryLogText);
          expect(savedText(t.a), 'old');
          await userDelete(way);
          expectLanded(await append(t.nb, t.code));
        });
      }

      test('$where: the code is withdrawn while the started row waits: refused, nothing written, the try is void', () async {
        final t = await page(closed);
        expectLanded(await append(t.nb, t.code, id: 'e0', content: ' first'));
        final way = Directory('${appLog().path}.lock');
        File(way.path).deleteSync();
        way.createSync();
        final lock = _EntryLockWatch();
        final r = IOOverrides.runWithIOOverrides(() => append(t.nb, t.code), lock);
        // Past the code check, at the started row. The row is tried for
        // AiEntryLog.patience: the revocation and the release come within it.
        await lock.tried.future.timeout(const Duration(seconds: 30));
        await service.revoke(parseAiToken(t.code)!.id);
        way.deleteSync();
        expectError(await r, AiLinkCode.badCode);
        expect(savedText(t.a), 'old first');
        expect(states(), ['started', 'landed', 'started', 'void']);
      });

      test('$where: a retry while the first is still being written lands once', () async {
        final store = _SyncingStore(pages);
        final t = await page(closed, store: store);
        final held = Completer<void>();
        store.pauseBeforeWrite = () => held.future;
        var open = true;
        final first = append(t.nb, t.code, clientOpen: () => open);
        await until(() => states().contains('started'), what: 'the first write to start');
        final second = append(t.nb, t.code);
        await pumpEventQueue();
        held.complete();
        expectLanded(await first);
        open = false;
        expectDuplicate(await second);
        expect(savedText(t.a), 'old wombat');
      });

      test('$where: the first append lands when another writer\'s change is merged in', () async {
        final store = _SyncingStore(pages);
        final t = await page(closed, store: store);
        store.beforeWrite = () {
          final disk = readPage(fileOf(t.a).readAsStringSync());
          final b = disk.node('bb')! as BoxRecord;
          final next = b.withContent(
            data: RawJson.encode({'by': 'sync', 'text': 'b-sync'}),
            dataVersion: 1,
            snapshotText: 'b-sync',
            newRev: 'sync-rev',
          );
          fileOf(t.a).writeAsStringSync(writePage(disk.replaceNode(next)));
        };
        expectLanded(await append(t.nb, t.code));
        expect((savedText(t.a), savedText(t.a, 'bb')), ('old wombat', 'b-sync'));
        expectDuplicate(await append(t.nb, t.code));
        expect(copies(savedText(t.a)), 1);
      });

      test('$where: a withdrawn code is refused with no word about the entry (regression guard)', () async {
        final t = await page(closed);
        expectLanded(await append(t.nb, t.code));
        await service.revoke(parseAiToken(t.code)!.id);
        final r = await append(t.nb, t.code);
        expectError(r, AiLinkCode.badCode, AiLinkCode.badCode.defaultMessage);
      });

      test('$where: the user removes the entry: a retry is still a duplicate', () async {
        final t = await page(closed);
        expectLanded(await append(t.nb, t.code));
        if (closed) await t.nb.open(t.a);
        t.nb.current!.replaceBoxData({'ba': {'by': null, 'text': 'old'}});
        await t.nb.flush();
        if (closed) await t.nb.createPage();
        expectDuplicate(await append(t.nb, t.code));
        expect(savedText(t.a), 'old');
      });
    }

    // The publish answers nothing, and sync made a newer version of the page from
    // the one that landed before anything looked.
    for (final closed in [false, true]) {
      for (final saysTaken in [false, true]) {
        test('${closed ? 'closed' : 'open'} page: the publish landed, was replaced and then ${saysTaken ? 'said taken' : 'threw'}: '
            'unsure, one copy, and the same id again is a duplicate', () async {
          final t = await page(closed);
          final path = fileOf(t.a).path;
          final sent = loseNextPublish(
            isAt(path),
            Lost.replaced,
            saysTaken: saysTaken,
            newer: (mine) {
              final p = readPage(mine);
              final b = p.node('bb')! as BoxRecord;
              return writePage(
                p.replaceNode(b.withContent(data: RawJson.encode({'by': 'sync', 'text': 'b-sync'}), dataVersion: 1, snapshotText: 'b-sync', newRev: 'sync-rev')),
              );
            },
          );
          final first = await append(t.nb, t.code);
          expect(sent, isNotEmpty);
          if (closed) {
            expectError(first, AiLinkCode.saveFailed, aiPublicationUnsureText);
            expect(sent, hasLength(1), reason: 'never written over theirs');
          }
          keepAnswers();
          await t.nb.checkFile(path);
          await t.nb.flush();
          expect((copies(savedText(t.a)), savedText(t.a, 'bb')), (1, 'b-sync'));
          expectDuplicate(await append(t.nb, t.code));
          expect(copies(savedText(t.a)), 1);
        });
      }
    }

    // Landed without an answer, or not landed: the append is there once.
    for (final closed in [false, true]) {
      for (final (lost, saysTaken) in [(Lost.landed, false), (Lost.landed, true), (Lost.notLanded, false)]) {
        test('${closed ? 'closed' : 'open'} page: the publish ${lost.name}, ${saysTaken ? 'said taken' : 'threw'}: one copy, and the same id again is a duplicate', () async {
          final t = await page(closed);
          final path = fileOf(t.a).path;
          final sent = loseNextPublish(isAt(path), lost, saysTaken: saysTaken);
          expectLanded(await append(t.nb, t.code));
          expect(sent, hasLength(lost == Lost.landed ? 1 : 2));
          keepAnswers();
          await t.nb.flush();
          expect(copies(savedText(t.a)), 1);
          expectDuplicate(await append(t.nb, t.code));
          expect(copies(savedText(t.a)), 1);
        });
      }
    }

    test('R-4: closed page: the file cannot be read from the publication\'s final check to the reread: unsure, started, and the retry is a duplicate', () async {
      final t = await page(true);
      final path = fileOf(t.a).path;
      addTearDown(() {
        t.nb.asideFinalReadHookForTest = null;
        debugUnmarkDataless(path);
      });
      t.nb.asideFinalReadHookForTest = (_) async {
        t.nb.asideFinalReadHookForTest = null;
        debugMarkDataless(path);
      };
      final first = await append(t.nb, t.code);
      expect(t.nb.asideFinalReadHookForTest, isNull, reason: 'the file went away after the publication');
      expectError(first, AiLinkCode.saveFailed, aiPublicationUnsureText);
      expect(states(), ['started'], reason: 'the try stays started until the file tells');
      debugUnmarkDataless(path);
      expect(copies(savedText(t.a)), 1, reason: 'the publication had landed');
      expectDuplicate(await append(t.nb, t.code), revision: savedRevision(t.a));
      expect(copies(savedText(t.a)), 1);
    });

    // Verification R-3 (V-3): the publication's final check fails once (no file
    // identity) with the published page in the file; then sync puts the older
    // page back over it. An unconfirmed publication is never taken as landed,
    // so the same id tried again restores the append.
    test('V-3: closed page: an unconfirmed publication later displaced: unsure, started, and the retry restores the append', () async {
      final t = await page(true);
      final before = fileOf(t.a).readAsStringSync();
      addTearDown(() {
        t.nb.asideFinalReadHookForTest = null;
        storedReadObserver = null;
        noFileStampsForTest = false;
      });
      t.nb.asideFinalReadHookForTest = (_) async {
        t.nb.asideFinalReadHookForTest = null;
        noFileStampsForTest = true;
        storedReadObserver = (_) {
          storedReadObserver = null;
          noFileStampsForTest = false;
        };
      };
      final first = await append(t.nb, t.code);
      noFileStampsForTest = false;
      storedReadObserver = null;
      expect(t.nb.asideFinalReadHookForTest, isNull, reason: 'the final check was failed');
      expectError(first, AiLinkCode.saveFailed, aiPublicationUnsureText);
      expect(states(), ['started'], reason: 'never landed on an unconfirmed publication');
      // Sync renames the older page over the publication.
      await userMove(File('${fileOf(t.a).path}.older')..writeAsStringSync(before), fileOf(t.a).path);
      // The copy the first try left is taken in in the background, and until it
      // is, recovery holds something of the page and a retry can't be told.
      await until(
        () => pages.listSync().whereType<File>().every((f) => RegExp(r'^[0-9a-f]{16}\.canvas$').hasMatch(f.uri.pathSegments.last)),
        what: 'the kept copy to be taken in',
      );
      expectLanded(await append(t.nb, t.code));
      expect(copies(savedText(t.a)), 1, reason: 'the append is in the file again, once');
    });

    // The race of V-3, held still: the older page that sync puts back leaves a
    // conflict copy, and the retry comes while the merged copy is being kept in
    // recovery, before it has its mark. That copy counts as an edit held back
    // only when its box may hold the entry.
    for (final (holds, what) in [
      ('nothing', 'with the box as the file has it: the retry restores the append'),
      ('box', 'holding the entry: unsure, and never written twice'),
      ('version', 'recording the entry as another version: unsure, and never written twice'),
    ]) {
      test('V-3: closed page: a retry while recovery takes in a merged conflict copy $what', () async {
        final t = await page(true);
        final before = fileOf(t.a).readAsStringSync();
        final rec = t.nb.recoveryStoreForTest!;
        addTearDown(() {
          t.nb.asideFinalReadHookForTest = null;
          storedReadObserver = null;
          noFileStampsForTest = false;
          rec.hook = null;
        });
        late String published;
        t.nb.asideFinalReadHookForTest = (_) async {
          t.nb.asideFinalReadHookForTest = null;
          published = fileOf(t.a).readAsStringSync();
          noFileStampsForTest = true;
          storedReadObserver = (_) {
            storedReadObserver = null;
            noFileStampsForTest = false;
          };
        };
        final first = await append(t.nb, t.code);
        noFileStampsForTest = false;
        storedReadObserver = null;
        expectError(first, AiLinkCode.saveFailed, aiPublicationUnsureText);
        bool copyThere() => pages.listSync().any((e) => e.path.contains('-conflict-'));
        // The copy the first append left is merged and marked before the next.
        await until(() => !copyThere() && t.nb.consumedCopiesForTest.length == 1);
        final marked = t.nb.consumedCopiesForTest.keys.toSet();

        final retried = Completer<AiLinkResponse>();
        rec.hook = (point) async {
          if (point != 'verify') return;
          rec.hook = null;
          expect(
            [for (final e in rec.indexEntries) if (e.consumed != null && !marked.contains(e.gen)) e.pageId],
            [t.a],
            reason: 'the copy is in recovery',
          );
          expect(t.nb.consumedCopiesForTest.keys.toSet(), marked, reason: 'and has no mark yet');
          await userMove(File('${fileOf(t.a).path}.older')..writeAsStringSync(before), fileOf(t.a).path);
          retried.complete(append(t.nb, t.code));
          await retried.future;
        };
        final old = readPage(before);
        final copyText = switch (holds) {
          'box' => published,
          'version' => writePage(
            old.replaceNode(
              (old.node('ba')! as BoxRecord).withConflicts([
                BoxConflict.other(node: (readPage(published).node('ba')! as BoxRecord).toRaw(), at: 1),
              ]),
            ),
          ),
          _ => before,
        };
        final copy = File('${pages.path}/${t.a}-conflict-0a0b0c0d.canvas')..writeAsStringSync(copyText);
        await t.nb.checkFile(copy.path);
        expect(retried.isCompleted, isTrue, reason: 'the retry met the copy');
        final second = await retried.future;
        if (holds == 'nothing') {
          expectLanded(second);
          expect(states(), ['started', 'started', 'landed']);
          await t.nb.recheckConsumedCopiesForTest();
          expect(savedText(t.a), 'old$entry', reason: 'the append is in the file, once');
          return;
        }
        expectError(second, AiLinkCode.saveFailed, aiEntryUnsureText);
        expect(states(), ['started']);
        expect(savedText(t.a), 'old');
        // The app holds the entry, and puts it back itself.
        await t.nb.recheckConsumedCopiesForTest();
        final box = savedBox(t.a);
        expect(copies(box.data!.text) + copies(box.conflicts.map((c) => c.raw.text).join()), greaterThan(0), reason: 'not lost');
        if (holds == 'box') {
          expect(savedText(t.a), 'old$entry');
          expectDuplicate(await append(t.nb, t.code));
          expect(savedText(t.a), 'old$entry', reason: 'the append is in the file, once');
        }
      });
    }

    // The same after the merge, once the copy has its mark: it is kept until a
    // later look finds the page holds it. Written again, the entry would come
    // back beside itself as another version when the copy is merged again.
    for (final (holds, what) in [
      ('nothing', 'with the box as the file has it: the retry lands'),
      ('entry', 'holding the entry: unsure until Noted puts it back, and never written twice'),
      ('version', 'recording the entry as another version: unsure, and never written twice'),
    ]) {
      test('V-3: closed page: sync puts the older page back after a conflict copy was merged, $what', () async {
        final t = await page(true);
        final before = fileOf(t.a).readAsStringSync();
        Future<void> older() => userMove(File('${fileOf(t.a).path}.older')..writeAsStringSync(before), fileOf(t.a).path);
        // The first append is published and can't be confirmed.
        late String published;
        addTearDown(() {
          t.nb.asideFinalReadHookForTest = null;
          storedReadObserver = null;
          noFileStampsForTest = false;
        });
        t.nb.asideFinalReadHookForTest = (_) async {
          t.nb.asideFinalReadHookForTest = null;
          published = fileOf(t.a).readAsStringSync();
          noFileStampsForTest = true;
          storedReadObserver = (_) {
            storedReadObserver = null;
            noFileStampsForTest = false;
          };
        };
        expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiPublicationUnsureText);
        noFileStampsForTest = false;
        storedReadObserver = null;
        final copy = File('${pages.path}/${t.a}-conflict-0a0b0c0d.canvas');
        await until(() => !pages.listSync().any((e) => e.path.contains('-conflict-')) && t.nb.consumedCopiesForTest.length == 1);
        await t.nb.recheckConsumedCopiesForTest();
        expect(t.nb.consumedCopiesForTest, isEmpty, reason: 'only the next copy is kept');

        final old = readPage(before);
        copy.writeAsStringSync(switch (holds) {
          'entry' => published,
          'version' => writePage(
            old.replaceNode(
              (old.node('ba')! as BoxRecord).withConflicts([
                BoxConflict.other(node: (readPage(published).node('ba')! as BoxRecord).toRaw(), at: 1),
              ]),
            ),
          ),
          _ => before,
        });
        await t.nb.checkFile(copy.path);
        expect(copy.existsSync(), isFalse);
        expect(t.nb.consumedCopiesForTest, hasLength(1), reason: 'merged and marked');
        await older();

        final second = await append(t.nb, t.code);
        if (holds == 'nothing') {
          expectLanded(second);
          expect(states(), ['started', 'started', 'landed']);
        } else {
          for (final r in [second, await append(t.nb, t.code)]) {
            expectError(r, AiLinkCode.saveFailed, aiEntryUnsureText);
          }
          expect(states(), ['started']);
          expect(savedText(t.a), 'old', reason: 'nothing was written');
        }
        // The look at the copy: Noted puts back what the page lacks of it.
        await t.nb.recheckConsumedCopiesForTest();
        final box = savedBox(t.a);
        if (holds == 'version') {
          expect(savedText(t.a), 'old');
          expect(box.conflicts, hasLength(1), reason: 'the version the copy recorded');
          return;
        }
        expect(savedText(t.a), 'old$entry', reason: 'the append is in the file, once');
        if (holds == 'nothing') {
          expect(box.conflicts, isEmpty, reason: 'and no other version beside it');
          return;
        }
        expectDuplicate(await append(t.nb, t.code));
        await t.nb.recheckConsumedCopiesForTest();
        expect(t.nb.consumedCopiesForTest, isEmpty, reason: 'the page holds the copy: it is retired');
        expect(savedText(t.a), 'old$entry');
      });
    }

    // Verification R-4 (V-4): the original bytes are back when the publication
    // is checked, and the published candidate returns at the next reread,
    // unreadable for now. No second round after an unconfirmed publication:
    // the try stays started and is never voided.
    test('V-4: closed page: the original back at the check, the candidate back unreadable at the next reread: unsure, started, never voided', () async {
      final t = await page(true);
      final path = fileOf(t.a).path;
      final original = fileOf(t.a).readAsStringSync();
      addTearDown(() {
        t.nb.asideFinalReadHookForTest = null;
        t.nb.syncHook = null;
        debugUnmarkDataless(path);
      });
      String? candidate;
      t.nb.asideFinalReadHookForTest = (_) async {
        t.nb.asideFinalReadHookForTest = null;
        candidate = fileOf(t.a).readAsStringSync();
        fileOf(t.a).writeAsStringSync(original);
        t.nb.syncHook = (point, p) async {
          if (point != 'closed-reread') return;
          t.nb.syncHook = null;
          fileOf(t.a).writeAsStringSync(candidate!);
          debugMarkDataless(path);
        };
      };
      final first = await append(t.nb, t.code);
      expect(candidate, isNotNull, reason: 'the publication was checked');
      expectError(first, AiLinkCode.saveFailed, aiPublicationUnsureText);
      expect(states(), ['started'], reason: 'never voided while the outcome is unknown');
      // No second round ran; sync brings the candidate back before the retry.
      t.nb.syncHook = null;
      debugUnmarkDataless(path);
      fileOf(t.a).writeAsStringSync(candidate!);
      expectDuplicate(await append(t.nb, t.code), revision: savedRevision(t.a));
      expect(copies(savedText(t.a)), 1, reason: 'the candidate held the entry: never appended twice');
    });

    test('a bad id, and an id with a replace, are refused', () async {
      final t = await page(false);
      for (final id in ['', 'a b', 'a' * 65]) {
        expectError(await append(t.nb, t.code, id: id), AiLinkCode.badRequest, aiEntryIdText);
      }
      expectError(await t.nb.handleAiLink(appendReq(t.code, mode: 'replace')), AiLinkCode.badRequest, aiEntryAppendOnlyText);
      expect(savedText(t.a), 'old');
    });

    test('an ask-first box asks once for an entry that is retried', () async {
      final t = await page(false);
      await service.setAskBeforeWrite('ba', true);
      final question = Completer<bool>();
      answer = (r) => r.perWrite ? question.future : Future.value(true);
      var open = true;
      final first = append(t.nb, t.code, clientOpen: () => open);
      await until(() => asked.any((a) => a.perWrite), what: 'the question');
      expectError(await append(t.nb, t.code), AiLinkCode.busy);
      question.complete(true);
      expectLanded(await first);
      open = false;
      expectDuplicate(await append(t.nb, t.code));
      expect(asked.where((a) => a.perWrite), hasLength(1));
      expect(savedText(t.a), 'old wombat');
    });

    test('open page: the box on screen was ahead of the file when the app stopped: either revision counts as before', () async {
      final t = await page(false);
      earlier(t.code, 'started', before: 'cccccccccccccccc', saved: savedRevision(t.a), after: 'aaaaaaaaaaaaaaaa');
      expectLanded(await append(t.nb, t.code));
    });

    test('open page: a save that fails keeps the entry, and a retry gets the same answer, also in save trouble; one copy lands', () async {
      final store = FailStore(pages);
      final nb = make(store: store, recovery: recDir());
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(box('ba', text: 'old'));
      await nb.flush();
      final code = await issue('ba');
      store.failWith = accessDenied();
      expectError(await append(nb, code), AiLinkCode.saveFailed, aiKeptText);
      expect(states(), ['started', 'kept']);
      expect(nb.trouble.isTrouble, isTrue);
      expectError(await append(nb, code), AiLinkCode.saveFailed, aiKeptText);
      expect(copies(dataOf(nb, 'ba')['text']! as String), 1);
      store.failWith = null;
      // After a restart the recovery copy lands, and the id is still known.
      final again = await restart(nb);
      await again.open(a);
      expectError(await append(again, code), AiLinkCode.saveFailed, aiKeptText);
      await until(() => copies(savedNow(a) ?? '') == 1, what: 'the kept entry to land');
      expectError(await append(again, code), AiLinkCode.saveFailed, aiKeptText);
      expect(copies(savedText(a)), 1);
    });

    for (final noticed in [true, false]) {
      test('open page: an earlier try that a sync delivers while the started row waits is a duplicate (${noticed ? 'on screen' : 'not yet on screen'})', () async {
        final store = _SyncingStore(pages);
        final t = await page(false, store: store);
        final disk = readPage(fileOf(t.a).readAsStringSync());
        final synced = disk.replaceNode(
          (disk.node('ba')! as BoxRecord).withContent(
            data: RawJson.encode({'by': null, 'text': 'old wombat'}),
            dataVersion: 1,
            snapshotText: 'old wombat',
            newRev: 'sync-rev',
          ),
        );
        final landed = boxContentRevision((synced.node('ba')! as BoxRecord).data!.decode());
        earlier(t.code, 'started', before: savedRevision(t.a), after: landed);
        final way = Directory('${appLog().path}.lock')..createSync(); // the started row waits
        final looked = Completer<void>();
        store.onRead = () {
          if (!looked.isCompleted) looked.complete();
        };
        final r = append(t.nb, t.code);
        await looked.future;
        fileOf(t.a).writeAsStringSync(writePage(synced));
        if (noticed) {
          await t.nb.checkFile(fileOf(t.a).path);
          expect(dataOf(t.nb, 'ba')['text'], 'old wombat');
        }
        way.deleteSync();
        expectDuplicate(await r, revision: landed);
        await t.nb.flush();
        expect(copies(savedText(t.a)), 1);
        expect(copies(dataOf(t.nb, 'ba')['text'] as String), noticed ? 1 : 0);
      });
    }

    for (final withId in [true, false]) {
      test('closed page: an append ${withId ? 'with' : 'without'} an entry_id that merges with a synced addition answers with its own revision, so a replace that names it is stale', () async {
        _Codec.joins = true;
        addTearDown(() => _Codec.joins = false);
        final store = _SyncingStore(pages);
        final t = await page(true, store: store);
        store.beforeWrite = () {
          final disk = readPage(fileOf(t.a).readAsStringSync());
          final synced = (disk.node('ba')! as BoxRecord).withContent(
            data: RawJson.encode({'by': null, 'text': 'old synced'}),
            dataVersion: 1,
            snapshotText: 'old synced',
            newRev: 'sync-rev',
          );
          fileOf(t.a).writeAsStringSync(writePage(disk.replaceNode(synced)));
        };
        final first = await append(t.nb, t.code, id: withId ? 'e1' : null);
        expectLanded(first);
        expect(savedText(t.a), 'old wombat synced', reason: 'both additions are kept');
        final revision = (first as AiLinkWritten).revision!;
        expect(revision, isNot(savedRevision(t.a)), reason: 'this AI never read the synced text');
        if (withId) expectDuplicate(await append(t.nb, t.code), revision: revision);

        final r = await t.nb.handleAiLink(
          AiLinkRequest.parse(jsonEncode({
            'noted': 'ai-link/3', 'op': 'write_box', 'code': t.code, 'session': 's1', 'app': 'Claude Code', 'box': 'ba',
            'mode': 'replace', 'content': 'gone', 'expect_revision': revision,
          }))!,
        );
        expect((r as AiLinkError).wireCode, 'stale');
        expect(savedText(t.a), 'old wombat synced');
      });
    }

    for (final withId in [true, false]) {
      test('open page: an append ${withId ? 'with' : 'without'} an entry_id whose file is replaced by a sync right after its save answers with its own revision', () async {
        final store = _SyncingStore(pages);
        final t = await page(false, store: store);
        late String own;
        store.afterWrite = () async {
          own = savedRevision(t.a);
          final disk = readPage(fileOf(t.a).readAsStringSync());
          final synced = (disk.node('ba')! as BoxRecord).withContent(
            data: RawJson.encode({'by': 'sync', 'text': 'from another device'}),
            dataVersion: 1,
            snapshotText: 'from another device',
            newRev: 'sync-rev',
          );
          fileOf(t.a).writeAsStringSync(writePage(disk.replaceNode(synced)));
        };
        final first = await append(t.nb, t.code, id: withId ? 'e1' : null);
        expectLanded(first);
        expect((first as AiLinkWritten).revision, own, reason: 'not the revision of text this AI never read');
        if (withId) expectDuplicate(await append(t.nb, t.code), revision: own);
      });
    }

    for (final withId in [true, false]) {
      test('open page: an append ${withId ? 'with' : 'without'} an entry_id whose save hangs while the page is left is kept, not landed', () async {
        final store = _SyncingStore(pages);
        final t = await page(false, store: store, leaveLimit: const Duration(milliseconds: 200));
        final other = await t.nb.createPage();
        await t.nb.open(t.a);
        await t.nb.flush();
        final held = Completer<void>();
        final writing = Completer<void>();
        store.pauseBeforeWrite = () {
          if (!writing.isCompleted) writing.complete();
          return held.future;
        };
        final first = append(t.nb, t.code, id: withId ? 'e1' : null);
        await writing.future.timeout(const Duration(seconds: 20));
        await t.nb.open(other).timeout(const Duration(seconds: 20));
        // Judged while the save still hangs: the file doesn't hold the entry.
        expectError(await first.timeout(const Duration(seconds: 20)), AiLinkCode.saveFailed, aiKeptText);
        expect(savedText(t.a), 'old');
        if (withId) {
          expect(states(), ['started', 'kept']);
          expectError(await append(t.nb, t.code).timeout(const Duration(seconds: 20)), AiLinkCode.saveFailed, aiKeptText);
        }
        held.complete();
        await until(() => savedNow(t.a) == 'old wombat', what: 'the hung save to land');
        await t.nb.flush();
        expect(copies(savedText(t.a)), 1);
      });
    }

    test('closed page: its folder goes away under the write: kept, the retry answers the same, and after the replay there is one copy', () async {
      final store = _SyncingStore(pages);
      final t = await page(true, store: store);
      final bytes = fileOf(t.a).readAsBytesSync();
      store.vanishOnLoad = store.loads + 5;
      expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiKeptText);
      expect(states(), ['started', 'kept']);
      expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiKeptText);
      pages.createSync(recursive: true);
      fileOf(t.a).writeAsBytesSync(bytes);
      await t.nb.checkFolders();
      await t.nb.recoverNowForTest();
      await until(() => savedNow(t.a) == 'old wombat', what: 'the kept entry to land');
      expect(savedText(t.a), 'old wombat');
      expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiKeptText);
      expect(savedText(t.a), 'old wombat');
    });

    test('closed page: an unfinished try while recovery holds something for the page: it cannot be told', () async {
      final store = _SyncingStore(pages);
      final t = await page(true, store: store);
      final bytes = fileOf(t.a).readAsBytesSync();
      final before = savedRevision(t.a);
      store.vanishOnLoad = store.loads + 5;
      expectError(await append(t.nb, t.code, id: 'e0', content: ' kept'), AiLinkCode.saveFailed, aiKeptText);
      earlier(t.code, 'started', before: before, after: 'aaaaaaaaaaaaaaaa', byServer: true);
      // The folder is back, and nothing was replayed yet.
      pages.createSync(recursive: true);
      fileOf(t.a).writeAsBytesSync(bytes);
      expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiEntryUnsureText);
      expect(copies(savedText(t.a)), 0);
    });

    test('closed page: an unfinished try while recovery holds an entry with a damaged AI marker: it cannot be told (area R-6)', () async {
      final store = _SyncingStore(pages);
      final t = await page(true, store: store);
      final bytes = fileOf(t.a).readAsBytesSync();
      final before = savedRevision(t.a);
      store.vanishOnLoad = store.loads + 5;
      expectError(await append(t.nb, t.code, id: 'e0', content: ' kept'), AiLinkCode.saveFailed, aiKeptText);
      final kept = recDir().listSync().whereType<File>().singleWhere((f) => f.path.endsWith('.entry'));
      final json = jsonDecode(kept.readAsStringSync()) as Map<String, dynamic>;
      (json['ai'] as Map).remove('box');
      kept.writeAsStringSync(jsonEncode(json));
      earlier(t.code, 'started', before: before, after: 'aaaaaaaaaaaaaaaa', byServer: true);
      pages.createSync(recursive: true);
      fileOf(t.a).writeAsBytesSync(bytes);
      await t.nb.checkFolders();
      await t.nb.recoverNowForTest();

      expectError(await append(t.nb, t.code), AiLinkCode.saveFailed, aiEntryUnsureText);
      expect(fileOf(t.a).readAsBytesSync(), bytes, reason: 'neither the held write nor the retry landed');
    });

    test('a code in the box\'s settings whose page\'s folder is gone: refused as today, nothing written', () async {
      final nb = make(recovery: recDir());
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(
        BoxRecord.create(
          id: 'ba',
          typeId: aiBoxTypeId,
          dataVersion: 1,
          bounds: const Bounds(40, 40, 200, 80),
          data: RawJson.encode({
            'document': {
              'type': 'page',
              'children': [
                {
                  'type': 'paragraph',
                  'data': {
                    'delta': [
                      {'insert': 'old'},
                    ],
                  },
                },
              ],
            },
          }),
          snapshotText: 'old',
          rev: 'r-ba',
        ),
      );
      await nb.flush();
      final code = await service.connect('ba', role: AiCodeRole.writer, label: 'Work chat');
      await nb.flush();
      await nb.createPage();
      expectLanded(await append(nb, code));
      final log = appLog().readAsStringSync();
      final gone = Directory('${root.path}/elsewhere');
      await userMove(pages, gone.path);
      await nb.checkFolders();
      final r = await append(nb, code);
      expect(r, isA<AiLinkError>());
      expect((r as AiLinkError).code, isNot(AiLinkCode.saveFailed));
      expect(appLog().readAsStringSync(), log);
      await userMove(gone, pages.path);
      expect(entry.allMatches(savedBox(a).snapshotText), hasLength(1));
    });

    test('no content is in the log, and an append without an id leaves none', () async {
      final t = await page(false);
      expect((await append(t.nb, t.code, id: null)).ok, isTrue);
      expect(appLog().existsSync(), isFalse);
      expectLanded(await append(t.nb, t.code));
      expect(appLog().readAsStringSync(), isNot(contains('wombat')));
      expect({for (final r in rows()) ...r.keys}, {
        't', 'code', 'box', 'entry', 'content', 'attempt', 'state', 'before', 'saved', 'after', 'page', //
      });
    });

    test('old rows are dropped at the start, and a torn last line neither hides a row nor joins the next', () async {
      final t = await page(false);
      earlier(t.code, 'landed', ago: const Duration(hours: 25));
      earlier(t.code, 'landed', after: 'aaaaaaaaaaaaaaaa');
      appLog().writeAsStringSync('{"t":"2026', mode: FileMode.append);
      expectDuplicate(await append(t.nb, t.code));
      expectLanded(await append(t.nb, t.code, id: 'e2', content: ' two'));
      expect(appLog().readAsLinesSync()[2], '{"t":"2026');
      service.entries.trim();
      expect(states(), ['landed', 'started', 'landed']);
      expectDuplicate(await append(await restart(t.nb), t.code), revision: 'aaaaaaaaaaaaaaaa');
    });

    test('a trim keeps a row as it was written, with keys this version does not know', () async {
      final t = await page(false);
      earlier(t.code, 'landed', ago: const Duration(hours: 25));
      earlier(t.code, 'landed', after: 'aaaaaaaaaaaaaaaa', page: t.a);
      final line = jsonEncode({...rows().last, 'later': {'k': 1}});
      appLog().writeAsStringSync('${appLog().readAsLinesSync().first}\n$line\n');
      service.entries.trim();
      expect(appLog().readAsLinesSync(), [line]);
    });

    test('the trim of the server\'s log keeps every entry row of the last 24 hours, and the activity does not list them', () async {
      final t = await page(false);
      earlier(t.code, 'landed', byServer: true, ago: const Duration(hours: 25));
      earlier(t.code, 'landed', byServer: true, after: 'aaaaaaaaaaaaaaaa');
      final id = parseAiToken(t.code)!.id;
      for (var i = 0; i < 10; i++) {
        service.mcpLog.writeAsStringSync(
          '${AiMcpLogEntry(time: DateTime.now(), code: id, target: const AiCodeTarget.box('ba'), op: 'read_box', result: 'ok').encode()}\n',
          mode: FileMode.append,
        );
      }
      expect(service.trimMcpLog(keep: 5), isTrue);
      expect([for (final e in service.mcpLogEntries()) e.op], ['write_entry', for (var i = 0; i < 5; i++) 'read_box']);
      expect(service.trimMcpLog(keep: 5), isFalse, reason: 'nothing left to drop');
      expect([for (final e in service.activityFor(AiCodeTargetKind.box, 'ba')) e.op], isNot(contains('write_entry')));
      expectDuplicate(await append(t.nb, t.code), revision: 'aaaaaaaaaaaaaaaa');
    });
  });

  group('a box marked encrypted takes no AI write and keeps its codes (R-2 of 2026-12-29)', () {
    BoxRecord aiRecord(String id) => BoxRecord.create(
      id: id,
      typeId: aiBoxTypeId,
      dataVersion: 1,
      bounds: const Bounds(40, 40, 200, 80),
      data: RawJson.trusted('{"document":{"type":"page","children":[{"type":"paragraph","data":{"delta":[{"insert":"old"}]}}]}}'),
      snapshotText: 'old',
      rev: 'r-$id',
    );

    // The real AI codec with what it decoded, in place of the plain one.
    late _SpyCodec spy;
    setUp(() {
      spy = _SpyCodec();
      modules = ModuleRegistry()
        ..register(const NoteModule(), alwaysOn: true, isDefault: true)
        ..register(_SpyAiModule(spy))
        ..register(const _Module(_Codec('test.ai')));
    });

    String onDisk(String page, String id) =>
        (readPage(File('${pages.path}/$page.canvas').readAsStringSync()).node(id)! as BoxRecord).toRaw().text;

    Future<void> mark(Notebook nb, String id, String key) async {
      final c = nb.current!;
      c.applyExternal(c.page.replaceNode(marked(c.page.node(id)! as BoxRecord, key)));
      await nb.flush();
      expect(isEncryptedBox((readPage(File('${pages.path}/${nb.currentId}.canvas').readAsStringSync()).node(id)! as BoxRecord)), isTrue);
    }

    AiLinkAccess read(String code) => AiLinkAccess(code: code, session: 's1', app: 'Claude Code', action: AiLinkAction.readBox, target: 'ba');

    // What a sync leaves: box `ba` on the open page as it is, with a version from
    // another device in its conflicts: its text is "theirs", it is marked with
    // [key] unless that is null, and it [revokes] a code or none.
    Future<void> syncOther(Notebook nb, {String? key, String? revokes}) async {
      final c = nb.current!;
      final mine = c.page.node('ba')! as BoxRecord;
      final data = jsonDecode(mine.data!.text.replaceFirst('"insert":"old"', '"insert":"theirs"')) as Map<String, dynamic>;
      if (revokes != null) {
        final settings = data.putIfAbsent('settings', () => <String, dynamic>{'v': boxSettingsVersion}) as Map<String, dynamic>;
        (settings.putIfAbsent('access', () => <String, dynamic>{}) as Map<String, dynamic>)['revoked'] = [revokes];
        expect(BoxSettings.read(settings)!.access!.revoked, [revokes], reason: 'settings this build reads');
      }
      final theirs = mine.withContent(data: RawJson.encode(data), dataVersion: 1, snapshotText: 'old', newRev: 'theirs');
      c.applyExternal(
        c.page.replaceNode(mine.withConflict(BoxConflict.other(node: (key == null ? theirs : marked(theirs, key)).toRaw(), at: 5))),
      );
      await nb.flush();
    }

    // An AI box on a page, open or [shut], a Writer code for it and the other
    // version [syncOther] leaves.
    Future<({Notebook nb, String a, String code})> withOther({
      required bool older,
      required bool shut,
      String? key,
      bool revokes = false,
    }) async {
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(aiRecord('ba'));
      await nb.flush();
      final code = older
          ? await service.issue(const AiCodeTarget.box('ba'), role: AiCodeRole.writer, label: 'Older')
          : await service.connect('ba', role: AiCodeRole.writer, label: 'Work chat');
      expect((await nb.handleAiLink(read(code))).ok, isTrue, reason: 'live before the sync');
      await syncOther(nb, key: key, revokes: revokes ? parseAiToken(code)!.id : null);
      if (shut) await nb.createPage();
      return (nb: nb, a: a, code: code);
    }

    for (final key in ['encrypted', 'cipher']) {
      for (final shut in [false, true]) {
        final where = '"$key", ${shut ? 'closed' : 'open'} page';

        for (final older in [false, true]) {
          final kind = older ? 'a code in the local store' : 'a code in the box\'s settings';

          for (final revokes in [true, false]) {
            final what = revokes ? 'a revocation held in a marked conflict version stands' : 'a marked conflict version alone stops a code';
            test('$what: $kind neither reads nor writes ($where)', () async {
              final (:nb, :a, :code) = await withOther(older: older, shut: shut, key: key, revokes: revokes);
              final before = onDisk(a, 'ba');
              spy.decoded.clear();

              final refused = older ? AiLinkCode.notWritable : AiLinkCode.badCode;
              expect(await codeOf(nb, read(code)), refused);
              expect((await nb.handleAiLink(req('ba', code, mode: AiLinkMode.append))).ok, isFalse);
              await nb.flush();
              expect(onDisk(a, 'ba'), before);
              expect(spy.decoded.where((d) => d.contains('theirs')), isEmpty, reason: 'the marked version is not decoded');
            });
          }
        }

        test('a code in the box\'s settings is not read ($where)', () async {
          final nb = make();
          await nb.load();
          final a = nb.currentId!;
          nb.current!.insertBox(aiRecord('ba'));
          await nb.flush();
          final code = await service.connect('ba', role: AiCodeRole.writer, label: 'Work chat');
          await service.setWriterPermission('ba', AiWriterPermission.full);
          spy.decoded.clear();
          expect((await nb.handleAiLink(read(code))).ok, isTrue);
          expect(spy.decoded, isNotEmpty, reason: 'an unmarked box is decoded, and counted');
          await mark(nb, 'ba', key);
          if (shut) await nb.createPage();
          final before = onDisk(a, 'ba');
          spy.decoded.clear();

          // As the closed server answers: it reads no code from such a box.
          expect(await codeOf(nb, req('ba', code, mode: AiLinkMode.append)), AiLinkCode.badCode);
          expect(await codeOf(nb, read(code)), AiLinkCode.badCode);
          await nb.flush();
          expect(onDisk(a, 'ba'), before);
          expect(spy.decoded, isEmpty);
        });

        for (final type in ['test.ai', aiBoxTypeId]) {
          test('a code in the local store writes nothing and the box is never decoded ($type, $where)', () async {
            final nb = make();
            await nb.load();
            final a = nb.currentId!;
            nb.current!.insertBox(type == aiBoxTypeId ? aiRecord('ba') : box('ba', text: 'old'));
            await nb.flush();
            int decodes() => type == aiBoxTypeId ? spy.decoded.length : _Codec.decodes;
            // Not [issue]: a marked box takes no permission change.
            final code = await service.issue(const AiCodeTarget.box('ba'), role: AiCodeRole.writer, label: 'Work chat');
            final first = decodes();
            expect((await nb.handleAiLink(req('ba', code, mode: AiLinkMode.append))).ok, isTrue);
            expect(decodes(), greaterThan(first), reason: 'an unmarked box is decoded, and counted');
            await mark(nb, 'ba', key);
            if (shut) await nb.createPage();
            final before = onDisk(a, 'ba');
            final then = decodes();

            expect(await codeOf(nb, req('ba', code, mode: AiLinkMode.append)), AiLinkCode.notWritable);
            await nb.flush();
            expect(onDisk(a, 'ba'), before);
            expect(decodes(), then);
          });
        }
      }
    }

    for (final older in [false, true]) {
      for (final shut in [false, true]) {
        final where = '${older ? 'a code in the local store' : 'a code in the box\'s settings'}, ${shut ? 'closed' : 'open'} page';

        test('an unmarked conflict version is decoded and counts: its revocation ends the code, none leaves it ($where)', () async {
          for (final revokes in [false, true]) {
            final t = await withOther(older: older, shut: shut, revokes: revokes);
            spy.decoded.clear();
            expect((await t.nb.handleAiLink(read(t.code))).ok, !revokes, reason: 'revokes: $revokes');
            expect(spy.decoded.where((d) => d.contains('theirs')), isNotEmpty);
            await settleNotebooks(notebooks: [t.nb]);
          }
        });
      }
    }

    // What another device's sync leaves in the file of page [a]: a newer
    // version of box `ba`, marked with [key]; its data is sealed, or with
    // [dataKept] as it was, or with [readable] other text that still reads. With
    // [markOnly] the version there gains the mark and nothing else.
    void markOnDisk(String a, String key, {bool dataKept = false, bool readable = false, bool markOnly = false}) {
      final file = File('${pages.path}/$a.canvas');
      final page = readPage(file.readAsStringSync());
      final box = page.node('ba')! as BoxRecord;
      var data = dataKept ? box.data! : RawJson.trusted('{"sealed":"x1"}');
      if (readable) data = RawJson.trusted(box.data!.text.replaceFirst('"insert":"old"', '"insert":"theirs"'));
      final theirs = markOnly ? box : box.withContent(data: data, dataVersion: 1, snapshotText: 'old', newRev: 'theirs');
      file.writeAsStringSync(writePage(page.replaceNode(marked(theirs, key))));
    }

    // A notebook with box `ba` on page `a`, and a Writer code for it: in the
    // box's settings, or an [older] one in the local store.
    Future<({Notebook nb, String a, String code, _SyncingStore store})> writer({required bool older}) async {
      final store = _SyncingStore(pages);
      final nb = make(store: store, recovery: Directory('${root.path}/rec-marked')..createSync());
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(aiRecord('ba'));
      await nb.flush();
      final String code;
      if (older) {
        code = await issue('ba');
        // The box's settings govern [issue]'s permission; an older code goes by the store's.
        service.store.setWriterPermission('ba', AiWriterPermission.full);
      } else {
        code = await service.connect('ba', role: AiCodeRole.writer, label: 'Work chat');
        await service.setWriterPermission('ba', AiWriterPermission.full);
      }
      return (nb: nb, a: a, code: code, store: store);
    }

    AiLinkWriteBox write(String code, AiLinkMode mode, {String? expect, String? entry}) => AiLinkWriteBox(
      code: code,
      session: 's1',
      app: 'Claude Code',
      box: 'ba',
      mode: mode,
      content: 'new',
      expectRevision: expect,
      entryId: entry,
    );

    String revisionOf(String a) =>
        boxContentRevision((readPage(File('${pages.path}/$a.canvas').readAsStringSync()).node('ba')! as BoxRecord).data!.decode());

    for (final key in ['encrypted', 'cipher']) {
      for (final older in [false, true]) {
        for (final shut in [false, true]) {
          final where =
              '${older ? 'a code in the local store' : 'a code in the box\'s settings'}, "$key", ${shut ? 'closed' : 'open'} page';
          final refused = older ? AiLinkCode.notWritable : AiLinkCode.badCode;

          for (final named in [false, true]) {
            test('a replace${named ? ' naming the revision' : ''} is refused ($where)', () async {
              final t = await writer(older: older);
              final revision = revisionOf(t.a);
              await mark(t.nb, 'ba', key);
              if (shut) await t.nb.createPage();
              final before = onDisk(t.a, 'ba');

              final r = write(t.code, AiLinkMode.replace, expect: named ? revision : null);
              expect(await codeOf(t.nb, r), refused);
              await t.nb.flush();
              expect(onDisk(t.a, 'ba'), before);
            });
          }

          test('a mark that syncs in while the user is asked stops the write ($where)', () async {
            final t = await writer(older: older);
            await service.setAskBeforeWrite('ba', true);
            await t.nb.flush();
            if (shut) await t.nb.createPage();
            String? synced;
            answer = (_) async {
              if (synced == null) {
                markOnDisk(t.a, key, readable: true);
                synced = onDisk(t.a, 'ba');
                if (!shut) await t.nb.checkFile('${pages.path}/${t.a}.canvas');
              }
              return true;
            };

            final r = await t.nb.handleAiLink(write(t.code, AiLinkMode.replace));
            expect(synced, isNotNull, reason: 'the user was asked');
            expect((r as AiLinkError).code, isIn([AiLinkCode.badCode, AiLinkCode.notWritable]));
            await t.nb.flush();
            expect(onDisk(t.a, 'ba'), synced);
          });

          test('the code works again once the mark is gone ($where)', () async {
            final t = await writer(older: older);
            final c = t.nb.current!;
            final unmarked = c.page.node('ba')! as BoxRecord;
            await mark(t.nb, 'ba', key);
            final before = onDisk(t.a, 'ba');
            if (shut) await t.nb.createPage();
            expect(await codeOf(t.nb, write(t.code, AiLinkMode.replace)), refused);
            await t.nb.flush();
            expect(onDisk(t.a, 'ba'), before);

            if (shut) await t.nb.open(t.a);
            t.nb.current!.applyExternal(t.nb.current!.page.replaceNode(unmarked));
            await t.nb.flush();
            if (shut) await t.nb.createPage();
            expect((await t.nb.handleAiLink(write(t.code, AiLinkMode.replace))).ok, isTrue);
            await t.nb.flush();
            expect(onDisk(t.a, 'ba'), isNot(before));
            expect(onDisk(t.a, 'ba'), contains('new'));
          });

          for (final (name, mode, named, entry) in [
            ('an append', AiLinkMode.append, false, null),
            ('an append with an entry id', AiLinkMode.append, false, 'e1'),
            ('a replace', AiLinkMode.replace, false, null),
            ('a replace naming the revision', AiLinkMode.replace, true, null),
          ]) {
            // A closed page is judged on the file about to be replaced, so the
            // mark alone stops it. An open page takes a synced file in by the
            // merge, which keeps a version that differs in content or mark, and
            // never merges a marked one's text.
            for (final how in ['', ', its data unchanged', ', nothing else changed', ', its text changed too']) {
              test('a mark that lands during $name is not written over$how ($where)', () async {
                final t = await writer(older: older);
                if (shut) await t.nb.createPage();
                final revision = named ? revisionOf(t.a) : null;
                BoxRecord? synced;
                // Right before the compare-and-swap replace of the file.
                t.store.beforeWrite = () {
                  markOnDisk(
                    t.a,
                    key,
                    dataKept: how == ', its data unchanged',
                    markOnly: how == ', nothing else changed',
                    readable: how == ', its text changed too',
                  );
                  spy.decoded.clear();
                  synced = readPage(File('${pages.path}/${t.a}.canvas').readAsStringSync()).node('ba')! as BoxRecord;
                };

                final r = await t.nb.handleAiLink(write(t.code, mode, expect: revision, entry: entry));
                await t.nb.flush();
                await settleNotebooks(notebooks: [t.nb]);
                expect(synced, isNotNull, reason: 'the mark landed');
                final now = readPage(File('${pages.path}/${t.a}.canvas').readAsStringSync()).node('ba')! as BoxRecord;
                if (shut) {
                  expect(r.ok, isFalse);
                  expect(now.toRaw().text, synced!.toRaw().text);
                } else {
                  final kept = [now.toRaw(), for (final c in now.conflictsAtEveryDepth) ?c.node];
                  expect(kept.map((n) => n.text), contains(synced!.toRaw().text));
                }
                expect(spy.decoded.where((d) => d.contains('theirs')), isEmpty, reason: 'the marked version is not decoded');
                // And the code is done with the box.
                expect((await t.nb.handleAiLink(write(t.code, AiLinkMode.append))).ok, isFalse);
              });
            }
          }
        }
      }
    }
    for (final key in ['encrypted', 'cipher']) {
      for (final older in [false, true]) {
        final where = '${older ? 'a code in the local store' : 'a code in the box\'s settings'}, "$key"';

        test('a kept write is not replayed onto a box marked meanwhile ($where)', () async {
          final t = await writer(older: older);
          await t.nb.createPage(); // a is closed now
          final file = File('${pages.path}/${t.a}.canvas');
          final bytes = file.readAsBytesSync();
          // The folder vanishes under the write: it is kept in recovery.
          t.store.beforeWrite = () => pages.deleteSync(recursive: true);
          expect(await codeOf(t.nb, write(t.code, AiLinkMode.replace)), AiLinkCode.saveFailed);
          pages.createSync(recursive: true);
          file.writeAsBytesSync(bytes);
          markOnDisk(t.a, key, dataKept: true);
          final synced = file.readAsBytesSync();

          await t.nb.checkFolders();
          await t.nb.recoverNowForTest();
          await until(() => !t.nb.isBusy(t.a), what: 'the replay to end');

          expect(file.readAsBytesSync(), synced);
          expect(t.nb.heldAiWrites, hasLength(1));
        });
      }
    }

    for (final key in ['encrypted', 'cipher']) {
      for (final shut in [false, true]) {
        final where = '"$key", ${shut ? 'closed' : 'open'} page';

        test('a code that moved into the box is not revoked on this device alone while its settings can\'t be read ($where)', () async {
          service.dispose();
          service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
          final nb = make();
          await nb.load();
          final a = nb.currentId!;
          nb.current!.insertBox(aiRecord('ba'));
          await nb.flush();
          // An older build's code, moved into the box when its page opens.
          final token = await service.issue(AiCodeTarget.box('ba', page: a), role: AiCodeRole.writer, label: 'Older');
          final id = parseAiToken(token)!.id;
          expect((await service.aliasOffer(token)!.save('Mine', null)).ok, isTrue);
          await nb.createPage();
          await nb.open(a);
          await until(() => isMovedToDocument(service.store.codes().single));
          await settleNotebooks(notebooks: [nb]);
          final unmarked = nb.current!.page.node('ba')! as BoxRecord;
          await mark(nb, 'ba', key);
          if (shut) await nb.createPage();
          final before = onDisk(a, 'ba');
          final row = File('${data.path}/ai-access.json').readAsStringSync();

          await expectLater(
            service.revoke(id),
            throwsA(isA<AiAccessException>().having((e) => e.message, 'message', contains('nothing was changed'))),
          );
          expect(File('${data.path}/ai-access.json').readAsStringSync(), row);
          expect(service.aliases!.read().named('Mine')?.codeId, id);
          await nb.flush();
          expect(onDisk(a, 'ba'), before);

          // Once the mark is gone it is revoked in the document.
          if (shut) await nb.open(a);
          nb.current!.applyExternal(nb.current!.page.replaceNode(unmarked));
          await nb.flush();
          await service.revoke(id);
          expect(BoxSettings.read(nb.aiOpenBoxSettings('ba')!.settings)!.access!.revoked, contains(id));
          expect(service.aliases!.read().named('Mine'), isNull);
        });
      }
    }

    test('its codes are not revoked, moved into it or issued again', () async {
      service.dispose();
      service = AiAccessService(dataFolder: data, aliasFolder: aliasFolderOf(data));
      final nb = make();
      await nb.load();
      final a = nb.currentId!;
      nb.current!.insertBox(aiRecord('ba'));
      await nb.flush();
      final token = await service.connect('ba', role: AiCodeRole.writer, label: 'Work chat');
      final id = parseAiToken(token)!.id;
      expect((await service.aliasOffer(token)!.save('Mine', null)).ok, isTrue);
      await mark(nb, 'ba', 'encrypted');
      // An older build's Writer code, still in the local store.
      final legacy = parseAiToken(await service.issue(const AiCodeTarget.box('ba'), role: AiCodeRole.writer, label: 'Older'))!.id;
      final before = onDisk(a, 'ba');
      // Opening the page again is when local codes move into their boxes.
      await nb.createPage();
      await nb.open(a);
      await settleNotebooks(notebooks: [nb]);
      expect(onDisk(a, 'ba'), before);
      final ids = [for (final c in service.store.codes()) c.id];

      await expectLater(service.connect('ba', role: AiCodeRole.writer, label: 'Again'), throwsA(isA<AiAccessException>()));
      await expectLater(service.revoke(id), throwsA(isA<AiAccessException>()));
      await nb.flush();
      expect(await service.sweepAliases(), isTrue);

      expect(onDisk(a, 'ba'), before);
      expect([for (final c in service.store.codes()) c.id], ids, reason: 'no new code');
      expect(service.store.codes().singleWhere((c) => c.id == legacy).isRevoked, isFalse);
      expect(service.aliases!.read().named('Mine')?.codeId, id);
      expect(await service.aliasCodeState(id), isNot(AiAliasCodeState.revoked));
    });
  });
}

/// A host whose naming lookup never finishes (an offline or slow page load).
class _NeverNamesHost implements AiLinkHost {
  @override
  Future<String?> aiTargetName(AiCodeTarget target) => Completer<String?>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

// The record as another build marks it: its header says so, while its data
// still reads as the type's own.
BoxRecord marked(BoxRecord b, String key) =>
    readNode(RawJson.trusted(b.toRaw().text.replaceFirst('"noted":{', '"noted":{"$key":true,')), fallbackId: b.id) as BoxRecord;

/// The real AI codec, with the text of all it decoded.
class _SpyCodec extends BoxCodec<AiBoxData> {
  static const _real = AiCodec();
  final decoded = <String>[];

  @override
  String get typeId => _real.typeId;
  @override
  int get dataVersion => _real.dataVersion;
  @override
  BoxApiVersion get apiVersion => _real.apiVersion;
  @override
  BoxSizing get sizing => _real.sizing;
  @override
  AiBoxData create() => _real.create();
  @override
  AiBoxData decode(Object? json, int storedVersion) {
    decoded.add(jsonEncode(json));
    return _real.decode(json, storedVersion);
  }

  @override
  Object? encode(AiBoxData data) => _real.encode(data);
  @override
  String snapshotText(AiBoxData data) => _real.snapshotText(data);
  @override
  bool isEmpty(AiBoxData data) => _real.isEmpty(data);
  @override
  AiExposure aiExposure(AiBoxData data) => _real.aiExposure(data);
  @override
  String? aiOwner(AiBoxData data) => _real.aiOwner(data);
  @override
  AiBoxData? aiWrite(AiBoxData data, AiWrite write) => _real.aiWrite(data, write);
  @override
  Object? boxSettings(AiBoxData data) => _real.boxSettings(data);
  @override
  bool get hasBoxSettings => _real.hasBoxSettings;
  @override
  AiBoxData? withBoxSettings(AiBoxData data, Object? settings) => _real.withBoxSettings(data, settings);
  @override
  MergeResult<AiBoxData> merge(AiBoxData base, AiBoxData mine, AiBoxData theirs) => _real.merge(base, mine, theirs);
  @override
  Set<BoxPermission> get permissions => _real.permissions;
}

class _SpyAiModule extends BoxModule<AiBoxData> {
  const _SpyAiModule(this.spy);

  final _SpyCodec spy;
  @override
  BoxCodec<AiBoxData> get codec => spy;
  @override
  Widget buildEditor(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
}

ModuleRegistry _modules() => buildModules()
  ..register(const _Module(_Codec('test.ai')))
  ..register(const _Module(_Codec('test.noai', writes: false)));

// A recovery lock that can be made to fail and come back.
class _SwitchLock extends RecoveryLock {
  _SwitchLock(super.file);

  bool broken = false;

  @override
  bool check() => !broken;

  @override
  bool ensure() => !broken;
}

/// Once [stopped], a question about [path] never ends; one asked synchronously,
/// which would hang the app, is counted.
base class _StoppedPath extends IOOverrides {
  _StoppedPath(this.path, this.onAsk);
  final String path;
  final void Function() onAsk;
  bool stopped = false;

  int asked = 0, blocked = 0;

  @override
  Future<FileSystemEntityType> fseGetType(String p, bool followLinks) {
    if (!stopped || !samePath(p, path)) return super.fseGetType(p, followLinks);
    asked++;
    scheduleMicrotask(onAsk);
    return Completer<FileSystemEntityType>().future;
  }

  @override
  FileSystemEntityType fseGetTypeSync(String p, bool followLinks) {
    if (stopped && samePath(p, path)) blocked++;
    return super.fseGetTypeSync(p, followLinks);
  }
}
