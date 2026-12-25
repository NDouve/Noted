// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:noted_core/noted_core.dart' as core show newId;

import 'json_value.dart';
import 'photo_align.dart';
import 'photo_date.dart';
import 'photo_mark.dart';
import 'photo_measure.dart';
import 'photo_point.dart';
import 'photos_data.dart';
import 'photos_edit.dart';
import 'photos_limits.dart';
import 'photos_text.dart';
import 'photos_units.dart';

/// How far marks can be moved together.
final class MarkMoveLimits {
  const MarkMoveLimits._(this._least, this._most);

  /// Each of [marks] stops at the edge of its photo. Not moving is always
  /// within the limits: marks a file has can lie outside, on both sides too.
  factory MarkMoveLimits.of(Iterable<(PhotoMark, Photo)> marks) {
    var left = double.negativeInfinity, top = left, right = double.infinity, bottom = right;
    for (final (mark, photo) in marks) {
      for (final point in mark.points) {
        left = math.max(left, math.min(0, -point.x));
        top = math.max(top, math.min(0, -point.y));
        right = math.min(right, math.max(0, photo.width - point.x));
        bottom = math.min(bottom, math.max(0, photo.height - point.y));
      }
    }
    return MarkMoveLimits._(PhotoPoint(left, top), PhotoPoint(right, bottom));
  }

  final PhotoPoint _least;
  final PhotoPoint _most;

  /// [by], or as much of it as the marks can move.
  PhotoPoint nearest(PhotoPoint by) =>
      PhotoPoint(by.x.clamp(_least.x, _most.x).toDouble(), by.y.clamp(_least.y, _most.y).toDouble());
}

/// What an edit came to.
sealed class PhotosOutcome {
  const PhotosOutcome();
}

/// The changed box, which can always be saved, and the edit that takes the
/// change back: one undo step.
final class PhotosChanged extends PhotosOutcome {
  const PhotosChanged(this.data, this.undo, {this.note, this.created = const []});

  final PhotosData data;

  /// Null only after [PhotosCommands.removeUnwritable]: the box before it can't
  /// be saved again.
  final PhotosSwap? undo;

  /// What else the edit did, for the user, or null.
  final String? note;

  /// The ids of the new items, in the order they were given.
  final List<String> created;
}

/// There was nothing to change.
final class PhotosUnchanged extends PhotosOutcome {
  const PhotosUnchanged();
}

/// Nothing was changed, because of a limit or a rule.
final class PhotosRefused extends PhotosOutcome {
  const PhotosRefused(this.reason, [this._message]);

  final PhotosRefusalReason reason;
  final String? _message;

  /// The notice for the user.
  String get message => _message ?? photosRefusalMessage(reason);
}

/// A photo to add: its stored file and what was read from it.
final class NewPhoto {
  const NewPhoto({required this.file, required this.width, required this.height, this.date});

  /// The file as `AttachmentRef.toJson` gives it.
  final Map<String, Object?> file;

  /// The size in pixels, as it is shown.
  final int width;
  final int height;

  /// The photo's own date, from `readPhotoDate`.
  final PhotoDate? date;

  /// The file's name, for a notice.
  String get name => switch (file['name']) {
    final String name => oneLine(name, 200),
    _ => '',
  };
}

/// A photo that wasn't added, and why.
final class PhotoLeftOut {
  const PhotoLeftOut(this.photo, this.reason);

  final NewPhoto photo;

  /// [PhotosRefusalReason.embedTotal] is not the end: store the photo in the
  /// folder and add the whole batch again.
  final PhotosRefusalReason reason;

  /// The notice for the user, without the photo's name.
  String get message => photosRefusalMessage(reason);
}

/// What came of adding a batch of photos.
final class PhotosAdded {
  const PhotosAdded(this.outcome, this.added, this.leftOut);

  /// One step with every photo that fits. [PhotosRefused] when none does.
  final PhotosOutcome outcome;

  /// The photos in it, in order; their ids are the outcome's `created`.
  final List<NewPhoto> added;

  final List<PhotoLeftOut> leftOut;
}

/// Ends an edit from inside its helpers; never leaves [PhotosCommands].
final class _Refusal implements Exception {
  const _Refusal(this.reason, [this.message]);

  final PhotosRefusalReason reason;
  final String? message;
}

