# Decision records

One short page for each choice that shapes the code: context, decision, alternatives, consequences, status. The reasons are taken from code comments, commit messages and the docs; where none was written down, the record says "reason not recorded". These records were written after the fact, on 2026-12-31.

A record is not edited to say something else: a choice that is replaced gets a new record, and the old one is marked as superseded.

| Record | Decision |
| --- | --- |
| [0001](0001-note-level-versions.md) | Notes, folders, graphs and settings are versioned with a hybrid logical clock |
| [0002](0002-one-sqlite-file.md) | One SQLite database file |
| [0003](0003-locked-note-unpacked-while-open.md) | A locked note is unpacked into the database while it is open |
| [0004](0004-vendored-onnxruntime-plugin.md) | The ONNX Runtime plugin is vendored and changed |
| [0005](0005-own-audio-decoders.md) | Audio is decoded by the project's own Dart package |
| [0006](0006-blind-server.md) | A sealed server account: the server relays and stores what it cannot read |
| [0007](0007-no-state-management-framework.md) | No state-management framework |
| [0008](0008-block-editor.md) | The written document has its own block editor |
| [0009](0009-incremental-pdf-overlay.md) | PDF export appends to the original file |
| [0010](0010-documents-stay-in-settings.md) | What a person made stays in the settings table, declared by kind |
| [0011](0011-passcode-strength.md) | A passcode lock is protected by the secret alone, which has a minimum length |
| [0012](0012-no-platform-audio-decoders.md) | No platform audio decoders; limits on what a file may claim |
| [0013](0013-aead.md) | New formats use XChaCha20-Poly1305; AES-GCM stays for the formats that exist |
| [0014](0014-app-services-is-a-service-locator.md) | `AppServices` is a service locator, and stays one |
| [0015](0015-one-database-file-stays.md) | The index and sync tables stay in the one database file |
| [0016](0016-one-merge-no-element-versions.md) | Sync and history merge the same way; strokes and boxes have no versions of their own |
| [0017](0017-open-locked-note-in-the-database.md) | An open locked note stays in the database |
| [0018](0018-directories-with-an-allow-list-not-packages.md) | Parts of `lib/` are directories with an allow list, not packages |
