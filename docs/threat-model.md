# Threat model

Who might attack, what they can reach, and which mechanism answers it. The mechanisms are described in [volume 03 (security, locking and isolation)](architecture/03-security-and-locking.md); what leaves the device at all is in [privacy.md](privacy.md).

## What is protected
- The content of notes, and more strongly the content of locked notes.
- The secrets the app keeps: account passwords and tokens, sync keys, the data keys of locked notes.
- The device itself, from what arrives in a file, a web page or an extension.

## What the app relies on
- The operating system keeps other users and programs out of the app's data and keystore. Notes that are not locked are stored as they are.
- The app, the device and the person's other paired devices are not under an attacker's control.
- The cryptography libraries and the platform keystores work as documented.

## Attackers

| Who | What they can reach | What answers it | Volume 03 |
| --- | --- | --- | --- |
| Someone who gets a copy of the app's files | Database, pictures, PDFs, encrypted copies | Locked notes are encrypted under a key of their own, which only the passcode or passphrase (or the keystore) opens; closing purges and wipes the plain content | [Encryption](architecture/03-security-and-locking.md#1-envelope-encryption--key-derivation-libcorelock_cryptodart-libdevicesyncsealed_lockdart), [sealing](architecture/03-security-and-locking.md#3-sealing-content-purge--disk-wiping-libdatalock_repositorydart) |
| Someone who gets a backup file | The exported library | Encrypted library backups (`BackupSeal`); locked notes are in it only as their sealed lock | [Boundary matrix](architecture/03-security-and-locking.md#6-cross-cutting-security-boundary-matrix), [backup isolation](architecture/03-security-and-locking.md#4-opennotescopy--backup-isolation-libdataopen_notes_copydart) |
| A cloud storage provider, or someone with the account | The files of folder sync | Files are sealed with the sync key and bound to their path; old states offered again are refused | [Boundary matrix](architecture/03-security-and-locking.md#6-cross-cutting-security-boundary-matrix) |
| A signalling or relay server, or someone on the network | Connection set-up, traffic, addresses, sizes and times | Device sync and live sessions are encrypted end to end; the server relays what it cannot read (a readable Notation Server account is the exception, by choice) | [Decision 0006](decisions/0006-blind-server.md) |
| A device that was lost or should no longer belong | What it had already synced; the sync, as long as it is trusted | Removing the device; approvals that passed through a removed device are frozen | [Boundary matrix](architecture/03-security-and-locking.md#6-cross-cutting-security-boundary-matrix) |
| Someone invited into a live session or given a shared note | What was shared with them | Only what is shared is sent. What they received stays with them | [privacy.md](privacy.md) |
| The maker of a file that is imported | The parsers of archives, note files, PDFs and media | Size and count limits, path checks, checksums; hostile-input tests | [Boundary matrix](architecture/03-security-and-locking.md#6-cross-cutting-security-boundary-matrix) |
| A web address or page | Requests the app makes for it | Public addresses only, pinned and checked at every redirect | [Boundary matrix](architecture/03-security-and-locking.md#6-cross-cutting-security-boundary-matrix) |
| An extension | What its permissions allow | A separate interpreter without files, network or DOM; limits on time and memory; permissions granted one by one; signed store entries | [Boundary matrix](architecture/03-security-and-locking.md#6-cross-cutting-security-boundary-matrix) |
| Another program on the computer, or a web page in a browser | The local MCP server, when it is on | Loopback only, `Host` and `Origin` checked, a token, rate limits, approval for destructive tools, locked notes refused | [Boundary matrix](architecture/03-security-and-locking.md#6-cross-cutting-security-boundary-matrix) |

## Out of scope
- Malware or an administrator on the device while the app runs.
- Someone who has the person's passcode or passphrase, or an unlocked device.
- The services a person chooses to send data to (an AI provider, a calendar server), once it has arrived there.
