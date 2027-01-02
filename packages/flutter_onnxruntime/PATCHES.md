# Changes against upstream

This copy of [`flutter_onnxruntime`](https://github.com/masicai/flutter_onnxruntime) 1.9.0 (MIT) is compared here with the archive of
that version on pub.dev (checked 2026-12-31). Why it is vendored: [decision 0004](../../docs/decisions/0004-vendored-onnxruntime-plugin.md).
Every change to this folder adds or updates its line here, in the same commit.

- **generic**: useful to any user of the plugin, could be sent upstream. "Needs an option" means upstream would likely want it off by
  default or chosen by the caller.
- **ours**: a choice of this app.

Whether upstream has made some of these changes itself after 1.9.0 has not been checked; do that before sending anything.

## Fixes

| Change | Where | Class |
| --- | --- | --- |
| Ids of values and sessions are counters: time plus a random number repeated within one run with many outputs | `lib/web/flutter_onnxruntime_web_plugin.dart` | generic |
| `WEB_GPU` is offered only when the browser gives an adapter, and the reason is logged otherwise | `lib/web/flutter_onnxruntime_web_plugin.dart` | generic |
| The session map is locked for lookups only; each session has its own run lock, so compiling or running one does not hold up the others | `linux/src/session_manager.{h,cc}` | generic |
| Sessions are created off the UI thread on Android; create, run and close on Linux and Windows | `FlutterOnnxruntimePlugin.kt`, `linux/src/worker.h`, `windows/src/apart.h`, both plugin sources | generic |

## Features

| Change | Where | Class |
| --- | --- | --- |
| `freeDimensions`: fixed sizes for a model's free input dimensions (Android, iOS, macOS; on Apple through an ObjC++ helper with a vendored internal header that must match the pinned ONNX Runtime) | `OrtSessionOptions`, `FlutterOnnxruntimePlugin.{kt,swift}`, `SessionOptionsHelper.{h,mm}`, `vendor/ort_session_internal.h` | generic |
| `providerOptions` passed to the provider (CoreML, QNN, MIGraphX, DirectML `device_id`) and `logSeverityLevel` (iOS, macOS) | Dart options and the native plugins | generic |
| `profile` and `endProfiling`: time and kernels per provider (Android) | `ort_session.dart`, platform interface, `FlutterOnnxruntimePlugin.kt` | generic |
| `lowPriority` and `ownThread`: a session that runs at the lowest priority, or on a thread of its own | Dart options, `worker.h`, `apart.h`, the native plugins | generic, needs tests upstream can run |
| MIGraphX (with a compiled-model cache) and OpenVINO providers on Linux | `ort_provider.dart`, `linux/src/flutter_onnxruntime_plugin.cc` | generic |
| DirectML provider on Windows | `windows/flutter_onnxruntime_plugin.cpp`, `windows/src/ort_runtime.{h,cc}` | generic |
| Runtime packs: `getRuntimeInfo` and `chooseRuntime`, another `libonnxruntime.so` / `onnxruntime.dll` opened at the next start (environment variable or a file in the user's config folder) | `linux/src/ort_runtime.{h,cc}`, `windows/src/ort_runtime.{h,cc}`, Dart API | generic, needs an option: it loads a library named by a file |
| `OrtSession.onRun`: told when any run starts and ends | `lib/src/ort_session.dart` | ours |
| Windows on arm64 | `windows/CMakeLists.txt` | generic |
| Linux and Windows downloads are checked against SHA-256; `ONNXRUNTIME_URL` and `ONNXRUNTIME_SHA256` name another archive | both `CMakeLists.txt` | generic |

## Choices of this app

| Change | Where | Class |
| --- | --- | --- |
| Telemetry of ONNX Runtime is turned off on every platform, with no way to turn it on | the native plugins, `windows/src/session_manager.cc`, `linux/src/session_manager.cc` | ours (an option would be generic) |
| NNAPI is added with `USE_FP16`, so fp32 models may run in fp16 | `FlutterOnnxruntimePlugin.kt` | ours (needs an option: it changes results) |
| Android builds for arm64 only take `onnxruntime-android-qnn` | `android/build.gradle` | ours: the build's target silently changes the library |
| ONNX Runtime 1.28.0 on Linux and Windows (upstream: 1.28.3) | both `CMakeLists.txt`, `README.md` | ours |
| Swift package fork tag 1.28.1 (same binary, without the unused extensions target) | `ios`, `macos` `Package.swift` | ours until upstream pins it |

## Vendoring

| Change | Class |
| --- | --- |
| `example/` and `doc/` are left out, so the upstream integration tests are not run here | ours |
| `analysis_options.yaml` excludes the native and build folders | ours |
| `test/flutter_onnxruntime_test.dart`: the Dart side against a fake native side | generic |

## Updating

Fetch the new version's archive, compare it with the one named above and with this folder, carry each row over (or delete it, when
upstream has it), re-diff `vendor/ort_session_internal.h` against the pinned ONNX Runtime and update the checksums.
