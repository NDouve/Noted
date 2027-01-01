// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cryptography/cryptography.dart' show SecretKeyData;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'encrypted_access.dart';
import 'encrypted_codec.dart';
import 'encrypted_passphrase.dart';
import 'key_session.dart';
import 'scope_references.dart';
import 'seal.dart';

/// Command ids of the encrypted box module.
abstract final class EncryptedCommands {
  /// Insert an encrypted box. The built-in toolbars already name it; they
  /// show a disabled placeholder until this module registers it.
  static const String insert = 'noted.encrypted.insert';

  /// Lock every encrypted box and forget the passphrases of this run.
  static const String lockAll = 'noted.encrypted.lockAll';

  /// Forget the passphrases remembered on this device.
  static const String forget = 'noted.encrypted.forget';
}

/// Height of the strip above the unlocked note: the "Encrypted" label, the
/// scope and Lock, in page units.
const double encryptedHeaderHeight = 28;

/// Derives a KEK (Argon2id) from a [DeriveRequest]; a seam for tests.
typedef KekDeriver = Future<List<int>> Function(DeriveRequest request);

// Off the UI isolate where there is one; on the web it runs on the main
// thread (the face shows a static "Unlocking…" first).
Future<List<int>> _deriveDefault(DeriveRequest r) =>
    kIsWeb ? deriveKekBytes(r) : compute(deriveKekBytes, r);

/// The encrypted box module (0009, 0010, 0029): a note document that exists
/// as plaintext only in this module's unlocked editor. Everything that leaves
/// it goes through [EncryptedCodec], whose data has no plaintext field.
///
/// [access] is the app's side (scopes, secure storage, biometrics, the
/// secure clipboard, lock all); without one the box works with passphrases
/// only and copy does nothing.
final class EncryptedModule extends BoxModule<EncryptedBoxData> {
  EncryptedModule({EncryptedBoxAccess? access, KekDeriver? derive})
    : access = access ?? NoEncryptedBoxAccess(),
      _derive = derive ?? _deriveDefault {
    references.pageAllowed = this.access.pageAllowsEncrypted;
    this.access.lockAll.addListener(session.clear);
    session.onChange = () => this.access.setKeysHeld(!session.isEmpty);
  }

  final EncryptedBoxAccess access;
  final KekDeriver _derive;

  /// The scope KEKs of this run.
  final KeySession session = KeySession();

  /// One box per scope, so new boxes join their scope's passphrase.
  final ScopeReferences references = ScopeReferences();

  final Set<Object> _unlocked = {};

  @override
  BoxCodec<EncryptedBoxData> get codec => const EncryptedCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<EncryptedBoxData> box) =>
      _EncryptedBox(box: box, editable: true, module: this);

  @override
  Widget buildView(BuildContext context, BoxContext<EncryptedBoxData> box) =>
      _EncryptedBox(box: box, editable: false, module: this);

  /// The inner note view registers under the box's id, so the note module
  /// answers for its links.
  @override
  bool linkAt(String boxId, Offset global) => const NoteModule().linkAt(boxId, global);

  /// Nothing can be exported: the saved data is ciphertext.
  @override
  List<ExportFormat> exportFormats(EncryptedBoxData data) => const [];

  @override
  List<Command> commands(CommandHost host) => [
    Command(
      id: EncryptedCommands.insert,
      label: 'Encrypted box',
      icon: Icons.lock_rounded,
      text: () => 'Encrypted box',
      enabled: () => !host.controller.readOnly && access.canOpen,
      listenable: host.controller,
      invoke: () => insertEncryptedBox(this, host),
    ),
    Command(
      id: EncryptedCommands.lockAll,
      label: 'Lock all encrypted boxes',
      icon: Icons.lock_outline_rounded,
      whileEditing: true,
      whileReadOnly: true,
      invoke: access.lockAllNow,
    ),
    Command(
      id: EncryptedCommands.forget,
      label: 'Forget saved passphrases',
      icon: Icons.key_off_rounded,
      whileReadOnly: true,
      enabled: () => access.canRemember,
      invoke: access.forgetKeks,
    ),
  ];

  /// The KEK of [passphrase] with [kdf]. Counted in [debugSealCounters].
  Future<SecretKeyData> deriveKek(String passphrase, KdfParams kdf) async {
    debugSealCounters.derivations++;
    final bytes = await _derive(DeriveRequest.of(passphrase, kdf));
    final own = Uint8List.fromList(bytes);
    if (bytes is Uint8List) bytes.fillRange(0, bytes.length, 0);
    return SecretKeyData(own, overwriteWhenDestroyed: true);
  }

  void _setUnlocked(Object box, bool unlocked) {
    final before = _unlocked.isNotEmpty;
    unlocked ? _unlocked.add(box) : _unlocked.remove(box);
    final now = _unlocked.isNotEmpty;
    if (before != now) access.setAnyUnlocked(now);
  }

  /// Whether any box of this module is unlocked.
  bool get anyUnlocked => _unlocked.isNotEmpty;

  /// The data of the version a conflict would keep, or null when it isn't
  /// encrypted box data.
  static EncryptedBoxData? _keptData(BoxRecord? kept) {
    // Another type, or a data version this build doesn't read, is never decoded
    // (invariant 2).
    if (kept == null || kept.typeId != encryptedBoxTypeId || kept.dataVersion > const EncryptedCodec().dataVersion) return null;
    try {
      return EncryptedBoxData.read(jsonDecode(kept.data!.text));
    } catch (_) {
      return null;
    }
  }

  /// Why [kept] (the version a conflict would keep) can't be unlocked on this
  /// device, in a few words, or null when an unlock can be tried.
  String? keepBlocker(BoxRecord? kept) {
    if (!access.canOpen) return 'This device can’t open encrypted boxes.';
    final d = _keptData(kept);
    if (d == null || !d.kdf.withinBounds) return 'That version can’t be unlocked here.';
    return null;
  }

  /// Asks for the passphrase of the version a conflict would keep: [theirs]
  /// when [keepTheirs], else [mine] (0020). Each side has its own wrap, scope
  /// and key setting (a rewrap can change them on one side), so the kept
  /// side's own wrap must open. Unlocked when this run already holds a key that
  /// opens it (no question), or after the scope's remembered key (after
  /// biometrics) or a typed passphrase opened it; damaged when that key opens
  /// the wrap but the body isn't what its data key sealed. A wrong passphrase
  /// asks again. Refused when the user cancels, a lock all happens during the
  /// wait, or the kept side can't be read or opened here. The body is never
  /// decrypted or shown: a key is checked against the wrapped data key, and that
  /// against the body's tag. A held key that doesn't open this wrap is left in
  /// the session.
  Future<ConflictUnlockResult> unlockToKeep(BoxRecord mine, BoxRecord? theirs, {required bool keepTheirs}) async {
    final d = _keptData(keepTheirs ? theirs : mine);
    const refused = ConflictUnlockResult.refused;
    if (d == null || keepBlocker(keepTheirs ? theirs : mine) != null) return refused;
    final generation = session.generation;
    bool stop() => session.generation != generation;
    // Null when [k] doesn't open the wrap.
    ConflictUnlockResult? check(SecretKeyData k) {
      final SecretKeyData dataKey;
      try {
        dataKey = unwrapDataKey(k, d);
      } on SealException {
        return null;
      } on StateError {
        return null;
      }
      try {
        final body = d.body;
        return body == null || bodyAuthentic(dataKey, body, d.kid)
            ? ConflictUnlockResult.unlocked
            : ConflictUnlockResult.damaged;
      } finally {
        dataKey.destroy();
      }
    }

    final held = session.kek(d.scope, d.kdf);
    final byHeld = held == null ? null : check(held);
    if (byHeld != null) return byHeld;
    // Another box's key for the scope is never replaced by one that opens only
    // this wrap.
    void keep(SecretKeyData k) {
      if (held == null) session.put(d.scope, d.kdf, k);
    }

    if (access.canRemember) {
      final stored = await access.readKek(rememberKeyName(d.scope, d.kdf));
      if (stop()) return refused;
      if (stored != null) {
        final ok = await access.authenticate('Keep a version of the encrypted box');
        if (stop()) return refused;
        if (ok) {
          final k = SecretKeyData(Uint8List.fromList(stored), overwriteWhenDestroyed: true);
          final result = check(k);
          if (result != null) {
            keep(k);
            if (!identical(session.kek(d.scope, d.kdf), k)) k.destroy();
            return result;
          }
          k.destroy();
        }
      }
    }
    String? error;
    while (true) {
      final context = access.dialogContext;
      if (context == null || !context.mounted) return refused;
      final r = await showPassphraseDialog(
        context,
        title: 'Unlock',
        message: 'Enter the passphrase for “${access.scopeLabel(d.scope)}”.',
        canRemember: access.canRemember,
        error: error,
      );
      if (r == null || stop()) return refused;
      final k = await deriveKek(r.passphrase, d.kdf);
      if (stop()) {
        k.destroy();
        return refused;
      }
      final result = check(k);
      if (result != null) {
        // Remembered and kept only when no key is held for the scope.
        if (held != null) {
          k.destroy();
          return result;
        }
        if (r.remember && access.canRemember) {
          final bytes = List<int>.of(k.bytes);
          try {
            await access.writeKek(rememberKeyName(d.scope, d.kdf), bytes);
          } finally {
            bytes.fillRange(0, bytes.length, 0);
          }
          // A lock all during the write: nothing goes back into the session.
          if (stop()) {
            k.destroy();
            return refused;
          }
        }
        session.put(d.scope, d.kdf, k);
        return result;
      }
      k.destroy();
      error = 'Wrong passphrase';
    }
  }
}

