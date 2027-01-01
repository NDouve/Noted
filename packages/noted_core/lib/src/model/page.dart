// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../json/raw_json.dart';
import 'bounds.dart';
import 'box_layout.dart';
import 'box_picture.dart';
import 'box_seal.dart';

/// The page file format version this build reads and writes.
const int pageFormatVersion = 1;

/// How a page's canvas is drawn behind its boxes. Decoration only: it is a
/// page header field and never part of a box snapshot or the text snapshot.
enum PageBackground {
  plain,
  dots,
  graph,
  ruled;

  /// The background named [value]; null or an unknown name is [plain].
  static PageBackground parse(String? value) {
    for (final b in values) {
      if (b.name == value) return b;
    }
    return plain;
  }
}

/// Anything on a page: a Noted box, or a node Noted doesn't own.
sealed class CanvasNode {
  /// The node's id. A [ForeignNode] without a usable id gets a synthetic one
  /// that is never written to the file and is no other node's id on the page.
  String get id;

  /// Where the node sits on the page, or null if it has no usable geometry.
  Bounds? get bounds;

  /// The node as it will be written to the page file.
  RawJson toRaw();
}

/// A Noted box: a JSON Canvas node with a `noted` field.
///
/// The core reads only geometry and the `noted` header. The module's
/// `noted.data` and every field the core doesn't know are kept as raw text.
/// A record that hasn't been changed writes back its original text exactly.
final class BoxRecord extends CanvasNode {
  BoxRecord._({
    required this.fields,
    required this.noted,
    required this.id,
    required this.bounds,
    required this.typeId,
    required this.dataVersion,
    required this.rev,
    required this.baseRev,
    required this.snapshotText,
    this._source,
  });

  /// Creates a new box record. [at] is written only with a [device] (0052).
  /// [picture] is its picture snapshot as stored ([rawPicture]), or null for
  /// none.
  factory BoxRecord.create({
    required String id,
    required String typeId,
    required int dataVersion,
    required Bounds bounds,
    required RawJson data,
    required String snapshotText,
    required String rev,
    String? device,
    int? at,
    RawJson? picture,
  }) {
    final b = bounds.rounded();
    final noted = RawObject([
      ('type', RawJson.encode(typeId)),
      ('v', RawJson.encode(dataVersion)),
      ('rev', RawJson.encode(rev)),
      ('data', data),
      if (picture != null) ('picture', picture),
      if (device != null) ('device', RawJson.encode(device)),
      if (device != null && at != null) ('at', RawJson.encode(at)),
    ]);
    final fields = RawObject([
      ('id', RawJson.encode(id)),
      ('type', const RawJson.trusted('"text"')),
      ..._geometryEntries(b),
      ('text', RawJson.encode(snapshotText)),
      ('noted', noted.toRaw()),
    ]);
    return BoxRecord._(
      fields: fields,
      noted: noted,
      id: id,
      bounds: b,
      typeId: typeId,
      dataVersion: dataVersion,
      rev: rev,
      baseRev: null,
      snapshotText: snapshotText,
    );
  }

  /// Reads a box from a node object, or returns null if the node isn't a
  /// well-formed Noted box.
  static BoxRecord? tryRead(RawObject fields, RawJson source) {
    final id = fields.string('id');
    final x = fields.number('x');
    final y = fields.number('y');
    final w = fields.number('width');
    final h = fields.number('height');
    final notedRaw = fields['noted'];
    if (id == null || x == null || y == null || w == null || h == null) {
      return null;
    }
    if (notedRaw == null || !notedRaw.isObject) return null;
    final noted = RawObject.parse(notedRaw.text);
    final typeId = noted.string('type');
    final v = noted.integer('v');
    if (typeId == null || v == null) return null;
    return BoxRecord._(
      fields: fields,
      noted: noted,
      id: id,
      bounds: Bounds(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()),
      typeId: typeId,
      dataVersion: v,
      rev: noted.string('rev'),
      baseRev: noted.string('baseRev'),
      snapshotText: fields.string('text') ?? '',
      source: source,
    );
  }

  /// Every field of the node, in file order.
  final RawObject fields;

  /// The `noted` header, in file order.
  final RawObject noted;

  final RawJson? _source;

  @override
  final String id;

  @override
  final Bounds bounds;

  /// The box type, for example `noted.note`.
  final String typeId;

  /// The version of the module's data schema this box was saved with.
  final int dataVersion;

  /// This box's content revision (0020).
  final String? rev;

  /// The revision this box's content was edited from (0020).
  final String? baseRev;

  /// [baseRev] as a proof of ancestry: null when it is the box's own [rev]
  /// (a box can't be its own ancestor, so it says nothing about another
  /// version with that revision).
  String? get ancestorRev => baseRev == rev ? null : baseRev;

  /// The read-only text snapshot (0035), stored in the node's `text` field so
  /// the file stays readable in other JSON Canvas apps.
  final String snapshotText;

  /// The module's data, exactly as stored. Null if the field is absent.
  RawJson? get data => noted['data'];

  /// The box's `noted.picture` exactly as stored, or null if absent.
  RawJson? get rawPicture => noted['picture'];

  /// The picture snapshot (0035): a PNG as base64, shown where the box can't
  /// run, or null if absent, not a string or too long to be one. Not checked
  /// further: `decodeBoxPicture` of [rawPicture] gives the bytes.
  String? get picture => boxPictureText(rawPicture);

