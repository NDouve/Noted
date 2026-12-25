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

  @override
  bool get canFile => true;

  @override
  Future<List<FoundBinder>> discover() => _local.discover();

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async {
    last = await _local.read(grants);
    await onRead?.call();
    return last;
  }

  @override
  InboxStore inbox(bool Function(InboxRequest request) stillGranted) {
    memory.beforeWrite = () {
      beforeCommit?.call();
      if (!stillGranted(memory.requests.last)) throw StateError('no longer granted');
    };
    return memory;
  }
}
