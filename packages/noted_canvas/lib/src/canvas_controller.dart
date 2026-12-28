// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show scheduleMicrotask;
import 'dart:collection' show UnmodifiableListView;
import 'dart:ui' show AppLifecycleState, Rect;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:noted_core/noted_core.dart';

import 'commit_over.dart';
import 'editor_focus_hold.dart';
import 'file_taker.dart';
import 'editor_history.dart';
import 'module_registry.dart';
import 'page_ai_merge.dart' show MergeSource;
import 'page_boxes.dart';

/// Default size of a box created by clicking the canvas.
const double newBoxWidth = 360;
const double newBoxHeight = 40;

/// Smallest size the user can resize a box to.
const double minBoxWidth = 60;
const double minBoxHeight = 24;

/// The state of one open page: its model, selection, gestures and page-level
/// undo.
///
/// Listeners are notified when anything the canvas draws changes. Content
/// commits don't notify, because the box that made the edit already shows
/// it; they only call [onChanged] so the page can be saved.
class CanvasController extends ChangeNotifier {
  CanvasController(
    NotedPage page,
    this.modules, {
    this.onChanged,
    this.deviceName,
    int Function()? clock,
    bool readOnly = false,
  }) : _page = page,
       // ignore: prefer_initializing_formals
       _readOnly = readOnly,
       _clock = clock ?? _systemClock;

  static int _systemClock() => DateTime.now().millisecondsSinceEpoch;

  final ModuleRegistry modules;

  /// This computer's name. Content written here is stamped with it and the
  /// time (`noted.device`, `noted.at`); null means don't stamp.
  final String? deviceName;

  final int Function() _clock;

  int? get _stampTime => deviceName == null ? null : _clock();

  /// Called after every change to the page model, for autosave.
  final void Function(NotedPage page)? onChanged;

  /// Called when undo or redo ([redo]) was refused because an outside change
  /// altered what the step would have put back. The app shows a notice.
  void Function(bool redo)? onHistoryRefused;

  // Boxes' settings are never an undo step (0239): see BoxSettingsGraft.
  late final PageHistory _history = PageHistory(
    settings: CodecBoxSettingsGraft(modules.codecs, disallowed: () => _disallowed),
  );
  // Marks for steps recorded after their "before" was captured: the open
  // gesture's, and the open tool session's (the earliest, if nested).
  int? _gestureMark;
  int? _toolMark;
  NotedPage _page;
  String? _selectedId;
  final List<String> _multi = [];
  String? _editingId;
  String? _autofocusId;
  String? _gestureId;
  Bounds? _gestureStart;
  bool _gestureStartFixed = false;
  bool _gestureFixesHeight = false;
  int _toolSessions = 0;
  bool _disposed = false;
  bool _readOnly;

  // Managed layout: a reflow that waited for an interaction to end, and the
  // boxes whose next measurement may shrink their height (see requestBounds).
  bool _reflowPending = false;
  final Set<String> _mayShrink = {};

  NotedPage get page => _page;

  /// The page's boxes for a module that reads another box (Box API 0.34).
  PageBoxes get boxes => _boxes ??= PageBoxes(this);
  PageBoxes? _boxes;

  /// The host's hold on the editor's focus (an app menu). Host only: the
  /// app calls `hold` and `release`; modules read [editorFocusHeld].
  final EditorFocusHold editorFocusHold = EditorFocusHold();

  /// While true, the host has moved focus away from a box's editor for a
  /// moment (an app menu) and will give it back. Keep the editor mounted and
  /// its selection: save the selection when this becomes true, and restore it
  /// when the editor regains focus while it is still true.
  ValueListenable<bool> get editorFocusHeld => editorFocusHold.held;

  /// The undo history of the editor the user is in, which Undo and Redo use
  /// before the page's (Box API 0.31, additive).
  final EditorHistorySlot editorHistory = EditorHistorySlot();

  Set<String> _disallowed = const {};

  /// The box types the open page disallows (module availability per page,
  /// 0111). A box of such a type is never decoded or re-encoded here: edits,
  /// tools and focus-loss cleanup skip it, and undo and redo stop at a step
  /// that would change its content. The notebook, which owns the open page's
  /// controller, is the one that sets this. Setting a different set notifies
  /// the listeners.
  Set<String> get disallowedTypes => _disallowed;
  set disallowedTypes(Set<String> value) {
    if (_disposed) return;
    // Called again by a commit below: the newest set is the one applied.
    if (_disallowedNext != null) {
      _disallowedNext = value;
      return;
    }
    if (setEquals(_disallowed, value)) return;
    var next = value;
    final stops = _draftBoxesOf(value.difference(_disallowed));
    if (stops.isNotEmpty) {
      // The box in Focus view, or one with an open editor, stops being
      // editable: what was typed in it goes in the page now, because [commit]
      // refuses once the set applies.
      _disallowedNext = value;
      try {
        _commitEditorsOf(stops);
      } finally {
        next = _disallowedNext!;
        _disallowedNext = null;
      }
      if (_disposed) return;
    }
    _disallowed = Set.unmodifiable(next);
    _blockedCache = null;
    _pruneMulti();
    _notify();
  }

  Set<String>? _disallowedNext;

  Set<String> _fileDisallowed = const {};

  /// The box types the saved files disallow for the open page (see
  /// [fileDisallowedBoxTypes]). The reflow never moves a box of such a type
  /// and a layout step on one can't be undone or redone (0166). The notebook
  /// sets it; it doesn't depend on module switches.
  Set<String> get fileDisallowedTypes => _fileDisallowed;
  set fileDisallowedTypes(Set<String> value) {
    if (_disposed || setEquals(_fileDisallowed, value)) return;
    _fileDisallowed = Set.unmodifiable(value);
    _blockedCache = null;
    // A type allowed again makes its boxes movable: settle them now.
    reflow();
    _boxes?.pageChanged(); // the reflow tells only of what it moved
  }

  Set<String>? _blockedCache;
  // What undo and redo stop at: the disallowed types, whichever way known.
  Set<String> get _blocked => _blockedCache ??= {..._disallowed, ..._fileDisallowed};

  /// A read-only controller shows its page but never changes it: every
  /// mutation (creating, editing, moving, resizing, deleting, undo, conflict
  /// resolution, renaming) is ignored and [onChanged] is never called, so the
  /// page is never saved. Changes made by someone else ([applyExternal]) are
  /// still shown. Switching to read-only drops any gesture or editing state in
  /// progress; a draft of an open editor ([addEditorCommit]) goes in the page
  /// first, because [commit] refuses once it is read-only. Changing it notifies
  /// the listeners.
  bool get readOnly => _readOnly;
  set readOnly(bool value) {
    if (_disposed) return;
    // Called again by a commit below: the newest value is the one applied.
    if (_readOnlyNext != null) {
      _readOnlyNext = value;
      return;
    }
    if (_readOnly == value) return;
    if (value && hasOpenEditorCommits) {
      _readOnlyNext = value;
      try {
        commitOpenEditors();
      } finally {
        value = _readOnlyNext!;
        _readOnlyNext = null;
      }
      if (_disposed || _readOnly == value) return;
    }
    _readOnly = value;
    if (value) {
      _editingId = null;
      _autofocusId = null;
      _gestureId = null;
      _gestureStart = null;
      _closeGestureMark();
      _multi.clear();
    }
    _notify(); // the canvas ends a running tool here, which can still record its step
    if (value) _closeToolMark(); // _toolSessions is left as it is
  }

  bool? _readOnlyNext;

  void _closeGestureMark() {
    final m = _gestureMark;
    if (m == null) return;
    _gestureMark = null;
    _history.closeMark(m);
  }

  void _closeToolMark() {
    final m = _toolMark;
    if (m == null) return;
    _toolMark = null;
    _history.closeMark(m);
  }

  /// The box with the selection frame.
  String? get selectedId => _selectedId;

  /// The boxes selected together, in the order they were added: empty, or two
  /// or more (one box is [selectedId]). Transient: never saved, not in Undo.
  /// While two or more are selected [selectedId] is null and the commands that
  /// change a selected box are off. Read-only for modules; the host changes it
  /// with [toggleMulti] and [clearMulti].
  List<String> get multiSelection => UnmodifiableListView(_multi);

  /// Whether [toggleMulti] would act on box [id]: the page can be changed, no
  /// box is being edited (the editor is never closed to make room), and [id]
  /// is a box this device can run on this page. Host only.
  bool canToggleMulti(String id) {
    if (_disposed || _readOnly || _editingId != null || isInteracting || _focusViewId != null) return false;
    final box = _page.node(id);
    return box is BoxRecord &&
        !_disallowed.contains(box.typeId) &&
        modules.codecs.codecFor(box.typeId) != null;
  }

  /// Adds box [id] to the multi-selection, or removes it. The selected box, if
  /// any, joins first. Refused (false, nothing changes) when [canToggleMulti]
  /// is false. Host only.
  bool toggleMulti(String id) {
    if (!canToggleMulti(id)) return false;
    final members = _multi.isNotEmpty
        ? [..._multi]
        : [if (_selectedId case final s? when canToggleMulti(s)) s];
    if (!members.remove(id)) members.add(id);
    _setMulti(members);
    return true;
  }

  /// Empties the multi-selection. Host only.
  void clearMulti() {
    if (_multi.isEmpty) return;
    _multi.clear();
    _notify();
  }

  /// Puts back a multi-selection that [ids] held, for a menu choice that was
  /// refused. Ids that are gone or not allowed are dropped; nothing changes
  /// while a box is being edited or if fewer than two remain. Host only.
  void restoreMulti(List<String> ids) {
    if (_disposed || _readOnly || _editingId != null) return;
    final kept = [
      for (final id in ids)
        if (canToggleMulti(id)) id,
    ];
    if (kept.length >= 2) _setMulti(kept);
  }

  // Keeps the rule that the set holds none or two or more boxes: one box left
  // is the ordinary selection.
  void _setMulti(List<String> members) {
    _multi.clear();
    if (members.length >= 2) {
      _multi.addAll(members);
      _selectedId = null;
    } else {
      _selectedId = members.isEmpty ? null : members.single;
    }
    _notify();
  }

  // Drops ids that are gone or no longer allowed. Does not notify.
  void _pruneMulti() {
    if (_multi.isEmpty) return;
    final kept = [
      for (final id in _multi)
        if (_page.node(id) case final BoxRecord b when !_disallowed.contains(b.typeId)) id,
    ];
    if (kept.length == _multi.length) return;
    _multi.clear();
    if (kept.length >= 2) {
      _multi.addAll(kept);
    } else if (kept.length == 1) {
      _selectedId = kept.single;
    }
  }

  String? _focusViewId;

  /// The box shown over the whole canvas area for editing (Focus view, Box
  /// API 0.27), or null. Transient: never saved, not in Undo. While it is set
  /// the canvas shows this box only, and a module's canvas tools act on no
  /// other box. Listeners are told when it changes.
  String? get focusViewId => _focusViewId;

