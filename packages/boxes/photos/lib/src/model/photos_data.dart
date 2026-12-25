// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'json_value.dart';
import 'photo_align.dart';
import 'photo_date.dart';
import 'photo_mark.dart';
import 'photo_measure.dart';
import 'photo_point.dart';
import 'photos_limits.dart';
import 'photos_text.dart';
import 'photos_units.dart';

/// A photo of the box. A view of its [json]: a change makes a new one.
final class Photo {
  Photo._(this.json, this.id, this.file, this.width, this.height, this.marks);

  /// Unmodifiable.
  final Map<String, Object?> json;

  final String id;

  /// The file as an `AttachmentRef` writes it. It may still have neither a
  /// folder file nor bytes that can be read.
  final Map<String, Object?> file;

  /// The size in pixels, as it is shown.
  final int width;
  final int height;

  /// The marks that can be used, in the order of adding.
  final List<PhotoMark> marks;

  /// The content hash of the file.
  String get hash => file['hash']! as String;

  /// Whether the file is in the page rather than in its folder.
  bool get isEmbedded => file['data'] is String;

  /// Null when it isn't known, or can't be read.
  late final PhotoDate? date = PhotoDate.tryParse(json['date']);

  /// Whether [date] is the photo's own, not a typed one.
  bool get isDateFromPhoto => date != null && json['dateFrom'] == 'photo';

  /// Empty when it has none.
  String get caption => json['caption'] as String? ?? '';

  /// Null when it has none, or one that can't be used.
  late final PhotoScale? scale = readScale(json['scale']);

  /// How it is lined up; null when it isn't, or can't be read.
  late final PhotoAlign? align = readAlign(json['align']);

  /// How far the line-up is off at its worst place, or null when that can't be
  /// known: see [PhotoAlign.errorPixels].
  PhotoLength? get alignError => switch (align?.errorPixels) {
    final pixels? => PhotoLength(pixels, scale?.metersPerPixel),
    null => null,
  };

  /// What to say of the line-up, or null when the photo has none.
  String? alignText(PhotosUnit unit) {
    if (align == null) return null;
    if (align!.isFrame) return 'The others are lined up with this photo.';
    final error = alignError;
    if (error == null) return '${align!.pairs.length} points: the fit can\'t be checked';
    final length = error.isScaled ? ' (${error.text(unit)})' : '';
    final through = align!.isDirect ? '' : ' to the lined-up photos';
    return 'Off by up to ${fixed(error.pixels, 1)} pixels$length$through';
  }

  /// The length of [mark], one of this photo's.
  PhotoLength lengthOf(PhotoMark mark) => PhotoLength(mark.pixels, scale?.metersPerPixel);

  /// The mark that follows [track]: the first, when stored data has more.
  PhotoMark? markOf(PhotoTrack track) => marks.where((mark) => mark.trackId == track.id).firstOrNull;

  /// The number a new pin gets: one above the highest.
  int get nextPinNumber => marks.fold(0, (most, mark) => math.max(most, mark.number)) + 1;

  bool contains(PhotoPoint point) => point.x >= 0 && point.y >= 0 && point.x <= width && point.y <= height;

  /// The place in the photo nearest to [point].
  PhotoPoint nearest(PhotoPoint point) =>
      PhotoPoint(point.x.clamp(0, width).toDouble(), point.y.clamp(0, height).toDouble());
}

/// A name that marks on several photos follow.
final class PhotoTrack {
  PhotoTrack._(this.json, this.id, this.name);

  /// Unmodifiable.
  final Map<String, Object?> json;
  final String id;
  final String name;
}

/// Where an [UnusableItem] is, by index: a photo, a mark of a photo, or a
/// track.
typedef PhotosPlace = ({int? photo, int? mark, int? track});

/// A photo, mark or track this version can't use, kept as it was read. It has
/// no address but its place.
final class UnusableItem {
  UnusableItem._(this.place, this.json, {required this.isRepeated});

  final PhotosPlace place;
  final Object? json;

