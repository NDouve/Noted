// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/sheet.dart' show SheetAiText, SheetSearchTexts, WorkBudget, isSheetRange, sheetAiText, sheetRangeFormText, sheetSearchCharacters, sheetSearchPlaces, sheetTextTooLarge, sheetTextWork;

import 'connection.dart' show Permission;
import 'library.dart';
import 'search_places.dart';

/// What a tool returns: text for the AI, and whether it is an error.
typedef ToolOutput = ({String text, bool isError});

/// A box in a page's text: its id and the offset its part ends at.
typedef RenderedBox = ({String id, int end});

/// The text a tool gives for a page that doesn't exist or that AI can't
/// see: the same either way, so a Privileged or Guarded page can't be told
/// from no page.
String noSuchPage(String id) => 'No page with id "$id".';

/// What the AI is told for a box code whose page has more than one copy in
/// Noted's folders (the app's choice between them is in its memory only, so
/// the server can't tell which one is the page).
const String ambiguousPageText =
    "This box's page has more than one copy in Noted's folders, so it can't be read or written until only one is left.";

/// What the AI is told for a closed write whose page, or a page above it, is in
/// a folder listed as a binder whose file can't be used.
const String binderUnusableText =
    "This box's page is in a binder whose file can't be read, so it can't be written until the file is fixed.";

/// The text for a box that isn't there, or that the AI may not read.
String noSuchBox(String id) => 'No box with id "$id".';

/// The text for a range of a box that isn't a sheet the server can read.
const String noRangesText = 'This box has no ranges.';

/// The most UTF-16 units of a Sheet box's data that is decoded: twice the box's
/// own cap.
const int sheetReadMaxLength = 4 * 1024 * 1024;

/// The most UTF-16 units of Sheet box data that one search decodes: four boxes at
/// their own cap. A sheet it has no room for is searched by its stored snapshot.
const int sheetSearchMaxLength = 8 * 1024 * 1024;

/// The most characters of cells that one search looks at in all its sheets. One
/// that may take [sheetSearchCharacters] and has no room for them is searched by
/// its stored snapshot too.
const int sheetSearchMaxCharacters = 64 * 1024 * 1024;

/// The box types the server can render, by type id. Any other box
/// (unsupported, or from a newer module) is a placeholder.
const Map<String, String> boxTypeNames = {
  'noted.note': 'note',
  'noted.drawing': 'drawing',
  'noted.image': 'image',
  'noted.file': 'file',
  aiBoxTypeId: 'ai',
  'noted.flow': 'flow',
};

/// The data versions of each box type the server can render, by type id: a
/// box is shown only when its type is here and its `v` is in the set, so the
/// data of any other version is never parsed (invariant 2). The MCP server
/// can't import the box modules; `invariant_test.dart` checks that the highest
/// version here is each module's `dataVersion`.
const Map<String, Set<int>> boxDataVersions = {
  'noted.note': {1},
  'noted.drawing': {1},
  'noted.image': {1},
  'noted.file': {1},
  aiBoxTypeId: {1},
  'noted.flow': {1},
};

/// Whether the server supports box [b]: its type is known and its data
/// version is one of [boxDataVersions]. Checked before any decode.
/// [off] (from [LibraryPage.disallowed]) is passed by merge requests only: a type its page or binder disallows
/// behaves like a switched-off module there (0166). Reads and search still show it (0111).
bool isSupportedBox(BoxRecord b, [Set<String> off = const {}]) =>
    !off.contains(b.typeId) && (boxDataVersions[b.typeId]?.contains(b.dataVersion) ?? false);

/// The box types the server shows but never writes, with the data versions it
/// shows (0282, 0098): the code block, the text file box, the Plan box, the Map
/// box and the Sheet box. They are not in [boxDataVersions], which stays the only gate for writes, revisions
/// and merge requests, so no write path can reach them. The two tables are
/// disjoint; `version_gate_test.dart` checks that each top version here is the
/// module's `dataVersion`.
const Map<String, Set<int>> boxReadOnlyVersions = {
  'noted.code': {1},
  'noted.textfile': {1},
  'noted.plan': {1},
  'noted.map': {1},
  'noted.sheet': {1},
};

/// The names [boxType] gives the types of [boxReadOnlyVersions].
const Map<String, String> boxReadOnlyNames = {
  'noted.code': 'code',
  'noted.textfile': 'text file',
  'noted.plan': 'plan',
  'noted.map': 'map',
  'noted.sheet': 'sheet',
};

/// Whether the server can show box [b]: [isSupportedBox], or a type of
/// [boxReadOnlyVersions] at one of its versions (and not in [off]). Used only
/// by [NotedTools.boxType]; no write path asks it.
bool isReadableBox(BoxRecord b, [Set<String> off = const {}]) =>
    isSupportedBox(b, off) ||
    (!off.contains(b.typeId) && (boxReadOnlyVersions[b.typeId]?.contains(b.dataVersion) ?? false));

/// Decodes a box's data. The one place the server parses box data, so only
/// after [isSupportedBox] (the write, revision and merge gate) or
/// [isReadableBox] (rendering). The counting-decode tests in
/// `version_gate_test.dart` and `code_read_test.dart` keep it so, and a
/// source scan there checks which gate each call site uses.
Object? decodeBoxData(RawJson data) => data.decode();

