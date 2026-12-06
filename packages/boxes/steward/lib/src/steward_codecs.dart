// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

/// The data side of the steward box (0237): the user's rules for the steward,
/// its Organize codes and the closed-writes switch. Merges by rule
/// ([mergeStewardBox]); the rules merge as a note document, through [mergeRules].
final class StewardBoxCodec extends BoxCodec<StewardBoxData> {
  const StewardBoxCodec({this.mergeRules});

  /// Merges the rules documents (the note box's merge, given by the app); null:
  /// the rules merge only when one side changed them.
  final Map<String, Object?>? Function(Map<String, Object?> base, Map<String, Object?> mine, Map<String, Object?> theirs)?
  mergeRules;

  @override
  String get typeId => stewardBoxTypeId;

  @override
  int get dataVersion => stewardBoxVersion;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.growsWithContent;

  @override
  StewardBoxData create() => StewardBoxData.create();

  @override
  StewardBoxData decode(Object? json, int storedVersion) => StewardBoxData.decode(json);

  @override
  Object? encode(StewardBoxData data) => data.json;

  /// The rules, then one line per code (label only: never a hash).
  @override
  String snapshotText(StewardBoxData data) {
    final rules = noteToMarkdown(data.rules);
    final codes = [for (final c in data.codes) if (!data.revoked.contains(c.id)) 'Steward: ${c.label}'];
    return [if (rules.trim().isNotEmpty) rules.trim(), ...codes].join('\n');
  }

  /// Never empty: removing it on focus loss would drop its codes.
  @override
  bool isEmpty(StewardBoxData data) => false;

  /// An AI reads the rules, as markdown; codes, hashes and switches are never
  /// shown.
  @override
  AiExposure aiExposure(StewardBoxData data) => AiText(noteToMarkdown(data.rules));

  @override
  MergeResult<StewardBoxData> merge(StewardBoxData base, StewardBoxData mine, StewardBoxData theirs) {
    final m = mergeStewardBox(base, mine, theirs, mergeRules ?? _oneSided);
    return m == null ? const Conflicted() : Merged(m);
  }

  /// The codes, tombstones and closed-writes switch, as a settings object
  /// (`{"v":1,"access":{"codes","revoked","closedWrites"}}`), so the host keeps
  /// them out of undo, merges them on conflict choices (a union of codes and
  /// tombstones, closed writes off where they differ) and strips the codes
  /// from copies, as for an AI box's codes (B4).
  @override
  Object? boxSettings(StewardBoxData data) => {
    'v': boxSettingsVersion,
    'access': {
      'codes': data.json['codes'] is List ? data.json['codes'] : <Object?>[],
      'revoked': data.revoked.toList(),
      if (data.closedWrites) 'closedWrites': true,
    },
  };

  @override
  StewardBoxData? withBoxSettings(StewardBoxData data, Object? settings) {
    final access = BoxSettings.read(settings)?.access?.json ?? const <String, Object?>{};
    return StewardBoxData({
      ...data.json,
      'codes': access['codes'] is List ? access['codes'] : <Object?>[],
      'revoked': access['revoked'] is List ? access['revoked'] : <Object?>[],
      'closedWrites': access['closedWrites'] == true,
    });
  }
}

Map<String, Object?>? _oneSided(Map<String, Object?> b, Map<String, Object?> m, Map<String, Object?> t) {
  if (stewardJsonEquals(m, t) || stewardJsonEquals(b, t)) return m;
  if (stewardJsonEquals(b, m)) return t;
  return null;
}

/// The data side of the steward's inbox box (0237): tagged entries. Merges
/// never conflict ([mergeStewardInbox]).
final class StewardInboxCodec extends BoxCodec<StewardInboxData> {
  const StewardInboxCodec();

  @override
  String get typeId => stewardInboxTypeId;

  @override
  int get dataVersion => stewardInboxVersion;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  StewardInboxData create() => StewardInboxData.create();

  @override
  StewardInboxData decode(Object? json, int storedVersion) => StewardInboxData.decode(json);

  @override
  Object? encode(StewardInboxData data) => data.json;

  /// One line per open entry: its type and text.
  @override
  String snapshotText(StewardInboxData data) => [
    for (final e in data.entries)
      if (e.status == 'open') '[${e.type}] ${e.text}',
  ].join('\n');

  @override
  bool isEmpty(StewardInboxData data) => false;

  /// Entries are personal to each code (B9): page readers never see them; the
  /// steward reads its own through its inbox tools.
  @override
  AiExposure aiExposure(StewardInboxData data) => const AiPlaceholder('steward inbox');

  @override
  MergeResult<StewardInboxData> merge(StewardInboxData base, StewardInboxData mine, StewardInboxData theirs) =>
      Merged(mergeStewardInbox(base, mine, theirs));
}