  /// The computer that last wrote this box's content (`noted.device`), or
  /// null if unknown.
  String? get device => noted.string('device');

  /// When this box's content was last written (`noted.at`, ms since the
  /// epoch), or null if unknown.
  int? get editedAt => noted.integer('at');

  /// The user set this box's height. A box whose type grows with its content
  /// stops growing and scrolls internally instead. Stored as
  /// `"fixedHeight": true` in the `noted` header; absent means false.
  bool get fixedHeight => noted['fixedHeight']?.text == 'true';

  /// Returns a copy with [fixedHeight] set to [value].
  BoxRecord withFixedHeight(bool value) {
    if (value == fixedHeight) return this;
    return _withNoted(
      value
          ? noted.set('fixedHeight', const RawJson.trusted('true'))
          : noted.remove('fixedHeight'),
    );
  }

  /// The other versions of this box recorded by merges (0020), in the order
  /// they were recorded. Empty if the box isn't conflicted.
  List<BoxConflict> get conflicts {
    final raw = noted['conflicts'];
    if (raw == null || !raw.isArray) return const [];
    try {
      return [
        for (final item in JsonSpanReader.readArray(raw.text))
          ?BoxConflict.tryRead(item),
      ];
    } on FormatException {
      return const [];
    }
  }

  /// Whether an entry of the `conflicts` field, or of a recorded version's own
  /// `conflicts` at any depth, can't be read because a field is there twice
  /// ([BoxConflict.repeatsField]), or because it is nested deeper than
  /// [recordedVersionLevels]. A merge records the other version whole, so an entry that
  /// version carried is then one level deeper.
  bool get hasRepeatingConflict => BoxConflict._anyRepeats(noted['conflicts'], 1);

  /// The records of [conflicts] and, at any depth, those a recorded version
  /// holds itself, each before the ones inside it. An entry that can't be read
  /// is left out ([conflictsAllReadable]), and so is one deeper than
  /// [recordedVersionLevels] ([hasRepeatingConflict] then holds). Box data is
  /// never looked into.
  Iterable<BoxConflict> get conflictsAtEveryDepth => _recordedVersions(noted['conflicts']).records;

  /// Whether the box carries any recorded `conflicts` field, readable or not
  /// (a newer format's entry too). Such a box is never removed automatically.
  bool get hasRecordedConflicts => noted.containsKey('conflicts');

  /// Whether a merge left another version of this box unresolved.
  bool get isConflicted => noted.containsKey('conflicts') && conflicts.isNotEmpty;

  /// Returns a copy with [conflict] added to [conflicts]. Every other field
  /// is kept as written.
  BoxRecord withConflict(BoxConflict conflict) =>
      withConflicts([...conflicts, conflict]);

  /// Returns a copy whose [conflicts] are [value]; empty removes the field.
  BoxRecord withConflicts(List<BoxConflict> value) {
    if (value.isEmpty) return withoutConflicts();
    final text = '[${value.map((c) => c.raw.text).join(',')}]';
    if (noted['conflicts']?.text == text) return this;
    return _withNoted(noted.set('conflicts', RawJson.trusted(text)));
  }

  /// Returns a copy without [conflicts].
  BoxRecord withoutConflicts() =>
      noted.containsKey('conflicts') ? _withNoted(noted.remove('conflicts')) : this;

  /// The marker a merge left on a box that arrived from another device and
  /// landed on top of another box, or null (`"landed"` in the `noted` header).
  BoxLanded? get landed {
    final raw = noted['landed'];
    return raw == null ? null : BoxLanded.tryRead(raw);
  }

  /// Returns a copy marked as landed on top of another box.
  BoxRecord withLanded(BoxLanded value) {
    if (noted['landed']?.text == value.raw.text) return this;
    return _withNoted(noted.set('landed', value.raw));
  }

  /// Returns a copy without the `landed` marker. Only that field is removed;
  /// every other byte of the box is kept.
  BoxRecord withoutLanded() =>
      noted.containsKey('landed') ? _withNoted(noted.remove('landed')) : this;

  /// The box's `noted.layout` exactly as stored, or null if absent.
  RawJson? get rawLayout => noted['layout'];

  /// The box's layout when it is well-formed, else null. A box without a
  /// well-formed layout is held: the managed layout never moves it. A malformed
  /// value reads as held and is kept as written.
  BoxLayout? get layout => BoxLayout.tryRead(noted['layout']);

  /// Returns a copy whose stored `layout` is [value] (null removes the key).
  /// Neither the revision nor any other field changes: for merges, which take
  /// a side's layout as it is. A user's or the steward's layout change goes
  /// through [withLayoutChange].
  BoxRecord withRawLayout(RawJson? value) {
    if (noted['layout']?.text == value?.text) return this;
    return _withNoted(
      value == null ? noted.remove('layout') : noted.set('layout', value),
    );
  }

  /// Returns a copy whose `layout` is [value] (null removes it) under a new
  /// revision [newRev], with the old one as `baseRev`: every layout change a
  /// build makes mints a revision, so an older build that has the page open
  /// takes the whole record instead of reverting it. Content is unchanged.
  ///
  /// A sealed box keeps its revision: the seal certifies it, and the layout is
  /// geometry, which a seal allows to change.
  BoxRecord withLayoutChange(RawJson? value, {required String newRev}) =>
      isSealed ? withRawLayout(value) : withLayoutRestored(value, rev: newRev, baseRev: rev);