// Creating ---------------------------------------------------------------

/// Asks for the scope's passphrase (or a new one, twice, when the scope has no
/// box yet), then adds a body-less encrypted box at the view's centre (or
/// below the selection) and focuses it (design: Create, N1, N6). Nothing is
/// written before the box is inserted; the first edit seals its body.
///
/// A lock all during any of its waits (pages, biometrics, secure storage, the
/// dialog, the derivation) ends it: the keys it holds are destroyed and nothing
/// is inserted (review B1).
@visibleForTesting
Future<void> insertEncryptedBox(EncryptedModule m, CommandHost host) async {
  final c = host.controller;
  final access = m.access;
  if (c.readOnly || !access.canOpen) return;
  final centre = host.invocation?.anchor ?? host.viewCentre;
  final generation = m.session.generation;
  bool locked() => m.session.generation != generation;
  final held = <SecretKeyData>[];
  try {
    final scope = access.scopeOfOpenPage();
    final found = await m.references.resolve(scope, access);
    if (locked()) return;
    final context = access.dialogContext;
    if (context == null || !context.mounted) return;
    final label = access.scopeLabel(scope);

    SecretKeyData? kek;
    KdfParams? kdfOfKek;
    var remember = false;
    final candidates = found.candidates;
    if (candidates.isNotEmpty) {
      // The KEK of this run, if it opens one of them.
      for (final r in candidates) {
        final k = m.session.kek(scope, r.kdf);
        if (k != null && kekOpens(k, r)) {
          kdfOfKek = r.kdf;
          kek = k;
          break;
        }
      }
      // A remembered KEK, after biometrics.
      if (kek == null && access.canRemember) {
        for (final r in candidates) {
          final stored = await access.readKek(rememberKeyName(scope, r.kdf));
          if (locked()) return;
          if (stored == null) continue;
          final ok = await access.authenticate('Add an encrypted box');
          if (locked()) return;
          if (!ok) break;
          final k = SecretKeyData(Uint8List.fromList(stored), overwriteWhenDestroyed: true);
          held.add(k);
          if (kekOpens(k, r)) {
            kdfOfKek = r.kdf;
            kek = k;
            break;
          }
        }
      }
      // The passphrase: one derivation per distinct key setting.
      String? error;
      while (kek == null) {
        if (!context.mounted) return;
        final answer = await showPassphraseDialog(
          context,
          title: 'Add an encrypted box',
          message: 'Enter the passphrase for “$label”.',
          canRemember: access.canRemember,
          error: error,
        );
        if (answer == null || locked()) return;
        final tried = <String>{};
        for (final r in candidates) {
          if (!tried.add(r.kdf.aadString)) continue;
          final k = await m.deriveKek(answer.passphrase, r.kdf);
          held.add(k);
          if (locked()) return;
          final opens = [for (final x in candidates) if (x.kdf == r.kdf && kekOpens(k, x)) x];
          if (opens.isNotEmpty) {
            kdfOfKek = r.kdf;
            kek = k;
            remember = answer.remember;
            break;
          }
        }
        error = 'Wrong passphrase';
      }
    } else {
      if (!context.mounted) return;
      final answer = await showPassphraseDialog(
        context,
        title: 'Set a passphrase',
        message:
            'Encrypted boxes in “$label” use this passphrase (at least 10 characters). '
            'A lost passphrase can’t be recovered.',
        note: found.skipped
            ? 'Some pages couldn’t be read. If they hold encrypted boxes, use the same passphrase.'
            : null,
        confirm: true,
        canRemember: access.canRemember,
      );
      if (answer == null || locked()) return;
      final kdf = KdfParams.create(salt: newSalt());
      final k = await m.deriveKek(answer.passphrase, kdf);
      held.add(k);
      if (locked()) return;
      kdfOfKek = kdf;
      kek = k;
      remember = answer.remember;
    }
    final kdf = kdfOfKek!;
    final kekBytes = List<int>.of(kek.bytes);

    final kid = newKid();
    final dataKey = newDataKey();
    final SealedField wrap;
    try {
      wrap = wrapDataKey(kek, dataKey.bytes, scope: scope, kid: kid, kdf: kdf);
    } finally {
      dataKey.destroy();
    }
    final data = EncryptedBoxData.create(scope: scope, kdf: kdf, kid: kid, wrap: wrap);
    if (c.isDisposed || c.readOnly || !identical(host.controller, c)) return;
    // The KEK opens this box: it is the scope's verified reference, and the
    // session keeps the key (no longer one this call destroys).
    held.remove(kek);
    m.session.put(scope, kdf, kek);
    m.references.verify(data, pageId: c.page.id);
    const codec = EncryptedCodec();
    final box = BoxRecord.create(
      id: newId(),
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: _placement(c, centre),
      data: RawJson.encode(codec.encode(data)),
      snapshotText: codec.snapshotText(data),
      rev: newId(),
      device: c.deviceName,
    );
    c.insertBox(box, autofocus: true);
    if (remember && access.canRemember) {
      await access.writeKek(rememberKeyName(scope, kdf), kekBytes);
    }
    kekBytes.fillRange(0, kekBytes.length, 0);
  } on SealException {
    // A key stopped being usable (a lock all): nothing inserted.
  } on StateError {
    // A destroyed key (a lock all): nothing inserted.
  } finally {
    for (final k in held) {
      k.destroy();
    }
  }
}

