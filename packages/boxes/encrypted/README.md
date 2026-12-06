# noted_box_encrypted

The encrypted box (`noted.encrypted`): a note whose content exists as
plaintext only in its own unlocked editor (decisions 0009, 0010, 0029).

- `lib/src/encrypted_codec.dart`: the data side, no cryptography.
  `{"scope", "kdf", "kid", "wrap", "body"?}`; unknown keys are kept as
  written. The snapshot is always `Encrypted box`. `merge` combines a rewrap
  on one side with an edit on the other without decrypting.
- `lib/src/seal.dart`: XChaCha20-Poly1305 (`DartXchacha20.poly1305Aead`) and
  Argon2id (`DartArgon2id`) from `cryptography` 2.9.0. The scope's KEK
  wraps each box's random data key; the body is padded to 256 bytes.
- `lib/src/key_session.dart`: the scope KEKs of this run, emptied by lock all.
- `lib/src/scope_references.dart`: one box per scope, so a new box joins the
  scope's passphrase and salt.
- `lib/src/encrypted_access.dart`: `EncryptedBoxAccess`, what the app
  implements (scopes, secure storage, biometrics, secure copy, lock all). Not
  part of the Box API.
- `lib/src/encrypted_module.dart`: the widgets and commands
  (`noted.encrypted.insert`, `noted.encrypted.lockAll`,
  `noted.encrypted.forget`). The unlocked box shows the note module's editor
  (`NoteEditorView`); its commits are sealed before they reach the page.
