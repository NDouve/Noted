// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import '../ai/ai_box.dart' show AiWrite;
import '../model/bounds.dart';
import '../steward/steward_write.dart' show StewardWrite;

// AiWrite and AiWriteMode are declared in ai_box.dart (the read export needs
// them there); they are part of the Box API all the same.
export '../ai/ai_box.dart' show AiWrite, AiWriteMode;
// StewardWrite and StewardWriteMode are declared in steward_write.dart (the
// MCP server applies the same write); they are part of the Box API too.
export '../steward/steward_write.dart' show StewardWrite, StewardWriteMode;

/// A Box API version.
///
/// While the major version is 0 the API is unstable, and a module must target
/// the host's exact version. From 1.0, a module runs on any host with the same
/// major version and an equal or newer minor version.
final class BoxApiVersion {
  const BoxApiVersion(this.major, this.minor);

  final int major;
  final int minor;

  /// Whether a host at this version can run a module built for [module].
  bool canHost(BoxApiVersion module) {
    if (major != module.major) return false;
    return major == 0 ? minor == module.minor : minor >= module.minor;
  }

  @override
  bool operator ==(Object other) =>
      other is BoxApiVersion && other.major == major && other.minor == minor;

  @override
  int get hashCode => Object.hash(major, minor);

  @override
  String toString() => '$major.$minor';
}

/// The Box API version this core implements (0034).
///
/// 0.2 added canvas tools (on the Flutter side) and [BoxEdit]; 0.3 added
/// the theme to `ToolContext`; 0.4 added commands; 0.5 added a module's
/// frame style; 0.6 added Find on page (`BoxFind`); 0.7 added images and files;
/// 0.8 added `aspectRatioExtraHeight`; 0.9 added AI writes (`AiWrite`,
/// `BoxCodec.aiOwner` and `BoxCodec.aiWrite`); 0.10 added
/// `AiWriteMode.replaceAiText`; 0.11 added `CanvasTool.stylusRole`; 0.12 added `VerifyingAttachmentStore`; 0.13 added `PageFolderAttachmentStore`; 0.14 added `BoxCodec.folderFiles`; 0.15 added `BoxModule.linkAt`; 0.17 added `DownloadingAttachmentStore`; 0.18 added box export (`ExportFormat`, `BoxModule.exportFormats` and `export`, `BoxContext.offscreen`); 0.19 added box settings (`BoxCodec.boxSettings`, `withBoxSettings` and `hasBoxSettings`) and steward writes (`StewardWrite`, `BoxCodec.stewardWrite`); 0.20 added `ExportFormat.csv`, `ExportFormat.json` and `StewardWrite.ops`. 0.21 added `CanvasController.addEditorCommit`, `removeEditorCommit` and `commitOpenEditors`; 0.22 added the page and box link host (`NotedLinkHost`, noted_canvas); 0.23 added `BoxModule.templateSize` and `fitTemplateBoxes` (noted_canvas); 0.24 added `CanvasController.recordContentStep` and `hasOpenEditorCommits`; 0.25 added `CanvasController.resolveDelete({conflict})`; 0.26 added `WorkingCopyStore`; 0.27 added Focus view (`BoxModule.focusLayout`, `BoxModule.buildFocusEditor`, `CanvasController.focusViewId`, `canFocusView`, `enterFocusView` and `leaveFocusView`); 0.28 added `ExportFormat.xlsx`, `ExportedFile.notice` and `CanvasController.addEditorCommit({boxId})`; 0.29 added `NotedLinkResult.cancelled`; 0.30 added `BoxCodec.mergeFrame`; 0.31 added `CanvasController.editorHistory`, `recordContentStep({undone})` and `showArea`; 0.32 added `OfferedFile`, `CanvasController.addFileTaker` and `removeFileTaker`, `SizedAttachmentStore` and `ExportFormat.kml`; 0.33 added `BoxCodec.snapshotPicture`; 0.34 added `PageBoxes` (`CanvasController.boxes`, `ExportContext.page`); 0.35 added `BoxCodec.savedTextIsDerived`; 0.36 added file takers (`FileTaker` with `readsFiles` and `takeOffered`, `FileBatch`), which replace the function form `FileTaker` of 0.32; 0.37 added `BoxAttachment`, `BoxCodec.attachments` and `BoxCodec.embedAttachment`. See `BOX_API_CHANGELOG.md` in this package.
const BoxApiVersion boxApiVersion = BoxApiVersion(0, 37);

