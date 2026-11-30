import 'dart:typed_data';

/// The 16 kHz mono sound of a media file, decoded as it is asked for. What the file says about itself is known at once; the sound comes
/// in blocks through [chunks] (listen once). Always [close] it: that ends the decoder (and its isolate) even if [chunks] was never read.
abstract class MediaPcm {
  String get codec;
  int get sampleRate;
  int get channels;
  double? get seconds;
  Stream<Float32List> chunks();
  Future<void> close();
}

/// A decoder failure that is not an AudioFormatException (that one arrives as itself), with the text of what went wrong.
class MediaDecodeError implements Exception {
  final String message;
  const MediaDecodeError(this.message);
  @override
  String toString() => message;
}
