# 0008: An own block editor for the written document

**Status:** accepted.

## Context
A single `TextField` cannot keep keystrokes within 50 ms in a long document: at 140 KB its layout alone took 44 ms on a fast desktop, with no code of the app.

## Decision
`BlockEditor` (`lib/block_editor/`) lays out the document line by line and only builds what is visible. `LiveMarkdownController` stays the one source of truth for the text.

## Alternatives
- One `TextField` over the whole document (measured above).
- Others: none recorded.

## Consequences
- What `TextField` would give has to be written and kept here: input through a window of text around the cursor, selection, gestures and moves.
- Text input behaviour of each platform has to be checked by the project itself.

Sources: [volume 04](../architecture/04-canvas-editors-and-markdown.md), `lib/block_editor/`.
