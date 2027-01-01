// Copyright (c) MASIC AI
// All rights reserved.
//
// This source code is licensed under the license found in the
// LICENSE file in the root directory of this source tree.

#include <new>
#include "include/flutter_onnxruntime/flutter_onnxruntime_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <cctype>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sstream>

#include "ort_runtime.h"
#include "session_manager.h"
#include "tensor_manager.h"
#include "value_conversion.h"
#include "worker.h"
#include <cstring>
#include <map>
#include <memory>
#include <set>
#include <vector>
#include <mutex>
#include <onnxruntime_cxx_api.h>
#include <string>
#include <unordered_map>

#define FLUTTER_ONNXRUNTIME_PLUGIN(obj)                                                                                \
  (G_TYPE_CHECK_INSTANCE_CAST((obj), flutter_onnxruntime_plugin_get_type(), FlutterOnnxruntimePlugin))

struct _FlutterOnnxruntimePlugin {
  GObject parent_instance;

  // SessionManager for handling ONNX Runtime sessions
  SessionManager *session_manager;

  // TensorManager for handling OrtValue objects
  TensorManager *tensor_manager;

  // Maps to store value data
  std::map<std::string, void *> values;

  // Mutex for thread safety
  std::mutex mutex;

  // The long calls (create a session, run it, close it) are done on these threads, not on the one of the screen: the sessions made
  // with `lowPriority` on the one that runs at the lowest priority, the others on the other. Both are deleted before the managers.
  Worker *normal_worker;
  Worker *low_worker;

  // The ids of the sessions made with `lowPriority` (guarded by `mutex`).
  std::set<std::string> low_sessions;

  // A session made with `ownThread` (an accelerator that compiles the model for each input size on the first run, which takes minutes)
  // has a worker of its own at the lowest priority, so that the other sessions are not held up behind the compiling (a reading on the
  // processor goes on meanwhile). Guarded by `mutex`. The worker of a closed session is put in `retired` and deleted by the next one.
  std::map<std::string, Worker *> own_workers;
  std::vector<Worker *> retired;
};

G_DEFINE_TYPE(FlutterOnnxruntimePlugin, flutter_onnxruntime_plugin, g_object_get_type())

// Method declarations
static void flutter_onnxruntime_plugin_dispose(GObject *object);
static void flutter_onnxruntime_plugin_handle_method_call(FlutterOnnxruntimePlugin *self, FlMethodCall *method_call);
static void method_call_handler(FlMethodChannel *channel, FlMethodCall *method_call, gpointer user_data);

// Helper function to get platform version
static FlMethodResponse *get_platform_version();

