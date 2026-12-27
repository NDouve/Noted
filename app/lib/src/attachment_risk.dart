// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

/// Which embedded files would lose their last copy when a version of a page
/// goes, and how the page takes them back. Reads and writes no file, and knows
/// box data only through the codecs (invariant 1). Data that no codec here can
/// decode now (its type disallowed or unknown, its module off, a newer version)
/// may hold a file: it is only ever compared as stored.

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
  AttachmentRisk._(this._files, this._opaque, {required this._unread});

  final Map<String, _RiskedFile> _files;
  final List<_OpaqueBox> _opaque;

  // A version holds data that can't be decoded now and that nothing else holds.
  final bool _unread;

  bool get isEmpty => _files.isEmpty && _opaque.isEmpty && !_unread;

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
      !_unread &&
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
///
/// Of data that [codecs] can't decode, a box in [moves] counts by the file it
/// held. Nothing else does for a page that is replaced: this device can't change
/// such a box, so the change was made, and checked, elsewhere. For a kept
/// [entry], which holds what this device had, such data is at risk as a whole
/// while its box stays with other data, and an embedded file while its box now
/// holds such data.
///
/// [copies] are pages that land nowhere: they hold what they embed, but a box or
/// a reference that only they have is of a deleted box.
AttachmentRisk attachmentsAtRisk({
  required Iterable<NotedPage> older,
  required Iterable<NotedPage> remaining,
  required CodecRegistry codecs,
  Iterable<AttachmentMove> moves = const [],
  Iterable<NotedPage> copies = const [],
  bool entry = false,
}) {
  final embedded = <String, Uint8List>{};
  final from = <String, Set<String>>{}; // the ids of the boxes that embed each
  final unread = <String, BoxRecord>{};
  for (final page in older) {
    for (final n in page.nodes) {
      if (n is! BoxRecord) continue;
      if (remaining.followedBy(copies).any((p) => _sameContent(n, p.node(n.id)))) continue;
      _walk(n, codecs, (a) {
        final bytes = a.bytes;
        if (bytes == null) return;
        embedded[a.hash] = bytes;
        (from[a.hash] ??= {}).add(n.id);
      }, unread: (v) => unread['${n.id} ${AttachmentMove._formOf(v)}'] = v.withId(n.id));
    }
  }
  final files = <String, _RiskedFile>{};
  if (embedded.isEmpty && unread.isEmpty) return AttachmentRisk._(files, const [], unread: false);

  final held = <String>{};
  final there = <String>{}; // the data that can't be decoded, by its form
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
      }, unread: (v) {
        there.add(AttachmentMove._formOf(v));
        if (!entry) return;
        for (final e in embedded.entries) {
          if (from[e.key]!.contains(n.id)) (files[e.key] ??= _RiskedFile(e.key, e.value)).unnamed = true;
        }
      });
    }
  }
  for (final page in copies) {
    for (final n in page.nodes) {
      if (n is! BoxRecord) continue;
      _walk(n, codecs, (a) {
        if (a.isEmbedded) held.add(a.hash);
      }, unread: (v) => there.add(AttachmentMove._formOf(v)));
    }
  }
  held.forEach(files.remove);

  final opaque = <_OpaqueBox>[];
  var lost = false;
  for (final was in unread.values) {
    final form = AttachmentMove._formOf(was);
    if (there.contains(form) || moves.any((m) => m.boxId == was.id && m._folder == form)) continue; // still there, or it embeds nothing
    final nodes = [for (final p in remaining) ?p.node(was.id)];
    if (nodes.isEmpty) continue; // its box was deleted
    final move = moves.where((m) => m.boxId == was.id && m._embedded == form).firstOrNull;
    if (move == null) {
      lost |= entry;
      continue;
    }
    final formsNow = {for (final n in nodes) AttachmentMove._formOf(n)};
    opaque.add(_OpaqueBox(move, was, exact: formsNow.length == 1 && formsNow.single == move._folder));
  }
  return AttachmentRisk._(files, opaque, unread: lost);
}

/// Whether every file that the versions [older] embed is embedded in one of
/// [remaining] too, wherever it is referred to, and all their data that can't be
/// decoded is there as well: what can be said when the page that stays can't be
/// read. With no [remaining], whether [older] hold none of either.
bool stillEmbedded({
  required Iterable<NotedPage> older,
  required Iterable<NotedPage> remaining,
  required CodecRegistry codecs,
  Iterable<AttachmentMove> moves = const [],
}) {
  // Files by hash, and data that can't be decoded by its form.
  Set<String> held(Iterable<NotedPage> pages) {
    final out = <String>{};
    for (final page in pages) {
      for (final n in page.nodes) {
        if (n is! BoxRecord) continue;
        _walk(n, codecs, (a) {
          if (a.isEmbedded) out.add(a.hash);
        }, unread: (v) {
          final form = AttachmentMove._formOf(v);
          for (final m in moves) {
            if (m.boxId != n.id) continue;
            if (form == m._folder) return;
            if (form == m._embedded) {
              out.add(m.identity.sha256);
              return;
            }
          }
          out.add(form);
        });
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
      if (data == null) continue;
      // Only where the file is changes: numbers stay as they are written, and the
      // saved text and picture are of the same content.
      out = out.replaceNode(
        n.withContent(
          data: encodeKeepingStored(r.codec.encode(data), n.data!),
          dataVersion: r.codec.dataVersion,
          snapshotText: n.snapshotText,
          picture: n.rawPicture,
          newRev: newId(),
          device: device,
          at: at,
        ),
      );
    }
  }
  for (final o in risk._opaque) {
    if (!o.exact || risk._nameHeld(o.move.name, failed)) continue;
    final now = out.node(o.move.boxId);
    if (now is! BoxRecord || now.isSealed || AttachmentMove._formOf(now) != o.move._folder) continue;
    final was = o.older;
    out = out.replaceNode(
      now.withContent(data: was.data!, dataVersion: was.dataVersion, snapshotText: was.snapshotText, picture: was.rawPicture, newRev: newId(), device: device, at: at),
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
/// where [codecs] can decode them; a version whose data they can't goes to
/// [unread].
void _walk(
  BoxRecord box,
  CodecRegistry codecs,
  void Function(BoxAttachment a) visit, {
  required void Function(BoxRecord version) unread,
  int depth = 0,
}) {
  switch (codecs.resolve(box)) {
    case LiveBox(:final codec, :final data):
      codec.attachments(data).forEach(visit);
    case UnsupportedBox():
      if (box.data != null) unread(box);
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
    if (other != null) _walk(other, codecs, visit, unread: unread, depth: depth + 1);
  }
}
