// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show BoxCodec, BoxRecord, RawJson;

import '../../photos_model.dart';
import '../model/json_value.dart' show jsonEquals;
import '../model/photos_data.dart' show PhotosChanges;
import 'live_record.dart';
import 'photo_navigation.dart';
import 'photo_pane.dart';
import 'photo_viewport.dart';
import 'photos_field_keys.dart';
import 'photos_line_up.dart';
import 'photos_look.dart';
import 'photos_machine.dart';
import 'photos_session.dart';

/// A line for the user over the photo, until the next press or edit.
@immutable
final class PhotosNotice {
  const PhotosNotice(this.text, {this.isProblem = false, this.actionLabel, this.action});

  final String text;

  /// Something wasn't done.
  final bool isProblem;

  /// What a button beside it says, and does.
  final String? actionLabel;
  final VoidCallback? action;
}

/// What a field is for.
sealed class PhotosTextTarget {
  const PhotosTextTarget();

  /// The most characters that can be typed.
  int get most => 60;
}

final class CaptionText extends PhotosTextTarget {
  const CaptionText(this.photo);

  final String photo;

  @override
  int get most => PhotosLimits.captionLength;
}

final class DateText extends PhotosTextTarget {
  const DateText(this.photo);

  final String photo;
}

/// The real length of the line that was drawn for the scale, or of the scale
/// there is.
final class ScaleText extends PhotosTextTarget {
  const ScaleText(this.photo);

  final String photo;
}

final class LabelText extends PhotosTextTarget {
  const LabelText(this.mark);

  final String mark;

  @override
  int get most => PhotosLimits.labelLength;
}

/// The text of a new text mark at [at].
final class NewMarkText extends PhotosTextTarget {
  const NewMarkText(this.photo, this.at);

  final String photo;
  final PhotoPoint at;

  @override
  int get most => PhotosLimits.labelLength;
}

final class PinNumberText extends PhotosTextTarget {
  const PinNumberText(this.mark);

  final String mark;
}

/// A new name that the mark is to follow.
final class NewTrackText extends PhotosTextTarget {
  const NewTrackText(this.mark);

  final String mark;

  @override
  int get most => PhotosLimits.nameLength;
}

final class TrackText extends PhotosTextTarget {
  const TrackText(this.track);

  final String track;

  @override
  int get most => PhotosLimits.nameLength;
}

/// The one field that has something typed in it that isn't written: over the
/// photo, or in the details panel.
final class PhotosTextEntry {
  PhotosTextEntry._(this.target, this.start)
    : isInPanel = false,
      _recall = null,
      drawn = null,
      controller = TextEditingController.fromValue(
        TextEditingValue(
          text: start,
          selection: TextSelection(baseOffset: 0, extentOffset: start.length),
        ),
      );

  // The panel's field has its controller for longer than this entry.
  PhotosTextEntry._inPanel(this.target, this.start, this.controller, this._recall, {this.drawn}) : isInPanel = true;

  final bool isInPanel;
  final VoidCallback? _recall;
  final PhotosTextTarget target;

  /// The line that was drawn for the scale, when it is that one's length; null
  /// for the length of the scale there is.
  final (PhotoPoint, PhotoPoint)? drawn;

  /// The text it began with.
  final String start;

  final TextEditingController controller;

  /// Why the panel's field wasn't written, until the next character. The one
  /// over the photo has a notice instead.
  String? get problem => _problem;
  String? _problem;

  bool get _isEmpty => controller.text.trim().isEmpty;

  // Whether there is something to write. An empty date, caption or label takes
  // the old one away.
  bool get _isTyped =>
      controller.text != start && (!_isEmpty || target is CaptionText || target is DateText || target is LabelText);
}

/// What the user is told of [typed], which had no place in the box when its
/// field was ended.
String unsavedText(String typed) => 'This wasn\'t saved: ${typed.trim().isEmpty ? 'an empty field' : typed}';

/// What the user is told of a date that can't be read.
const String dateProblem = 'Type a date such as 2026-05-01, or 2026-05-01 10:30.';

/// A box while it is edited in Focus view: its data, the photo in sight, the
/// tool, the selection, and one method for each thing the user can do. A key, a
/// button and a panel call the same method.
///
/// It tells its listeners about all of that; what follows the pointer is told
/// by [input].
final class ActivePhotos extends ChangeNotifier {
  ActivePhotos({
    required this.boxId,
    required BoxCodec<PhotosData> codec,
    required this._data,
    required this.sight,
    required PhotoNavigation navigation,
    required this._canvas,
    PhotosDetails? details,
    this._pencilOnly,
    this._onAnnounce,
    this._onAdd,
  }) : _live = LiveRecord(codec),
       _details = details ?? PhotosDetails() {
    _live.own = _record;
    sight.sync(_data);
    input = PhotosMachine(this, navigation);
    _offerRemoval();
  }

  /// One step of a zoom key or button.
  static const double zoomStep = 1.25;

  final String boxId;

  /// The photo in sight, with its pan and zoom.
  final PhotoSight sight;

  /// The pointers and the previews.
  late final PhotosMachine input;

  final LiveRecord _live;
  final CanvasController _canvas;
  final ValueListenable<bool>? _pencilOnly;
  final void Function(String words)? _onAnnounce;

  // Asks for files; null where the page keeps none.
  final VoidCallback? Function()? _onAdd;

  final Map<PhotoSide, PhotoTexts> _texts = {for (final side in PhotoSide.values) side: PhotoTexts()};
  PhotosData _data;
  PhotosLook? _look;
  final Map<PhotoSide, PhotoPane> _panes = {};
  bool _isWriting = false;
  bool _isDisposed = false;

  /// The page the box is on.
  CanvasController get canvas => _canvas;

  PhotosData get data => _data;
  Photo? get photo => sight.photo;

  /// A finger pans instead of drawing.
  bool get pencilOnly => _pencilOnly?.value ?? false;

  /// The colors and text styles it is drawn in.
  set look(PhotosLook value) => _look = value;
  PhotosLook get look => _look!;

  /// The handles have the size for fingers.
  bool isTouch = false;

