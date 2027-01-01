import 'dart:typed_data';

Future<String?> saveCsvBytes({
  required String fileName,
  required Uint8List bytes,
}) async {
  throw UnsupportedError('CSV export is not supported on this platform.');
}
