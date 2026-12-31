# 0006: A server that cannot read sealed accounts

**Status:** accepted.

## Context
People who run a Notation Server, or trust somebody who does, can sync and work together through it. Not all of them want that server to be able to read their notes.

## Decision
An account is **sealed** ("blind") or **readable** ("transparent"). The password never leaves the device; keys are derived from it there. For a sealed account the server stores and relays ciphertext, and live rooms are sequencing relays under a key the server does not have. For a readable account the server hosts the live session itself.

## Alternatives
- Readable accounts only, or sealed accounts only. Why both are offered: reason not recorded.

## Consequences
- What needs the content (hosting a session, merging) has to be done by a device in a sealed account.
- The server still keeps the user name, device names, times, and file names and sizes ([privacy.md](../privacy.md)).
- There are two kinds of live room to build and test.

Sources: [notation-server-sign-in.md](../notation-server-sign-in.md), `lib/collab/server_room.dart`, [privacy.md](../privacy.md).