  /// What the view shows now; null without a photo, and before it is laid out.
  PhotoPane? get pane => _paneAt(photo, sight.view, sight.side);

  /// The other photo of a comparison, as it shows now.
  PhotoPane? get otherPane => _paneAt(sight.pair?[sight.side.other], sight.otherView, sight.side.other);

  PhotoPane? _paneAt(Photo? photo, PhotoViewController view, PhotoSide side) {
    final look = _look;
    if (photo == null || look == null || !view.isLaidOut) return null;
    final isUnder = mode == CompareMode.overlay && side == PhotoSide.before;
    final next = PhotoPane(
      photo: photo,
      marks: _data.shown.marksOf(photo),
      unit: _data.unit,
      viewport: view.viewport,
      look: look,
      texts: _texts[side]!,
      place: sight.pair?.placeOf(side) ?? PhotoTransform.identity,
      isDashed: isUnder,
      over: isUnder ? paneOf(PhotoSide.after) : null,
    );
    final last = _panes[side];
    return last != null && last.isLike(next) ? last : _panes[side] = next;
  }

  /// What shows of [side] of a comparison.
  PhotoPane? paneOf(PhotoSide side) => side == sight.side ? pane : otherPane;

  /// The followed marks with their lengths.
  List<TrackLengths> get table => _table ??= trackTable(_data);
  List<TrackLengths>? _table;

  RawJson? get _record => switch (_canvas.page.node(boxId)) {
    BoxRecord(:final data) => data,
    _ => null,
  };

