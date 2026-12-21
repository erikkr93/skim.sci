import 'dart:io';
import 'dart:typed_data';

/// Attempts to decode a zlib/FlateDecode byte stream using `dart:io`.
Uint8List? tryInflateZlibBytes(Uint8List compressed) {
  try {
    return Uint8List.fromList(zlib.decode(compressed));
  } catch (_) {
    return null;
  }
}