  /// Whether only its id is wrong: another item has it.
  final bool isRepeated;
}

/// A Photo comparison box's data. Immutable: `PhotosCommands` makes the next
/// one.
///
/// It is a view of its [json]. What no edit touched is the JSON it was read
/// from, unknown keys and items this version can't use included.
final class PhotosData {
  PhotosData._(this.json) {
    final taken = <String>{}, photos = <Photo>[], tracks = <PhotoTrack>[], unusable = <UnusableItem>[];
    for (final (index, item) in _photosJson.indexed) {
      debugWork++;
      if (item is Map<String, Object?>) {
        _ids.add(item['id']);
        if (item['marks'] case final List<Object?> marks) {
          _photoMarks[index] = marks.length;
          _markCount += marks.length;
          for (final mark in marks) {
            debugWork++;
            if (mark is! Map<String, Object?>) continue;
            _ids.add(mark['id']);
            if (mark['points'] case final List<Object?> points) _pointCount += points.length;
          }
        }
      }
      final id = _photoIdOf(item);
      if (id == null || !taken.add(id)) {
        unusable.add(UnusableItem._((photo: index, mark: null, track: null), item, isRepeated: id != null));
        continue;
      }
      final json = item! as Map<String, Object?>, marks = <PhotoMark>[];
      for (final (markIndex, markJson) in (json['marks'] as List<Object?>? ?? const []).indexed) {
        final mark = markJson is Map<String, Object?> ? readMark(markJson) : null;
        if (mark == null || !taken.add(mark.id)) {
          final place = (photo: index, mark: markIndex, track: null);
          unusable.add(UnusableItem._(place, markJson, isRepeated: mark != null));
        } else {
          marks.add(mark);
          _markPlaces[mark.id] = (index, markIndex);
        }
      }
      final photo = Photo._(
        json,
        id,
        json['file']! as Map<String, Object?>,
        json['width']! as int,
        json['height']! as int,
        List.unmodifiable(marks),
      );
      photos.add(photo);
      _photoPlaces[id] = (index, photo);
    }
    for (final (index, item) in _tracksJson.indexed) {
      debugWork++;
      if (item is Map<String, Object?>) _ids.add(item['id']);
      final track = switch (item) {
        {'id': final String id, 'name': final String name} => PhotoTrack._(item as Map<String, Object?>, id, name),
        _ => null,
      };
      if (track == null || !taken.add(track.id)) {
        unusable.add(UnusableItem._((photo: null, mark: null, track: index), item, isRepeated: track != null));
      } else {
        tracks.add(track);
        _trackPlaces[track.id] = (index, track);
      }
    }
    this.photos = List.unmodifiable(photos);
    this.tracks = List.unmodifiable(tracks);
    this.unusable = List.unmodifiable(unusable);
  }

  /// A box without photos.
  factory PhotosData.empty([PhotosUnit unit = PhotosUnit.cm]) => PhotosData.read({'v': 1, 'unit': unit.id});

  /// Reads [source]. Throws a [FormatException] for data this version can't
  /// read at all.
  factory PhotosData.read(Object? source) {
    if (source is! Map) throw const FormatException('A Photo comparison box holds an object.');
    if (source['v'] != 1) throw const FormatException('Not a version 1 photo comparison.');
    for (final key in const ['photos', 'tracks']) {
      if (source.containsKey(key) && source[key] is! List) throw FormatException('"$key" is no list.');
    }
    return PhotosData._(freezeJson(source)! as Map<String, Object?>);
  }

  /// The id of the photo [json] is, or null when it can't be used, whatever
  /// its scale, align, date and marks are.
  static String? _photoIdOf(Object? json) {
    if (json is! Map<String, Object?>) return null;
    return switch (json) {
      {
        'id': final String id,
        'file': {'name': String(), 'hash': String(), 'size': final int size},
        'width': final int width,
        'height': final int height,
      }
          when size >= 0 &&
              width >= 1 &&
              height >= 1 &&
              json['caption'] is String? &&
              (!json.containsKey('marks') || json['marks'] is List) =>
        id,
      _ => null,
    };
  }

