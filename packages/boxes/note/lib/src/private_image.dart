// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderImage;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:noted_canvas/noted_canvas.dart' show DesignMetrics;

/// The image block's renderer inside an encrypted box (invariant 3, decisions
/// 0009 and 0267). appflowy's own goes through Flutter's shared `ImageCache`,
/// which keeps the decoded bytes' key (a `MemoryImage` with them) after the
/// editor is gone, and fetches a URL by itself. This one decodes a base64 image
/// itself, keeps the `ui.Image` only while the block is on screen, and makes no
/// request: any other source shows a placeholder.
///
/// [stop] is the end signal of the editor generation that builds these images
/// (one per editor, never shared): when it fires, a decode on its way is
/// stopped and the shown image goes at once (R4).
ImageBlockComponentImageBuilder privateImageBuilder(Listenable? stop) =>
    (context, src, width, height, alignment) =>
        PrivateImage(src: src, width: width, height: height, alignment: alignment, stop: stop);

/// The bytes of a base64 [src] (raw or a `data:` URI), or null for anything
/// else (a URL, a file path).
Uint8List? privateImageBytes(String src) {
  var data = src.trim();
  if (data.startsWith('data:')) {
    final comma = data.indexOf(',');
    if (comma < 0 || !data.substring(0, comma).contains(';base64')) return null;
    data = data.substring(comma + 1);
  }
  if (data.isEmpty || data.contains(':') || data.contains('.')) return null;
  try {
    return base64.decode(base64.normalize(data));
  } on FormatException {
    return null;
  }
}

/// The steps of a decode: bytes to an immutable buffer, to a descriptor, to a
/// codec, to its first frame. A seam for tests, which hold each step.
@visibleForTesting
class PrivateImageSteps {
  const PrivateImageSteps();

  Future<ui.ImmutableBuffer> buffer(Uint8List bytes) => ui.ImmutableBuffer.fromUint8List(bytes);

  Future<ui.ImageDescriptor> descriptor(ui.ImmutableBuffer buffer) => ui.ImageDescriptor.encoded(buffer);

  Future<ui.Codec> codec(ui.ImageDescriptor descriptor) => descriptor.instantiateCodec();

  Future<ui.FrameInfo> frame(ui.Codec codec) => codec.getNextFrame();

  /// Disposes a buffer, descriptor or codec the renderer holds.
  void release(Object resource) {
    switch (resource) {
      case ui.ImmutableBuffer():
        resource.dispose();
      case ui.ImageDescriptor():
        resource.dispose();
      case ui.Codec():
        resource.dispose();
    }
  }
}

/// The steps the renderer decodes with.
@visibleForTesting
PrivateImageSteps debugSteps = const PrivateImageSteps();

/// Called with every image a decode produced, before it is shown or dropped.
@visibleForTesting
void Function(ui.Image image)? debugDecoded;

class PrivateImage extends StatefulWidget {
  const PrivateImage({
    super.key,
    required this.src,
    required this.width,
    this.height,
    this.alignment = Alignment.center,
    this.stop,
  });

  /// Fires when the generation that shows this image ends (the box locked or
  /// its editor was replaced).
  final Listenable? stop;

  final String src;
  final double width;
  final double? height;
  final Alignment alignment;

  @override
  State<PrivateImage> createState() => _PrivateImageState();
}

class _PrivateImageState extends State<PrivateImage> {
  ui.Image? _image;
  bool _failed = false;

  // Counts the sources shown: a decode that finishes for an older one is dropped.
  int _generation = 0;

  // Finds the render object that paints the image, to empty it at once.
  final GlobalKey _rawKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.stop?.addListener(_stopped);
    _load();
  }

  @override
  void didUpdateWidget(PrivateImage old) {
    super.didUpdateWidget(old);
    if (old.stop != widget.stop) {
      old.stop?.removeListener(_stopped);
      widget.stop?.addListener(_stopped);
    }
    if (old.src == widget.src) return;
    _dropImage();
    _load();
  }

  // The generation this image belongs to ended (a lock, an editor replaced): a
  // decode on its way is stopped, the image goes at once and the render object
  // holds none before any frame (R4).
  void _stopped() {
    _generation++;
    _failed = false;
    _dropImage();
    if (!mounted) return;
    // Not while a frame is building (the signal can come from a parent's
    // didUpdateWidget): after it.
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle || phase == SchedulerPhase.postFrameCallbacks) {
      setState(() {});
    } else {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  // Empties the render object (it holds a clone of the image), then disposes the
  // image.
  void _dropImage() {
    final image = _image;
    _image = null;
    if (image == null) return;
    final render = _rawKey.currentContext?.findRenderObject();
    if (render is RenderImage) render.image = null;
    image.dispose();
  }

  void _load() {
    _failed = false;
    final bytes = privateImageBytes(widget.src);
    if (bytes == null) {
      _generation++;
      _failed = true;
    } else {
      // The bytes go to the engine here, in this synchronous step: no async
      // frame holds them.
      final steps = debugSteps;
      _decode(steps, steps.buffer(bytes), ++_generation);
    }
  }

  // Each step is checked: after the end of the generation (or a new source) what
  // a step produced is disposed and no later step is asked for. The frame is
  // the last step and the one that commits the image to the engine (R4).
  Future<void> _decode(PrivateImageSteps steps, Future<ui.ImmutableBuffer> asked, int generation) async {
    ui.Image? image;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    bool current() => mounted && generation == _generation;
    try {
      buffer = await asked;
      if (!current()) return;
      descriptor = await steps.descriptor(buffer);
      if (!current()) return;
      codec = await steps.codec(descriptor);
      if (!current()) return;
      // The descriptor is the codec's: it stays until the codec is released. The
      // buffer is not needed once the descriptor exists, and is not kept while the
      // first frame is awaited (R-9).
      steps.release(buffer);
      buffer = null;
      image = (await steps.frame(codec)).image;
    } on Object {
      image = null;
    } finally {
      if (codec != null) steps.release(codec);
      if (descriptor != null) steps.release(descriptor);
      if (buffer != null) steps.release(buffer);
    }
    // A throwing test hook must not leave the image undisposed: nothing shows it.
    try {
      assert(() {
        if (image != null) debugDecoded?.call(image);
        return true;
      }());
    } on Object {
      image?.dispose();
      rethrow;
    }
    if (!mounted || generation != _generation) {
      image?.dispose();
      return;
    }
    setState(() {
      _image = image;
      _failed = image == null;
    });
  }

  @override
  void dispose() {
    widget.stop?.removeListener(_stopped);
    _generation++;
    _dropImage();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final image = _image;
    final Widget child = image != null
        ? RawImage(key: _rawKey, image: image, width: widget.width, height: widget.height, fit: BoxFit.contain)
        : Container(
            key: const ValueKey('private-image-placeholder'),
            height: DesignMetrics.row * 3,
            width: widget.width,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(Radius.circular(DesignMetrics.radiusSm)),
              border: Border.all(color: scheme.outline),
            ),
            child: Text(
              _failed ? 'Image not shown in an encrypted box' : '',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          );
    return Align(
      alignment: widget.alignment,
      child: SizedBox(width: widget.width, height: widget.height, child: child),
    );
  }
}