// Session management
static FlMethodResponse *create_session(FlutterOnnxruntimePlugin *self, FlValue *args, bool low, Worker *own);
static FlMethodResponse *get_available_providers(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *get_runtime_info();
static FlMethodResponse *choose_runtime(FlValue *args);
static FlMethodResponse *run_inference(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *end_profiling(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *close_session(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *get_metadata(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *get_input_info(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *get_output_info(FlutterOnnxruntimePlugin *self, FlValue *args);

// OrtValue operations
static FlMethodResponse *create_ort_value(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *convert_ort_value(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *get_ort_value_data(FlutterOnnxruntimePlugin *self, FlValue *args);
static FlMethodResponse *release_ort_value(FlutterOnnxruntimePlugin *self, FlValue *args);

// Helper function to map C++ API provider names to OrtProvider enum names
static std::string mapProviderNameToEnumName(const std::string &providerName) {
  // Map from C++ API provider names to OrtProvider enum names
  static const std::unordered_map<std::string, std::string> providerNameMap = {
      {"CPUExecutionProvider", "CPU"},
      {"CUDAExecutionProvider", "CUDA"},
      {"TensorrtExecutionProvider", "TENSOR_RT"},
      {"AzureExecutionProvider", "AZURE"},
      {"MIGraphXExecutionProvider", "MIGRAPHX"},
      {"ROCMExecutionProvider", "ROCM"},
      {"CoreMLExecutionProvider", "CORE_ML"},
      {"DnnlExecutionProvider", "DNNL"},
      {"OpenVINOExecutionProvider", "OPEN_VINO"},
      {"NnapiExecutionProvider", "NNAPI"},
      {"QnnExecutionProvider", "QNN"},
      {"DmlExecutionProvider", "DIRECT_ML"},
      {"ACLExecutionProvider", "ACL"},
      {"ArmNNExecutionProvider", "ARM_NN"},
      {"XnnpackExecutionProvider", "XNNPACK"}};

  auto it = providerNameMap.find(providerName);
  if (it != providerNameMap.end()) {
    return it->second;
  }

  // Return the original name if no mapping exists
  // This handles cases like custom or new providers that aren't in the enum yet
  return providerName;
}

// A folder under the user's cache for what a provider keeps between runs ("" when there is none)
static std::string cache_dir(const std::string &name) {
  const char *xdg = std::getenv("XDG_CACHE_HOME");
  const char *home = std::getenv("HOME");
  std::string base = (xdg != nullptr && xdg[0] != '\0') ? std::string(xdg) : (home != nullptr ? std::string(home) + "/.cache" : "");
  if (base.empty()) return "";
  std::string dir = base + "/flutter_onnxruntime";
  mkdir(dir.c_str(), 0755);
  dir += "/" + name;
  mkdir(dir.c_str(), 0755);
  return dir;
}

// mkdir -p
static void make_dirs(const std::string &path) {
  for (size_t i = 1; i <= path.size(); i++) {
    if (i == path.size() || path[i] == '/') {
      if (mkdir(path.substr(0, i).c_str(), 0755) != 0 && errno != EEXIST) {
        fprintf(stderr, "flutter_onnxruntime: could not make the folder %s: %s\n", path.substr(0, i).c_str(), strerror(errno));
        return;
      }
    }
  }
}

// Plugin class initialization
static void flutter_onnxruntime_plugin_class_init(FlutterOnnxruntimePluginClass *klass) {
  G_OBJECT_CLASS(klass)->dispose = flutter_onnxruntime_plugin_dispose;
}

static void flutter_onnxruntime_plugin_init(FlutterOnnxruntimePlugin *self) {
  // GObject hands out zeroed memory and runs no C++ constructors: a std::set or std::map left like that is not an empty one (inserting
  // into it crashed the app the first time a low-priority session was made). The plugin lives as long as the process, so there is no
  // matching destructor call.
  new (&self->values) std::map<std::string, void *>();
  new (&self->mutex) std::mutex();
  new (&self->low_sessions) std::set<std::string>();
  new (&self->own_workers) std::map<std::string, Worker *>();
  new (&self->retired) std::vector<Worker *>();
  self->session_manager = new SessionManager();
  self->tensor_manager = new TensorManager();
  self->normal_worker = new Worker(false);
  self->low_worker = new Worker(true);
}

static void flutter_onnxruntime_plugin_dispose(GObject *object) {
  FlutterOnnxruntimePlugin *self = FLUTTER_ONNXRUNTIME_PLUGIN(object);

  // Clean up the workers (they finish the calls they have), session manager, tensor manager and values
  delete self->normal_worker;
  delete self->low_worker;
  self->normal_worker = self->low_worker = nullptr;
  {
    std::vector<Worker *> all;
    {
      std::lock_guard<std::mutex> lock(self->mutex);
      for (auto &e : self->own_workers) all.push_back(e.second);
      all.insert(all.end(), self->retired.begin(), self->retired.end());
      self->own_workers.clear();
      self->retired.clear();
    }
    for (Worker *w : all) delete w; // (they finish the calls they have)
  }
  delete self->session_manager;
  delete self->tensor_manager;

  std::lock_guard<std::mutex> lock(self->mutex);
  self->values.clear();
  self->low_sessions.~set();
  new (&self->low_sessions) std::set<std::string>(); // (a call that is still arriving finds an empty set, not a destroyed one)

  G_OBJECT_CLASS(flutter_onnxruntime_plugin_parent_class)->dispose(object);
}

// Plugin registration with Flutter engine
void flutter_onnxruntime_plugin_register_with_registrar(FlPluginRegistrar *registrar) {
  FlutterOnnxruntimePlugin *plugin =
      FLUTTER_ONNXRUNTIME_PLUGIN(g_object_new(flutter_onnxruntime_plugin_get_type(), nullptr));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                                                             "flutter_onnxruntime", FL_METHOD_CODEC(codec));

  // Setup method call handler
  fl_method_channel_set_method_call_handler(channel, method_call_handler, g_object_ref(plugin), g_object_unref);

  g_object_unref(plugin);
}

// Method call handler function
static void method_call_handler(FlMethodChannel *channel, FlMethodCall *method_call, gpointer user_data) {
  FlutterOnnxruntimePlugin *self = FLUTTER_ONNXRUNTIME_PLUGIN(user_data);
  flutter_onnxruntime_plugin_handle_method_call(self, method_call);
}

// Handler for method calls from Dart
static void flutter_onnxruntime_plugin_handle_method_call(FlutterOnnxruntimePlugin *self, FlMethodCall *method_call) {
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar *method = fl_method_call_get_name(method_call);
  FlValue *args = fl_method_call_get_args(method_call);

  // The long calls are not done here, on the thread of the screen (see Worker).
  if (strcmp(method, "createSession") == 0 || strcmp(method, "runInference") == 0 ||
      strcmp(method, "endProfiling") == 0 || strcmp(method, "closeSession") == 0) {
    bool low = false, own = false;
    Worker *target = nullptr;
    if (strcmp(method, "createSession") == 0) {
      FlValue *options = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, "sessionOptions") : nullptr;
      FlValue *flag = options != nullptr && fl_value_get_type(options) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(options, "lowPriority") : nullptr;
      low = flag != nullptr && fl_value_get_type(flag) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(flag);
      FlValue *thread = options != nullptr && fl_value_get_type(options) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(options, "ownThread") : nullptr;
      own = thread != nullptr && fl_value_get_type(thread) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(thread);
      if (own) {
        std::vector<Worker *> old;
        {
          std::lock_guard<std::mutex> lock(self->mutex);
          old.swap(self->retired);
        }
        for (Worker *w : old) delete w;
        target = new Worker(true);
      }
    } else {
      FlValue *id = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args, "sessionId") : nullptr;
      if (id != nullptr && fl_value_get_type(id) == FL_VALUE_TYPE_STRING) {
        std::lock_guard<std::mutex> lock(self->mutex);
        low = self->low_sessions.count(fl_value_get_string(id)) > 0;
        auto it = self->own_workers.find(fl_value_get_string(id));
        if (it != self->own_workers.end()) target = it->second;
      }
    }
    if (target == nullptr) target = low ? self->low_worker : self->normal_worker;
    struct Reply {
      FlMethodCall *call;
      FlMethodResponse *response;
    };
    g_object_ref(method_call); // (the arguments are read on the worker)
    std::string name = method;
    target->post([self, method_call, name, args, low, target, own] {
      FlMethodResponse *response;
      if (name == "createSession") {
        response = create_session(self, args, low, own ? target : nullptr);
        if (own) {
          // (a session that was not made leaves its worker to be deleted)
          std::lock_guard<std::mutex> lock(self->mutex);
          bool used = false;
          for (auto &e : self->own_workers) used = used || e.second == target;
          if (!used) self->retired.push_back(target);
        }
      } else if (name == "runInference") {
        response = run_inference(self, args);
      } else if (name == "endProfiling") {
        response = end_profiling(self, args);
      } else {
        response = close_session(self, args);
      }
      // (the answer is given on the thread of the screen again)
      g_idle_add(
          [](gpointer data) -> gboolean {
            auto *reply = static_cast<Reply *>(data);
            fl_method_call_respond(reply->call, reply->response, nullptr);
            g_object_unref(reply->response);
            g_object_unref(reply->call);
            delete reply;
            return G_SOURCE_REMOVE;
          },
          new Reply{method_call, response});
    });
    return;
  }

  // Dispatch the call to the appropriate handler function.
  // Each handler function now directly returns an FlMethodResponse.
  if (strcmp(method, "getPlatformVersion") == 0) {
    response = get_platform_version();
  } else if (strcmp(method, "getAvailableProviders") == 0) {
    response = get_available_providers(self, args);
  } else if (strcmp(method, "getRuntimeInfo") == 0) {
    response = get_runtime_info();
  } else if (strcmp(method, "chooseRuntime") == 0) {
    response = choose_runtime(args);
  } else if (strcmp(method, "getMetadata") == 0) {
    response = get_metadata(self, args);
  } else if (strcmp(method, "getInputInfo") == 0) {
    response = get_input_info(self, args);
  } else if (strcmp(method, "getOutputInfo") == 0) {
    response = get_output_info(self, args);
  } else if (strcmp(method, "createOrtValue") == 0) {
    response = create_ort_value(self, args);
  } else if (strcmp(method, "convertOrtValue") == 0) {
    response = convert_ort_value(self, args);
  } else if (strcmp(method, "getOrtValueData") == 0) {
    response = get_ort_value_data(self, args);
  } else if (strcmp(method, "releaseOrtValue") == 0) {
    response = release_ort_value(self, args);
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  if (response != nullptr) {
    fl_method_call_respond(method_call, response, nullptr);
  } else {
    // Fallback if no response was created (should ideally not happen)
    response =
        FL_METHOD_RESPONSE(fl_method_error_response_new("INTERNAL_ERROR", "Failed to process method call", nullptr));
    fl_method_call_respond(method_call, response, nullptr);
  }
}

// Implementation of method functions
static FlMethodResponse *get_platform_version() {
  struct utsname uname_data = {};
  uname(&uname_data);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_string(uname_data.version)));
}

static FlMethodResponse *create_session(FlutterOnnxruntimePlugin *self, FlValue *args, bool low, Worker *own) {
  FlValue *model_path_value = fl_value_lookup_string(args, "modelPath");

  if (model_path_value == nullptr || fl_value_get_type(model_path_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "Model path cannot be null", nullptr));
  }

  const char *model_path = fl_value_get_string(model_path_value);

  FlValue *session_options_value = fl_value_lookup_string(args, "sessionOptions");

  Ort::SessionOptions session_options;

  // Configure session options if provided
  if (session_options_value != nullptr && fl_value_get_type(session_options_value) == FL_VALUE_TYPE_MAP) {
    auto options_map = fl_value_to_map(session_options_value);

    // Set threading options
    auto intra_threads_val = options_map.find("intraOpNumThreads");
    if (intra_threads_val != options_map.end() && fl_value_get_type(intra_threads_val->second) == FL_VALUE_TYPE_INT) {
      session_options.SetIntraOpNumThreads(fl_value_get_int(intra_threads_val->second));
    }

    auto inter_threads_val = options_map.find("interOpNumThreads");
    if (inter_threads_val != options_map.end() && fl_value_get_type(inter_threads_val->second) == FL_VALUE_TYPE_INT) {
      session_options.SetInterOpNumThreads(fl_value_get_int(inter_threads_val->second));
    }

    // Pass session config entries (e.g. "mlas.disable_kleidiai") through to ONNX Runtime
    auto session_configs_val = options_map.find("sessionConfigs");
    if (session_configs_val != options_map.end()) {
      try {
        for (const auto &[key, value] : fl_value_to_map(session_configs_val->second)) {
          if (fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
            session_options.AddConfigEntry(key.c_str(), fl_value_get_string(value));
          }
        }
      } catch (const Ort::Exception &e) {
        return FL_METHOD_RESPONSE(fl_method_error_response_new("SESSION_OPTIONS_ERROR", e.what(), nullptr));
      }
    }

    // Enable ORT profiling when requested (see endProfiling)
    auto profile_val = options_map.find("profile");
    if (profile_val != options_map.end() && fl_value_get_type(profile_val->second) == FL_VALUE_TYPE_BOOL &&
        fl_value_get_bool(profile_val->second)) {
      const char *tmp = std::getenv("TMPDIR");
      std::string prefix = (tmp != nullptr && tmp[0] != '\0' ? std::string(tmp) : std::string("/tmp")) + "/ort_profile";
      session_options.EnableProfiling(prefix.c_str());
    }

    // The CPU memory arena is on by default in ONNX Runtime, so only an explicit false changes anything
    auto use_arena_val = options_map.find("useArena");
    if (use_arena_val != options_map.end() && fl_value_get_type(use_arena_val->second) == FL_VALUE_TYPE_BOOL &&
        !fl_value_get_bool(use_arena_val->second)) {
      session_options.DisableCpuMemArena();
    }

    // get the device id, if not provided, set to 0
    int device_id = 0;
    auto device_id_val = options_map.find("deviceId");
    if (device_id_val != options_map.end() && fl_value_get_type(device_id_val->second) == FL_VALUE_TYPE_INT) {
      device_id = fl_value_get_int(device_id_val->second);
    }

    // Convert device_id to string for use with provider options
    std::string device_id_str = std::to_string(device_id);

    // Handle providers
    auto providers_val = options_map.find("providers");
    std::vector<std::string> providers;
    if (providers_val != options_map.end() && fl_value_get_type(providers_val->second) == FL_VALUE_TYPE_LIST) {
      FlValue *providers_list = providers_val->second;
      size_t num_providers = fl_value_get_length(providers_list);
      for (size_t i = 0; i < num_providers; i++) {
        FlValue *provider_value = fl_value_get_list_value(providers_list, i);
        if (fl_value_get_type(provider_value) == FL_VALUE_TYPE_STRING) {
          providers.push_back(fl_value_get_string(provider_value));
        }
      }
    }

    // Default to CPU provider if no providers are specified
    if (providers.empty()) {
      providers.push_back("CPU");
    }

    // Set providers in session options
    try {
      for (const auto &provider : providers) {
        if (provider == "CPU") {
          // CPU is implicitly added if no others are, or can be explicitly added.
          // No specific options needed here usually.
          continue;
        } else if (provider == "CUDA") {
          OrtCUDAProviderOptionsV2 *cuda_options = nullptr;
          OrtStatus *status = Ort::GetApi().CreateCUDAProviderOptions(&cuda_options);
          if (status != nullptr) {
            std::string error_message = "Failed to create CUDA provider options: ";
            error_message += Ort::GetApi().GetErrorMessage(status);
            Ort::GetApi().ReleaseStatus(status);
            return FL_METHOD_RESPONSE(fl_method_error_response_new("PROVIDER_ERROR", error_message.c_str(), nullptr));
          }
          // Use g_autoptr for automatic release
          struct CudaOptionsDeleter {
            void operator()(OrtCUDAProviderOptionsV2 *p) { Ort::GetApi().ReleaseCUDAProviderOptions(p); }
          };
          std::unique_ptr<OrtCUDAProviderOptionsV2, CudaOptionsDeleter> cuda_options_ptr(cuda_options);

          // Follow the example at
          // https://onnxruntime.ai/docs/execution-providers/CUDA-ExecutionProvider.html#using-v2-provider-options-struct
          std::vector<const char *> keys{"device_id"};
          std::vector<const char *> values{device_id_str.c_str()};
          status =
              Ort::GetApi().UpdateCUDAProviderOptions(cuda_options_ptr.get(), keys.data(), values.data(), keys.size());
          if (status != nullptr) {
            std::string error_message = "Failed to update CUDA provider options: ";
            error_message += Ort::GetApi().GetErrorMessage(status);
            Ort::GetApi().ReleaseStatus(status);
            return FL_METHOD_RESPONSE(fl_method_error_response_new("PROVIDER_ERROR", error_message.c_str(), nullptr));
          }

          // Append CUDA execution provider to session options
          session_options.AppendExecutionProvider_CUDA_V2(*cuda_options_ptr);

        } else if (provider == "TENSOR_RT") {
          OrtTensorRTProviderOptionsV2 *tensorrt_options = nullptr;
          OrtStatus *status = Ort::GetApi().CreateTensorRTProviderOptions(&tensorrt_options);
          if (status != nullptr) {
            std::string error_message = "Failed to create TensorRT provider options: ";
            error_message += Ort::GetApi().GetErrorMessage(status);
            Ort::GetApi().ReleaseStatus(status);
            return FL_METHOD_RESPONSE(fl_method_error_response_new("PROVIDER_ERROR", error_message.c_str(), nullptr));
          }
          struct TensorRTOptionsDeleter {
            void operator()(OrtTensorRTProviderOptionsV2 *p) { Ort::GetApi().ReleaseTensorRTProviderOptions(p); }
          };
          std::unique_ptr<OrtTensorRTProviderOptionsV2, TensorRTOptionsDeleter> tensorrt_options_ptr(tensorrt_options);

          std::vector<const char *> keys{"device_id"};
          std::vector<const char *> values{device_id_str.c_str()};
          status = Ort::GetApi().UpdateTensorRTProviderOptions(tensorrt_options_ptr.get(), keys.data(), values.data(),
                                                               keys.size());
          if (status != nullptr) {
            std::string error_message = "Failed to update TensorRT provider options: ";
            error_message += Ort::GetApi().GetErrorMessage(status);
            Ort::GetApi().ReleaseStatus(status);
            return FL_METHOD_RESPONSE(fl_method_error_response_new("PROVIDER_ERROR", error_message.c_str(), nullptr));
          }

          session_options.AppendExecutionProvider_TensorRT_V2(*tensorrt_options_ptr);

        } else if (provider == "MIGRAPHX") {
          // AMD graphics cards through MIGraphX. The compiled model is kept (compiling a large model takes minutes), per model.
          std::unordered_map<std::string, std::string> opts{{"device_id", device_id_str}};
          std::string cache = cache_dir("migraphx");
          if (!cache.empty()) opts["migraphx_model_cache_dir"] = cache;
          // Options from the app (SessionOptions.providerOptions[MIGRAPHX]) go through as they are; migraphx_model_cache_dir replaces the
          // default folder (made here, with the folders above it)
          auto provider_options_val = options_map.find("providerOptions");
          if (provider_options_val != options_map.end() && fl_value_get_type(provider_options_val->second) == FL_VALUE_TYPE_MAP) {
            FlValue *mine = fl_value_lookup_string(provider_options_val->second, "MIGRAPHX");
            if (mine != nullptr && fl_value_get_type(mine) == FL_VALUE_TYPE_MAP) {
              for (const auto &[key, value] : fl_value_to_map(mine)) {
                if (fl_value_get_type(value) != FL_VALUE_TYPE_STRING) continue;
                // (an empty folder name does not replace the default one)
                if (key == "migraphx_model_cache_dir" && std::string(fl_value_get_string(value)).empty()) continue;
                opts[key] = fl_value_get_string(value);
              }
              auto dir = opts.find("migraphx_model_cache_dir");
              if (dir != opts.end() && !dir->second.empty()) make_dirs(dir->second);
            }
          }
          session_options.AppendExecutionProvider("MIGraphX", opts);
        } else if (provider == "OPEN_VINO") {
          // Intel graphics and NPUs through OpenVINO (the processor is the fallback the app adds itself)
          std::unordered_map<std::string, std::string> opts{{"device_type", "GPU"}};
          std::string cache = cache_dir("openvino");
          if (!cache.empty()) opts["cache_dir"] = cache;
          session_options.AppendExecutionProvider("OpenVINO", opts);
        } else {
          std::string error_message = "Provider is not supported: " + provider;
          return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_PROVIDER", error_message.c_str(), nullptr));
        }
      }
    } catch (const Ort::Exception &e) {
      // Catch potential exceptions during provider setup (e.g., AppendExecutionProvider)
      return FL_METHOD_RESPONSE(fl_method_error_response_new("PROVIDER_ERROR", e.what(), nullptr));
    } catch (const std::exception &e) {
      return FL_METHOD_RESPONSE(fl_method_error_response_new("PLUGIN_ERROR", e.what(), nullptr));
    }
  }

  try {
    std::string session_id = self->session_manager->createSession(model_path, session_options);
    if (low) {
      std::lock_guard<std::mutex> lock(self->mutex);
      self->low_sessions.insert(session_id);
    }
    if (own != nullptr) {
      std::lock_guard<std::mutex> lock(self->mutex);
      self->own_workers[session_id] = own;
    }

    std::vector<std::string> input_names = self->session_manager->getInputNames(session_id);
    std::vector<std::string> output_names = self->session_manager->getOutputNames(session_id);

    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "sessionId", fl_value_new_string(session_id.c_str()));
    fl_value_set_string_take(result, "inputNames", vector_to_fl_value(input_names));
    fl_value_set_string_take(result, "outputNames", vector_to_fl_value(output_names));
    fl_value_set_string_take(result, "status", fl_value_new_string("success")); // Keep status for compatibility maybe?
    return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } catch (const Ort::Exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("ORT_ERROR", e.what(), nullptr));
  } catch (const std::exception &e) {
    // Catch other potential errors during session creation or name retrieval
    return FL_METHOD_RESPONSE(fl_method_error_response_new("PLUGIN_ERROR", e.what(), nullptr));
  }
}

static FlMethodResponse *get_available_providers(FlutterOnnxruntimePlugin *self, FlValue *args) {
  std::vector<std::string> providers = Ort::GetAvailableProviders();

  g_autoptr(FlValue) result = fl_value_new_list();
  for (const auto &provider : providers) {
    // Map the provider name to the standardized enum name
    std::string mappedName = mapProviderNameToEnumName(provider);
    fl_value_append_take(result, fl_value_new_string(mappedName.c_str()));
  }
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

// Which ONNX Runtime is in use: {version, path ("" for the bundled one), error (why a chosen pack was not used), chosen (what is
// saved for the next start)}
static FlMethodResponse *get_runtime_info() {
  g_autoptr(FlValue) result = fl_value_new_map();
  fl_value_set_string_take(result, "version", fl_value_new_string(ort_runtime::version().c_str()));
  fl_value_set_string_take(result, "path", fl_value_new_string(ort_runtime::activePath().c_str()));
  fl_value_set_string_take(result, "error", fl_value_new_string(ort_runtime::loadError().c_str()));
  fl_value_set_string_take(result, "chosen", fl_value_new_string(ort_runtime::chosenForNextStart().c_str()));
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

// Saves which ONNX Runtime to open at the next start: {path} of a libonnxruntime.so, "" for the bundled one
static FlMethodResponse *choose_runtime(FlValue *args) {
  FlValue *path = args == nullptr ? nullptr : fl_value_lookup_string(args, "path");
  if (path == nullptr || fl_value_get_type(path) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "path must be a string", nullptr));
  }
  std::string error = ort_runtime::chooseForNextStart(fl_value_get_string(path));
  if (!error.empty()) return FL_METHOD_RESPONSE(fl_method_error_response_new("RUNTIME_ERROR", error.c_str(), nullptr));
  g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

static FlMethodResponse *run_inference(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *session_id_value = fl_value_lookup_string(args, "sessionId");
  if (session_id_value == nullptr || fl_value_get_type(session_id_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(
        fl_method_error_response_new("INVALID_ARG", "Session ID must be a non-null string", nullptr));
  }
  const char *session_id = fl_value_get_string(session_id_value);

  FlValue *inputs_value = fl_value_lookup_string(args, "inputs");
  if (inputs_value == nullptr || fl_value_get_type(inputs_value) != FL_VALUE_TYPE_MAP) { // inputs is a map from Dart
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "Inputs must be a non-null map", nullptr));
  }

  FlValue *run_options_value = fl_value_lookup_string(args, "runOptions");

  // Check if session exists
  if (!self->session_manager->hasSession(session_id)) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Session not found", nullptr));
  }

  try {
    // Get expected input names from the session
    std::vector<std::string> output_names = self->session_manager->getOutputNames(session_id);

    // Prepare input tensors and input names
    // Use ClonedTensor to keep backing buffers alive during inference
    std::vector<ClonedTensor> cloned_inputs;
    std::vector<std::string> input_names;

    // Iterate through each input
    size_t num_inputs = fl_value_get_length(inputs_value);
    for (size_t i = 0; i < num_inputs; i++) {
      FlValue *key = fl_value_get_map_key(inputs_value, i);
      FlValue *value = fl_value_get_map_value(inputs_value, i);

      if (fl_value_get_type(key) != FL_VALUE_TYPE_STRING || fl_value_get_type(value) != FL_VALUE_TYPE_MAP) {
        continue;
      }

      // Extract the input name from the map key
      std::string input_name = fl_value_get_string(key);

      FlValue *tensor_id_map = fl_value_lookup_string(value, "valueId");

      if (tensor_id_map == nullptr || fl_value_get_type(tensor_id_map) != FL_VALUE_TYPE_STRING) {
        continue;
      }

      std::string tensor_id = fl_value_get_string(tensor_id_map);

      // Get the tensor value
      Ort::Value *tensor_ptr = self->tensor_manager->getTensor(tensor_id);
      if (tensor_ptr != nullptr) {
        try {
          // Clone the tensor — ClonedTensor owns both the Ort::Value and its backing buffer
          ClonedTensor cloned = self->tensor_manager->cloneTensor(tensor_id);
          cloned_inputs.push_back(std::move(cloned));
          input_names.push_back(input_name);
        } catch (const std::exception &e) {
          g_warning("Failed to clone tensor %s: %s", tensor_id.c_str(), e.what());
          // Continue with the next tensor
        }
      }
    }

    // Build a vector of Ort::Value references for Session::Run
    std::vector<Ort::Value> input_tensors;
    input_tensors.reserve(cloned_inputs.size());
    for (auto &ci : cloned_inputs) {
      input_tensors.push_back(std::move(ci.value));
    }

    // Create and configure run options
    Ort::RunOptions run_options;

    // Configure run options if provided
    if (run_options_value != nullptr && fl_value_get_type(run_options_value) == FL_VALUE_TYPE_MAP) {
      // Extract log severity level if provided
      FlValue *log_severity_level_value = fl_value_lookup_string(run_options_value, "logSeverityLevel");
      if (log_severity_level_value != nullptr && fl_value_get_type(log_severity_level_value) == FL_VALUE_TYPE_INT) {
        run_options.SetRunLogSeverityLevel(fl_value_get_int(log_severity_level_value));
      }

      // Extract log verbosity level if provided
      FlValue *log_verbosity_level_value = fl_value_lookup_string(run_options_value, "logVerbosityLevel");
      if (log_verbosity_level_value != nullptr && fl_value_get_type(log_verbosity_level_value) == FL_VALUE_TYPE_INT) {
        run_options.SetRunLogVerbosityLevel(fl_value_get_int(log_verbosity_level_value));
      }

      // Extract terminate option if provided
      FlValue *terminate_value = fl_value_lookup_string(run_options_value, "terminate");
      if (terminate_value != nullptr && fl_value_get_type(terminate_value) == FL_VALUE_TYPE_BOOL) {
        if (fl_value_get_bool(terminate_value)) {
          run_options.SetTerminate();
        }
      }
    }

    // Run inference using SessionManager with input names
    // Note: cloned_inputs (with backing buffers) stays alive through this scope
    std::vector<Ort::Value> output_tensors;
    if (!input_tensors.empty()) {
      output_tensors = self->session_manager->runInference(session_id, input_tensors, input_names, &run_options);
    }

    // Process outputs
    g_autoptr(FlValue) outputs_map = fl_value_new_map();

    // For each output tensor, directly store it using TensorManager's storeTensor
    for (size_t i = 0; i < output_tensors.size(); i++) {
      // Create a tensor ID
      std::string value_id = self->tensor_manager->generateTensorId();

      // Store the tensor directly using storeTensor - this transfers ownership
      self->tensor_manager->storeTensor(value_id, std::move(output_tensors[i]));

      // get the tensor type and shape from tensor manager
      // Note: only do this after storeTensor get the tensor registered in tensor manager
      std::string tensor_type = self->tensor_manager->getTensorType(value_id);
      std::vector<int64_t> shape = self->tensor_manager->getTensorShape(value_id);

      // Add the value ID to the outputs map
      FlValue *shape_list = fl_value_new_list();
      for (const auto &dim : shape) {
        fl_value_append_take(shape_list, fl_value_new_int(dim));
      }

      // Note: Flutter does not allow return a nested map, so we have to use list here to keep the output_info format
      FlValue *output_info = fl_value_new_list();
      fl_value_append_take(output_info, fl_value_new_string(value_id.c_str()));
      fl_value_append_take(output_info, fl_value_new_string(tensor_type.c_str()));
      fl_value_append_take(output_info, shape_list);

      fl_value_set_string_take(outputs_map, output_names[i].c_str(), output_info);
    }
    return FL_METHOD_RESPONSE(fl_method_success_response_new(outputs_map));
  } catch (const Ort::Exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INFERENCE_ERROR", e.what(), nullptr));
  } catch (const std::exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("PLUGIN_ERROR", e.what(), nullptr));
  }
}

