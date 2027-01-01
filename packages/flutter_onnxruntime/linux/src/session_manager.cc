// Copyright (c) MASIC AI
// All rights reserved.
//
// This source code is licensed under the license found in the
// LICENSE file in the root directory of this source tree.

#include "session_manager.h"
#include "ort_runtime.h"
#include <cstdlib>
#include <iostream>
#include <locale.h>

namespace {

// onnx <= 1.22 parses operator function bodies (e.g. HardSwish) from their text form with
// locale-dependent std::stof. GTK sets the process locale from the user's environment, so under
// comma-decimal locales (de_DE, fr_FR, ...) fractional constants such as HardSwish's alpha = 1/6
// silently parse as 0 and the operator returns all zeros (issue #73, onnx/onnx#8111). Switch
// LC_NUMERIC to "C" around the two calls that trigger that parsing: creation of the process's first
// Ort::Env, which registers the operator schemas, and session construction, where context-dependent
// bodies (LayerNormalization, Gelu, ...) are parsed. uselocale is thread-local, so the host app's
// global locale is untouched.
//
// Only schemas this plugin registers are protected: native code that creates an Ort::Env first must
// be locale-safe on its own. Keep the guard even once onnx ships the upstream fix —
// USE_SYSTEM_ONNXRUNTIME defaults to ON, so the onnx version behind the plugin is not pinned here.
class ScopedCLocale {
public:
  ScopedCLocale() : c_locale_(newlocale(LC_NUMERIC_MASK, "C", (locale_t)0)) {
    if (c_locale_ != (locale_t)0) {
      previous_ = uselocale(c_locale_);
    } else {
      // A silently degraded guard is indistinguishable from the unfixed build, so leave a trace.
      std::cerr << "flutter_onnxruntime: newlocale(\"C\") failed; ONNX operator constants may parse "
                   "incorrectly under the current locale (issue #73)"
                << std::endl;
    }
  }
  ~ScopedCLocale() {
    if (previous_ != (locale_t)0) {
      uselocale(previous_);
    }
    if (c_locale_ != (locale_t)0) {
      freelocale(c_locale_);
    }
  }

  // Owns a locale_t; a copy would double-freelocale it.
  ScopedCLocale(const ScopedCLocale &) = delete;
  ScopedCLocale &operator=(const ScopedCLocale &) = delete;

private:
  locale_t c_locale_;
  locale_t previous_ = (locale_t)0;
};

Ort::Env createOrtEnv() {
  // ONNX Runtime after 1.28 sends usage data to Microsoft from Linux too, unless this variable is set before the first environment is
  // made; the app promises that nothing about its use is collected. A runtime pack the person chose may be such a version already.
  setenv("ORT_DISABLE_TELEMETRY", "1", 1);
  ort_runtime::init(); // which ONNX Runtime (the bundled one or a pack) has to be settled before the first call into it
  ScopedCLocale locale_guard;
  return Ort::Env(ORT_LOGGING_LEVEL_WARNING, "FlutterOnnxRuntime");
}

} // namespace

SessionManager::SessionManager() : next_session_id_(1), env_(createOrtEnv()) {
  // Initialize ONNX Runtime environment in constructor
}

SessionManager::~SessionManager() {
  // Clear all sessions
  {
    std::lock_guard<std::mutex> lock(mutex_);
    sessions_.clear();
  }
  // With a runtime pack the environment is left alive: destroying it unloads the provider libraries, and the HIP / CUDA runtimes
  // they brought still have exit handlers that then call into code that is gone (a segmentation fault as the app closes). The
  // process is ending, the operating system takes the memory back.
  if (!ort_runtime::activePath().empty()) (void)env_.release();
}

std::string SessionManager::createSession(const char *model_path, const Ort::SessionOptions &session_options) {
  ScopedCLocale locale_guard;

  try {
    // Made without the map locked: compiling a model can take minutes and must not hold up the other sessions
    auto session_info = std::make_shared<SessionInfo>();
    session_info->session = std::make_unique<Ort::Session>(env_, model_path, session_options);

    Ort::AllocatorWithDefaultOptions allocator;
    size_t num_inputs = session_info->session->GetInputCount();
    for (size_t i = 0; i < num_inputs; i++) {
      auto input_name = session_info->session->GetInputNameAllocated(i, allocator);
      session_info->input_names.push_back(std::string(input_name.get()));
    }
    size_t num_outputs = session_info->session->GetOutputCount();
    for (size_t i = 0; i < num_outputs; i++) {
      auto output_name = session_info->session->GetOutputNameAllocated(i, allocator);
      session_info->output_names.push_back(std::string(output_name.get()));
    }

    std::lock_guard<std::mutex> lock(mutex_);
    std::string session_id = generateSessionId();
    sessions_[session_id] = std::move(session_info);
    return session_id;
  } catch (const Ort::Exception &e) {
    std::cerr << "ONNX Runtime Error: " << e.what() << std::endl;
    throw e;
  } catch (const std::exception &e) {
    std::cerr << "Error: " << e.what() << std::endl;
    throw e;
  }
}

