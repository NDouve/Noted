// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../photos_model.dart';
import 'active_photos.dart' show photoWordsOf;
import 'canvas_focus_hold.dart';
import 'photo_pictures.dart';
import 'photos_detail_controls.dart' show PhotosFocusRing;
import 'photos_session.dart' show PhotoSide;

const Key photosStripKey = ValueKey('photos-strip');
const Key photosAddTileKey = ValueKey('photos-add-tile');

/// The key of the tile of a photo.
Key photosTileKey(String photo) => ValueKey('photos-tile-$photo');

/// The sizes of the strip, which grows with the text.
@immutable
final class PhotosStripSize {
  const PhotosStripSize._(this.tile, this.date);

  factory PhotosStripSize.of(BuildContext context) {
    final small = NotedTypography.of(context).small, scaler = MediaQuery.textScalerOf(context);
    final date = scaler.scale(small.fontSize!) * small.height!;
    return PhotosStripSize._(math.max(picture.width, scaler.scale(small.fontSize!) * 6.2) + 2 * around, date);
  }

  static const Size picture = Size(80, 56);
  static const double around = 4;

  /// The width of a tile.
  final double tile;

  /// The height of its date.
  final double date;

  double get height => picture.height + date + 4 * around;

  /// How many physical pixels the longer side of [photo] takes on a tile.
  static int longSide(Photo photo, double pixelRatio) {
    final scale = math.max(picture.width / photo.width, picture.height / photo.height);
    return (math.max(photo.width, photo.height) * scale * pixelRatio).ceil();
  }
}

/// The photos by date: a list that is scrolled, whose tiles choose a photo. Only
/// the tiles in view are made.
class PhotosStrip extends StatefulWidget {
  const PhotosStrip({
    super.key = photosStripKey,
    required this.data,
    required this.chosen,
    this.sides = const {},
    required this.pictures,
    required this.onChosen,
    required this.onAdd,
    required this.onShown,
  });

  final PhotosData data;

  /// The id of the photo in sight.
  final String? chosen;

  /// Which photos are compared, by their ids.
  final Map<String, PhotoSide> sides;
  final PhotoPictures pictures;
  final void Function(String id) onChosen;

  /// Asks for photos to add; null where none can be.
  final VoidCallback? onAdd;

  /// Hears which photos have a tile in view, after the frame.
  final void Function(List<Photo> photos) onShown;

  /// How many tiles were made, for the tests that count work.
  @visibleForTesting
  static int tilesMade = 0;

  @override
  State<PhotosStrip> createState() => _PhotosStripState();
}

class _PhotosStripState extends State<PhotosStrip> {
  final ScrollController _scroll = ScrollController();
  double _extent = 1;

