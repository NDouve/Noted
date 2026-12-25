// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_store.dart';
import 'canvas_controller.dart';

/// What converting a page's attachments did.
final class AttachmentConversion {
  const AttachmentConversion({
    required this.changed,
    required this.overLimit,
    this.skipped = const [],
    this.failed = 0,
  });

  /// How many boxes (by id, still on the page) could not be converted because
  /// their conversion threw, for example a file that could not be stored. They
  /// are left as they were; the other boxes are converted. Host only.
  final int failed;

  /// How many boxes changed.
  final int changed;

  /// Ids of boxes left as they were because they kept changing (for example
  /// by sync) while their files were being converted. The caller tells the
  /// user to run the conversion again.
  final List<String> skipped;

  /// Names of files that stayed in the folder because they are over
  /// [embedLimitBytes].
  final List<String> overLimit;
}

/// Keeps every image and file on [controller]'s page the [to] way ("Embed
/// attachments", "Move attachments to folder"), as one undo step. Each box
/// is converted by its own module (`BoxModule.convertAttachments`); files
/// over [embedLimitBytes] and files that haven't arrived yet stay in the
/// folder. Boxes whose type is in [skipTypes] (types the page disallows) are
/// left as they are, and so are sealed boxes.
///
/// Host only: [stillCurrent] says whether the page is still this
/// conversion's (asked before each box, after each await and at the commit;
/// a no ends it with nothing changed). Moving to the folder drops a box's
/// embedded copy only when [failedDestinations], asked without an await just
/// before the commit, finds every folder file the box's new data names
/// holding the bytes the conversion stored (it returns the names that
/// don't). A box whose files fail is converted once more, then left
/// embedded and counted in [AttachmentConversion.failed]; without
/// [failedDestinations] no box is moved to the folder. [sourceSaved], asked in
/// the same step, says whether a box's embedded copy is in the saved page: one
/// that isn't stays embedded and counts as failed too.
Future<AttachmentConversion> convertPageAttachments(
  CanvasController controller,
  AttachmentStore store,
  AttachmentStorage to, {
  Set<String> skipTypes = const {},
  bool Function()? stillCurrent,
  Set<String> Function(Map<String, ContentIdentity> expected)? failedDestinations,
  bool Function(String id)? sourceSaved,
}) async {
  const none = AttachmentConversion(changed: 0, overLimit: []);
  bool owned() => stillCurrent?.call() ?? true;
  bool isDisallowed(String typeId) =>
      skipTypes.contains(typeId) || controller.disallowedTypes.contains(typeId);
  // Moving to the folder drops embedded copies: each only on proof.
  final toFolder = to == AttachmentStorage.folder;
  // id -> (the box as the conversion started from it, converted data, files
  // left in the folder for being over the limit)
  final next = <String, (_Stamp, Object, List<String>)>{};
  // Boxes that needed no change, with the same start stamp and over-limit
  // files; revalidated like [next], so a notice never names a file the box
  // no longer references.
  final unchanged = <String, (_Stamp, List<String>)>{};
  // id -> the folder files the box's converted data newly names, each stored
  // and verified by this conversion, with the identity it was stored with.
  final proofs = <String, Map<String, ContentIdentity>>{};
  // Boxes whose conversion threw or whose files failed, with the box as that
  // attempt started from it: a failure says nothing of a box that changed since,
  // which is converted again like any other changed box.
  final failures = <String, _Stamp>{};
  // Boxes still changing after their last attempt.
  final skippedIds = <String>{};

  void drop(String id) {
    next.remove(id);
    unchanged.remove(id);
    proofs.remove(id);
    failures.remove(id);
  }

  void fail(String id, _Stamp stamp) {
    drop(id);
    failures[id] = stamp;
    skippedIds.remove(id);
  }

  // The boxes with a result, a failure included, that changed since the
  // attempt it came from.
  List<String> changedSince() => [
    for (final (id, stamp) in [
      for (final e in next.entries) (e.key, e.value.$1),
      for (final e in unchanged.entries) (e.key, e.value.$1),
      for (final e in failures.entries) (e.key, e.value),
    ])
      if (!_isCurrent(controller, id, stamp)) id,
  ];

  // Whether box [id] may still be converted: on the page, not sealed, of a
  // type the page allows and a module that is on. Asked right after every
  // await, before the box is looked at again (0138, 0222).
  bool eligible(String id) {
    final node = controller.page.node(id);
    return node is BoxRecord &&
        !node.isSealed &&
        !isDisallowed(node.typeId) &&
        controller.modules.moduleFor(node.typeId) != null;
  }

  // A box that stopped being eligible leaves every result: it is neither
  // converted, nor failed, nor skipped.
  void exclude(String id) {
    drop(id);
    skippedIds.remove(id);
  }

  // Converts the boxes [ids], again while one changes under it. False when
  // the page stopped being this conversion's.
  Future<bool> attempts(List<String> ids) async {
    var work = ids;
    for (var attempt = 0; attempt < _maxAttempts && work.isNotEmpty; attempt++) {
      for (final id in work) {
        if (!owned()) return false;
        final node = controller.page.node(id);
        if (node is! BoxRecord) continue;
        // A type the page disallows is shown read-only: its data isn't touched.
        // Read at each box, not once: sync can disallow a type while an earlier
        // box's conversion awaits.
        if (isDisallowed(node.typeId)) continue;
        // A sealed box is never converted: its record can only be read.
        if (node.isSealed) continue;
        final module = controller.modules.moduleFor(node.typeId);
        if (module == null) continue;
        final r = controller.modules.codecs.resolve(node);
        if (r is! LiveBox) continue;
        final stamp = _stampOf(node);
        final over = <String>[];
        final recorder = toFolder && store is PageFolderAttachmentStore ? _RecordingStore(store) : null;
        Object? data;
        try {
          data = await module.hostConvertAttachments(r.data, to, recorder ?? store, over);
        } on Exception {
          if (!owned()) return false;
          if (!eligible(id)) {
            exclude(id);
            continue;
          }
          // This box is left as it is; the others still convert. One that
          // changed meanwhile is converted again below.
          fail(id, stamp);
          continue;
        }
        if (!owned()) return false;
        // Disallowed (or switched off, sealed, deleted) while it was stored:
        // its data is not asked about again.
        if (!eligible(id)) {
          exclude(id);
          continue;
        }
        failures.remove(id);
        skippedIds.remove(id);
        if (data == null) {
          next.remove(id);
          proofs.remove(id);
          unchanged[id] = (stamp, over);
          continue;
        }
        unchanged.remove(id);
        if (toFolder) {
          final proof = _proofOf(r, data, recorder);
          if (proof == null) {
            if (_isCurrent(controller, id, stamp)) {
              // Its new data names a file this conversion didn't store and
              // verify: the box keeps its embedded copy.
              fail(id, stamp);
              continue;
            }
            // The box changed meanwhile: it is converted again below, and
            // without a proof it is never committed.
            proofs.remove(id);
          } else {
            proofs[id] = proof;
          }
        }
        next[id] = (stamp, data, over);
      }
      // No await from here to the end of the attempt: a box edited (or
      // replaced by sync) while its files were read is converted again, never
      // overwritten.
      work = changedSince();
      for (final id in work) {
        drop(id);
      }
    }
    skippedIds.addAll(work);
    return true;
  }

  // The boxes in [next] whose folder files don't hold, right now, what was
  // stored: all of them without [failedDestinations]. Never awaits.
  Set<String> unverified() {
    final check = failedDestinations;
    if (check == null) return {...next.keys};
    final expected = <String, ContentIdentity>{};
    final clash = <String>{};
    for (final id in next.keys) {
      for (final e in (proofs[id] ?? const <String, ContentIdentity>{}).entries) {
        final had = expected[e.key];
        if (had == null) {
          expected[e.key] = e.value;
        } else if (had != e.value) {
          clash.add(e.key);
        }
      }
    }
    final Set<String> bad;
    try {
      bad = {
        ...check({
          for (final e in expected.entries)
            if (!clash.contains(e.key)) e.key: e.value,
        }),
        ...clash,
      };
    } on Object {
      return {...next.keys};
    }
    return {
      for (final id in next.keys)
        if (proofs[id]?.keys.any(bad.contains) ?? true) id,
    };
  }

  if (!owned()) return none;
  if (!await attempts([
    for (final node in controller.page.nodes)
      if (node is BoxRecord) node.id,
  ])) {
    return none;
  }
  // A file that sync removed or replaced since it was stored: its box is
  // converted once more (which stores the file again).
  if (toFolder && failedDestinations != null && next.isNotEmpty) {
    final retry = unverified();
    if (retry.isNotEmpty) {
      retry.forEach(drop);
      if (!await attempts([...retry])) return none;
    }
  }
  // No await from here to the commit.
  if (!owned()) return none;
  // A box that changed since its last attempt is left as it is.
  for (final id in changedSince()) {
    drop(id);
    skippedIds.add(id);
  }
  // A box converted (or failed, or skipped) before its type became
  // disallowed (or its module was switched off) is left as it was, and in no
  // count.
  for (final id in {...next.keys, ...unchanged.keys, ...failures.keys, ...skippedIds}) {
    if (!eligible(id)) exclude(id);
  }
  // The last check of the folder files, just before the embedded copies go.
  if (toFolder) {
    final unsaved = [
      for (final id in next.keys)
        if (!(sourceSaved?.call(id) ?? true)) id,
    ];
    for (final id in {...unsaved, ...unverified()}) {
      fail(id, next[id]!.$1);
    }
  }
  // Boxes that were still changing after the last attempt (a deleted box is
  // simply gone).
  final skipped = [
    for (final id in skippedIds)
      if (controller.page.node(id) is BoxRecord && !failures.containsKey(id)) id,
  ];
  final changed = next.isEmpty
      ? 0
      : controller.replaceBoxData({
          for (final e in next.entries) e.key: e.value.$2,
        });
  return AttachmentConversion(
    changed: changed,
    // Only boxes that were converted or needed nothing: not skipped or
    // deleted ones.
    overLimit: [
      for (final e in next.entries) ...e.value.$3,
      for (final e in unchanged.entries)
        if (controller.page.node(e.key) is BoxRecord) ...e.value.$2,
    ],
    skipped: skipped,
    failed: failures.keys.where((id) => controller.page.node(id) is BoxRecord).length,
  );
}

