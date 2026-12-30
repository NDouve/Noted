// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';
import 'package:noted_core/noted_core.dart';

/// The marker the plaintext tests type and look for.
const String marker = 'NOTED-PLAINTEXT-7f3a';

/// A fast stand-in for Argon2id in widget tests: SHA-256 of the passphrase and
/// the salt. Counted like the real one (the module counts, not this).
Future<List<int>> fakeDerive(DeriveRequest r) async =>
    const DartSha256().hashSync([...r.passphrase, 0, ...r.salt]).bytes;

/// An in-memory [EncryptedBoxAccess] that records what the module asks.
class FakeEncryptedAccess implements EncryptedBoxAccess {
  FakeEncryptedAccess({this.context});

  BuildContext? Function()? context;
  String scope = appScope;
  final Map<String, String> labels = {appScope: 'All standalone pages'};
  final Map<String, List<NotedPage>> pages = {};
  bool skipped = false;
  bool remember = false;
  bool copyAvailable = true;
  bool copySucceeds = true;
  bool openAvailable = true;
  bool authResult = true;
  final Map<String, List<int>> stored = {};
  final List<String> copies = [];
  int secureCopyClears = 0;

  /// When set, [secureCopy] waits for it before answering.
  Completer<void>? secureCopyGate;

  /// Holds a copy that is already sent to the platform (it is no longer
  /// queued: a lock can not cancel it) until completed. [secureCopyGate] holds
  /// a copy still queued behind an earlier operation.
  Completer<void>? sentGate;

  /// What each secure copy answered, in the order they answered.
  final List<bool> answers = [];
  int secureCopyAsks = 0;
  final List<bool> anyUnlocked = [];
  final List<bool> keysHeld = [];
  int authentications = 0;

  /// When set, [writeKek] stores the key, then waits for it.
  Completer<void>? writeGate;

  /// When set, [readKek] and [authenticate] wait for theirs before answering.
  Completer<void>? readGate;
  Completer<void>? authGate;

  /// The list the last [readKek] gave out: a copy, as the app's is.
  List<int>? lastRead;
  int forgets = 0;
  final LockPulse pulse = LockPulse();

  @override
  String scopeOfOpenPage() => scope;

  @override
  String scopeLabel(String scope) => labels[scope] ?? scope;

  @override
  ScopePages pagesOfScope(String scope) => ScopePages([
    for (final p in pages[scope] ?? const <NotedPage>[]) () async => p,
  ], skipped: skipped);

  @override
  bool pageAllowsEncrypted(String pageId) => !disallowedPages.contains(pageId);

  /// Pages that don't allow encrypted boxes.
  final Set<String> disallowedPages = {};

  @override
  bool get canRemember => remember;

  @override
  bool get canCopy => copyAvailable;

  @override
  bool get canOpen => openAvailable;

  @override
  Future<List<int>?> readKek(String name) async {
    await readGate?.future;
    final kek = stored[name];
    return kek == null ? null : lastRead = List<int>.of(kek);
  }

  @override
  Future<void> writeKek(String name, List<int> kek) async {
    stored[name] = List<int>.of(kek);
    await writeGate?.future;
  }

  @override
  Future<void> forgetKeks() async {
    forgets++;
    stored.clear();
  }

  @override
  Future<bool> authenticate(String reason) async {
    authentications++;
    await authGate?.future;
    return authResult;
  }

  /// What reached the platform, with the origin and box id each came with.
  final List<Object?> copyOrigins = [];
  final List<Object?> askOrigins = [];
  final List<String?> copyBoxIds = [];
  final List<String?> copyPageIds = [];

  /// The origin of each [cancelCopies] call (null: all) and the box id of each
  /// [clearBoxCopy] call (null: [clearSecureCopy], all).
  final List<Object?> cancelCalls = [];
  final List<String?> clearBoxIds = [];
  final List<String?> clearPageIds = [];

  final Set<_FakeWaiting> _waiting = {};

  /// A copy that waits behind [secureCopyGate] is cancelled, as the app's
  /// clipboard queue does, by [cancelCopies] and [clearSecureCopy]: it then
  /// answers false and never reaches [copies].
  @override
  Future<bool> secureCopy(String text, {Object? origin, String? boxId, String? pageId}) async {
    secureCopyAsks++;
    askOrigins.add(origin);
    final waiting = _FakeWaiting(origin, boxId, pageId);
    _waiting.add(waiting);
    if (secureCopyGate != null) await secureCopyGate!.future;
    _waiting.remove(waiting);
    if (waiting.cancelled || !copySucceeds) {
      answers.add(false);
      return false;
    }
    copies.add(text);
    copyOrigins.add(origin);
    copyBoxIds.add(boxId);
    copyPageIds.add(pageId);
    await sentGate?.future;
    answers.add(true);
    return true;
  }