/// The edits on one version of a box. Each gives a whole change or none;
/// [data] stays as it is.
///
/// Items are named by id. Points are in pixels of the photo as it is shown and
/// must be inside it (`Photo.nearest`); lengths are in meters. No edit takes
/// the box over a cap, or further over one it is over. A box with a number that
/// can't be saved takes [removeUnwritable] only.
final class PhotosCommands {
  const PhotosCommands(this.data, {String Function()? newId}) : _newId = newId ?? core.newId;

  final PhotosData data;
  final String Function() _newId;

  // Photos

  /// Adds the photos of [batch] that fit in [data], each checked after those
  /// before it. Call it with the box's data of the moment it is written, so
  /// what changed while the files were read stays.
  PhotosAdded addPhotos(List<NewPhoto> batch) {
    final bytes = data.encodedBytes;
    if (bytes == null) {
      const reason = PhotosRefusalReason.unwritable;
      return PhotosAdded(const PhotosRefused(reason), const [], [
        for (final photo in batch) PhotoLeftOut(photo, reason),
      ]);
    }
    final added = <NewPhoto>[], leftOut = <PhotoLeftOut>[], items = <Object?>[], ids = <String>[];
    final hashes = {...data.hashes};
    // `,"photos":[]` comes with the first.
    var size = bytes + (data.json.containsKey('photos') ? 0 : 12), embedded = data.embeddedBytes;
    for (final photo in batch) {
      final id = _freshId(ids);
      final item = _photoJson(id, photo);
      final itemSize = item == null ? null : photoBytes(item);
      final comma = data.photoCount + items.length == 0 ? 0 : 1, itemEmbedded = embeddedBytesOf(item);
      final reason = item == null || itemSize == null
          ? PhotosRefusalReason.invalidPhoto
          : photo.file['size']! as int > PhotosLimits.fileBytes
          ? PhotosRefusalReason.fileTooLarge
          : photo.width > PhotosLimits.pixels ~/ photo.height
          ? PhotosRefusalReason.tooManyPixels
          : hashes.contains(photo.file['hash'])
          ? PhotosRefusalReason.duplicate
          : data.photoCount + items.length >= PhotosLimits.photos
          ? PhotosRefusalReason.tooManyPhotos
          : itemEmbedded > 0 && embedded + itemEmbedded > PhotosLimits.embeddedBytes
          ? PhotosRefusalReason.embedTotal
          : size + comma + itemSize > PhotosLimits.encodedBytes
          ? PhotosRefusalReason.tooLarge
          : null;
      if (reason != null) {
        leftOut.add(PhotoLeftOut(photo, reason));
        continue;
      }
      size += comma + itemSize!;
      embedded += itemEmbedded;
      hashes.add(photo.file['hash']! as String);
      added.add(photo);
      items.add(item);
      ids.add(id);
    }
    final outcome = items.isNotEmpty
        ? _edit(() => _finish(data.withPhotos([...data.photosJson, ...items]), created: ids))
        : leftOut.isEmpty
        ? const PhotosUnchanged()
        : PhotosRefused(leftOut.first.reason);
    return PhotosAdded(outcome, List.unmodifiable(added), List.unmodifiable(leftOut));
  }

  /// Null for a photo no later read could use.
  static Map<String, Object?>? _photoJson(String id, NewPhoto photo) {
    if (photo.width < 1 || photo.height < 1) return null;
    if (photo.file case {'name': String(), 'hash': String(), 'size': final int size} when size >= 0) {
      return freezeJson({
            'id': id,
            'file': photo.file,
            'width': photo.width,
            'height': photo.height,
            if (photo.date case final date?) ...{'date': date.json, 'dateFrom': 'photo'},
          })!
          as Map<String, Object?>;
    }
    return null;
  }

  /// Sets the date by hand; null takes it away.
  PhotosOutcome setDate(String photo, PhotoDate? date) => _edit(() {
    final old = _photo(photo);
    // The photo's own date stays its own when it is set again.
    if (date != null && date == old.date) return const PhotosUnchanged();
    return _finish(data.withPhoto(photo, {'date': date?.json, 'dateFrom': null}));
  });

  /// An empty [caption] takes it away.
  PhotosOutcome setCaption(String photo, String caption) => _edit(() {
    const reason = PhotosRefusalReason.invalidCaption;
    final text = _text(caption, _photo(photo).caption, PhotosLimits.captionLength, reason);
    return _finish(data.withPhoto(photo, {'caption': text}));
  });

