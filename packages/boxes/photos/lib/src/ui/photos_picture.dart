// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../photos_model.dart';
import '../model/photos_text.dart' show counted;
import 'photo_pane.dart';
import 'photo_pictures.dart';
import 'photo_viewport.dart';
import 'photos_compare.dart' show isStackedIn, percentText, sideBySideAreas;
import 'photos_look.dart';
import 'photos_session.dart';

const Key photosPictureKey = ValueKey('photos-picture');

/// What an export of a box shows: the comparison of the session as it is now, or
/// one photo.
@immutable
final class PhotosSubject {
  const PhotosSubject.photo(Photo this.photo) : pair = null, mode = CompareMode.single, divider = 0, strength = 0;

  /// A box without photos.
  const PhotosSubject.none() : photo = null, pair = null, mode = CompareMode.single, divider = 0, strength = 0;

  PhotosSubject.comparison(PhotosPair this.pair, PhotosSession session)
    : photo = null,
      mode = session.mode,
      divider = session.divider.value,
      strength = session.strength.value;

  /// The comparison [session] has of the photos in [data]; null for none.
  static PhotosSubject? comparisonOf(PhotosSession session, PhotosData data) => switch (session.pairOf(data)) {
    final pair? => PhotosSubject.comparison(pair, session),
    null => null,
  };

  /// What the page shows.
  static PhotosSubject ofPage(PhotosData data) => switch (newestPhoto(data)) {
    final photo? => PhotosSubject.photo(photo),
    null => const PhotosSubject.none(),
  };

  final Photo? photo;
  final PhotosPair? pair;
  final CompareMode mode;
  final double divider;
  final double strength;

  List<Photo> get photos => [?photo, ?pair?.before, ?pair?.after];
}

/// The pictures of the photos that are exported now. A view is drawn at once, so
/// they are loaded before.
final class ExportedPhotos {
  final Map<(String, int), (ui.Image, int)> _held = {};
  final Map<PhotosData, PhotosSubject?> _drawn = Map.identity();
  final Map<PhotosData, PhotosSubject> _loaded = Map.identity();

  /// How many pictures there are.
  @visibleForTesting
  int get length => _held.length;

  static (String, int) _keyOf(Photo photo, int longSide) => (photo.hash, photoPictureStep(longSide));

  /// The largest picture there is of [photo], which stays this object's.
  ui.Image? operator [](Photo photo) => _held.entries
      .where((entry) => entry.key.$1 == photo.hash)
      .fold<MapEntry<(String, int), (ui.Image, int)>?>(
        null,
        (best, entry) => best == null || entry.key.$2 > best.key.$2 ? entry : best,
      )
      ?.value
      .$1;

  /// Loads the picture of [photo] and holds it until [release]. Nothing is held
  /// when what comes isn't [PhotoPictureState.shown].
  Future<PhotoPictureState> hold(Photo photo, AttachmentStore? store, {required int longSide}) async {
    final key = _keyOf(photo, longSide);
    if (_retain(key)) return PhotoPictureState.shown;
    final (:image, :state) = await loadPhotoPicture(photo, store, longSide: longSide);
    if (image == null) return state;
    // Another export may have been faster.
    if (_retain(key)) {
      image.dispose();
    } else {
      _held[key] = (image, 1);
    }
    return state;
  }

  bool _retain((String, int) key) {
    final held = _held[key];
    if (held == null) return false;
    _held[key] = (held.$1, held.$2 + 1);
    return true;
  }

  /// Ends one [hold]; the last one frees the picture.
  void release(Photo photo, {required int longSide}) {
    final key = _keyOf(photo, longSide);
    final (image, count) = _held[key]!;
    if (count > 1) {
      _held[key] = (image, count - 1);
    } else {
      _held.remove(key);
      image.dispose();
    }
  }

  /// The photos of [subject] are loaded for an export of [data]. Its view shows
  /// them until [showNoMore], also when the user goes to other photos meanwhile.
  void show(PhotosData data, PhotosSubject subject) => _loaded[data] = subject;