  /// Returns a copy with [layout] as stored (null: none), [rev] and [baseRev]
  /// put as given. Content is unchanged. For undo, which puts back what a
  /// layout step recorded, and the one place [withLayoutChange] builds from.
  BoxRecord withLayoutRestored(
    RawJson? layout, {
    required String? rev,
    required String? baseRev,
  }) {
    var n = layout == null ? noted.remove('layout') : noted.set('layout', layout);
    n = rev == null ? n.remove('rev') : n.set('rev', RawJson.encode(rev));
    n = baseRev == null ? n.remove('baseRev') : n.set('baseRev', RawJson.encode(baseRev));
    return BoxRecord._(
      fields: fields.set('noted', n.toRaw()),
      noted: n,
      id: id,
      bounds: bounds,
      typeId: typeId,
      dataVersion: dataVersion,
      rev: rev,
      baseRev: baseRev,
      snapshotText: snapshotText,
    );
  }

  /// The stored `label` value exactly as written, or null if absent.
  RawJson? get rawLabel => noted['label'];

  /// The box label (file-format 4.1), or null for none or a value this build
  /// doesn't know, which is kept as written until the user picks one.
  BoxLabel? get label => BoxLabel.parse(noted.string('label'));

  /// Returns a copy labelled [value] (null removes the key). Choosing what the
  /// box already stores keeps it unchanged. Throws a [SealedBoxError] when the
  /// box is sealed and its label would change (none on a sealed box whose
  /// stored value this build doesn't know is no change).
  BoxRecord withLabel(BoxLabel? value) {
    final raw = rawLabel;
    if (value == null ? raw == null : raw?.text == '"${value.name}"') return this;
    if (isSealed && label == value) return this;
    return withRawLabel(value == null ? null : RawJson.encode(value.name));
  }

  /// Returns a copy whose stored `label` is [raw] (null removes the key), for
  /// undo, which restores whatever was stored. Throws a [SealedBoxError] when
  /// the box is sealed and the stored value would change.
  BoxRecord withRawLabel(RawJson? raw) {
    if (rawLabel?.text == raw?.text) return this;
    if (isSealed) throw SealedBoxError(id);
    return _withNoted(raw == null ? noted.remove('label') : noted.set('label', raw));
  }

  /// The box's seal as stored, or null when it has none or it isn't a
  /// readable object. Whether the box is sealed is [isSealed].
  BoxSeal? get seal {
    final raw = noted['seal'];
    return raw == null ? null : BoxSeal.tryRead(raw);
  }

  /// Whether this record is sealed: it has a `seal` and the seal's `box` is
  /// absent, unreadable or this record's id (fail closed). A record whose
  /// seal names another id is an unsealed copy: the seal no longer certifies
  /// it. No writer may change a sealed record other than its geometry and
  /// merge bookkeeping.
  bool get isSealed {
    final raw = noted['seal'];
    if (raw == null) return false;
    final s = BoxSeal.tryRead(raw);
    if (s == null || !s.hasBox) return true;
    final box = s.box;
    return box == null || box == id;
  }

  /// Whether this sealed record's content was written after sealing (an
  /// older build's edit): its `rev` isn't the seal's. Still sealed.
  bool get changedAfterSealing => isSealed && seal?.rev != rev;

  /// Whether this record is the certified sealed record: sealed, and its
  /// `rev` is the one sealed.
  bool get isCertifiedSeal => isSealed && seal?.rev != null && seal!.rev == rev;

  /// Returns a copy sealed with [value]. Applied last when a sealed box is
  /// created (task 8): after it, no core content or label write accepts the
  /// record. [value]'s `box` is filled in with this record's id when absent;
  /// any other id is an [ArgumentError]. Throws a [SealedBoxError] on a
  /// record that is already sealed with another seal.
  BoxRecord withSeal(BoxSeal value) {
    final box = value.box;
    if (value.hasBox && box != id) throw ArgumentError.value(box, 'seal.box', 'is not this record\'s id');
    final s = value.hasBox ? value : value.withBox(id);
    if (noted['seal']?.text == s.raw.text) return this;
    if (isSealed) throw SealedBoxError(id);
    return _withNoted(noted.set('seal', s.raw));
  }

  /// Returns a copy carrying [sealed]'s stored `seal` byte for byte (a merge
  /// keeps the seal if either side has it). Returns this record when [sealed]
  /// has none. Throws a [SealedBoxError] when this record is already sealed
  /// with another seal.
  BoxRecord withSealOf(BoxRecord sealed) {
    final raw = sealed.noted['seal'];
    if (raw == null || noted['seal']?.text == raw.text) return this;
    if (isSealed) throw SealedBoxError(id);
    return _withNoted(noted.set('seal', raw));
  }

  /// A copy of [box] under [newId] without its seal, in one step: Place both
  /// and templates make every copy this way. The label and every other byte
  /// are kept. Nothing turns a sealed record into an unsealed one with the
  /// same id.
  factory BoxRecord.unsealedCopy(BoxRecord box, {required String newId}) {
    if (newId == box.id) throw ArgumentError.value(newId, 'newId', 'is the box\'s own id');
    final b = box.noted.containsKey('seal') ? box._withNoted(box.noted.remove('seal')) : box;
    return b.withId(newId);
  }

