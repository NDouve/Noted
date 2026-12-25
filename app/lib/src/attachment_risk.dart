// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

/// Which embedded files would lose their last copy when a version of a page
/// goes, and how the page takes them back. Reads and writes no file, and knows
/// box data only through the codecs (invariant 1).

/// A box that this session moved between the folder and the page, for a box
/// that can't be decoded when it is asked about later (its type disallowed, its
/// module off): such a box is compared by its stored data, never decoded
/// (0166).
final class AttachmentMove {
  AttachmentMove({required BoxRecord embedded, required BoxRecord folder, required this.name, required this.identity})
    : boxId = embedded.id,
      _embedded = _formOf(embedded),
      _folder = _formOf(folder);

  final String boxId;

  /// The file in the page's folder, and what it must hold.
  final String name;
  final ContentIdentity identity;

  // The box's data in each form, by hash: one of them holds the whole file.
  final String _embedded;
  final String _folder;

  static String _formOf(CanvasNode? n) =>
      n is BoxRecord ? contentHash(utf8.encode('${n.typeId} ${n.dataVersion} ${n.data?.text}')) : '';
}

/// What is at risk when versions of a page go: files they embed that what
/// remains refers to and embeds nowhere.
final class AttachmentRisk {
  AttachmentRisk._(this._files, this._opaque);

  final Map<String, _RiskedFile> _files;
  final List<_OpaqueBox> _opaque;

  bool get isEmpty => _files.isEmpty && _opaque.isEmpty;

  /// The files in the page's folder that would have to hold the bytes, each
  /// with what it must hold.
  late final Map<String, ContentIdentity> names = () {
    final out = <String, ContentIdentity>{};
    void add(String name, ContentIdentity identity) {
      final had = out[name];
      if (had != null && had != identity) _clash.add(name);
      out[name] = identity;
    }

    for (final f in _files.values) {
      final identity = ContentIdentity(f.bytes.length, f.hash);
      for (final n in f.names) {
        add(n, identity);
      }
    }
    for (final o in _opaque) {
      add(o.move.name, o.move.identity);
    }
    return out;
  }();
  final Set<String> _clash = {};

  /// Whether the folder holds everything at risk, given the [names] that
  /// [failed] the check.
  bool heldBesides(Set<String> failed) =>
      _files.values.every((f) => _held(f, failed)) && _opaque.every((o) => _nameHeld(o.move.name, failed));

  bool _nameHeld(String name, Set<String> failed) {
    names; // fills [_clash]
    return !failed.contains(name) && !_clash.contains(name);
  }

  // Every reference must be good, one without a usable name included.
  bool _held(_RiskedFile f, Set<String> failed) =>
      !f.unnamed && f.names.isNotEmpty && f.names.every((n) => _nameHeld(n, failed));
}

final class _RiskedFile {
  _RiskedFile(this.hash, this.bytes);
  final String hash;
  final Uint8List bytes;
  final Set<String> names = {};
  bool unnamed = false;
}

final class _OpaqueBox {
  _OpaqueBox(this.move, this.older, {required this.exact});
  final AttachmentMove move;
  final BoxRecord older;

  // The data now is what the move made: the older data can go back whole.
  final bool exact;
}

/// What is at risk when the versions [older] go and [remaining] stay.
///
/// Files are matched by hash over every box and every version recorded in its
/// conflicts, so a pasted copy with a new id counts. A file that no remaining
/// page refers to (its box was deleted, or given another file) is not at risk.
/// Boxes that [codecs] can't decode count only by [moves].
AttachmentRisk attachmentsAtRisk({
  required Iterable<NotedPage> older,
  required Iterable<NotedPage> remaining,
  required CodecRegistry codecs,
  Iterable<AttachmentMove> moves = const [],
}) {
  final embedded = <String, Uint8List>{};
  final olderChanged = <BoxRecord>[];
  for (final page in older) {
    for (final n in page.nodes) {
      if (n is! BoxRecord) continue;
      if (remaining.any((p) => _sameContent(n, p.node(n.id)))) continue;
      olderChanged.add(n);
      _walk(n, codecs, (a) {
        final bytes = a.bytes;
        if (bytes != null) embedded[a.hash] = bytes;
      });
    }
  }
  final files = <String, _RiskedFile>{};
  if (embedded.isNotEmpty) {
    final held = <String>{};
    for (final page in remaining) {
      for (final n in page.nodes) {
        if (n is! BoxRecord) continue;
        _walk(n, codecs, (a) {
          final bytes = embedded[a.hash];
          if (bytes == null) return;
          if (a.isEmbedded) {
            held.add(a.hash);
            return;
          }
          final f = files[a.hash] ??= _RiskedFile(a.hash, bytes);
          final name = a.file;
          name == null ? f.unnamed = true : f.names.add(name);
        });
      }
    }
    held.forEach(files.remove);
  }
  final opaque = <_OpaqueBox>[];
  for (final move in moves) {
    for (final was in olderChanged) {
      if (was.id != move.boxId || codecs.resolve(was) is LiveBox) continue;
      if (AttachmentMove._formOf(was) != move._embedded) continue;
      final forms = {
        for (final p in remaining)
          if (p.node(was.id) case final n?) AttachmentMove._formOf(n),
      };
      if (forms.isEmpty || forms.contains(move._embedded)) continue; // deleted, or still embedded
      opaque.add(_OpaqueBox(move, was, exact: forms.length == 1 && forms.single == move._folder));
    }
  }
  return AttachmentRisk._(files, opaque);
}

