// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_codecs.dart';
import 'attachment_io.dart';
import 'attachment_ref.dart';

/// Ids of the image module's commands.
abstract final class ImageCommands {
  static const String insert = 'noted.image.insert';
}

/// The image formats an image box takes (a GIF shows its first frame).
const Set<String> imageExtensions = {
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'bmp',
};

/// Why the picked, pasted, dropped or imported file named [name] makes no image
/// box when its [bytes] can't be decoded: it is damaged if it starts as a
/// picture does, and else no picture Noted can read.
String unreadablePictureNotice(String name, Uint8List bytes) => _startsAsPicture(bytes)
    ? '"$name" could not be added: the picture is damaged.'
    : '"$name" could not be added: it is not a picture Noted can read.';

// The first bytes of the types in [imageExtensions].
bool _startsAsPicture(Uint8List bytes) {
  final start = latin1.decode(Uint8List.sublistView(bytes, 0, math.min(bytes.length, 12)));
  return start.startsWith('\x89PNG') ||
      start.startsWith('\xFF\xD8\xFF') ||
      start.startsWith('GIF8') ||
      start.startsWith(RegExp('RIFF.{4}WEBP', dotAll: true)) ||
      start.startsWith('BM');
}

/// The longest side, in pixels, of an image's display copy.
const int displayCopyMaxSide = 1600;

/// The longest side, in page units, of a new image box.
const double newImageMaxSide = 480;

/// The image box (`noted.image`): a picture kept as its original file, shown
/// from a downscaled display copy in the cache folder (never synced), with
/// alt text.
final class ImageModule extends BoxModule<ImageData?> {
  const ImageModule({this.missingLabel});

  /// Host only. Said of an image that isn't here in place of "Still syncing"; null
  /// (also from the function) keeps that.
  final String? Function()? missingLabel;

  @override
  BoxCodec<ImageData?> get codec => const ImageCodec();

  @override
  BoxFrameStyle get frameStyle => BoxFrameStyle.framelessUntilSelected;

  /// The picture and its box keep their proportions.
  @override
  FocusLayout get focusLayout => FocusLayout.scale;

  @override
  int fileAffinity(IncomingFile file) =>
      imageExtensions.contains(file.extension) ? 10 : 0;

  @override
  Future<(ImageData?, Size)?> createFromFile(
    IncomingFile file,
    AttachmentStore store,
  ) async {
    final size = await imageSize(file.bytes);
    if (size == null) {
      store.notify(unreadablePictureNotice(file.name, file.bytes));
      return null;
    }
    final ref = await storeIncomingOrNotify(file, store);
    if (ref == null) return null;
    final (w, h) = size;
    final data = ImageData(ref: ref, width: w, height: h);
    return (data, newImageBoxSize(w, h));
  }

  @override
  double? aspectRatio(ImageData? data) =>
      data == null ? null : data.width / data.height;

  /// The alt-text strip under the picture keeps its height while resizing.
  @override
  double aspectRatioExtraHeight(ImageData? data) => imageCaptionHeight;