Bounds _placement(CanvasController c, Offset? centre) {
  const w = newBoxWidth;
  const h = newBoxHeight + encryptedHeaderHeight;
  if (centre != null) return Bounds(centre.dx - w / 2, centre.dy - h / 2, w, h);
  const gap = 16.0;
  const margin = 40.0;
  Bounds? at;
  final sel = c.selectedId;
  for (final n in c.page.nodes) {
    if (sel != null && n.id == sel) at = n.bounds;
  }
  if (at != null) return Bounds(at.x, at.bottom + gap, w, h);
  final all = c.page.nodes.map((n) => n.bounds).nonNulls.toList();
  if (all.isEmpty) return const Bounds(margin, margin, w, h);
  final u = all.reduce((a, b) => a.union(b));
  return Bounds(u.x, u.bottom + gap, w, h);
}

// The box ----------------------------------------------------------------

/// What the unlocked box can do with its decrypted body (design B3).
enum _Inner {
  /// A note this build can edit.
  note,

  /// Another inner type, or a note saved by a newer build (its data never goes
  /// to the codec): "Editable on other devices".
  unknown,
}

/// Said when text that was never saved is dropped, by a lock mostly. Never the text.
const String encryptedTextLostNotice = 'The last text typed in an encrypted box couldn’t be saved and is lost.';

/// Tests only: sealing what is typed fails. Ignored in release and profile builds.
@visibleForTesting
bool debugFailSealing = false;

/// What the box with [boxId] holds in memory, for tests: whether its
/// plaintext note, its last-committed JSON and its data key are set. Null if
/// no such box is mounted.
@visibleForTesting
({bool plain, bool lastJson, bool dataKey})? encryptedBoxDebugState(String boxId) {
  for (final s in (_EncryptedBoxState._live[boxId] ?? const <_EncryptedBoxState>[]).reversed) {
    if (s.mounted) return (plain: s._plain != null, lastJson: s._lastJson != null, dataKey: s._dataKey != null);
  }
  return null;
}

class _EncryptedBox extends StatefulWidget {
  const _EncryptedBox({required this.box, required this.editable, required this.module});

  final BoxContext<EncryptedBoxData> box;
  final bool editable;
  final EncryptedModule module;

  @override
  State<_EncryptedBox> createState() => _EncryptedBoxState();
}

class _EncryptedBoxState extends State<_EncryptedBox> {
  /// The mounted boxes by id (tests only).
  static final Map<String, List<_EncryptedBoxState>> _live = {};

  /// The latest data: the host can rebuild with the data it was last given,
  /// which is older than what was committed since.
  late EncryptedBoxData _current;

  // The plaintext side. Set only while unlocked; dropped by [_lock].
  SecretKeyData? _dataKey;
  String? _kid;
  NoteData? _plain;
  String? _lastJson;
  _Inner _inner = _Inner.note;

  /// The page didn't take the editor's last commit (it was read-only): what
  /// the editor shows is committed once the box is writable again
  /// ([_commitUnsaved]).
  bool _unsaved = false;

  /// The editor's last text is in no saved version: it couldn't be sealed, or the
  /// page refused it. A lock then drops it, and says so ([_tellLost]).
  bool _notSaved = false;

  // For [_tellLost]: it can come from dispose.
  ScaffoldMessengerState? _messenger;

  /// Why the box is locked, when it isn't just locked.
  String? _error;

  /// The key is being derived ("Unlocking…").
  bool _unlocking = false;

  /// Bumped on every change from outside, so the inner editor starts afresh.
  int _generation = 0;

  /// Tells the inner editor's auxiliary editors (the link dialog) to close and
  /// the editor's Cuts and images to stop: the editor generation ended (the box
  /// locked, went away or had its editor replaced).
  final LockPulse _auxiliaryLock = LockPulse();

  /// Tells the inner editor to apply and commit the typed text it holds back
  /// (iOS and Android), before the generation ends.
  final LockPulse _flushInput = LockPulse();

  /// Focus view shows another box: this one holds no plaintext and no key.
  bool _hidden = false;

  /// The box that hiding locked (or kept from opening as it mounted), opened
  /// again when it is shown if nothing else ended it: the same `kid`, in the
  /// same session. Used once.
  ({String kid, int session, bool firstMount})? _resume;

  /// Bumped to end the unlock attempts under way.
  int _unlockEpoch = 0;

  /// The open passphrase dialog of [_unlockPressed].
  PromptCancel? _prompt;

