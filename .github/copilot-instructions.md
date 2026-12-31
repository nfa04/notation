# Copilot Instructions

Read and follow all rules in [AGENTS.md](../AGENTS.md).

**Mandatory rule on every change:** Whenever you modify code, database schema, APIs, protocols, UI shell, platform runners, tooling, or CI workflows, update the corresponding documentation under `docs/` (see the mapping table in `AGENTS.md`) and any affected Mermaid UML diagrams in the same change. Do not run `dart format` on existing files, add German translations in `lib/l10n/german.dart` for user-facing strings, follow `DESIGN.md` (use `Symbols.*`, never `Icons.*`), and preserve `test/layer_imports_test.dart` and `test/core_imports_test.dart`.