// Minimal JSON scanner for ORT profile arrays: sums `dur` (microseconds) and counts events per `args.provider`
// for every object where `cat == "Node"` and `name` ends with `"_kernel_time"`.
static std::string json_unescape_string(const std::string &s, size_t &i) {
  std::string out;
  if (i >= s.size() || s[i] != '"') return out;
  ++i;
  while (i < s.size()) {
    char c = s[i++];
    if (c == '"') break;
    if (c == '\\' && i < s.size()) {
      char e = s[i++];
      if (e == '"' || e == '\\' || e == '/') out.push_back(e);
      else if (e == 'b') out.push_back('\b');
      else if (e == 'f') out.push_back('\f');
      else if (e == 'n') out.push_back('\n');
      else if (e == 'r') out.push_back('\r');
      else if (e == 't') out.push_back('\t');
      else out.push_back(e);
    } else {
      out.push_back(c);
    }
  }
  return out;
}

static void json_skip_ws(const std::string &s, size_t &i) {
  while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) ++i;
}

static void json_skip_value(const std::string &s, size_t &i) {
  json_skip_ws(s, i);
  if (i >= s.size()) return;
  if (s[i] == '"') {
    (void)json_unescape_string(s, i);
  } else if (s[i] == '{' || s[i] == '[') {
    char open = s[i++], close = open == '{' ? '}' : ']';
    int depth = 1;
    while (i < s.size() && depth > 0) {
      if (s[i] == '"') (void)json_unescape_string(s, i);
      else if (s[i] == open) { ++depth; ++i; }
      else if (s[i] == close) { --depth; ++i; }
      else ++i;
    }
  } else {
    while (i < s.size() && s[i] != ',' && s[i] != '}' && s[i] != ']') ++i;
  }
}

