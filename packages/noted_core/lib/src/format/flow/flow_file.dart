// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The `.noted-flow.json` file: a flow's faithful export and import,
// `{"format": "noted-flow", "v": 1, "data": <canonical data>}`. Ids,
// unknown keys and every field are kept.

import 'dart:convert';
import 'dart:typed_data';

import '../../ai/box_settings.dart' show boxSettingsForCopy;
import 'flow_data.dart';

/// The name ending of a flow file.
const String flowFileSuffix = '.noted-flow.json';

/// The `format` value of a flow file.
const String flowFileFormat = 'noted-flow';

/// Whether [name] is a flow file's name (any case).
bool isFlowFileName(String name) => name.toLowerCase().endsWith(flowFileSuffix);

/// [data] as a copy of it keeps its box settings ([boxSettingsForCopy]): no
/// owner, no steward levels, no codes. A flow file never carries a grant.
FlowData flowDataForCopy(FlowData data) => data.withTop({flowSettingsKey: boxSettingsForCopy(data.top[flowSettingsKey])});

/// The flow file of [data]: its canonical data, indented, without the box
/// settings' grants ([flowDataForCopy]). `layout` and `direction` are always
/// written, so a box that read as Manual because it had no `layout` imports as
/// Manual.
Uint8List encodeFlowFile(FlowData data) => Uint8List.fromList(
  utf8.encode(
    const JsonEncoder.withIndent('  ').convert({
      'format': flowFileFormat,
      'v': flowDataVersion,
      'data': flowDataForCopy(data)
          .withTop({'layout': data.top['layout'] ?? data.layoutMode.value, 'direction': data.top['direction'] ?? data.direction.value})
          .toJson(),
    }),
  ),
);

/// What [decodeFlowFile] read.
sealed class FlowFileRead {
  const FlowFileRead();
}

/// The file's flow.
final class FlowFileOk extends FlowFileRead {
  const FlowFileOk(this.data);

  final FlowData data;
}

/// The file was refused; [reason] follows the file's name.
final class FlowFileRefused extends FlowFileRead {
  const FlowFileRefused(this.reason);

  final String reason;
}

/// Reads a flow file. Its data is read as saved data is ([FlowData.fromJson]),
/// with ids kept and nothing cut. Refused: not a flow file, a newer `v`,
/// invalid data, or data over a limit (counts, text lengths, 1 MiB).
FlowFileRead decodeFlowFile(List<int> bytes) {
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return const FlowFileRefused('is not a flow file');
  }
  if (json is! Map || json['format'] != flowFileFormat) return const FlowFileRefused('is not a flow file');
  final v = json['v'];
  if (v is! int || v < 1) return const FlowFileRefused('is not a flow file');
  if (v > flowDataVersion) return const FlowFileRefused('was made by a newer version of Noted');
  final FlowData data;
  try {
    data = FlowData.fromJson(json['data']);
  } on FormatException {
    return const FlowFileRefused('holds a flow that can’t be read');
  }
  final over = flowOverLimit(data);
  if (over != null) return FlowFileRefused('is over a flow’s limits ($over)');
  return FlowFileOk(data);
}

/// The first limit [data] is over, in words, or null.
String? flowOverLimit(FlowData data) {
  if (data.items.length > FlowLimits.items) return 'more than ${FlowLimits.items} items';
  if (data.links.length > FlowLimits.links) return 'more than ${FlowLimits.links} links';
  if (data.statuses.length > FlowLimits.statuses) return 'more than ${FlowLimits.statuses} statuses';
  if (data.groups.length > FlowLimits.groups) return 'more than ${FlowLimits.groups} lanes';
  for (final i in data.items) {
    if (i.title.length > FlowLimits.title) return 'a title over ${FlowLimits.title} characters';
    if ((i.owner?.length ?? 0) > FlowLimits.owner) return 'an owner over ${FlowLimits.owner} characters';
    if ((i.notes?.length ?? 0) > FlowLimits.notes) return 'notes over ${FlowLimits.notes} characters';
  }
  if (data.encodedBytes > FlowLimits.bytes) return 'more than 1 MiB';
  return null;
}