  /// The encoded data. Unmodifiable.
  final Map<String, Object?> json;

  /// The photos that can be used, in the order of adding.
  late final List<Photo> photos;

  /// The followed names that can be used.
  late final List<PhotoTrack> tracks;

  /// What this version can't show, each with its place.
  late final List<UnusableItem> unusable;

  final Map<String, (int, Photo)> _photoPlaces = {};
  final Map<String, (int, int)> _markPlaces = {};
  final Map<String, (int, PhotoTrack)> _trackPlaces = {};
  final Set<Object?> _ids = {};
  final Map<int, int> _photoMarks = {};

  List<Object?> get _photosJson => json['photos'] as List<Object?>? ?? const [];
  List<Object?> get _tracksJson => json['tracks'] as List<Object?>? ?? const [];

  // How much is stored, what can't be used too: what the caps count.
  int get photoCount => _photosJson.length;
  int get trackCount => _tracksJson.length;
  int get markCount => _markCount;
  int get pointCount => _pointCount;
  int _markCount = 0;
  int _pointCount = 0;

  /// The unit lengths are shown in; cm for one this version doesn't know.
  late final PhotosUnit unit = PhotosUnit.tryParse(json['unit']) ?? PhotosUnit.cm;

  /// The usable photo with [id].
  Photo? photo(String id) => _photoPlaces[id]?.$2;

  /// The usable mark with [id].
  PhotoMark? mark(String id) => switch (_markPlaces[id]) {
    (final photo, final mark) => readMark(_marksJson(photo)[mark]! as Map<String, Object?>),
    null => null,
  };

  /// The photo the usable mark with [id] is on.
  Photo? photoOfMark(String id) => switch (_markPlaces[id]) {
    (final photo, _) => this.photo((_photosJson[photo]! as Map<String, Object?>)['id']! as String),
    null => null,
  };

  /// The usable track with [id].
  PhotoTrack? track(String id) => _trackPlaces[id]?.$2;

  /// What [mark] follows, or null: a mark may name something that is gone.
  PhotoTrack? trackOf(PhotoMark mark) => mark.trackId == null ? null : track(mark.trackId!);

  /// Whether any item has [id], one that can't be used too.
  bool hasId(String id) => _ids.contains(id);

  /// How to call [photo] in a sentence: its caption, its date, or that it has
  /// none.
  String nameOf(Photo photo) {
    final caption = oneLine(photo.caption, 60);
    if (caption.isNotEmpty) return '"$caption"';
    return photo.date == null ? 'the photo without a date' : 'the photo of ${photo.date!.text}';
  }

  /// Every usable photo by date, one without a time before the times of its
  /// day, then in the order of adding; the undated last.
  late final List<Photo> ordered = _byDate(photos);

  static List<Photo> _byDate(List<Photo> photos) {
    final places = [for (final (index, photo) in photos.indexed) (index, photo)];
    places.sort((a, b) {
      final first = a.$2.date, second = b.$2.date;
      final by = first == null || second == null
          ? (first == null ? 1 : 0) - (second == null ? 1 : 0)
          : first.compareTo(second);
      return by != 0 ? by : a.$1 - b.$1;
    });
    return List.unmodifiable([for (final (_, photo) in places) photo]);
  }

  /// The photos that are lined up with each other, in shown order.
  late final List<Photo> inFrame = List.unmodifiable(ordered.where((photo) => photo.align != null));

  /// What to show: stored data can be over the caps.
  late final PhotosShown shown = PhotosShown._(this);

  /// Whether the box can be saved. One that can't takes no edit but
  /// `PhotosCommands.removeUnwritable`.
  bool get isWritable => encodedBytes != null;

