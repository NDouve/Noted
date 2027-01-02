// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: no Flutter imports (0034).

import 'dart:typed_data';
import 'package:noted_core/noted_core.dart';

import 'attachment_ref.dart';

/// An image box's content: the image file, its size in pixels and its alt
/// text.
final class ImageData {
  const ImageData({
    required this.ref,
    required this.width,
    required this.height,
    this.alt = '',
    this.asStored = const {},
    this.extra = const {},
  });

  final AttachmentRef ref;

  /// The image's size in pixels (of the first frame for an animated GIF).
  final int width;
  final int height;

  /// Describes the image for screen readers, search and the AI.
  final String alt;

  /// The stored values of `width`, `height` and `alt` that this version
  /// wouldn't write (`800.0`, a map as the alt text), written back unchanged
  /// until an edit replaces them.
  final Map<String, Object?> asStored;

  /// Keys this version doesn't know, written back unchanged.
  final Map<String, Object?> extra;

  ImageData copyWith({AttachmentRef? ref, String? alt}) => ImageData(
    ref: ref ?? this.ref,
    width: width,
    height: height,
    alt: alt ?? this.alt,
    asStored: alt == null ? asStored : ({...asStored}..remove('alt')),
    extra: extra,
  );

  /// The alt text as it is stored: [alt], or the value of another type.
  Object? get storedAlt => asStored.containsKey('alt') ? asStored['alt'] : alt;

  /// This image with [value], a [storedAlt], as its stored alt text.
  ImageData withStoredAlt(Object? value) => value is String
      ? copyWith(alt: value)
      : ImageData(
          ref: ref,
          width: width,
          height: height,
          asStored: {...asStored, 'alt': value},
          extra: extra,
        );
}

/// The data side of the image box (`noted.image`).
final class ImageCodec extends BoxCodec<ImageData?> {
  const ImageCodec();

  static const String id = 'noted.image';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.fixed;

  /// An image box is only ever made from a file; a box without one is
  /// empty.
  @override
  ImageData? create() => null;

  @override
  ImageData? decode(Object? json, int storedVersion) {
    if (json is! Map) return null;
    _checkEncodable(json);
    final ref = AttachmentRef.fromJson(json['image']);
    if (ref == null) return null;
    final w = wholeNumber(json['width']);
    final h = wholeNumber(json['height']);
    final alt = json['alt'];
    return ImageData(
      ref: ref,
      width: w != null && w > 0 ? w : 1,
      height: h != null && h > 0 ? h : 1,
      alt: alt is String ? alt : '',
      asStored: valuesAsStored(json, {
        'width': json['width'] is int && w! > 0,
        'height': json['height'] is int && h! > 0,
        'alt': alt is String,
      }),
      extra: extraKeys(json, const {'image', 'width', 'height', 'alt'}),
    );
  }

  @override
  Object? encode(ImageData? data) => data == null
      ? null
      : {
          'image': data.ref.toJson(),
          'width': data.width,
          'height': data.height,
          'alt': data.alt,
          ...data.asStored,
          ...data.extra,
        };

  /// The image's folder file, if it keeps one there (embedded data wins).
  @override
  List<String> folderFiles(ImageData? data) => _folderFile(data?.ref);

  @override
  List<BoxAttachment> attachments(ImageData? data) => [?data?.ref.asBoxAttachment];

  @override
  ImageData? embedAttachment(ImageData? data, String hash, Uint8List bytes) {
    final ref = data?.ref.embeddedAgain(hash, bytes);
    return ref == null ? null : data!.copyWith(ref: ref);
  }

  /// `[image: <alt text>]`.
  @override
  String snapshotText(ImageData? data) => '[image: ${data?.alt.trim() ?? ''}]';

  /// Never: a box whose data can't be read is kept, not discarded.
  @override
  bool isEmpty(ImageData? data) => false;

  /// The AI sees the alt text, never the pixels.
  @override
  AiExposure aiExposure(ImageData? data) => AiText(snapshotText(data));

