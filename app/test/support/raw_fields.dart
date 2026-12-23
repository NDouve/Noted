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
