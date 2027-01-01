import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../widgets/pdf_export_options_dialog.dart';

Future<String> deliverPdfDossier({
  required Uint8List bytes,
  required String filename,
  required PdfDossierAction action,
  required PdfPageFormat pageFormat,
}) async {
  if (action == PdfDossierAction.preview) {
    await Printing.layoutPdf(
      name: filename,
      format: pageFormat,
      onLayout: (_) async => bytes,
    );
  } else {
    await Printing.sharePdf(
      bytes: bytes,
      filename: filename,
    );
  }
  return '';
}
