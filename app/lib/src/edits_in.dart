// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show listEquals;
import 'package:noted_core/noted_core.dart';

/// Whether the edits of [ep] (made against [eb]) are already in [nb]: every
/// box it added or changed is in [nb] exactly as it is there (a box with
/// more conflict versions is not the same: it is merged), every box it deleted is absent, and the page header
/// is its own (whole). Only ever used to skip; a false "no" just merges.
bool editsIn(NotedPage eb, NotedPage ep, NotedPage nb) {
  final baseById = {for (final n in eb.nodes) n.id: n};
  final epIds = {for (final n in ep.nodes) n.id};
  for (final m in ep.nodes) {
    final b = baseById[m.id];
    if (b != null && b.toRaw() == m.toRaw()) continue;
    final x = nb.node(m.id);
    if (x == null) return false;
    if (x.toRaw() == m.toRaw()) continue;
    return false;
  }
  for (final b in eb.nodes) {
    if (!epIds.contains(b.id) && nb.node(b.id) != null) return false;
  }
  // The stacking order: a reorder of the boxes both have is an edit too.
  List<String> common(NotedPage p, Set<String> ids) => [for (final x in p.nodes) if (ids.contains(x.id)) x.id];
  final both = baseById.keys.toSet().intersection(epIds);
  final eo = common(eb, both), po = common(ep, both);
  if (!listEquals(eo, po) && !listEquals(common(nb, both), po)) return false;
  // The whole header (every field, so a new one cannot be missed), by its text.
  final eh = eb.meta.fields.toRaw().text, ph = ep.meta.fields.toRaw().text;
  return ph == eh || nb.meta.fields.toRaw().text == ph;
}
