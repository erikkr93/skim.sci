import 'dart:io';
import 'dart:typed_data';

import 'package:url_launcher/url_launcher.dart';

Object? preparePdfPreviewTab({required String title}) => null;

void closePdfPreviewTab(Object? tabHandle) {}

String _sanitizeFileName(String raw) {
  final cleaned = raw
      .trim()
      .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  if (cleaned.isEmpty) return 'paper.pdf';
  return cleaned.toLowerCase().endsWith('.pdf') ? cleaned : '$cleaned.pdf';
}

Future<String> openStoredPdfBytes({
  required Uint8List bytes,
  required String fileName,
  Object? tabHandle,
  Future<String> Function()? createSignedUrl,
}) async {
  final safeName = _sanitizeFileName(fileName);
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    final cacheDir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}skim_sci_fulltext',
    );
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    final file = File('${cacheDir.path}${Platform.pathSeparator}$safeName');
    await file.writeAsBytes(bytes, flush: true);
    final ok = await launchUrl(
      Uri.file(file.path),
      mode: LaunchMode.externalApplication,
    );
    if (!ok) {
      return 'Saved to ${file.path}, but could not launch a PDF viewer.';
    }
    return '';
  }

  // Mobile (Android / iOS): open a short-lived signed URL externally to avoid
  // FileUriExposedException on Android.
  if (createSignedUrl == null) {
    throw StateError('No signed URL provider supplied for mobile PDF viewer.');
  }
  final signedUrl = await createSignedUrl();
  final uri = Uri.tryParse(signedUrl);
  if (uri == null) {
    throw StateError('Invalid signed URL returned for PDF.');
  }
  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok) {
    return 'Could not open PDF viewer for this file.';
  }
  return '';
}