  /// Ends one [show]; that of a later export stays.
  void showNoMore(PhotosData data, PhotosSubject subject) {
    if (identical(_loaded[data], subject)) _loaded.remove(data);
  }

  /// What the photos of an export of [data] are loaded for; null for none.
  PhotosSubject? subjectOf(PhotosData data) => _loaded[data];

  /// The view for an export of [data] is made, and shows [subject].
  void draws(PhotosData data, PhotosSubject subject) => _drawn[data] = subject;

  /// What was shown of [data]; null when no view was made.
  PhotosSubject? takeDrawn(PhotosData data) => _drawn.remove(data);
}

/// A line under the picture, with the color of the marks it is about.
typedef PhotosPictureLine = ({String text, List<MarkColor> colors});

/// The lengths of the followed marks on what [subject] shows.
List<PhotosPictureLine> photosPictureLegend(PhotosData data, PhotosSubject subject) {
  final unit = data.unit, pair = subject.pair;
  PhotoMark? markOf(Photo? photo, PhotoTrack track) =>
      photo == null ? null : data.shown.marksOf(photo).where((mark) => mark.trackId == track.id).firstOrNull;
  final lines = <PhotosPictureLine>[];
  for (final track in data.shown.tracks) {
    final name = oneLine(track.name, PhotosLimits.nameLength);
    if (pair == null) {
      final mark = markOf(subject.photo, track);
      if (mark == null) continue;
      lines.add((text: '$name: ${lengthTag(subject.photo!.lengthOf(mark), unit)}', colors: [mark.color]));
      continue;
    }
    final marks = {for (final side in PhotoSide.values) side: markOf(pair[side], track)};
    if (marks.values.every((mark) => mark == null)) continue;
    PhotoLength? length(PhotoSide side) => marks[side] == null ? null : pair[side].lengthOf(marks[side]!);
    final first = length(PhotoSide.before)?.meters, last = length(PhotoSide.after)?.meters;
    lines.add((
      text:
          '$name: '
          '${[for (final side in PhotoSide.values) '${side.label} ${length(side) == null ? '—' : lengthTag(length(side)!, unit)}', if (first != null && last != null) 'change ${unit.change(last - first)}'].join(', ')}',
      colors: {for (final mark in marks.values) ?mark?.color}.toList(),
    ));
  }
  return lines;
}

/// How the photos of [subject] are lined up, and whether their lengths can be
/// trusted.
List<String> photosPictureFacts(PhotosData data, PhotosSubject subject) {
  final pair = subject.pair, photos = subject.photos;
  if (photos.isEmpty) return const [];
  final without = [
    for (final side in PhotoSide.values)
      if (pair != null && pair[side].scale == null) side.label,
  ];
  final isUnscaled = photos.every((photo) => photo.scale == null);
  return [
    if (subject.mode == CompareMode.overlay)
      'After is ${percentText(subject.strength)} over Before, whose marks are dashed.',
    if (pair != null)
      pair.isLinedUp
          ? [
              'Lined up.',
              ...{
                for (final photo in photos)
                  if (!photo.align!.isFrame) '${photo.alignText(data.unit)}.',
              },
            ].join(' ')
          : 'Not lined up.',
    if (!isUnscaled) scaleSentence,
    if (isUnscaled)
      '$noScaleText: lengths are in pixels of the photo.'
    else if (without.isNotEmpty)
      '${without.single} has no scale.',
  ];
}

