// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

/// The image block's renderer inside an encrypted box (invariant 3, decisions
/// 0009 and 0267). appflowy's own goes through Flutter's shared `ImageCache`,
/// which keeps the decoded bytes' key (a `MemoryImage` with them) after the
/// editor is gone, and fetches a URL by itself. This one decodes a base64 image
/// itself, keeps the `ui.Image` only while the block is on screen, and makes no
/// request: any other source shows a placeholder.
ImageBlockComponentImageBuilder get privateImageBuilder =>
    (context, src, width, height, alignment) =>
        PrivateImage(src: src, width: width, height: height, alignment: alignment);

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
  });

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PrivateImage old) {
    super.didUpdateWidget(old);
    if (old.src == widget.src) return;
    _image?.dispose();
    _image = null;
    _load();
  }

  void _load() {
    _failed = false;
    final bytes = privateImageBytes(widget.src);
    if (bytes == null) {
      _generation++;
      _failed = true;
    } else {
      _decode(bytes, ++_generation);
    }
  }

  Future<void> _decode(Uint8List bytes, int generation) async {
    ui.Image? image;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        image = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } on Object {
      image = null;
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
    _image?.dispose();
    _image = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final image = _image;
    final Widget child = image != null
        ? RawImage(image: image, width: widget.width, height: widget.height, fit: BoxFit.contain)
        : Container(
            key: const ValueKey('private-image-placeholder'),
            height: 100,
            width: widget.width,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(Radius.circular(4)),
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