static double json_parse_number(const std::string &s, size_t &i) {
  json_skip_ws(s, i);
  size_t start = i;
  while (i < s.size() && (std::isdigit(static_cast<unsigned char>(s[i])) || s[i] == '-' || s[i] == '+' ||
                          s[i] == '.' || s[i] == 'e' || s[i] == 'E')) ++i;
  if (i == start) return 0.0;
  try {
    return std::stod(s.substr(start, i - start));
  } catch (...) {
    return 0.0;
  }
}

static std::map<std::string, std::pair<double, int>> parse_ort_profile_json(const std::string &json) {
  std::map<std::string, std::pair<double, int>> totals;
  size_t i = json.find('[');
  if (i == std::string::npos) return totals;
  ++i;
  while (i < json.size()) {
    json_skip_ws(json, i);
    if (i >= json.size() || json[i] == ']') break;
    if (json[i] == ',') { ++i; continue; }
    if (json[i] != '{') { json_skip_value(json, i); continue; }
    ++i;
    std::string cat, name, provider;
    double dur = 0.0;
    while (i < json.size()) {
      json_skip_ws(json, i);
      if (i >= json.size() || json[i] == '}') { if (i < json.size()) ++i; break; }
      if (json[i] == ',') { ++i; continue; }
      if (json[i] != '"') { json_skip_value(json, i); continue; }
      std::string key = json_unescape_string(json, i);
      json_skip_ws(json, i);
      if (i < json.size() && json[i] == ':') ++i;
      json_skip_ws(json, i);
      if (key == "cat" && i < json.size() && json[i] == '"') {
        cat = json_unescape_string(json, i);
      } else if (key == "name" && i < json.size() && json[i] == '"') {
        name = json_unescape_string(json, i);
      } else if (key == "dur") {
        dur = json_parse_number(json, i);
      } else if (key == "args" && i < json.size() && json[i] == '{') {
        ++i;
        while (i < json.size()) {
          json_skip_ws(json, i);
          if (i >= json.size() || json[i] == '}') { if (i < json.size()) ++i; break; }
          if (json[i] == ',') { ++i; continue; }
          if (json[i] != '"') { json_skip_value(json, i); continue; }
          std::string akey = json_unescape_string(json, i);
          json_skip_ws(json, i);
          if (i < json.size() && json[i] == ':') ++i;
          json_skip_ws(json, i);
          if (akey == "provider" && i < json.size() && json[i] == '"') {
            provider = json_unescape_string(json, i);
          } else {
            json_skip_value(json, i);
          }
        }
      } else {
        json_skip_value(json, i);
      }
    }
    static const std::string suffix = "_kernel_time";
    if (cat == "Node" && !provider.empty() && name.size() >= suffix.size() &&
        name.compare(name.size() - suffix.size(), suffix.size(), suffix) == 0) {
      auto &entry = totals[provider];
      entry.first += dur / 1000.0;
      entry.second += 1;
    }
  }
  return totals;
}