  /// Tells the listeners, after the frame while one is built.
  void _tell() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance
        ..addPostFrameCallback((_) {
          if (!_isDisposed) notifyListeners();
        })
        ..scheduleFrame();
    } else if (!_isDisposed) {
      notifyListeners();
    }
  }

  /// What the panel shows of [input] changed.
  void refresh() => _tell();

  @override
  void dispose() {
    _isDisposed = true;
    _endText();
    input.dispose();
    super.dispose();
  }

  /// Says [words] to assistive technology.
  void announce(String words) => _onAnnounce?.call(words);

  // Notices ---------------------------------------------------------------------

  PhotosNotice? _notice;
  PhotosNotice? _offer;

  // What a notice offers to delete.
  Set<String>? _doomed;

  /// What the user is told; what can't be saved is offered for removal while
  /// there is nothing else.
  PhotosNotice? get notice => _notice ?? _offer;

  void dismissNotice() {
    if (_notice == null) return;
    _notice = null;
    _tell();
  }

  /// Closes what shows: the offer to remove too, until the next edit that is
  /// refused for it.
  void closeNotice() {
    if (_notice == null) _offer = null;
    _notice = null;
    _tell();
  }

  void say(PhotosNotice notice) {
    _doomed = null;
    _notice = notice;
    announce(notice.text);
    _tell();
  }

  /// Says why something wasn't done.
  void refuse(String why) => say(PhotosNotice(why, isProblem: true));

  // What was typed and couldn't be written, and the notice that says it.
  (String, PhotosNotice)? _unsaved;

  bool get _saysUnsaved => _unsaved != null && identical(_notice, _unsaved!.$2);

  /// Says that [typed] wasn't saved. It is for assistive technology too, unless
  /// the box is left already: it is said when the box is next edited then.
  void sayUnsaved(String typed, {bool announces = true}) {
    final notice = PhotosNotice(unsavedText(typed), isProblem: true);
    _unsaved = (typed, notice);
    _doomed = null;
    _notice = notice;
    if (announces && isInFocus && !_canvas.readOnly) announce(notice.text);
    _tell();
  }

  /// What wasn't saved and is still said, for after this box is left; null for
  /// nothing. It is given once.
  String? takeUnsaved() {
    final typed = _saysUnsaved ? _unsaved!.$1 : null;
    _unsaved = null;
    return typed;
  }

  /// Whether the box can be edited again on its page: it is there, and this
  /// version of Noted may write it.
  bool get isStillEditable => _live.isWritable(_canvas, boxId);

  // Another selection, or other data: the question isn't about it.
  void _dropQuestion() {
    if (_doomed == null) return;
    _doomed = null;
    _notice = null;
  }

  void _offerRemoval() {
    _offer = _data.isWritable
        ? null
        : PhotosNotice(
            'This box holds a number that can\'t be saved, so it can\'t be changed. '
            'Removing what holds it can\'t be undone.',
            isProblem: true,
            actionLabel: 'Remove',
            action: () => _changes((commands) => commands.removeUnwritable()),
          );
  }

  // Data ------------------------------------------------------------------------

  /// Takes the page's [data] for the box, when it isn't what was written here.
  void load(PhotosData data) {
    final raw = _record;
    if (raw != null && identical(raw, _live.own)) return;
    _live.own = raw;
    if (data != _data) _loaded(data);
  }

  // The box changed under the user.
  void _loaded(PhotosData data) {
    final dropped = input.isBusy ? (input.lineUp == null ? 'what you were drawing' : 'the line-up you began') : null;
    final entry = _text, stays = entry != null && _isAsItWas(entry.target, data);
    // A line that waits for its length stays with its field, or else with its
    // photo.
    final line = input.scaleLine, photo = this.photo;
    final keepsLine =
        line != null && photo != null && (entry?.target is ScaleText ? stays : _isSameFile(photo.id, data));
    _take(data);
    final isInSight = keepsLine && this.photo?.id == photo.id;
    input.reset(keeps: isInSight ? line : null);
    if (entry != null && !stays) {
      // The page came without asking for what is typed.
      _endText();
      if (entry._isTyped) sayUnsaved(entry.controller.text);
    }
    if (dropped != null && !isInSight && !_saysUnsaved) {
      say(PhotosNotice('The photos changed, so $dropped was dropped.'));
    }
    _tell();
  }

  bool _isSameFile(String photo, PhotosData now) {
    final old = _data.photo(photo), next = now.photo(photo);
    return old != null &&
        next != null &&
        (old.hash, old.width, old.height) == (next.hash, next.width, next.height);
  }

  // Whether what a field for [target] was opened on is the same in [now] as in
  // the data that is shown.
  bool _isAsItWas(PhotosTextTarget target, PhotosData now) {
    final old = _data;
    bool isSame<T>(T? before, T? after, Object? Function(T item) of) =>
        before != null && after != null && of(before) == of(after);
    return switch (target) {
      CaptionText(:final photo) => isSame(old.photo(photo), now.photo(photo), (photo) => photo.caption),
      DateText(:final photo) => isSame(old.photo(photo), now.photo(photo), (photo) => photo.date),
      LabelText(:final mark) => isSame(old.mark(mark), now.mark(mark), (mark) => mark.label),
      PinNumberText(:final mark) => isSame(old.mark(mark), now.mark(mark), (mark) => mark.number),
      NewTrackText(:final mark) => isSame(old.mark(mark), now.mark(mark), (mark) => mark.trackId),
      TrackText(:final track) => isSame(old.track(track), now.track(track), (track) => track.name),
      NewMarkText(:final photo) => _isSameFile(photo, now),
      ScaleText(:final photo) =>
        _isSameFile(photo, now) &&
            old.unit == now.unit &&
            jsonEquals(old.photo(photo)!.json['scale'], now.photo(photo)!.json['scale']),
    };
  }

  void _take(PhotosData data) {
    _dropQuestion();
    _data = data;
    _table = null;
    if (sight.sync(data)) input.reset();
    _dropSelectionElsewhere();
    _offerRemoval();
  }

  void _dropSelectionElsewhere() {
    final photo = this.photo;
    _selection = {
      for (final id in _selection)
        if (photo != null && _data.photoOfMark(id)?.id == photo.id) id,
    };
  }

  /// Runs [change] on the page's data and writes what comes of it as one undo
  /// step. Null when it wasn't run: the page has other data, which is shown
  /// now, or takes no edit.
  ///
  /// [done] says to assistive technology what an edit without a note did.
  PhotosOutcome? edit(PhotosOutcome Function(PhotosCommands commands) change, {String? done}) =>
      _edit(change, done: done);

  // [tells] makes the notice of what was done, in place of the edit's own note,
  // from what the box holds then. [entry] is the field the edit writes.
  PhotosOutcome? _edit(
    PhotosOutcome Function(PhotosCommands commands) change, {
    String? done,
    PhotosNotice Function(RawJson? left)? tells,
    PhotosTextEntry? entry,
  }) {
    if (_isWriting || _isDisposed) return null;
    _isWriting = true;
    try {
      _notice = null;
      switch (_live.check(_canvas, boxId, _data)) {
        case LiveState.blocked:
          input.reset();
          refuse(blockedText);
          return null;
        case LiveState.changed:
          _loaded(_live.outside!);
          // What is typed is for the one item, if that is still as it was.
          if (entry == null || !identical(_text, entry)) {
            if (_notice == null) say(const PhotosNotice('The photos changed. Try again.'));
            return null;
          }
        case LiveState.same:
          break;
      }
      final outcome = change(PhotosCommands(_data));
      switch (outcome) {
        case PhotosRefused(:final reason, :final message):
          if (reason == PhotosRefusalReason.unwritable) _offerRemoval();
          refuse(message);
          // The offer to remove says why too.
          if (reason == PhotosRefusalReason.unwritable) _notice = null;
        case PhotosUnchanged():
          break;
        case PhotosChanged(:final data, :final undo, :final note):
          final record = _canvas.editBox(boxId, data, undo: undo);
          if (record == null) {
            refuse(blockedText);
            return null;
          }
          _live.own = record.data;
          _take(data);
          if (tells != null) {
            say(tells(record.data));
          } else if (note != null) {
            say(PhotosNotice(note));
          } else if (done != null) {
            announce(done);
          }
      }
      return outcome;
    } finally {
      _isWriting = false;
      _tell();
    }
  }

  static const String blockedText = 'The photos can\'t be changed now.';

  /// What is said of an Undo that would take back something else.
  static const String changedSinceText = 'Something changed since. Use Undo in the toolbar.';

  bool _changes(
    PhotosOutcome Function(PhotosCommands commands) change, {
    String? done,
    PhotosNotice Function(RawJson? left)? tells,
  }) => _edit(change, done: done, tells: tells) is PhotosChanged;

  // An edit from a key or a button: what was under way is over.
  bool _act(
    PhotosOutcome Function(PhotosCommands commands) change, {
    String? done,
    PhotosNotice Function(RawJson? left)? tells,
  }) => _ready() && _changes(change, done: done, tells: tells);

  // Ends what is open before something else is done.
  bool _ready() {
    input.settle();
    return commitOrRecall();
  }

  /// Writes what is typed before something else is done. What is refused holds
  /// that up, so the user is brought back to it.
  bool commitOrRecall() {
    if (commitText()) return true;
    _text?._recall?.call();
    return false;
  }

  void undo() {
    _notice = null;
    // What is typed is the step that is undone.
    commitText(isForced: true);
    if (!_saysUnsaved) _notice = null;
    input.reset();
    _canvas.undo();
    _sync();
  }

  void redo() {
    // An open text would be one more step.
    if (!_ready()) return;
    input.reset();
    _notice = null;
    _canvas.redo();
    _sync();
  }

  // The next key comes before the next frame, maybe.
  void _sync() {
    if (_live.check(_canvas, boxId, _data) == LiveState.changed) _loaded(_live.outside!);
    _tell();
  }

  // Photos ----------------------------------------------------------------------

  /// The photos that show, by date.
  List<Photo> get photos => _data.shown.photos;

  /// Whether the page keeps files, so photos can be added.
  bool get canAdd => _onAdd?.call() != null;

  /// Asks for photos to add.
  void addPhotos() {
    if (_ready()) _onAdd?.call()?.call();
  }

  /// The photos with [ids] were added: the first that needs a date shows, or
  /// else the last one.
  void added(List<String> ids) {
    _sync();
    final all = photos.where((photo) => ids.contains(photo.id));
    if (all.isEmpty) return;
    final undated = all.where((photo) => photo.date == null).firstOrNull;
    choosePhoto((undated ?? all.last).id);
    if (undated != null) _show(PhotosDetailsTab.photo);
  }

  /// Goes to the photo with [id]; in a comparison it comes in the place of the
  /// one that is worked on, or that one is the other one now. What is half made is
  /// dropped, and a text is written. When the user [picks] it, it is one that is
  /// compared from now on.
  void choosePhoto(String id, {bool picks = false}) {
    if (id == photo?.id) {
      // One that was only gone to stays from now on; what is half made goes on.
      if (picks && sight.session.visit != null) {
        sight.choose(id, _data);
        _tell();
      }
      return;
    }
    if (!commitOrRecall()) return;
    input.reset();
    _dropQuestion();
    _selection = const {};
    picks ? sight.choose(id, _data) : sight.visit(id, _data);
    announce([if (mode != CompareMode.single) sight.side.label, photoWords(photo!)].join(', '));
    _tell();
  }

  /// Goes to the photo [by] places on, if there is one.
  void stepPhoto(int by) {
    if (sight.stepped(by, _data) case final photo?) choosePhoto(photo.id);
  }

  /// The next photo without a date, after the one in sight or from the start.
  Photo? get nextUndated {
    final undated = [
      for (final photo in photos)
        if (photo.date == null) photo,
    ];
    final at = undated.indexWhere((photo) => photo.id == this.photo?.id);
    final next = undated.elementAtOrNull(at + 1) ?? undated.firstOrNull;
    return next?.id == photo?.id ? null : next;
  }

  /// `Photo 2 of 5, 2026-05-01, Crack by the door`.
  String photoWords(Photo photo) => photoWordsOf(photo, _data);

  bool setDate(PhotoDate date) => switch (photo?.id) {
    null => false,
    final id => _act((commands) => commands.setDate(id, date), done: 'Date set'),
  };

  bool clearScale() => switch (photo?.id) {
    null => false,
    final id => _act((commands) => commands.clearScale(id), done: 'Scale removed'),
  };

  bool deletePhoto() => switch (photo?.id) {
    null => false,
    final id => _deletePhoto(id),
  };

  bool _deletePhoto(String id) {
    final photo = _data.photo(id)!, marks = _data.marksStoredOn(id), date = photo.date?.day;
    final what = [
      date == null ? 'Photo without a date' : 'Photo of $date',
      if (marks > 0) 'and its ${marks == 1 ? 'mark' : '$marks marks'}',
      'deleted',
    ].join(' ');
    return _act(
      (commands) => commands.deletePhoto(id),
      tells: (left) {
        final step = _canvas.lastUndoStep;
        return PhotosNotice(
          what,
          actionLabel: 'Undo',
          action: () {
            // Undo takes the page's last step back, and what is typed here or in
            // another box would be one.
            if (!commitOrRecall()) return;
            _canvas.commitOpenEditors();
            identical(_record, left) && identical(_canvas.lastUndoStep, step)
                ? undo()
                : say(const PhotosNotice(changedSinceText));
          },
        );
      },
    );
  }

  bool setUnit(PhotosUnit unit) => _act((commands) => commands.setUnit(unit), done: 'Unit changed');

  bool deleteUnusable(UnusableItem item) => _act((commands) => commands.deleteUnusable(item), done: 'Item deleted');

  // Comparing -------------------------------------------------------------------

  /// How the photos show: one alone while there is no second one.
  CompareMode get mode => sight.mode;

  bool get canCompare => photos.length > 1;

  /// Shows the photos as [mode] does. What is half made is dropped, and a text is
  /// written.
  void setMode(CompareMode mode) {
    if (mode != CompareMode.single && !canCompare || !_ready()) return;
    _notice = null;
    _showMode(mode);
    announce(mode.label);
    _tell();
  }

  void _showMode(CompareMode mode) {
    input.reset();
    _dropQuestion();
    sight.setMode(mode, _data);
    // A press there is on two photos.
    if (!mode.takesMarks) {
      _selection = const {};
      if (_tool != PhotosTool.pan) _tool = PhotosTool.select;
    }
    _dropSelectionElsewhere();
  }

  /// Has Before and After change places.
  void swap() {
    if (mode == CompareMode.single || !_ready()) return;
    input.reset();
    _dropQuestion();
    sight.swap(_data);
    announce('Before and After swapped');
    _tell();
  }

  /// Works on the other photo of the comparison.
  void goToOtherSide() {
    if (sight.pair case final pair?) choosePhoto(pair[sight.side.other].id, picks: true);
  }

  /// Asks for the same places on both photos, or stops asking.
  void toggleLineUp() {
    if (input.lineUp != null) return cancelLineUp();
    if (!canCompare || !_ready()) return;
    _notice = null;
    _showMode(CompareMode.sideBySide);
    _tool = PhotosTool.select;
    _selection = const {};
    input.beginLineUp();
    announce(input.lineUp!.textFor(isTouch: isTouch));
    _tell();
  }

  void cancelLineUp() {
    input.reset();
    _tell();
  }

  PhotosOutcome _lineUp(PhotosCommands commands) {
    final pair = sight.pair!, points = input.lineUp!;
    return commands.lineUp(pair.after.id, pair.before.id, [
      for (var i = 0; i < points.pairs; i++) (at: points.after[i], to: points.before[i]),
    ]);
  }

  /// What the line-up would come to with the points there are now: how good its
  /// fit is, or why there is none. Null while there are too few.
  String? get lineUpText => _lineUpNow?.text;

  /// Why the places that were taken can't be lined up; null when they can, and
  /// while there are too few.
  PhotosRefused? get lineUpRefusal => _lineUpNow?.refusal;

  ({String text, PhotosRefused? refusal})? get _lineUpNow {
    final points = input.lineUp;
    if (points == null || points.pairs < 2 || sight.pair == null) return null;
    // It is asked for at every move of the pointer.
    final key = (points, points.revision, _data);
    if (_lineUpFit case (final last, final fit) when last == key) return fit;
    final fit = _fitOfLineUp;
    _lineUpFit = (key, fit);
    return fit;
  }

  ((PhotosLineUp, int, PhotosData), ({String text, PhotosRefused? refusal}))? _lineUpFit;

  ({String text, PhotosRefused? refusal}) get _fitOfLineUp => switch (_lineUp(PhotosCommands(_data))) {
    final PhotosRefused refusal => (text: refusal.message, refusal: refusal),
    PhotosChanged(:final data) => (text: _alignTextOf(data), refusal: null),
    PhotosUnchanged() => (text: _alignTextOf(_data), refusal: null),
  };

  // Of the photo that isn't the frame, or was moved now.
  String _alignTextOf(PhotosData data) {
    final pair = sight.pair!;
    final moved = [pair.after, pair.before].map((photo) => data.photo(photo.id)!).firstWhere(
      (photo) => !photo.align!.isFrame && !jsonEquals(photo.json['align'], _data.photo(photo.id)?.json['align']),
      orElse: () => data.photo((pair.after.align?.isFrame ?? false ? pair.before : pair.after).id)!,
    );
    return moved.alignText(data.unit)!;
  }

  /// Lines the photos up by the points that were placed. They stay when that is
  /// refused.
  bool finishLineUp() {
    if ((input.lineUp?.pairs ?? 0) < 2 || sight.pair == null || !commitOrRecall()) return false;
    final fit = lineUpText;
    String? note;
    final outcome = _edit((commands) {
      final outcome = _lineUp(commands);
      if (outcome is PhotosChanged) note = outcome.note;
      return outcome;
    }, tells: (_) => PhotosNotice(['Lined up.', ?note, if (fit != null) _sentence(fit)].join(' ')));
    if (outcome == null || outcome is PhotosRefused) return false;
    cancelLineUp();
    return true;
  }

  static String _sentence(String text) => text.endsWith('.') ? text : '$text.';

  /// Takes the photo in sight out of the line-up.
  bool resetLineUp() => switch (photo?.id) {
    null => false,
    final id => _act((commands) => commands.resetAlign(id), done: 'Line-up reset'),
  };

  // Tools -----------------------------------------------------------------------

  PhotosTool _tool = PhotosTool.select;
  MarkColor _color = MarkColor.red;
  bool _adds = false;

  PhotosTool get tool => _tool;

  /// Picks [tool]. What was under way is dropped, and a text that was typed is
  /// kept.
  void setTool(PhotosTool tool) {
    if (!_ready()) return;
    _notice = null;
    _doomed = null;
    input.reset();
    if (tool != PhotosTool.select) _selection = const {};
    final compared = mode;
    if (tool.draws && !compared.takesMarks) {
      _showMode(CompareMode.single);
      say(
        PhotosNotice(
          'Marks are made on one photo, so ${_data.nameOf(photo!)} shows alone.',
          actionLabel: 'Back to ${compared.label}',
          action: () => setMode(compared),
        ),
      );
    }
    if (tool != _tool) announce('${toolName(tool)} tool');
    _tool = tool;
    _tell();
  }

  static String toolName(PhotosTool tool) => switch (tool) {
    PhotosTool.select => 'Select',
    PhotosTool.pin => 'Pin',
    PhotosTool.arrow => 'Arrow',
    PhotosTool.line => 'Line',
    PhotosTool.outline => 'Outline',
    PhotosTool.text => 'Text',
    PhotosTool.setScale => 'Set scale',
    PhotosTool.pan => 'Pan',
  };

  /// The color of the next mark, or of the ones that are selected.
  MarkColor get color {
    final colors = {for (final mark in selectedMarks) mark.color};
    return colors.length == 1 ? colors.single : _color;
  }

  void setColor(MarkColor color) {
    if (!_ready()) return;
    _color = color;
    if (_selection.isNotEmpty) {
      final ids = _selection;
      _changes((commands) => commands.setColor(ids, color), done: 'Color changed');
    }
    _tell();
  }

  /// Whether a press adds to the selection, as it does with Shift.
  bool get adds => _adds;
  set adds(bool value) {
    _adds = value;
    _tell();
  }

  // Marks -----------------------------------------------------------------------

  Set<String> _selection = const {};

  /// The ids of the selected marks, all of the photo in sight.
  Set<String> get selection => _selection;

  /// The marks of the photo in sight that show, in the order of adding.
  List<PhotoMark> get marks => photo == null ? const [] : _data.shown.marksOf(photo!);

  List<PhotoMark> get selectedMarks => _selection.isEmpty
      ? const []
      : [
          for (final mark in marks)
            if (_selection.contains(mark.id)) mark,
        ];

  /// The one selected mark; null for none and for more.
  PhotoMark? get selectedMark => _selection.length == 1 ? _data.mark(_selection.first) : null;

  /// Selects marks of the photo in sight; with [toggles] beside what is
  /// selected, and the ones that are selected no more.
  void select(Iterable<String> ids, {bool toggles = false}) {
    final next = {if (toggles) ..._selection}, shown = {for (final mark in marks) mark.id};
    for (final id in ids) {
      if (shown.contains(id) && !next.add(id) && toggles) next.remove(id);
    }
    if (setEquals(next, _selection)) return;
    _dropQuestion();
    _selection = next;
    if (next.length == 1) {
      announce('${markWords(selectedMark!, photo!, _data.unit)}, selected');
    } else if (next.isNotEmpty) {
      announce('${next.length} marks selected');
    }
    if (next.isNotEmpty) _showMarks();
    _tell();
  }

  // The fields of a mark show where the panel is open, unless one of the
  // photo's is in use.
  void _showMarks() {
    if (_details.tab == PhotosDetailsTab.photo && _text == null) _details.tab = PhotosDetailsTab.marks;
  }

  /// Selects a mark from a list, in any tool, on any photo.
  void pick(String photo, String mark, {bool toggles = false}) {
    if (!_ready()) return;
    if (!mode.takesMarks) _showMode(CompareMode.single);
    choosePhoto(photo);
    if (_tool != PhotosTool.select) setTool(PhotosTool.select);
    dismissNotice();
    select([mark], toggles: toggles);
    showSelection();
  }

  void selectAll() {
    if (!mode.takesMarks || !_ready()) return;
    if (_tool != PhotosTool.select) setTool(PhotosTool.select);
    select([for (final mark in marks) mark.id]);
  }

  /// Selects the next mark alone, or the one before. False past the last one:
  /// nothing is selected then.
  bool selectNext({bool isBack = false}) {
    if (!mode.takesMarks || !_ready()) return false;
    final all = marks,
        last = isBack
            ? all.indexWhere((mark) => _selection.contains(mark.id))
            : all.lastIndexWhere((mark) => _selection.contains(mark.id));
    final next = isBack ? (last < 0 ? all.length : last) - 1 : last + 1;
    if (next < 0 || next >= all.length) {
      select(const []);
      return false;
    }
    select([all[next].id]);
    showSelection();
    return true;
  }

  /// Adds a mark in [color] to the photo in sight, and selects it.
  bool addMark(MarkKind kind, List<PhotoPoint> points, {String label = '', bool isClosed = false}) {
    final photo = this.photo, color = this.color;
    if (photo == null) return false;
    return _created(
      _edit(
        (commands) => commands.addMark(photo.id, kind, points, color: color, label: label, closed: isClosed),
        done: '${markKindName(kind)} added',
      ),
    );
  }

  // The new mark is selected, so what is done next is done to it.
  bool _created(PhotosOutcome? outcome) {
    if (outcome is! PhotosChanged) return false;
    _color = color;
    _selection = outcome.created.toSet();
    _showMarks();
    _tell();
    return true;
  }

  /// Moves the selected marks, in pixels of the photo.
  bool moveSelection(PhotoPoint by) {
    final ids = _selection;
    return _act((commands) => commands.moveMarks(ids, by.x, by.y), done: 'Moved');
  }

  bool movePoint(String mark, int index, PhotoPoint to) =>
      _act((commands) => commands.movePoint(mark, index, to), done: 'Point moved');

  bool deleteSelection() => _ready() && _delete(_selection);

  bool _delete(Set<String> ids) =>
      ids.isNotEmpty &&
      _changes((commands) => commands.deleteMarks(ids), done: ids.length == 1 ? 'Mark deleted' : 'Marks deleted');

  /// Asks whether to delete the selection. The question goes when that, or the
  /// box, changes.
  void offerDelete() {
    final ids = _selection;
    say(
      PhotosNotice(
        ids.length == 1 ? 'Delete this mark?' : 'Delete ${ids.length} marks?',
        actionLabel: 'Delete',
        action: () {
          // A text that is open is written first, which changes the box.
          if (_ready() && identical(_doomed, ids)) _delete(ids);
        },
      ),
    );
    _doomed = ids;
  }

  // Followed marks ----------------------------------------------------------------

  /// The selected mark, when it is one that can be followed.
  PhotoMark? get measuredMark => switch (selectedMark) {
    final mark? when mark.kind.isMeasured => mark,
    _ => null,
  };

  /// Makes the selected mark follow [track]; null is none.
  bool follow(String? track) {
    final mark = measuredMark;
    if (mark == null) return false;
    return _act(
      (commands) => track == null ? commands.unfollow(mark.id) : commands.follow(mark.id, track),
      done: track == null ? 'Not followed any more' : 'Followed',
    );
  }

  bool deleteTrack(String track) => _act((commands) => commands.deleteTrack(track), done: 'Name deleted');

  // View ------------------------------------------------------------------------

  void zoomBy(double factor) {
    if (photo != null && sight.view.isLaidOut) sight.view.zoomBy(factor);
  }

  /// Shows the whole photo.
  void fit() {
    if (photo != null && sight.view.isLaidOut) sight.view.fit();
  }

  // Around the selected marks, on the screen.
  Rect? get _selectedArea {
    Rect? area;
    for (final laid in pane?.laid ?? const <LaidMark>[]) {
      if (_selection.contains(laid.mark!.id)) area = area?.expandToInclude(laid.bounds) ?? laid.bounds;
    }
    return area;
  }

  /// Whether something that is selected is in the view.
  bool get isSelectionInView => _selectedArea?.overlaps(Offset.zero & sight.view.viewport.size) ?? false;

  /// Moves the view, if it must, so that what is selected shows.
  void showSelection() {
    if (_selectedArea case final area?) sight.view.reveal(area);
  }

  // Details ---------------------------------------------------------------------

  final PhotosDetails _details;
  bool _isWide = false;

  // It was in use when its room beside the photo went.
  bool _staysOpen = false;
  Object? _panelFocus;

  /// Whether the details panel has room beside the photo.
  set isWide(bool value) {
    if (value == _isWide) return;
    _isWide = value;
    _staysOpen = !value && (_panelFocus != null || (_text?.isInPanel ?? false));
    _tell();
  }

  /// Tells whether [field], one of the panel's, has the keyboard.
  void panelFocusChanged(Object field, {required bool hasFocus}) {
    if (hasFocus) {
      _panelFocus = field;
    } else if (identical(field, _panelFocus)) {
      // The next field may have said so before this one.
      _panelFocus = null;
    }
  }

  /// Whether the details panel shows. Until the user says, it does where it has
  /// room beside the photo, and stays if a window gets narrow while a field of
  /// it is in use.
  bool get showsDetails => _details.isOpen ?? (_isWide || _staysOpen);
  set showsDetails(bool value) {
    if (value == showsDetails) return;
    if (!value) endPanelText();
    _details.isOpen = value;
    _tell();
  }

  PhotosDetailsTab get detailsTab => _details.tab;

  /// Goes to [tab], unless what is typed in this one is refused: the keyboard
  /// goes back to that.
  void showDetailsTab(PhotosDetailsTab tab) {
    if (tab == _details.tab || ((_text?.isInPanel ?? false) && !commitOrRecall())) return;
    _details.tab = tab;
    _tell();
  }

  // Opens the panel at [tab], and gives the keyboard to the field for [asked].
  void _show(PhotosDetailsTab tab, [Type? asked]) {
    _details.tab = tab;
    showsDetails = true;
    _asked = asked;
    _opens(asked == null ? null : PhotosFieldOpening());
    _tell();
  }

  Type? _asked;

  // The field that was asked for, or the one over the photo that has just
  // opened, and that one's text.
  PhotosFieldOpening? _opening;
  PhotosTextEntry? _openingOver;

  void _opens(PhotosFieldOpening? opening, [PhotosTextEntry? over]) {
    _opening?.close();
    _opening = opening;
    _openingOver = over;
  }

  /// The field that the keys are for, though it doesn't have the keyboard; null
  /// when none is opening.
  PhotosFieldOpening? get opening {
    final opening = _opening;
    if (opening == null || !opening.claims) return null;
    return _openingOver == null || identical(_openingOver, _text) ? opening : null;
  }

  /// The opening of the field for [target] if it was asked for since the last
  /// call; else null.
  PhotosFieldOpening? takeRequest(PhotosTextTarget target) {
    if (_asked != target.runtimeType) return null;
    _asked = null;
    return _opening?..isTaken = true;
  }

  /// Asks for the real length of the line that was drawn.
  void askScaleLength() {
    final line = input.scaleLine;
    if (line != null && line.$1.distanceTo(line.$2) < PhotosLimits.scalePixels) {
      input.reset();
      return refuse(photosRefusalMessage(PhotosRefusalReason.scaleTooShort));
    }
    _show(PhotosDetailsTab.photo, ScaleText);
  }

  /// Asks for the name the selected mark is to follow.
  void askFollow() {
    if (measuredMark != null && _ready()) _show(PhotosDetailsTab.marks, NewTrackText);
  }

  // Fields ----------------------------------------------------------------------

  PhotosTextEntry? _text;

  /// The field that is open.
  PhotosTextEntry? get text => _text;

  /// Opens a field for the label of the one selected mark. False without one.
  bool editSelection() {
    final mark = selectedMark;
    if (mark == null || !_ready()) return false;
    _opened(PhotosTextEntry._(LabelText(mark.id), textOf(LabelText(mark.id))));
    return true;
  }

  /// Opens a field for the text of a new text mark at [at].
  void askText(PhotoPoint at) {
    final photo = this.photo;
    if (photo == null || !commitOrRecall()) return;
    _opened(PhotosTextEntry._(NewMarkText(photo.id, at), ''));
  }

  void _opened(PhotosTextEntry entry) {
    _text = entry;
    // What is typed must not be lost with the view.
    _canvas.addEditorCommit(_hostCommit, boxId: boxId, beforeExternal: _beforeExternal);
    if (!entry.isInPanel) {
      _asked = null;
      _opens(PhotosFieldOpening(), entry);
    }
    _tell();
  }

  /// What a field for [target] shows until something is typed in it. Another
  /// program may have written any text.
  String textOf(PhotosTextTarget target) => switch (target) {
    CaptionText(:final photo) => oneLine(_data.photo(photo)?.caption ?? '', target.most),
    DateText(:final photo) => _data.photo(photo)?.date?.text ?? '',
    ScaleText(:final photo) => switch (_data.photo(photo)?.scale) {
      final scale? when input.scaleLine == null => _data.unit.length(scale.meters),
      _ => '',
    },
    LabelText(:final mark) => oneLine(_data.mark(mark)?.label ?? '', target.most),
    PinNumberText(:final mark) => '${_data.mark(mark)?.number ?? ''}',
    TrackText(:final track) => oneLine(_data.track(track)?.name ?? '', target.most),
    NewMarkText() || NewTrackText() => '',
  };

  /// The user typed in the panel's field for [target]. It is the open field from
  /// then on, until it is written or left; null when it can't be, because of
  /// another one that was refused. [onRecall] brings the user back to it.
  PhotosTextEntry? typeInPanel(PhotosTextTarget target, TextEditingController controller, {VoidCallback? onRecall}) {
    if (_isDisposed) return null;
    final open = _text;
    if (open != null && identical(open.controller, controller)) {
      open._problem = null;
      _tell();
      return open;
    }
    // The user went on to this one, so what is refused in another is told.
    if (open != null && !commitText(isForced: open.isInPanel)) return null;
    final drawn = target is ScaleText ? input.scaleLine : null;
    _opened(PhotosTextEntry._inPanel(target, textOf(target), controller, onRecall, drawn: drawn));
    return _text;
  }

  /// The panel's fields go: what is typed is written.
  void endPanelText([PhotosTextEntry? only]) {
    final entry = _text;
    if (entry == null || !entry.isInPanel || (only != null && !identical(entry, only))) return;
    commitText(isForced: true);
  }

  /// Writes what is typed in the open field. False when it stays open, because
  /// it was refused; with [isForced] it never does, and the user is told what
  /// wasn't saved.
  bool commitText({bool isForced = false}) {
    final entry = _text;
    if (entry == null) return true;
    if (_isWriting) return false;
    final typed = entry.controller.text, target = entry.target;
    if (!entry._isTyped) {
      dropText();
      return true;
    }
    final outcome = switch (target) {
      CaptionText(:final photo) => _edit((c) => c.setCaption(photo, typed), done: 'Caption changed', entry: entry),
      LabelText(:final mark) => _edit((c) => c.setLabel(mark, typed), done: 'Label changed', entry: entry),
      TrackText(:final track) => _edit((c) => c.renameTrack(track, typed), done: 'Name changed', entry: entry),
      NewTrackText(:final mark) => _edit((c) => _followNamed(c, mark, typed), done: 'Followed', entry: entry),
      NewMarkText(:final photo, :final at) => _addText(entry, photo, at),
      DateText(:final photo) => _setTypedDate(entry, photo),
      ScaleText(:final photo) => _setScale(entry, photo),
      PinNumberText(:final mark) => _edit(
        (c) => c.setNumber(mark, int.tryParse(typed.trim()) ?? 0),
        done: 'Number changed',
        entry: entry,
      ),
    };
    // A change elsewhere may have ended it.
    if (!identical(_text, entry)) return _text == null;
    if (outcome != null && outcome is! PhotosRefused) {
      dropText();
    } else if (isForced) {
      dropText();
      sayUnsaved(typed);
    } else if (entry.isInPanel && outcome is PhotosRefused) {
      // Said at the field, not over the photo.
      entry._problem = outcome.message;
      _notice = null;
      _tell();
    }
    return _text == null;
  }

  // A name there is already is that one, unless it is taken on the photo.
  static PhotosOutcome _followNamed(PhotosCommands commands, String mark, String name) {
    final same = commands.data.tracks.where((track) => track.name == name.trim()).firstOrNull;
    return same == null ? commands.followNew(mark, name) : commands.follow(mark, same.id);
  }

  PhotosOutcome? _addText(PhotosTextEntry entry, String photo, PhotoPoint at) {
    final color = this.color;
    final outcome = _edit(
      (commands) => commands.addMark(photo, MarkKind.text, [at], color: color, label: entry.controller.text),
      done: 'Text added',
      entry: entry,
    );
    _created(outcome);
    return outcome;
  }

  PhotosOutcome? _setTypedDate(PhotosTextEntry entry, String photo) => _edit(
    (commands) {
      final date = entry._isEmpty ? null : PhotoDate.parseTyped(entry.controller.text);
      return !entry._isEmpty && date == null
          ? const PhotosRefused(PhotosRefusalReason.invalidPhoto, dateProblem)
          : commands.setDate(photo, date);
    },
    done: entry._isEmpty ? 'Date removed' : 'Date set',
    entry: entry,
  );

  PhotosOutcome? _setScale(PhotosTextEntry entry, String photo) {
    final old = _data.photo(photo)?.scale;
    final line = entry.drawn ?? (old == null ? null : (old.a, old.b));
    if (line == null) return null;
    final outcome = _edit(
      (commands) =>
          commands.setScale(photo, line.$1, line.$2, commands.data.unit.parse(entry.controller.text) ?? 0),
      done: 'Scale set',
      entry: entry,
    );
    if (outcome is PhotosChanged) {
      input.reset();
      _tool = PhotosTool.select;
    }
    return outcome;
  }

  /// Leaves the open field without writing.
  void dropText() {
    if (_text == null) return;
    _endText();
    _tell();
  }

  void _endText() {
    final entry = _text;
    if (entry == null) return;
    _text = null;
    _canvas.removeEditorCommit(_hostCommit);
    // The field that shows it goes with the next frame.
    if (!entry.isInPanel) SchedulerBinding.instance.addPostFrameCallback((_) => entry.controller.dispose());
  }

  // The host asks before a page switch, an exit, a delete, or the end of
  // editing.
  void _hostCommit() => commitText(isForced: true);

  // What is typed for something that [incoming] changes too is written before
  // that comes, so both versions are kept (0020). Else the field stays open.
  VoidCallback? _beforeExternal(BoxRecord current, BoxRecord? incoming) {
    final entry = _text;
    if (entry == null || incoming == null || !entry._isTyped) return null;
    final next = _live.read(incoming);
    return next != null && _isAsItWas(entry.target, next) ? null : _hostCommit;
  }

  /// Focus view is left, or the box can't be edited any more. What is typed is
  /// written, and what is under way is dropped.
  void leave() {
    _opens(null);
    commitText(isForced: true);
    input.reset();
  }

  /// Whether the box is still in Focus view on its page, for what took time.
  bool get isInFocus => !_isDisposed && _canvas.focusViewId == boxId && _canvas.canFocusView(boxId);

  /// Ends the innermost thing that is under way, then the tool, then the
  /// selection. False when there is nothing left: Focus view ends then.
  bool escape() {
    if (_text != null) {
      dropText();
    } else if (input.escape() || _notice != null) {
      _notice = null;
      _tell();
    } else if (_tool != PhotosTool.select) {
      setTool(PhotosTool.select);
    } else if (_selection.isNotEmpty) {
      select(const []);
    } else {
      return false;
    }
    return true;
  }
}