  @override
  MergeResult<ImageData?> merge(
    ImageData? base,
    ImageData? mine,
    ImageData? theirs,
  ) {
    // A side that can't be read may still hold a recoverable file, also when
    // both can't: writing a merged null would lose it.
    if (mine == null || theirs == null) return const Conflicted();
    // Both sides changed the box, so unless they ended up identical the user
    // chooses: merging the picture of one side with the alt text of the
    // other would pair a text with the wrong picture (search and AI read
    // the alt text).
    return sameImage(mine, theirs) ? Merged(mine) : const Conflicted();
  }

  /// Whether [a] and [b] are the same image with the same alt text: what
  /// [merge] takes as one edit made on both sides.
  static bool sameImage(ImageData a, ImageData b) =>
      a.ref == b.ref &&
      a.width == b.width &&
      a.height == b.height &&
      a.alt == b.alt &&
      sameStoredValues(a.asStored, b.asStored) &&
      sameStoredValues(a.extra, b.extra);

  /// Reads and writes the page's assets folder.
  @override
  Set<BoxPermission> get permissions => {attachmentsPermission};
}

/// A file box's content: the file.
final class FileData {
  const FileData({required this.ref, this.extra = const {}});

  final AttachmentRef ref;
  final Map<String, Object?> extra;

  FileData copyWith({AttachmentRef? ref}) =>
      FileData(ref: ref ?? this.ref, extra: extra);
}

/// The data side of the file box (`noted.file`).
final class FileCodec extends BoxCodec<FileData?> {
  const FileCodec();

  static const String id = 'noted.file';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  FileData? create() => null;

  @override
  FileData? decode(Object? json, int storedVersion) {
    if (json is! Map) return null;
    _checkEncodable(json);
    final ref = AttachmentRef.fromJson(json['file']);
    if (ref == null) return null;
    return FileData(ref: ref, extra: extraKeys(json, const {'file'}));
  }

  @override
  Object? encode(FileData? data) =>
      data == null ? null : {'file': data.ref.toJson(), ...data.extra};

  /// The file box's folder file, if it keeps one there.
  @override
  List<String> folderFiles(FileData? data) => _folderFile(data?.ref);

  @override
  List<BoxAttachment> attachments(FileData? data) => [?data?.ref.asBoxAttachment];

  @override
  FileData? embedAttachment(FileData? data, String hash, Uint8List bytes) {
    final ref = data?.ref.embeddedAgain(hash, bytes);
    return ref == null ? null : data!.copyWith(ref: ref);
  }

  /// `[file: <name>]`.
  @override
  String snapshotText(FileData? data) => '[file: ${data?.ref.name ?? ''}]';

  @override
  bool isEmpty(FileData? data) => false;

  /// The AI sees the file's name, never its content.
  @override
  AiExposure aiExposure(FileData? data) => AiText(snapshotText(data));

  @override
  MergeResult<FileData?> merge(
    FileData? base,
    FileData? mine,
    FileData? theirs,
  ) {
    // An unreadable side is never merged away (see [ImageCodec.merge]).
    if (mine == null || theirs == null) return const Conflicted();
    // Both sides changed it: only identical results merge.
    final same = mine.ref == theirs.ref && sameStoredValues(mine.extra, theirs.extra);
    return same ? Merged(mine) : const Conflicted();
  }

  @override
  Set<BoxPermission> get permissions => {attachmentsPermission};
}

// Data holding a number that can't be written again is not decoded: the box is
// read-only and keeps its stored bytes.
void _checkEncodable(Object? json) {
  if (!canEncodeJson(json)) throw const FormatException('a number too large to write');
}

List<String> _folderFile(AttachmentRef? ref) {
  final file = ref?.file;
  return ref == null || ref.isEmbedded || file == null || file.isEmpty ? const [] : [file];
}

/// The permission to read and write the page's assets folder (0034).
const BoxPermission attachmentsPermission = BoxPermission('attachments');
