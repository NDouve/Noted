// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The encrypted box module for Noted.
library;

export 'src/encrypted_access.dart';
export 'src/encrypted_codec.dart';
export 'src/encrypted_module.dart'
    show
        EncryptedCommands,
        EncryptedModule,
        KekDeriver,
        encryptedHeaderHeight,
        encryptedHistoryEndedNotice,
        encryptedTextLostNotice;
export 'src/encrypted_passphrase.dart' show PassphraseAnswer, minPassphraseLength, showPassphraseDialog;
export 'src/key_session.dart';
export 'src/scope_references.dart';
export 'src/seal.dart' show DeriveRequest, SealException, SealFailure, rememberKeyName, textDigest, textHeldWhole;
