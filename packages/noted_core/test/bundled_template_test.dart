// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The bundled Development tracker template and `extensions.stewardRules`
// (design 2026-12-13-01, 10c).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

FlowData flowOf(NotedPage page) {
  final box = page.nodes.whereType<BoxRecord>().single;
  expect(box.typeId, flowTypeId);
  return FlowData.fromJson(box.data!.decode());
}

/// The flow codec as the flow module has it, for a box that is decoded.
final class _FlowCodec extends BoxCodec<FlowData> {
  const _FlowCodec();
  @override
  String get typeId => flowTypeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  FlowData create() => FlowData.empty();
  @override
  FlowData decode(Object? json, int storedVersion) => FlowData.fromJson(json);
  @override
  Object? encode(FlowData data) => data.toJson();
  @override
  String snapshotText(FlowData data) => flowSnapshot(data);
  @override
  AiExposure aiExposure(FlowData data) => AiText(flowSnapshot(data));
  @override
  MergeResult<FlowData> merge(FlowData base, FlowData mine, FlowData theirs) => flowMerge(base, mine, theirs);
  @override
  bool get hasBoxSettings => true;
  @override
  Object? boxSettings(FlowData data) => data.top[flowSettingsKey];
  @override
  FlowData? withBoxSettings(FlowData data, Object? settings) => data.withTop({flowSettingsKey: settings});
}

