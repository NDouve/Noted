// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'package:noted_mcp/noted_mcp.dart';

/// An [InboxStore] in memory, as a store with conditional writes would be: it
/// follows [nextInboxStep], keeps what it holds across a "restart" ([restarted])
/// and writes only at the version it read.
final class MemoryInboxStore implements InboxStore {
  MemoryInboxStore() : this._({}, {}, {}, null);

  MemoryInboxStore._(this.files, this.receipts, this._written, DateTime Function()? clock)
    : clock = clock ?? (() => DateTime.utc(2026, 12, 24, 10));

  /// A new store over what this one kept, as after a restart.
  MemoryInboxStore restarted({DateTime Function()? clock}) => MemoryInboxStore._(files, receipts, _written, clock);

  /// The inbox of each folder id.
  final Map<String, InboxContents> files;
  final Map<String, InboxReceipt> receipts;

  // How often each folder's inbox was written. The version comes from it and not
  // from the file, so one that was removed never brings an old version back.
  final Map<String, int> _written;
  final DateTime Function() clock;
  final List<InboxRequest> requests = [];

  /// Runs after the receipt is kept and before each write, with its request.
  void Function(InboxRequest request)? beforeWrite;

  /// Throws instead of the next write, as a stop before it does.
  bool stopBeforeWrite = false;

  /// Loses the answer of the next write, which lands.
  bool loseReply = false;

  /// The file can't be read.
  bool unreadable = false;

  int writes = 0;
  Future<void> _claim = Future.value();

  void put(String folderId, List<int> bytes) =>
      files[folderId] = (bytes: Uint8List.fromList(bytes), version: '${_written[folderId] = (_written[folderId] ?? 0) + 1}');

  @override
  Future<InboxOutcome> append(InboxRequest request) {
    requests.add(request);
    final mine = _claim.then((_) => _append(request));
    _claim = mine.then<void>((_) {}, onError: (_) {});
    return mine;
  }

  Future<InboxOutcome> _append(InboxRequest r) async {
    final id = '${r.connectionId}\n${r.entryId}';
    for (var tries = 0; tries < 5; tries++) {
      await null;
      final current = unreadable ? null : files[r.folderId];
      final others = [
        for (final e in receipts.entries)
          if (e.key != id) e.value,
      ];
      switch (nextInboxStep(r, receipt: receipts[id], others: others, current: current, now: clock())) {
        case InboxDone(:final outcome, :final landed):
          if (landed) receipts[id] = receipts[id]!.withProgress(InboxProgress.landed);
          return outcome;
        case InboxWrite(:final receipt, :final bytes, :final ifLanded, :final ifRefused):
          receipts[id] = receipt;
          beforeWrite?.call(r);
          if (stopBeforeWrite) {
            stopBeforeWrite = false;
            throw StateError('stopped');
          }
          if (files[r.folderId]?.version != receipt.version) {
            receipts[id] = ifRefused;
            continue;
          }
          put(r.folderId, bytes);
          writes++;
          if (loseReply) {
            loseReply = false;
            return InboxOutcome.unknown;
          }
          receipts[id] = ifLanded;
          return InboxOutcome.filed;
      }
    }
    // Every try was the first write of its receipt and was refused, so none was
    // written: a write sent again is refused once at most, and then decided.
    return InboxOutcome.notFiled;
  }
}
