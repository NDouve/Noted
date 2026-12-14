// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What an alias name already holds (0272): the id of the code, and whether
/// the app knows that code to be revoked. Only a revoked code's name is taken
/// without asking.
class AiAliasHolder {
  const AiAliasHolder({required this.codeId, required this.revoked});

  final String codeId;
  final bool revoked;
}

/// How a save of an alias ended: [message] is null when it was saved, else
/// what to tell the user.
class AiAliasOutcome {
  const AiAliasOutcome.saved() : message = null;
  const AiAliasOutcome.failed(String this.message);

  final String? message;

  bool get ok => message == null;
}

/// The offer the code dialog shows for a new code: *Save for a local AI as…*
/// (0272). The app builds it over its alias store; the code it saves is the
/// one the dialog shows.
class AiAliasOffer {
  const AiAliasOffer({required this.check, required this.save});

  /// What [name] holds now: null when it is free. The state of a code is looked
  /// up here, before the store's lock is taken.
  final Future<AiAliasHolder?> Function(String name) check;

  /// Saves the code under [name]. [seen] is what [check] found: under the lock
  /// the save only compares, so a name taken meanwhile is a failed save.
  final Future<AiAliasOutcome> Function(String name, AiAliasHolder? seen) save;
}