  /// The editor generation that is live: an opaque object that reaches nothing,
  /// handed to every copy this generation asks for. Null while locked, and
  /// after the generation ended; a copy of a closed origin is refused.
  Object? _origin;

  /// This box's record when the editor last built from it or
  /// committed to it. A Cut deletes only while the live record still has it.
  BoxRecord? _built;

  /// The canvas this box is on, kept for [_leaveFocusView] (a lock can come
  /// from dispose, when the tree can't be asked any more) and listened to for
  /// Focus view.
  CanvasController? _canvas;

  FocusNode _editorArea = FocusNode(canRequestFocus: false, skipTraversal: true);

  /// Nodes taken out at a lock, until the frame that removes the editor is
  /// done: a focus node keeps the context of the widget it was attached to, so
  /// a node that was in the unlocked editor's tree keeps that tree. Each is
  /// disposed after the frame.
  final List<FocusNode> _retiredAreas = [];
  bool _refocus = false;

  /// The page this box is on, when it is on a canvas.
  String? get _pageId =>
      mounted ? context.findAncestorStateOfType<PageCanvasState>()?.controller.page.id : null;

  EncryptedModule get _m => widget.module;
  EncryptedBoxAccess get _access => widget.module.access;
  bool get _unlocked => _dataKey != null;

  /// The record of this box on the canvas now (a sync or a commit changes it at
  /// once, before any frame), or null when there is none.
  BoxRecord? _liveRecord() {
    if (!mounted) return null;
    final node = context.findAncestorStateOfType<PageCanvasState>()?.controller.page.node(widget.box.boxId);
    return node is BoxRecord ? node : null;
  }

  /// Whether the record still holds what the editor was built from or last
  /// committed: a Cut deletes only then (R1). Its data must be the object the
  /// editor built from or committed (a replacement under the same revision has
  /// another one), and its revision the same where there is one. A record with
  /// no revision is judged by its data alone.
  bool _documentCurrent() {
    final built = _built;
    final live = _liveRecord();
    return _origin != null && built != null && live != null && identical(live.data, built.data) && live.rev == built.rev;
  }

  /// Takes the live record as the one this editor shows (it built from it, or
  /// committed to it).
  void _markBuilt() => _built = _liveRecord();

  /// Seals the input the editor still holds back, as the box is about to close.
  void _sealWaiting() {
    // When a synced body replaced the box since the last build, sealing the old
    // note would write over it. At most the input still in the editor's 10 ms
    // timer is lost then, as on a rebuild.
    if (_canvas != null && !_takeLiveWrap()) return;
    _flushInput.fire();
  }

  /// Whether the record still has the key and body this editor has. A rewrap
  /// not built yet is taken, so that a commit keeps it.
  bool _takeLiveWrap() {
    final live = _liveRecord();
    final data = live?.data;
    if (live == null || data == null) return false;
    if (identical(data, _built?.data)) return true;
    const codec = EncryptedCodec();
    if (live.typeId != codec.typeId || live.dataVersion > codec.dataVersion) return false;
    final EncryptedBoxData now;
    try {
      now = codec.decode(data.decode(), live.dataVersion);
    } on FormatException {
      return false;
    }
    if (now.kid != _kid || now.body != _current.body) return false;
    _current = now;
    return true;
  }

  /// The box's data on the canvas now, or null when the box is gone or this
  /// build doesn't read it.
  EncryptedBoxData? _liveData() {
    final node = _canvas?.page.node(widget.box.boxId);
    return EncryptedModule._keptData(node is BoxRecord ? node : null);
  }

  /// Whether the live record holds the key id and body of [data], what the
  /// editor holds. A commit can end elsewhere: merged with a version the editor
  /// doesn't show yet, or refused. Without a canvas there is nothing to ask.
  bool _liveHolds(EncryptedBoxData data) {
    if (_canvas == null) return true;
    final live = _liveData();
    return live != null && live.kid == data.kid && live.body == data.body;
  }

  /// A new editor generation begins: its copies carry a fresh origin.
  void _beginGeneration() {
    _origin = Object();
    _markBuilt();
  }

  /// The editor generation ends, at once: its waiting copies are cancelled, its
  /// origin is closed, and its end signal fires (dialogs close and clear their
  /// fields, Cuts are revoked, images stop). A copy already sent finishes.
  void _endGeneration() {
    final origin = _origin;
    if (origin == null) return;
    _origin = null;
    _access.cancelCopies(origin: origin);
    _auxiliaryLock.fire();
  }

