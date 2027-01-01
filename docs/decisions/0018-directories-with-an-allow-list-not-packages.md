# 0018: Parts of `lib/` are directories with an allow list, not packages

**Status:** accepted.

## Context
A package would have the compiler refuse an import that goes the wrong way. The candidates are the plain parts of `lib/` (core, maths,
diagrams, the parsers of citations, spelling).

## Decision
No new packages. The directories stay, checked by tests:

- `test/layer_imports_test.dart` and its allow list `test/layer_edges.txt` refuse a new import from one directory to another, which is
  most of what a package boundary would do.
- `test/pure_parts_test.dart` keeps the plain parts without Flutter widgets and with a short list of packages, which is what a
  package's `pubspec.yaml` would add.

A package costs its own `pubspec.yaml`, resolution and CI step, and the checks of texts, layers, looks and the inventory read `lib/`
only, so they would stop seeing what moved. The packages there are (`notation_content`, `pdf_overlay`, `pure_audio`) each have a use
outside the app or stand on their own.

## What would change it
A second program that needs one of these parts (as a server needs `notation_content`), or a part whose build or tests should run
without Flutter.
