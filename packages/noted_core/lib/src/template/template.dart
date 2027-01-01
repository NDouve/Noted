// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Templates (0026): a page or a whole binder saved to be used again.
///
/// # File format
///
/// A template is one file, `<templateId>.notedtemplate`, holding one JSON
/// object:
///
/// ```json
/// {
///   "format": 1,
///   "templateId": "9f3c0a51d27e48b6",
///   "kind": "page",
///   "name": "Meeting notes",
///   "created": 1788000000000,
///   "extensions": {},
///   "page": { ...a complete page file object, as writePage writes it... }
/// }
/// ```
///
/// - `format`: the template format version ([templateFormatVersion]). A file
///   with a newer version is listed as unreadable and never overwritten.
/// - `templateId`: 16 hex digits, also the file name.
/// - `kind`: `"page"` or `"binder"`.
/// - `name`: the name shown in the template picker.
/// - `created`: milliseconds since the epoch.
/// - `extensions`: an object reserved for later use (AI rules, skills, ...).
///   Its content is kept verbatim. This build reads one key in it,
///   `stewardRules` ([NotedTemplate.stewardRules]): plain text, at most
///   [templateStewardRulesLimit] characters.
/// - kind `"page"`: `page` is the page's file object: its boxes with their
///   contents, laid out as in a `.canvas` file. Subpages are not part of it.
/// - kind `"binder"`: `binder` holds the binder settings
///   (`{"title":...,"description":...,"owner":...,"color":"#AARRGGBB"}`) and
///   `pages` is a list of page file objects, the binder's page tree (each
///   page's `parentId` links to another page in the list).
///
/// Fields this build doesn't know are kept in order and verbatim. A template
/// that was read and not changed is written back as the exact text it was
/// read from.
///
/// Using a template never reuses its ids: [NotedTemplate.instantiatePage] and
/// [NotedTemplate.instantiateBinder] give pages, boxes and the binder new
/// ids, and new content revisions to boxes. Data that names a box of its page
/// follows with [withBoxIds].
///
/// Where templates live is up to the app: app-wide templates in a
/// `templates` folder next to the app settings, a binder's own templates in
/// `templates` inside the binder's folder.
library;

import 'dart:convert';
import 'dart:io';

import '../ai/box_settings.dart';
import '../binder/binder.dart';
import '../box_api/codec_registry.dart';
import '../format/flow/flow_data.dart';
import '../format/flow/flow_tracker.dart' show flowDataWithoutTrackerHistory;
import '../format/page_format.dart';
import '../json/raw_json.dart';
import '../model/ids.dart';
import '../model/page.dart';
import '../storage/coordination.dart';
import '../storage/dataless.dart';
import '../storage/exclusive_publish.dart';
import '../storage/replace_if_unchanged.dart';
import '../storage/stored_read.dart';

/// The template format version this build reads and writes.
const int templateFormatVersion = 1;

/// The longest `extensions.stewardRules` this build reads, in characters. A
/// longer text is not read at all.
const int templateStewardRulesLimit = 4000;

/// The file extension of template files.
const String templateExtension = '.notedtemplate';

/// What a template creates.
enum TemplateKind {
  page,
  binder;

  static TemplateKind? parse(String? name) => switch (name) {
    'page' => TemplateKind.page,
    'binder' => TemplateKind.binder,
    _ => null,
  };
}

/// The template file isn't a readable Noted template.
final class TemplateFormatException implements Exception {
  const TemplateFormatException(this.message);

  final String message;

  @override
  String toString() => 'TemplateFormatException: $message';
}

/// The template was written by a newer app. The file must not be
/// overwritten.
final class UnsupportedTemplateFormatException extends TemplateFormatException {
  const UnsupportedTemplateFormatException(this.format)
    : super('template format $format is newer than $templateFormatVersion');

  final int format;
}

/// The settings a binder template carries.
final class TemplateBinderSettings {
  const TemplateBinderSettings({
    required this.title,
    required this.description,
    required this.owner,
    required this.color,
  });

  final String title;
  final String description;
  final String owner;

  /// `#AARRGGBB`.
  final String color;
}

/// A new binder made from a template: its metadata and page tree, with new
/// ids throughout.
final class BinderFromTemplate {
  const BinderFromTemplate(this.binder, this.pages, {this.boxIds = const {}});

