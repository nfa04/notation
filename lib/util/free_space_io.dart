import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';

/// Whether [bytes] can be written beside the file at [path]: they are, to `<path>.room`, which is deleted at once (there is no way to
/// ask that every system has). One that a stopped run left is overwritten, and deleted, by the next call.
Future<bool> hasRoomBeside(String path, int bytes) async {
  final file = File('$path.room');
  RandomAccessFile? out;
  try {
    out = await file.open(mode: FileMode.write);
    final block = Uint8List(1 << 22)..fillRange(0, 1 << 22, 0x5a);
    for (var left = bytes; left > 0; left -= block.length) {
      await out.writeFrom(block, 0, min(left, block.length));
    }
    await out.flush();
    return true;
  } on FileSystemException {
    return false;
  } finally {
    try {
      await out?.close();
    } on FileSystemException {
      // (a full disk can fail the close as well)
    }
    try {
      await file.delete();
    } on FileSystemException {
      // (it was never made)
    }
  }
}
