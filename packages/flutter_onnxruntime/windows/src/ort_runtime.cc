#include "ort_runtime.h"

#include <windows.h>

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <mutex>
#include <string>
#include <vector>

namespace {

std::once_flag g_once;
HMODULE g_module = nullptr;
std::string g_active;
std::string g_error;
std::string g_version;

std::wstring utf8ToWide(const std::string &text) {
  if (text.empty()) return {};
  int needed = MultiByteToWideChar(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), nullptr, 0);
  if (needed <= 0) return {};
  std::wstring out(static_cast<size_t>(needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), &out[0], needed);
  return out;
}

std::string wideToUtf8(const std::wstring &text) {
  if (text.empty()) return {};
  int needed = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  if (needed <= 0) return {};
  std::string out(static_cast<size_t>(needed), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()), &out[0], needed, nullptr, nullptr);
  return out;
}

std::wstring readEnvVar(const wchar_t *name) {
  DWORD len = GetEnvironmentVariableW(name, nullptr, 0);
  if (len == 0) return {};
  std::wstring buf(static_cast<size_t>(len), L'\0');
  DWORD written = GetEnvironmentVariableW(name, &buf[0], len);
  if (written == 0) return {};
  buf.resize(static_cast<size_t>(written));
  return buf;
}

std::wstring configDirW() {
  std::wstring base = readEnvVar(L"LOCALAPPDATA");
  if (base.empty()) base = readEnvVar(L"APPDATA");
  if (base.empty()) return {};
  return base + L"\\flutter_onnxruntime";
}

std::wstring configFileW() {
  std::wstring dir = configDirW();
  return dir.empty() ? std::wstring{} : dir + L"\\library";
}

std::string readChosen() {
  std::wstring env = readEnvVar(L"FLUTTER_ONNXRUNTIME_LIBRARY");
  if (!env.empty()) return wideToUtf8(env);
  std::wstring file = configFileW();
  if (file.empty()) return {};
  std::ifstream in(file);
  std::string line;
  if (in && std::getline(in, line)) {
    while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) {
      line.pop_back();
    }
    return line;
  }
  return {};
}