/// How often a box that changed during its conversion is converted again.
const _maxAttempts = 3;

/// A box's type, data version, snapshot, revision and raw data: the revision
/// alone can't tell edits apart on a box without one (a hand-edited page), and
/// a record from a newer Noted can keep its revision and raw data while its
/// data version moves on.
typedef _Stamp = (String, int, String, String?, String?);

_Stamp _stampOf(BoxRecord box) =>
    (box.typeId, box.dataVersion, box.snapshotText, box.rev, box.data?.text);

/// Whether box [id] is still the way [stamp] saw it.
bool _isCurrent(CanvasController controller, String id, _Stamp stamp) {
  final node = controller.page.node(id);
  return node is BoxRecord && _stampOf(node) == stamp;
}

/// The folder files [data] (a box's converted data) names that [r]'s data did
/// not, each with the identity [recorder] saw it stored and verified with; null
/// when one of them wasn't, or when the box stored a file its data doesn't
/// name.
Map<String, ContentIdentity>? _proofOf(LiveBox r, Object data, _RecordingStore? recorder) {
  if (recorder == null) return null;
  final List<String> before, after;
  try {
    before = r.codec.folderFiles(r.data);
    after = r.codec.folderFiles(data);
  } on Object {
    return null;
  }
  final proof = <String, ContentIdentity>{};
  for (final name in after) {
    if (before.contains(name)) continue;
    final identity = recorder.verified[name];
    if (identity == null) return null;
    proof[name] = identity;
  }
  if (proof.isEmpty || !recorder.verified.keys.every(after.contains)) return null;
  return proof;
}