  /// Returns a copy with another id; nothing else changes.
  BoxRecord withId(String value) {
    if (value == id) return this;
    return BoxRecord._(
      fields: fields.set('id', RawJson.encode(value)),
      noted: noted,
      id: value,
      bounds: bounds,
      typeId: typeId,
      dataVersion: dataVersion,
      rev: rev,
      baseRev: baseRev,
      snapshotText: snapshotText,
    );
  }

  BoxRecord _withNoted(RawObject n) => BoxRecord._(
    fields: fields.set('noted', n.toRaw()),
    noted: n,
    id: id,
    bounds: bounds,
    typeId: typeId,
    dataVersion: dataVersion,
    rev: rev,
    baseRev: baseRev,
    snapshotText: snapshotText,
  );

  /// Returns a copy moved or resized to [next]. Content and revision are
  /// unchanged: geometry is resolved last-write-wins (0020).
  BoxRecord withBounds(Bounds next) {
    final b = next.rounded();
    if (b == bounds) return this;
    var f = fields;
    for (final (k, v) in _geometryEntries(b)) {
      f = f.set(k, v);
    }
    return BoxRecord._(
      fields: f,
      noted: noted,
      id: id,
      bounds: b,
      typeId: typeId,
      dataVersion: dataVersion,
      rev: rev,
      baseRev: baseRev,
      snapshotText: snapshotText,
    );
  }

  /// Returns a copy with new module data and snapshot. The current revision
  /// becomes the base revision and [newRev] the current one.
  ///
  /// [device] and [at] stamp who wrote the content and when; a stamp left
  /// null is removed, so the header never describes older content. Without a
  /// [device] neither is written (0052). The picture snapshot is removed too
  /// when [picture] (as stored, [rawPicture]) is null.
  ///
  /// Throws a [SealedBoxError] on a sealed record ([isSealed]).
  BoxRecord withContent({
    required RawJson data,
    required int dataVersion,
    required String snapshotText,
    required String newRev,
    String? device,
    int? at,
    RawJson? picture,
  }) {
    if (isSealed) throw SealedBoxError(id);
    var n = noted
        .set('v', RawJson.encode(dataVersion))
        .set('rev', RawJson.encode(newRev))
        .set('data', data);
    n = picture == null ? n.remove('picture') : n.set('picture', picture);
    n = device == null ? n.remove('device') : n.set('device', RawJson.encode(device));
    n = device == null || at == null ? n.remove('at') : n.set('at', RawJson.encode(at));
    n = rev == null ? n.remove('baseRev') : n.set('baseRev', RawJson.encode(rev));
    final f = fields
        .set('text', RawJson.encode(snapshotText))
        .set('noted', n.toRaw());
    return BoxRecord._(
      fields: f,
      noted: n,
      id: id,
      bounds: bounds,
      typeId: typeId,
      dataVersion: dataVersion,
      rev: newRev,
      baseRev: rev,
      snapshotText: snapshotText,
    );
  }

  @override
  RawJson toRaw() => _source ?? fields.toRaw();

  static List<(String, RawJson)> _geometryEntries(Bounds b) => [
    ('x', RawJson.encode(b.x.toInt())),
    ('y', RawJson.encode(b.y.toInt())),
    ('width', RawJson.encode(b.width.toInt())),
    ('height', RawJson.encode(b.height.toInt())),
  ];
}

/// Another version of a box that a merge couldn't combine (0020), recorded in
/// the box's `noted` header as `"conflicts":[...]`:
///
/// - `{"node":<the other version's whole node>,"at":<ms since epoch>}`, plus
///   `"device":"<computer name>"` when the other version's box says which
///   computer wrote it
/// - `{"deleted":true,"at":<ms>}` when the other side deleted the box while
///   this one edited it.
///
/// The node is kept as raw text, so a device that can't run the box carries
/// it through untouched.
final class BoxConflict {
  const BoxConflict._(this.raw, this.node, this.deleted, this.at, this.device);

  /// The other version of the box, saved at [at] (ms since the epoch) on the
  /// computer called [device], if known.
  factory BoxConflict.other({required RawJson node, required int at, String? device}) =>
      BoxConflict._(
        RawJson.trusted(
          '{"node":${node.text},"at":$at'
          '${device == null ? '' : ',"device":${RawJson.encode(device).text}'}}',
        ),
        node,
        false,
        at,
        device,
      );

  /// The other side deleted the box.
  factory BoxConflict.deleted({required int at}) =>
      BoxConflict._(RawJson.trusted('{"deleted":true,"at":$at}'), null, true, at, null);

  /// Reads one entry of a `conflicts` array, or returns null if malformed or
  /// ambiguous: a field of the entry, or a structural one of its recorded node
  /// ([repeatsStructuralField]), is there twice. Such an entry is kept as
  /// written, like one of a newer format, and never becomes a page node.
  static BoxConflict? tryRead(RawJson raw) {
    if (!raw.isObject) return null;
    try {
      final o = RawObject.parse(raw.text);
      if (_entryRepeats(o)) return null;
      final node = o['node'];
      final deleted = o['deleted']?.text == 'true';
      if (node == null && !deleted) return null;
      return BoxConflict._(raw, node, deleted, o.integer('at') ?? 0, o.string('device'));
    } on FormatException {
      return null;
    }
  }

