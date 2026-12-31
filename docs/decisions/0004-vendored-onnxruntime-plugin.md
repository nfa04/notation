# 0004: A vendored ONNX Runtime plugin

**Status:** accepted.

## Context
The models run through `flutter_onnxruntime`. The published plugin did not do everything the app needs on its platforms.

## Decision
The plugin lives in `packages/flutter_onnxruntime/` and overrides the published one (`dependency_overrides`). On iOS and macOS it uses a fork of the ONNX Runtime Swift package, pinned exactly.

Recorded reasons:
- The web side made ids that could repeat.
- Microsoft's Swift package had no 1.28 tag, and its binary format was rejected by App Store Connect; an unused target of it also broke clean resolves.
- Downloads fall back to a mirror, checked against SHA-256, for when the release downloads are not there.
- The app's own needs on Linux, Windows and Android (runtime packs, locale, worker threads, QNN): see [volume 06](../architecture/06-ai-llm-rag-and-agents.md).

## Alternatives
- The published plugin unchanged.
- Others: none recorded.

## Consequences
- Every change against upstream is listed in [`packages/flutter_onnxruntime/PATCHES.md`](../../packages/flutter_onnxruntime/PATCHES.md), with whether it could be sent upstream.
- Updating ONNX Runtime means merging upstream changes and updating checksums and pins by hand.
- The vendored headers on Apple platforms have to match the pinned package.
- The Swift fork is to be dropped once upstream fixes its artifact format.

Sources: `pubspec.yaml`, `packages/flutter_onnxruntime/ios/flutter_onnxruntime/Package.swift`.