static FlMethodResponse *end_profiling(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *session_id_value = args == nullptr ? nullptr : fl_value_lookup_string(args, "sessionId");
  if (session_id_value == nullptr || fl_value_get_type(session_id_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Invalid session ID", nullptr));
  }
  const char *session_id = fl_value_get_string(session_id_value);
  if (!self->session_manager->hasSession(session_id)) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Session not found", nullptr));
  }
  try {
    std::string path = self->session_manager->endProfiling(session_id);
    std::map<std::string, std::pair<double, int>> totals;
    if (!path.empty()) {
      std::ifstream in(path);
      if (in) {
        std::ostringstream ss;
        ss << in.rdbuf();
        totals = parse_ort_profile_json(ss.str());
      }
      std::remove(path.c_str());
    }
    g_autoptr(FlValue) result = fl_value_new_map();
    for (const auto &entry : totals) {
      FlValue *item = fl_value_new_map();
      fl_value_set_string_take(item, "ms", fl_value_new_float(entry.second.first));
      fl_value_set_string_take(item, "kernels", fl_value_new_int(entry.second.second));
      fl_value_set_string_take(result, entry.first.c_str(), item);
    }
    return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } catch (const Ort::Exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("ORT_ERROR", e.what(), nullptr));
  } catch (const std::exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("PLUGIN_ERROR", e.what(), nullptr));
  }
}