String markKindName(MarkKind kind) => '${kind.name[0].toUpperCase()}${kind.name.substring(1)}';

/// `Pin 3`, `Line`.
String markTitle(PhotoMark mark) => mark.kind == MarkKind.pin ? 'Pin ${mark.number}' : markKindName(mark.kind);

/// What a mark is, in words: its kind, its label and its length.
String markWords(PhotoMark mark, Photo photo, PhotosUnit unit) {
  final label = oneLine(mark.label, PhotosLimits.labelLength);
  return [
    markTitle(mark),
    if (label.isNotEmpty) label,
    if (mark.kind.isMeasured) lengthTag(photo.lengthOf(mark), unit),
  ].join(', ');
}

/// What a photo is, in words: its place by date, its date, its caption, and what
/// is known of it.
String photoWordsOf(Photo photo, PhotosData data) {
  final shown = data.shown.photos, caption = oneLine(photo.caption, PhotosLimits.captionLength);
  return [
    'Photo ${shown.indexWhere((other) => other.id == photo.id) + 1} of ${shown.length}',
    photo.date?.text ?? noDateText,
    if (caption.isNotEmpty) caption,
    if (photo.align != null) 'lined up',
    if (photo.scale == null) 'no scale',
  ].join(', ');
}

/// The box that is edited, if any. It tells its listeners when that, or what
/// its tools show, may have changed.
final class PhotosInFocus extends ChangeNotifier {
  ActivePhotos? _box;

  ActivePhotos? get box => _box;

  // What was typed in a box that was left and couldn't be written, by the box's
  // id. It is told when that box is edited again, and never saved.
  final Map<String, String> _unsaved = {};

  void enter(ActivePhotos box) {
    if (identical(box, _box)) return;
    _box?.removeListener(notifyListeners);
    _box = box..addListener(notifyListeners);
    // The view announces the notice of a box it starts to edit.
    if (_unsaved.remove(box.boxId) case final typed?) box.sayUnsaved(typed, announces: false);
    notifyListeners();
  }

  /// [box] isn't edited any more. What wasn't saved is told with [notify] when
  /// the box can't be edited again here.
  void leave(ActivePhotos box, {void Function(String message)? notify}) {
    if (box.takeUnsaved() case final typed?) {
      box.isStillEditable ? _unsaved[box.boxId] = typed : notify?.call(unsavedText(typed));
    }
    if (!identical(box, _box)) return;
    box.removeListener(notifyListeners);
    _box = null;
    notifyListeners();
  }
}