  final Binder binder;
  final List<NotedPage> pages;

  /// By new page id, the new ids of its boxes by their old ones ([withBoxIds]).
  final Map<String, Map<String, String>> boxIds;
}

/// A template (see the library documentation for the file format).
final class NotedTemplate {
  NotedTemplate._(
    this.fields,
    this._text, {
    required this.id,
    required this.kind,
    required this.name,
    required this.created,
    required this.format,
    required NotedPage? page,
    required TemplateBinderSettings? settings,
    required List<NotedPage> pages,
  }) : _page = page, // ignore: prefer_initializing_formals
       _settings = settings, // ignore: prefer_initializing_formals
       _pages = List.unmodifiable(pages);

  /// A page template from [page], as it is now. The page is stored as a top
  /// level page.
  factory NotedTemplate.forPage({
    required String name,
    required NotedPage page,
    String? id,
    DateTime? created,
    String? stewardRules,
  }) {
    final top = page.withMeta(page.meta.withPlacement(parentId: null, order: 0));
    return _build(
      id: id,
      kind: TemplateKind.page,
      name: name,
      created: created,
      extensions: stewardRules == null ? null : RawObject([('stewardRules', RawJson.encode(stewardRules))]).toRaw(),
      body: [('page', RawJson.trusted(_pageText(top)))],
    );
  }

  /// A binder template from the settings of [binder] and its [pages].
  factory NotedTemplate.forBinder({
    required String name,
    required Binder binder,
    required List<NotedPage> pages,
    String? id,
    DateTime? created,
  }) {
    final settings = RawObject([
      ('title', RawJson.encode(binder.title)),
      ('description', RawJson.encode(binder.description)),
      ('owner', RawJson.encode(binder.owner)),
      ('color', RawJson.encode(binder.color)),
    ]);
    return _build(
      id: id,
      kind: TemplateKind.binder,
      name: name,
      created: created,
      body: [
        ('binder', settings.toRaw()),
        ('pages', RawJson.trusted('[${pages.map(_pageText).join(',')}]')),
      ],
    );
  }

  static NotedTemplate _build({
    required String? id,
    required TemplateKind kind,
    required String name,
    required DateTime? created,
    RawJson? extensions,
    required List<(String, RawJson)> body,
  }) {
    final fields = RawObject([
      ('format', RawJson.encode(templateFormatVersion)),
      ('templateId', RawJson.encode(id ?? newId())),
      ('kind', RawJson.encode(kind.name)),
      ('name', RawJson.encode(name)),
      ('created', RawJson.encode((created ?? DateTime.now()).millisecondsSinceEpoch)),
      ('extensions', extensions ?? const RawJson.trusted('{}')),
      ...body,
    ]);
    return _read(fields, null);
  }

  /// Parses the text of a template file.
  ///
  /// Throws [TemplateFormatException] if it isn't valid, and
  /// [UnsupportedTemplateFormatException] if a newer app wrote it.
  static NotedTemplate parse(String source) {
    if (source.isNotEmpty && source.codeUnitAt(0) == 0xFEFF) {
      source = source.substring(1);
    }
    final RawObject fields;
    try {
      fields = RawObject.parse(source);
    } on FormatException catch (e) {
      throw TemplateFormatException('not valid JSON: ${e.message}');
    }
    return _read(fields, source);
  }

  static final RegExp _plainId = RegExp(r'^[A-Za-z0-9_-]+$');

