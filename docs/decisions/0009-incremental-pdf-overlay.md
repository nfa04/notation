# 0009: PDF export appends to the original file

**Status:** accepted.

## Context
An exported note on an imported PDF has to contain the PDF and what was added to it.

## Decision
`pdf_overlay/`, plain Dart: the output is the original file byte for byte, followed by an incremental update in which each page draws the added content as a form object.

Recorded reasons: the original page content is not touched (text stays selectable, vectors stay vectors), there is no image work that would freeze the interface, the file grows only by what was added, and it works on every platform, the browser included. The addition is page content and not an annotation, so that viewers that skip annotations draw it too.

## Alternatives
- Rasterising the pages (what it replaced).
- A Stamp annotation (an earlier version; some viewers left it out).

## Consequences
- The added content cannot be told apart from the page's own, and annotation tools do not list it.
- The project maintains a PDF reader for cross-reference data. Encrypted and damaged files are refused and need another way out.
- Signed PDFs stay valid for the signed revision but are reported as changed after signing.

Sources: `pdf_overlay/README.md`, [volume 05](../architecture/05-pdf-overlay-import-export.md).