  /// Sets the scale: [a] and [b] are [meters] apart (see `PhotosUnit.parse`).
  /// No mark changes.
  PhotosOutcome setScale(String photo, PhotoPoint a, PhotoPoint b, double meters) => _edit(() {
    final old = _photo(photo);
    if (!(meters > 0) || meters > PhotosLimits.scaleMeters) throw const _Refusal(PhotosRefusalReason.invalidLength);
    final from = _inside(old, a, from: old.scale?.a), to = _inside(old, b, from: old.scale?.b);
    if (from.distanceTo(to) < PhotosLimits.scalePixels) throw const _Refusal(PhotosRefusalReason.scaleTooShort);
    final scale = changedJson(_partOf(old, 'scale', old.scale != null), {
      'a': from.json,
      'b': to.json,
      'meters': jsonNumber(meters),
    });
    // So short that a pixel of it is 0.
    if (readScale(scale) == null) throw const _Refusal(PhotosRefusalReason.invalidLength);
    return _finish(data.withPhoto(photo, {'scale': scale}));
  });

  PhotosOutcome clearScale(String photo) => _edit(() {
    _photo(photo);
    return _finish(data.withPhoto(photo, const {'scale': null}));
  });

  /// Deletes a photo and its marks. Its file stays in the folder.
  PhotosOutcome deletePhoto(String photo) => _edit(() {
    final old = _photo(photo), marks = data.marksStoredOn(photo);
    return _finish(
      _withoutLoneFrame(data.without(data.placeOfPhoto(photo)), taken: old.align != null),
      note: marks == 0
          ? null
          : 'The photo\'s ${counted(marks, 'mark')} ${marks == 1 ? 'was' : 'were'} deleted with it.',
    );
  });

  // Lining up

  /// Lines [x] up with [y] by 2 or 3 places, `at` on [x] and `to` on [y], for
  /// viewing only. When [y] isn't lined up and [x] is, or [x] is the frame of
  /// others, [y] is moved instead and the note says so.
  PhotosOutcome lineUp(String x, String y, List<PhotoPair> pairs) => _edit(() {
    final onX = _photo(x), onY = _photo(y);
    if (x == y) throw const _Refusal(PhotosRefusalReason.samePhoto);
    if (pairs.length < 2 || pairs.length > 3) throw const _Refusal(PhotosRefusalReason.invalidPairs);
    final placesX = [for (final pair in pairs) _inside(onX, pair.at)];
    final placesY = [for (final pair in pairs) _inside(onY, pair.to)];
    if (arePointsTooClose(placesX) || arePointsTooClose(placesY)) {
      throw const _Refusal(PhotosRefusalReason.pointsTooClose);
    }

    final alignX = onX.align, alignY = onY.align;
    if (alignX == null && alignY == null) {
      if (data.inFrame.isNotEmpty) {
        final frame = data.inFrame.where((photo) => photo.align!.isFrame).firstOrNull ?? data.inFrame.first;
        throw _Refusal(PhotosRefusalReason.notInFrame, 'Line one of these up with ${data.nameOf(frame)} first.');
      }
      final isXFirst = data.ordered.firstWhere((photo) => photo.id == x || photo.id == y).id == x;
      final frame = isXFirst ? onX : onY;
      return _finish(
        data.withPhotoList({
          frame.id: const {
            'align': {'frame': true},
          },
          if (isXFirst) y: _aligned(onY, placesY, placesX) else x: _aligned(onX, placesX, placesY),
        }),
        note: isXFirst ? _movedInstead(onY) : null,
      );
    }
    if (alignX != null && alignX.isFrame && alignY != null && alignY.isFrame) {
      throw const _Refusal(PhotosRefusalReason.twoFrames);
    }
    if (alignY != null && (alignX == null || !alignX.isFrame)) {
      return _finish(data.withPhoto(x, _aligned(onX, placesX, placesY.map(alignY.transform.apply))));
    }
    return _finish(
      data.withPhoto(y, _aligned(onY, placesY, placesX.map(alignX!.transform.apply))),
      note: _movedInstead(onY),
    );
  });

