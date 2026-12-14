// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The page templates that ship with the app (design 2026-12-13-01-t10, 10c).
///
/// They are built in code, from the core's own functions, so they can't drift
/// from the rules: the tracker is made by `setTracker` and the statuses are
/// [flowTrackerStatuses]. They are never files, so they can't be overwritten,
/// renamed or deleted; the app lists them with the user's templates and marks
/// them built in.
library;

import '../model/ids.dart' show newId;
import '../format/flow/flow_data.dart';
import '../format/flow/flow_ops.dart';
import '../format/flow/flow_text.dart' show flowSnapshot;
import '../format/flow/flow_tracker.dart';
import '../format/note_markdown.dart' show noteToMarkdown;
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/page.dart';
import 'template.dart';

/// The id of the bundled Development tracker template. Not a file name: no
/// template file is made for it. A template file that holds this id is a user
/// template like any other.
const String developmentTrackerTemplateId = 'builtin-development-tracker';

/// The name the bundled template is listed under.
const String developmentTrackerTemplateName = 'Development tracker';

/// The steward rules the Development tracker template carries
/// (`extensions.stewardRules`), in simple English, one paragraph per line.
const String developmentTrackerStewardRules =
    'Add new work to the Inbox. Give each item a Type (feature, bug, cleanup or flake) and a Priority (p0, p1 or p2).\n'
    'Propose moves into or out of a phase, and changes to a phase, as a proposal. The user decides.\n'
    'Write a review after each run: what changed, what is blocked and what comes next.';

/// The Development tracker template: one flow box that is a tracker (an Inbox,
/// a Triage and a first Active phase with an empty exit line, the tracker
/// statuses, automatic layout, the Roadmap as its view), and the steward rules
/// above. It carries no codes, owner, level, `tracker.applied`, `review` or
/// proposals.
///
/// One object for the whole run: the app recognises the bundled template by
/// identity ([isBundledTemplate]), never by its id or its text, so a file
/// someone else wrote can't pass for it.
final NotedTemplate developmentTrackerTemplate = _developmentTracker();

/// Whether [template] is a bundled one, rather than read from a file.
bool isBundledTemplate(NotedTemplate template) =>
    identical(template, developmentTrackerTemplate);

/// The bundled page templates.
List<NotedTemplate> bundledPageTemplates() => [developmentTrackerTemplate];

/// The flow data of the Development tracker's box.
FlowData developmentTrackerData() {
  var data = FlowData(
    top: {
      'view': FlowView.roadmap.value,
      'zoom': FlowZoom.week.value,
      'layout': FlowLayoutMode.auto.value,
    },
    statuses: flowTrackerStatuses(),
  );
  FlowData apply(List<FlowOp> ops) {
    final r = applyFlowOps(data, ops);
    if (r is! FlowOpsApplied) {
      throw StateError('the Development tracker template is not valid: $r');
    }
    return r.data;
  }

  data = apply([FlowWireOp.setTracker()]);
  data = apply([
    FlowWireOp.addItem({
      'id': 'phase-1',
      'title': 'Phase 1',
      'kind': FlowItemKind.phase,
      'state': FlowPhaseStateValue.active,
    }),
  ]);
  return data;
}

NotedTemplate _developmentTracker() {
  final data = developmentTrackerData();
  final box = BoxRecord.create(
    id: 'development-tracker',
    typeId: flowTypeId,
    dataVersion: 1,
    bounds: const Bounds(0, 0, 960, 640),
    data: RawJson.encode(data.toJson()),
    snapshotText: flowSnapshot(data),
    rev: newId(),
  );
  final base = NotedPage.create(
    PageMeta.create(
      id: 'development-tracker-page',
      title: developmentTrackerTemplateName,
      order: 0,
    ),
  );
  final page = NotedPage.fromParts(base.top, base.meta, [box]);
  return NotedTemplate.forPage(
    id: developmentTrackerTemplateId,
    name: developmentTrackerTemplateName,
    page: page,
    created: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    stewardRules: developmentTrackerStewardRules,
  );
}

/// A steward rules document (`{"document": {...}}`, a note document) holding
/// [text], one plain paragraph per line. The text is never read as markdown.
Map<String, Object?> stewardRulesDocumentOf(String text) => {
  'document': {
    'type': 'page',
    'children': [
      for (final line in text.split(RegExp(r'\r\n|\r|\n')))
        if (line.trim().isNotEmpty)
          {
            'type': 'paragraph',
            'data': {
              'delta': [
                {'insert': line},
              ],
            },
          },
    ],
  },
};

/// Whether a steward rules document holds nothing: only paragraphs without
/// children, whose text is blank. Anything else, also what this build doesn't
/// know, counts as rules, so it is never overwritten.
bool stewardRulesAreEmpty(Map<String, Object?> rules) {
  final doc = rules['document'];
  if (doc == null) return rules.isEmpty;
  if (doc is! Map) return false;
  final blocks = doc['children'] ?? const <Object?>[];
  return blocks is List && blocks.every(_blankParagraph);
}

bool _blankParagraph(Object? block) {
  if (block is! Map || block['type'] != 'paragraph') return false;
  final children = block['children'];
  if (children != null && !(children is List && children.isEmpty)) return false;
  final data = block['data'];
  final delta = data is Map ? data['delta'] : null;
  if (delta == null) return true;
  return delta is List &&
      delta.every((op) {
        final insert = op is Map ? op['insert'] : null;
        return insert is String && insert.trim().isEmpty;
      });
}