std::shared_ptr<SessionInfo> SessionManager::find(const std::string &session_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = sessions_.find(session_id);
  return it != sessions_.end() ? it->second : nullptr;
}

bool SessionManager::closeSession(const std::string &session_id) {
  std::shared_ptr<SessionInfo> info;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = sessions_.find(session_id);
    if (it == sessions_.end()) return false;
    info = std::move(it->second);
    sessions_.erase(it);
  }
  // Waits for this session's run that is going on (and for nothing else), then frees the session
  std::lock_guard<std::mutex> run_lock(info->run_mutex);
  info->session.reset();
  return true;
}

std::string SessionManager::endProfiling(const std::string &session_id) {
  auto info = find(session_id);
  if (!info) {
    throw Ort::Exception("Session not found", ORT_INVALID_ARGUMENT);
  }
  std::lock_guard<std::mutex> run_lock(info->run_mutex);
  Ort::Session *session = info->session.get();
  if (!session) {
    throw Ort::Exception("Session is invalid", ORT_INVALID_ARGUMENT);
  }
  Ort::AllocatorWithDefaultOptions allocator;
  auto profile_path = session->EndProfilingAllocated(allocator);
  return profile_path ? std::string(profile_path.get()) : std::string();
}

bool SessionManager::hasSession(const std::string &session_id) {
  std::lock_guard<std::mutex> lock(mutex_);
  return sessions_.find(session_id) != sessions_.end();
}

std::vector<std::string> SessionManager::getInputNames(const std::string &session_id) {

  auto info = find(session_id);
  return info ? info->input_names : std::vector<std::string>{};
}

std::vector<std::string> SessionManager::getOutputNames(const std::string &session_id) {

  auto info = find(session_id);
  return info ? info->output_names : std::vector<std::string>{};
}

std::string SessionManager::generateSessionId() { return "session_" + std::to_string(next_session_id_++); }

// Get element type string helper
const char *SessionManager::getElementTypeString(ONNXTensorElementDataType element_type) {
  switch (element_type) {
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT:
    return "float32";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT8:
    return "uint8";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT8:
    return "int8";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT16:
    return "uint16";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT16:
    return "int16";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32:
    return "int32";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64:
    return "int64";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_STRING:
    return "string";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL:
    return "bool";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT16:
    return "float16";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_DOUBLE:
    return "float64";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT32:
    return "uint32";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT64:
    return "uint64";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_COMPLEX64:
    return "complex64";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_COMPLEX128:
    return "complex128";
  case ONNX_TENSOR_ELEMENT_DATA_TYPE_BFLOAT16:
    return "bfloat16";
  default:
    return "unknown";
  }
}

// Get model metadata
ModelMetadata SessionManager::getModelMetadata(const std::string &session_id) {
  ModelMetadata metadata{};

  auto info_ptr = find(session_id);
  if (info_ptr) {
    std::lock_guard<std::mutex> run_lock(info_ptr->run_mutex);
    try {
      Ort::Session *session = info_ptr->session.get();
      if (session) {
        // Get model metadata
        Ort::ModelMetadata model_metadata = session->GetModelMetadata();
        Ort::AllocatorWithDefaultOptions allocator;

        // Extract metadata details
        auto producer_name = model_metadata.GetProducerNameAllocated(allocator);
        auto graph_name = model_metadata.GetGraphNameAllocated(allocator);
        auto domain = model_metadata.GetDomainAllocated(allocator);
        auto description = model_metadata.GetDescriptionAllocated(allocator);

        metadata.producer_name = producer_name.get();
        metadata.graph_name = graph_name.get();
        metadata.domain = domain.get();
        metadata.description = description.get();
        metadata.version = model_metadata.GetVersion();

        // Add custom metadata if needed
        // Currently returning an empty map as in the original implementation
      }
    } catch (const Ort::Exception &e) {
      std::cerr << "ONNX Runtime Error: " << e.what() << std::endl;
    } catch (const std::exception &e) {
      std::cerr << "Error: " << e.what() << std::endl;
    }
  }

  return metadata;
}