/// Where everything is in the picture of a box of a size, for the picture itself
/// and for what is said with it.
final class PhotosPictureLayout {
  PhotosPictureLayout(PhotosData data, this.subject, Size box, this.look, {Set<String> missing = const {}})
    // The host makes fewer pixels than a large box is wide: laid out smaller, a
    // text has the pixels it has on the screen.
    : size = box * exportRasterSize(box, 1).scale {
    final legend = photosPictureLegend(data, subject);
    final facts = photosPictureFacts(data, subject);
    final most = size.height / 2;
    var height = 0.0;
    bool add(String text, [List<MarkColor> colors = const []]) {
      final width = size.width - 2 * _side - colors.length * _sample;
      if (width <= 0) return false;
      final painter = _text(text, width, lines: 2);
      if (height + painter.height + _between + 2 * _above > most) return false;
      _lines.add((text: painter, colors: colors, top: height));
      height += painter.height + _between;
      return true;
    }

    // What says how far the lengths can be trusted goes before the lengths.
    leftOut = 0;
    for (final fact in facts) {
      if (!add(fact)) leftOut++;
    }
    var shown = 0;
    for (final (:text, :colors) in legend) {
      if (!add(text, colors)) break;
      shown++;
    }
    leftOut += legend.length - shown;
    footer = _lines.isEmpty ? 0 : height - _between + 2 * _above;
    _layPhotos(data, missing);
  }

  static const double _side = 12;
  static const double _above = 6;
  static const double _between = 3;
  static const double _sample = 22;

  final PhotosSubject subject;
  final Size size;
  final PhotosLook look;

  /// The height of the lines under the photos.
  late final double footer;

  /// How many lines have no room.
  late int leftOut;

  final List<({TextPainter text, List<MarkColor> colors, double top})> _lines = [];

  /// The words over each photo.
  final List<(TextPainter, Offset)> _titles = [];
  final List<TextPainter> _texts = [];

  /// The photos with their places.
  final List<(PhotoPane, Rect)> panes = [];

  // Why a photo isn't there, in its middle.
  final List<(TextPainter, Offset)> _notes = [];

  /// All it says.
  List<String> get words => [
    for (final (text, _) in _titles) text.plainText,
    for (final line in _lines) line.text.plainText,
    for (final (text, _) in _notes) text.plainText,
  ];