  /// Whether [tryRead] refuses the entry [raw] because a field is there twice,
  /// not because it is malformed or of a newer format.
  static bool repeatsField(RawJson raw) {
    if (!raw.isObject) return false;
    try {
      return _entryRepeats(RawObject.parse(raw.text));
    } on FormatException {
      return false;
    }
  }

  /// Whether [repeatsField] holds for an entry of [conflicts] or, at any
  /// depth, of the `conflicts` of a node recorded there, or one is deeper than
  /// [recordedVersionLevels]. Box data is never looked into.
  static bool _anyRepeats(RawJson? conflicts, int level) {
    if (conflicts == null || !conflicts.isArray) return false;
    try {
      final entries = JsonSpanReader.readArray(conflicts.text);
      if (level > recordedVersionLevels) return entries.isNotEmpty;
      return entries.any((e) => repeatsField(e) || _anyRepeats(_inside(_member(e, 'node')), level + 1));
    } on FormatException catch (e) {
      return e.message == JsonSpanReader.tooDeep;
    }
  }

  /// The `conflicts` the recorded [node] holds itself, whatever kind of node
  /// it is.
  static RawJson? _inside(RawJson? node) => _member(_member(node, 'noted'), 'conflicts');

  /// The records the version recorded here holds itself, in stored order.
  /// Only complete when [conflictsAllReadable] holds for the box.
  List<BoxConflict> get inner {
    final raw = _inside(node);
    if (raw == null || !raw.isArray) return const [];
    return [
      for (final e in JsonSpanReader.readArray(raw.text)) ?BoxConflict.tryRead(e),
    ];
  }

  static RawJson? _member(RawJson? o, String name) =>
      o != null && o.isObject ? RawObject.parse(o.text)[name] : null;

  static bool _entryRepeats(RawObject entry) {
    if (_repeats(entry, _entryNames)) return true;
    final node = entry['node'];
    return node != null && node.isObject && repeatsStructuralField(RawObject.parse(node.text), null);
  }

  /// The entry exactly as stored.
  final RawJson raw;

  /// The other version's node; null if [deleted].
  final RawJson? node;

  /// The other side deleted the box.
  final bool deleted;

  /// When the other version was saved, in ms since the epoch.
  final int at;

  /// The computer that wrote the other version, if it said so.
  final String? device;

  @override
  bool operator ==(Object other) => other is BoxConflict && other.raw == raw;

  @override
  int get hashCode => raw.hashCode;
}

/// Where and when a box arrived from another device during a merge and
/// landed on top of another box, recorded in the box's `noted` header as
/// `"landed":{"at":<ms since epoch>,"device":"<computer name>"}` (`device`
/// only when the arriving version says which computer wrote it). The box
/// keeps the marker until the user places it.
final class BoxLanded {
  const BoxLanded._(this.raw, this.at, this.device);

  factory BoxLanded({required int at, String? device}) => BoxLanded._(
    RawJson.trusted(
      '{"at":$at${device == null ? '' : ',"device":${RawJson.encode(device).text}'}}',
    ),
    at,
    device,
  );

  /// Reads a `landed` value, or returns null if malformed.
  static BoxLanded? tryRead(RawJson raw) {
    if (!raw.isObject) return null;
    try {
      final o = RawObject.parse(raw.text);
      return BoxLanded._(raw, o.integer('at') ?? 0, o.string('device'));
    } on FormatException {
      return null;
    }
  }

  /// The marker exactly as stored.
  final RawJson raw;

  /// When the box arrived, in ms since the epoch.
  final int at;

  /// The computer that wrote the arriving version, if known.
  final String? device;

  @override
  bool operator ==(Object other) => other is BoxLanded && other.raw == raw;

  @override
  int get hashCode => raw.hashCode;
}

/// Whether any box on [page] has an unresolved issue: a conflict (0020) or a
/// `landed` marker. This is what the page list's mark shows.
bool hasConflicts(NotedPage page) =>
    page.nodes.any((n) => n is BoxRecord && (n.isConflicted || n.landed != null));

/// Whether [entry] of a box's `conflicts` reads on this build as exactly one
/// thing the dialog shows: a plain deletion, or another version as a node
/// object. Any other entry is unreadable and is only ever kept as written.
bool conflictEntryReadable(RawJson entry) {
  final c = BoxConflict.tryRead(entry);
  if (c == null) return false;
  final node = c.node;
  return c.deleted ? node == null : node != null && node.isObject;
}

/// How many levels of versions recorded inside one another are read. A box with
/// a deeper one counts as holding a version that can't be read.
const int recordedVersionLevels = 64;

// The one walk over the versions recorded in [conflicts], a box's field, and
// inside them: the records in stored order, each before those inside it, and
// whether every entry reads ([conflictEntryReadable]) within
// [recordedVersionLevels].
({List<BoxConflict> records, bool readable}) _recordedVersions(RawJson? conflicts) {
  final records = <BoxConflict>[];
  var readable = true;
  void walk(RawJson? raw, int level) {
    if (raw == null) return;
    if (!raw.isArray) {
      readable = false;
      return;
    }
    try {
      final entries = JsonSpanReader.readArray(raw.text);
      if (level > recordedVersionLevels) {
        if (entries.isNotEmpty) readable = false;
        return;
      }
      for (final e in entries) {
        if (!conflictEntryReadable(e)) readable = false;
        final c = BoxConflict.tryRead(e);
        if (c == null) continue;
        records.add(c);
        walk(BoxConflict._inside(c.node), level + 1);
      }
    } on FormatException {
      readable = false;
    }
  }

  walk(conflicts, 1);
  return (records: records, readable: readable);
}