/// How box data is decoded: [decodeBoxData], or a counting stand-in in tests.
typedef BoxDecode = Object? Function(RawJson data);

/// The page-reading tools of the MCP server, over [library]. One instance
/// answers one tool call: its sheets share the work their formulas may take and
/// what a search may decode of them.
///
/// Enforced on every call, from the page AI access (0100):
/// - Without a code only Open pages exist. Privileged and Guarded pages are
///   invisible: not listed, not found, not searched, and a link to one keeps
///   only its text.
/// - With a page or binder code the app answers with the pages the code
///   covers ([granted]); those Privileged pages are visible too. A Guarded
///   page is never visible, whatever [granted] holds (the app doesn't list
///   one; this is a second check).
/// - On a visible page every box can be read, AI boxes included (what an AI
///   wrote carries its marker). Encrypted and unsupported boxes are always a
///   placeholder, never their data. A Plan or a Map box is its stored snapshot; its data
///   is never decoded.
/// - Pages in locked binders are never visible.
///
/// The server doesn't check codes: the app does, then gives a grant, and
/// [granted] and [readGrantedBox] only read saved files for what it granted.
final class NotedTools {
  /// [granted] are the ids of the Privileged pages the app said the code
  /// may read. With [openPages] false no page is visible at all (a box code:
  /// the AI sees that box and nothing else).
  NotedTools(
    this.library, {
    Set<String> granted = const {},
    this.openPages = true,
    this.decode = decodeBoxData,
  }) :
       granted = Set.unmodifiable(granted),
       _permissions = null;

  /// The read tools of a remote connection ([RemoteTools]), which may read the
  /// Open and Privileged pages of the binders in [permissions] (by binder id)
  /// and knows of nothing else: a box link that could lead to several boxes, the
  /// source of a seal that isn't readable, and a link to a hidden page anywhere
  /// in a flow box are left out too, from the text and from the search.
  NotedTools.remote(this.library, Map<String, Permission> permissions, {this.decode = decodeBoxData})
    : granted = const {},
      openPages = false,
      _permissions = Map.unmodifiable(permissions);

  final NotedLibrary library;
  final Set<String> granted;
  final bool openPages;

  // The binders a remote connection may read; null for the local server.
  final Map<String, Permission>? _permissions;

  /// How box data is decoded (a test counts the calls).
  final BoxDecode decode;

  final WorkBudget _sheetWork = WorkBudget(sheetTextWork);
  int _sheetsSearched = 0; // UTF-16 units
  int _sheetCharacters = 0;

  bool _canRead(LibraryPage p) {
    if (p.locked) return false;
    if (_permissions case final permissions?) {
      return p.access != AiAccess.guarded && permissions.containsKey(p.location.binder?.id);
    }
    return switch (p.access) {
      AiAccess.open => openPages,
      AiAccess.privileged => granted.contains(p.id),
      AiAccess.guarded => false,
    };
  }

  /// The pages AI may know about, in a stable order.
  late final List<LibraryPage> visible = [
    for (final p in library.pages)
      if (_canRead(p)) p,
  ]..sort((a, b) => a.id.compareTo(b.id));

  LibraryPage? _visiblePage(String id) {
    final p = library.page(id);
    return p == null || !_canRead(p) ? null : p;
  }

  // ---------------------------------------------------------------------------
  // list_pages

  /// The page tree AI can see: each page's id, title, parent (its nearest
  /// visible ancestor, so a hidden page in between is not revealed), access
  /// and folder or binder, as JSON.
  ToolOutput listPages() =>
      (text: const JsonEncoder.withIndent('  ').convert({'pages': pageEntries()}), isError: false);

  /// What [listPages] lists.
  List<Map<String, Object?>> pageEntries() {
    final shown = {for (final p in visible) p.id: p};
    final parentOf = _parents(shown.keys.toSet());
    final pages = [
      for (final p in shown.values)
        {
          'id': p.id,
          'title': p.title,
          'parent': parentOf(p),
          'access': p.access.value,
          'location': p.location.name,
        },
    ];
    pages.sort((a, b) {
      final l = '${a['location']}'.compareTo('${b['location']}');
      return l != 0 ? l : '${a['title']}'.compareTo('${b['title']}');
    });
    return pages;
  }

  /// The visible pages of the binders whose folders are [paths], as the steward's
  /// `list_binder` gives those of one, each with its binder's name.
  ToolOutput listBinders(Set<String> paths) {
    final shown = [
      for (final p in library.pages)
        if (p.location.binder != null && paths.contains(p.location.path) && _canRead(p)) p,
    ];
    final parentOf = _parents({for (final p in shown) p.id});
    return (
      text: const JsonEncoder.withIndent('  ').convert({
        'pages': [
          for (final p in shown)
            {'id': p.id, 'title': p.title, 'parent': parentOf(p), 'order': p.page.meta.order, 'binder': p.location.name},
        ],
      }),
      isError: false,
    );
  }

  // Each page's nearest ancestor in [shown], so a hidden one in between is not
  // revealed.
  String? Function(LibraryPage) _parents(Set<String> shown) {
    final metas = {for (final q in library.pages) q.id: q.page.meta};
    return (p) {
      final seen = <String>{p.id};
      var at = p.page.meta.parentId;
      while (at != null && seen.add(at)) {
        if (shown.contains(at)) return at;
        at = metas[at]?.parentId;
      }
      return null;
    };
  }