  static NotedTemplate _read(RawObject fields, String? text) {
    final format = fields.integer('format');
    final id = fields.string('templateId');
    if (format == null || id == null || id.isEmpty) {
      throw const TemplateFormatException('malformed template file');
    }
    // The id names the template's files (`<id>.assets`): one plain name, never a path.
    if (!_plainId.hasMatch(id)) throw const TemplateFormatException('the template id is not a plain name');
    if (format > templateFormatVersion) throw UnsupportedTemplateFormatException(format);
    final kind = TemplateKind.parse(fields.string('kind'));
    if (kind == null) throw const TemplateFormatException('unknown template kind');
    NotedPage readOne(RawJson raw) {
      try {
        return readPage(raw.text);
      } on PageFormatException catch (e) {
        throw TemplateFormatException('a page in the template is unreadable: ${e.message}');
      }
    }

    NotedPage? page;
    TemplateBinderSettings? settings;
    final pages = <NotedPage>[];
    try {
      if (kind == TemplateKind.page) {
        final raw = fields['page'];
        if (raw == null || !raw.isObject) {
          throw const TemplateFormatException('the template has no page');
        }
        page = readOne(raw);
      } else {
        final raw = fields['binder'];
        final list = fields['pages'];
        if (raw == null || !raw.isObject || list == null || !list.isArray) {
          throw const TemplateFormatException('the template has no binder or pages');
        }
        final s = RawObject.parse(raw.text);
        settings = TemplateBinderSettings(
          title: s.string('title') ?? '',
          description: s.string('description') ?? '',
          owner: s.string('owner') ?? '',
          color: s.string('color') ?? binderPalette.first,
        );
        for (final item in JsonSpanReader.readArray(list.text)) {
          pages.add(readOne(item));
        }
      }
    } on FormatException catch (e) {
      throw TemplateFormatException('malformed template file: ${e.message}');
    }
    return NotedTemplate._(
      fields,
      text,
      id: id,
      kind: kind,
      name: fields.string('name') ?? '',
      created: fields.integer('created'),
      format: format,
      page: page,
      settings: settings,
      pages: pages,
    );
  }

  /// Every field of the file, in file order.
  final RawObject fields;
  final String? _text;
  final String id;
  final TemplateKind kind;
  final String name;

  /// When the template was made, in milliseconds since the epoch.
  final int? created;
  final int format;
  final NotedPage? _page;
  final TemplateBinderSettings? _settings;
  final List<NotedPage> _pages;

  /// The reserved `extensions` object, verbatim; null if absent.
  RawJson? get extensions => fields['extensions'];

  /// The text of `extensions.stewardRules`, or null when the key is absent, is
  /// not a string, is blank, or is longer than [templateStewardRulesLimit]
  /// characters. Plain text only: it is never interpreted. What it may be used
  /// for is the app's choice: rules from a template someone else wrote steer
  /// an AI, so the app fills them only from its own template.
  String? get stewardRules {
    final raw = extensions;
    if (raw == null || !raw.isObject) return null;
    try {
      final v = RawObject.parse(raw.text).string('stewardRules');
      if (v == null || v.trim().isEmpty || v.length > templateStewardRulesLimit) return null;
      return v;
    } on FormatException {
      return null;
    }
  }

  /// The page of a page template.
  NotedPage get page {
    final p = _page;
    if (p == null) throw StateError('not a page template');
    return p;
  }

  /// The settings of a binder template.
  TemplateBinderSettings get binderSettings {
    final s = _settings;
    if (s == null) throw StateError('not a binder template');
    return s;
  }

  /// The page tree of a binder template.
  List<NotedPage> get pages => _pages;

  /// The text of the template file. A template that was read from text and
  /// not changed gives that text back exactly.
  String write() {
    final t = _text;
    if (t != null) return t;
    final b = StringBuffer('{\n');
    final entries = fields.entries;
    for (var i = 0; i < entries.length; i++) {
      final (k, v) = entries[i];
      b.write('  ${RawJson.encode(k).text}: ${v.text}');
      b.write(i == entries.length - 1 ? '\n' : ',\n');
    }
    b.write('}\n');
    return b.toString();
  }

  /// A new page from a page template: new page id, new box ids and new box
  /// revisions, the boxes and their contents as in the template, and the
  /// template page's title unless [title] is given. It is placed under
  /// [parentId] (null: top level) at [order].
  ///
  /// [boxIds] takes the new ids by the old ones, for [withBoxIds]: which box
  /// types may be decoded is known only where the page goes (0166).
  NotedPage instantiatePage({String? parentId, required int order, String? title, Map<String, String>? boxIds}) {
    var fresh = _freshPage(page, id: newId(), parentId: parentId, order: order, ids: boxIds ?? {});
    if (title != null) fresh = fresh.withMeta(fresh.meta.withTitle(title));
    return fresh;
  }