/// Whether every entry of [box]'s recorded `conflicts`, and of those a recorded
/// version holds itself, at any depth to [recordedVersionLevels], reads on this
/// build as exactly one thing the dialog shows (true when none is recorded): a
/// plain deletion, or another version as a node object. Settling rewrites the array
/// from the entries read, so while one doesn't read, or is ambiguous (a
/// deletion that also carries a node), no choice settles anything: it would
/// be dropped unseen (invariant 2, storage R-2).
bool conflictsAllReadable(BoxRecord box) => _recordedVersions(box.noted['conflicts']).readable;

/// Whether the conflicts recorded on [box] keep an AI and the steward from
/// writing it: it is conflicted, or a recorded version can't be read here (a
/// newer format's, a damaged one, or one with a field twice), so whether it
/// is conflicted can't be told. For the app and the server; a box module has
/// no use for it.
bool blocksAiWrite(BoxRecord box) =>
    box.isConflicted || !conflictsAllReadable(box);

/// Whether [box] refuses writes only because a recorded version can't be read
/// here: there is no conflict the user could settle.
bool holdsUnreadableVersion(BoxRecord box) => !box.isConflicted && blocksAiWrite(box);

/// The answer to a write to a box that [holdsUnreadableVersion].
const String unreadableVersionText =
    "The box holds another version that can't be read here, so it cannot be written to. Nothing was changed.";

/// The words of a `conflict` refusal of [box], or null for the usual ones.
String? aiConflictText(BoxRecord box) => holdsUnreadableVersion(box) ? unreadableVersionText : null;

/// Whether [page] can't take the archive copy of a rollover: it shows an
/// unresolved issue ([hasConflicts]), or a box on it [blocksAiWrite].
bool blocksArchiveCopy(NotedPage page) =>
    hasConflicts(page) || page.nodes.any((n) => n is BoxRecord && blocksAiWrite(n));

/// Why [page] can't take the archive copy, or null ([blocksArchiveCopy]).
String? archiveCopyRefusal(NotedPage page) => !blocksArchiveCopy(page)
    ? null
    : hasConflicts(page)
    ? 'The archive page has a conflict to settle first.'
    : "The archive page holds another version that can't be read here, so the box can't be rolled over.";

/// Why [box] refuses a write, or null: [sealedBoxText] when it is sealed.
/// Evaluate it on the record as read from the bytes being replaced.
String? sealRefusal(BoxRecord box) => box.isSealed ? sealedBoxText : null;

/// The settings of [box] that may grant anything: [settings] as given, or
/// null when [box] is sealed. A code, owner or steward level in a sealed
/// box's settings is inert: no read, no write, no approval and no steward
/// level beyond Read. Every code and level lookup, in the app and in the MCP
/// server, reads settings through this.
Object? grantingSettings(BoxRecord box, Object? settings) => box.isSealed ? null : settings;

// The names Noted reads of a node, of its `noted` object and of a recorded
// conflict, by bit.
const _nodeNames = {
  'id': 1, 'type': 1 << 1, 'x': 1 << 2, 'y': 1 << 3, 'width': 1 << 4, 'height': 1 << 5, 'text': 1 << 6, //
  'noted': 1 << 7, 'color': 1 << 8,
};
const _notedNames = {
  'type': 1, 'v': 1 << 1, 'rev': 1 << 2, 'baseRev': 1 << 3, 'data': 1 << 4, 'device': 1 << 5, 'at': 1 << 6, //
  'fixedHeight': 1 << 7, 'conflicts': 1 << 8, 'landed': 1 << 9, 'layout': 1 << 10, 'label': 1 << 11, //
  'seal': 1 << 12, 'encrypted': 1 << 13, 'cipher': 1 << 14, 'picture': 1 << 15,
};
const _entryNames = {'node': 1, 'deleted': 1 << 1, 'at': 1 << 2, 'device': 1 << 3};

bool _repeats(RawObject o, Map<String, int> names) {
  var seen = 0;
  for (final (k, _) in o.entries) {
    final bit = names[k];
    if (bit == null) continue;
    if (seen & bit != 0) return true;
    seen |= bit;
  }
  return false;
}

/// Whether a field Noted reads is twice in the node [fields] or in its `noted`
/// object ([noted] when it was read already), whatever kind of node it is.
/// Names Noted gives no meaning may repeat; the module's `data` is not looked
/// into.
bool repeatsStructuralField(RawObject fields, RawObject? noted) {
  if (_repeats(fields, _nodeNames)) return true;
  final raw = noted == null ? fields['noted'] : null;
  final own = noted ?? (raw != null && raw.isObject ? RawObject.parse(raw.text) : null);
  return own != null && _repeats(own, _notedNames);
}

/// Reads one node of a page: a [BoxRecord] if it is a well-formed Noted box,
/// otherwise a [ForeignNode].
CanvasNode readNode(RawJson raw, {required String fallbackId}) {
  BoxRecord? box;
  if (raw.isObject) {
    try {
      box = BoxRecord.tryRead(RawObject.parse(raw.text), raw);
    } on FormatException {
      box = null;
    }
  }
  return box ?? ForeignNode.read(raw, fallbackId: fallbackId);
}

