// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// A map's imagery, shown only while it may be fetched.
library;

import 'package:flutter/widgets.dart';

import '../model/map_data.dart';
import 'imagery_address.dart';
import 'imagery_gate.dart';
import 'imagery_retry.dart';
import 'imagery_status.dart';
import 'imagery_store.dart';
import 'imagery_tiles.dart';
import 'on_screen.dart';

/// The imagery under a map's drawing. Keep it in the tree for as long as the
/// map is shown, whether or not imagery is on: it decides for itself, and takes
/// its tiles out of the tree and stops their requests when it may not fetch.
/// The credit ([imageryCredit]) is the caller's to show.
class MapImagery extends StatefulWidget {
  const MapImagery({
    super.key,
    required this.boxId,
    required this.data,
    required this.permission,
    required this.offscreen,
    required this.inEncryptedBox,
    required this.longitude,
    required this.latitude,
    required this.zoom,
    required this.size,
    this.store,
    this.status,
  });

  final String boxId;
  final MapData data;

  /// Null where the app gives none, and there is no imagery.
  final ImageryPermission? permission;

  /// `BoxContext.offscreen`: an export.
  final bool offscreen;

  /// Whether the map is inside an encrypted box.
  final bool inEncryptedBox;

  /// The centre of the view, in degrees.
  final double longitude;
  final double latitude;

  /// The world is `256 * 2^zoom` logical pixels wide.
  final double zoom;

  /// The size of the view.
  final Size size;

  /// Replaces the store all maps share, in tests.
  final ImageryStore? store;

  /// Told what becomes of the tiles, for the words the caller shows.
  final ImageryStatus? status;

  @override
  State<MapImagery> createState() => _MapImageryState();
}

class _MapImageryState extends State<MapImagery> with WidgetsBindingObserver {
  late ImageryStore _store = widget.store ?? ImageryStore.shared;
  final Set<TileAddress> _failed = {};
  final Set<TileAddress> _absent = {};

  /// Counts the layers built to ask again for a view of which nothing came.
  int _attempt = 0;
  late final ImageryRetry _retry = ImageryRetry(_askAgain);

  /// Set exactly while imagery may be fetched.
  ImagerySession? _session;
  bool _onScreen = false;
  late bool _foreground = _isForeground(WidgetsBinding.instance.lifecycleState);

  // A window without focus (`inactive`) is still in front of the user.
  static bool _isForeground(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;

  ImageryView? get _view => ImageryView.of(
    longitude: widget.longitude,
    latitude: widget.latitude,
    zoom: widget.zoom,
    size: widget.size,
  );

  @override
  void initState() {
    super.initState();
    _store.hold();
    widget.permission?.addListener(_changed);
    _listen(widget.status);
    WidgetsBinding.instance.addObserver(this);
    _decide();
  }

  @override
  void didUpdateWidget(MapImagery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.permission, oldWidget.permission)) {
      oldWidget.permission?.removeListener(_changed);
      widget.permission?.addListener(_changed);
    }
    if (!identical(widget.status, oldWidget.status)) {
      _unlisten(oldWidget.status);
      _listen(widget.status);
    }
    if (!identical(widget.store, oldWidget.store)) {
      _close();
      _store.release();
      _store = (widget.store ?? ImageryStore.shared)..hold();
      _failed.clear();
      _absent.clear();
    }
    // The view changed: what failed may be asked for again.
    if (widget.longitude != oldWidget.longitude ||
        widget.latitude != oldWidget.latitude ||
        widget.zoom != oldWidget.zoom ||
        widget.size != oldWidget.size) {
      // The layer keeps a tile that failed for as long as it is near: where
      // nothing came, only a new layer asks again, once the view rests.
      final before = ImageryView.of(
        longitude: oldWidget.longitude,
        latitude: oldWidget.latitude,
        zoom: oldWidget.zoom,
        size: oldWidget.size,
      );
      final hasFailed = widget.status?.phaseOf(before, oldWidget.size) == ImageryPhase.failed;
      _retry.moved(hasFailed: hasFailed);
      // While nothing has come, only the retry forgets what failed: a layer
      // built anew, as on return from the background, asks for none of it.
      if (!hasFailed) {
        _failed.clear();
        _absent.clear();
      }
    }
    _decide();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = _isForeground(state);
    _changed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.permission?.removeListener(_changed);
    _unlisten(widget.status);
    _close();
    _store.release();
    super.dispose();
  }

  void _listen(ImageryStatus? status) => status
    ?..onAsked = _retry.asked
    ..onChanged = _retry.ended;

  void _unlisten(ImageryStatus? status) => status
    ?..onAsked = null
    ..onChanged = null;

  // The view rested after it moved, and nothing had come of the one before.
  // False while this one is still loading.
  bool _askAgain() {
    if (_session == null) return true;
    final phase = widget.status?.phaseOf(_view, widget.size);
    if (phase == ImageryPhase.loading) return false;
    if (phase != ImageryPhase.failed) return true;
    setState(() {
      _attempt++;
      _failed.clear();
      _absent.clear();
    });
    return true;
  }

  // Opens or closes the session at once, not at the next build: a hidden app
  // draws no frame, and its requests must stop all the same.
  void _decide() {
    final may =
        _view != null &&
        imageryMayFetch(
          data: widget.data,
          boxId: widget.boxId,
          permission: widget.permission,
          onScreen: _onScreen,
          foreground: _foreground,
          offscreen: widget.offscreen,
          inEncryptedBox: widget.inEncryptedBox,
        );
    if (!may) {
      _close();
    } else {
      _session ??= ImagerySession(_store, _failed, _absent);
    }
  }

  void _close() {
    _retry.stop();
    _session?.close();
    _session = null;
  }

  void _changed() {
    final before = _session;
    _decide();
    if (!identical(before, _session)) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    final session = _session;
    return SizedBox.fromSize(
      size: view == null ? Size.zero : widget.size,
      child: OnScreen(
        onChanged: (onScreen) {
          _onScreen = onScreen;
          _changed();
        },
        child: view == null || session == null
            ? const SizedBox.expand()
            : ImageryTiles(key: ValueKey((session, _attempt)), session: session, view: view, status: widget.status),
      ),
    );
  }
}