  /// The UTF-8 bytes of the encoded data without embedded photos, or null when
  /// a number in it can't be saved.
  late final int? encodedBytes = objectBytes(
    json,
    (key, value) => (key == 'photos' || key == 'tracks')
        ? listBytes(value! as List<Object?>, key == 'photos' ? photoBytes : _itemBytes)
        : jsonBytes(value),
  );

  /// The bytes of the embedded photos together.
  late final int embeddedBytes = _photosJson.fold(0, (sum, photo) => sum + embeddedBytesOf(photo));

  /// The content hashes of all photos, also of those that can't be used.
  late final Set<String> hashes = {
    for (final photo in _photosJson)
      if (photo case {'file': {'hash': final String hash}}) hash,
  };

  /// The files the photos have in the page's folder, also of those that can't
  /// be used.
  List<String> get folderFiles => {
    for (final photo in _photosJson)
      if (photo case {'file': {'file': final String file}} when file.isNotEmpty) file,
  }.toList();

  /// This box with the file of [photo] kept another way: under the name [file]
  /// in the page's folder, or as [data], its bytes in base64. Nothing else
  /// changes. For a conversion, not an edit.
  PhotosData withPhotoFile(String photo, {String? file, String? data}) {
    assert((file == null) != (data == null));
    return withPhoto(photo, {
      'file': changedJson(this.photo(photo)!.file, {'file': file, 'data': data}),
    });
  }

  List<Object?> _marksJson(int photo) => (_photosJson[photo]! as Map<String, Object?>)['marks']! as List<Object?>;

  @override
  bool operator ==(Object other) => identical(this, other) || (other is PhotosData && jsonEquals(json, other.json));

  @override
  int get hashCode => jsonHash(json);
}

/// The next version of a box, for the edits: values given are unmodifiable.
extension PhotosChanges on PhotosData {
  /// With other top-level [keys], a null taking a key away.
  PhotosData withKeys(Map<String, Object?> keys) => PhotosData._(changedJson(json, keys));

  PhotosData withPhotos(Iterable<Object?> photos) => withKeys({'photos': _listOf(photos)});
  PhotosData withTracks(Iterable<Object?> tracks) => withKeys({'tracks': _listOf(tracks)});

  /// An empty list isn't written.
  static List<Object?>? _listOf(Iterable<Object?> items) => items.isEmpty ? null : List.unmodifiable(items);

  List<Object?> get photosJson => _photosJson;
  List<Object?> get tracksJson => _tracksJson;

  /// With [changes] to the keys of the usable photo [id].
  PhotosData withPhoto(String id, Map<String, Object?> changes) => withPhotoList({id: changes});

  PhotosData withPhotoList(Map<String, Map<String, Object?>> changes) {
    final photos = [..._photosJson];
    changes.forEach((id, change) {
      final (index, photo) = _photoPlaces[id]!;
      photos[index] = changedJson(photo.json, change);
    });
    return withPhotos(photos);
  }

  /// With what [change] makes of each usable mark in [ids]; null takes it away.
  PhotosData withMarks(Iterable<String> ids, Map<String, Object?>? Function(PhotoMark mark) change) {
    final changed = <int, Map<int, Map<String, Object?>?>>{};
    for (final id in ids) {
      final (photo, mark) = _markPlaces[id]!;
      (changed[photo] ??= {})[mark] = change(this.mark(id)!);
    }
    final photos = [..._photosJson];
    changed.forEach((index, marks) {
      photos[index] = changedJson(photos[index]! as Map<String, Object?>, {
        'marks': _listOf([
          for (final (place, mark) in _marksJson(index).indexed)
            if (!marks.containsKey(place)) mark else ?marks[place],
        ]),
      });
    });
    return withPhotos(photos);
  }

  /// Without the item at [place].
  PhotosData without(PhotosPlace place) {
    List<Object?> cut(List<Object?> items, int at) => [
      for (final (index, item) in items.indexed)
        if (index != at) item,
    ];
    if (place.track case final track?) return withTracks(cut(_tracksJson, track));
    final photo = place.photo!, mark = place.mark;
    if (mark == null) return withPhotos(cut(_photosJson, photo));
    return withPhotos([
      for (final (index, item) in _photosJson.indexed)
        index == photo
            ? changedJson(item! as Map<String, Object?>, {'marks': _listOf(cut(_marksJson(photo), mark))})
            : item,
    ]);
  }

