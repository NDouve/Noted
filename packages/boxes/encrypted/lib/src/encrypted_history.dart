// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'encrypted_module.dart';

/// Said when a passphrase change took steps from Undo and Redo: the page's or the editor's.
const String encryptedHistoryEndedNotice =
    'Changing the passphrase cleared this box’s earlier edits and conflict choices from Undo and Redo.';

/// What the box's editor is to the record on the page: whether it is the editor of
/// it, which wrap the record has, and where a passphrase change ends the history.
extension _EncryptedHistory on _EncryptedBoxState {
  /// Whether the record still has the key and body this editor has. A rewrap
  /// not built yet is taken, so that a commit keeps it, and ends the editor's steps.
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
    final was = _current;
    _current = now;
    _wrapTaken(was);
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

  /// The open page's scope, when this box can be rewrapped into it: the box
  /// belongs to another scope, and both scopes are unlocked in this run.
  /// Not without a canvas: nothing there can end the history.
  ScopeReference? _rewrapTarget() {
    if (_canvas == null || !_unlocked || _inner != _Inner.note || !widget.editable || widget.box.readOnly) return null;
    final here = _access.scopeOfOpenPage();
    if (here == _current.scope) return null;
    final ref = _m.references[here];
    if (ref == null || _m.session.kek(here, ref.kdf) == null) return null;
    return ref;
  }

  /// "Use this location's passphrase": one commit that changes `scope`, `kdf`
  /// and `wrap` only (0029: a move rewraps only the data key). Undo and Redo of the
  /// box's content end with it, so the old passphrase can't come back.
  void _rewrap() {
    _sealWaiting();
    final ref = _rewrapTarget();
    final key = _dataKey;
    final kid = _kid;
    if (ref == null || key == null || kid == null) return;
    final kek = _m.session.kek(ref.scope, ref.kdf)!;
    final wrap = wrapDataKey(kek, key.bytes, scope: ref.scope, kid: kid, kdf: ref.kdf);
    final next = _current.withWrap(scope: ref.scope, kdf: ref.kdf, wrap: wrap);
    final was = _current;
    widget.box.commitEndingContentHistory(next);
    final pageStepsLost = _canvas?.takeEndedContentHistory(widget.box.boxId) ?? false;
    // Refused: the box keeps the passphrase it has.
    if (_liveData()?.wrap != wrap) return;
    _show(next);
    _wrapTaken(was, pageStepsLost: pageStepsLost);
    // Merged into a synced body: the editor shows the older one until the next
    // frame, and a Cut is refused until then.
    if (_liveHolds(_current)) _markBuilt();
    _m.references.replace(_current, pageId: _pageId);
  }

  /// The editor goes on under the wrap of [_current], [was] before: what was typed
  /// under another one is no longer in its Undo and Redo. Its text, caret, copies
  /// and generation stay. Says so, once, when the editor or the page
  /// ([pageStepsLost]) lost a step.
  void _wrapTaken(EncryptedBoxData was, {bool pageStepsLost = false}) {
    final now = _current;
    _editorStepsLost = false;
    if (was.wrap != now.wrap || was.scope != now.scope || was.kdf != now.kdf || was.kid != now.kid) _clearSteps.fire();
    if (pageStepsLost || _editorStepsLost) _sayHistoryEnded(_messenger);
  }

  // After the frame: a synced change comes in a build. Static, so the wait holds
  // nothing of this box (invariant 3). Long, so it stays and can be closed.
  static void _sayHistoryEnded(ScaffoldMessengerState? messenger) => WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      if (messenger == null || !messenger.mounted) return;
      messenger.showSnackBar(
        const SnackBar(
          content: Text(encryptedHistoryEndedNotice),
          duration: Duration(seconds: 20),
          showCloseIcon: true,
        ),
      );
    })
    ..ensureVisualUpdate();

  /// Whether the text on the screen is this box's on [canvas] now: unlocked, shown,
  /// and made from what the page holds ([BoxModule.privateEditor]). A sync that
  /// brought another body ends that at once, before the frame that follows it.
  bool _isPrivateOn(CanvasController canvas) {
    if (!mounted || !identical(_canvas, canvas) || !_unlocked || _origin == null || _hidden || _hiddenNow) return false;
    final live = _liveData();
    return live != null && live.kid == _kid && live.body == _current.body;
  }
}