/// A node Noted doesn't own (no `noted` field, or a malformed one).
///
/// It is shown read-only and written back exactly as it was read.
final class ForeignNode extends CanvasNode {
  ForeignNode._(this.raw, this.id, this._storedId, this.bounds, this.text, this.nodeType);

  factory ForeignNode.read(RawJson raw, {required String fallbackId}) {
    if (!raw.isObject) {
      return ForeignNode._(raw, fallbackId, null, null, null, null);
    }
    final f = RawObject.parse(raw.text);
    final x = f.number('x');
    final y = f.number('y');
    final w = f.number('width');
    final h = f.number('height');
    final bounds = (x == null || y == null || w == null || h == null)
        ? null
        : Bounds(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble());
    final storedId = f.string('id');
    return ForeignNode._(
      raw,
      storedId ?? fallbackId,
      storedId,
      bounds,
      f.string('text'),
      f.string('type'),
    );
  }

  /// The node exactly as read.
  final RawJson raw;

  @override
  final String id;

  // The id in the node's own `id` field, or null. [id] is made up when it isn't
  // this one.
  final String? _storedId;

  @override
  final Bounds? bounds;

  /// The node's `text` field, if any, for display.
  final String? text;

  /// The JSON Canvas node type, for example `text` or `file`.
  final String? nodeType;

  ForeignNode _withId(String newId) =>
      ForeignNode._(raw, newId, _storedId, bounds, text, nodeType);

  /// Returns a copy with another id, written into the node's `id` field.
  /// Null if the node isn't a JSON object.
  ForeignNode? copyWithId(String newId) {
    if (!raw.isObject) return null;
    final o = RawObject.parse(raw.text).set('id', RawJson.encode(newId));
    return ForeignNode.read(o.toRaw(), fallbackId: newId);
  }

  @override
  RawJson toRaw() => raw;
}

/// The page header: the top-level `noted` object.
final class PageMeta {
  PageMeta._(
    this.fields, {
    required this.id,
    required this.parentId,
    required this.title,
    required this.order,
    required this.format,
  });

  factory PageMeta.create({
    required String id,
    String? parentId,
    required String title,
    required int order,
  }) {
    final fields = RawObject([
      ('format', RawJson.encode(pageFormatVersion)),
      ('pageId', RawJson.encode(id)),
      ('parentId', RawJson.encode(parentId)),
      ('title', RawJson.encode(title)),
      ('order', RawJson.encode(order)),
    ]);
    return PageMeta._(
      fields,
      id: id,
      parentId: parentId,
      title: title,
      order: order,
      format: pageFormatVersion,
    );
  }

  /// Reads a page header, or returns null if it is malformed.
  static PageMeta? tryRead(RawObject fields) {
    final id = fields.string('pageId');
    final format = fields.integer('format');
    if (id == null || format == null) return null;
    return PageMeta._(
      fields,
      id: id,
      parentId: fields.string('parentId'),
      title: fields.string('title') ?? '',
      order: fields.integer('order') ?? 0,
      format: format,
    );
  }

  final RawObject fields;
  final String id;

  /// The parent page's id; null for a top-level page (0027).
  final String? parentId;
  final String title;

  /// Position among siblings, ascending.
  final int order;
  final int format;

  PageMeta withTitle(String value) => _with('title', RawJson.encode(value));
  PageMeta withOrder(int value) => _with('order', RawJson.encode(value));

  /// Returns a copy under [value] (null: top level). Only the `parentId`
  /// header value changes; every other field is kept as written.
  PageMeta withParent(String? value) => _with('parentId', RawJson.encode(value));

  /// Returns a copy with page id [value]. Only the `pageId` header value
  /// changes; every other field is kept as written. For copies of a page.
  PageMeta withId(String value) => _with('pageId', RawJson.encode(value));

  /// Returns a copy with a new parent and position among siblings.
  PageMeta withPlacement({required String? parentId, required int order}) =>
      withParent(parentId).withOrder(order);

  /// The page background (`"background"` in the header). A missing value, a
  /// value that isn't a string and a value this build doesn't know all read
  /// as [PageBackground.plain]; the stored value is left as written until the
  /// user picks a background ([withBackground]).
  PageBackground get background =>
      PageBackground.parse(fields.string('background'));

  /// The stored `background` value exactly as written, or null if absent.
  RawJson? get rawBackground => fields['background'];

  /// Returns a copy with [value] chosen. Plain removes the key (so a plain
  /// page's header is the same as before backgrounds existed); the others
  /// write `"dots"`, `"graph"` or `"ruled"`. Choosing what the page already
  /// shows with the same stored text keeps it unchanged. Every other header
  /// field is kept as written.
  PageMeta withBackground(PageBackground value) {
    final raw = rawBackground;
    if (value == PageBackground.plain) {
      if (raw == null || raw.text == '"plain"') return this;
      return withRawBackground(null);
    }
    if (raw != null && raw.text == '"${value.name}"') return this;
    return withRawBackground(RawJson.encode(value.name));
  }

  /// Returns a copy whose stored `background` is [raw] (null removes the
  /// key). For undo, which restores whatever was stored, unknown values
  /// included.
  PageMeta withRawBackground(RawJson? raw) => PageMeta.tryRead(
    raw == null ? fields.remove('background') : fields.set('background', raw),
  )!;

