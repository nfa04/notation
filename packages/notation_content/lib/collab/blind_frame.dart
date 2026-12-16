import 'dart:convert';
import 'dart:typed_data';

/// Binary frame envelope shared with the Notation server's blind-mode rooms (`rust/notation_server/src/blind/codec.rs`).
///
/// Layout:
/// - `[0..4]`: big-endian `uint32` `headerLen` (`1..=maxBlindHeaderBytes`)
/// - `[4..4 + headerLen]`: UTF-8 JSON object header
/// - `[4 + headerLen..]`: optional opaque sealed payload bytes
class BlindFrame {
  final Map<String, Object?> header;
  final Uint8List payload;

  const BlindFrame(this.header, this.payload);
}

const int maxBlindHeaderBytes = 64 * 1024;

Uint8List encodeBlindFrame(Map<String, Object?> header, [Uint8List? payload]) {
  final hdrBytes = utf8.encode(jsonEncode(header));
  final pay = payload ?? Uint8List(0);
  final out = Uint8List(4 + hdrBytes.length + pay.length);
  ByteData.sublistView(out, 0, 4).setUint32(0, hdrBytes.length, Endian.big);
  out.setRange(4, 4 + hdrBytes.length, hdrBytes);
  if (pay.isNotEmpty) out.setRange(4 + hdrBytes.length, out.length, pay);
  return out;
}

BlindFrame? decodeBlindFrame(Uint8List bytes) {
  if (bytes.length < 4) return null;
  final headerLen = ByteData.sublistView(bytes, 0, 4).getUint32(0, Endian.big);
  if (headerLen == 0 || headerLen > maxBlindHeaderBytes) return null;
  final end = 4 + headerLen;
  if (end > bytes.length) return null;
  try {
    final decoded = jsonDecode(utf8.decode(Uint8List.sublistView(bytes, 4, end)));
    if (decoded is! Map) return null;
    final payload = end == bytes.length ? Uint8List(0) : Uint8List.sublistView(bytes, end);
    return BlindFrame(decoded.cast<String, Object?>(), payload);
  } catch (_) {
    return null;
  }
}
