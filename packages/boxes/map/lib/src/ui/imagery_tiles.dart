// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The tile layer of `flutter_map`, with Noted's tiles under it. The only file
/// that uses `flutter_map` and `latlong2`; none of their types leaves it.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:latlong2/latlong.dart' as ll;

import 'imagery_address.dart';
import 'imagery_status.dart';
import 'imagery_store.dart';

/// Web Mercator ends here; a latitude beyond it has no place on the map.
const double _mercatorLatitude = 85.05112877980659;

/// Zooms and sizes beyond these have no use. From [_noZoom] down, `TileLayer`
/// draws nothing and still asks for a tile, and it builds every copy of the
/// world across the view: seconds of a frozen UI a few levels further down.
const double _noZoom = -0.5;
const double _highestZoom = 30;
const double _largestSide = 16384;

/// Where a map looks: what the camera says, in the range `flutter_map` takes.
@immutable
final class ImageryView {
  const ImageryView._(this.longitude, this.latitude, this.zoom);

  /// The view, or null for one that can't be drawn: a number that isn't
  /// finite or a size that isn't an area. Nothing of that reaches the package.
  /// A longitude is taken round the world, a latitude stopped at the map's
  /// edge.
  static ImageryView? of({
    required double longitude,
    required double latitude,
    required double zoom,
    required Size size,
  }) {
    if (!longitude.isFinite || !latitude.isFinite || !zoom.isFinite) return null;
    if (zoom <= _noZoom || zoom > _highestZoom) return null;
    if (!(size.width > 0 && size.width <= _largestSide && size.height > 0 && size.height <= _largestSide)) {
      return null;
    }
    return ImageryView._(
      longitude.abs() <= 180 ? longitude : (longitude + 180) % 360 - 180,
      latitude.clamp(-_mercatorLatitude, _mercatorLatitude),
      zoom,
    );
  }

  final double longitude;
  final double latitude;

  /// The world is `256 * 2^zoom` logical pixels wide.
  final double zoom;

  @override
  bool operator ==(Object other) =>
      other is ImageryView && other.longitude == longitude && other.latitude == latitude && other.zoom == zoom;

  @override
  int get hashCode => Object.hash(longitude, latitude, zoom);
}

/// The tiles under [view], filling the space given. It takes no pointer, no
/// focus and no semantics: the camera is the caller's.
class ImageryTiles extends StatefulWidget {
  const ImageryTiles({super.key, required this.session, required this.view, this.status});

  /// Give the widget a key of the session: it keeps the first one.
  final ImagerySession session;
  final ImageryView view;

  /// Told what becomes of each tile.
  final ImageryStatus? status;

  @override
  State<ImageryTiles> createState() => _ImageryTilesState();
}

class _ImageryTilesState extends State<ImageryTiles> {
  final _controller = fm.MapController();
  late final _source = _TileSource(widget.session, widget.status);

  @override
  void didUpdateWidget(ImageryTiles oldWidget) {
    super.didUpdateWidget(oldWidget);
    final view = widget.view;
    if (view != oldWidget.view) _controller.move(ll.LatLng(view.latitude, view.longitude), view.zoom);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeFocus(
      child: ExcludeSemantics(
        child: fm.FlutterMap(
          mapController: _controller,
          options: fm.MapOptions(
            initialCenter: ll.LatLng(widget.view.latitude, widget.view.longitude),
            initialZoom: widget.view.zoom,
            backgroundColor: const Color(0x00000000),
            interactionOptions: fm.InteractionOptions(
              flags: fm.InteractiveFlag.none,
              keyboardOptions: const fm.KeyboardOptions.disabled(),
              cursorKeyboardRotationOptions: fm.CursorKeyboardRotationOptions.disabled(),
            ),
          ),
          children: [
            fm.TileLayer(
              tileProvider: _source,
              maxNativeZoom: imageryMaxLevel,
              // No tile outside the view is asked for.
              panBuffer: 0,
              tileDisplay: const fm.TileDisplay.instantaneous(),
            ),
          ],
        ),
      ),
    ),
  );
}

// `TileLayer` writes a User-Agent into [headers], so they stay the default
// changeable map (`flutter_map` issue 2306). Nothing sends them.
final class _TileSource extends fm.TileProvider {
  _TileSource(this.session, this.status);

  final ImagerySession session;
  final ImageryStatus? status;

  @override
  bool get supportsCancelLoading => true;

  @override
  ImageProvider getImageWithCancelLoadingSupport(
    fm.TileCoordinates coordinates,
    fm.TileLayer options,
    Future<void> cancelLoading,
  ) => _TileImageProvider(session, status, TileAddress.at(coordinates.z, coordinates.y, coordinates.x), cancelLoading);
}

/// An image that notes every copy the stream gives its listeners.
class _TileInfo extends ImageInfo {
  _TileInfo(ui.Image image, this.taken) : super(image: image);

  final List<ImageInfo> taken;

  @override
  ImageInfo clone() {
    final copy = ImageInfo(image: image.clone(), scale: scale, debugLabel: debugLabel);
    taken.add(copy);
    return copy;
  }
}

/// One tile as an image, kept out of Flutter's global image cache, which would
/// keep it whatever the service said.
final class _TileImageProvider extends ImageProvider<_TileImageProvider> {
  _TileImageProvider(this.session, this.status, this.address, this.cancelled);

  final ImagerySession session;
  final ImageryStatus? status;
  final TileAddress? address;
  final Future<void> cancelled;

  @override
  Future<_TileImageProvider> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  // `flutter_map` loads a tile once for every copy of the world it shows in.
  // The cache would give each load the same stream; without it, this does.
  ImageStreamCompleter? _stream;

  // The default puts the stream into the cache.
  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    _TileImageProvider key,
    ImageErrorListener handleError,
  ) {
    if (stream.completer == null) stream.setCompleter(_stream ??= _load());
  }

  ImageStreamCompleter _load() {
    final answer = Completer<ImageInfo>();
    var gone = false;
    final address = this.address;
    final wish = address == null ? null : session.want(address);
    // A place the service can't have is no tile to speak of.
    final mark = address == null ? null : status?.add(address);
    // `flutter_map` never disposes the image it takes from the stream, which
    // would leave the pixels to the garbage collector.
    final taken = <ImageInfo>[];
    cancelled.then((_) {
      gone = true;
      mark?.gone();
      wish?.cancel();
      // After a frame: the tile's widget may be built once more before it goes.
      final binding = WidgetsBinding.instance;
      binding.addPostFrameCallback((_) {
        for (final image in taken) {
          image.dispose();
        }
      });
      binding.ensureVisualUpdate();
    });
    final decoded = wish == null
        ? Future<ImageInfo>.error(const TileUnavailable())
        : wish.bytes.then(_decode);
    // A tile that is gone gets no answer: its stream may be disposed.
    decoded.then(
      (image) {
        if (gone) return image.dispose();
        mark?.arrived();
        answer.complete(_TileInfo(image.image, taken));
      },
      onError: (Object error, StackTrace stack) {
        if (gone) return;
        mark?.failed(isAbsent: error is TileUnavailable && error.isAbsent);
        answer.completeError(const TileUnavailable(), stack);
      },
    );
    return OneFrameImageStreamCompleter(answer.future);
  }

  static Future<ImageInfo> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      return ImageInfo(image: frame.image);
    } finally {
      codec.dispose();
    }
  }
}