/// How a box's size relates to its content.
enum BoxSizing {
  /// The box grows to fit its content (plain note boxes, 0015).
  growsWithContent,

  /// The box keeps the size the user gives it and scrolls internally (0005).
  fixed,
}

/// The outcome of merging two edits made from the same base revision.
sealed class MergeResult<D> {
  const MergeResult();
}

final class Merged<D> extends MergeResult<D> {
  const Merged(this.data);

  final D data;
}

/// The edits can't be merged automatically; the box is marked conflicted
/// (0020).
final class Conflicted<D> extends MergeResult<D> {
  const Conflicted();
}

/// What an AI may see of a box (0028).
sealed class AiExposure {
  const AiExposure();
}

final class AiText extends AiExposure {
  const AiText(this.text);

  final String text;
}

/// The AI sees that a box exists, but not its content (0009).
final class AiPlaceholder extends AiExposure {
  const AiPlaceholder(this.label);

  final String label;
}

/// The AI doesn't see the box at all.
final class AiHidden extends AiExposure {
  const AiHidden();
}

/// A permission a box type needs, for example network access (0034).
final class BoxPermission {
  const BoxPermission(this.id);

  final String id;

  @override
  bool operator ==(Object other) => other is BoxPermission && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// A file that a box's data refers to, whatever the file is for
/// ([BoxCodec.attachments]).
final class BoxAttachment {
  const BoxAttachment({required this.hash, this.file, this.bytes});

  /// The `contentHash` the data records for the file.
  final String hash;

  /// The file's name in the page's assets folder, or null if the data names
  /// none or a name that `isAttachmentFileName` refuses (0133).
  final String? file;

  /// The bytes the data holds itself, checked against [hash]; null if it holds
  /// none, or damaged ones (0132). They win over [file].
  final Uint8List? bytes;

  bool get isEmbedded => bytes != null;
}

/// The data side of a box type: everything that doesn't need Flutter.
///
/// A pure-Dart process such as the future MCP server can use a codec without
/// loading any UI code. [D] is the module's own in-memory data type. The core
/// never sees [D]: it stores only the JSON that [encode] returns.
abstract class BoxCodec<D> {
  const BoxCodec();

  /// A stable, namespaced type id, for example `noted.note`. Permanent once
  /// boxes of the type exist (0005).
  String get typeId;

  /// The current version of this type's data schema. Bump it when [encode]'s
  /// output changes shape. [decode] must accept every older version.
  int get dataVersion;

  /// The Box API version this module was written against.
  BoxApiVersion get apiVersion;

  BoxSizing get sizing;

  /// Data for a newly created, empty box.
  D create();

  /// Decodes stored data. [json] is what [encode] returned when the box was
  /// saved at [storedVersion], which is never newer than [dataVersion]. Throw
  /// if the data is unreadable; the box is then shown from its snapshot.
  D decode(Object? json, int storedVersion);

  /// Encodes data as JSON-compatible values (maps, lists, strings, numbers,
  /// booleans, null). This is the only path by which box content reaches the
  /// page model.
  Object? encode(D data);

  /// The read-only text snapshot (0035).
  String snapshotText(D data);

  /// The picture snapshot (0035): a PNG shown, with [snapshotText] as its
  /// description, where the box can't run. Null (the default) for none. It is
  /// asked on every content write, so return bytes the data already holds.
  /// At most 64 KiB and 1,024 pixels on each side, and not animated; anything
  /// else, or a throw, counts as null. Never return one made from encrypted content.
  Uint8List? snapshotPicture(D data) => null;

  /// Whether the saved text ([snapshotText]) is rebuilt by Noted from the data
  /// and from what the page shows, so two devices write it though nobody edited
  /// the box. A merge of two copies that differ in nothing else then keeps one
  /// text and records no conflict (`mergeConflictCopy`). False (the default)
  /// records every difference.
  bool get savedTextIsDerived => false;

  /// Whether the box holds nothing worth keeping. An empty box is removed
  /// when it loses focus, so a stray click doesn't leave clutter.
  bool isEmpty(D data) => false;

  /// What an AI may see of this box. There is no default: every box type
  /// decides for itself.
  AiExposure aiExposure(D data);

  /// The id of the AI connection that owns this box (never a token or
  /// secret), or null. Only box types that take AI writes return one.
  String? aiOwner(D data) => null;

