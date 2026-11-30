{{flutter_js}}
{{flutter_build_config}}

// The build has a WebAssembly version (flutter build web --wasm) and a JavaScript one. Flutter's loader takes the WebAssembly one only
// in Chromium-based browsers unless told otherwise; this allows it in Firefox (gecko) and Safari (webkit) too. A browser without
// WasmGC (Safari before 18.2, Firefox before 120) still gets the JavaScript version.
_flutter.loader.load({
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  },
  config: {
    wasmAllowList: { blink: true, gecko: true, webkit: true },
  },
});