  String _movedInstead(Photo photo) {
    final name = data.nameOf(photo);
    return '${name[0].toUpperCase()}${name.substring(1)} was moved to line them up.';
  }

  /// The change that lines [photo] up: its places [at] come to [to] in the
  /// frame. Those are finer than a photo's own points: a photo can be 20 times
  /// smaller in the frame.
  Map<String, Object?> _aligned(Photo photo, List<PhotoPoint> at, Iterable<PhotoPoint> to) {
    final places = [for (final point in to) PhotoPoint(roundTo(point.x, 1000000), roundTo(point.y, 1000000))];
    if (!places.every(isInFrameLimits)) throw const _Refusal(PhotosRefusalReason.outsideFrame);
    final align = changedJson(_partOf(photo, 'align', photo.align != null), {
      'frame': null,
      'points': List<Object?>.unmodifiable([
        for (final (index, point) in at.indexed)
          Map<String, Object?>.unmodifiable({'at': point.json, 'to': places[index].json}),
      ]),
    });
    if (readAlign(align) == null) throw const _Refusal(PhotosRefusalReason.scaleOutOfRange);
    return {'align': align};
  }

  /// Takes a photo out of the line-up. The others stay lined up with each
  /// other.
  PhotosOutcome resetAlign(String photo) => _edit(() {
    final old = _photo(photo);
    return _finish(_withoutLoneFrame(data.withPhoto(photo, const {'align': null}), taken: old.align != null));
  });

  /// [after], and when a photo was [taken] out of the frame and one is left in
  /// it alone, without that one's align.
  PhotosData _withoutLoneFrame(PhotosData after, {required bool taken}) =>
      taken && after.inFrame.length == 1 ? after.withPhoto(after.inFrame.single.id, const {'align': null}) : after;

  // Marks

  /// Adds a mark. A pin without a [number] gets the photo's next one. Thin a
  /// freehand outline first, with `thinLine`.
  PhotosOutcome addMark(
    String photo,
    MarkKind kind,
    List<PhotoPoint> points, {
    MarkColor color = MarkColor.red,
    String label = '',
    bool closed = false,
    int? number,
  }) => _edit(() {
    final on = _photo(photo);
    if (!kind.takes(points.length)) throw const _Refusal(PhotosRefusalReason.invalidPoints);
    if (points.length > PhotosLimits.outlinePoints) throw const _Refusal(PhotosRefusalReason.tooManyOutlinePoints);
    if (data.marksStoredOn(photo) >= PhotosLimits.marksOnPhoto) {
      throw const _Refusal(PhotosRefusalReason.tooManyMarksOnPhoto);
    }
    if (number != null && kind != MarkKind.pin) throw const _Refusal(PhotosRefusalReason.notAPin);
    final id = _freshId();
    final mark = Map<String, Object?>.unmodifiable({
      'id': id,
      'kind': kind.name,
      'points': _pointsJson(kind, [for (final point in points) _inside(on, point)]),
      if (kind == MarkKind.pin) 'number': _number(number ?? on.nextPinNumber),
      if (kind == MarkKind.outline && closed) 'closed': true,
      if (color != MarkColor.red) 'color': color.name,
      'label': ?_label(kind, label, ''),
    });
    final marks = List<Object?>.unmodifiable([...on.json['marks'] as List<Object?>? ?? const [], mark]);
    return _finish(data.withPhoto(photo, {'marks': marks}), created: [id]);
  });

  /// Moves marks together, no farther than the edge of their photos. A mark a
  /// file has outside its photo moves inwards only, and an axis that isn't moved
  /// keeps its numbers.
  PhotosOutcome moveMarks(Iterable<String> marks, double dx, double dy) => _edit(() {
    if (!dx.isFinite || !dy.isFinite) throw const _Refusal(PhotosRefusalReason.outsidePhoto);
    final ids = _marks(marks);
    final limits = MarkMoveLimits.of([for (final id in ids) (data.mark(id)!, data.photoOfMark(id)!)]);
    final by = limits.nearest(PhotoPoint(dx, dy)).rounded;
    if (by.x == 0 && by.y == 0) return const PhotosUnchanged();
    return _finish(
      data.withMarks(ids, (mark) {
        final stored = mark.json['points']! as List<Object?>;
        return changedJson(mark.json, {
          'points': List<Object?>.unmodifiable([
            for (final (index, point) in mark.points.indexed)
              _movedJson(stored[index], PhotoPoint(_moved(point.x, by.x), _moved(point.y, by.y))),
          ]),
        });
      }),
    );
  });