  TextPainter _text(String text, double width, {int lines = 1, FontWeight? weight}) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: look.small.copyWith(
          color: look.text,
          fontWeight: weight,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: lines,
      ellipsis: '…',
    )..layout(maxWidth: math.max(0, width));
    _texts.add(painter);
    return painter;
  }

  static String _titleOf(Photo photo, [PhotoSide? side]) => [
    ?side?.label,
    photo.date?.text ?? noDateText,
    if (oneLine(photo.caption, PhotosLimits.captionLength) case final caption when caption.isNotEmpty) caption,
  ].join(' · ');

  void _layPhotos(PhotosData data, Set<String> missing) {
    final all = Rect.fromLTWH(0, 0, size.width, size.height - footer), pair = subject.pair;
    if (subject.photos.isEmpty) {
      final text = _text('There are no photos yet', all.width);
      _notes.add((text, all.center - Offset(text.width / 2, text.height / 2)));
      return;
    }
    final title = _text('0', 100).height + 2 * _above;
    // A small picture has its photo rather than its words.
    double under(Rect area) => area.height > 3 * title ? title : 0;
    void name(Photo photo, PhotoSide? side, Rect area, {bool isRight = false}) {
      if (under(area) == 0) return;
      final text = _text(_titleOf(photo, side), area.width - 2 * _side, weight: FontWeight.w600);
      _titles.add((text, Offset(isRight ? area.right - _side - text.width : area.left + _side, area.top + _above)));
    }

    void lay(Photo photo, PhotoSide? side, Rect area, {PhotoPane? over}) {
      final content = pair == null
          ? Rect.fromLTWH(0, 0, photo.width.toDouble(), photo.height.toDouble())
          : pair.contentOf(side!);
      panes.add((
        PhotoPane(
          photo: photo,
          marks: data.shown.marksOf(photo),
          unit: data.unit,
          viewport: PhotoViewport.fitted(area.size, content, space: 6),
          look: look,
          texts: PhotoTexts(),
          place: side == null ? PhotoTransform.identity : pair!.placeOf(side),
          isDashed: over != null,
          over: over,
        ),
        area,
      ));
      if (!missing.contains(photo.id)) return;
      final text = _text('This photo isn\'t here', area.width);
      final shift = side != null && subject.mode.takesMarks == false ? (side == PhotoSide.before ? -1.0 : 1.0) : 0.0;
      final middle = area.center + Offset(shift * area.width / 4, 0);
      _notes.add((text, middle - Offset(text.width / 2, text.height / 2)));
    }

    Rect below(Rect area) => Rect.fromLTRB(area.left, area.top + under(area), area.right, area.bottom);
    if (pair == null) {
      name(subject.photo!, null, all);
      return lay(subject.photo!, null, below(all));
    }
    if (subject.mode == CompareMode.sideBySide) {
      final (:before, :after) = sideBySideAreas(all.size, isStacked: isStackedIn(all.size));
      for (final (side, area) in [(PhotoSide.before, before), (PhotoSide.after, after)]) {
        name(pair[side], side, area);
        lay(pair[side], side, below(area));
      }
      return;
    }
    // The marks of Before make way for those over them.
    for (final side in PhotoSide.values.reversed) {
      final isRight = side == PhotoSide.after;
      name(
        pair[side],
        side,
        Rect.fromLTRB(isRight ? all.width / 2 : 0, 0, isRight ? all.width : all.width / 2, all.height),
        isRight: isRight,
      );
      final isUnder = subject.mode == CompareMode.overlay && side == PhotoSide.before;
      lay(pair[side], side, below(all), over: isUnder ? panes.single.$1 : null);
    }
    panes.setAll(0, panes.reversed.toList());
  }

  void dispose() {
    for (final text in _texts) {
      text.dispose();
    }
  }

  void paint(Canvas canvas, ui.Image? Function(Photo photo) picture) {
    canvas.drawRect(Offset.zero & size, Paint()..color = look.background);
    void on(Rect area, void Function() draw, [Rect? shown]) {
      canvas
        ..save()
        ..clipRect(shown ?? area)
        ..translate(area.left, area.top);
      draw();
      canvas.restore();
    }

    if (subject.mode == CompareMode.overlay) {
      final [(before, area), (after, _)] = panes;
      on(area, () => paintPhoto(canvas, before, picture(before.photo)));
      canvas.saveLayer(area, Paint()..color = Color.fromRGBO(0, 0, 0, subject.strength));
      on(area, () => paintPhoto(canvas, after, picture(after.photo)));
      canvas.restore();
      final marks = [...before.laid, ...after.laid];
      on(area, () {
        for (final mark in marks) {
          mark.paintShape(canvas, look);
        }
        for (final mark in marks) {
          mark.paintTag(canvas, look);
        }
      });
    } else {
      for (final (index, (pane, area)) in panes.indexed) {
        final at = area.left + area.width * subject.divider;
        on(
          area,
          () {
            paintPhoto(canvas, pane, picture(pane.photo));
            for (final mark in pane.laid) {
              mark.paint(canvas, look);
            }
          },
          subject.mode != CompareMode.slider
              ? null
              : index == 0
              ? Rect.fromLTRB(area.left, area.top, at, area.bottom)
              : Rect.fromLTRB(at, area.top, area.right, area.bottom),
        );
      }
      if (subject.mode == CompareMode.slider) {
        final area = panes.first.$2, at = area.left + area.width * subject.divider;
        canvas.drawRect(Rect.fromLTRB(at - 1, area.top, at + 1, area.bottom), Paint()..color = look.accent);
      }
    }
    for (final (text, at) in [..._titles, ..._notes]) {
      text.paint(canvas, at);
    }
    final top = size.height - footer + _above;
    for (final (:text, :colors, top: down) in _lines) {
      var left = _side;
      final middle = top + down + text.preferredLineHeight / 2;
      for (final color in colors) {
        for (final (paint, width) in [(look.text, 5.0), (color.fill, 3.0)]) {
          canvas.drawLine(
            Offset(left + 2, middle),
            Offset(left + 14, middle),
            Paint()
              ..color = paint
              ..strokeWidth = width
              ..strokeCap = StrokeCap.round,
          );
        }
        left += _sample;
      }
      text.paint(canvas, Offset(left, top + down));
    }
  }
}