  /// Whether [enterFocusView] would show box [id]: a box this device can run
  /// on this page (its module is on, its type is allowed, and its codec reads
  /// the stored data version). A sealed box and a read-only page qualify: they
  /// show the read-only view.
  bool canFocusView(String id) {
    if (_disposed) return false;
    final box = _page.node(id);
    if (box is! BoxRecord || _disallowed.contains(box.typeId)) return false;
    if (modules.moduleFor(box.typeId) == null) return false;
    final codec = modules.codecs.codecFor(box.typeId);
    return codec != null && box.dataVersion <= codec.dataVersion;
  }

  /// Shows box [id] in Focus view and selects it alone. The page, the box and
  /// the undo history don't change and [onChanged] isn't called. Returns false,
  /// changing nothing, when [canFocusView] is false or a drag, a resize or a
  /// tool is under way.
  bool enterFocusView(String id) {
    if (isInteracting || !canFocusView(id)) return false;
    if (_focusViewId == id) return true;
    _focusViewId = id;
    _selectedId = id;
    _multi.clear();
    _notify();
    return true;
  }

  /// Ends Focus view. With [id], only if that is the box shown. The box's
  /// editor, its caret and its draft stay as they are.
  void leaveFocusView([String? id]) {
    if (_focusViewId == null || (id != null && id != _focusViewId)) return;
    _focusViewId = null;
    _notify();
  }

  /// The box whose editor has keyboard focus.
  String? get editingId => _editingId;

  // Each box with private text here, and what its own Lock button runs.
  final Map<String, VoidCallback?> _privateBoxes = {};
  final Set<String> _openedPrivateBoxes = {};
  final ValueNotifier<int> _privateBoxChanges = ValueNotifier(0);

  /// Tells that [openedPrivateBoxes] may have changed, in a build too: a listener
  /// waits for the end of the frame. Host only.
  Listenable get privateBoxChanges => _privateBoxChanges;

  void _privateBoxesChanged() {
    if (!_disposed) _privateBoxChanges.value++;
  }

  /// The boxes with private text (unlocked encrypted boxes) that the user is
  /// working in: clicked or edited since they were unlocked, with no click
  /// elsewhere after it. Only a lock ([privateBoxLocked]) and a click outside a box
  /// ([leavePrivateBoxes]) end it: no key, tool or other box does, and a box that
  /// comes back (an undo) is still opened. In memory only. Ink that starts in one
  /// would be stored readable, so the canvas refuses it (0024). Host only.
  Set<String> get openedPrivateBoxes => _openedPrivateBoxes.where(_privateBoxes.containsKey).toSet();

  /// A module tells whether box [id] shows private text here. Only
  /// [privateBoxChanges] tells of it, so it may be called in a build. [lock] is what
  /// the box's own Lock button runs. Host only.
  void setPrivateBox(String id, {required bool isPrivate, VoidCallback? lock}) {
    if (isPrivate) {
      _privateBoxes[id] = lock;
    } else {
      _privateBoxes.remove(id);
    }
    _privateBoxesChanged();
  }

  /// Box [id] was locked, not only taken off the screen. Host only.
  void privateBoxLocked(String id) {
    if (_openedPrivateBoxes.remove(id)) _privateBoxesChanged();
  }

  /// Presses the Lock button of box [id]: nothing if the box is locked or gone.
  /// Host only.
  void lockPrivateBox(String id) => _privateBoxes[id]?.call();

  /// The user clicked into box [id]: nothing if it has no private text. Host only.
  void openPrivateBox(String id) {
    if (_privateBoxes.containsKey(id)) _openedPrivateBoxes.add(id);
  }

  /// The user clicked where only [except] are. A box that still has the caret isn't
  /// left. Host only.
  void leavePrivateBoxes({required Set<String> except}) {
    _openedPrivateBoxes.removeWhere((id) => !except.contains(id) && id != _editingId);
    _privateBoxesChanged();
  }

  /// A box being dragged or resized. Page bounds don't change until the
  /// gesture ends (0016).
  bool get isInteracting => _gestureId != null || _toolSessions > 0;

  bool get canUndo => _history.canUndoOn(_page, blockedTypes: _blocked);
  bool get canRedo => _history.canRedoOn(_page, blockedTypes: _blocked);

  /// Returns true once for a box that was just created, so its editor takes
  /// focus.
  bool takeAutofocus(String id) {
    if (_autofocusId != id) return false;
    _autofocusId = null;
    return true;
  }

  /// Creates a box of the default type with its top-left corner at [at].
  /// Throws a [StateError] on a read-only controller.
  BoxRecord createBoxAt(Bounds at) {
    if (_readOnly) throw StateError('The page is read-only.');
    final codec = modules.defaultModule.codec;
    // On a managed page a click-created note gets a layout: the area from the
    // click's x and its place in the flow from the click's y.
    final managed = _page.meta.isManaged;
    final area = LayoutArea.fromX(at.x);
    var box = createBox(
      codec,
      managed
          ? Bounds(area.x, at.y, area.width, newBoxHeight)
          : Bounds(at.x, at.y, newBoxWidth, newBoxHeight),
      device: deviceName,
      at: _stampTime,
    );
    if (managed) {
      box = box.withRawLayout(
        BoxLayout(area: area, order: orderKeyForY(_page, at.y)).toRaw(),
      );
    }
    _history.record(PageChange.added(box.id));
    _focusViewId = null;
    _selectedId = box.id;
    _multi.clear();
    _autofocusId = box.id;
    _set(_page.insertNode(box));
    return box;
  }

  /// Selects box [id] alone (or nothing), which also ends a multi-selection.
  /// In Focus view the box shown stays the selected one: selecting nothing does
  /// nothing, and selecting another box ends Focus view.
  void select(String? id) {
    if (_focusViewId != null) {
      if (id == null) return;
      if (id != _focusViewId) _focusViewId = null;
    }
    if (_selectedId == id && _multi.isEmpty) return;
    _selectedId = id;
    _multi.clear();
    _notify();
  }

  /// Reports that a box's editor gained or lost keyboard focus. A box that
  /// loses focus while empty is discarded, but not while an editor in it holds
  /// a draft ([addEditorCommit] with its id): then when the last one ends.
  void setEditing(String id, bool focused) {
    if (_disposed) return;
    if (focused) {
      if (id != _focusViewId) _focusViewId = null;
      _editingId = id;
      _selectedId = id;
      openPrivateBox(id);
      _multi.clear();
      _notify();
      return;
    }
    // Another box may already have reported gaining focus, so don't assume
    // this box is still the one being edited.
    if (_editingId == id) _editingId = null;
    if (_readOnly) {
      _notify();
      return;
    }
    // An editor that still holds a draft, or whose session is still open, keeps
    // the box: it goes when that ends, after the editor recorded its steps.
    if (_editorCommits.containsValue(id)) {
      _leftWithDraft.add(id);
      _notify();
    } else if (_isEmpty(id)) {
      _discard(id);
    } else {
      _notify();
    }
  }

  // Boxes that lost the keyboard while an editor in them held a draft. One that
  // an outside change empties leaves it: that is not for this device to delete.
  final Set<String> _leftWithDraft = {};

  void _discard(String id) {
    final next = _history.discardEmpty(id, _page, modules.codecs, isEmpty: _isEmptyBox);
    if (_selectedId == id) _selectedId = null;
    _set(next);
  }

  // The last draft in [id], a box without the keyboard, ended a frame ago.
  void _draftsEndedIn(String id) {
    if (_disposed || _editorCommits.containsValue(id) || !_leftWithDraft.remove(id)) return;
    if (!_readOnly && _editingId != id && _isEmpty(id)) _discard(id);
  }

