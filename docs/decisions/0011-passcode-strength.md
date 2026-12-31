# 0011 - What protects a passcode lock

Status: accepted (2026-12-31)

## Context

A locked note is encrypted under a random data key, and that key is wrapped under a key made from the passcode or passphrase. A locked note travels: by device sync, through a cloud folder and in backups. It has to open wherever it arrives for a person who knows the secret.

## Decision

New and changed passcodes have at least 6 characters, new and changed passphrases at least 8. Opening never checks the length, so a lock made with a shorter secret goes on opening. The dialog says what a passcode holds against and suggests eight letters and digits or more.

The key stays a matter of the secret alone: nothing kept in a device's keystore is mixed into it.

A lock made outside a browser uses Argon2id with 46 MiB and 2 passes (19 MiB before), and an older one is raised when its secret is entered. The value is the same for every such device: a lock has to open wherever it arrives. A browser computes in Dart alone and keeps 19 MiB.

## Alternatives

| | Longer secrets and a dearer key function (chosen) | A second secret from the keystore, shared by paired devices |
| --- | --- | --- |
| Locks that exist | Open as before | Open as before, moved to a new format when opened |
| Devices on an earlier version | Open the lock | Cannot open the new format |
| Restoring a backup on a new device | The passcode is enough | Also needs one of the person's devices, or the recovery key together with the cloud folder |
| Lost or reset keystore, the web | No effect | No lock can be made or opened without the second secret |
| A copy of the files without the person's devices | Protected by the length of the secret | Protected also when the secret is short |

The second secret was not chosen: a person who knows the passcode could find the note closed for a reason they cannot see, such as a new phone and nothing but a backup. The profile secret could not serve as it, since it changes when a device is taken out and goes when a device leaves the profile.

It is not built as an option either. If it is, it has to be asked for per note, off by default, and say before locking that a backup alone does not open the note.

## Consequences

The protection of a locked note rests on what the person chooses. Secrets made before this decision keep their length until the person changes them.