final class _PicturePainter extends CustomPainter {
  const _PicturePainter(this.layout, this.pictures);

  final PhotosPictureLayout layout;
  final Map<String, ui.Image> pictures;

  @override
  void paint(Canvas canvas, Size size) => layout.paint(canvas, (photo) => pictures[photo.id]);

  @override
  bool shouldRepaint(_PicturePainter oldDelegate) => !identical(oldDelegate.layout, layout);
}

/// What an export shows: [subject], and under it the followed marks, how the
/// photos are lined up and what scale they have. It is all of the photos,
/// whatever the zoom of the box on the screen is.
class PhotosPicture extends StatefulWidget {
  const PhotosPicture({
    super.key = photosPictureKey,
    required this.data,
    required this.subject,
    required this.size,
    required this.pictureOf,
  });

  final PhotosData data;
  final PhotosSubject subject;

  /// The size of the box.
  final Size size;

  /// The picture of a photo that is there while this is made. It is kept as long
  /// as this needs it.
  final ui.Image? Function(Photo photo) pictureOf;

  @override
  State<PhotosPicture> createState() => _PhotosPictureState();
}

class _PhotosPictureState extends State<PhotosPicture> {
  // The first subject stays: the divider may move while the host waits.
  late final PhotosSubject _subject = widget.subject;

  // The export may be over, and its pictures freed, before this is gone.
  final Map<String, ui.Image> _pictures = {};
  PhotosPictureLayout? _layout;

  @override
  void initState() {
    super.initState();
    for (final photo in _subject.photos) {
      if (widget.pictureOf(photo) case final picture?) _pictures[photo.id] = picture.clone();
    }
  }

  @override
  void dispose() {
    _layout?.dispose();
    for (final picture in _pictures.values) {
      picture.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _layout?.dispose();
    final layout = _layout = PhotosPictureLayout(
      widget.data,
      _subject,
      widget.size,
      PhotosLook.ofPicture(Theme.of(context)),
      missing: {
        for (final photo in _subject.photos)
          if (!_pictures.containsKey(photo.id)) photo.id,
      },
    );
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox.fromSize(
        size: layout.size,
        child: CustomPaint(painter: _PicturePainter(layout, _pictures)),
      ),
    );
  }
}

/// One sentence with what the picture of [subject] in a box of [size] leaves
/// out, or null. [missing] says why a photo has no picture, by its id. It names a
/// photo by its date alone, never by what the user wrote.
String? photosPictureNotice(PhotosData data, PhotosSubject subject, Size size, Map<String, PhotoPictureState> missing) {
  final layout = PhotosPictureLayout(data, subject, size, PhotosLook.ofPicture(notedThemeData(Brightness.light)))
    ..dispose();
  final parts = [
    for (final photo in subject.photos)
      if (missing[photo.id] case final state?)
        'the photo ${photo.date == null ? 'without a date' : 'of ${photo.date!.text}'} isn\'t there '
            '(${switch (state) {
              PhotoPictureState.missing || PhotoPictureState.loading => 'still syncing',
              PhotoPictureState.damaged => 'damaged',
              PhotoPictureState.broken || PhotoPictureState.shown => 'it can\'t be shown',
            }})',
    if (layout.leftOut > 0) '${counted(layout.leftOut, 'line')} left out: the box is too small',
    if (data.shown.moreMarks > 0) '${counted(data.shown.moreMarks, 'mark')} left out: there are too many',
  ];
  if (parts.isEmpty) return null;
  final sentence = parts.join('; ');
  return '${sentence[0].toUpperCase()}${sentence.substring(1)}.';
}
