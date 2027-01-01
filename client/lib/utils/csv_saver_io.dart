import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

Future<String?> saveCsvBytes({
  required String fileName,
  required Uint8List bytes,
}) async {
  final savedPath = await FilePicker.platform.saveFile(
    dialogTitle: 'Export extraction table as CSV',
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: const <String>['csv'],
    bytes: bytes,
  );
  if (savedPath != null &&
      (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    final file = File(savedPath);
    await file.writeAsBytes(bytes, flush: true);
  }
  return savedPath;
}