  @override
  Future<ImageData?> convertAttachments(
    ImageData? data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async {
    if (data == null) return null;
    final ref = await convertAttachment(data.ref, to, store, overLimit);
    return ref == null ? null : data.copyWith(ref: ref);
  }

  @override
  List<Command> commands(CommandHost host) => [
    Command(
      id: ImageCommands.insert,
      label: 'Insert image',
      icon: Icons.image_rounded,
      text: () => 'Image',
      enabled: () => host.attachments != null && !host.controller.readOnly,
      listenable: host.controller,
      invoke: () async {
        final store = host.attachments;
        if (store == null) return;
        // Read before the first await; the picker may outlive the page.
        final inv = host.invocation;
        final files = await store.pick(imagesOnly: true);
        if (inv != null && !inv.isCurrent) {
          store.notify(insertStoppedNotice);
          return;
        }
        await host.insertFiles(files, at: inv?.anchor);
      },
    ),
  ];

  @override
  List<ExportFormat> exportFormats(ImageData? data) =>
      data == null ? const [] : const [ExportFormat.original, ExportFormat.png];

  /// The original file (read and checked by [readAttachment]), or a PNG: a PNG
  /// original within the export caps unchanged, any other image (or a PNG over
  /// the caps) decoded within them (a GIF's first frame); one over 100 MP is
  /// refused with a [ExportRefused] whose message the host shows.
  @override
  Future<ExportedFile?> export(ImageData? data, ExportFormat format, ExportContext context) async {
    if (data == null) return null;
    final read = await readAttachment(data.ref, context.attachments);
    final bytes = read.bytes;
    if (bytes == null) return null;
    switch (format.id) {
      case 'original':
        return ExportedFile(data.ref.name, bytes);
      case 'png':
        // A PNG within the raster caps passes through; one over them (or with
        // a header that can't be read) goes through the capped decode.
        final dims = pngDimensions(bytes);
        if (dims != null &&
            dims.$1 > 0 &&
            dims.$2 > 0 &&
            dims.$1 <= exportMaxSide &&
            dims.$2 <= exportMaxSide &&
            dims.$1 * dims.$2 <= exportMaxPixels) {
          return ExportedFile('', bytes);
        }
        try {
          final image = await decodeWithinCap(bytes, data.ref.name);
          try {
            return ExportedFile('', await imageToPng(image));
          } finally {
            image.dispose();
          }
        } on ExportRefused {
          rethrow;
        } on Object {
          return null;
        }
    }
    return null;
  }

  @override
  Widget buildEditor(BuildContext context, BoxContext<ImageData?> box) =>
      _ImageBox(box: box, editable: true, missingLabel: missingLabel);

  @override
  Widget buildView(BuildContext context, BoxContext<ImageData?> box) =>
      _ImageBox(box: box, editable: false, missingLabel: missingLabel);
}

/// The width and height in the IHDR chunk of a PNG in [bytes], read from the
/// header without decoding; null if [bytes] isn't a PNG or its first chunk
/// isn't a well-formed IHDR: 13 bytes of data, a matching CRC-32 and a valid
/// bit depth and colour type pair.
(int, int)? pngDimensions(Uint8List bytes) {
  if (bytes.length < 33 || !isPngBytes(bytes)) return null;
  final d = ByteData.sublistView(bytes);
  if (d.getUint32(8) != 13 || d.getUint32(12) != 0x49484452) return null;
  if (_crc32(bytes, 12, 29) != d.getUint32(29)) return null;
  final depth = bytes[24], color = bytes[25];
  final depths = switch (color) {
    0 => const [1, 2, 4, 8, 16],
    2 || 4 || 6 => const [8, 16],
    3 => const [1, 2, 4, 8],
    _ => const <int>[],
  };
  if (!depths.contains(depth)) return null;
  return (d.getUint32(16), d.getUint32(20));
}

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    t[n] = c;
  }
  return t;
}();

/// The CRC-32 of `bytes[start, end)`, as PNG chunks use.
int _crc32(Uint8List bytes, int start, int end) {
  var c = 0xFFFFFFFF;
  for (var i = start; i < end; i++) {
    c = _crcTable[(c ^ bytes[i]) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// The size of a new image box for an image of [w] × [h] pixels: its pixel
/// size, scaled down so the longer side is at most [newImageMaxSide], plus
/// the alt-text strip below it ([imageCaptionHeight]).
Size newImageBoxSize(int w, int h) {
  final scale = math.min(1.0, newImageMaxSide / math.max(w, h));
  final width = math.max(24.0, w * scale);
  return Size(width, width * h / w + imageCaptionHeight);
}

/// The height of the alt-text strip under the picture, in page units.
const double imageCaptionHeight = 28;

/// The pixel size of the image in [bytes] (its first frame), or null if it
/// can't be decoded.
Future<(int, int)?> imageSize(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final size = (frame.image.width, frame.image.height);
    frame.image.dispose();
    codec.dispose();
    return size;
  } on Object {
    return null;
  }
}

/// The pixel size the header of the image in [bytes] gives, without decoding a
/// pixel; null if it can't be read. Bytes of any origin can be asked for it.
Future<(int, int)?> imageHeaderSize(Uint8List bytes) async {
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final size = (descriptor.width, descriptor.height);
      descriptor.dispose();
      return size;
    } finally {
      buffer.dispose();
    }
  } on Object {
    return null;
  }
}