void main() {
  group('the Development tracker template', () {
    final template = developmentTrackerTemplate;

    test(
      'is one flow box that is a tracker, seeded by the core\'s own functions',
      () {
        expect(template.kind, TemplateKind.page);
        expect(template.name, 'Development tracker');
        expect(isBundledTemplate(template), isTrue);
        final data = flowOf(template.page);
        expect(data.isTracker, isTrue);
        expect(data.trackerVersion, flowTrackerVersion);
        expect(data.top['view'], 'roadmap');
        expect(data.top['layout'], 'auto');
        expect(
          [for (final s in data.statuses) s.id],
          [for (final s in flowTrackerStatuses()) s.id],
        );
        expect(data.inbox, isNotNull);
        expect(data.triage, isNotNull);
        final phase = data.phases.single;
        expect(phase.trackerState, FlowPhaseStateValue.active);
        expect(phase.fields['exit'], anyOf(isNull, ''));
        expect(phase.fields['exitConfirmed'], isNull);
        expect(data.activePhase!.id, phase.id);
        expect(flowTrackerChecks(data), isEmpty);
      },
    );

    test('carries no credentials, history or proposals', () {
      final text = template.write();
      for (final word in [
        '"codes"',
        '"owner"',
        '"access"',
        '"applied"',
        '"review"',
        '"trackerProposals"',
        'noted_',
      ]) {
        expect(text, isNot(contains(word)), reason: word);
      }
      final data = flowOf(template.page);
      expect(data.top.containsKey(flowSettingsKey), isFalse);
      expect(data.top.containsKey(flowReviewKey), isFalse);
      expect(data.trackerApplied, isEmpty);
      expect(data.trackerMark!.containsKey('applied'), isFalse);
    });

    test('round-trips through its file text and makes a page with new ids', () {
      final back = NotedTemplate.parse(template.write());
      expect(
        isBundledTemplate(back),
        isFalse,
        reason: 'a file is never the bundled template',
      );
      expect(back.write(), template.write());
      final made = template.instantiatePage(order: 3);
      expect(made.id, isNot(template.page.id));
      expect(made.nodes.single.id, isNot(template.page.nodes.single.id));
      expect(flowTrackerChecks(flowOf(made)), isEmpty);
      expect(
        flowOf(made).phases.single.id,
        flowOf(template.page).phases.single.id,
      );
    });

    test('carries generic steward rules in extensions', () {
      expect(template.stewardRules, developmentTrackerStewardRules);
      expect(
        template.stewardRules,
        allOf(
          contains('Inbox'),
          contains('Type'),
          contains('Priority'),
          contains('Propose'),
          contains('review'),
        ),
      );
      expect(
        NotedTemplate.parse(template.write()).stewardRules,
        developmentTrackerStewardRules,
      );
    });
  });

  group('extensions.stewardRules', () {
    NotedTemplate with_(String extensions) => NotedTemplate.parse(
      '{"format":1,"templateId":"abc","kind":"page","name":"N","created":5,"extensions":$extensions,'
      '"page":${writePage(developmentTrackerTemplate.page).trim()}}',
    );

    test(
      'is read as plain text; an older template without the key has none',
      () {
        expect(with_('{"stewardRules":"Be kind."}').stewardRules, 'Be kind.');
        expect(with_('{}').stewardRules, isNull);
        expect(with_('{"other":1}').stewardRules, isNull);
        expect(with_('{"stewardRules":"  "}').stewardRules, isNull);
        expect(with_('{"stewardRules":{"a":"b"}}').stewardRules, isNull);
        expect(with_('{"stewardRules":5}').stewardRules, isNull);
        expect(with_('[1]').stewardRules, isNull);
        expect(
          with_('{"stewardRules":"<b>x</b> **y**"}').stewardRules,
          '<b>x</b> **y**',
        );
      },
    );

    test('has a size limit', () {
      final ok = 'a' * templateStewardRulesLimit;
      expect(with_('{"stewardRules":"$ok"}').stewardRules, ok);
      expect(with_('{"stewardRules":"${ok}a"}').stewardRules, isNull);
    });

    test('a template with the key is kept byte for byte, and the key is kept by a new page', () {
      final t = with_('{"future":[ 1 ],"stewardRules":"R"}');
      expect(
        t.write(),
        contains('"extensions":{"future":[ 1 ],"stewardRules":"R"}'),
      );
    });

    test('forPage writes the key only when given', () {
      final page = developmentTrackerTemplate.page;
      expect(
        NotedTemplate.forPage(name: 'N', page: page).extensions!.text,
        '{}',
      );
      expect(
        NotedTemplate.forPage(
          name: 'N',
          page: page,
          stewardRules: 'R',
        ).stewardRules,
        'R',
      );
    });
  });

  group('the rules document', () {
    test('one plain paragraph per line, never read as markdown', () {
      final doc = stewardRulesDocumentOf('One **bold**\r\n\nTwo');
      expect(stewardRulesAreEmpty(doc), isFalse);
      final children =
          ((doc['document']! as Map<String, Object?>)['children']!
              as List<Object?>);
      expect(children, hasLength(2));
      expect(jsonEncode(children.first), contains('"insert":"One **bold**"'));
    });

    test('an empty document is empty', () {
      expect(stewardRulesAreEmpty(StewardBoxData.empty().rules), isTrue);
      expect(stewardRulesAreEmpty(stewardRulesDocumentOf('')), isTrue);
      expect(stewardRulesAreEmpty(stewardRulesDocumentOf('x')), isFalse);
    });

    test('only blank paragraphs count as empty, anything else as rules', () {
      Map<String, Object?> doc(Map<String, Object?> block) => {
        'document': {
          'type': 'page',
          'children': [block],
        },
      };
      Map<String, Object?> para(Object? insert) => {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': insert},
          ],
        },
      };
      expect(stewardRulesAreEmpty(doc(para('  '))), isTrue);
      expect(stewardRulesAreEmpty(doc({'type': 'paragraph'})), isTrue);
      expect(
        stewardRulesAreEmpty(
          doc({
            ...para(''),
            'children': [para('Nested rule')],
          }),
        ),
        isFalse,
        reason: 'a nested rule',
      );
      expect(stewardRulesAreEmpty(doc(para({'later': 1}))), isFalse, reason: 'an insert this build does not know');
      expect(stewardRulesAreEmpty(doc({'type': 'divider'})), isFalse, reason: 'another block');
    });
  });

  group('a template made from a tracker page keeps no history', () {
    // A tracker box with the marks a used tracker holds.
    BoxRecord used({bool settings = true}) {
      final data = developmentTrackerData().withTop({
        flowTrackerKey: {
          'v': 1,
          'applied': [
            {'id': 'p1', 'at': 5},
          ],
        },
        flowReviewKey: {'at': 9, 'by': 'steward', 'text': 'A review'},
        if (settings)
          flowSettingsKey: {
            'v': 1,
            'owner': {'kind': 'steward', 'code': 'CODE1'},
            'steward': {
              'access': {'CODE1': 'organize'},
            },
          },
      });
      return BoxRecord.create(
        id: 'b1',
        typeId: flowTypeId,
        dataVersion: 1,
        bounds: const Bounds(0, 0, 400, 300),
        data: RawJson.encode(data.toJson()),
        snapshotText: flowSnapshot(data),
        rev: 'r1',
      );
    }

    NotedPage pageOf(BoxRecord b) {
      final base = NotedPage.create(
        PageMeta.create(id: 'p', title: 'T', order: 0),
      );
      return NotedPage.fromParts(base.top, base.meta, [b]);
    }

      test(
        'applied, review, owner and levels are stripped',
        () {
          final out = withoutCopiedSettings(
            pageOf(used()),
            CodecRegistry()..register(const _FlowCodec()),
          );
          final box = out.nodes.single as BoxRecord;
          final text = box.data!.text;
          for (final word in [
            'CODE1',
            '"applied"',
            '"review"',
            'A review',
            '"owner"',
          ]) {
            expect(text, isNot(contains(word)), reason: word);
          }
          final data = flowOf(out);
          expect(data.isTracker, isTrue);
          expect(data.trackerMark!['v'], 1);
          expect(data.phases, isNotEmpty);
          expect(data.inbox, isNotNull);
          expect(box.rev, isNot('r1'));
          expect(box.snapshotText, isNot(contains('A review')));
          final t = NotedTemplate.forPage(name: 'N', page: out);
          final made = t.instantiatePage(order: 0);
          expect(
            (made.nodes.single as BoxRecord).data!.text,
            isNot(contains('applied')),
          );
        },
      );

    test('a box whose type is disallowed is not decoded: only its settings change (Codex run-diff-19 R-1)', () {
      const a = '{ "big" : 12345678901234567890123, "tracker" : { "v" : 1, "applied" : [{"id":"p1","at":5}] }';
      const b = ', "review" : {"text":"A review"}, "statuses":[ ], "items" : [ {"id":"z"}, {"id":"a"}, {"id":"a"} ] }';
      const settings = '{"v":1,"owner":{"kind":"steward","code":"CODE1"},"steward":{"access":{"CODE1":"organize"}}}';
      final box = BoxRecord.create(
        id: 'b1',
        typeId: flowTypeId,
        dataVersion: 1,
        bounds: const Bounds(0, 0, 4, 4),
        data: const RawJson.trusted('$a, "settings" : $settings$b'),
        snapshotText: 'A review and other text',
        rev: 'r1',
      );
      final out = withoutCopiedSettings(pageOf(box), CodecRegistry(), skipTypes: {flowTypeId}).nodes.single as BoxRecord;
      expect(out.data!.text, isNot(contains('CODE1')));
      expect(out.data!.text, startsWith(a));
      expect(out.data!.text, endsWith(b));
      expect(out.snapshotText, 'A review and other text');
    });

    test('a flow box with nothing to strip is left byte for byte', () {
      final box = BoxRecord.create(
        id: 'b1',
        typeId: flowTypeId,
        dataVersion: 1,
        bounds: const Bounds(0, 0, 4, 4),
        data: const RawJson.trusted(
          '{ "view" : "timeline", "statuses" : [ ] , "items":[]}',
        ),
        snapshotText: 's',
        rev: 'r1',
      );
      final page = pageOf(box);
      expect(
        identical(
          withoutCopiedSettings(page, CodecRegistry(), skipTypes: {flowTypeId}),
          page,
        ),
        isTrue,
      );
    });
  });
}
