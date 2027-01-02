// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The generator of the "Getting started" guide binder, the file at
// `assets/samples/getting-started.zip`. To write it again after a change,
// run in `app/`:
//
//   NOTED_WRITE_SAMPLE=1 flutter test test/getting_started_asset_test.dart
//
// Ids, dates and content are fixed, so the same source gives the same files.
// The pages and their Try steps are in getting_started_pages.dart.

import 'dart:convert';
import 'dart:typed_data';

import 'package:noted/src/getting_started.dart';
import 'package:noted_core/noted_core.dart';

import 'crafted_zip.dart';
import 'getting_started_pages.dart';

export 'getting_started_pages.dart';
export 'getting_started_steps.dart';

const String _top = 'Getting started';

/// The sample's files: the path inside the zip, and the bytes.
Map<String, List<int>> gettingStartedSample() {
  final binder = Binder.create(
    id: gettingStartedBinderId,
    title: _top,
    description: 'A guide to Noted: one page for each thing, to try as you read.',
    color: binderPalette[2],
    created: DateTime.utc(2026),
  ).withAiAccess(AiAccess.guarded);

  // The place of each page among the pages beside it.
  final siblings = <String?, int>{};
  final files = <String, List<int>>{'$_top/$binderFileName': utf8.encode(binder.write())};
  for (final guide in guidePages) {
    final order = siblings.update(guide.parentId, (n) => n + 1, ifAbsent: () => 0);
    var page = NotedPage.create(
      PageMeta.create(id: guide.id, title: guide.title, order: order, parentId: guide.parentId),
    );
    for (final box in guide.boxes) {
      page = page.insertNode(box);
    }
    files['$_top/${guide.id}.canvas'] = utf8.encode(writePage(page));
    for (final asset in guide.assets.entries) {
      files['$_top/${guide.id}.assets/${asset.key}'] = asset.value;
    }
  }
  return files;
}

/// [files] as the zip the app ships.
Uint8List gettingStartedZip(Map<String, List<int>> files) =>
    craftZip([for (final e in files.entries) CraftedEntry(e.key, e.value)]);