  @override
  void cancelCopies({Object? origin}) {
    cancelCalls.add(origin);
    for (final w in _waiting) {
      if (origin == null || identical(w.origin, origin)) w.cancelled = true;
    }
  }

  @override
  void clearBoxCopy({required String boxId, required String pageId}) {
    secureCopyClears++;
    clearBoxIds.add(boxId);
    clearPageIds.add(pageId);
    for (final w in _waiting) {
      if (w.boxId == boxId && w.pageId == pageId) w.cancelled = true;
    }
  }

  @override
  void clearSecureCopy() {
    secureCopyClears++;
    clearBoxIds.add(null);
    clearPageIds.add(null);
    for (final w in _waiting) {
      w.cancelled = true;
    }
  }

  @override
  Listenable get lockAll => pulse;

  @override
  void lockAllNow() => pulse.fire();

  @override
  void setAnyUnlocked(bool any) => anyUnlocked.add(any);

  @override
  void setKeysHeld(bool held) => keysHeld.add(held);

  @override
  BuildContext? get dialogContext => context?.call();
}

class _FakeWaiting {
  _FakeWaiting(this.origin, this.boxId, this.pageId);
  final Object? origin;
  final String? boxId;
  final String? pageId;
  bool cancelled = false;
}

/// The checked-in sealed fixture shared with noted_mcp's tests:
/// `{"passphrase", "marker", "data"}`.
Map<String, Object?> readFixture() {
  // Tests run with the package as the working directory.
  final file = File('../../noted_mcp/test/fixtures/encrypted_box.json');
  return (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
}

/// A KEK made from [passphrase] and [kdf] with [fakeDerive].
Future<SecretKeyData> fakeKek(String passphrase, KdfParams kdf) async =>
    SecretKeyData(Uint8List.fromList(await fakeDerive(DeriveRequest.of(passphrase, kdf))));

/// Encrypted box data of [scope] sealed with a KEK from [passphrase] (through
/// [fakeDerive]), holding [inner] as its body plaintext (null: no body).
/// Returns the data and its data key.
Future<(EncryptedBoxData, SecretKeyData)> sealedData({
  String passphrase = 'correct horse battery',
  String scope = appScope,
  KdfParams? kdf,
  String? inner,
}) async {
  final k = kdf ?? KdfParams.create(salt: newSalt(), memory: 64, iterations: 1);
  final kek = await fakeKek(passphrase, k);
  final kid = newKid();
  final dataKey = newDataKey();
  final wrap = wrapDataKey(kek, dataKey.bytes, scope: scope, kid: kid, kdf: k);
  var data = EncryptedBoxData.create(scope: scope, kdf: k, kid: kid, wrap: wrap);
  if (inner != null) data = data.withBody(sealBody(dataKey, inner, kid));
  return (data, dataKey);
}

/// A body for [data] holding a note with [text], sealed with [dataKey].
SealedField sealBodyFor(SecretKeyData dataKey, EncryptedBoxData data, String text) =>
    sealBody(dataKey, noteInner(text), data.kid);

/// The body plaintext of a note holding [text].
String noteInner(String text, {int dataVersion = 1, String type = 'noted.note'}) => bodyPlaintext(
  type,
  dataVersion,
  jsonEncode(noteDoc(text)),
);

/// A note document with one paragraph of [text].
Map<String, Object?> noteDoc(String text) => {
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

/// A record of [data] at [x], [y].
BoxRecord encryptedRecord(String id, EncryptedBoxData data, {double x = 100, double y = 100, String? rev}) {
  const codec = EncryptedCodec();
  return BoxRecord.create(
    id: id,
    typeId: codec.typeId,
    dataVersion: codec.dataVersion,
    bounds: Bounds(x, y, 360, 120),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: rev ?? 'r-$id',
  );
}

NotedPage pageOf(List<BoxRecord> boxes, {String id = 'p'}) {
  var p = NotedPage.create(PageMeta.create(id: id, title: '', order: 0));
  for (final b in boxes) {
    p = p.insertNode(b);
  }
  return p;
}

/// The stored data of box [id] on [page].
EncryptedBoxData storedData(NotedPage page, String id) =>
    const EncryptedCodec().decode((page.node(id)! as BoxRecord).data!.decode(), 1);