  /// A new binder from a binder template: the template's settings with a new
  /// binder id, and its page tree with new page and box ids (parent links
  /// follow the new ids). The boxes' data follows with [withBoxIds].
  BinderFromTemplate instantiateBinder() {
    final s = binderSettings;
    final binder = Binder.create(
      title: s.title,
      description: s.description,
      owner: s.owner,
      color: s.color,
    );
    final ids = {for (final p in pages) p.id: newId()};
    final boxIds = {for (final id in ids.values) id: <String, String>{}};
    final out = [
      for (final p in pages)
        _freshPage(
          p,
          id: ids[p.id]!,
          parentId: ids[p.meta.parentId],
          order: p.meta.order,
          ids: boxIds[ids[p.id]]!,
        ),
    ];
    return BinderFromTemplate(binder, out, boxIds: boxIds);
  }
}

String _pageText(NotedPage page) => writePage(page).trimRight();

NotedPage _freshPage(
  NotedPage src, {
  required String id,
  required String? parentId,
  required int order,
  required Map<String, String> ids,
}) {
  final nodes = <CanvasNode>[];
  for (final n in src.nodes) {
    final fresh = _freshNode(n, ids);
    nodes.add(fresh);
  }
  var meta = src.meta.withPlacement(parentId: parentId, order: order);
  meta = PageMeta.tryRead(meta.fields.set('pageId', RawJson.encode(id)))!;
  return NotedPage.fromParts(_remapEdges(src.top, ids), meta, nodes);
}

CanvasNode _freshNode(CanvasNode n, Map<String, String> ids) {
  switch (n) {
    case BoxRecord():
      final nid = newId();
      ids[n.id] = nid;
      // A copy never carries a seal (an older build's template may hold one).
      final c = BoxRecord.unsealedCopy(n, newId: nid);
      var noted = c.noted.remove('baseRev').remove('conflicts');
      if (c.rev != null) noted = noted.set('rev', RawJson.encode(newId()));
      final fields = c.fields.set('noted', noted.toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw()) ?? n;
    case ForeignNode():
      // Only a node that really has an id gets a new one.
      try {
        if (n.raw.isObject && RawObject.parse(n.raw.text).string('id') != null) {
          final nid = newId();
          final copy = n.copyWithId(nid);
          if (copy != null) {
            ids[n.id] = nid;
            return copy;
          }
        }
      } on FormatException {
        // Keep the node as it is.
      }
      return n;
  }
}

/// [page], whose boxes have new ids ([ids]: by the old ones), with the data that
/// names a box of it naming the new one ([BoxCodec.withBoxIds]). The saved text
/// and the stamps stay: nobody edited the box.
///
/// A sealed box, one of a type in [skipTypes] (disallowed on the page, 0166) and
/// one that [codecs] doesn't decode stay byte for byte (invariant 2).
NotedPage withBoxIds(
  NotedPage page,
  Map<String, String> ids,
  CodecRegistry codecs, {
  Set<String> skipTypes = const {},
}) {
  if (ids.isEmpty) return page;
  var out = page;
  for (final b in page.nodes) {
    if (b is! BoxRecord || b.isSealed || skipTypes.contains(b.typeId)) continue;
    final live = codecs.resolve(b);
    if (live is! LiveBox) continue;
    final RawJson data;
    try {
      final next = live.codec.withBoxIds(live.data, ids);
      if (next == null) continue;
      data = RawJson.encode(live.codec.encode(next));
    } on Object {
      continue; // as for a codec that names no box
    }
    final rev = newId();
    final changed = b.withContent(
      data: data,
      dataVersion: live.codec.dataVersion,
      snapshotText: b.snapshotText,
      newRev: rev,
      device: b.device,
      at: b.editedAt,
    );
    // The revision it replaces is of no saved version.
    out = out.replaceNode(
      changed.withLayoutRestored(b.rawLayout, rev: b.rev == null ? null : rev, baseRev: b.baseRev),
    );
  }
  return out;
}

// Edges point at node ids; follow the new ids.
RawObject _remapEdges(RawObject top, Map<String, String> ids) {
  final raw = top['edges'];
  if (raw == null || !raw.isArray || ids.isEmpty) return top;
  try {
    var changed = false;
    final out = <String>[];
    for (final item in JsonSpanReader.readArray(raw.text)) {
      if (!item.isObject) {
        out.add(item.text);
        continue;
      }
      var o = RawObject.parse(item.text);
      var edited = false;
      for (final k in const ['fromNode', 'toNode']) {
        final v = o.string(k);
        final mapped = v == null ? null : ids[v];
        if (mapped != null) {
          o = o.set(k, RawJson.encode(mapped));
          edited = true;
        }
      }
      changed = changed || edited;
      out.add(edited ? o.toRaw().text : item.text);
    }
    return changed ? top.set('edges', RawJson.trusted('[${out.join(',')}]')) : top;
  } on FormatException {
    return top;
  }
}

