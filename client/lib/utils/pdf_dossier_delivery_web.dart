import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:web/web.dart' as web;

import '../widgets/pdf_export_options_dialog.dart';

void _triggerDownload(String url, String filename) {
  final doc = web.window.document;
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = filename
    ..style.display = 'none';
  doc.body?.append(anchor);
  anchor.click();
  anchor.remove();
}

Future<String> deliverPdfDossier({
  required Uint8List bytes,
  required String filename,
  required PdfDossierAction action,
  required PdfPageFormat pageFormat,
}) async {
  final blob = web.Blob(
    <JSUint8Array>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/pdf'),
  );
  final url = web.URL.createObjectURL(blob);
  Timer(const Duration(minutes: 2), () {
    web.URL.revokeObjectURL(url);
  });

  if (action == PdfDossierAction.preview) {
    final win = web.window.open(url, '_blank');
    if (win == null) {
      _triggerDownload(url, filename);
      return 'Popup blocked — downloaded $filename instead.';
    }
    return 'Opened $filename in a new tab.';
  }

  _triggerDownload(url, filename);
  return 'Downloaded $filename.';
}