  // ---------------------------------------------------------------------------
  // read_page and read_box

  /// The page as markdown: its title, then each box in reading order (top
  /// to bottom, then left to right) with its type and content.
  ToolOutput readPage(String id) => switch (renderPage(id)) {
    null => (text: noSuchPage(id), isError: true),
    final r => (text: r.text, isError: false),
  };

  /// What [readPage] says of a visible page, with where each box ends in it, or
  /// null when there is none.
  ({String text, List<RenderedBox> boxes})? renderPage(String id) {
    final p = _visiblePage(id);
    if (p == null) return null;
    final b = StringBuffer('# ${p.title}\n');
    final nodes = readingOrder(p.page.nodes);
    if (nodes.isEmpty) b.write('\n(This page has no boxes.)\n');
    final boxes = <RenderedBox>[];
    for (final n in nodes) {
      b.write('\n${_boxBlock(n, p.disallowed, p)}\n');
      boxes.add((id: n.id, end: b.length));
    }
    return (text: b.toString(), boxes: boxes);
  }

  /// Why [range] is a part of no sheet, whatever the box, or null. A caller asks
  /// before it asks for a grant or the library. A blank one is none.
  static String? rangeRefusal(String? range) =>
      range == null || range.trim().isEmpty || isSheetRange(range) ? null : sheetRangeFormText;

  /// The box [boxId] on a visible page, as [readPage] shows it. A box id is
  /// only unique on its page: with [pageId] only that page is looked at;
  /// without it, if several visible pages have the id, the first page by id
  /// answers. [range] is a part of a Sheet box, as [sheetAiText] takes it; a
  /// blank one is none.
  ToolOutput readBox(String boxId, {String? pageId, String? range}) {
    final found = _findBox(boxId, pageId);
    if (found == null) return (text: noSuchBox(boxId), isError: true);
    final (p, n) = found;
    if (range == null || range.trim().isEmpty) return (text: _boxBlock(n, p.disallowed, p), isError: false);
    if (boxType(n) != 'sheet') return (text: noRangesText, isError: true);
    final (:text, :isError) = _sheetText(n as BoxRecord, range: range);
    return isError ? (text: text, isError: true) : (text: _boxBlock(n, p.disallowed, p, text), isError: false);
  }

  /// The id of the page [readBox] reads the box on, or null when it finds none.
  String? pageOfBox(String boxId, {String? pageId}) => _findBox(boxId, pageId)?.$1.id;

  (LibraryPage, CanvasNode)? _findBox(String boxId, String? pageId) {
    for (final p in visible) {
      if (pageId != null && pageId.isNotEmpty && p.id != pageId) continue;
      for (final n in p.page.nodes) {
        if (n.id == boxId) return (p, n);
      }
    }
    return null;
  }

  /// The AI box a box code was granted, read from its saved page. Nothing of
  /// the page is given, not its title or id, and a link to a page keeps only
  /// its text. A grant for a box that isn't an AI box, or isn't on the
  /// page, answers as a missing box. An AI box has no [range].
  ToolOutput readGrantedBox(AiLinkBoxGrant grant, {String? range}) {
    // The hint first: a page with more than one copy is not read at all.
    if (library.isAmbiguous(grant.page)) return (text: ambiguousPageText, isError: true);
    final p = library.page(grant.page);
    CanvasNode? node;
    if (p != null) {
      for (final n in p.page.nodes) {
        if (n.id == grant.box) node = n;
      }
    }
    if (node is! BoxRecord || node.typeId != aiBoxTypeId) {
      return (text: noSuchBox(grant.box), isError: true);
    }
    if (range != null && range.trim().isNotEmpty) return (text: noRangesText, isError: true);
    return (text: _boxBlock(node, p!.disallowed), isError: false);
  }

  /// The two versions of the note or AI box [boxId] on page [pageId], from the
  /// saved page file's conflict record (the box's first recorded other
  /// version), rendered exactly as [readBox] would show a box: the same
  /// renderer, with a link to a page the AI can't see reduced to its text. An
  /// AI box keeps its `<ai-written>` lines. Null when the page isn't readable
  /// by this tools instance (Guarded, locked, not granted), the box isn't a
  /// note or AI box, is encrypted, has no non-deleted conflict record, the
  /// other version isn't a box of the same type, or a version is larger than
  /// [maxBytes] of text.
  ({String mine, String theirs})? conflictVersions(String pageId, String boxId, {int maxBytes = 100000}) {
    final p = _visiblePage(pageId);
    if (p == null) return null;
    CanvasNode? node;
    for (final n in p.page.nodes) {
      if (n.id == boxId) node = n;
    }
    if (node is! BoxRecord ||
        (node.typeId != 'noted.note' && node.typeId != aiBoxTypeId) ||
        isEncrypted(node) ||
        !isSupportedBox(node, p.disallowed)) {
      return null;
    }
    BoxConflict? conflict;
    for (final c in node.conflicts) {
      if (!c.deleted && c.node != null) {
        conflict = c;
        break;
      }
    }
    if (conflict == null) return null;
    final other = readNode(conflict.node!, fallbackId: boxId);
    if (other is! BoxRecord || other.typeId != node.typeId || isEncrypted(other) || !isSupportedBox(other, p.disallowed)) {
      return null;
    }
    final mine = boxText(node, p.disallowed);
    final theirs = boxText(other, p.disallowed);
    if (utf8.encode(mine).length > maxBytes || utf8.encode(theirs).length > maxBytes) return null;
    return (mine: mine, theirs: theirs);
  }

