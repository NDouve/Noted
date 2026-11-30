// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// Web spike stub of exclusive_move_native.dart.

import 'dart:io' show FileSystemException;

import 'folder_walk.dart';
import 'stored_read.dart' show DownloadAsk;

enum MoveOutcome { moved, targetExists, busy, cannotRename }

enum MoveStrategy { native, linuxSyscall, lstatRename }

MoveStrategy? debugMoveStrategy;
int? debugNoReplaceErrno;
int? Function(String path)? debugMoveVolumeOf;

Future<MoveOutcome> moveExclusive(
  String from,
  String to, {
  void Function()? beforeOsCall,
  List<String> alsoMoved = const [],
  DownloadAsk? ask,
  FolderWalk? walk,
}) async => throw FileSystemException('Exclusive move is not supported here', to);

MoveOutcome moveExclusiveUncoordinated(
  String from,
  String to, {
  void Function()? beforeOsCall,
}) => throw FileSystemException('Exclusive move is not supported here', to);

MoveOutcome moveOutcomeForErrorCode(int code, {bool? windows}) =>
    MoveOutcome.busy;

void useRenamePublishOnAndroid() {}
bool publishByRename(String from, String to, void Function()? hook) =>
    throw FileSystemException('Not supported here', to);

enum PlaceholderState { notPlaceholder, placeholder, unknown }

PlaceholderState placeholderState(String path) => PlaceholderState.unknown;

final class SyncRoot {
  const SyncRoot(this.volume, this.rootId);
  final int volume;
  final int rootId;

  @override
  bool operator ==(Object other) =>
      other is SyncRoot && other.volume == volume && other.rootId == rootId;

  @override
  int get hashCode => Object.hash(volume, rootId);
}

SyncRoot? syncRootOf(String path) => null;