  PhotosPlace placeOfPhoto(String id) => (photo: _photoPlaces[id]!.$1, mark: null, track: null);
  PhotosPlace placeOfTrack(String id) => (photo: null, mark: null, track: _trackPlaces[id]!.$1);

  /// How many marks are stored with a photo, those that can't be used too.
  int marksStoredOn(String photo) => _photoMarks[_photoPlaces[photo]!.$1] ?? 0;
}

/// What a box shows of its data: everything, or as much as the caps allow.
/// Beside a list that is cut, say `… 12 more aren't shown` ([moreText]).
final class PhotosShown {
  PhotosShown._(PhotosData data)
    : tracks = List.unmodifiable(data.tracks.take(PhotosLimits.tracks)),
      morePhotos = math.max(0, data.photos.length - PhotosLimits.photos),
      moreTracks = math.max(0, data.tracks.length - PhotosLimits.tracks) {
    var marks = 0, points = 0;
    for (final photo in data.photos.take(PhotosLimits.photos)) {
      final kept = <PhotoMark>[];
      for (final mark in photo.marks) {
        final fits =
            kept.length < PhotosLimits.marksOnPhoto &&
            marks < PhotosLimits.marks &&
            mark.points.length <= PhotosLimits.outlinePoints &&
            points + mark.points.length <= PhotosLimits.points;
        if (!fits) {
          _moreMarks++;
          continue;
        }
        marks++;
        points += mark.points.length;
        kept.add(mark);
      }
      _marks[photo.id] = List.unmodifiable(kept);
    }
    photos = PhotosData._byDate([...data.photos.take(PhotosLimits.photos)]);
  }

  /// In shown order, see `PhotosData.ordered`.
  late final List<Photo> photos;
  final List<PhotoTrack> tracks;
  final Map<String, List<PhotoMark>> _marks = {};

  final int morePhotos;
  int get moreMarks => _moreMarks;
  int _moreMarks = 0;
  final int moreTracks;

  /// The marks to show on [photo], one of [photos].
  List<PhotoMark> marksOf(Photo photo) => _marks[photo.id] ?? const [];

  /// `… 12 more aren't shown`.
  static String moreText(int count) => '… ${groupedCount(count)} more ${count == 1 ? 'isn\'t' : 'aren\'t'} shown';
}

/// The bytes in base64 [json], a photo, holds of its file.
int embeddedBytesOf(Object? json) {
  if (json case {'file': {'data': final String data}}) {
    final padding = data.endsWith('==')
        ? 2
        : data.endsWith('=')
        ? 1
        : 0;
    return math.max(0, data.length ~/ 4 * 3 + data.length % 4 * 3 ~/ 4 - padding);
  }
  return 0;
}

/// The size of each item, -1 for one that can't be written: an edit measures
/// only what it changed.
final Expando<int> _sizes = Expando();

int? _kept(Object json, int? Function() measure) {
  final size = _sizes[json] ??= measure() ?? -1;
  return size < 0 ? null : size;
}

int? _itemBytes(Object? json) => json is Map ? _kept(json, () => jsonBytes(json)) : jsonBytes(json);

/// The bytes of the photo [json] as it is written, without its embedded file;
/// null for one that can't be.
int? photoBytes(Object? json) => json is! Map<String, Object?>
    ? jsonBytes(json)
    : _kept(
        json,
        () => objectBytes(
          json,
          (key, value) => switch (value) {
            final List<Object?> marks when key == 'marks' => listBytes(marks, _itemBytes),
            final Map<String, Object?> file when key == 'file' && file['data'] is String => jsonBytes(
              changedJson(file, const {'data': null}),
            ),
            _ => jsonBytes(value),
          },
        ),
      );