  // [disallowed] is the page's disallowed box types: such a box is shown, as
  // before (0111), but has no revision. [text] is its content when it is known.
  String _boxBlock(CanvasNode n, Set<String> disallowed, [LibraryPage? page, String? text]) =>
      '**${boxType(n)}** · box `${n.id}`${_boxMeta(n, disallowed)}\n\n${text ?? boxText(n, const {}, page)}';

  /// The content revision of box [n] ([boxContentRevision]) as the saved file
  /// holds it, or null: only for a box this server decodes anyway (a supported
  /// type and data version that the page allows, not encrypted), and not a
  /// drawing, whose data is never decoded here. It is the value `write_box`
  /// takes as `expect_revision`.
  String? contentRevision(CanvasNode n, [Set<String> disallowed = const {}]) {
    if (n is! BoxRecord || n.typeId == 'noted.drawing' || isEncrypted(n) || !isSupportedBox(n, disallowed)) return null;
    final data = _decodeSafe(n);
    return data is Map ? boxContentRevision(data) : null;
  }

  // The box's label and seal from its saved header (an encrypted box's too;
  // nothing in them is content): ` · label: snapshot · sealed: true`, then a
  // line with `from`, `to`, `reason` and the source. The reason and the source
  // title are plain text, escaped; the title is shown only when this caller
  // can read the source page.
  String _boxMeta(CanvasNode n, Set<String> disallowed) {
    if (n is! BoxRecord) return '';
    final b = StringBuffer();
    final label = n.label;
    if (label != null) b.write(' · label: ${label.name}');
    if (n.isSealed) {
      b.write(' · sealed: true');
      if (n.changedAfterSealing) b.write(' (changed after sealing)');
    }
    final revision = contentRevision(n, disallowed);
    if (revision != null) b.write(' · revision: $revision');
    final s = n.isSealed ? n.seal : null;
    if (s == null) return b.toString();
    final parts = <String>[
      if (s.from case final from?) 'from: ${_isoTime(from)}',
      if (s.to case final to?) 'to: ${_isoTime(to)}',
      if (s.reason case final reason?) 'reason: ${plainMarkdownText(reason)}',
    ];
    final source = s.source;
    if (source != null && (source.page != null || source.box != null) && (_permissions == null || _reaches(source.page, source.box))) {
      final page = source.page;
      final title = source.title;
      parts.add([
        'source:',
        if (page != null) 'page `${_idText(page)}`',
        if (source.box case final box?) 'box `${_idText(box)}`',
        if (title != null && page != null && _linkedPage(page) != null) 'title: ${plainMarkdownText(title)}',
      ].join(' '));
    }
    if (parts.isNotEmpty) b.write('\n${parts.join(' · ')}');
    return b.toString();
  }

  // Whether a remote connection can read page [page] and box [box] on it (a box
  // without a page: the one readable box with that id).
  bool _reaches(String? page, String? box) {
    if (page == null) return box != null && _boxesReadable(box) == 1;
    final p = _visiblePage(page);
    return p != null && (box == null || p.page.node(box) is BoxRecord);
  }

  int _boxesReadable(String box) => _boxPages[box]?.shown ?? 0;

  // How many pages AI can see, and can't see, have a box with each id. A sheet can
  // link to a box in every cell.
  late final Map<String, ({int shown, int hidden})> _boxPages = () {
    final out = <String, ({int shown, int hidden})>{};
    for (final p in library.pages) {
      final readable = _canRead(p);
      final ids = <String>{};
      for (final n in p.page.nodes) {
        if (!ids.add(n.id) || n is! BoxRecord) continue;
        final (:shown, :hidden) = out[n.id] ?? (shown: 0, hidden: 0);
        out[n.id] = readable ? (shown: shown + 1, hidden: hidden) : (shown: shown, hidden: hidden + 1);
      }
    }
    return out;
  }();

  static String _isoTime(int ms) {
    try {
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();
    } on Object {
      return '$ms';
    }
  }

  // An id from a file, kept inside its code span.
  static String _idText(String id) => id.replaceAll(RegExp(r'[`\r\n]'), '');

  /// The kind of box [n] is: note, drawing, image, file, ai, flow, code, text
  /// file, plan, map, sheet, encrypted or unsupported (a type in [off], passed by merge
  /// requests only, is unsupported).
  String boxType(CanvasNode n, [Set<String> off = const {}]) {
    if (n is! BoxRecord) return 'unsupported';
    if (isEncrypted(n)) return 'encrypted';
    if (!isReadableBox(n, off)) return 'unsupported';
    return boxTypeNames[n.typeId] ?? boxReadOnlyNames[n.typeId] ?? 'unsupported';
  }