/// The display copy of an image: [bytes]' first frame, scaled down so its
/// longer side is at most [displayCopyMaxSide], as PNG. Null if it can't be
/// decoded.
Future<Uint8List?> makeDisplayCopy(Uint8List bytes) async {
  try {
    final size = await imageSize(bytes);
    if (size == null) return null;
    final (w, h) = size;
    final scale = math.min(1.0, displayCopyMaxSide / math.max(w, h));
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: math.max(1, (w * scale).round()),
      targetHeight: math.max(1, (h * scale).round()),
    );
    final frame = await codec.getNextFrame();
    final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    codec.dispose();
    return png?.buffer.asUint8List();
  } on Object {
    return null;
  }
}

/// Where the display copy of the image with [hash] is cached.
File displayCopyFile(Directory cache, String hash) => File(
  '${cache.path}${Platform.pathSeparator}images${Platform.pathSeparator}$hash-$displayCopyMaxSide.png',
);

/// Whether [bytes] are a whole PNG file, by its chunks: the length of each leads to the
/// next one, up to the last. Nothing is decoded. A copy whose write stopped half way is
/// none.
bool _isWholePng(Uint8List bytes) {
  if (!isPngBytes(bytes)) return false;
  final d = ByteData.sublistView(bytes);
  // A chunk is its length, its name, its data and a CRC.
  for (var at = 8; at + 12 <= bytes.length;) {
    if (d.getUint32(at + 4) == 0x49454E44) return true; // IEND
    at += 12 + d.getUint32(at);
  }
  return false;
}

int _tmpCounter = 0;