bool makeDirsW(const std::wstring &path) {
  if (path.empty()) return false;
  for (size_t i = 0; i < path.size(); ++i) {
    wchar_t ch = path[i];
    if (ch != L'\\' && ch != L'/') continue;
    // Skip drive root like "C:\"
    if (i == 2 && path[1] == L':') continue;
    std::wstring sub = path.substr(0, i);
    if (!sub.empty()) {
      DWORD attrs = GetFileAttributesW(sub.c_str());
      if (attrs == INVALID_FILE_ATTRIBUTES) {
        if (!CreateDirectoryW(sub.c_str(), nullptr) && GetLastError() != ERROR_ALREADY_EXISTS) {
          return false;
        }
      }
    }
  }
  DWORD attrs = GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES) {
    return CreateDirectoryW(path.c_str(), nullptr) || GetLastError() == ERROR_ALREADY_EXISTS;
  }
  return (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

int parseMinorVersion(const char *version_str) {
  if (version_str == nullptr) return 0;
  const char *dot = version_str;
  while (*dot != '\0' && *dot != '.') ++dot;
  if (*dot != '.') return 0;
  ++dot;
  int minor = 0;
  while (*dot >= '0' && *dot <= '9') {
    minor = minor * 10 + (*dot - '0');
    ++dot;
  }
  return minor;
}

const OrtApi *negotiate(const OrtApiBase *base) {
  if (base == nullptr) return nullptr;
  int minor = parseMinorVersion(base->GetVersionString());
  int v = minor < ORT_API_VERSION ? minor : ORT_API_VERSION;
  return v >= 22 ? base->GetApi(static_cast<uint32_t>(v)) : nullptr;
}

std::string formatWinError(DWORD err) {
  LPSTR buffer = nullptr;
  DWORD size = FormatMessageA(
      FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS,
      nullptr,
      err,
      MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
      reinterpret_cast<LPSTR>(&buffer),
      0,
      nullptr);
  std::string message;
  if (size > 0 && buffer != nullptr) {
    message.assign(buffer, size);
    while (!message.empty() && (message.back() == '\r' || message.back() == '\n' || message.back() == ' ')) {
      message.pop_back();
    }
    LocalFree(buffer);
  } else {
    message = "Windows error " + std::to_string(err);
  }
  return message;
}

void doInit() {
  const OrtApiBase *base = nullptr;
  std::string chosen = readChosen();
  if (!chosen.empty()) {
    std::wstring wide_path = utf8ToWide(chosen);
    HMODULE handle = wide_path.empty()
                         ? nullptr
                         : LoadLibraryExW(
                               wide_path.c_str(),
                               nullptr,
                               LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
    if (handle == nullptr) {
      g_error = "could not open " + chosen + ": " + formatWinError(GetLastError());
    } else {
      using GetApiBaseFn = const OrtApiBase *(ORT_API_CALL *)();
      auto getBase = reinterpret_cast<GetApiBaseFn>(GetProcAddress(handle, "OrtGetApiBase"));
      if (getBase == nullptr) {
        g_error = chosen + " is not an ONNX Runtime library (no OrtGetApiBase)";
        FreeLibrary(handle);
      } else {
        const OrtApiBase *candidate = getBase();
        if (negotiate(candidate) == nullptr) {
          g_error = chosen + " is too old (needs ONNX Runtime 1.22 or newer)";
          FreeLibrary(handle);
        } else {
          base = candidate;
          g_module = handle;
          g_active = chosen;
        }
      }
    }
    if (!g_error.empty()) {
      std::cerr << "flutter_onnxruntime: " << g_error << "; using the bundled runtime" << std::endl;
    }
  }
  if (base == nullptr) {
    base = OrtGetApiBase();
    if (g_module == nullptr) {
      g_module = GetModuleHandleW(L"onnxruntime.dll");
    }
  }
  Ort::InitApi(negotiate(base));
  const char *ver = base != nullptr ? base->GetVersionString() : nullptr;
  g_version = ver != nullptr ? ver : "";
}

} // namespace

namespace ort_runtime {

void init() { std::call_once(g_once, doInit); }

std::string activePath() {
  init();
  return g_active;
}

std::string loadError() {
  init();
  return g_error;
}

std::string version() {
  init();
  return g_version;
}

std::string chooseForNextStart(const std::string &path) {
  std::wstring file = configFileW();
  if (file.empty()) return "no config folder (LOCALAPPDATA is not set)";
  if (path.empty()) {
    if (!DeleteFileW(file.c_str()) && GetLastError() != ERROR_FILE_NOT_FOUND) {
      return "could not remove config file: " + formatWinError(GetLastError());
    }
    return "";
  }
  std::wstring wide_path = utf8ToWide(path);
  if (wide_path.empty()) return "invalid path encoding";
  DWORD attrs = GetFileAttributesW(wide_path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    return "no such file: " + path;
  }
  std::wstring dir = configDirW();
  if (!makeDirsW(dir)) return "could not create config folder";
  std::ofstream out(file, std::ios::trunc | std::ios::binary);
  if (!out) return "could not write config file";
  out << path << "\n";
  return "";
}

std::string chosenForNextStart() { return readChosen(); }

bool appendDirectML(OrtSessionOptions *options, int device_id, std::string &error_out) {
  init();
  HMODULE mod = g_module != nullptr ? g_module : GetModuleHandleW(L"onnxruntime.dll");
  if (mod != nullptr) {
    using AppendDmlFn = OrtStatus *(ORT_API_CALL *)(OrtSessionOptions *, int);
    auto append_dml = reinterpret_cast<AppendDmlFn>(GetProcAddress(mod, "OrtSessionOptionsAppendExecutionProvider_DML"));
    if (append_dml != nullptr) {
      OrtStatus *status = append_dml(options, device_id);
      if (status != nullptr) {
        const char *msg = Ort::GetApi().GetErrorMessage(status);
        error_out = msg != nullptr ? msg : "DirectML execution provider failed";
        Ort::GetApi().ReleaseStatus(status);
        return false;
      }
      return true;
    }
  }
  std::string device_str = std::to_string(device_id);
  const char *keys[] = {"device_id"};
  const char *values[] = {device_str.c_str()};
  OrtStatus *status = Ort::GetApi().SessionOptionsAppendExecutionProvider(options, "DML", keys, values, 1);
  if (status != nullptr) {
    const char *msg = Ort::GetApi().GetErrorMessage(status);
    error_out = msg != nullptr ? msg : "DirectML provider is not available in this ONNX Runtime build";
    Ort::GetApi().ReleaseStatus(status);
    return false;
  }
  return true;
}

} // namespace ort_runtime
