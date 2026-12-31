# 0001: Versions per note, from a hybrid logical clock

**Status:** accepted.

## Context
Devices change the same notes while apart. Sync has to say which state is newer without a server that orders the changes. Versions used to be plain times, so a device whose clock ran fast won.

## Decision
A note, folder, graph or setting has one integer version from a hybrid logical clock (`Hlc`): milliseconds times 2048 plus a counter. Triggers move it when `updated_at` is written. A note changed on two devices is merged three ways against the version they last agreed on, element by element.

## Alternatives
- Plain times (what it replaced, schema 67).
- Others: none recorded.

## Consequences
- The number stays a plain `int`, below 2^53 until 2109, so browsers hold it and older devices read its time part.
- The tiebreak between equal versions (the device id) is outside the number, at the place where the two are compared.
- A version more than a day ahead of the local clock is not built on.
- Every writer of content has to move the version with it (see "Cross-Subsystem Invariants" in [architecture.md](../architecture.md)).

Sources: `lib/core/hlc.dart`, commit `5893b327`, [volume 09](../architecture/09-sync-collab-cloud-calendar.md).
