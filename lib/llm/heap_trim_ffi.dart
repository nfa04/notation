import 'dart:ffi' as ffi;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show debugPrint;

int Function(int)? _trim;
bool _tried = false;

/// Gives the free memory the allocator (glibc, Linux) holds on to back to the system. Loading the plan of a MIGraphX session passes
/// through about 2.3 GB of temporary memory that is freed afterwards, but the allocator keeps it (the process stayed at 7.5 GB with two
/// sessions open and 19 GB when more were loaded one after another; after this call it is 2.6 GB). Cheap enough to call after a load or a
/// close, not after every run.
void trimHeap() {
  if (!_tried) {
    _tried = true;
    if (Platform.isLinux) {
      try {
        _trim = ffi.DynamicLibrary.process().lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>('malloc_trim');
      } catch (e) {
        debugPrint('onnx: malloc_trim is not there ($e)');
      }
    }
  }
  _trim?.call(0);
}
