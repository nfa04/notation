# 0016: One merge for sync and history; elements have no versions of their own

**Status:** accepted. [0001](0001-note-level-versions.md) stays valid.

## Context
A note changed on two devices is merged three ways, from a base both had. Without versions on single strokes and boxes the base is what tells which side changed what.

## Decision
The elements are merged by `threeWay` (`notation_content`), for the sync as for the history. `NoteMerge` keeps what concerns the file: which side is built on, the PDF and sounds, properties, AI results, ink readings and pictures. Both are brought to the same page numbers first (`alignPages`). The sync uses the base agreed with the other device, or else the one still kept of the latest version both grew from. No versions or tombstones per element, no schema change, no change to the note file or the base.

## Later, if the base proves not enough
Versions and tombstones per element as an entry of the note file that declares itself stale (it carries the digest of what it describes, so an app that does not know it cannot leave it wrong), filled by comparing at save, strokes first. Not columns on the element rows. The model of `field_merge` carries over; its code does not serve note content (the loser is dropped, texts are not merged, keys depend on page numbers, removals are capped, large values would be hashed as JSON).

## Not done
- An event log as the history.
- Keeping the state of the text CRDT.
- One undo model for editor, assistant and automations.
- Changing how two equal HLC versions are ordered, or the triggers that set them.
- Doing without `sync_bases`.

## Consequences
- A note from a PDF whose pages were changed on one side is not brought to common page numbers: matching PDF pages needs the base's PDF files, which the base does not keep. It would take page prints kept beside the base (a new table).
- Where the base is gone, the newer note is taken and the other kept as a copy.