static FlMethodResponse *close_session(FlutterOnnxruntimePlugin *self, FlValue *args) {
  // Get session ID
  FlValue *session_id_value = fl_value_lookup_string(args, "sessionId");

  if (session_id_value == nullptr || fl_value_get_type(session_id_value) != FL_VALUE_TYPE_STRING) {
    // Similar to closeSession, return success even if ID is invalid.
    // Alternatively, return an error:
    return FL_METHOD_RESPONSE(
        fl_method_error_response_new("INVALID_ARG", "Session ID must be a non-null string", nullptr));
  }

  const char *session_id = fl_value_get_string(session_id_value);

  self->session_manager->closeSession(session_id);
  {
    std::lock_guard<std::mutex> lock(self->mutex);
    self->low_sessions.erase(session_id);
    auto it = self->own_workers.find(session_id);
    if (it != self->own_workers.end()) {
      self->retired.push_back(it->second); // (this runs on that worker: it is deleted later, by another thread)
      self->own_workers.erase(it);
    }
  }

  return FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_null()));
}

static FlMethodResponse *get_metadata(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *session_id_value = fl_value_lookup_string(args, "sessionId");

  if (session_id_value == nullptr || fl_value_get_type(session_id_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Invalid session ID", nullptr));
  }

  const char *session_id = fl_value_get_string(session_id_value);

  if (!self->session_manager->hasSession(session_id)) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Session not found", nullptr));
  }

  try {
    // Get metadata using the SessionManager
    ModelMetadata metadata = self->session_manager->getModelMetadata(session_id);

    // Create empty custom metadata map
    FlValue *custom_metadata_map = fl_value_new_map();
    g_autoptr(FlValue) result = fl_value_new_map();
    fl_value_set_string_take(result, "producerName", fl_value_new_string(metadata.producer_name.c_str()));
    fl_value_set_string_take(result, "graphName", fl_value_new_string(metadata.graph_name.c_str()));
    fl_value_set_string_take(result, "domain", fl_value_new_string(metadata.domain.c_str()));
    fl_value_set_string_take(result, "description", fl_value_new_string(metadata.description.c_str()));
    fl_value_set_string_take(result, "version", fl_value_new_int(metadata.version));
    fl_value_set_string_take(result, "customMetadataMap", custom_metadata_map);
    return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } catch (const Ort::Exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("ORT_ERROR", e.what(), nullptr));
  } catch (const std::exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("PLUGIN_ERROR", e.what(), nullptr));
  }
}

static FlMethodResponse *get_input_info(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *session_id_value = fl_value_lookup_string(args, "sessionId");

  if (session_id_value == nullptr || fl_value_get_type(session_id_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Invalid session ID", nullptr));
  }

  const char *session_id = fl_value_get_string(session_id_value);

  if (!self->session_manager->hasSession(session_id)) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Session not found", nullptr));
  }

  try {
    // Get input info from SessionManager
    std::vector<TensorInfo> input_info = self->session_manager->getInputInfo(session_id);
    g_autoptr(FlValue) result = fl_value_new_list();

    for (const auto &info : input_info) {
      FlValue *info_map = fl_value_new_map();
      fl_value_set_string_take(info_map, "name", fl_value_new_string(info.name.c_str()));

      // Add shape
      FlValue *shape_list = fl_value_new_list();
      for (const auto &dim : info.shape) {
        fl_value_append_take(shape_list, fl_value_new_int(dim));
      }
      fl_value_set_string_take(info_map, "shape", shape_list);

      // Add type
      fl_value_set_string_take(info_map, "type", fl_value_new_string(info.type.c_str()));

      fl_value_append_take(result, info_map);
    }
    return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } catch (const Ort::Exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("ORT_ERROR", e.what(), nullptr));
  } catch (const std::exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("PLUGIN_ERROR", e.what(), nullptr));
  }
}