// Get input info
std::vector<TensorInfo> SessionManager::getInputInfo(const std::string &session_id) {
  std::vector<TensorInfo> info_list;

  auto info_ptr = find(session_id);
  if (info_ptr) {
    std::lock_guard<std::mutex> run_lock(info_ptr->run_mutex);
    try {
      Ort::Session *session = info_ptr->session.get();
      if (session) {
        size_t num_inputs = session->GetInputCount();
        Ort::AllocatorWithDefaultOptions allocator;

        for (size_t i = 0; i < num_inputs; i++) {
          TensorInfo info{};

          // Get input name
          auto input_name = session->GetInputNameAllocated(i, allocator);
          info.name = input_name.get();

          // Get type and shape
          auto type_info = session->GetInputTypeInfo(i);
          ONNXType onnx_type = type_info.GetONNXType();

          if (onnx_type == ONNX_TYPE_TENSOR) {
            auto tensor_info = type_info.GetTensorTypeAndShapeInfo();
            info.shape = tensor_info.GetShape();

            // Get element type
            ONNXTensorElementDataType element_type = tensor_info.GetElementType();
            info.type = getElementTypeString(element_type);
          } else {
            // Non-tensor type
            info.type = "non-tensor";
          }

          info_list.push_back(info);
        }
      }
    } catch (const Ort::Exception &e) {
      std::cerr << "ONNX Runtime Error: " << e.what() << std::endl;
    } catch (const std::exception &e) {
      std::cerr << "Error: " << e.what() << std::endl;
    }
  }

  return info_list;
}

// Get output info
std::vector<TensorInfo> SessionManager::getOutputInfo(const std::string &session_id) {
  std::vector<TensorInfo> info_list;

  auto info_ptr = find(session_id);
  if (info_ptr) {
    std::lock_guard<std::mutex> run_lock(info_ptr->run_mutex);
    try {
      Ort::Session *session = info_ptr->session.get();
      if (session) {
        size_t num_outputs = session->GetOutputCount();
        Ort::AllocatorWithDefaultOptions allocator;

        for (size_t i = 0; i < num_outputs; i++) {
          TensorInfo info{};

          // Get output name
          auto output_name = session->GetOutputNameAllocated(i, allocator);
          info.name = output_name.get();

          // Get type and shape
          auto type_info = session->GetOutputTypeInfo(i);
          ONNXType onnx_type = type_info.GetONNXType();

          if (onnx_type == ONNX_TYPE_TENSOR) {
            auto tensor_info = type_info.GetTensorTypeAndShapeInfo();
            info.shape = tensor_info.GetShape();

            // Get element type
            ONNXTensorElementDataType element_type = tensor_info.GetElementType();
            info.type = getElementTypeString(element_type);
          } else {
            // Non-tensor type
            info.type = "non-tensor";
          }

          info_list.push_back(info);
        }
      }
    } catch (const Ort::Exception &e) {
      std::cerr << "ONNX Runtime Error: " << e.what() << std::endl;
    } catch (const std::exception &e) {
      std::cerr << "Error: " << e.what() << std::endl;
    }
  }

  return info_list;
}

// Run inference with provided input names
std::vector<Ort::Value> SessionManager::runInference(const std::string &session_id,
                                                     const std::vector<Ort::Value> &input_tensors,
                                                     const std::vector<std::string> &input_names,
                                                     Ort::RunOptions *run_options) {

  std::vector<Ort::Value> output_tensors;

  auto info = find(session_id);
  if (!info) {
    throw Ort::Exception("Session not found", ORT_INVALID_ARGUMENT);
  }

  // Only this session's own lock is held while it runs (a compile in one session does not hold up the others)
  std::lock_guard<std::mutex> run_lock(info->run_mutex);
  Ort::Session *session = info->session.get();
  if (!session) {
    throw Ort::Exception("Session is invalid", ORT_INVALID_ARGUMENT);
  }

  if (input_tensors.empty()) {
    throw Ort::Exception("No input tensors provided", ORT_INVALID_ARGUMENT);
  }

  if (input_names.size() != input_tensors.size()) {
    throw Ort::Exception("Number of input names must match number of input tensors", ORT_INVALID_ARGUMENT);
  }

  // Prepare input names
  std::vector<const char *> input_names_char;
  for (const auto &name : input_names) {
    input_names_char.push_back(name.c_str());
  }

  // Prepare output names
  std::vector<const char *> output_names_char;
  for (const auto &name : info->output_names) {
    output_names_char.push_back(name.c_str());
  }

  // Create default run options if none provided
  Ort::RunOptions default_run_options;
  Ort::RunOptions *run_opts = run_options ? run_options : &default_run_options;

  // Run inference - let exceptions propagate out
  output_tensors = session->Run(*run_opts, input_names_char.data(), input_tensors.data(), input_tensors.size(),
                                output_names_char.data(), output_names_char.size());

  return output_tensors;
}