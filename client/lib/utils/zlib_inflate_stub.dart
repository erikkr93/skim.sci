import 'dart:typed_data';

/// Web/fallback stub where `dart:io` zlib decoding is unavailable.
Uint8List? tryInflateZlibBytes(Uint8List compressed) => null;