static FlMethodResponse *get_output_info(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *session_id_value = fl_value_lookup_string(args, "sessionId");

  if (session_id_value == nullptr || fl_value_get_type(session_id_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Invalid session ID", nullptr));
  }

  const char *session_id = fl_value_get_string(session_id_value);

  if (!self->session_manager->hasSession(session_id)) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_SESSION", "Session not found", nullptr));
  }

  try {
    // Get output info from SessionManager
    std::vector<TensorInfo> output_info = self->session_manager->getOutputInfo(session_id);
    g_autoptr(FlValue) result = fl_value_new_list();

    for (const auto &info : output_info) {
      FlValue *info_map = fl_value_new_map();
      fl_value_set_string_take(info_map, "name", fl_value_new_string(info.name.c_str()));

      // Add shape
      FlValue *shape_list = fl_value_new_list();
      for (const auto &dim : info.shape) {
        fl_value_append_take(shape_list, fl_value_new_int(dim));
      }
      fl_value_set_string_take(info_map, "shape", shape_list);

      // Add type
      fl_value_set_string_take(info_map, "type", fl_value_new_string(info.type.c_str()));

      fl_value_append_take(result, info_map);
    }
    return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } catch (const Ort::Exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("ORT_ERROR", e.what(), nullptr));
  } catch (const std::exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("PLUGIN_ERROR", e.what(), nullptr));
  }
}

static FlMethodResponse *create_ort_value(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *source_type_value = fl_value_lookup_string(args, "sourceType");
  FlValue *data_value = fl_value_lookup_string(args, "data");
  FlValue *shape_value = fl_value_lookup_string(args, "shape");

  // Check if all required arguments are provided
  if (source_type_value == nullptr || data_value == nullptr || shape_value == nullptr ||
      fl_value_get_type(source_type_value) != FL_VALUE_TYPE_STRING ||
      fl_value_get_type(shape_value) != FL_VALUE_TYPE_LIST) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "Missing required arguments", nullptr));
  }

  const char *source_type = fl_value_get_string(source_type_value);

  // Convert shape values to vector of int64_t
  size_t shape_size = fl_value_get_length(shape_value);
  std::vector<int64_t> shape;
  for (size_t i = 0; i < shape_size; i++) {
    FlValue *dim = fl_value_get_list_value(shape_value, i);
    if (fl_value_get_type(dim) != FL_VALUE_TYPE_INT) {
      return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "Shape must contain integers", nullptr));
    }
    shape.push_back(fl_value_get_int(dim));
  }

  std::string valueId;

  try {
    // Handle data according to source type
    if (strcmp(source_type, "float32") == 0) {
      std::vector<float> data_vec;

      // Convert data to vector of floats
      if (fl_value_get_type(data_value) == FL_VALUE_TYPE_FLOAT32_LIST) {
        size_t data_size = fl_value_get_length(data_value);
        const float *float_array = fl_value_get_float32_list(data_value);
        data_vec.assign(float_array, float_array + data_size);
      } else if (fl_value_get_type(data_value) == FL_VALUE_TYPE_LIST) { // regular float list array
        size_t length = fl_value_get_length(data_value);
        data_vec.reserve(length);
        for (size_t i = 0; i < length; i++) {
          FlValue *val = fl_value_get_list_value(data_value, i);
          // Ensure it's a float or int (can be losslessly converted)
          if (fl_value_get_type(val) != FL_VALUE_TYPE_FLOAT && fl_value_get_type(val) != FL_VALUE_TYPE_INT) {
            return FL_METHOD_RESPONSE(fl_method_error_response_new(
                "INVALID_DATA", "Data must be a list of numbers for float32 type", nullptr));
          }
          data_vec.push_back(fl_value_get_float(val));
        }
      } else {
        return FL_METHOD_RESPONSE(
            fl_method_error_response_new("INVALID_DATA", "Data must be a list of numbers for float32 type", nullptr));
      }
      valueId = self->tensor_manager->createFloat32Tensor(data_vec, shape);
    } else if (strcmp(source_type, "int32") == 0) {
      std::vector<int32_t> data_vec;
      if (fl_value_get_type(data_value) == FL_VALUE_TYPE_INT32_LIST) {
        size_t data_size = fl_value_get_length(data_value);
        const int32_t *int_array = fl_value_get_int32_list(data_value);
        data_vec.assign(int_array, int_array + data_size);
      } else if (fl_value_get_type(data_value) == FL_VALUE_TYPE_LIST) {
        size_t length = fl_value_get_length(data_value);
        data_vec.reserve(length);
        for (size_t i = 0; i < length; i++) {
          FlValue *val = fl_value_get_list_value(data_value, i);
          if (fl_value_get_type(val) != FL_VALUE_TYPE_INT) {
            return FL_METHOD_RESPONSE(
                fl_method_error_response_new("INVALID_DATA", "Data must be a list of numbers for int32 type", nullptr));
          }
          data_vec.push_back(static_cast<int32_t>(fl_value_get_int(val))); // Explicit cast
        }
      } else {
        return FL_METHOD_RESPONSE(
            fl_method_error_response_new("INVALID_DATA", "Data must be a list of numbers for int32 type", nullptr));
      }
      valueId = self->tensor_manager->createInt32Tensor(data_vec, shape);
    } else if (strcmp(source_type, "int64") == 0) {
      std::vector<int64_t> data_vec;
      if (fl_value_get_type(data_value) == FL_VALUE_TYPE_INT64_LIST) {
        size_t data_size = fl_value_get_length(data_value);
        const int64_t *int_array = fl_value_get_int64_list(data_value);
        data_vec.assign(int_array, int_array + data_size);
      } else if (fl_value_get_type(data_value) == FL_VALUE_TYPE_LIST) {
        size_t length = fl_value_get_length(data_value);
        data_vec.reserve(length);
        for (size_t i = 0; i < length; i++) {
          FlValue *val = fl_value_get_list_value(data_value, i);
          if (fl_value_get_type(val) != FL_VALUE_TYPE_INT) {
            return FL_METHOD_RESPONSE(
                fl_method_error_response_new("INVALID_DATA", "Data must be a list of numbers for int64 type", nullptr));
          }
          data_vec.push_back(fl_value_get_int(val)); // Direct conversion works for int64
        }
      } else {
        return FL_METHOD_RESPONSE(
            fl_method_error_response_new("INVALID_DATA", "Data must be a list of numbers for int64 type", nullptr));
      }
      valueId = self->tensor_manager->createInt64Tensor(data_vec, shape);
    } else if (strcmp(source_type, "uint8") == 0) {
      std::vector<uint8_t> data_vec;
      if (fl_value_get_type(data_value) == FL_VALUE_TYPE_UINT8_LIST) {
        size_t data_size = fl_value_get_length(data_value);
        const uint8_t *uint_array = fl_value_get_uint8_list(data_value);
        data_vec.assign(uint_array, uint_array + data_size);
      } else if (fl_value_get_type(data_value) == FL_VALUE_TYPE_LIST) { // regular int list array
        size_t length = fl_value_get_length(data_value);
        data_vec.reserve(length);
        for (size_t i = 0; i < length; i++) {
          FlValue *val = fl_value_get_list_value(data_value, i);
          if (fl_value_get_type(val) != FL_VALUE_TYPE_INT) {
            return FL_METHOD_RESPONSE(
                fl_method_error_response_new("INVALID_DATA", "Data must be a list of numbers for int8 type", nullptr));
          }
          data_vec.push_back(static_cast<uint8_t>(fl_value_get_int(val))); // Explicit cast
        }
      } else {
        return FL_METHOD_RESPONSE(
            fl_method_error_response_new("INVALID_DATA", "Data must be a list of numbers for int8 type", nullptr));
      }
      valueId = self->tensor_manager->createUint8Tensor(data_vec, shape);
    } else if (strcmp(source_type, "bool") == 0) {
      std::vector<bool> data_vec;
      if (fl_value_get_type(data_value) == FL_VALUE_TYPE_LIST) {
        size_t length = fl_value_get_length(data_value);
        data_vec.reserve(length);
        for (size_t i = 0; i < length; i++) {
          FlValue *val = fl_value_get_list_value(data_value, i);
          if (fl_value_get_type(val) != FL_VALUE_TYPE_BOOL) {
            return FL_METHOD_RESPONSE(
                fl_method_error_response_new("INVALID_DATA", "Data must be a list of booleans for bool type", nullptr));
          }
          data_vec.push_back(fl_value_get_bool(val));
        }
      } else {
        return FL_METHOD_RESPONSE(
            fl_method_error_response_new("INVALID_DATA", "Data must be a list of booleans for bool type", nullptr));
      }
      valueId = self->tensor_manager->createBoolTensor(data_vec, shape);
    } else if (strcmp(source_type, "string") == 0) {
      std::vector<std::string> data_vec;
      if (fl_value_get_type(data_value) == FL_VALUE_TYPE_LIST) {
        size_t length = fl_value_get_length(data_value);
        data_vec.reserve(length);
        for (size_t i = 0; i < length; i++) {
          FlValue *val = fl_value_get_list_value(data_value, i);
          if (fl_value_get_type(val) != FL_VALUE_TYPE_STRING) {
            return FL_METHOD_RESPONSE(fl_method_error_response_new(
                "INVALID_DATA", "Data must be a list of strings for string type", nullptr));
          }
          data_vec.push_back(fl_value_get_string(val));
        }
      } else {
        return FL_METHOD_RESPONSE(
            fl_method_error_response_new("INVALID_DATA", "Data must be a list of strings for string type", nullptr));
      }
      valueId = self->tensor_manager->createStringTensor(data_vec, shape);
    } else {
      std::string error_message = "Unsupported source data type: ";
      error_message += source_type;
      return FL_METHOD_RESPONSE(fl_method_error_response_new("UNSUPPORTED_TYPE", error_message.c_str(), nullptr));
    }
  } catch (const std::exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("TENSOR_CREATION_ERROR", e.what(), nullptr));
  }

  g_autoptr(FlValue) result = fl_value_new_map();
  fl_value_set_string_take(result, "valueId", fl_value_new_string(valueId.c_str()));
  fl_value_set_string_take(result, "dataType", fl_value_new_string(source_type));

  // Add shape to response
  FlValue *shape_list = fl_value_new_list();
  for (const auto &dim : shape) {
    fl_value_append_take(shape_list, fl_value_new_int(dim));
  }
  fl_value_set_string_take(result, "shape", shape_list);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