  @override
  void initState() {
    super.initState();
    _current = widget.box.data;
    _bindCanvas();
    _markBuilt();
    (_live[widget.box.boxId] ??= []).add(this);
    _m.references.feed(_current, pageId: _pageId);
    _access.lockAll.addListener(_onLockAll);
    // A box on an editable canvas opens by itself with the scope's KEK of
    // this run (the next page doesn't ask again); never in a view or an
    // export.
    if (_hiddenNow) {
      // Mounted behind the box Focus view shows: it opens when it is shown.
      _hidden = true;
      _resume = (kid: _current.kid, session: _m.session.generation, firstMount: true);
    } else if (widget.editable && !widget.box.offscreen && _openable) {
      final kek = _m.session.kek(_current.scope, _current.kdf);
      if (kek != null) _openWith(kek);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void dispose() {
    _access.lockAll.removeListener(_onLockAll);
    _canvas?.removeListener(_canvasChanged);
    _resume = null;
    _unlockEpoch++;
    final live = _live[widget.box.boxId];
    if (live != null && (live..remove(this)).isEmpty) _live.remove(widget.box.boxId);
    _drop();
    _auxiliaryLock.dispose();
    _flushInput.dispose();
    for (final node in _retiredAreas) {
      node.dispose();
    }
    _retiredAreas.clear();
    // A closure still alive (a dialog's copy handler) may keep this state; it
    // must not keep the node that kept the editor's tree. A disposed node
    // that was never attached has no context.
    _editorArea.dispose();
    _editorArea = FocusNode()..dispose();
    super.dispose();
  }

  void _onLockAll() {
    // A hidden box is locked already: it must not open again when it is shown.
    _resume = null;
    final unlocking = _unlocking;
    _endUnlocks();
    if (_unlocked) {
      _sealWaiting();
      _lock();
    } else if (unlocking) {
      setState(() {});
    }
    _askForFrames();
  }

  void _askForFrames() {
    // A window that is hidden or paused draws no frames, and the editor stays
    // in the tree until one is drawn: ask for one, and for another, because what
    // was open over the editor is taken off as the editor goes.
    final binding = WidgetsBinding.instance;
    if (binding.framesEnabled) return;
    binding.addPostFrameCallback((_) {
      if (!binding.framesEnabled) binding.scheduleForcedFrame();
    });
    binding.scheduleForcedFrame();
  }

  /// Ends the unlock attempts under way: each one stops at its next step, with
  /// the keys it holds destroyed.
  void _endUnlocks() {
    _unlockEpoch++;
    _unlocking = false;
  }

  // Follows the controller of the canvas the box is on.
  void _bindCanvas() {
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (identical(canvas, _canvas)) return;
    _canvas?.removeListener(_canvasChanged);
    _canvas = canvas;
    canvas?.addListener(_canvasChanged);
    // What was hidden on another page's controller doesn't open on this one.
    _resume = null;
  }

  /// Whether Focus view shows another box. The canvas knows before the binding
  /// does, which only changes with the next build.
  bool get _hiddenNow {
    if (widget.box.hidden) return true;
    final shown = _canvas?.focusViewId;
    return shown != null && shown != widget.box.boxId;
  }

  // Runs as Focus view opens, before any frame. Showing waits for the build,
  // which has the latest record.
  void _canvasChanged() {
    if (!mounted || _hidden || !_hiddenNow) return;
    _hide();
    setState(() {});
    _askForFrames();
  }

  /// Ends this box's editor generation because Focus view shows another box.
  /// Every edit was sealed as it was made; only input the editor still holds
  /// back is committed here, and never [duringBuild].
  void _hide({bool duringBuild = false}) {
    if (_hidden) return;
    _hidden = true;
    _endUnlocks();
    _prompt?.fire();
    final kid = _kid;
    if (!_unlocked || kid == null) return;
    if (!duringBuild) _sealWaiting();
    _resume = (kid: kid, session: _m.session.generation, firstMount: false);
    _lockQuietly();
  }

  /// Opens the box again after Focus view hid it, with the key this run still
  /// holds. It never asks, derives or reads a remembered key.
  void _showAgain() {
    if (!_hidden || _hiddenNow) return;
    _hidden = false;
    final resume = _resume;
    _resume = null;
    if (resume == null || _unlocked || widget.box.offscreen || !_openable) return;
    if (resume.session != _m.session.generation || resume.kid != _current.kid) return;
    if (resume.firstMount && !widget.editable) return;
    final kek = _m.session.kek(_current.scope, _current.kdf);
    if (kek != null) _openWith(kek);
  }

  /// Opens the box with the scope [kek]: unwraps its data key and decrypts its
  /// body. False when [kek] doesn't unwrap it (a wrong passphrase). A body
  /// that doesn't decrypt leaves the box locked with an error, and true.
  bool _openWith(SecretKeyData kek) {
    final SecretKeyData key;
    try {
      key = unwrapDataKey(kek, _current);
    } on SealException {
      return false;
    }
    // The scope's real key opened it: a reference new boxes may join (N3).
    _m.references.verify(_current, pageId: _pageId);
    final body = _current.body;
    if (body == null) {
      const codec = NoteCodec();
      _plain = codec.create();
      _lastJson = jsonEncode(codec.encode(_plain!));
      _inner = _Inner.note;
    } else {
      try {
        _applyInner(openBody(key, body, _current.kid));
      } on SealException {
        key.destroy();
        _error = _damaged;
        return true;
      }
    }
    _dataKey = key;
    _kid = _current.kid;
    _error = null;
    _beginGeneration();
    _m._setUnlocked(this, true);
    _tellCanvas();
    return true;
  }

  static const String _damaged =
      'This box couldn’t be opened: its data is damaged or from another passphrase';

  // What this build can do with the decrypted [inner] body (design B3).
  void _applyInner(Map<String, Object?> inner) {
    final type = inner['type']! as String;
    final version = inner['dataVersion']! as int;
    const codec = NoteCodec();
    // A note newer than this build's codec never reaches decode (the Box API's
    // guarantee, decision 0035): it shows as "Editable on other devices", the
    // same as another type, and its body is not touched.
    if (type == NoteCodec.id && version <= codec.dataVersion) {
      try {
        final note = codec.decode(inner['data'], version);
        _plain = note;
        _lastJson = jsonEncode(codec.encode(note));
        _inner = _Inner.note;
        return;
      } on FormatException {
        // Shown as another type.
      }
    }
    _plain = null;
    _lastJson = null;
    _inner = _Inner.unknown;
  }

  // The text the editor held last is dropped without being saved: the user is told,
  // and nothing of it is shown. After the frame: a lock can come from a build.
  // The wait holds nothing of this box (invariant 3).
  void _tellLost() {
    if (!_notSaved) return;
    _notSaved = false;
    _sayLost(_messenger);
  }

  static void _sayLost(ScaffoldMessengerState? messenger) => WidgetsBinding.instance
    ..addPostFrameCallback((_) => showTypedTextNotice(messenger, message: encryptedTextLostNotice))
    ..ensureVisualUpdate();

  // Drops the plaintext side, overwriting the key bytes Noted owns.
  void _drop() {
    final wasUnlocked = _unlocked;
    _tellLost();
    _plain = null;
    _lastJson = null;
    _dataKey?.destroy();
    _dataKey = null;
    _kid = null;
    _inner = _Inner.note;
    _refocus = false;
    _unlocking = false;
    _unsaved = false;
    // At once, before anything else can run: no copy of this generation is
    // sent after this, whatever the editor still in the tree is asked to do.
    _endGeneration();
    if (wasUnlocked) {
      _m._setUnlocked(this, false);
      _tellCanvas();
      _leaveFocusView(_canvas, widget.box.boxId);
    }
  }

  // Locking closes Focus view. After the frame: a lock can come from a build.
  // Static, so the wait holds nothing of this box (invariant 3).
  static void _leaveFocusView(CanvasController? canvas, String boxId) {
    if (canvas == null || canvas.focusViewId != boxId) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => canvas.leaveFocusView(boxId));
  }

  // Ink that starts in an unlocked box the user is working in is refused: it would
  // be stored readable (0024).
  void _tellCanvas() {
    final id = widget.box.boxId, canvas = _canvas;
    final open = _unlocked
        ? this
        : (_live[id] ?? const []).where((s) => s._unlocked && identical(s._canvas, canvas)).firstOrNull;
    canvas?.setPrivateBox(id, isPrivate: open != null, lock: open?._lockByUser);
  }

  /// Locks this box only: the inner editor (and its undo) goes away, and the
  /// plaintext and the data key are dropped. Nothing is written.
  void _lock({String? error}) {
    _lockQuietly(error: error);
    if (mounted) setState(() {});
  }

  // The box's own Lock button: the box locks and this box's live secure copy is
  // cleared with it, whichever editor generation made it (0010; review R-4).
  // Another box's copy stays (R5).
  void _lockByUser() {
    _resume = null;
    _sealWaiting();
    _lock();
    final page = _pageId;
    // Without a page id the copy of this box cannot be told from another page's:
    // the clipboard is cleared whoever made the copy.
    if (page == null) {
      _access.clearSecureCopy();
    } else {
      _access.clearBoxCopy(boxId: widget.box.boxId, pageId: page);
    }
  }

  // [_lock] without asking for a build, for didUpdateWidget (a build follows).
  void _lockQuietly({String? error}) {
    _drop();
    _canvas?.privateBoxLocked(widget.box.boxId);
    _error = error;
    _generation++;
    _retireEditorArea();
  }

  // The focus node of the editor that is going: a new one takes its place for
  // the next unlock, and the old one is disposed once the frame that removes
  // the editor has run.
  void _retireEditorArea() {
    final old = _editorArea;
    _editorArea = FocusNode(canRequestFocus: false, skipTraversal: true);
    _retiredAreas.add(old);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_retiredAreas.remove(old)) old.dispose();
    });
  }

  @override
  void didUpdateWidget(_EncryptedBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = _canvas;
    _bindCanvas();
    if (!identical(old, _canvas)) {
      old?.setPrivateBox(widget.box.boxId, isPrivate: false);
      _tellCanvas();
    }
    if (_hiddenNow) _hide(duringBuild: true);
    final d = widget.box.data;
    if (identical(d, oldWidget.box.data) || identical(d, _current)) {
      // The data is still what the editor shows: a layout-only change (a drag,
      // a resize, a managed layout move, an undo of one) rebuilds the record
      // with a new rev, and that is a build, not a replacement (R1).
      if (identical(d, _current)) _markBuilt();
      _commitUnsaved();
      return;
    }
    final before = _current;
    _current = d;
    _m.references.feed(d, pageId: _pageId);
    if (!_unlocked) {
      // A damage message was about the data it replaced (review N6).
      _error = null;
      if (_resume?.kid != d.kid) _resume = null;
      return;
    }
    final key = _dataKey!;
    if (d.kid != _kid) {
      // Another box under this id (a reload): its data key isn't this one.
      _lockQuietly();
      return;
    }
    final body = d.body;
    if (body == before.body) {
      // A rewrap, or the same content again: the editor already shows it, and
      // keeps its generation (waiting copies, a Cut, images, dialogs).
      _markBuilt();
      _commitUnsaved();
      return;
    }
    // A new body: the editor is replaced, so its generation ends before the
    // new body is read (R2).
    _endGeneration();
    _unsaved = false;
    _tellLost();
    if (body == null) {
      const codec = NoteCodec();
      _plain = codec.create();
      _lastJson = jsonEncode(codec.encode(_plain!));
      _inner = _Inner.note;
    } else {
      try {
        _applyInner(openBody(key, body, d.kid));
      } on SealException {
        // Never kept on screen to be typed over: locked, nothing committed,
        // the record left as it is.
        _lockQuietly(error: _damaged);
        return;
      }
    }
    _beginGeneration();
    _generation++;
    _refocus = _editorArea.hasFocus;
    if (_refocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _refocus = false);
    }
  }

  /// The commit boundary: the inner editor's note, sealed with this box's own
  /// data key and a fresh nonce, committed as [EncryptedBoxData]. Plaintext
  /// stops here.
  void _sealAndCommit(NoteData note) {
    final key = _dataKey;
    final kid = _kid;
    if (key == null || kid == null) return;
    // A body this build can't fully read is never written over (B3).
    if (_inner != _Inner.note || !widget.editable || widget.box.readOnly) return;
    const codec = NoteCodec();
    _notSaved = true;
    _plain = note;
    final String json;
    final EncryptedBoxData next;
    try {
      json = jsonEncode(codec.encode(note));
      // Unlocking and mounting never re-encrypt.
      if (json == _lastJson) {
        _unsaved = _notSaved = false;
        return;
      }
      if (kDebugMode && debugFailSealing) throw const SealException(SealFailure.format);
      next = _current.withBody(sealBody(key, bodyPlaintext(NoteCodec.id, codec.dataVersion, json), kid));
    } on Object catch (e) {
      // The next edit seals the whole note again. Only the error's type is reported:
      // nothing of the note.
      FlutterError.reportError(
        FlutterErrorDetails(exception: 'Sealing failed: ${e.runtimeType}', library: 'noted_box_encrypted'),
      );
      return;
    }
    _notSaved = false;
    final before = _canvas?.page.node(widget.box.boxId);
    widget.box.commit(next);
    // Locked by what the commit told: nothing of the note is kept.
    if (!identical(_dataKey, key)) return;
    // Refused, or beside a version the editor doesn't show.
    if (!_liveHolds(next)) {
      _unsaved = true;
      _notSaved = identical(_canvas?.page.node(widget.box.boxId), before);
      return;
    }
    _unsaved = false;
    _lastJson = json;
    _current = next;
    // The record now holds what the editor committed (a new `rev`).
    _markBuilt();
  }

  /// Commits what the editor shows when the page refused it and the box is
  /// writable again. After the frame: a commit changes the page.
  void _commitUnsaved() {
    if (!_unsaved || !widget.editable || widget.box.readOnly) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final plain = _plain;
      if (mounted && _unsaved && plain != null) _sealAndCommit(plain);
    });
  }

  /// Whether this build may derive or open this box: not on a build that
  /// can't open encrypted boxes (the web, review B3), and not with key
  /// parameters outside the safe range (review N3).
  bool get _openable => _access.canOpen && _current.kdf.withinBounds;

  /// Unlocks with the scope KEK of this run, a remembered KEK after
  /// biometrics, or the passphrase. A lock all, or Focus view on another box,
  /// during any of its waits ends it, with every key it holds destroyed
  /// (review B1).
  Future<void> _unlockPressed() async {
    if (_unlocking || _unlocked || _hidden || !_openable) return;
    final d = _current;
    final generation = _m.session.generation;
    _selectedBefore = _canvas?.selectedId;
    final epoch = _unlockEpoch;
    bool stop() =>
        !mounted || _unlockEpoch != epoch || _unlocked || _m.session.generation != generation || _current.kid != d.kid;
    final kek = _m.session.kek(d.scope, d.kdf);
    if (kek != null) {
      if (_tryOpen(kek)) return;
      _m.session.remove(d.scope, d.kdf);
    }
    if (_access.canRemember) {
      final stored = await _access.readKek(rememberKeyName(d.scope, d.kdf));
      try {
        if (stop()) return;
        if (stored != null) {
          final ok = await _access.authenticate('Unlock the encrypted box');
          if (stop()) return;
          if (ok) {
            final k = SecretKeyData(Uint8List.fromList(stored), overwriteWhenDestroyed: true);
            if (_tryOpen(k)) {
              _m.session.put(d.scope, d.kdf, k);
              return;
            }
            k.destroy();
          }
        }
      } finally {
        stored?.fillRange(0, stored.length, 0);
      }
    }
    String? error;
    while (true) {
      if (!mounted) return;
      final prompt = _prompt = PromptCancel();
      final PassphraseAnswer? r;
      try {
        r = await showPassphraseDialog(
          context,
          title: 'Unlock',
          message: 'Enter the passphrase for “${_access.scopeLabel(d.scope)}”.',
          canRemember: _access.canRemember,
          error: error,
          cancel: prompt,
        );
      } finally {
        if (identical(_prompt, prompt)) _prompt = null;
      }
      if (r == null || stop()) return;
      setState(() => _unlocking = true);
      // The text is drawn before a derivation that may block (the web).
      await WidgetsBinding.instance.endOfFrame;
      SecretKeyData? k;
      try {
        if (!stop()) k = await _m.deriveKek(r.passphrase, d.kdf);
      } finally {
        if (mounted && _unlockEpoch == epoch) setState(() => _unlocking = false);
      }
      if (k == null) return;
      if (stop()) {
        k.destroy();
        return;
      }
      if (_tryOpen(k)) {
        _m.session.put(d.scope, d.kdf, k);
        if (r.remember && _access.canRemember) {
          final bytes = List<int>.of(k.bytes);
          try {
            await _access.writeKek(rememberKeyName(d.scope, d.kdf), bytes);
          } finally {
            bytes.fillRange(0, bytes.length, 0);
          }
        }
        return;
      }
      k.destroy();
      error = 'Wrong passphrase';
    }
  }

  bool _tryOpen(SecretKeyData kek) {
    var opened = false;
    setState(() {
      opened = _openWith(kek);
    });
    if (opened && _unlocked) WidgetsBinding.instance.addPostFrameCallback((_) => _takeTyping());
    return opened;
  }

  // What was selected when Unlock was pressed: the button selects nothing.
  String? _selectedBefore;

  /// The box was unlocked to go on in: the caret is at the end of its text, as
  /// when Enter opens the note. Not if the user went to something else while the
  /// key was derived, or it locked again.
  void _takeTyping() {
    if (!mounted || !_unlocked || _inner != _Inner.note || !widget.editable || widget.box.readOnly) return;
    final selected = _canvas?.selectedId;
    if (selected != widget.box.boxId && selected != _selectedBefore) return;
    final now = FocusManager.instance.primaryFocus?.context;
    if (now != null && now.findAncestorStateOfType<EditableTextState>() != null) return;
    _editorArea.descendants.where((n) => n.canRequestFocus).firstOrNull?.requestFocus();
  }

  /// The open page's scope, when this box can be rewrapped into it: the box
  /// belongs to another scope, and both scopes are unlocked in this run.
  ScopeReference? _rewrapTarget() {
    if (!_unlocked || _inner != _Inner.note || !widget.editable || widget.box.readOnly) return null;
    final here = _access.scopeOfOpenPage();
    if (here == _current.scope) return null;
    final ref = _m.references[here];
    if (ref == null || _m.session.kek(here, ref.kdf) == null) return null;
    return ref;
  }

  /// "Use this location's passphrase": one commit that changes `scope`, `kdf`
  /// and `wrap` only (0029: a move rewraps only the data key).
  void _rewrap() {
    final ref = _rewrapTarget();
    final key = _dataKey;
    final kid = _kid;
    if (ref == null || key == null || kid == null) return;
    final kek = _m.session.kek(ref.scope, ref.kdf)!;
    final wrap = wrapDataKey(kek, key.bytes, scope: ref.scope, kid: kid, kdf: ref.kdf);
    final next = _current.withWrap(scope: ref.scope, kdf: ref.kdf, wrap: wrap);
    widget.box.commit(next);
    _canvas?.committedView(widget.box.boxId); // the note is the same
    // Refused: the box keeps the passphrase it has.
    if (_canvas != null && _liveData()?.wrap != wrap) return;
    setState(() => _current = next);
    // Merged into a synced body: the editor shows the older one until the next
    // frame, and a Cut is refused until then.
    if (_liveHolds(_current)) _markBuilt();
    _m.references.replace(_current, pageId: _pageId);
  }

  static const String _textRefused = 'This text can’t be copied from an encrypted box';

  void _say(String message) =>
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));

  /// Whether the text went to the secure copy; Cut deletes only when it did.
  // Not async, and the wait is static: a wait that holds this state keeps it
  // (and what it reaches) through a lock or removal (invariant 3).
  Future<bool> _copy(String text, Object origin) {
    // A generation that ended (a lock, a replaced editor) copies nothing, even
    // when the editor it built is still in the tree until the next frame (R2).
    if (!identical(origin, _origin) || !_unlocked) return Future.value(false);
    if (!_access.canCopy) {
      _say('Copying from an encrypted box isn’t available on this device');
      return Future.value(false);
    }
    // Text the system clipboard can't hold whole is never copied, whoever asks
    // (the editor, the link and equation dialogs): a U+0000 ends a Windows
    // clipboard text, and a lone surrogate becomes U+FFFD on the channel.
    if (!textHeldWhole(text)) {
      _say(_textRefused);
      return Future.value(false);
    }
    final page = _pageId;
    if (page == null) return Future.value(false);
    Future<bool> copying;
    try {
      copying = _access.secureCopy(text, origin: origin, boxId: widget.box.boxId, pageId: page);
    } on Object {
      return Future.value(false);
    }
    return _copied(copying);
  }

  static Future<bool> _copied(Future<bool> copying) async {
    try {
      return await copying;
    } on Object {
      return false;
    }
  }

  void _noFiles() => _say('Images and files can’t go in an encrypted box');

  @override
  Widget build(BuildContext context) {
    _showAgain();
    if (widget.box.offscreen || !_unlocked) return _face(context);
    return Column(
      children: [
        SizedBox(height: encryptedHeaderHeight, child: _header(context)),
        Expanded(child: _innerView(context)),
      ],
    );
  }

  Widget _innerView(BuildContext context) {
    final plain = _plain;
    if (_inner == _Inner.unknown || plain == null) {
      return Center(
        child: Text(
          'Editable on other devices',
          key: const ValueKey('enc-other-type'),
          style: NotedTypography.of(context).small.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    // (Never null while unlocked; a closed origin is refused by [_copy].)
    final origin = _origin ?? Object();
    return Focus(
      focusNode: _editorArea,
      child: NoteEditorView(
        key: ValueKey(_generation),
        box: _PlainBox(this, plain, origin),
        editable: widget.editable && _inner == _Inner.note,
        // The copy handler is bound to this generation's origin: once the
        // generation ends, whatever still calls it is refused (R2).
        options: NoteEditorOptions(
          copyHandler: (text) => _copy(text, origin),
          lockSignal: _auxiliaryLock,
          flushSignal: _flushInput,
          privateInput: true,
          documentCurrent: () => identical(origin, _origin) && _documentCurrent(),
          cutRefused: () => _say('Only text can be cut from an encrypted box'),
          cutStale: () => _say('The note changed. Cut again.'),
          textRefused: () => _say(_textRefused),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final colors = NotedColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final m = NotedMetrics.of(context);
    final muted = scheme.onSurfaceVariant;
    final target = _rewrapTarget();
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: m.space2),
      child: Row(
        children: [
          Container(
            key: const ValueKey('enc-box-label'),
            padding: EdgeInsets.symmetric(horizontal: m.space2, vertical: 1),
            decoration: BoxDecoration(color: colors.surfaceHover, borderRadius: m.borderSm),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_open_rounded, size: m.icon - 4, color: muted),
                SizedBox(width: m.space1),
                Text('Encrypted', style: type.label.copyWith(color: muted)),
              ],
            ),
          ),
          SizedBox(width: m.space2),
          Expanded(
            // With a rewrap on offer, its button takes the room of the scope
            // label (a narrow box can't show both).
            child: target == null
                ? Text(
                    _access.scopeLabel(_current.scope),
                    key: const ValueKey('enc-scope'),
                    overflow: TextOverflow.ellipsis,
                    style: type.small.copyWith(color: muted),
                  )
                : Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      key: const ValueKey('enc-rewrap'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 24),
                        padding: EdgeInsets.symmetric(horizontal: m.space2),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _rewrap,
                      child: const Text(
                        'Use this location’s passphrase',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
          ),
          Tooltip(
            message: 'Lock this box',
            child: IconButton(
              key: const ValueKey('enc-lock'),
              iconSize: m.icon - 2,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 24, height: 24),
              onPressed: _lockByUser,
              icon: Icon(Icons.lock_rounded, color: muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _face(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final m = NotedMetrics.of(context);
    final muted = scheme.onSurfaceVariant;
    final here = widget.box.offscreen ? _current.scope : _access.scopeOfOpenPage();
    final label = _access.scopeLabel(_current.scope);
    final scopeText = here == _current.scope ? label : 'Passphrase of $label';
    // Why this build won't open it, if it won't (B3, N3).
    final notHere = !_access.canOpen
        ? 'Open this box in the desktop or mobile app'
        : !_current.kdf.withinBounds
        ? 'This box can’t be opened on this device: its key settings are outside the safe range'
        : null;
    final error = notHere ?? _error;
    return Padding(
      key: const ValueKey('enc-locked'),
      padding: EdgeInsets.symmetric(horizontal: m.space2),
      child: Row(
        children: [
          Icon(Icons.lock_rounded, size: m.icon, color: muted),
          SizedBox(width: m.space2),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(encryptedSnapshot, style: type.body, overflow: TextOverflow.ellipsis),
                Text(
                  _unlocking ? 'Unlocking…' : (error ?? scopeText),
                  key: ValueKey(
                    _unlocking
                        ? 'enc-unlocking'
                        : notHere != null
                        ? 'enc-not-here'
                        : (error != null ? 'enc-damaged' : 'enc-face-scope'),
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: type.small.copyWith(color: error != null ? scheme.error : muted),
                ),
              ],
            ),
          ),
          if (!widget.box.offscreen && !_unlocking && notHere == null)
            TextButton(
              key: const ValueKey('enc-unlock'),
              onPressed: _unlockPressed,
              child: const Text('Unlock'),
            ),
        ],
      ),
    );
  }
}

/// The inner note editor's view of the box: the decrypted note, in the box
/// minus the header strip. Its commit seals; it has no find, no attachments
/// and takes no files (design: `_PlainBox`).
final class _PlainBox implements BoxContext<NoteData> {
  _PlainBox(this._s, this.data, this._origin);

  final _EncryptedBoxState _s;

  /// The generation this editor belongs to. Once it ended, the editor changes
  /// nothing: the box may be open again with another editor.
  final Object _origin;

  bool get _live => identical(_origin, _s._origin);

  BoxContext<EncryptedBoxData> get _b => _s.widget.box;

  static final ValueNotifier<BoxFind?> _noFind = ValueNotifier<BoxFind?>(null);

  @override
  String get boxId => _b.boxId;

  /// The note as of this build: the editor tells its own edits from outside
  /// changes by comparing this with the one of the previous build.
  @override
  final NoteData data;

  @override
  Rect get bounds {
    final r = _b.bounds;
    return Rect.fromLTWH(r.left, r.top, r.width, math.max(0, r.height - encryptedHeaderHeight));
  }

  @override
  bool get readOnly => _b.readOnly || _s._inner != _Inner.note;

  @override
  bool get autoHeight => _b.autoHeight;

  @override
  bool get autofocus => _b.autofocus || _s._refocus;

  @override
  void commit(NoteData data) {
    if (_live) _s._sealAndCommit(data);
  }

  /// Find on page never looks inside an encrypted box.
  @override
  ValueListenable<BoxFind?> get find => _noFind;

  @override
  void requestBounds(Rect bounds) {
    if (!_live) return;
    _b.requestBounds(
      Rect.fromLTWH(bounds.left, bounds.top, bounds.width, bounds.height + encryptedHeaderHeight),
    );
  }

  @override
  AttachmentStore? get attachments => null;

  @override
  void insertFilesBeside(List<IncomingFile> files) => _s._noFiles();

  @override
  bool get offscreen => _b.offscreen;
}
