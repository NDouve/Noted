// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core.dart';

/// A recorded version of a newer format: kept as written, never read here.
const newerRecord = '{"at":5,"variant":{"text":"only here"}}';

/// Returns [b] with its `conflicts` written as [field].
BoxRecord withRawRecords(BoxRecord b, String field) {
  final fields = b.fields.set('noted', b.noted.set('conflicts', RawJson.trusted(field)).toRaw());
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

/// A box of a type this build doesn't know whose data is [depth] nested arrays.
/// At 506 a page with it reads, and one that records it as another box's
/// conflicting version is nested deeper than the page reader goes.
BoxRecord nestedBox(String id, String rev, {int depth = 506}) => BoxRecord.create(
  id: id,
  typeId: 'test.unknown',
  dataVersion: 1,
  bounds: const Bounds(600, 10, 100, 40),
  data: RawJson.trusted('${'[' * depth}1${']' * depth}'),
  snapshotText: rev,
  rev: rev,
);

/// The `conflicts` of box [id] of the page in [file], as written.
String? rawRecords(File file, String id) =>
    (readPage(file.readAsStringSync()).node(id)! as BoxRecord).noted['conflicts']?.text;

/// Adds [field] (`"name":value`) at the end of the page in [file], so a name
/// the page has already is there twice, as another tool may write it. Returns
/// the text written.
String addPageField(File file, String field) {
  final text = file.readAsStringSync();
  final end = text.lastIndexOf('}');
  final next = '${text.substring(0, end).trimRight()},$field}';
  file.writeAsStringSync(next);
  return next;
}

/// The `conflicts` of box [id] of [page], as written.
String? rawRecordsOf(NotedPage page, String id) => (page.node(id)! as BoxRecord).noted['conflicts']?.text;

/// [base] after a three-way merge in which both sides changed box [id]: the
/// incoming one, whose `conflicts` are [field], is recorded in the other's.
NotedPage mergedOverRecord(NotedPage base, String id, String field) {
  final b = base.node(id)! as BoxRecord;
  BoxRecord changed(String rev) => b.withContent(
    data: RawJson.encode({...(b.data!.decode()! as Map).cast<String, Object?>(), 'side': rev}),
    dataVersion: b.dataVersion,
    snapshotText: b.snapshotText,
    newRev: rev,
  );
  final theirs = withRawRecords(changed('r-theirs'), field);
  final merged = mergePage(base, base.replaceNode(changed('r-mine')), base.replaceNode(theirs), CodecRegistry(), theirsTime: 5).page;
  if ((merged.node(id)! as BoxRecord).conflicts.single.node != theirs.toRaw()) throw StateError('not recorded');
  return merged;
}