/// The result of reading one template file.
sealed class TemplateEntry {
  const TemplateEntry(this.path);

  final String path;
}

final class ReadableTemplate extends TemplateEntry {
  const ReadableTemplate(super.path, this.template, this.identity);

  final NotedTemplate template;

  /// The identity of the bytes the scan read: what [TemplateStore.delete]
  /// must still find to delete the file.
  final ContentIdentity identity;
}

/// A file that couldn't be read as a template. The store never overwrites
/// it.
final class UnreadableTemplate extends TemplateEntry {
  const UnreadableTemplate(super.path, this.reason);

  final String reason;
}

/// The template files in one folder.
final class TemplateStore {
  TemplateStore(this.directory);

  final Directory directory;

  /// Reads every template file in the folder, newest first. A folder that
  /// doesn't exist has none; it is not created.
  ///
  /// With [sweep] true it first puts back what a crashed delete left under a
  /// set-aside name (see [sweepAsideFiles]); that writes, so only a caller
  /// that may write to the folder, and has no delete of its own in flight on
  /// it, passes it. Without it such a leftover is listed as unreadable.
  Future<List<TemplateEntry>> scan({bool sweep = false, CoordinationCheck? expect}) async {
    // Taken before the first await (t2c): see [captureCoordinationCheck].
    final check = expect ?? captureCoordinationCheck([directory.path]);
    if (!await directory.exists()) return const [];
    if (sweep) await sweepAsideFiles(directory, extension: templateExtension, expect: check);
    final entries = <TemplateEntry>[];
    await for (final listed in directory.list()) {
      // A `.<name>.icloud` stub is listed as `<name>`, not downloaded; a file
      // listed beside its stub speaks for itself.
      var f = listed;
      var stubbed = false;
      if (f is File) {
        final target = stubTargetName(f.path.split(RegExp(r'[\\/]')).last);
        if (target != null) {
          final real = File('${directory.path}${Platform.pathSeparator}$target');
          if (real.existsSync()) continue;
          f = real;
          stubbed = true;
        }
      }
      if (f is File && (f.path.endsWith(asideSuffix) || f.path.endsWith(verifiedSuffix))) {
        entries.add(UnreadableTemplate(f.path, 'left over from a delete; not put back yet'));
        continue;
      }
      if (f is! File || !f.path.endsWith(templateExtension)) continue;
      if (stubbed) {
        entries.add(UnreadableTemplate(f.path, stillDownloading));
        continue;
      }
      try {
        final r = await readStored(f.path);
        if (r is StoredNotDownloaded) {
          entries.add(UnreadableTemplate(f.path, stillDownloading));
          continue;
        }
        if (r is StoredMissing) {
          entries.add(UnreadableTemplate(f.path, 'Cannot open file; it is gone'));
          continue;
        }
        if (r is StoredFailed) throw r.error;
        final bytes = (r as StoredBytes).bytes;
        final text = utf8.decode(bytes);
        entries.add(ReadableTemplate(f.path, NotedTemplate.parse(text), ContentIdentity.ofBytes(bytes)));
      } on TemplateFormatException catch (e) {
        entries.add(UnreadableTemplate(f.path, e.message));
      } on FileSystemException catch (e) {
        entries.add(UnreadableTemplate(f.path, e.message));
      } on FormatException {
        entries.add(UnreadableTemplate(f.path, 'not valid UTF-8 text'));
      }
    }
    int created(TemplateEntry e) => e is ReadableTemplate ? e.template.created ?? 0 : 0;
    entries.sort((a, b) {
      final c = created(b).compareTo(created(a));
      return c != 0 ? c : a.path.compareTo(b.path);
    });
    return entries;
  }

  /// The file that holds (or will hold) the template [templateId].
  File fileFor(String templateId) =>
      File('${directory.path}${Platform.pathSeparator}$templateId$templateExtension');

