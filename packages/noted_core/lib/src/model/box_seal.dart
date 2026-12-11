// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show jsonEncode;

import '../json/raw_json.dart';

/// A box label: box metadata naming the box's role (`noted.label` in the
/// box's `noted` header, file-format 4.1).
enum BoxLabel {
  digest,
  source,
  snapshot;

  /// The label named [value], or null for none or a value this build doesn't
  /// know (a newer build's), which shows no label.
  static BoxLabel? parse(String? value) {
    for (final l in values) {
      if (l.name == value) return l;
    }
    return null;
  }

  /// The label as shown on the box.
  String get display => name.toUpperCase();
}

/// What a sealed box answers a writer with ([sealRefusal]).
const String sealedBoxText = 'This box is sealed, so it can only be read.';

/// Thrown by a core write that would change a sealed box's record other than
/// its geometry and merge bookkeeping. Not a [FormatException]: no handler
/// takes it for an unreadable page.
final class SealedBoxError extends Error {
  SealedBoxError(this.boxId);

  /// The sealed box's id.
  final String boxId;

  /// The refusal to answer the writer with.
  String get message => sealedBoxText;

  @override
  String toString() => 'SealedBoxError: box $boxId is sealed.';
}

/// Where a sealed box was copied from (`seal.source`).
final class BoxSealSource {
  const BoxSealSource({required this.page, required this.box, this.title});

  final String? page;
  final String? box;

  /// The source page's title when sealed. Shown only where the reader can
  /// read the source page, and always as plain text.
  final String? title;

  Map<String, Object?> toJson() => {
    'page': page,
    'box': box,
    if (title != null) 'title': title,
  };
}

/// A box's seal (`noted.seal`, file-format 4.1). Every key reads as optional;
/// the stored value is kept byte for byte ([raw]), unknown keys included.
final class BoxSeal {
  BoxSeal._(this.raw, this._o);

  /// A new seal, for [BoxRecord.withSeal]. [box] null means the sealed
  /// record's own id, which `withSeal` fills in. [extra] keys are written
  /// after the known ones.
  factory BoxSeal({
    String? box,
    required String? rev,
    required int at,
    required String by,
    BoxSealSource? source,
    int? from,
    int? to,
    String? reason,
    String? rollover,
    String? after,
    bool hasAfter = false,
    Map<String, Object?> extra = const {},
  }) {
    final entries = <(String, RawJson)>[
      if (box != null) ('box', RawJson.encode(box)),
      ('rev', RawJson.encode(rev)),
      ('at', RawJson.encode(at)),
      ('by', RawJson.encode(by)),
      if (source != null) ('source', RawJson.encode(source.toJson())),
      if (from != null) ('from', RawJson.encode(from)),
      if (to != null) ('to', RawJson.encode(to)),
      if (reason != null) ('reason', RawJson.encode(reason)),
      if (rollover != null) ('rollover', RawJson.encode(rollover)),
      if (after != null || hasAfter) ('after', RawJson.encode(after)),
      for (final e in extra.entries) (e.key, RawJson.trusted(jsonEncode(e.value))),
    ];
    final o = RawObject(List.unmodifiable(entries));
    return BoxSeal._(o.toRaw(), o);
  }

  /// Reads a stored `seal` value, or null when it isn't a readable object (a
  /// box holding such a value is still sealed).
  static BoxSeal? tryRead(RawJson raw) {
    if (!raw.isObject) return null;
    try {
      return BoxSeal._(raw, RawObject.parse(raw.text));
    } on FormatException {
      return null;
    }
  }

  /// The value exactly as stored.
  final RawJson raw;
  final RawObject _o;

  /// The sealed box's own id; a record with another id holds an unsealed
  /// copy of the seal.
  String? get box => _o.string('box');

  /// Whether the `box` key is present (readable or not).
  bool get hasBox => _o.containsKey('box');

  /// The content revision that was sealed.
  String? get rev => _o.string('rev');

  /// When the box was sealed, ms since the epoch.
  int? get at => _o.integer('at');

  /// Who sealed it: `steward` or `user`.
  String? get by => _o.string('by');

  /// Where the sealed copy came from, or null.
  BoxSealSource? get source {
    final r = _o['source'];
    if (r == null || !r.isObject) return null;
    try {
      final s = RawObject.parse(r.text);
      return BoxSealSource(page: s.string('page'), box: s.string('box'), title: s.string('title'));
    } on FormatException {
      return null;
    }
  }

  /// The start and end of the period the sealed content covers, ms.
  int? get from => _o.integer('from');
  int? get to => _o.integer('to');

  /// Why the box was sealed.
  String? get reason => _o.string('reason');

  /// Task 8's resume keys: the rollover that made this copy, and the one
  /// before it (null when none).
  String? get rollover => _o.string('rollover');
  String? get after => _o.string('after');

  /// Returns this seal naming [id] as its box (a new `box` key goes first).
  BoxSeal withBox(String id) {
    final v = RawJson.encode(id);
    final o = hasBox ? _o.set('box', v) : RawObject(List.unmodifiable([('box', v), ..._o.entries]));
    return BoxSeal._(o.toRaw(), o);
  }

  @override
  bool operator ==(Object other) => other is BoxSeal && other.raw == raw;

  @override
  int get hashCode => raw.hashCode;
}