/// Whether every file that the versions [older] embed is embedded in one of
/// [remaining] too, wherever it is referred to: what can be said when the page
/// that stays can't be read. With no [remaining], whether [older] embed none.
bool stillEmbedded({
  required Iterable<NotedPage> older,
  required Iterable<NotedPage> remaining,
  required CodecRegistry codecs,
  Iterable<AttachmentMove> moves = const [],
}) {
  Set<String> held(Iterable<NotedPage> pages) {
    final out = <String>{};
    for (final page in pages) {
      for (final n in page.nodes) {
        if (n is! BoxRecord) continue;
        _walk(n, codecs, (a) {
          if (a.isEmbedded) out.add(a.hash);
        });
        for (final m in moves) {
          if (m.boxId == n.id && codecs.resolve(n) is! LiveBox && AttachmentMove._formOf(n) == m._embedded) out.add(m.identity.sha256);
        }
      }
    }
    return out;
  }

  final wanted = held(older);
  return wanted.isEmpty || held(remaining).containsAll(wanted);
}

/// [page] with every file of [risk] that the folder doesn't hold (its name is
/// in [failed], or it has none) embedded again, in every box that refers to it.
/// Everything else in the boxes stays. The same page if there is nothing to do;
/// what can't go back (a file only a recorded conflict refers to, a box with
/// damaged data) is still at risk in the result.
NotedPage repairAttachments(
  NotedPage page,
  AttachmentRisk risk,
  Set<String> failed,
  CodecRegistry codecs, {
  String? device,
  int? at,
}) {
  var out = page;
  final missing = [
    for (final f in risk._files.values)
      if (!risk._held(f, failed)) f,
  ];
  if (missing.isNotEmpty) {
    for (final n in page.nodes) {
      if (n is! BoxRecord || n.isSealed) continue;
      final r = codecs.resolve(n);
      if (r is! LiveBox) continue;
      Object? data;
      for (final f in missing) {
        data = r.codec.embedAttachment(data ?? r.data, f.hash, f.bytes) ?? data;
      }
      if (data != null) out = out.replaceNode(commitBox(n, r.codec, data, device: device, at: at));
    }
  }
  for (final o in risk._opaque) {
    if (!o.exact || risk._nameHeld(o.move.name, failed)) continue;
    final now = out.node(o.move.boxId);
    if (now is! BoxRecord || now.isSealed || AttachmentMove._formOf(now) != o.move._folder) continue;
    final was = o.older;
    out = out.replaceNode(
      now.withContent(data: was.data!, dataVersion: was.dataVersion, snapshotText: was.snapshotText, newRev: newId(), device: device, at: at),
    );
  }
  return out;
}

// Whether [b] holds what [a] holds, wherever it was moved to.
bool _sameContent(BoxRecord a, CanvasNode? b) =>
    b is BoxRecord &&
    (a.toRaw().text == b.toRaw().text ||
        a.conflicts.isEmpty && a.typeId == b.typeId && a.dataVersion == b.dataVersion && a.data?.text == b.data?.text);

/// The files that [box] refers to, and those of the versions in its conflicts,
/// where [codecs] can decode them.
void _walk(BoxRecord box, CodecRegistry codecs, void Function(BoxAttachment a) visit, [int depth = 0]) {
  if (!box.isSealed) {
    final r = codecs.resolve(box);
    if (r is LiveBox) r.codec.attachments(r.data).forEach(visit);
  }
  // Deeper than anything Noted writes: carried as it is.
  if (depth >= 64) return;
  for (final c in box.conflicts) {
    final node = c.node;
    if (node == null) continue;
    final BoxRecord? other;
    try {
      other = BoxRecord.tryRead(RawObject.parse(node.text), node);
    } on FormatException {
      continue;
    }
    if (other != null) _walk(other, codecs, visit, depth + 1);
  }
}