  /// Whether the page uses the managed layout (`"layout": "managed"` in the
  /// header). Absent or any other value is freeform.
  bool get isManaged => fields.string('layout') == managedLayoutValue;

  /// The stored `layout` header value exactly as written, or null if absent.
  RawJson? get rawLayoutMode => fields['layout'];

  /// Returns a copy with the managed layout on or off. Off removes the key.
  PageMeta withManaged(bool value) {
    if (value) {
      return isManaged ? this : withRawLayoutMode(RawJson.encode(managedLayoutValue));
    }
    return rawLayoutMode == null ? this : withRawLayoutMode(null);
  }

  /// Returns a copy whose stored `layout` is [raw] (null removes the key). For
  /// undo, which restores whatever was stored, unknown values included.
  PageMeta withRawLayoutMode(RawJson? raw) => PageMeta.tryRead(
    raw == null ? fields.remove('layout') : fields.set('layout', raw),
  )!;

  PageMeta _with(String key, RawJson value) => PageMeta.tryRead(fields.set(key, value))!;
}

/// One page: its header, its nodes in z-order (first is bottom-most, as in
/// JSON Canvas) and any other top-level fields, kept verbatim.
final class NotedPage {
  NotedPage._(this.top, this.meta, List<CanvasNode> nodes)
    : nodes = List.unmodifiable(nodes);

  /// Creates an empty page.
  factory NotedPage.create(PageMeta meta) => NotedPage._(
    const RawObject([
      ('nodes', RawJson.trusted('[]')),
      ('edges', RawJson.trusted('[]')),
      ('noted', RawJson.trusted('{}')),
    ]),
    meta,
    const [],
  );

  /// Builds a page from parsed parts. Used by the page format reader.
  ///
  /// Nodes with duplicate ids are kept, but as [ForeignNode]s with synthetic
  /// ids so the canvas never confuses two nodes. A synthetic id is never one a
  /// node of [nodes] has or stores: a node with an id of its own keeps it, and
  /// the one whose id was made up gets another.
  factory NotedPage.fromParts(RawObject top, PageMeta meta, List<CanvasNode> nodes) =>
      NotedPage._(top, meta, _withDistinctIds(nodes));

  static List<CanvasNode> _withDistinctIds(List<CanvasNode> nodes) {
    String? stored(CanvasNode n) => n is ForeignNode ? n._storedId : n.id;
    final storedIds = {for (final n in nodes) ?stored(n)};
    final taken = {...storedIds, for (final n in nodes) n.id};
    final seen = <String>{};
    final unique = <CanvasNode>[];
    var next = nodes.length;
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      final madeUp = n.id != stored(n);
      if ((madeUp && storedIds.contains(n.id)) || !seen.add(n.id)) {
        // From the position, or the first free number after every position, so
        // the same file always gives the same ids.
        var id = '#dup$i';
        while (!taken.add(id)) {
          id = '#dup${next++}';
        }
        seen.add(id);
        final f = n is ForeignNode ? n : ForeignNode.read(n.toRaw(), fallbackId: '');
        n = f._withId(id);
      }
      unique.add(n);
    }
    return unique;
  }

  /// Top-level fields of the file, in file order. The `nodes` and `noted`
  /// values here are stale; the writer substitutes [nodes] and [meta].
  final RawObject top;
  final PageMeta meta;
  final List<CanvasNode> nodes;

  String get id => meta.id;

  CanvasNode? node(String id) {
    for (final n in nodes) {
      if (n.id == id) return n;
    }
    return null;
  }

  int indexOf(String id) => nodes.indexWhere((n) => n.id == id);

  NotedPage withMeta(PageMeta value) => NotedPage._(top, value, nodes);

  /// Puts [node] in the place of the node with its id, so no id changes.
  NotedPage replaceNode(CanvasNode node) {
    final i = indexOf(node.id);
    if (i < 0) return this;
    final next = [...nodes];
    next[i] = node;
    return NotedPage._(top, meta, next);
  }

  /// Inserts [node] at [index] (clamped), or on top if [index] is null. If its
  /// id is taken, the ids are told apart as in [NotedPage.fromParts].
  NotedPage insertNode(CanvasNode node, [int? index]) {
    final next = [...nodes];
    next.insert((index ?? next.length).clamp(0, next.length), node);
    return NotedPage._(top, meta, indexOf(node.id) < 0 ? next : _withDistinctIds(next));
  }

  NotedPage removeNode(String id) =>
      NotedPage._(top, meta, nodes.where((n) => n.id != id).toList());

  /// Moves node [id] so it sits at [index] in the result (counted after it is
  /// taken out of the list, clamped to the list). The node is kept as it is.
  /// Returns this page if the node is missing or already there.
  NotedPage moveNode(String id, int index) {
    final i = indexOf(id);
    if (i < 0) return this;
    final next = [...nodes];
    final node = next.removeAt(i);
    final to = index.clamp(0, next.length);
    if (to == i) return this;
    next.insert(to, node);
    return NotedPage._(top, meta, next);
  }

  /// The union of all node bounds, or null for an empty page.
  Bounds? get contentBounds {
    Bounds? u;
    for (final n in nodes) {
      final b = n.bounds;
      if (b == null) continue;
      u = u == null ? b : u.union(b);
    }
    return u;
  }
}
