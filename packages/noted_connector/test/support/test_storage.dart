// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_connector/src/local_storage.dart';
import 'package:noted_connector/src/storage.dart';
import 'package:noted_mcp/noted_mcp.dart';

import '../../../noted_mcp/test/support/memory_inbox_store.dart';

/// Real binder folders with inboxes in memory: what the client files is written
/// to no binder. Only tests have it.
final class TestStorage implements ConnectorStorage {
  TestStorage(this._local, this.memory);

  final LocalStorage _local;
  MemoryInboxStore memory;

  /// Runs after the folders were read, before the tools see them.
  Future<void> Function()? onRead;

  /// Every folder of a read, as [NotedLibrary] gets it.
  List<BinderFolder> last = const [];

  /// Runs before a filing's write asks whether it is still granted.
  void Function()? beforeCommit;

  @override
  String get kind => _local.kind;

  /// Runs while a request is on its way from its authentication to the tools.
  void Function()? beforeTools;

  bool _canFile = true;
  set canFile(bool value) => _canFile = value;

  @override
  String? get whyNoFiling => _canFile ? null : 'This version can\'t file yet.';

  @override
  bool get canFile {
    beforeTools?.call();
    return _canFile;
  }

  @override
  int refusals = 0;

  /// Whether the folders hold still for [discover].
  bool settled = true;

  @override
  Future<FoundBinders> discover() async {
    final found = await _local.discover();
    return FoundBinders(
      found.all,
      unreadable: found.unreadable,
      settled: found.settled && settled,
      note: found.note,
      areNames: found.areNames,
      labels: found.labels,
      removedLabels: found.removedLabels,
    );
  }

  @override
  Future<void> close() => _local.close();

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async {
    last = await _local.read(grants);
    await onRead?.call();
    return last;
  }

  @override
  InboxStore inbox(bool Function(InboxRequest request) stillGranted) {
    memory.beforeWrite = (request) {
      beforeCommit?.call();
      if (!stillGranted(request)) throw StateError('no longer granted');
    };
    return memory;
  }
}