  /// [from] moved [by], to 0.01; as it is when it doesn't move.
  static double _moved(double from, double by) => by == 0 ? from : roundTo(from + by, 100);

  /// [to], in the photo or no farther outside than [from] is.
  static double _within(double from, double to, int size) =>
      to.clamp(math.min(0.0, from), math.max(size.toDouble(), from));

  /// The point [stored] is, at [to]: a number that stays is kept as it is.
  static List<Object?> _movedJson(Object? stored, PhotoPoint to) {
    final [x, y] = stored! as List<Object?>;
    return List.unmodifiable([x == to.x ? x : jsonNumber(to.x), y == to.y ? y : jsonNumber(to.y)]);
  }

  /// Moves the point [index] of a mark. One a file has outside the photo can move
  /// inwards, or along an axis.
  PhotosOutcome movePoint(String mark, int index, PhotoPoint to) => _edit(() {
    final old = _mark(mark);
    if (index < 0 || index >= old.points.length) throw const _Refusal(PhotosRefusalReason.notFound);
    final point = _inside(data.photoOfMark(mark)!, to, from: old.points[index]);
    if (old.kind.points > 1) _checkLength([...old.points]..[index] = point);
    final stored = old.json['points']! as List<Object?>;
    final points = List<Object?>.unmodifiable([...stored]..[index] = _movedJson(stored[index], point));
    return _finish(data.withMarks([mark], (_) => changedJson(old.json, {'points': points})));
  });

  /// An empty [label] takes it away; a text mark needs one.
  PhotosOutcome setLabel(String mark, String label) => _edit(() {
    final old = _mark(mark), text = _label(old.kind, label, old.label);
    return _finish(data.withMarks([mark], (_) => changedJson(old.json, {'label': text})));
  });

  PhotosOutcome setColor(Iterable<String> marks, MarkColor color) => _edit(
    () => _finish(
      data.withMarks(
        _marks(marks),
        (mark) => mark.color == color
            ? mark.json
            : changedJson(mark.json, {'color': color == MarkColor.red ? null : color.name}),
      ),
    ),
  );

  PhotosOutcome setNumber(String mark, int number) => _edit(() {
    final old = _mark(mark);
    if (old.kind != MarkKind.pin) throw const _Refusal(PhotosRefusalReason.notAPin);
    return _finish(data.withMarks([mark], (_) => changedJson(old.json, {'number': _number(number)})));
  });

  /// Deletes marks. What they follow stays until it is deleted.
  PhotosOutcome deleteMarks(Iterable<String> marks) => _edit(() => _finish(data.withMarks(_marks(marks), (_) => null)));

  // Followed marks

  /// Makes a line or an outline follow [track], at most one on each photo.
  PhotosOutcome follow(String mark, String track) => _edit(() {
    final followed = _track(track);
    final old = _measured(mark), other = data.photoOfMark(mark)!.markOf(followed);
    if (old.trackId == track) return const PhotosUnchanged();
    if (other != null) throw const _Refusal(PhotosRefusalReason.alreadyFollowed);
    return _finish(data.withMarks([mark], (_) => changedJson(old.json, {'track': track})));
  });

  /// Makes a new name and lets [mark] follow it, in one step.
  PhotosOutcome followNew(String mark, String name) => _edit(() {
    final old = _measured(mark), track = _newTrack(name), id = track['id']! as String;
    return _finish(
      data.withTracks([...data.tracksJson, track]).withMarks([mark], (_) => changedJson(old.json, {'track': id})),
      created: [id],
    );
  });

  PhotosOutcome unfollow(String mark) => _edit(() {
    final old = _measured(mark);
    return _finish(data.withMarks([mark], (_) => changedJson(old.json, const {'track': null})));
  });

  PhotosOutcome addTrack(String name) => _edit(() {
    final track = _newTrack(name);
    return _finish(data.withTracks([...data.tracksJson, track]), created: [track['id']! as String]);
  });

  PhotosOutcome renameTrack(String track, String name) => _edit(() {
    final old = _track(track), text = _name(name, old.name);
    return _finish(
      data.withTracks([
        for (final item in data.tracksJson) identical(item, old.json) ? changedJson(old.json, {'name': text}) : item,
      ]),
    );
  });