  /// The content of box [n] as text for AI: a note as markdown, a drawing
  /// as `[drawing]`, an image as `[image: alt]` and a file as `[file: name]`,
  /// each with its size ([_imageText], [_fileText]), a
  /// flow as its snapshot and canonical data (`flowAiText`), a code block as a
  /// fenced block (`codeBlockAiText`), a text file as its name and fenced text
  /// (`textFileAiText`), a plan or a map as its stored snapshot, fenced (`snapshotAiText`), a
  /// sheet as the first part of its cells, fenced (`sheetAiText`),
  /// and any other box as a placeholder that holds none of its data. Data is
  /// decoded only for a type [boxType] named, and a plan's or a map's never; a code block,
  /// text file or sheet whose data isn't exactly the v1 layout is a placeholder too,
  /// and so is a plan or a map without a snapshot. Code, text files, plans, maps and sheets go
  /// through the link filter ([_withoutHiddenAddresses]), and what the app cut
  /// also loses an address cut short ([_withoutHiddenOrCutAddresses]).
  String boxText(CanvasNode n, [Set<String> off = const {}, LibraryPage? page]) {
    switch (boxType(n, off)) {
      case 'encrypted':
        return '[encrypted box]';
      case 'unsupported':
        return '[unsupported box]';
      case 'drawing':
        return '[drawing]';
      case 'plan' || 'map':
        return snapshotAiText((n as BoxRecord).snapshotText, filter: _withoutHiddenOrCutAddresses) ?? '[unsupported box]';
      case 'sheet':
        return _sheetText(n as BoxRecord).text;
    }
    final box = n as BoxRecord;
    final data = _decodeSafe(box);
    switch (box.typeId) {
      case 'noted.note':
        return noteToMarkdown(data, linkTarget: _linkTarget);
      case aiBoxTypeId:
        return noteToMarkdown(data, markAi: true, linkTarget: _linkTarget);
      case 'noted.image':
        return _imageText(data);
      case 'noted.file':
        return _fileText(data);
      case 'noted.flow':
        return _flowText(data, ai: true, page: page, boxId: box.id);
      case 'noted.code':
        return codeBlockAiText(data, filter: _withoutHiddenAddresses) ?? '[unsupported box]';
      case 'noted.textfile':
        return textFileAiText(data, filter: _withoutHiddenAddresses, cutFilter: _withoutHiddenOrCutEnd) ?? '[unsupported box]';
    }
    return '[unsupported box]';
  }

  // An image box for AI: its description and its size in pixels, from the saved
  // data only. A size that isn't a positive whole number is left out.
  String _imageText(Object? data) {
    if (data is! Map || data['image'] is! Map) return '[image, empty]';
    final alt = _mediaName(_string(data['alt']).trim(), maxRunes: null);
    final (width, height) = (data['width'], data['height']);
    final size = width is int && width > 0 && height is int && height > 0 ? ' ($width × $height px)' : '';
    return '${alt.isEmpty ? '[image, no description]' : '[image: $alt]'}$size';
  }

  // A file box for AI: its name and size. The file isn't looked for.
  String _fileText(Object? data) {
    final file = data is Map ? data['file'] : null;
    if (file is! Map) return '[file, empty]';
    final size = file['size'];
    return '[file: ${_mediaName(_string(file['name']))}]${size is int && size > 0 ? ' (${formatByteSize(size)})' : ''}';
  }

  // A description or file name: hidden addresses cut, then one line, as a text
  // file's name. A search takes it as it is, not as escaped for Markdown.
  String _mediaName(String s, {int? maxRunes = 255, bool escape = true}) =>
      aiNameText(_withoutHiddenAddresses(s), escape: escape, maxRunes: maxRunes).trim();

  static String _string(Object? v) => v is String ? v : '';

  // A Sheet box's cells, or those of [range]. Data over [sheetReadMaxLength]
  // isn't decoded. Only a refused range is an error.
  SheetAiText _sheetText(BoxRecord box, {String? range}) {
    if (_isLongSheet(box)) return (text: sheetTextTooLarge, isError: false);
    return sheetAiText(_decodeSafe(box), range: range, budget: _sheetWork, filter: _withoutHiddenAddresses) ??
        (text: '[unsupported box]', isError: false);
  }

  static bool _isLongSheet(BoxRecord box) => (box.data?.length ?? 0) > sheetReadMaxLength;

  // A flow box: for AI, the snapshot and the canonical data with links in
  // notes filtered; for search, the snapshot only, its links filtered the same. Data that isn't a flow is
  // a placeholder.
  String _flowText(Object? data, {required bool ai, LibraryPage? page, String? boxId}) {
    try {
      final flow = FlowData.fromJson(data);
      final shown = _permissions == null ? flow : FlowData.fromJson(_flowWithoutHiddenLinks(data, keepExit: ai));
      if (!ai) return flowSnapshot(flowWithLinks(shown, _linkTarget, anyCase: _permissions != null));
      // A flow box lists the proposals for it (the binder file's and its
      // counting copies'), each with its derived state. The box is on a page
      // this reader may read, so its proposals are too; their text goes through
      // the same link filter as the box's.
      final proposals = page != null && boxId != null
          ? trackerProposalViews(page.location.proposals, pageId: page.id, boxId: boxId, box: flow, now: DateTime.now().millisecondsSinceEpoch)
          : const <TrackerProposalView>[];
      return flowAiText(shown, linkTarget: _linkTarget, anyCase: _permissions != null, proposals: proposals);
    } on Object {
      return '[unreadable flow box]';
    }
  }