  /// Saves new content for box [id] through its codec. Returns the updated
  /// record, or null if the box is gone, sealed or saved at a newer data
  /// version than its codec reads (nothing changes).
  ///
  /// A box that an outside change took off the page in this frame is put back
  /// with [data], flagged as an edit against a deletion ([applyExternal]).
  ///
  /// An edit ends Redo of the steps on the box's content. [isEdit] false: what the
  /// box says stays the same (the text file's save). A module that commits through
  /// its box context tells of it with [committedView].
  BoxRecord? commit(String id, Object? data, {bool isEdit = true}) {
    _lastCommit = null;
    if (_readOnly) return null;
    final box = _page.node(id);
    if (box == null) return _commitRemoved(id, data);
    if (box is! BoxRecord || box.isSealed || _disallowed.contains(box.typeId)) return null;
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null || box.dataVersion > codec.dataVersion) return null;
    final next = commitBox(box, codec, data, device: deviceName, at: _stampTime);
    _mayShrink.add(id);
    _boxes?.handOver(next, codec, data);
    _replacedOutside.remove(id);
    moduleEditsOf(this)[id] = next;
    if (isEdit && next.data != box.data) {
      _history.endRedo(id);
    } else {
      _history.keptRedo();
      if (!isEdit) _history.reworked(box, next);
    }
    _lastCommit = (was: box, now: next);
    _page = _page.replaceNode(next);
    _boxes?.changedHere();
    _tellChanged();
    return next;
  }

  // Null once its module has told what it was.
  ({BoxRecord was, BoxRecord now})? _lastCommit;

  /// For a module, right after a commit of box [id] that was no edit of its content
  /// (the view it shows, a zoom, a measurement): Redo stays as it was. [show] makes
  /// the same change in other data of the box, so a redo doesn't bring the old view
  /// back.
  void committedView(String id, {Object? Function(Object? data)? show}) {
    final last = _lastCommit;
    _lastCommit = null;
    if (last == null || !identical(last.now, _page.node(id))) return;
    _history
      ..resumeRedo()
      ..reworked(last.was, last.now);
    if (show != null) _history.reshown(id, (box) => _shownAs(box, last.now, show));
  }

  BoxRecord _shownAs(BoxRecord box, BoxRecord now, Object? Function(Object? data) show) {
    if (box.isSealed || box.typeId != now.typeId || _blocked.contains(box.typeId)) return box;
    final live = modules.codecs.resolve(box);
    if (live is! LiveBox) return box;
    final next = commitBox(box, live.codec, show(live.data));
    return next.data == box.data ? box : next;
  }

  /// For a module with an undo history of its own (the note), after each of its
  /// commits: whether that commit was made before the module was built with an
  /// outside change of box [id]. Then one undo step gives the other version back
  /// exactly, as after an [editBox], and the module drops its own steps, which were
  /// made before that change. The step isn't undone over anything typed since: a
  /// later commit that is no edit (a measurement) is told with [isEdit] false.
  bool recordEditOver(String id, {bool isEdit = true}) {
    final over = editsOverOf(this)[id];
    final now = _page.node(id);
    if (over == null || now is! BoxRecord || now.isSealed || !over.isOpen) {
      if (!isEdit) committedView(id);
      _lastCommit = null;
      return false;
    }
    _lastCommit = null;
    over.result = now;
    final step = over.step;
    if (step != null) _history.forget(step);
    // Refused once a version was recorded in between, which it would drop.
    final left = over.hasMoreVersions ? now.withoutConflicts() : now;
    _history.record(over.step = PageChange.replaced(over.theirs, over: left, same: _isSameVersion));
    return true;
  }

  // Whether two versions of a box say the same, recorded versions included. Its
  // settings are never an undo step (0239), nor is where it is.
  bool _isSameVersion(BoxRecord a, BoxRecord b) {
    if (a.typeId != b.typeId || a.isSealed != b.isSealed || a.noted['conflicts']?.text != b.noted['conflicts']?.text) return false;
    bool sameData(BoxRecord x) => x.data == b.data || jsonSame(x.data?.decode(), b.data?.decode());
    if (sameData(a)) return true;
    final grafted = _history.settings?.graft(a, b);
    return grafted != null && sameData(grafted);
  }

  // [page] is about to replace the page. A box typed in over an outside change
  // that its module isn't built with yet: what changed around its content since is
  // the other device's too, so an undo gives it back with that.
  void _noteAroundEdits(NotedPage page) {
    editsOverOf(this).forEach((id, over) {
      final was = _page.node(id), next = page.node(id);
      if (!over.isOpen || was is! BoxRecord || next is! BoxRecord || identical(was, next)) return;
      if (was.data != next.data) return; // the next key is typed over this one
      if (was.noted['conflicts']?.text != next.noted['conflicts']?.text) over.hasMoreVersions = true;
      if (was.bounds != next.bounds || was.fixedHeight != next.fixedHeight) {
        over.theirs = over.theirs.withBounds(next.bounds).withFixedHeight(next.fixedHeight);
      }
      if (was.rawLayout != next.rawLayout) over.theirs = over.theirs.withRawLayout(next.rawLayout);
      if (was.rawLabel != next.rawLabel && !over.theirs.isSealed) over.theirs = over.theirs.withRawLabel(next.rawLabel);
    });
  }

  // The boxes [applyExternal] took off the page, each with the page that had it,
  // until the frame that stops showing them ends, or the app is hidden. A module
  // still on screen until then can commit what was typed. A box deleted here is
  // never among them.
  final Map<String, NotedPage> _removedOutside = {};

  static bool get _isAppHidden => switch (SchedulerBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached => true,
    AppLifecycleState.resumed || AppLifecycleState.inactive || null => false,
  };

  void _noteRemoved(NotedPage before, NotedPage after) {
    if (!hasListeners) return; // no canvas shows the page
    final gone = [
      for (final n in before.nodes)
        if (n is BoxRecord && after.node(n.id) == null) n.id,
    ];
    // Hidden: nobody types, and the open drafts were committed.
    if (gone.isEmpty || _isAppHidden) return;
    for (final id in gone) {
      _removedOutside[id] = before;
    }
    void forget(Duration _) {
      for (final id in gone) {
        if (identical(_removedOutside[id], before)) _removedOutside.remove(id);
      }
    }

    final binding = SchedulerBinding.instance;
    // Called during a build, the canvas may drop the box only in the next frame.
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) => binding.addPostFrameCallback(forget));
    } else {
      binding.addPostFrameCallback(forget);
    }
  }

  // The versions of a box replaced other than by its module in this frame, oldest
  // first, for an [editBox] made from one of them. The module's next build, in the
  // frame, hands it the new one.
  final Map<String, List<BoxRecord>> _replacedOutside = {};

  /// How many versions of replaced boxes are remembered.
  @visibleForTesting
  int get debugReplacedVersions => _replacedOutside.values.fold(0, (sum, was) => sum + was.length);

  void _noteReplaced(NotedPage before, NotedPage after) {
    if (!hasListeners) return; // no canvas shows the page
    final noted = <String, List<BoxRecord>>{};
    for (final n in before.nodes) {
      if (n is! BoxRecord || n.isSealed) continue;
      final now = after.node(n.id);
      if (identical(now, n) || now is! BoxRecord) continue;
      if (!now.isSealed && now.typeId == n.typeId && now.dataVersion == n.dataVersion && now.data == n.data) continue;
      // Hidden, no frame ends the memory: the first version, which the module
      // still shows, is enough.
      if (_isAppHidden && _replacedOutside.containsKey(n.id)) continue;
      noted[n.id] = (_replacedOutside[n.id] ??= [])..add(n);
    }
    // A box that is back may have been deleted here in this frame: its module, still
    // on screen, shows a version no page holds now ([_madeFrom]).
    for (final n in after.nodes) {
      if (n is! BoxRecord || n.isSealed || before.node(n.id) != null) continue;
      if (_isAppHidden && _replacedOutside.containsKey(n.id)) continue;
      noted[n.id] = (_replacedOutside[n.id] ??= [])..add(n);
    }
    if (noted.isEmpty) return;
    void forget(Duration _) => scheduleMicrotask(() {
      // Not while the callbacks after this frame run: a view it took away writes
      // its open editor's text in one.
      noted.forEach((id, was) {
        if (identical(_replacedOutside[id], was)) _replacedOutside.remove(id);
      });
    });

    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      binding.addPostFrameCallback((_) => binding.addPostFrameCallback(forget));
    } else {
      binding.addPostFrameCallback(forget);
    }
  }

  // The version of a box replaced in this frame that [data] was made from, or
  // null when it was made from [now], the box as it is: [undo] tells what [data]
  // was before. When that is none of [_replacedOutside] (an undo came between), it
  // is a version made of it, so that [data] is never written over [now].
  BoxRecord? _madeFrom(BoxRecord now, Object? data, BoxEdit? undo) {
    final was = _replacedOutside[now.id];
    if (was == null || undo == null) return null;
    Object? before;
    var isKnown = true;
    try {
      before = undo.apply(data).$1;
    } on Object {
      isKnown = false;
    }
    bool holds(BoxRecord r, Object? data) {
      if (_disallowed.contains(r.typeId)) return false;
      final live = modules.codecs.resolve(r);
      if (live is! LiveBox) return false;
      try {
        return jsonSame(live.codec.encode(data), live.codec.encode(live.data));
      } on Object {
        return false; // another module's data
      }
    }

    if (isKnown) {
      if (!now.isSealed && holds(now, before)) return null;
      final from = was.reversed.where((r) => holds(r, before)).firstOrNull;
      if (from != null) return from;
    }
    if (!now.isSealed && holds(now, data)) return null;
    for (final r in was.reversed) {
      final codec = modules.codecs.codecFor(r.typeId);
      if (codec == null || r.dataVersion > codec.dataVersion || _disallowed.contains(r.typeId)) continue;
      try {
        codec.encode(data);
        return commitBox(r, codec, isKnown ? before : codec.create());
      } on Object {
        continue; // another module's data
      }
    }
    return null;
  }

  // [editBox] with [data] made from [base], which box [id] no longer holds.
  BoxRecord? _editOver(String id, BoxRecord base, Object? data, {Bounds? bounds, BoxEdit? undo}) {
    final codec = modules.codecs.codecFor(base.typeId)!;
    final now = _clock();
    var mine = commitBox(base, codec, data, device: deviceName, at: _stampTime);
    if (bounds != null) mine = mine.withBounds(bounds);
    final page = _page;
    final copy = commitOver(this, base, mine, codec, now: now);
    moduleEditsOf(this)[id] = mine;
    // The caller's next edit may be made from this one. The same list, which the
    // end of the frame forgets.
    _replacedOutside[id]!
      ..clear()
      ..add(mine);
    final live = _page.node(id);
    if (live is! BoxRecord) return null;
    if (undo != null && !identical(_page, page) && !live.isSealed && live.typeId == mine.typeId) {
      // Undo takes back this edit only: the box is as the other change left it, or
      // the copy placed beside it is gone.
      _history.record(copy == null ? PageChange.replaced(page.node(id)!) : PageChange.added(copy.id));
      _notify();
    }
    return live;
  }

  // Puts box [id], which an outside change removed, back with the edit [data]:
  // merged as an edit here against a deletion there (0020, 0051). Null, with
  // nothing changed, when it wasn't removed so, can't be written here, or [data]
  // is what it held.
  BoxRecord? _commitRemoved(String id, Object? data, {Bounds? bounds, BoxEdit? undo}) {
    final before = _removedOutside[id];
    final box = before?.node(id);
    if (before == null || box is! BoxRecord || box.isSealed || _disallowed.contains(box.typeId)) return null;
    final codec = modules.codecs.codecFor(box.typeId);
    final live = modules.codecs.resolve(box);
    if (codec == null || live is! LiveBox) return null;
    var next = commitBox(box, codec, data, device: deviceName, at: _stampTime);
    // The stored text may be written another way than the codec writes it.
    if (next.data == box.data || next.data == commitBox(box, codec, live.data).data) return null;
    if (bounds != null) next = next.withBounds(bounds);
    final edited = before.replaceNode(next);
    final merged = _withRecordsOf(
      {id},
      before,
      edited,
      _page,
      mergePage(before, edited, _page, modules.codecs, theirsTime: _clock(), markLanded: false).page,
    );
    _removedOutside.remove(id);
    commitMerged(merged);
    if (undo != null) {
      _history.record(PageChange.content(id, undo, boundsBefore: bounds == null ? null : box.bounds));
      _notify();
    }
    final back = _page.node(id);
    return back is BoxRecord ? back : null;
  }

  /// A module asks for new bounds, for example to grow with its content.
  /// Not recorded for undo; ignored while the user drags that box.
  void requestBounds(String id, Bounds bounds) {
    if (_disposed || _readOnly || _gestureId == id) return;
    final box = _page.node(id);
    if (box is! BoxRecord) return;
    var wanted = bounds;
    if (_page.meta.isManaged) {
      // Heights settle: a measurement may shrink the stored height only as the
      // first one after a local content edit or a take-in that changed the
      // box's content. Otherwise the box only grows, so two devices that
      // measure differently settle at the larger height instead of
      // trading heights through sync.
      // A height a writer estimated (the layout's `estimated` marker) may shrink
      // at its first measurement too.
      final marked = box.layout?.estimated ?? false;
      final may = _mayShrink.remove(id) || marked;
      if (!may && wanted.height < box.bounds.height) {
        wanted = Bounds(wanted.x, wanted.y, wanted.width, box.bounds.height);
      }
      if (marked) {
        // The measurement settles it: the marker goes, as a layout change
        // under a fresh rev (B1). Not an undo step, like the height.
        final cleared = box.withLayoutChange(box.layout!.withEstimated(false).toRaw(), newRev: newId());
        _set(_page.replaceNode(cleared.withBounds(wanted)), byHost: true);
        return;
      }
    }
    final next = box.withBounds(wanted);
    if (identical(next, box)) return;
    _set(_page.replaceNode(next), byHost: true);
  }

  /// Whether [box] sizes itself to its content: its type grows with content
  /// and the user hasn't set its height.
  bool isAutoHeight(BoxRecord box) =>
      modules.codecs.codecFor(box.typeId)?.sizing ==
          BoxSizing.growsWithContent &&
      !box.fixedHeight;

  void beginGesture(String id) {
    if (_readOnly) return;
    final box = _page.node(id);
    // A disallowed box can be selected for Delete only (0166): never moved
    // or resized.
    if (box is! BoxRecord || _disallowed.contains(box.typeId)) return;
    _closeGestureMark();
    _gestureMark = _history.openMark();
    _gestureId = id;
    _gestureStart = box.bounds;
    _gestureStartFixed = box.fixedHeight;
    _gestureFixesHeight = false;
    if (id != _focusViewId) _focusViewId = null;
    _selectedId = id;
    _multi.clear();
    _notify();
  }

  /// Moves or resizes the box under the pointer. [setsHeight] marks a resize
  /// that changes the height: a box that grows with its content keeps the
  /// height the user gave it from then on.
  void updateGesture(String id, Bounds bounds, {bool setsHeight = false}) {
    if (_gestureId != id) return;
    final box = _page.node(id);
    if (box is! BoxRecord) return;
    _gestureFixesHeight |= setsHeight;
    final next = box.withBounds(bounds);
    if (identical(next, box)) return;
    _page = _page.replaceNode(next);
    _boxes?.changedHere();
    _notify();
  }

  void endGesture(String id) {
    if (_gestureId != id) return;
    final start = _gestureStart!;
    final startFixed = _gestureStartFixed;
    final fixes = _gestureFixesHeight;
    final mark = _gestureMark;
    _gestureId = null;
    _gestureStart = null;
    final box = _page.node(id);
    if (box is! BoxRecord) {
      _closeGestureMark();
      _flushReflow();
      _notify();
      return;
    }
    final grows =
        modules.codecs.codecFor(box.typeId)?.sizing ==
        BoxSizing.growsWithContent;
    var next = fixes && grows ? box.withFixedHeight(true) : box;
    if (next.bounds != start || next.fixedHeight != startFixed) {
      final change = PageChange.bounds(id, start, fixedHeightBefore: startFixed);
      final also = <PageChange>[];
      if (next.landed != null) {
        // The first move or resize places a landed box: the marker goes in
        // the same undo step.
        also.add(PageChange.landed(id, next.landed));
        next = next.withoutLanded();
      }
      if (next.rawLayout != null) {
        // A drag or resize of a box that has a layout removes it, whatever the
        // page's mode (the user placed the box), under a new revision, in the
        // same undo step.
        also.add(
          PageChange.layout(
            id,
            layoutBefore: next.rawLayout,
            revBefore: next.rev,
            baseRevBefore: next.baseRev,
          ),
        );
        next = next.withLayoutChange(null, newRev: newId());
      }
      _history.record(
        also.isEmpty ? change : PageChange.group([change, ...also], independent: true),
        since: mark,
      );
      _closeGestureMark();
      _set(_page.replaceNode(next));
    } else {
      _closeGestureMark();
      _flushReflow();
      _notify();
    }
  }

  /// Returns a box whose height the user set to growing with its content.
  void setAutoHeight(String id) {
    if (_readOnly) return;
    final box = _page.node(id);
    if (box is! BoxRecord || !box.fixedHeight || _disallowed.contains(box.typeId)) {
      return;
    }
    _history.record(PageChange.bounds(id, box.bounds, fixedHeightBefore: true));
    // Automatic height again: the first measurement may be shorter than the
    // height the user had set.
    _mayShrink.add(id);
    _set(_page.replaceNode(box.withFixedHeight(false)));
  }

  /// Whether [setLabel] would act on box [id]: the page can be changed and
  /// [id] is an unsealed box, of any type (a label is header metadata, so it
  /// can change on a box this device doesn't run, file-format 4.3). Host only.
  bool canSetLabel(String id) {
    if (_disposed || _readOnly) return false;
    final box = _page.node(id);
    return box is BoxRecord && !box.isSealed;
  }

  /// Labels box [id] [value] (null: no label). One undo step; only the
  /// header's `label` changes. Returns false, changing nothing, when
  /// [canSetLabel] is false or the box already stores that label. Host only.
  bool setLabel(String id, BoxLabel? value) {
    if (!canSetLabel(id)) return false;
    final box = _page.node(id)! as BoxRecord;
    final next = box.withLabel(value);
    if (identical(next, box)) return false;
    _history.record(PageChange.label(id, box.rawLabel));
    _set(_page.replaceNode(next));
    return true;
  }

  // The registered commits in order, each with the id of its box if it gave one.
  final Map<VoidCallback, String?> _editorCommits = {};

  // The box in Focus view and those with an open editor.
  Set<String> get _draftBoxes => {?_focusViewId, ..._editorCommits.values.nonNulls};

  // The ones of a type in [types].
  Set<String> _draftBoxesOf(Set<String> types) => {
    for (final id in _draftBoxes)
      if (_page.node(id) case BoxRecord(:final typeId) when types.contains(typeId)) id,
  };

  /// Registers [commit] for [commitOpenEditors] (additive Box API member): a
  /// module calls it while one of its inline editors holds a draft that isn't
  /// in the page yet, and [removeEditorCommit] when the draft ends. [commit]
  /// must put the draft in the page through the box's own commit, so it is
  /// saved with the page. An encrypted box's editor never registers one: its
  /// plaintext doesn't reach the page model (invariant 3), and its own commits
  /// are sealed as they are made.
  ///
  /// [boxId] is the box the draft is in. With it the draft is also committed
  /// before an outside change deletes that box or disallows its type
  /// ([applyExternal], [disallowedTypes]); without it only while that box is
  /// in Focus view.
  ///
  /// Listeners are told only when this is the first registration (so
  /// [hasOpenEditorCommits] turned true), never for a later one.
  void addEditorCommit(VoidCallback commit, {String? boxId}) {
    if (_editorCommits.containsKey(commit)) return;
    _editorCommits[commit] = boxId;
    _addedInRun?.add(commit);
    if (_editorCommits.length == 1) _notify();
  }

  /// Ends the registration of [commit] (a no-op when it isn't registered).
  /// It never notifies listeners synchronously (an editor unregisters while
  /// the tree is being unmounted, when a listener can't rebuild): when the
  /// last registration goes, one notification is scheduled after the frame
  /// (skipped if the controller is disposed by then).
  void removeEditorCommit(VoidCallback commit) {
    if (!_editorCommits.containsKey(commit)) return;
    final id = _editorCommits.remove(commit);
    if (id != null && _leftWithDraft.contains(id)) {
      // Not at once: the editor may still put the draft in the page.
      SchedulerBinding.instance.addPostFrameCallback((_) => _draftsEndedIn(id));
      SchedulerBinding.instance.scheduleFrame();
    }
    if (_editorCommits.isNotEmpty) return;
    SchedulerBinding.instance.addPostFrameCallback((_) => _notify());
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Whether any editor commit is registered, that is, an inline editor holds
  /// a draft or an editing session that [commitOpenEditors] would put in the
  /// page as an undo step (Box API 0.24, additive). Listeners are told when it
  /// turns true; when it turns false they are told after the next frame.
  bool get hasOpenEditorCommits => _editorCommits.isNotEmpty;

  /// Records a content undo step for box [id] whose [undo] restores the data
  /// the box held before a change that is already in the page (Box API 0.24,
  /// additive). The page isn't changed and [onChanged] isn't called; it works
  /// on a read-only controller too (the code editor records a session that
  /// was open when the page turned read-only). A no-op for a box that is gone
  /// or not a record. Returns whether a step was recorded.
  ///
  /// With [undone] the step is recorded as one already undone (Box API 0.31,
  /// additive): [undo] then puts back what an editor's own undo took away
  /// before its session ended, and Redo applies it.
  bool recordContentStep(String id, BoxEdit undo, {bool undone = false}) {
    if (_disposed || _page.node(id) is! BoxRecord) return false;
    final change = PageChange.content(id, undo);
    undone ? _history.recordUndone(change) : _history.record(change);
    _notify();
    return true;
  }

  // The file takers of each box that registered any, in order.
  final Map<String, List<FileTaker>> _fileTakers = {};

  /// Makes [taker] the one that gets files dropped, pasted, picked or imported
  /// onto box [boxId] (Box API 0.36, additive). Of several for one box the last
  /// registered counts, and the one before it once that is removed. See
  /// [FileTaker] for when it is asked. Listeners aren't told.
  void addFileTaker(String boxId, FileTaker taker) => (_fileTakers[boxId] ??= [])
    ..removeWhere((t) => identical(t, taker))
    ..add(taker);

  /// Ends the registration of [taker] for box [boxId] (Box API 0.36, additive).
  /// Other takers stay, so a widget that goes late can't take away its
  /// successor's.
  void removeFileTaker(String boxId, FileTaker taker) =>
      _fileTakers[boxId]?.removeWhere((t) => identical(t, taker));

  /// The file taker that counts for box [boxId], or null. Host only.
  FileTaker? fileTakerOf(String boxId) => _fileTakers[boxId]?.lastOrNull;

  /// Asks every open editor holding a draft to commit it. The notebook calls
  /// it before it captures the page for saving and closes the page (a
  /// keyboard page switch, a close, an exit), so a draft typed and not yet
  /// submitted isn't lost with the view.
  void commitOpenEditors() {
    _runCommits(List.of(_editorCommits.keys));
    // The app was hidden, which commits the drafts first: nothing typed before it
    // is left, and no frame would end the memory until it is shown again.
    if (_removedOutside.isNotEmpty && _isAppHidden) _removedOutside.clear();
  }

  /// The same for the editors of box [id] only (host only): called before a
  /// step that replaces or removes the box, so what was typed is the step
  /// below it. It is the user's own step, so what is registered for no box (an
  /// empty id) is asked too: by that an editor knows that its box isn't being
  /// taken away by another device.
  void endEditing(String id) => _commitEditorsOf({id, ''});
  /// [commitOpenEditors] for the drafts in boxes of [types] only (host-only,
  /// not the Box API): the notebook calls it before it merges a page that
  /// disallows them. Any other draft stays open, as in [applyExternal].
  void commitOpenEditorsOf(Set<String> types) => _commitEditorsOf(_draftBoxesOf(types));

  // The same for the editors of [boxes] only. One that didn't say which box it
  // is in may be in the one in Focus view.
  void _commitEditorsOf(Set<String> boxes) => _runCommits([
    for (final MapEntry(key: commit, value: id) in _editorCommits.entries)
      if (boxes.contains(id ?? _focusViewId)) commit,
  ]);

  // The commits registered while [_runCommits] runs; null when it doesn't.
  List<VoidCallback>? _addedInRun;

  void _runCommits(List<VoidCallback> commits) {
    if (_disposed || _readOnly) return;
    final outer = _addedInRun;
    final added = _addedInRun = [];
    void run(VoidCallback c) {
      // One module's throwing commit loses only its own draft; it never stops
      // the others, nor the page switch or exit that asked.
      try {
        c();
      } on Object catch (e) {
        debugPrint('Editor commit failed: ${e.runtimeType}');
      }
    }

    try {
      commits.forEach(run);
      // A dialog's draft (an equation) goes in the note's editor, which begins a
      // session with it that may have ended just before: that ends too.
      List.of(added).where(_editorCommits.containsKey).forEach(run);
    } finally {
      _addedInRun = outer;
    }
  }

  /// Host only. Where [insertBox] puts a box: the canvas showing this page moves
  /// one that a command centred in the view to a free place.
  Bounds Function(BoxRecord box)? placeInserted;

  /// Host only. What [showArea] asks of the canvas showing this page.
  bool Function(Rect area)? areaShower;

  /// Asks the canvas to pan just enough to show [area], in screen coordinates:
  /// what the user is at in a box, such as the caret they type with. For their
  /// own edits and keys only, never for a change from outside. True if the view
  /// moved. It stays where it is while [area] is in view, while the user pans,
  /// draws or drags, and in Focus view.
  bool showArea(Rect area) => areaShower?.call(area) ?? false;

  /// Adds a box a tool built, with its content, on top. Recorded for undo.
  /// With [autofocus] the box is selected and its editor takes the keyboard
  /// focus, as a new note does, which ends Focus view. Without it Focus view
  /// stays: an outside writer (a steward) adds boxes this way too, and a user's
  /// insert selects its box next.
  void insertBox(BoxRecord box, {bool autofocus = false}) {
    if (_readOnly || _disallowed.contains(box.typeId)) return;
    if (placeInserted?.call(box) case final at?) box = box.withBounds(at);
    _history.record(PageChange.added(box.id));
    // A box a writer sized by estimate may measure shorter the first time.
    _mayShrink.add(box.id);
    if (autofocus) {
      _focusViewId = null;
      _selectedId = box.id;
      _multi.clear();
      _autofocusId = box.id;
    }
    _set(_page.insertNode(box));
  }

  /// Inserts [boxes] as one undo step (Insert → Steward adds the steward box
  /// and its inbox together, 0239). Nothing is inserted when the page is
  /// read-only or any of them is of a type the page disallows.
  void insertBoxes(List<BoxRecord> boxes) {
    if (_readOnly || boxes.isEmpty || boxes.any((b) => _disallowed.contains(b.typeId))) return;
    var page = _page;
    for (final b in boxes) {
      page = page.insertNode(b);
    }
    _history.record(PageChange.group([for (final b in boxes) PageChange.added(b.id)]));
    _mayShrink.addAll([for (final b in boxes) b.id]);
    _focusViewId = null;
    _set(page);
  }

  /// Whether [move] would change where node [id] sits in the z-order, and the
  /// page isn't read-only.
  bool canRestack(String id, StackMove move) =>
      !_readOnly && !_isDisallowedNode(id) && stackTarget(_page, id, move) != null;

  // A disallowed box is selected for Delete only (0166): it isn't restacked.
  bool _isDisallowedNode(String id) {
    final n = _page.node(id);
    return n is BoxRecord && _disallowed.contains(n.typeId);
  }

  /// Moves node [id] in the z-order. One undo step. Every node, whatever its
  /// type, is moved verbatim. Returns false if nothing changed (read-only,
  /// missing, no id of its own, or already there). The selection is kept.
  bool restack(String id, StackMove move) {
    if (_readOnly || _isDisallowedNode(id)) return false;
    final to = stackTarget(_page, id, move);
    if (to == null) return false;
    final i = _page.indexOf(id);
    _history.record(
      PageChange.order(
        id,
        after: i == 0 || !hasOwnId(_page.nodes[i - 1]) ? null : _page.nodes[i - 1].id,
        index: i,
      ),
    );
    _set(_page.moveNode(id, to));
    return true;
  }

  /// Replaces box [id]'s data through its codec, optionally with new
  /// [bounds], and redraws. When [undo] is given, page undo replays it as a
  /// diff (and restores the old bounds) instead of keeping a copy of the
  /// content. Returns the updated record, or null if the box is gone, sealed
  /// or saved at a newer data version than its codec reads (nothing changes,
  /// no undo step).
  /// A box an outside change removed in this frame is put back, as in [commit].
  /// One it replaced or sealed in this frame is merged with [data] when that was
  /// made from the box as it was, which [undo] shows: the record returned then
  /// holds other data than [data].
  BoxRecord? editBox(String id, Object? data, {Bounds? bounds, BoxEdit? undo}) {
    if (_readOnly) return null;
    final box = _page.node(id);
    if (box == null) return _commitRemoved(id, data, bounds: bounds, undo: undo);
    if (box is! BoxRecord || _disallowed.contains(box.typeId)) return null;
    final base = _madeFrom(box, data, undo);
    if (base != null) return _editOver(id, base, data, bounds: bounds, undo: undo);
    if (box.isSealed) return null;
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null || box.dataVersion > codec.dataVersion) return null;
    var next = commitBox(box, codec, data, device: deviceName, at: _stampTime);
    _mayShrink.add(id);
    if (bounds != null) next = next.withBounds(bounds);
    if (undo != null && !_shutting.contains(id)) {
      _history.record(
        PageChange.content(
          id,
          undo,
          boundsBefore: bounds == null ? null : box.bounds,
        ),
      );
    }
    _boxes?.handOver(next, codec, data);
    moduleEditsOf(this)[id] = next;
    _set(_page.replaceNode(next));
    return next;
  }

  /// Replaces the data of several boxes through their codecs as one undo
  /// step, for example when their attachments are embedded or moved to the
  /// folder. Boxes that are gone, sealed or of a newer data version than their
  /// codec reads are skipped. Returns how many
  /// changed. [keepStored]: as in [commitBox].
  int replaceBoxData(Map<String, Object?> dataById, {bool keepStored = false}) {
    if (_readOnly) return 0;
    var page = _page;
    final before = <PageChange>[];
    dataById.forEach((id, data) {
      final box = page.node(id);
      if (box is! BoxRecord || box.isSealed || _disallowed.contains(box.typeId)) return;
      final codec = modules.codecs.codecFor(box.typeId);
      if (codec == null) return;
      // A record from a newer data version stays byte for byte (invariant 2).
      if (box.dataVersion > codec.dataVersion) return;
      before.add(PageChange.replaced(box));
      final next = commitBox(box, codec, data, device: deviceName, at: _stampTime, keepStored: keepStored);
      page = page.replaceNode(next);
      _boxes?.handOver(next, codec, data);
      _mayShrink.add(id);
    });
    if (before.isEmpty) return 0;
    _history.record(
      before.length == 1
          ? before.single
          : PageChange.group(before, independent: true),
    );
    // The writer is seldom the box's module, which may not be built with it yet.
    _noteReplaced(_page, page);
    _set(page);
    return before.length;
  }

  /// Puts [record], a box as the page file holds it now, in place of the box
  /// with its id, as one undo step. Nothing is minted (the record keeps its
  /// `rev`) and nothing is left to save, so [onChanged] is called only when the
  /// managed layout moved something. Host only. False when nothing was applied:
  /// a read-only page, or a box that is gone, sealed or of a type the page
  /// disallows.
  bool putBoxRecord(BoxRecord record) {
    if (_readOnly || _disposed) return false;
    final box = _page.node(record.id);
    if (box is! BoxRecord || box.isSealed || record.isSealed || _disallowed.contains(box.typeId)) return false;
    _history.record(PageChange.replaced(box));
    _mayShrink.add(record.id);
    final page = _page.replaceNode(record);
    _noteReplaced(_page, page);
    final shown = _reflowed(page);
    _page = shown;
    if (!identical(shown, page)) _tellChanged();
    _notify();
    return true;
  }

  /// Puts [boxes], as the page file holds them after a save embedded their
  /// files again, in place of the boxes with their ids. Host only. Not an undo
  /// step, and no step goes stale: it is this window's own unrecorded change, as
  /// [commit] is (0204). An [editBox] of the same frame, made from the box
  /// before, is written over it with no conflict: the next save embeds the file
  /// again. Nothing is left to save, so [onChanged] is not called.
  /// False when nothing was applied: a read-only page, or no such box.
  bool putRepairedBoxes(Iterable<BoxRecord> boxes) {
    if (_readOnly || _disposed) return false;
    var page = _page;
    for (final b in boxes) {
      final now = page.node(b.id);
      if (now is! BoxRecord || now.isSealed || b.isSealed) continue;
      page = page.replaceNode(b);
      _mayShrink.add(b.id);
    }
    if (identical(page, _page)) return false;
    _page = page;
    _notify();
    return true;
  }

  /// Commits [settings] as the `settings` object of box [id] (0239: a code
  /// issued or revoked, a Writer setting changed, a migration), outside the
  /// undo history: settings are never an undo step, and undo or redo of any
  /// other step on the box keeps the settings it has then. Recorded as an
  /// outside change is ([applyExternal]), and saved. Returns the new record,
  /// or null when nothing was committed: a read-only page, a box that is gone,
  /// sealed, of a type the page disallows or whose module is off, saved at a
  /// newer data version, or a type without settings.
  BoxRecord? commitBoxSettings(String id, Object? settings) {
    if (_readOnly || _disposed) return null;
    final box = _page.node(id);
    if (box is! BoxRecord || box.isSealed || _disallowed.contains(box.typeId)) return null;
    final live = modules.codecs.resolve(box);
    if (live is! LiveBox) return null;
    final data = live.codec.withBoxSettings(live.data, settings);
    if (data == null) return null;
    final next = commitBox(box, live.codec, data, device: deviceName, at: _stampTime);
    final page = _page.replaceNode(next);
    _history.changedElsewhere(_page, page);
    _noteReplaced(_page, page);
    _set(page);
    return next;
  }

  /// The settings of box [id], which was deleted here, become [change] of what
  /// they are when an undo brings it back. Not an undo step, and the page stays
  /// as it is. Host only (see [commitBoxSettings]).
  void changeRemovedBoxSettings(String id, Object? Function(Object? settings) change) {
    _history.changeRemoved(id, (box) {
      if (box.isSealed) return null;
      final live = modules.codecs.resolve(box);
      if (live is! LiveBox) return null;
      final data = live.codec.withBoxSettings(live.data, change(live.codec.boxSettings(live.data)));
      return data == null ? null : commitBox(box, live.codec, data, device: deviceName, at: _stampTime);
    });
  }

  /// The decoded settings of box [id] as stored (null: none), or null when the
  /// box isn't decoded here (see [commitBoxSettings]).
  Object? boxSettingsOf(String id) {
    final box = _page.node(id);
    if (box is! BoxRecord || _disallowed.contains(box.typeId)) return null;
    final live = modules.codecs.resolve(box);
    return live is LiveBox ? live.codec.boxSettings(live.data) : null;
  }

  /// Records a change that has already been applied, for example several
  /// erasures made during one eraser drag, kept as one undo step.
  ///
  /// Inside a tool session the change's "before" was captured earlier, so it
  /// is recorded stale if an outside change altered what it expects since the
  /// session began. A session that ends because the page turned read-only can
  /// record what it had already changed.
  void recordChange(PageChange change) {
    if (!_readOnly || _toolMark != null) _history.record(change, since: _toolMark);
  }

  /// A tool is about to start (host only: the canvas calls it before
  /// `Tool.start`, whose first action can already change the page). Takes the
  /// tool session's mark, keeping the earliest if one is open.
  void beginToolMark() {
    if (_readOnly || _disposed) return;
    _toolMark ??= _history.openMark();
  }

  /// `Tool.start` returned no session (host only): closes the mark unless
  /// another session is running.
  void abandonToolMark() {
    if (_toolSessions == 0) _closeToolMark();
  }

  /// A tool session started or ended. While one is running, page bounds
  /// stay fixed (0016). Ignored on a read-only controller.
  void beginToolSession() {
    if (_readOnly) return;
    _toolSessions++;
    // A tool at work (inking included) ends a multi-selection.
    clearMulti();
  }

  void endToolSession() {
    if (_toolSessions > 0) _toolSessions--;
    if (_toolSessions == 0) _closeToolMark();
    _flushReflow();
    _notify();
  }

  /// Whether [delete] would remove node [id]: the page can be changed, the
  /// node is a box and a codec for its type is registered. Host only: the
  /// Delete command and the context menu read it, so Delete is never offered
  /// for a node [delete] refuses.
  bool canDelete(String id) {
    if (_disposed || _readOnly) return false;
    final box = _page.node(id);
    if (box is! BoxRecord) return false;
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null) return false;
    return box.dataVersion <= codec.dataVersion || _disallowed.contains(box.typeId);
  }

  /// Deletes box [id]. Only boxes this device can run can be deleted;
  /// unsupported ones (saved at a newer data version too) and foreign nodes are
  /// left alone (0035), except one of a type the page disallows (0166).
  ///
  /// Undo puts the box back as it is now, or as [undoTo] if given: a tool
  /// that emptied a box before deleting it passes the box as it was before,
  /// so one undo restores it whole.
  ///
  /// [undoTo] was captured earlier, inside the open tool session, so the step
  /// is recorded stale if an outside change altered the box since the session
  /// began. Only a tool session passes it.
  void delete(String id, {BoxRecord? undoTo}) {
    if (!canDelete(id)) return;
    assert(
      undoTo == null || _toolMark != null,
      'delete(undoTo:) is for a tool session',
    );
    if (undoTo == null) endEditing(id);
    final box = _page.node(id)! as BoxRecord;
    _history.record(
      PageChange.removed(undoTo ?? box, _page.indexOf(id)),
      since: undoTo == null ? null : _toolMark,
    );
    if (_selectedId == id) _selectedId = null;
    if (_editingId == id) _editingId = null;
    _removedOutside.remove(id);
    _set(_page.removeNode(id));
  }

  /// Deletes the boxes [undoTo] names, each as [delete] with that `undoTo`, and
  /// records it with [also], changes of the same tool session that are already
  /// applied, as one undo step whose parts are independent (0204). A box that
  /// [canDelete] refuses is left alone. Only a tool session calls it.
  void deleteBoxes(Map<String, BoxRecord> undoTo, {List<PageChange> also = const []}) {
    assert(undoTo.isEmpty || _toolMark != null, 'deleteBoxes is for a tool session');
    // The topmost first, so each box's place is the one it had among them all,
    // also when a part is refused later.
    final gone = [
      for (final n in _page.nodes.reversed)
        if (undoTo.containsKey(n.id) && canDelete(n.id)) n.id,
    ];
    final changes = [
      ...also,
      for (final id in gone) PageChange.removed(undoTo[id]!, _page.indexOf(id)),
    ];
    if (changes.isEmpty) return;
    recordChange(PageChange.group(changes, independent: true));
    if (gone.isEmpty) return;
    var page = _page;
    for (final id in gone) {
      if (_selectedId == id) _selectedId = null;
      if (_editingId == id) _editingId = null;
      _removedOutside.remove(id);
      page = page.removeNode(id);
    }
    _set(page);
  }

  /// Undoes the last step. Open editors commit first ([commitOpenEditors]),
  /// so a draft or editing session still open becomes the step that is
  /// undone.
  ///
  /// [redone], from a module with an undo history of its own whose steps are all
  /// undone: its box as it was before that. Redo gives it back after this step.
  void undo({BoxRecord? redone}) {
    if (_readOnly) return;
    commitOpenEditors();
    final now = redone == null ? null : _page.node(redone.id);
    final after = now is BoxRecord && !_isSameVersion(now, redone!)
        ? PageChange.replaced(redone, over: now, same: _isSameVersion)
        : null;
    if (after != null) _history.keepRedo(after);
    final step = _history.undo(_page, modules.codecs, blockedTypes: _blocked);
    if (after != null && step.page == null) _history.dropRedo(after);
    _applyStep(step, redo: false);
  }

  void redo() {
    if (_readOnly) return;
    _applyStep(
      _history.redo(_page, modules.codecs, blockedTypes: _blocked),
      redo: true,
    );
  }

  void _applyStep(HistoryStep step, {required bool redo}) {
    final next = step.page;
    if (next != null) {
      // A content step is a local content edit: the box may measure shorter.
      for (final n in next.nodes) {
        final was = _page.node(n.id);
        if (n is BoxRecord && was is BoxRecord && (was.rev != n.rev || was.data != n.data)) {
          _mayShrink.add(n.id);
        }
      }
      // The step changed something Focus view doesn't show: leave it, so the
      // change is seen.
      final shown = _focusViewId;
      if (shown != null && identical(_page.node(shown), next.node(shown))) _focusViewId = null;
      // A key typed before the next build is made from the box as it was.
      _noteReplaced(_page, next);
      _set(next);
    } else if (step.isChangedElsewhere) {
      // The stacks changed (Undo or Redo may now be off): listeners, no save.
      _notify();
      onHistoryRefused?.call(redo);
    }
  }

  /// Chooses the page background. One undo step; ignored on a read-only
  /// controller or when the page already stores that choice.
  void setBackground(PageBackground value) {
    if (_readOnly) return;
    final next = _page.meta.withBackground(value);
    if (identical(next, _page.meta)) return;
    _history.record(PageChange.background(_page.meta.rawBackground));
    _set(_page.withMeta(next));
  }

  /// Replaces the page header, for example after a rename.
  void updateMeta(PageMeta meta) {
    if (!_readOnly) _set(_page.withMeta(meta));
  }

  /// Replaces the page header with one read back from disk, which can carry
  /// another device's change (a closed-page header write). Steps that expect
  /// what it changed become stale for undo and redo. For the page's own
  /// header edits use [updateMeta].
  void applyExternalMeta(PageMeta meta) {
    if (_disposed) return;
    final next = _page.withMeta(meta);
    _history.changedElsewhere(_page, next);
    if (!_readOnly) _set(next, byHost: true);
  }

  /// Replaces the whole page with the result of merging a change made by
  /// someone else (0020). Not recorded for undo; steps that expect what it
  /// changed become stale. [save] says whether the
  /// merged page differs from what is on disk and must be written.
  ///
  /// When [page] no longer has a box in which an editor holds a draft
  /// ([addEditorCommit] with its id, or the box in Focus view), or its header
  /// disallows the type of one, the draft is committed first and merged with
  /// [page], so the box is kept with what was typed, and flagged when both
  /// changed it (0020). Nothing decodes a box of that type after it (0166). What a
  /// module commits to a box that is gone from [page] before the next frame ends
  /// is kept the same way ([commit]). A draft in a box that [page] has sealed, of
  /// another type or at a newer data version than its codec reads is committed
  /// too, and recorded with it (0051): its editor could write nothing after. A
  /// draft in any other box stays open: its editor checks what the page has
  /// before it commits.
  void applyExternal(NotedPage page, {bool save = true}) {
    if (_disposed) return;
    final (:kept, :shut) = _withDrafts(page);
    if (kept != null || shut.isNotEmpty) {
      page = kept ?? page;
      save = true;
      // The notebook marks the page's tab from the page it passed in, right
      // after this call: told again after it, it reads the mark from this one.
      scheduleMicrotask(() {
        if (!_disposed && !_readOnly) _tellChanged();
      });
    }
    _history.changedElsewhere(_page, page);
    _noteAroundEdits(page);
    _noteTakenIn(_page, page);
    _noteRemoved(_page, page);
    _noteReplaced(_page, page);
    final shown = _reflowed(page);
    // The reflow moved something the file doesn't have: it is saved too.
    save = save || !identical(shown, page);
    final filled = [
      for (final id in _leftWithDraft)
        if (!_isEmpty(id)) id,
    ];
    _page = shown;
    _leftWithDraft.removeAll([
      for (final id in filled)
        if (_isEmpty(id)) id,
    ]);
    if (_selectedId != null && _page.node(_selectedId!) == null) {
      _selectedId = null;
    }
    if (_editingId != null && _page.node(_editingId!) == null) {
      _editingId = null;
    }
    _pruneMulti();
    for (final (:base, :mine) in shut) {
      commitOver(this, base, mine, modules.codecs.codecFor(base.typeId)!, now: _clock());
    }
    if (save && !_readOnly) _tellChanged();
    _notify();
  }

  // Commits the drafts open in the boxes [page] deletes, disallows or shuts to
  // their editors. `kept` is [page] merged with those of the deleted and the
  // disallowed ones, null when there is nothing to keep; `shut` are the others that
  // a draft changed, each before and after it.
  ({NotedPage? kept, List<({BoxRecord base, BoxRecord mine})> shut}) _withDrafts(NotedPage page) {
    if (_readOnly || !hasOpenEditorCommits) return (kept: null, shut: const []);
    final disallowed = fileDisallowedBoxTypes([page.meta]).difference(fileDisallowedBoxTypes([_page.meta]));
    final gone = _draftBoxesOf(disallowed), shutting = <String>{};
    for (final id in _draftBoxes) {
      final box = _page.node(id), next = page.node(id);
      if (box == null || gone.contains(id)) continue;
      if (next == null) {
        gone.add(id);
      } else if (box is BoxRecord && !box.isSealed && _isShutBy(box, next)) {
        shutting.add(id);
      }
    }
    if (gone.isEmpty && shutting.isEmpty) return (kept: null, shut: const []);
    final before = _page;
    _holdChanged = true;
    _shutting = shutting;
    _outdated = {
      for (final id in shutting)
        if (page.node(id) case final BoxRecord next when !next.isSealed && next.typeId == (_page.node(id)! as BoxRecord).typeId) id,
    };
    try {
      _commitEditorsOf({...gone, ...shutting});
    } finally {
      _holdChanged = false;
      _shutting = const {};
      _outdated = const {};
    }
    final shut = <({BoxRecord base, BoxRecord mine})>[];
    var mine = _page;
    for (final id in shutting) {
      final was = before.node(id)! as BoxRecord, now = mine.node(id);
      if (now is! BoxRecord) continue;
      if (now.data != was.data) shut.add((base: was, mine: now));
      mine = mine.replaceNode(was);
    }
    return (kept: _keepingGone(gone, before, mine, page), shut: shut);
  }

  // Whether an editor of [box] can write nothing once [next] is in its place.
  bool _isShutBy(BoxRecord box, CanvasNode next) {
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null || next is! BoxRecord) return false;
    return next.isSealed || next.typeId != box.typeId || next.dataVersion > codec.dataVersion;
  }

  // [page] merged with what the drafts of [mine] changed in [before], the boxes
  // [gone] deleted by [page] among it; null when that is nothing.
  NotedPage? _keepingGone(Set<String> gone, NotedPage before, NotedPage mine, NotedPage page) {
    if (mine.nodes.length == before.nodes.length && before.nodes.every((n) => identical(mine.node(n.id), n))) return null;
    // A type either page disallows is never decoded (0166).
    final off = {..._blocked, ...fileDisallowedBoxTypes([_page.meta]), ...fileDisallowedBoxTypes([page.meta])};
    final codecs = CodecRegistry();
    for (final c in modules.codecs.codecs) {
      codecs.register(c, enabled: modules.codecs.isEnabled(c.typeId) && !off.contains(c.typeId));
    }
    final merged = mergePage(before, mine, page, codecs, theirsTime: _clock()).page;
    return _withRecordsOf(gone, before, mine, page, merged);
  }

  // [merged], with the boxes [ids] that [mine] edited and [theirs] deleted as
  // they are in [mine] when the merge would drop a recorded version this build
  // can't read (invariant 2): marking the deletion writes their records again.
  NotedPage _withRecordsOf(Set<String> ids, NotedPage before, NotedPage mine, NotedPage theirs, NotedPage merged) {
    if (mergeLosesRecord(base: before, mine: mine, theirs: theirs, merged: merged) == null) return merged;
    for (final id in ids) {
      final box = mine.node(id);
      if (box is! BoxRecord || merged.node(id) is! BoxRecord || !box.hasRecordedConflicts) continue;
      merged = merged.replaceNode(box);
    }
    return merged;
  }

  // True while [_withDrafts] commits: the page it makes is told, not the
  // one in between.
  bool _holdChanged = false;

  // The boxes [_withDrafts] commits for although their next version takes no
  // edit: such a commit is no undo step, which could never be undone.
  Set<String> _shutting = const {};
  Set<String> _outdated = const {};

  /// Whether the editors of box [id] commit now because [applyExternal] brings a
  /// version of it that is newer than its codec reads (for the box's own module;
  /// Box API 0.37). Text the box refuses then can go in a box of its own: its
  /// editor closes and doesn't come back to it.
  bool isBeingOutdated(String id) => _outdated.contains(id);

  void _tellChanged() {
    if (!_holdChanged) onChanged?.call(_page);
  }

  /// Takes [page], the current page with a box's own edit merged into a box
  /// replaced since its module was built (host only: the box host calls it
  /// where [commit] would write over the replacement). Like [commit] it changes
  /// the page and calls [onChanged] at once, during a build and on a disposed
  /// controller too; history is marked as [applyExternal] marks it. Listeners
  /// are told now, or after the frame when it is called during a build.
  void commitMerged(NotedPage page) {
    if (_readOnly) return;
    _history.changedElsewhere(_page, page);
    // The boxes whose content this changed, or placed, may shrink at their next
    // measurement; another box's permission still waits for its own.
    for (final n in page.nodes) {
      if (n is! BoxRecord) continue;
      final was = _page.node(n.id);
      if (was is! BoxRecord || was.rev != n.rev || was.data != n.data) _mayShrink.add(n.id);
    }
    _page = _reflowed(page);
    _boxes?.changedHere();
    _tellChanged();
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _notify());
    } else {
      _notify();
    }
  }

  /// The boxes that have another version waiting to be resolved (0020).
  List<BoxRecord> get conflictedBoxes => [
    for (final n in _page.nodes)
      if (n is BoxRecord && n.isConflicted) n,
  ];

  /// Whether any box on the page is conflicted.
  bool get hasConflicts => _page.nodes.any((n) => n is BoxRecord && n.isConflicted);

  /// The page's issues in reading order (landed boxes and conflicts). A box
  /// this device can't open (its module is off, or its type is in
  /// [disallowedTypes], or it is saved at a newer data version than its codec
  /// reads) has an unreadable conflict: it is settled from its
  /// snapshots, never decoded (0035).
  List<PageIssue> issues({Set<String> disallowedTypes = const {}}) => pageIssues(
    _page,
    canOpen: (box) {
      if (modules.moduleFor(box.typeId) == null || disallowedTypes.contains(box.typeId)) return false;
      // Saved at a newer data version than the codec reads: not decoded.
      final codec = modules.codecs.codecFor(box.typeId);
      if (codec == null || box.dataVersion > codec.dataVersion) return false;
      // The same for the recorded other version (it is what the AI would read).
      final raw = nextBoxConflict(box)?.node;
      final other = raw == null ? null : readNode(raw, fallbackId: box.id);
      return other is! BoxRecord || other.dataVersion <= codec.dataVersion;
    },
  );

  // Each resolution below is one undo step and uses the core helper of the
  // same name; [conflict] picks the recorded other version it is about
  // ([nextBoxConflict] if null). An edit made in the same frame from the box as it
  // was is merged into what was chosen, not written over it ([_noteReplaced]).

  BoxRecord? _boxFor(String id) {
    final box = _page.node(id);
    return box is BoxRecord ? box : null;
  }

  // The codec a conflict choice merges settings through: only for a box this
  // device decodes (its module is on and its type allowed on the page, 0166).
  BoxCodec<Object?>? _settingsCodec(BoxRecord box) =>
      _disallowed.contains(box.typeId) ? null : modules.codecs.codecFor(box.typeId);

  /// Keeps this device's version of the conflicted box [id]; for a box the
  /// other side deleted, keeps the box.
  void resolveKeepMine(String id, {BoxConflict? conflict}) {
    final box = _boxFor(id);
    if (_readOnly || box == null || !box.isConflicted) return;
    final next = keepMine(
      _page,
      id,
      conflict: conflict,
      codec: _settingsCodec(box),
      device: deviceName,
      at: _stampTime,
    );
    if (identical(next, _page)) return;
    _history.record(PageChange.replaced(box));
    _noteReplaced(_page, next);
    _set(next);
  }

  /// Replaces the conflicted box [id] with the other version, verbatim.
  void resolveKeepTheirs(String id, {BoxConflict? conflict}) {
    final box = _boxFor(id);
    if (_readOnly || box == null) return;
    final next = keepOther(
      _page,
      id,
      conflict: conflict,
      codec: _settingsCodec(box),
      device: deviceName,
      at: _stampTime,
    );
    if (identical(next, _page)) return;
    _history.record(PageChange.replaced(box));
    _noteReplaced(_page, next);
    _set(next);
  }

  /// Keeps this device's version and adds the other as a new box with a new
  /// id beside it.
  void resolveKeepBoth(String id, {BoxConflict? conflict}) {
    final box = _boxFor(id);
    if (_readOnly || box == null) return;
    final next = placeBoth(_page, id, conflict: conflict, codec: _settingsCodec(box));
    if (identical(next, _page)) return;
    final known = {for (final n in _page.nodes) n.id};
    _history.record(
      PageChange.group([
        PageChange.replaced(box),
        for (final n in next.nodes)
          if (!known.contains(n.id)) PageChange.added(n.id),
      ]),
    );
    _noteReplaced(_page, next);
    _set(next);
  }

  /// Resolves the conflicted box [id] by saving [data] (decoded, as the box's
  /// codec takes it) as its content, and drops the resolved record. Returns
  /// false (nothing changes) if the box is gone, isn't conflicted, this device
  /// can't run it now at its current data version, or the box or the recorded
  /// other version is no longer exactly the [source] [data] was made from.
  bool resolveWithData(
    String id,
    Object? data, {
    required MergeSource source,
    BoxConflict? conflict,
  }) {
    final box = _boxFor(id);
    if (_readOnly || box == null || !box.isConflicted) return false;
    if (!canResolveWith(id, source: source, conflict: conflict)) return false;
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null) return false;
    final next = acceptMerged(
      _page,
      id,
      codec,
      data,
      conflict: conflict,
      device: deviceName,
      at: _stampTime,
    );
    if (identical(next, _page)) return false;
    _history.record(PageChange.replaced(box));
    _noteReplaced(_page, next);
    _set(next);
    return true;
  }

  /// Whether box [id] is, right now, a type this device can run (module on,
  /// not disallowed, its codec reads the box's data version) and still
  /// exactly the [source] a merge was made from ([sourceUnchanged]).
  bool canResolveWith(String id, {required MergeSource source, BoxConflict? conflict}) {
    final box = _boxFor(id);
    // A sealed box is never resolved with merged content.
    if (box == null || box.isSealed || _disallowed.contains(box.typeId)) return false;
    if (modules.moduleFor(box.typeId) == null) return false;
    final codec = modules.codecs.codecFor(box.typeId);
    if (codec == null || box.dataVersion > codec.dataVersion) return false;
    return sourceUnchanged(id, source: source, conflict: conflict);
  }

  /// Whether box [id] and its recorded other version ([conflict], else
  /// [nextBoxConflict]) are still exactly the versions [source] was made
  /// from: same data version, revision and raw data on both.
  bool sourceUnchanged(String id, {required MergeSource source, BoxConflict? conflict}) {
    final box = _boxFor(id);
    if (box == null) return false;
    final c = conflict ?? nextBoxConflict(box);
    if (c == null || !box.conflicts.contains(c)) return false;
    final raw = c.node;
    if (raw == null) return false;
    final other = readNode(raw, fallbackId: id);
    return other is BoxRecord && source.matches(box, other);
  }

  /// Deletes the conflicted box [id], including a box the other side deleted
  /// that this side kept. Also works for boxes this device can't run. Does
  /// nothing unless [deleteBoxAllowed] for the deletion record [conflict]
  /// (default [nextBoxConflict]): another version still waits to be settled.
  void resolveDelete(String id, {BoxConflict? conflict}) {
    final box = _boxFor(id);
    if (_readOnly || box == null || !box.isConflicted) return;
    final next = deleteBox(_page, id, conflict: conflict);
    if (identical(next, _page)) return;
    _history.record(PageChange.removed(box, _page.indexOf(id)));
    if (_selectedId == id) _selectedId = null;
    if (_editingId == id) _editingId = null;
    _set(next);
  }

  /// "Leave it here": the landed box [id] stays where it is and its marker is
  /// cleared.
  void leaveLanded(String id) {
    final box = _boxFor(id);
    if (_readOnly || box == null || box.landed == null) return;
    _history.record(PageChange.landed(id, box.landed));
    _set(clearLanded(_page, id));
  }

  // Heights settle (managed layout): a box whose content a take-in changed may
  // shrink at its next measurement (this also corrects a writer's estimate of
  // a note's height); a box whose geometry or height alone changed is grow-only.
  void _noteTakenIn(NotedPage before, NotedPage after) {
    for (final n in after.nodes) {
      if (n is! BoxRecord) continue;
      final was = before.node(n.id);
      if (was is! BoxRecord || was.rev != n.rev || was.data != n.data) {
        _mayShrink.add(n.id);
      } else {
        _mayShrink.remove(n.id);
      }
    }
  }

  /// Whether the managed layout can be changed for box [id]: the page can be
  /// changed and the box is one this device runs, whose type the page allows
  /// (a disallowed box can't be moved by the user, 0166; a sealed box gets no
  /// layout commands, only the reflow's geometry).
  bool canLayout(String id) {
    if (_disposed || _readOnly) return false;
    final box = _page.node(id);
    return box is BoxRecord &&
        !box.isSealed &&
        !_disallowed.contains(box.typeId) &&
        modules.codecs.codecFor(box.typeId) != null;
  }

  // One layout command: [change] gives the box's new layout (null: held). The
  // step records only the box's layout and revision, so undo restores those
  // and the reflow recomputes `y`.
  bool _layoutCommand(String id, RawJson? Function(BoxRecord box) change, {Bounds? bounds}) {
    if (!canLayout(id)) return false;
    final box = _page.node(id)! as BoxRecord;
    final next = change(box);
    if (next == null) return false;
    var updated = box.withLayoutChange(next, newRev: newId());
    if (bounds != null) updated = updated.withBounds(bounds);
    _history.record(
      PageChange.layout(
        id,
        layoutBefore: box.rawLayout,
        revBefore: box.rev,
        baseRevBefore: box.baseRev,
        xBefore: bounds == null ? null : box.bounds.x,
        widthBefore: bounds == null ? null : box.bounds.width,
        yBefore: box.bounds.y,
      ),
    );
    _set(_page.replaceNode(updated));
    return true;
  }

  /// Pins box [id] (keeps its place, never moved by the reflow) or unpins it
  /// (the reflow places it again, in its column and order). A box without a
  /// layout can't be pinned. One undo step.
  bool setPinned(String id, bool pinned) => _layoutCommand(id, (box) {
    final l = box.layout;
    if (l == null || l.pinned == pinned) return null;
    return l.withPinned(pinned).toRaw();
  });

  /// Moves layout box [id] to [area]; its order and pin are kept. One undo
  /// step.
  bool setArea(String id, LayoutArea area) {
    final box = _page.node(id);
    final l = box is BoxRecord ? box.layout : null;
    if (box is! BoxRecord || l == null || l.area == area) return false;
    return _layoutCommand(
      id,
      (box) => l.withArea(area).toRaw(),
      bounds: Bounds(area.x, box.bounds.y, area.width, box.bounds.height),
    );
  }

  /// Moves layout box [id] to [area] (null: its own) and to the place in the
  /// flow that [hintY] gives (a steward's `move_box`): its layout is kept, with
  /// the new `col`, `span` and `order` (the order only when [hintY] is given).
  /// One undo step; true also when the box is already there.
  bool moveInFlow(String id, {LayoutArea? area, double? hintY}) {
    final box = _page.node(id);
    final l = box is BoxRecord ? box.layout : null;
    if (box is! BoxRecord || l == null) return false;
    var next = l;
    if (area != null) next = next.withArea(area);
    if (hintY != null) next = next.withOrder(orderKeyForY(_page, hintY, exceptId: id));
    if (next == l) return true; // already there
    final a = area ?? l.area;
    return _layoutCommand(
      id,
      (_) => next.toRaw(),
      bounds: a == null ? null : Bounds(a.x, box.bounds.y, a.width, box.bounds.height),
    );
  }

  /// Whether "Return to layout" applies to box [id]: it has no well-formed
  /// layout, and the page is managed.
  bool canReturnToLayout(String id) {
    final box = _page.node(id);
    return _page.meta.isManaged && canLayout(id) && box is BoxRecord && box.layout == null;
  }

  /// Gives a held box a layout again: the area from its `x`, its place in the
  /// flow from its `y`. One undo step.
  bool returnToLayout(String id) {
    if (!canReturnToLayout(id)) return false;
    final box = _page.node(id)! as BoxRecord;
    final area = LayoutArea.fromX(box.bounds.x);
    final order = orderKeyForY(_page, box.bounds.y, exceptId: id);
    return _layoutCommand(
      id,
      (_) => BoxLayout(area: area, order: order).toRaw(),
      bounds: Bounds(area.x, box.bounds.y, area.width, box.bounds.height),
    );
  }

  /// Brings held box [id] of the managed page into the layout (a steward's
  /// `move_box` with an area): [area] as asked, its place in the flow from
  /// [hintY] or its own `y`, `estimated` when nobody measured its height at the
  /// new width. It may replace a malformed `layout`. One undo step; the reflow
  /// places it. False when it can't be laid out, or the page isn't managed.
  bool bringIntoLayout(String id, {required LayoutArea area, double? hintY}) {
    final box = _page.node(id);
    if (!_page.meta.isManaged || !canLayout(id) || box is! BoxRecord) return false;
    final order = orderKeyForY(_page, hintY ?? box.bounds.y, exceptId: id);
    return _layoutCommand(
      id,
      (_) => BoxLayout(area: area, order: order).withEstimated(adoptionEstimated(box, area)).toRaw(),
      bounds: Bounds(area.x, box.bounds.y, area.width, box.bounds.height),
    );
  }

  /// Switches the page to managed layout and brings in the boxes [check]
  /// allows (a steward's `set_page_layout`), as one undo step: the header, each
  /// box whose bounds changed (with its own `fixedHeight`) and each box whose
  /// `layout` changed, the reflow's included. Null, and nothing changes, when
  /// the page is read-only or a drag, a resize or a tool session is under way.
  /// A page that is managed already changes nothing.
  ManagedAdoption? adoptIntoLayout(AdoptVerdict Function(BoxRecord box) check) {
    if (_readOnly || _disposed || isInteracting) return null;
    final before = _page;
    final adoption = adoptIntoManaged(before, check);
    if (before.meta.isManaged) return adoption;
    var candidate = before.withMeta(before.meta.withManaged(true));
    for (final r in adoption.changed) {
      candidate = candidate.replaceNode(r);
    }
    // The reflowed page first, so the step records what the reflow moved too.
    final next = _reflowed(candidate);
    final changes = <PageChange>[PageChange.pageLayout(before.meta.rawLayoutMode)];
    for (final b in before.nodes) {
      final n = next.node(b.id);
      if (b is! BoxRecord || n is! BoxRecord) continue;
      if (n.bounds != b.bounds) {
        changes.add(PageChange.bounds(b.id, b.bounds, fixedHeightBefore: b.fixedHeight));
      }
      if (n.rawLayout?.text != b.rawLayout?.text) {
        changes.add(PageChange.layout(b.id, layoutBefore: b.rawLayout, revBefore: b.rev, baseRevBefore: b.baseRev));
      }
    }
    _history.record(PageChange.group(changes, independent: true));
    _set(next);
    return adoption;
  }

  /// Turns the page's managed layout on or off (the header's `layout`). One
  /// undo step; the page reflows when it is turned on.
  void setManaged(bool value) {
    if (_readOnly) return;
    final next = _page.meta.withManaged(value);
    if (identical(next, _page.meta)) return;
    _history.record(PageChange.pageLayout(_page.meta.rawLayoutMode));
    _set(_page.withMeta(next));
  }

  bool _isEmpty(String id) {
    final box = _page.node(id);
    if (box is! BoxRecord || box.isSealed || _disallowed.contains(box.typeId)) return false;
    // A recorded other version is the user's to resolve, never removed with
    // the box, whatever the module calls empty (0020, 0120).
    if (box.hasRecordedConflicts) return false;
    return _isEmptyBox(box);
  }

  bool _isEmptyBox(BoxRecord box) {
    final r = modules.codecs.resolve(box);
    return r is LiveBox && r.codec.isEmpty(r.data);
  }

  // The page the managed layout gives [page]: reflowed, unless something is
  // under way (a drag, a resize or a tool session, pen strokes included, 0016),
  // when the reflow waits until it ends.
  NotedPage _reflowed(NotedPage page) {
    if (_readOnly || _disposed || !page.meta.isManaged) return page;
    if (isInteracting) {
      _reflowPending = true;
      return page;
    }
    _reflowPending = false;
    // The notebook's set plus this page's own choices, so a header change that
    // hasn't reached the notebook yet still holds its boxes.
    final own = fileDisallowedBoxTypes([page.meta]);
    return reflowManaged(page, fileDisallowed: own.isEmpty ? _fileDisallowed : {..._fileDisallowed, ...own});
  }

  // Runs the reflow that waited for an interaction, once it has ended.
  void _flushReflow() {
    if (_reflowPending) reflow();
  }

  /// Reflows the page if it uses the managed layout, and saves it if that moved
  /// anything. The notebook calls it when it opens a page, so boxes a writer
  /// that doesn't reflow (the steward through the link while the page was
  /// closed, the MCP server) placed settle. A no-op on a freeform, read-only or
  /// busy page (a busy page reflows when the interaction ends).
  void reflow() {
    if (_disposed || _readOnly) return;
    final next = _reflowed(_page);
    if (identical(next, _page)) return;
    _page = next;
    _tellChanged();
    _notify();
  }

  // [byHost]: not a change the user or a writer made here (a measured height, a
  // header read back from disk).
  void _set(NotedPage page, {bool byHost = false}) {
    if (_readOnly) return; // safety net: no mutator gets past its own guard
    final changed = !identical(page, _page);
    page = _reflowed(page);
    _page = page;
    if (_selectedId != null && _page.node(_selectedId!) == null) {
      _selectedId = null;
    }
    if (_editingId != null && _page.node(_editingId!) == null) {
      _editingId = null;
    }
    _pruneMulti();
    if (changed && !byHost) _boxes?.changedHere();
    _tellChanged();
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    // The box in Focus view went, or can't be run here any more.
    if (_focusViewId != null && !canFocusView(_focusViewId!)) _focusViewId = null;
    notifyListeners();
  }

  /// Whether [dispose] has been called (host only: a view that outlives its
  /// controller for a frame must not listen to it).
  bool get isDisposed => _disposed;

  @override
  void dispose() {
    _disposed = true;
    _gestureMark = null;
    _toolMark = null;
    _history.dropMarks();
    editorFocusHold.dispose();
    _boxes?.dispose();
    editorHistory.dispose();
    _privateBoxChanges.dispose();

    super.dispose();
  }
}
