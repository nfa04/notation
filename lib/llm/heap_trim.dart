// Gives back the memory the allocator holds on to after a session was loaded or closed (see [trimHeap]).
export 'heap_trim_stub.dart' if (dart.library.ffi) 'heap_trim_ffi.dart';