  // A flow's data with every link in any of its texts through [_linkTarget], for
  // a remote connection. With [keepExit] the exit lines stay as saved:
  // [flowAiText] filters those itself, after it has checked their hash.
  Object? _flowWithoutHiddenLinks(Object? data, {required bool keepExit}) {
    Object? walk(Object? v, bool item) => switch (v) {
      final String s => _withoutHiddenLinks(s),
      final List<Object?> l => [for (final e in l) walk(e, false)],
      final Map<Object?, Object?> m => {
        for (final e in m.entries)
          _withoutHiddenLinks('${e.key}'): item && keepExit && e.key == 'exit' && e.value is String ? e.value : walk(e.value, false),
      },
      _ => v,
    };
    if (data is! Map) return data;
    return {
      for (final e in data.entries)
        _withoutHiddenLinks('${e.key}'): e.key == 'items' && e.value is List ? [for (final i in e.value as List) walk(i, true)] : walk(e.value, false),
    };
  }

  // The link filter of a flow box: a markdown link that [_linkTarget] refuses
  // keeps its label, and any other refused `noted:` text is cut up to the next
  // space or closing bracket.
  String _withoutHiddenLinks(String s) => !_notedScheme.hasMatch(s)
      ? s
      : filterMarkdownLinks(s, _linkTarget).replaceAllMapped(_bareLink, (m) => _linkTarget(m[0]!) ?? '');

  // The link filter of the read-only types, whose text may be code: only a page
  // or box address ([_address]) this caller can't follow is cut, and a markdown
  // link that starts with one keeps its label. Everything else stays as written. Linear in
  // the length of [s]. With [cutToo], an address cut short is left out as well.
  String _withoutHiddenAddresses(String s, {bool cutToo = false}) {
    if (!_notedScheme.hasMatch(s)) return s;
    bool hidden(String href) => _hidden[href.toLowerCase()] ??= _linkTarget(href.toLowerCase()) == null;
    final text = filterMarkdownLinks(s, (href) => switch (_address.matchAsPrefix(href)?[0]) {
      final address? when hidden(address) => null,
      _ => href,
    });
    // Built one unit at a time and checked at its end, so an address that a cut
    // joins together is found too.
    final out = <int>[];
    void dropCut() {
      while (out.isNotEmpty && _isHexDigit(out.last)) {
        final from = out.length - _addressMaxLength;
        final address = _cutAddress.firstMatch(String.fromCharCodes(out.sublist(from < 0 ? 0 : from)))?[0];
        if (address == null) return;
        out.length -= address.length;
      }
    }

    for (final unit in text.codeUnits) {
      if (cutToo && !_isHexDigit(unit)) dropCut();
      out.add(unit);
      if (out.length <= _idLength || out[out.length - _idLength - 1] != 0x2f) continue;
      final from = out.length - _addressMaxLength;
      final address = _addressAtEnd.firstMatch(String.fromCharCodes(out.sublist(from < 0 ? 0 : from)))?[0];
      if (address != null && hidden(address)) out.length -= address.length;
    }
    if (cutToo) dropCut();
    return String.fromCharCodes(out);
  }

  // For a stored snapshot, whose names and cells the app cuts, with or without a
  // mark: also without any page or box address of fewer than [_idLength] digits,
  // since it can't be told whether the AI may follow it.
  String _withoutHiddenOrCutAddresses(String s) => _withoutHiddenAddresses(s, cutToo: true);

  // For a text file's preview, which is cut at its end only.
  String _withoutHiddenOrCutEnd(String s) => _withoutCutEnd(_withoutHiddenAddresses(s));

  static String _withoutCutEnd(String s) {
    var end = s.length;
    while (true) {
      final from = end - _addressMaxLength;
      final address = _cutAddress.firstMatch(s.substring(from < 0 ? 0 : from, end))?[0];
      if (address == null) return s.substring(0, end);
      end -= address.length; // what is before it may be one too
    }
  }

  static bool _isHexDigit(int unit) => unit >= 0x30 && unit <= 0x39 || (unit | 0x20) >= 0x61 && (unit | 0x20) <= 0x66;

  static final RegExp _cutAddress = RegExp('noted:(?:page|box)/[0-9a-f]{1,${_idLength - 1}}\$', caseSensitive: false);

  // The addresses asked about so far: a sheet asks for each of its cells.
  final Map<String, bool> _hidden = {};

  static const int _idLength = 16;
  static const int _addressMaxLength = 'noted:page/'.length + _idLength;
  static final RegExp _address = RegExp('noted:(?:page|box)/[0-9a-f]{$_idLength}', caseSensitive: false);
  static final RegExp _addressAtEnd = RegExp('${_address.pattern}\$', caseSensitive: false);

  static final RegExp _notedScheme = RegExp('noted:', caseSensitive: false);
  static final RegExp _bareLink = RegExp(r'noted:[^\s)\]]+', caseSensitive: false);

