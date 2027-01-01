import 'dart:typed_data';

Object? preparePdfPreviewTab({required String title}) => null;

void closePdfPreviewTab(Object? tabHandle) {}

Future<String> openStoredPdfBytes({
  required Uint8List bytes,
  required String fileName,
  Object? tabHandle,
  Future<String> Function()? createSignedUrl,
}) async {
  throw UnsupportedError('Opening stored PDFs is not supported on this platform.');
}