  List<Photo> get _photos => widget.data.shown.photos;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_tell);
    _later(reveals: true);
  }

  @override
  void didUpdateWidget(PhotosStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    _later(reveals: oldWidget.chosen != widget.chosen || !identical(oldWidget.data, widget.data));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _later(reveals: false);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _later({required bool reveals}) => afterFrame(() {
    if (!mounted || !_scroll.hasClients) return;
    if (reveals) _reveal();
    _tell();
  });

  void _reveal() {
    final index = _photos.indexWhere((photo) => photo.id == widget.chosen), position = _scroll.position;
    if (index < 0) return;
    final left = index * _extent, most = position.maxScrollExtent;
    if (left < position.pixels) {
      position.jumpTo(math.min(left, most));
    } else if (left + _extent > position.pixels + position.viewportDimension) {
      position.jumpTo((left + _extent - position.viewportDimension).clamp(0, most));
    }
  }

  void _tell() {
    final position = _scroll.position, photos = _photos;
    final first = (position.pixels / _extent).floor().clamp(0, photos.length);
    final end = ((position.pixels + position.viewportDimension) / _extent).ceil().clamp(first, photos.length);
    widget.onShown(photos.sublist(first, end));
  }

  // The wheel moves it along.
  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final position = _scroll.position;
      position.jumpTo((position.pixels + event.scrollDelta.dy).clamp(0, position.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    final photos = _photos, adds = widget.onAdd != null;
    _extent = PhotosStripSize.of(context).tile;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Photos by date',
      child: Listener(
        onPointerSignal: _onSignal,
        child: FocusTraversalGroup(
          child: ListView.builder(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            itemExtent: _extent,
            itemCount: photos.length + (adds ? 1 : 0),
            itemBuilder: (context, index) {
              if (index == photos.length) return _AddTile(onAdd: widget.onAdd!);
              PhotosStrip.tilesMade++;
              final photo = photos[index];
              return PhotosTile(
                key: photosTileKey(photo.id),
                photo: photo,
                data: widget.data,
                isChosen: photo.id == widget.chosen,
                side: widget.sides[photo.id],
                pictures: widget.pictures,
                onTap: () => widget.onChosen(photo.id),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A photo with its date, and what is missing about it.
class PhotosTile extends StatelessWidget {
  const PhotosTile({
    super.key,
    required this.photo,
    required this.data,
    required this.isChosen,
    this.side,
    required this.pictures,
    this.onTap,
  });

  final Photo photo;
  final PhotosData data;
  final bool isChosen;

  /// Which one of the comparison it is; null for neither.
  final PhotoSide? side;
  final PhotoPictures pictures;

  /// Null where it is only looked at.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small, words = [?side?.label, photoWordsOf(photo, data)].join(', ');
    final tile = Padding(
      padding: const EdgeInsets.all(PhotosStripSize.around),
      child: Column(
        children: [
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border.all(color: isChosen ? colors.primary : colors.outline, width: isChosen ? 3 : 1),
              borderRadius: metrics.borderMd,
            ),
            child: ClipRRect(
              borderRadius: metrics.borderMd,
              child: SizedBox.fromSize(
                size: PhotosStripSize.picture,
                child: Stack(fit: StackFit.expand, children: [_picture(context), _badges(context), if (side case final side?) _sideOf(context, side)]),
              ),
            ),
          ),
          const SizedBox(height: PhotosStripSize.around),
          Text(
            photo.date?.day ?? noDateText,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: style.copyWith(
              color: isChosen ? colors.primary : colors.onSurface,
              fontWeight: isChosen ? FontWeight.w600 : null,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return ExcludeSemantics(child: tile);
    return Tooltip(
      message: words,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        selected: isChosen,
        label: words,
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: PhotosFocusRing(
            child: InkWell(onTap: onTap, borderRadius: metrics.borderMd, child: tile),
          ),
        ),
      ),
    );
  }

  Widget _picture(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.surfaceContainerHighest,
      child: ListenableBuilder(
        listenable: pictures,
        builder: (context, _) => switch (pictures.of(photo.id).state) {
          PhotoPictureState.loading || PhotoPictureState.shown => CustomPaint(painter: _TilePainter(photo.id, pictures)),
          _ => Icon(Icons.broken_image_outlined, color: colors.onSurfaceVariant),
        },
      ),
    );
  }

  Widget _sideOf(BuildContext context, PhotoSide side) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: isChosen ? colors.primary : colors.surface,
          borderRadius: BorderRadiusDirectional.only(bottomEnd: metrics.borderMd.bottomRight),
          border: isChosen ? null : Border.all(color: colors.outline),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: metrics.space1),
          child: Text(
            side.label,
            maxLines: 1,
            style: NotedTypography.of(
              context,
            ).small.copyWith(color: isChosen ? colors.onPrimary : colors.onSurface, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }

  Widget _badges(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final icons = [
      if (photo.date == null) Icons.event_busy_rounded,
      if (photo.align != null) Icons.layers_outlined,
      if (photo.scale == null) Icons.straighten_rounded,
    ];
    return Align(
      alignment: AlignmentDirectional.bottomEnd,
      child: Wrap(
        children: [
          for (final icon in icons)
            Padding(
              padding: const EdgeInsets.all(2),
              child: DecoratedBox(
                decoration: BoxDecoration(color: colors.surface, shape: BoxShape.circle),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: icon == Icons.straighten_rounded
                      ? _Without(Icon(icon, size: 14, color: colors.onSurface), colors.onSurface, colors.surface)
                      : Icon(icon, size: 14, color: colors.onSurface),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A line through an icon: there is none of it.
class _Without extends StatelessWidget {
  const _Without(this.child, this.color, this.around);

  final Widget child;
  final Color color;
  final Color around;

  @override
  Widget build(BuildContext context) => CustomPaint(foregroundPainter: _StrikePainter(color, around), child: child);
}

final class _StrikePainter extends CustomPainter {
  const _StrikePainter(this.color, this.around);

  final Color color;
  final Color around;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (color, width) in [(around, 4.0), (color, 1.5)]) {
      canvas.drawLine(
        Offset(size.width * 0.1, size.height * 0.1),
        Offset(size.width * 0.9, size.height * 0.9),
        Paint()
          ..color = color
          ..strokeWidth = width,
      );
    }
  }

  @override
  bool shouldRepaint(_StrikePainter oldDelegate) => oldDelegate.color != color || oldDelegate.around != around;
}

/// Fills the tile with the photo. It asks for the picture while it draws, so one
/// that was freed is never used.
final class _TilePainter extends CustomPainter {
  _TilePainter(this.photo, this.pictures) : super(repaint: pictures);

  final String photo;
  final PhotoPictures pictures;

  @override
  void paint(Canvas canvas, Size size) {
    final image = pictures.of(photo).image;
    if (image != null) {
      paintImage(
        canvas: canvas,
        rect: Offset.zero & size,
        image: image,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
      );
    }
  }

  @override
  bool shouldRepaint(_TilePainter oldDelegate) => oldDelegate.photo != photo || oldDelegate.pictures != pictures;
}

class _AddTile extends StatelessWidget {
  const _AddTile({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(PhotosStripSize.around),
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox.fromSize(
          size: PhotosStripSize.picture,
          child: PhotosFocusRing(
            child: IconButton(
              key: photosAddTileKey,
              tooltip: 'Add photos',
              onPressed: onAdd,
              style: IconButton.styleFrom(
                shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
                side: BorderSide(color: NotedColors.of(context).outlineControl),
                foregroundColor: colors.onSurface,
              ),
              icon: const Icon(Icons.add_photo_alternate_outlined),
            ),
          ),
        ),
      ),
    );
  }
}