  // What search matches in box [n], which is never more than a read shows: a
  // flow's snapshot, an image's description and a file's name alone, any other
  // box's text. A text file's name is searched as it is, not as escaped for
  // Markdown.
  String _searchText(CanvasNode n) {
    final type = boxType(n);
    if (type == 'flow') return _flowText(_decodeSafe(n as BoxRecord), ai: false);
    // Not [boxText]'s words and sizes, which a search would then match.
    if (type == 'image') {
      final data = _decodeSafe(n as BoxRecord);
      return '[image: ${data is Map ? _mediaName(_string(data['alt']).trim(), maxRunes: null, escape: false) : ''}]';
    }
    if (type == 'file') {
      final data = _decodeSafe(n as BoxRecord);
      final file = data is Map ? data['file'] : null;
      return '[file: ${file is Map ? _mediaName(_string(file['name']), escape: false) : ''}]';
    }
    if (n is BoxRecord && n.typeId == 'noted.textfile' && type == boxReadOnlyNames[n.typeId]) {
      return textFileAiText(
            _decodeSafe(n),
            escapeName: false,
            filter: _withoutHiddenAddresses,
            cutFilter: _withoutHiddenOrCutEnd,
          ) ??
          '[unsupported box]';
    }
    return boxText(n);
  }

  // What search says of box [n] when it holds every word of [q]. For the
  // read-only types: where in the box, an entry for each place.
  List<String> _matches(CanvasNode n, SearchQuery q) {
    final type = boxType(n);
    if (type == 'sheet') return _sheetMatches(n as BoxRecord, q);
    final text = _searchText(n);
    final ranges = q.rangesIn(text);
    if (ranges == null) return const [];
    final parts = switch (type) {
      'code' => codeLines(text),
      'text file' => textFileLines(text),
      'plan' || 'map' => snapshotLines(text),
      _ => null,
    };
    if (parts == null) return ['box ${n.id}: ${snippetOf(text, ranges).text}'];
    final places = placesIn(q, parts);
    // None: the words are around the text (a code block's language, a file's size).
    return places.shown.isEmpty ? ['box ${n.id} ($type): ${snippetOf(text, ranges).text}'] : _placeEntries(n.id, type, places);
  }

  // A sheet that is too large, or that the search has no room for, is searched
  // by its stored snapshot, without a place, and says so, match or not. So does
  // one whose data can't be read, of which nothing is searched.
  List<String> _sheetMatches(BoxRecord box, SearchQuery q) {
    final length = box.data?.length ?? 0;
    SheetSearchTexts? texts;
    if (!_isLongSheet(box) &&
        _sheetsSearched + length <= sheetSearchMaxLength &&
        _sheetCharacters + sheetSearchCharacters <= sheetSearchMaxCharacters) {
      _sheetsSearched += length;
      texts = sheetSearchPlaces(_decodeSafe(box), budget: _sheetWork, filter: _withoutHiddenAddresses);
      if (texts == null) return ['box ${box.id} (sheet): it can\'t be read, so nothing in it was searched'];
    }
    if (texts == null || texts.tooLarge) {
      // Cleaned, filtered and cut as a plan's snapshot is.
      final text = fencedText(snapshotAiText(box.snapshotText, filter: _withoutHiddenOrCutAddresses) ?? '') ?? '';
      final ranges = q.rangesIn(text);
      final tooLarge = texts != null || _isLongSheet(box);
      final none = text.trim().isEmpty;
      final why = tooLarge ? 'it is too large for this search' : 'this search had no room for it';
      return [
        if (ranges != null) 'box ${box.id} (sheet): ${snippetOf(text, ranges).text}',
        // The snapshot doesn't tell a file's values from calculated ones.
        'box ${box.id} (sheet): ${none ? 'nothing in it was searched' : 'the whole sheet was not searched, only its stored snapshot'}, $why'
            '${ranges == null ? '' : '; a value in it may be from an imported file and out of date'}',
      ];
    }
    final places = sheetPlaces(q, texts);
    _sheetCharacters += texts.characters;
    // Said without a match too: there may be one in what wasn't searched.
    return [
      if (places != null) ..._placeEntries(box.id, 'sheet', places),
      if (_notSearched(texts) case final what?) 'box ${box.id} (sheet): $what',
    ];
  }

  // What a search of a sheet left out, or null when it looked at all of it.
  static String? _notSearched(SheetSearchTexts texts) {
    final unfinished = texts.unfinished;
    final results = unfinished == 1 ? 'the result of 1 formula was' : 'the results of $unfinished formulas were';
    return switch (texts.stoppedAt) {
      null when unfinished == 0 => null,
      null => '$results not searched, they take too much work',
      final place when unfinished == 0 => 'nothing from $place on was searched, the cells hold too much text',
      final place =>
        'nothing from $place on was searched, the cells hold too much text; before it $results not searched, they take too much work',
    };
  }

  static List<String> _placeEntries(String id, String type, SearchPlaces places) => [
    for (final (:place, :snippet) in places.shown) 'box $id (${[type, ?place].join(', ')}): $snippet',
    if (places.more > 0) 'box $id ($type): and ${places.more} more',
  ];

  // Only reached for a box [boxType] named (supported or read-only).
  Object? _decodeSafe(BoxRecord box) {
    try {
      final raw = box.data;
      return raw == null ? null : decode(raw);
    } on Object {
      return null;
    }
  }