static FlMethodResponse *convert_ort_value(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *value_id_value = fl_value_lookup_string(args, "valueId");
  FlValue *target_type_value = fl_value_lookup_string(args, "targetType");

  // Check if required arguments are provided
  if (value_id_value == nullptr || target_type_value == nullptr ||
      fl_value_get_type(value_id_value) != FL_VALUE_TYPE_STRING ||
      fl_value_get_type(target_type_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "Missing required arguments", nullptr));
  }

  // Get valueId and targetType
  const char *value_id = fl_value_get_string(value_id_value);
  const char *target_type = fl_value_get_string(target_type_value);

  std::string new_tensor_id;
  try {
    std::lock_guard<std::mutex> lock(self->mutex);

    new_tensor_id = self->tensor_manager->convertTensor(value_id, target_type);
  } catch (const std::exception &e) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("CONVERSION_ERROR", e.what(), nullptr));
  }

  std::vector<int64_t> shape = self->tensor_manager->getTensorShape(new_tensor_id);

  g_autoptr(FlValue) result = fl_value_new_map();
  fl_value_set_string_take(result, "valueId", fl_value_new_string(new_tensor_id.c_str()));
  fl_value_set_string_take(result, "dataType", fl_value_new_string(target_type)); // Use target type

  // Add shape
  FlValue *shape_list = fl_value_new_list();
  for (const auto &dim : shape) {
    fl_value_append_take(shape_list, fl_value_new_int(dim));
  }
  fl_value_set_string_take(result, "shape", shape_list);

  return FL_METHOD_RESPONSE(fl_method_success_response_new(result));
}

static FlMethodResponse *get_ort_value_data(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *value_id_value = fl_value_lookup_string(args, "valueId");

  if (value_id_value == nullptr || fl_value_get_type(value_id_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "Invalid value ID", nullptr));
  }

  const char *value_id = fl_value_get_string(value_id_value);

  FlValue *tensor_data = nullptr;
  try {
    tensor_data = self->tensor_manager->getTensorData(value_id);

    // If tensor_data is null, it means tensor wasn't found or is invalid
    if (tensor_data == nullptr || fl_value_get_type(tensor_data) == FL_VALUE_TYPE_NULL) {
      if (tensor_data != nullptr) {
        fl_value_unref(tensor_data);
      }
      return FL_METHOD_RESPONSE(
          fl_method_error_response_new("INVALID_VALUE", "Tensor not found or already being disposed", nullptr));
    }
    return FL_METHOD_RESPONSE(fl_method_success_response_new(tensor_data)); // tensor_data ownership transferred
  } catch (const std::exception &e) {
    if (tensor_data != nullptr) {
      fl_value_unref(tensor_data);
    }
    return FL_METHOD_RESPONSE(fl_method_error_response_new("DATA_EXTRACTION_ERROR", e.what(), nullptr));
  }
}

static FlMethodResponse *release_ort_value(FlutterOnnxruntimePlugin *self, FlValue *args) {
  FlValue *value_id_value = fl_value_lookup_string(args, "valueId");

  if (value_id_value == nullptr || fl_value_get_type(value_id_value) != FL_VALUE_TYPE_STRING) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new("INVALID_ARG", "Invalid value ID", nullptr));
  }

  const char *value_id = fl_value_get_string(value_id_value);

  self->tensor_manager->releaseTensor(value_id);

  return FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_null()));
}