  static int _tmpCounter = 0;

  /// Writes [template] to a unique temporary file and publishes it with
  /// [publishExclusive], so it never replaces anything. Throws
  /// [FileSystemException] if a file for its id already exists (it is left as
  /// it is), and [StorageBusy] when the folder's coordination refuses (nothing
  /// is written).
  Future<File> save(NotedTemplate template) async {
    final file = fileFor(template.id);
    if (await file.exists() || isDataless(file.path)) {
      throw FileSystemException('template file already exists', file.path);
    }
    // One coordinated write on the folder (N4, C2: a refusal is not a failure
    // to fall back from).
    await coordinated(
      CoordinatedWrite([CoordinationIntent(directory.path, CoordinationKind.write)]),
      () async {
        await directory.create(recursive: true);
      },
    );
    final tmp = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
    try {
      await tmp.writeAsString(template.write(), flush: true);
      if (!await publishExclusive(tmp, file.path)) {
        throw FileSystemException('template file already exists', file.path);
      }
    } finally {
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // Only a leftover with this call's own name.
      }
    }
    return file;
  }

  /// Deletes the template file at [path], which must be a template file in
  /// this folder, only if it still holds the bytes with identity [expected]
  /// (see [ReadableTemplate.identity] and [deleteFileIfMatches]). A file that
  /// changed is kept.
  Future<DeleteResult> delete(String path, ContentIdentity expected) async {
    final f = File(path);
    if (!path.endsWith(templateExtension) || f.parent.absolute.path != directory.absolute.path) {
      throw ArgumentError.value(path, 'path', 'not a template file of this folder');
    }
    return deleteFileIfMatches(path, identity: expected);
  }
}

/// [page] as a template or another copy keeps it (0239): every box whose
/// settings this device reads loses its codes, owner and auto-commit, and
/// keeps its tombstones ([boxSettingsForCopy]); boxes of the types in
/// [dropTypes] are left out (chosen by type id, never decoded). Boxes of the
/// types in [skipTypes] (disallowed on the page, 0166), and boxes the codecs
/// don't decode (data that doesn't read), are not decoded either: a note, AI
/// or flow box at data version 1 among them has only its `settings` member
/// made what a copy keeps ([rawBoxForCopy]), every other byte of its data
/// staying. A box of any other type or data version is left exactly as it
/// is (invariant 2). An owner or a steward level in a copy would grant as
/// soon as the type is enabled (0244, 0245).
///
/// A box holding a `seal` is first made an unsealed copy under a new id
/// ([BoxRecord.unsealedCopy], header only, label kept), decoded or not; the
/// page's edges and the data of its boxes ([withBoxIds]) follow the new id.
NotedPage withoutCopiedSettings(
  NotedPage page,
  CodecRegistry codecs, {
  Set<String> skipTypes = const {},
  Set<String> dropTypes = const {},
}) {
  final ids = <String, String>{};
  final nodes = <CanvasNode>[];
  var changed = false;
  for (final n in page.nodes) {
    if (n is! BoxRecord) {
      nodes.add(n);
      continue;
    }
    if (dropTypes.contains(n.typeId)) {
      changed = true;
      continue;
    }
    var b = n;
    if (b.noted.containsKey('seal')) {
      final nid = newId();
      ids[b.id] = nid;
      b = BoxRecord.unsealedCopy(b, newId: nid);
    }
    final live = skipTypes.contains(b.typeId) ? null : codecs.resolve(b);
    if (live is! LiveBox) {
      b = rawBoxForCopy(b);
    } else {
      final settings = live.codec.boxSettings(live.data);
      var next = settings == null ? null : live.codec.withBoxSettings(live.data, boxSettingsForCopy(settings));
      // A flow box keeps no record of what happened to the box it came from.
      final data = next ?? live.data;
      if (data is FlowData) {
        final clean = flowDataWithoutTrackerHistory(data);
        if (!identical(clean, data)) next = clean;
      }
      if (next != null) b = commitBox(b, live.codec, next);
    }
    if (!identical(b, n)) changed = true;
    nodes.add(b);
  }
  if (!changed) return page;
  final copy = NotedPage.fromParts(_remapEdges(page.top, ids), page.meta, nodes);
  return withBoxIds(copy, ids, codecs, skipTypes: skipTypes);
}