  // A Noted link (`noted:page/<id>`, `noted:box/<id>`) to a page AI can't see
  // keeps only its text, and so does one to a box on such a page (the box id
  // is resolved to its page; a box id on several pages needs all of them
  // readable) or on no page; any other `noted:` form too. Other addresses are
  // written as they are.
  String? _linkTarget(String href) {
    if (!href.trimLeft().toLowerCase().startsWith('noted:')) return href;
    final link = parseNotedLink(href);
    if (link == null) return null;
    switch (link.kind) {
      case NotedLinkKind.page:
        return _linkedPage(link.id) == null ? null : href;
      case NotedLinkKind.box:
        // A remote connection is not told that a hidden page has the id too.
        if (_permissions != null) return _boxesReadable(link.id) == 1 ? href : null;
        final pages = _boxPages[link.id];
        if (pages != null && pages.hidden > 0 && !_hiddenLinks.containsKey(link.id)) {
          _hiddenLinks[link.id] = [
            for (final p in library.pages)
              if (!_canRead(p) && p.page.node(link.id) is BoxRecord) p,
          ];
        }
        return pages != null && pages.hidden == 0 ? href : null;
    }
  }

  // The visible page [id] a link or a seal names; another one is noted.
  LibraryPage? _linkedPage(String id) {
    final p = library.page(id);
    if (p == null || _canRead(p)) return p;
    if (_permissions == null) _hiddenLinks[id] = [p];
    return null;
  }

  // By the id a link gave: the pages it needs that this caller can't read.
  final Map<String, List<LibraryPage>> _hiddenLinks = {};

  /// The pages that what was shown so far would link to if they were Open or
  /// granted: for each such link, all it needs. One that needs a Guarded or a
  /// locked page isn't here. Never for a remote connection.
  Iterable<List<LibraryPage>> get hiddenLinks =>
      _hiddenLinks.values.where((l) => l.every((p) => p.access == AiAccess.privileged && !p.locked));

  // ---------------------------------------------------------------------------
  // search

  /// Pages whose title or text holds every word of [query], as JSON with a
  /// snippet of each match, and where in the box it is for a code block, a text
  /// file, a sheet, a plan and a map. Only visible pages are looked at.
  ToolOutput search(String query) {
    final (parsed, refusal) = parseSearch(query);
    return parsed == null ? (text: refusal!, isError: true) : searchParsed(query, parsed);
  }

  /// [search] with [query] as [parseSearch] gave it.
  ToolOutput searchParsed(String query, SearchQuery parsed) =>
      (text: const JsonEncoder.withIndent('  ').convert({'query': query, 'results': searchResults(parsed)}), isError: false);

  static const String noSearchWords = 'Give one or more words to search for.';

  /// The most words and phrases one search takes (one given twice counts once, a
  /// word in quotes and without them too), and the most characters of its query:
  /// every box is looked through for each.
  static const int searchMaxTerms = 32;
  static const int searchMaxLength = 1000;

  /// The limits, as the tool's description and a refusal give them.
  static const String searchLimitText = 'A search takes at most $searchMaxTerms words and phrases, and 1,000 characters.';

  /// [query] parsed, or why it isn't searched for, which never repeats it. The
  /// one place a query is parsed: a caller does it before it asks for a grant or
  /// the library.
  static (SearchQuery? parsed, String? refusal) parseSearch(String query) {
    if (query.length > searchMaxLength) return (null, searchLimitText);
    final parsed = SearchQuery.parse(query);
    if ({for (final t in parsed.terms) t.text}.length > searchMaxTerms) return (null, searchLimitText);
    return parsed.isEmpty ? (null, noSearchWords) : (parsed, null);
  }

  /// The results of [search] for [q].
  List<Map<String, Object?>> searchResults(SearchQuery q) {
    final results = <Map<String, Object?>>[];
    for (final p in visible) {
      final matches = <String>[];
      if (q.rangesIn(p.title) != null) matches.add('title: ${p.title}');
      for (final n in readingOrder(p.page.nodes)) {
        // Neither the placeholder nor the ciphertext is searchable.
        if (n is BoxRecord && isEncrypted(n)) continue;
        matches.addAll(_matches(n, q));
      }
      if (matches.isNotEmpty) {
        results.add({'id': p.id, 'title': p.title, 'access': p.access.value, 'matches': matches});
      }
    }
    return results;
  }
}

/// [text] as plain text inside markdown: on one line, with every character
/// markdown or HTML gives a meaning escaped by a backslash, so it is never
/// read as markup.
String plainMarkdownText(String text) => text
    .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
    .replaceAllMapped(RegExp(r'[\\`*_{}\[\]()#+\-.!|<>~&]'), (m) => '\\${m[0]}');

/// [nodes] in reading order: top to bottom, then left to right. Nodes
/// without a position come last, in file order.
List<CanvasNode> readingOrder(List<CanvasNode> nodes) {
  final placed = [for (final n in nodes) if (n.bounds != null) n];
  final rest = [for (final n in nodes) if (n.bounds == null) n];
  placed.sort((a, b) {
    final y = a.bounds!.y.compareTo(b.bounds!.y);
    return y != 0 ? y : a.bounds!.x.compareTo(b.bounds!.x);
  });
  return [...placed, ...rest];
}

/// Whether box [box] is encrypted (binder passwords, a later phase): an
/// encrypted box type, or a header that says so. Its data is never read.
bool isEncrypted(BoxRecord box) =>
    box.typeId.contains('encrypt') || box.noted.containsKey('encrypted') || box.noted.containsKey('cipher');