  /// The names, relative to the page's assets folder, of the files this box
  /// keeps in that folder (empty for a box that embeds its content or keeps
  /// none). The host uses it to tell the user which attachment files a copy of
  /// the page is missing. Names are returned as stored, not checked; the host
  /// only joins those that [isAttachmentFileName] accepts. The host asks only
  /// for boxes whose data this codec decoded (see `ModuleRegistry.resolve`).
  List<String> folderFiles(D data) => const [];

  /// Every file [data] refers to, in the page's folder or embedded, also one
  /// that is missing or damaged (empty, the default, for a type that keeps
  /// none). The host uses it to see whether a page version that is about to go
  /// holds the last copy of a file. A type whose module converts attachments
  /// (`BoxModule.convertAttachments`) must answer it and [embedAttachment].
  /// Like [folderFiles], it is asked only for data this codec decoded.
  List<BoxAttachment> attachments(D data) => const [];

  /// [data] with [bytes] embedded for every reference to [hash] that isn't
  /// embedded, everything else kept; whatever the size, since an older version
  /// of the page held them. Null (the default) if there is no such reference,
  /// [bytes] don't have that hash, or a stored value would be lost (damaged
  /// data, 0132, or a value this version can't read). It never throws and
  /// changes nothing in [data].
  D? embedAttachment(D data, String hash, Uint8List bytes) => null;

  /// The box's data after an AI's [write], or null if this type doesn't take
  /// AI writes. The host checks ownership and the page's rules before calling
  /// it.
  D? aiWrite(D data, AiWrite write) => null;

  /// The box's data after a steward's [write] (0239), or null if this type
  /// doesn't take steward writes (the default). The host checks the code, its
  /// reach and the box's owner and auto-commit settings first; a type that
  /// owns settings updates its `steward.text` in the same data when the box is
  /// owned by the writing code.
  D? stewardWrite(D data, StewardWrite write) => null;

  /// The box's `settings` object as stored in its data (0239: settings,
  /// configuration and permissions live in the document), or null: the box
  /// has none, or this type has no settings (the default). The host reads
  /// settings only through this; it never parses a module's data itself.
  /// The value is passed on as stored: the host gates on its `v`
  /// (`isKnownBoxSettings`) before reading anything inside it.
  Object? boxSettings(D data) => null;

  /// Whether this type keeps settings at all ([boxSettings] can be non-null).
  /// The host asks it before decoding a box only to merge, strip or graft its
  /// settings, so a type without settings is never decoded for that. Default
  /// false.
  bool get hasBoxSettings => false;

  /// [data] with [settings] as its `settings` object (null removes it), every
  /// other part kept; or null if this type has no settings (the default).
  D? withBoxSettings(D data, Object? settings) => null;

  /// Merges concurrent edits (0020). The default marks the box conflicted.
  MergeResult<D> merge(D base, D mine, D theirs) => Conflicted<D>();

  /// Fits a merged box's data and bounds to each other, for a type whose data
  /// depends on where its box is or how large it is. The page merge chooses
  /// the content and the bounds apart, so they can come from different sides.
  ///
  /// [merged] and [mergedBounds] are what it chose. The answer replaces both;
  /// null (the default) keeps them, and an exception counts as null.
  /// [positionFromLayout] says that the sides' managed layouts (0255) differ,
  /// so the layout's merge rules chose the position, not last write wins.
  ///
  /// Called only for an unsealed box with a base, when both sides changed the
  /// box, at least one of them its content, and this device decodes every
  /// version. While the managed layout still places the box, the host keeps
  /// the position it chose and takes the size and the data.
  ///
  /// Also called when an older version of the page file comes back and the
  /// newer content goes into the older bounds (`ReplacedVersions`): [base] and
  /// [theirs] are the older version, [mine] and [merged] the newer data.
  ({D data, Bounds bounds})? mergeFrame({
    required D base,
    required Bounds baseBounds,
    required D mine,
    required Bounds mineBounds,
    required D theirs,
    required Bounds theirsBounds,
    required D merged,
    required Bounds mergedBounds,
    required bool positionFromLayout,
  }) => null;

  /// Permissions the box type needs.
  Set<BoxPermission> get permissions => const {};
}

/// A module's own undoable change to a box's data, kept in page history as a
/// diff instead of a copy of the box's content (for example: strokes added
/// or removed). The core never looks inside it; it only replays it.
abstract interface class BoxEdit {
  /// Applies this edit to [data], the box's decoded data. Returns the new
  /// data and the edit that reverses this one.
  (Object? data, BoxEdit inverse) apply(Object? data);
}