/// The page's store as one box's conversion to the folder sees it. It records
/// each file stored in the page's own folder under the name its bytes' hash
/// gives that a check of the page's folder then found whole, with the identity
/// of the bytes it was given. Everything else is passed on.
final class _RecordingStore implements PageFolderAttachmentStore {
  _RecordingStore(this._inner);

  final PageFolderAttachmentStore _inner;
  final Map<String, ContentIdentity> _stored = {};

  /// Stored and verified: name -> what it holds.
  final Map<String, ContentIdentity> verified = {};

  @override
  Future<StoredAttachment> putInPageFolder(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  }) async {
    final identity = ContentIdentity.ofBytes(bytes);
    final s = await _inner.putInPageFolder(bytes, extension: extension, storage: storage);
    if (s.embedded == null &&
        s.hash == identity.sha256 &&
        s.fileName == attachmentFileName(identity.sha256, extension)) {
      _stored[s.fileName] = identity;
    } else {
      _stored.remove(s.fileName);
    }
    return s;
  }

  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) async {
    final v = await _inner.verifyInPageFolder(fileName, size: size);
    final identity = _stored[fileName];
    // Only the file at its own name: never a copy kept beside it.
    if (identity != null &&
        v.state == AttachmentState.ok &&
        size == identity.length &&
        v.keptAs == null &&
        v.leftAt == null) {
      verified[fileName] = identity;
    } else {
      verified.remove(fileName);
    }
    return v;
  }

  @override
  AttachmentStorage get storage => _inner.storage;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) =>
      _inner.put(bytes, extension: extension, storage: storage);

  @override
  Future<Uint8List?> read(String fileName) => _inner.read(fileName);

  @override
  bool exists(String fileName) => _inner.exists(fileName);

  @override
  Listenable get changes => _inner.changes;

  @override
  Directory get cacheDirectory => _inner.cacheDirectory;

  @override
  void notify(String message) => _inner.notify(message);

  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) =>
      _inner.open(name, fileName: fileName, bytes: bytes);

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) => _inner.pick(imagesOnly: imagesOnly);

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) =>
      _inner.readVerified(fileName, size: size);

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) => _inner.verify(fileName, size: size);
}
