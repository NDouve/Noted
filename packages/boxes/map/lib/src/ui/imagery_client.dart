// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// How one tile is asked for.
library;

import 'dart:typed_data';

import 'imagery_address.dart';

/// Asks the service for tiles. It doesn't queue, cache or retry.
abstract interface class TileClient {
  TileRequest get(TileAddress address);

  /// Ends every connection.
  void close();
}

/// One request under way.
abstract interface class TileRequest {
  /// Always completes, with [TileMissing] after [abort]. Never an error.
  Future<TileReply> get reply;

  /// Stops the request: nothing more is sent or read.
  void abort();
}

sealed class TileReply {
  const TileReply();
}

final class TileBytes extends TileReply {
  const TileBytes(this.bytes, {required this.keep});

  final Uint8List bytes;

  /// How long the bytes may be kept, zero for not at all.
  final Duration keep;
}

/// The service asks for no more requests for a while (429, 503).
final class TileBusy extends TileReply {
  const TileBusy(this.wait);

  final Duration wait;
}

/// No tile: an error, a refusal or a timeout. The reason isn't kept, so that
/// no address reaches a log.
final class TileMissing extends TileReply {
  const TileMissing({this.isAbsent = false});

  /// The service answered that it has no tile there (404).
  final bool isAbsent;
}
