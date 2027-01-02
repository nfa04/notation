// Dynamic ONNX Runtime selection and DirectML provider loading on Windows.
//
// Mirrors linux/src/ort_runtime.h: the bundled onnxruntime.dll runs on the CPU only. A runtime pack
// (a folder containing onnxruntime.dll and sibling DirectML.dll / provider DLLs) can be selected via
// FLUTTER_ONNXRUNTIME_LIBRARY or %LOCALAPPDATA%\flutter_onnxruntime\library for the next start.
#pragma once

#include <onnxruntime_cxx_api.h>

#include <string>

namespace ort_runtime {

/// Loads the selected runtime (or falls back to the bundled onnxruntime.dll) once and initializes Ort::InitApi.
void init();

/// Path of the dynamically loaded runtime DLL, or "" when using the bundled runtime.
std::string activePath();

/// Why the chosen runtime pack could not be loaded ("" when none was chosen or loading succeeded).
std::string loadError();

/// Version string reported by the active ONNX Runtime (for example "1.28.0").
std::string version();

/// Saves the path of an onnxruntime.dll for the next start, or "" to revert to the bundled runtime.
/// Returns "" on success or an error message on failure.
std::string chooseForNextStart(const std::string &path);

/// Path saved for the next start ("" when using the bundled runtime).
std::string chosenForNextStart();

/// Appends the DirectML execution provider to [options] on [device_id] using the active runtime DLL.
/// Returns true on success; otherwise writes a descriptive message into [error_out].
bool appendDirectML(OrtSessionOptions *options, int device_id, std::string &error_out);

} // namespace ort_runtime
