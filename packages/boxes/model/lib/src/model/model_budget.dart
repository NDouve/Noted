// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The memory of all loaded models (design sections 4 and 7). Each box holds
/// its renderer through a share: the one in Focus view comes first, then the
/// one selected last.
final class ModelBudget {
  ModelBudget(this.limit);

  /// The most bytes of all loaded models together.
  final int limit;

  /// The shares, the one selected longest ago first.
  final List<ModelShare> _shares = [];

  int get heldBytes => _shares.fold(0, (sum, share) => sum + share.heldBytes);

  /// A share for one box. [onEvicted] lets go of its model, whose room another
  /// needs; [onRoom] says that room came free.
  ModelShare share({required void Function() onEvicted, void Function()? onRoom}) {
    final share = ModelShare._(this, onEvicted, onRoom);
    _shares.add(share);
    return share;
  }

  void _freed(ModelShare by) {
    for (final share in [..._shares]) {
      if (!identical(share, by)) share._onRoom?.call();
    }
  }
}

/// One box's part of the budget.
final class ModelShare {
  ModelShare._(this._budget, this._onEvicted, this._onRoom);

  final ModelBudget _budget;
  final void Function() _onEvicted;
  final void Function()? _onRoom;

  int heldBytes = 0;

  /// Whether the box is in Focus view.
  bool isFocused = false;

  /// Whether an edit of the box waits for its picture: the model stays.
  bool Function()? isWaiting;

  /// The box was selected, or opened: it is the last one now.
  void touch() => _budget._shares
    ..remove(this)
    ..add(this);

  /// Holds [bytes], or says false and holds nothing. Room is taken from boxes
  /// selected before this one, and in Focus view from any that isn't. Nothing
  /// is taken away unless that makes it fit.
  bool take(int bytes) {
    heldBytes = 0;
    var over = _budget.heldBytes + bytes - _budget.limit;
    final victims = <ModelShare>[];
    final own = _budget._shares.indexOf(this);
    for (final (index, share) in _budget._shares.indexed) {
      if (over <= 0) break;
      if (identical(share, this) || share.isFocused || (share.isWaiting?.call() ?? false) || share.heldBytes == 0 || (!isFocused && index > own)) continue;
      victims.add(share);
      over -= share.heldBytes;
    }
    if (over > 0) return false;
    for (final share in victims) {
      share.heldBytes = 0;
    }
    heldBytes = bytes;
    for (final share in victims) {
      share._onEvicted();
    }
    return true;
  }

  void release() {
    if (heldBytes == 0) return;
    heldBytes = 0;
    _budget._freed(this);
  }

  void dispose() {
    final had = heldBytes > 0;
    heldBytes = 0;
    _budget._shares.remove(this);
    if (had) _budget._freed(this);
  }
}
