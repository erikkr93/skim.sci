import 'dart:typed_data';

import 'package:pdf/pdf.dart';

import '../widgets/pdf_export_options_dialog.dart';

Future<String> deliverPdfDossier({
  required Uint8List bytes,
  required String filename,
  required PdfDossierAction action,
  required PdfPageFormat pageFormat,
}) async {
  throw UnsupportedError('PDF export is not supported on this platform.');
}