  /// Deletes a name. Its marks stay and follow nothing.
  PhotosOutcome deleteTrack(String track) => _edit(() {
    _track(track);
    final marks = [
      for (final photo in data.photos)
        for (final mark in photo.marks)
          if (mark.trackId == track) mark.id,
    ];
    return _finish(
      data.withMarks(marks, (mark) => changedJson(mark.json, const {'track': null})).without(data.placeOfTrack(track)),
      note: marks.isEmpty
          ? null
          : '${counted(marks.length, 'mark')} ${marks.length == 1 ? 'isn\'t' : 'aren\'t'} followed any more.',
    );
  });

  // The box

  PhotosOutcome setUnit(PhotosUnit unit) => _edit(() => _finish(data.withKeys({'unit': unit.id})));

  /// Deletes an item of `PhotosData.unusable`: refused when it isn't at its
  /// place any more.
  PhotosOutcome deleteUnusable(UnusableItem item) => _edit(() {
    final there = data.unusable.any((other) => other.place == item.place && jsonEquals(other.json, item.json));
    return there ? _finish(data.without(item.place)) : throw const _Refusal(PhotosRefusalReason.notFound);
  });

  /// Takes out what can't be saved and nothing else: whole marks and names, and
  /// of a photo or the box the part that holds it. A photo goes only when the
  /// part is one it can't be without. This can't be undone.
  PhotosOutcome removeUnwritable() {
    if (data.isWritable) return const PhotosUnchanged();
    var photos = 0, others = 0;
    List<Object?> writable(Object? value) {
      final items = value! as List<Object?>;
      final kept = [
        for (final item in items)
          if (isJsonWritable(item)) item,
      ];
      others += items.length - kept.length;
      return List.unmodifiable(kept);
    }

    /// The changes that take out what can't be saved.
    Map<String, Object?> cut(Map<String, Object?> json, bool Function(String key) isList) => {
      for (final MapEntry(:key, :value) in json.entries)
        if (!isJsonWritable(value))
          key: isList(key)
              ? switch (writable(value)) {
                  [] => null,
                  final kept => kept,
                }
              : () {
                  others++;
                  return null;
                }(),
    };

    final kept = <Object?>[];
    for (final item in data.photosJson) {
      if (isJsonWritable(item)) {
        kept.add(item);
      } else if (item is Map<String, Object?> &&
          const ['id', 'file', 'width', 'height'].every((key) => isJsonWritable(item[key]))) {
        kept.add(changedJson(item, cut(item, (key) => key == 'marks' && item[key] is List)));
      } else {
        photos++;
      }
    }
    final after = data.photosJson.every(isJsonWritable) ? data : data.withPhotos(kept);
    final whole = after.withKeys(cut(after.json, (key) => key == 'tracks'));
    final parts = [
      if (photos > 0) counted(photos, 'photo'),
      if (others > 0) counted(others, photos > 0 ? 'other item' : 'item'),
    ];
    return PhotosChanged(
      _withoutLoneFrame(whole, taken: whole.inFrame.length < data.inFrame.length),
      null,
      note:
          '${parts.join(' and ')} that couldn\'t be saved ${photos + others == 1 ? 'was' : 'were'} removed. '
          'This can\'t be undone.',
    );
  }

  // The parts of an edit

  PhotosOutcome _edit(PhotosOutcome Function() edit) {
    if (!data.isWritable) return const PhotosRefused(PhotosRefusalReason.unwritable);
    try {
      return edit();
    } on _Refusal catch (refusal) {
      return PhotosRefused(refusal.reason, refusal.message);
    }
  }

  PhotosOutcome _finish(PhotosData after, {String? note, List<String> created = const []}) {
    if (after == data) return const PhotosUnchanged();
    for (final (count, had, most, reason) in [
      (after.photoCount, data.photoCount, PhotosLimits.photos, PhotosRefusalReason.tooManyPhotos),
      (after.markCount, data.markCount, PhotosLimits.marks, PhotosRefusalReason.tooManyMarks),
      (after.pointCount, data.pointCount, PhotosLimits.points, PhotosRefusalReason.tooManyPoints),
      (after.trackCount, data.trackCount, PhotosLimits.tracks, PhotosRefusalReason.tooManyTracks),
      (after.encodedBytes!, data.encodedBytes!, PhotosLimits.encodedBytes, PhotosRefusalReason.tooLarge),
    ]) {
      if (count > most && count > had) throw _Refusal(reason);
    }
    // An item that repeated the id of a deleted one would come to life.
    final repeated = Set<Object?>.identity()
      ..addAll([
        for (final item in data.unusable)
          if (item.isRepeated) item.json,
      ]);
    if (repeated.isNotEmpty) {
      final came =
          after.photos.any(
            (photo) => repeated.contains(photo.json) || photo.marks.any((mark) => repeated.contains(mark.json)),
          ) ||
          after.tracks.any((track) => repeated.contains(track.json));
      if (came) throw const _Refusal(PhotosRefusalReason.repeatedId);
    }
    return PhotosChanged(
      after,
      PhotosSwap(before: data, after: after),
      note: note,
      created: List.unmodifiable(created),
    );
  }

  Photo _photo(String id) => data.photo(id) ?? _missing(id);
  PhotoMark _mark(String id) => data.mark(id) ?? _missing(id);
  PhotoTrack _track(String id) => data.track(id) ?? _missing(id);

  Never _missing(String id) =>
      throw _Refusal(data.hasId(id) ? PhotosRefusalReason.unusableItem : PhotosRefusalReason.notFound);

  Set<String> _marks(Iterable<String> ids) => {for (final id in ids) _mark(id).id};

  PhotoMark _measured(String id) {
    final mark = _mark(id);
    return mark.kind.isMeasured ? mark : throw const _Refusal(PhotosRefusalReason.notMeasured);
  }

  String _freshId([List<String> also = const []]) {
    while (true) {
      final id = _newId();
      if (!data.hasId(id) && !also.contains(id)) return id;
    }
  }

  Map<String, Object?> _newTrack(String name) => Map.unmodifiable({'id': _freshId(), 'name': _name(name, '')});

  /// The part [key] of [photo] to change, for its unknown keys; a new one for a
  /// part that can't be used.
  static Map<String, Object?> _partOf(Photo photo, String key, bool isUsable) =>
      isUsable ? photo.json[key]! as Map<String, Object?> : const {};

  /// [point] to 0.01, when it is in the photo. A point moved [from] one a file has
  /// outside may be there too, but no farther out, and keeps an axis that didn't
  /// move.
  static PhotoPoint _inside(Photo photo, PhotoPoint point, {PhotoPoint? from}) {
    double axis(double to, double? from, int size) {
      if (to == from) return to;
      if (!to.isFinite || _within(from ?? 0, to, size) != to) throw const _Refusal(PhotosRefusalReason.outsidePhoto);
      return _within(from ?? 0, roundTo(to, 100), size);
    }

    return PhotoPoint(axis(point.x, from?.x, photo.width), axis(point.y, from?.y, photo.height));
  }

  static List<Object?> _pointsJson(MarkKind kind, List<PhotoPoint> points) {
    if (kind.points > 1) _checkLength(points);
    return List.unmodifiable([for (final point in points) point.json]);
  }

  static void _checkLength(List<PhotoPoint> points) {
    if (pathLength(points) == 0) throw const _Refusal(PhotosRefusalReason.noLength);
  }

  static int _number(int number) => number >= 1 && number <= PhotosLimits.pinNumber
      ? number
      : throw const _Refusal(PhotosRefusalReason.invalidNumber);

  static String? _label(MarkKind kind, String label, String old) {
    final text = _text(label, old, PhotosLimits.labelLength, PhotosRefusalReason.invalidLabel);
    if (text == null && kind == MarkKind.text) throw const _Refusal(PhotosRefusalReason.emptyText);
    return text;
  }

  static String _name(String name, String old) =>
      _text(name, old, PhotosLimits.nameLength, PhotosRefusalReason.invalidName) ??
      (throw const _Refusal(PhotosRefusalReason.invalidName));

  /// [text] as it is stored, null when it is empty. One over the cap is taken
  /// only in place of a longer [old] one.
  static String? _text(String text, String old, int most, PhotosRefusalReason reason) {
    final typed = text.trim();
    if (typed.contains(controlCharacters) || typed.length > most && typed.length > old.length) throw _Refusal(reason);
    return typed.isEmpty ? null : typed;
  }
}
