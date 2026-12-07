// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// An Organize code's approval is per code and per machine, in the local
// `ai-access.json` (0115, B7), with what it was granted under (B8).

void main() {
  late Directory dir;
  late AiAccessStore store;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('steward_approval_');
    store = AiAccessStore(File('${dir.path}${Platform.pathSeparator}$aiAccessFileName'));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  const code = '00000000000000a1';

  AiAccessView view() => AiAccessView.parse(store.file.readAsStringSync());

  test('approval records the binder, the box and the closed-writes switch it was granted under', () {
    store.approveSteward(code, binder: 'bdr', box: 'stw', closedWrites: false);
    final a = view().stewardApproval(code)!;
    expect(a.isApproved, isTrue);
    expect(a.binder, 'bdr');
    expect(a.box, 'stw');
    expect(a.grantedClosedWrites, isFalse);
    final first = a.approved;
    store.approveSteward(code, binder: 'bdr', box: 'stw', closedWrites: true);
    expect(view().stewardApproval(code)!.approved, first, reason: 'keeps its first time');
    expect(view().stewardApproval(code)!.grantedClosedWrites, isTrue);
  });

  test('auto-commit is confirmed per note box', () {
    store.confirmAutoCommit(code, page: 'p', box: 'b');
    store.confirmAutoCommit(code, page: 'p', box: 'b');
    store.confirmAutoCommit(code, page: 'p', box: 'c');
    expect(view().stewardApproval(code)!.autoCommitConfirmed, {('p', 'b'), ('p', 'c')});
    expect(view().stewardApproval(code)!.isApproved, isFalse, reason: 'confirming is not approving the code');
  });

  test('an older build keeps the rows as written and accepts no Organize code from them', () {
    store.approveSteward(code, binder: 'bdr', box: 'stw', closedWrites: false);
    expect(store.codes(), isEmpty);
    store.issue(target: const AiCodeTarget.box('x'), role: AiCodeRole.reader, label: 'r');
    expect(view().stewardApproval(code), isNotNull, reason: 'kept through another write');
  });
}
