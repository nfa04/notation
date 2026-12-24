{{flutter_js}}
{{flutter_build_config}}

// The build has a WebAssembly version (flutter build web --wasm) and a JavaScript one. Flutter's loader takes the WebAssembly one only
// in Chromium-based browsers unless told otherwise; this allows it in Firefox (gecko) and Safari (webkit) too. A browser without
// WasmGC (Safari before 18.2, Firefox before 120) still gets the JavaScript version.
//
// fontFallbackBaseUrl: Flutter fetches a Noto font whenever a text has characters the app's own fonts lack (Chinese, Arabic, emoji ...),
// and Roboto at every start of a build made without --no-web-resources-cdn, from fonts.gstatic.com unless told otherwise, which
// gives Google the IP address of the reader. They are kept in fallback_fonts/ (tool/fallback_fonts.py). It has to be a whole
// address with a slash at the end: the engine looks for a relative one of Roboto in assets/.
_flutter.loader.load({
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  },
  config: {
    wasmAllowList: { blink: true, gecko: true, webkit: true },
    fontFallbackBaseUrl: new URL('fallback_fonts/', document.baseURI).href,
  },
});