/// Writes [copy] to [cache] under a temporary name of its own, so another box that
/// writes the same picture never has its half written file renamed. Then removes what
/// stopped writes of this picture left; a write of another box that still goes on
/// finds its file gone and leaves the cache as it is.
Future<void> _cacheDisplayCopy(File cache, Uint8List copy) async {
  await cache.parent.create(recursive: true);
  final tmp = File('${cache.path}.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
  try {
    await tmp.writeAsBytes(copy, flush: true);
    await tmp.rename(cache.path);
  } on FileSystemException {
    await _dropTemp(tmp);
    rethrow;
  }
  await for (final f in cache.parent.list()) {
    if (f is File && f.path.startsWith('${cache.path}.') && f.path.endsWith('.tmp')) await _dropTemp(f);
  }
}

Future<void> _dropTemp(File tmp) async {
  try {
    await tmp.delete();
  } on FileSystemException {
    // Gone, or held by its writer: a later write removes it.
  }
}

/// The display copy of [ref]: from the cache, or made from the original and
/// cached. A cached copy that isn't whole is made again. The bytes are null
/// while the original isn't there, isn't verified or doesn't decode; the state says what the check of the original found. The
/// cache is keyed by the hash, so the original is checked against that hash
/// before anything is cached (see [readAttachment]). An original whose header
/// says more than [maxPixels] isn't decoded: the bytes are null.
///
/// With [verify], a cached copy is used only after the original was checked.
/// Damaged embedded data, or a file named by another hash, is never answered
/// from the cache.
Future<AttachmentRead> loadDisplayCopyChecked(
  AttachmentRef ref,
  AttachmentStore? store, {
  int? maxPixels,
  bool verify = false,
}) async {
  // A file that can't be found is not shown from the cache either.
  if (attachmentNameInvalid(ref)) return (state: AttachmentState.syncing, bytes: null);
  // The hash becomes part of a cache path: only a real SHA-256 may.
  if (!isContentHash(ref.hash)) {
    store?.notify("\"${ref.name}\" can't be shown: its hash is not valid.");
    return (state: AttachmentState.damaged, bytes: null);
  }
  final cache = store == null
      ? null
      : displayCopyFile(store.cacheDirectory, ref.hash);
  if (cache != null && !ref.isDamaged && !namedByOtherHash(ref)) {
    try {
      if (await cache.exists()) {
        if (verify) {
          final state = await verifyAttachment(ref, store);
          if (state != AttachmentState.ok) return (state: state, bytes: null);
        }
        final copy = await cache.readAsBytes();
        if (_isWholePng(copy)) return (state: AttachmentState.ok, bytes: copy);
      }
    } on FileSystemException {
      // Fall through and make it again.
    }
  }
  final read = await readAttachment(ref, store);
  final original = read.bytes;
  if (original == null) return read;
  if (maxPixels != null) {
    final size = await imageHeaderSize(original);
    if (size == null || size.$1 * size.$2 > maxPixels) return (state: read.state, bytes: null);
  }
  final copy = await makeDisplayCopy(original);
  if (copy == null || cache == null) return (state: read.state, bytes: copy);
  try {
    await _cacheDisplayCopy(cache, copy);
  } on FileSystemException catch (e) {
    debugPrint('Caching the display copy of ${ref.name} failed: $e');
  }
  return (state: read.state, bytes: copy);
}

/// The undo step of an alt text session: puts back only the alt text.
final class _AltTextEdit implements BoxEdit {
  const _AltTextEdit(this.alt);

  /// The [ImageData.storedAlt] to put back.
  final Object? alt;

  @override
  (Object?, BoxEdit) apply(Object? data) {
    final image = data! as ImageData;
    return (image.withStoredAlt(alt), _AltTextEdit(image.storedAlt));
  }
}

class _ImageBox extends StatefulWidget {
  const _ImageBox({required this.box, required this.editable, this.missingLabel});

  final BoxContext<ImageData?> box;
  final bool editable;
  final String? Function()? missingLabel;

  @override
  State<_ImageBox> createState() => _ImageBoxState();
}

class _ImageBoxState extends State<_ImageBox> {
  Uint8List? _pixels;

  // The content hash [_pixels] and [_state] are for.
  String? _shownHash;

  // The load key of what the box holds, also while an earlier load runs.
  String? _wanted;
  String? _loadedHash;

  // Counts the changes of what the box holds. A load is only for the one it
  // began under: the box may have gone to another file and back meanwhile.
  int _generation = 0;

  // Whether what the box holds changed under [_shownHash]: the cached copy is
  // of the hash, so it no longer answers for the file.
  bool _refChanged = false;
  bool _loading = false;
  bool _retry = false;
  AttachmentState? _state;
  String? _stateHash;
  final FocusNode _altFocus = FocusNode();
  late final TextEditingController _alt = TextEditingController(
    text: widget.box.data?.alt ?? '',
  );
  Listenable? _changes;

  // The data the alt text field shows and the page record it came from, so
  // an edit applies to the version the user saw, never to an older one
  // (storage R-3). A commit doesn't rebuild the box: both advance with it.
  ImageData? _shown;
  BoxRecord? _shownRecord;
  CanvasController? _canvas;

  // The open editing session (null: none): the alt text it began with, the
  // text and record it last wrote, and the canvas it is registered on. It
  // begins at the first typed change and becomes one undo step at its end.
  ({CanvasController canvas, Object? before, String text, BoxRecord record})? _session;

  CanvasController? get _controller =>
      context.findAncestorStateOfType<PageCanvasState>()?.controller;

  BoxRecord? _record(CanvasController? c) {
    final n = c?.page.node(widget.box.boxId);
    return n is BoxRecord ? n : null;
  }

  @override
  void initState() {
    super.initState();
    _canvas = _controller;
    _shown = widget.box.data;
    _shownRecord = _record(_canvas);
    _listen();
    _altFocus.addListener(() {
      setState(() {});
      if (!_altFocus.hasFocus) _endSession();
    });
    _load();
  }

  @override
  void didUpdateWidget(_ImageBox old) {
    super.didUpdateWidget(old);
    _listen();
    final c = _controller;
    final moved = !identical(c, _canvas) || widget.box.boxId != old.box.boxId;
    if (moved || !_sessionHolds) _dropSession();
    // Text the user has typed that isn't written yet keeps its base; text that
    // matches what was shown, or what the box now holds, follows the box,
    // focused or not.
    if (moved ||
        !_altFocus.hasFocus ||
        _alt.text == (_shown?.alt ?? '') ||
        _alt.text == (widget.box.data?.alt ?? '')) {
      _canvas = c;
      _shown = widget.box.data;
      _shownRecord = _record(c);
      _showAlt(_shown?.alt ?? '');
    }
    _load();
  }

  // Puts [alt] in the field, keeping the selection where it still fits.
  void _showAlt(String alt) {
    final v = _alt.value;
    if (v.text == alt) return;
    final s = v.selection;
    _history.restart(
      () => _alt.value = TextEditingValue(
        text: alt,
        selection: s.isValid
            ? TextSelection(
                baseOffset: math.min(s.baseOffset, alt.length),
                extentOffset: math.min(s.extentOffset, alt.length),
              )
            : TextSelection.collapsed(offset: alt.length),
      ),
    );
  }

  void _listen() {
    final next = widget.box.attachments?.changes;
    if (identical(next, _changes)) return;
    _changes?.removeListener(_filesChanged);
    _changes = next;
    next?.addListener(_filesChanged);
  }

  // A file arrived (or left) in the assets folder: try again if waiting.
  void _filesChanged() {
    if (!mounted) return;
    if (_loading) {
      _retry = true;
    } else if (_pixels == null) {
      _loadedHash = null;
      _load();
    }
  }

  // What a load is for: the attachment the box holds and where it is kept, so
  // a corrected file name, size or embedded copy with the same hash is loaded
  // again.
  String _loadKey(AttachmentRef ref) =>
      '${ref.hash}|${ref.file}|${ref.size}|${ref.isEmbedded}|${ref.damagedData != null}';

  // Shows the box's attachment. The pixels and state shown are only ever those
  // of the hash the box holds now: another hash clears them at once, before
  // the next build. When the hash stays but where it is kept changes, the
  // pixels stay while that is checked, and go if it is damaged or missing.
  Future<void> _load() async {
    final data = widget.box.data;
    if (data?.ref.hash != _shownHash) {
      _shownHash = data?.ref.hash;
      _pixels = null;
      _state = null;
      _stateHash = null;
      _loadedHash = null;
      _wanted = null;
      _refChanged = false;
      _generation++;
    }
    // A load under way is for what the box held when it began: when it ends,
    // the one for what the box holds then starts.
    final hash = data == null ? null : _loadKey(data.ref);
    // What was loaded before the change answers for nothing after it, also when
    // the box goes back to it: that load reads again, so it also answers a
    // folder change waiting in [_retry]. The pixels stay until it ends (0132).
    if (_wanted != null && _wanted != hash) {
      _refChanged = true;
      _loadedHash = null;
      _generation++;
    }
    _wanted = hash;
    if (data == null || _loading || _loadedHash == hash) return;
    final generation = _generation;
    _loading = true;
    _retry = false;
    final AttachmentRead read;
    try {
      read = await loadDisplayCopyChecked(data.ref, widget.box.attachments, verify: _refChanged);
    } finally {
      _loading = false;
      if (mounted && _generation != generation) {
        // Back at the same file: this load may have cached its display copy,
        // which doesn't answer for the file now.
        if (_wanted == hash) _refChanged = true;
        unawaited(_load());
      }
    }
    if (!mounted || _generation != generation) return;
    final pixels = read.bytes;
    // A damaged file stays "damaged" while it is missing (it was set aside):
    // "Still syncing" would suggest it will mend itself. A good file
    // arriving replaces it.
    var state = read.state;
    if (state == AttachmentState.syncing &&
        _state == AttachmentState.damaged &&
        _stateHash == hash) {
      state = AttachmentState.damaged;
    }
    setState(() {
      _pixels = pixels;
      _state = state;
      _stateHash = hash;
      // A file is not looked at again until the folder changes, so a rebuild
      // (hover, drag) does not hash and report it again. Only a store that
      // doesn't report changes is asked again on a rebuild while waiting.
      _loadedHash =
          pixels == null && state != AttachmentState.damaged && _changes == null
          ? null
          : hash;
    });
    // The change that a set-aside caused is not a reason to look again.
    if (_retry && pixels == null) {
      _retry = false;
      if (state != AttachmentState.damaged) {
        _loadedHash = null;
        unawaited(_load());
      }
    }
  }

  // The field's Undo and Redo.
  late final BoxFieldHistory _history = BoxFieldHistory(_alt, onEdit: () => _commitAlt(_alt.text));

  // Writes [value] as the alt text of the version shown. If the box changed
  // since (a merge landed before this box rebuilt), the edit is merged into
  // it like another device's change: an identical edit keeps the box as
  // received, others keep both versions (0051). So is an edit typed in the frame
  // in which the box was deleted, sealed or replaced by one this build can't
  // edit ([_commitOver]). On a read-only page, or for a type that is off, nothing
  // is written and the field shows the box again.
  void _commitAlt(String value) {
    final shown = _shown;
    if (!mounted || shown == null || shown.alt == value) return;
    final next = shown.copyWith(alt: value);
    final c = _controller;
    if (c == null) {
      // Not on a page canvas: nothing else writes the box here, and the host
      // may refuse. The field follows the box once it rebuilds with the edit
      // (see didUpdateWidget); if it hasn't by the end of the frame, the write
      // was refused and the field shows the box again.
      widget.box.commit(next);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // A box removed during the frame is never read again.
        if (!mounted) return;
        final data = widget.box.data;
        if (data == null || _alt.text == data.alt) return;
        _shown = data;
        _showAlt(data.alt);
      });
      return;
    }
    final base = _shownRecord;
    final now = _record(c);
    if (!identical(c, _canvas) || !widget.editable || c.readOnly) return _showBox(c);
    if (base == null || base.isSealed) return _showBox(c);
    bool isOff(BoxRecord r) => c.disallowedTypes.contains(r.typeId) || c.modules.moduleFor(r.typeId) == null;
    if (isOff(base) || (now != null && isOff(now))) return _showBox(c);
    final codec = c.modules.codecs.codecFor(base.typeId);
    if (codec == null || base.dataVersion > codec.dataVersion) return _showBox(c);
    if (now == null || now.isSealed || now.typeId != base.typeId || now.dataVersion > codec.dataVersion) {
      return _commitOver(c, next);
    }
    if (BoxIdentity.of(base).matches(now)) {
      if (!_sessionHolds) _dropSession();
      // Through the controller, not the host: the host's record is that of its
      // last build, which a merged edit of this field may have passed since,
      // and it would merge this one against that older record.
      final after = c.commit(now.id, next);
      if (after == null) return _showBox(c);
      _shown = next;
      _shownRecord = after;
      _continueSession(c, shown.storedAlt, value, after);
      return;
    }
    // The box changed under the session: its step would be refused (0204).
    _dropSession();
    final theirs = _imageOf(c, now);
    if (theirs == null) return _showBox(c);
    // Only a change with its own revision can be taken as already holding
    // this edit: one that kept the revision, or has none, was edited outside
    // Noted, and parts the codec doesn't compare, such as the text, may
    // differ, so it is merged (0203, 0299).
    if (now.rev != null && now.rev != base.rev && ImageCodec.sameImage(next, theirs)) {
      // The box already holds this edit: it stays as received, with no new
      // revision and no restamp (0052), its recorded entries untouched.
      _shown = theirs;
      _shownRecord = now;
      return;
    }
    // Keeping both versions rebuilds the recorded conflicts from the entries
    // read: with one this build can't read, nothing is written (invariant 2).
    if (!conflictsAllReadable(base) || !conflictsAllReadable(now)) return _showBox(c);
    // Stamped as the controller stamps an edit here: device and time, or
    // neither when the device has no name (0052).
    final time = c.deviceName == null ? null : DateTime.now().millisecondsSinceEpoch;
    final mine = commitBox(base, codec, next, device: c.deviceName, at: time);
    final basePage = c.page.replaceNode(base);
    final minePage = c.page.replaceNode(mine);
    final merged = mergePage(
      basePage,
      minePage,
      c.page,
      c.modules.codecs,
      theirsTime: now.editedAt ?? time ?? DateTime.now().millisecondsSinceEpoch,
      markLanded: false,
    ).page;
    // Asked here, before the page is shown and saved: the autosave writes what
    // the screen holds, also a page that could not be read back.
    if (mergeLosesRecord(base: basePage, mine: minePage, theirs: c.page, merged: merged) != null) return _showBox(c);
    c.applyExternal(merged, save: true);
    // Undo gives back the box as it was received (recorded after the merge is
    // applied, which would make the step stale).
    c.recordChange(PageChange.replaced(now));
    // The field's own steps go back behind the change.
    _history.typedOver();
    // The field shows what the box holds now.
    _showBox(c);
  }

  // Commits [next] over a box that was deleted, sealed or replaced by one this
  // build can't edit since the last build: the box host puts the box back with it
  // or records it, and the replacement is never decoded. The field keeps what is
  // typed until the next build.
  void _commitOver(CanvasController c, ImageData next) {
    _dropSession();
    widget.box.commit(next);
    final after = _record(c);
    if (after == null) return;
    _shown = next;
    // Recorded beside what the box holds, the next edit is still one of the
    // version that was shown.
    final holds = !after.isSealed && after.typeId == ImageCodec.id && after.dataVersion <= const ImageCodec().dataVersion;
    if (holds) _shownRecord = after;
  }

  // Whether the page still holds the record the open session last wrote (true
  // with no session open).
  bool get _sessionHolds {
    final s = _session;
    if (s == null) return true;
    final now = _record(s.canvas);
    return now != null && !now.isSealed && BoxIdentity.of(s.record).matches(now);
  }

  // Notes that [text] was typed over [before] and written as [record],
  // opening a session if none is.
  void _continueSession(CanvasController c, Object? before, String text, BoxRecord record) {
    final open = _session;
    _session = (canvas: c, before: open == null ? before : open.before, text: text, record: record);
    if (open != null) return;
    c.addListener(_canvasChanged);
    c.addEditorCommit(_endSession, boxId: widget.box.boxId);
  }

  // The canvas turned read-only with a session open: every typed change is in
  // the page, so its step is recorded history-only, before Undo is off.
  void _canvasChanged() {
    if (_session?.canvas.readOnly ?? false) _endSession();
  }

  // Ends the session: one undo step when it changed the text and the page
  // still holds what it wrote. Safe to call with none open.
  void _endSession() {
    final s = _session;
    if (s == null) return;
    final holds = _sessionHolds;
    _dropSession();
    if (holds && s.text != s.before) s.canvas.recordContentStep(widget.box.boxId, _AltTextEdit(s.before));
  }

  // Forgets the session with no undo step.
  void _dropSession() {
    final s = _session;
    if (s == null) return;
    _session = null;
    s.canvas.removeListener(_canvasChanged);
    s.canvas.removeEditorCommit(_endSession);
  }

  // The image data of [record], or null when it doesn't decode as one.
  ImageData? _imageOf(CanvasController c, BoxRecord record) {
    final resolved = c.modules.codecs.resolve(record);
    final data = resolved is LiveBox ? resolved.data : null;
    return data is ImageData ? data : null;
  }

  // The field shows what the box holds, after a write that didn't take (or
  // one merged into a changed box). A box whose type the page disallows or
  // whose module is off isn't decoded (0166): the field shows the last text
  // shown until the box rebuilds read-only.
  void _showBox(CanvasController c) {
    final now = _record(c);
    if (now != null && (c.disallowedTypes.contains(now.typeId) || c.modules.moduleFor(now.typeId) == null)) {
      _showAlt(_shown?.alt ?? '');
      return;
    }
    final data = now == null ? null : _imageOf(c, now);
    if (data == null) return;
    _shown = data;
    _shownRecord = now;
    _showAlt(data.alt);
  }

  @override
  void dispose() {
    // No step here: the tree is locked, and a page switch, close or exit ran
    // commitOpenEditors first.
    _dropSession();
    _changes?.removeListener(_filesChanged);
    _altFocus.dispose();
    _history.dispose();
    _alt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.box.data;
    final scheme = Theme.of(context).colorScheme;
    final m = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final pixels = _pixels;
    final Widget picture;
    if (data == null) {
      picture = _note(
        context,
        Icons.broken_image_rounded,
        'This image can\'t be shown',
      );
    } else if (attachmentNameInvalid(data.ref)) {
      picture = _note(
        context,
        Icons.broken_image_rounded,
        'File not found: ${data.ref.name}',
      );
    } else if (pixels != null) {
      picture = Image.memory(
        pixels,
        key: const ValueKey('image-box-picture'),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        semanticLabel: data.alt.isEmpty ? null : data.alt,
      );
    } else if (_state == AttachmentState.damaged) {
      picture = _note(
        context,
        Icons.broken_image_rounded,
        'This image is damaged',
      );
    } else if (_state == AttachmentState.ok) {
      // Read fine but does not decode.
      picture = _note(
        context,
        Icons.broken_image_rounded,
        "This image can't be shown",
      );
    } else if (_state == AttachmentState.syncing ||
        attachmentMissing(data.ref, widget.box.attachments)) {
      picture = ColoredBox(
        color: scheme.surfaceContainerHighest,
        child: StillSyncing(
          name: data.ref.name,
          store: widget.box.attachments,
          fileName: data.ref.file,
          missingLabel: widget.missingLabel?.call(),
        ),
      );
    } else {
      picture = ColoredBox(color: scheme.surfaceContainerHighest);
    }
    // The picture above, the alt text below it in its own strip
    // ([imageCaptionHeight]), so the caption never covers the picture. A
    // click on the picture selects the box (the canvas does that for content
    // that doesn't take the focus).
    final Widget caption;
    if (data == null) {
      caption = const SizedBox.shrink();
    } else if (widget.editable) {
      caption = _history.wrap(
        context,
        widget.box.boxId,
        TextField(
          key: const ValueKey('image-alt-text'),
          controller: _alt,
          focusNode: _altFocus,
          style: type.small,
          maxLines: 1,
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Alt text',
            border: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(
              horizontal: m.space2,
              vertical: m.space1,
            ),
          ),
          // Every change is written as it is typed; Enter only ends the session.
          onChanged: _commitAlt,
          onSubmitted: (_) => _endSession(),
        ),
      );
    } else {
      caption = Padding(
        padding: EdgeInsets.symmetric(horizontal: m.space2),
        child: Text(
          data.alt,
          key: const ValueKey('image-alt-caption'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: type.small.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: KeyedSubtree(key: const ValueKey('image-box'), child: picture),
        ),
        SizedBox(
          key: const ValueKey('image-caption'),
          height: imageCaptionHeight,
          child: Align(alignment: Alignment.centerLeft, child: caption),
        ),
      ],
    );
  }

  Widget _note(BuildContext context, IconData icon, String text) {
    final scheme = Theme.of(context).colorScheme;
    final m = NotedMetrics.of(context);
    return ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: m.icon, color: scheme.onSurfaceVariant),
            SizedBox(width: m.space2),
            Flexible(
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: NotedTypography.of(context).small
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
