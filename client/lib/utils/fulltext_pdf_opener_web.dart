import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

class _PreviewTabHandle {
  const _PreviewTabHandle(this.window);
  final web.Window window;
}

Object? preparePdfPreviewTab({required String title}) {
  try {
    final win = web.window.open('', '_blank');
    if (win != null) {
      win.document.title = 'Loading $title...';
      return _PreviewTabHandle(win);
    }
    return null;
  } catch (_) {
    return null;
  }
}

void closePdfPreviewTab(Object? tabHandle) {
  if (tabHandle is _PreviewTabHandle) {
    try {
      tabHandle.window.close();
    } catch (_) {}
  }
}

void _triggerPdfDownload(String url, String fileName) {
  final doc = web.window.document;
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = fileName
    ..style.display = 'none';
  doc.body?.append(anchor);
  anchor.click();
  anchor.remove();
}

Future<String> openStoredPdfBytes({
  required Uint8List bytes,
  required String fileName,
  Object? tabHandle,
  Future<String> Function()? createSignedUrl,
}) async {
  final blob = web.Blob(
    <JSUint8Array>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/pdf'),
  );
  final url = web.URL.createObjectURL(blob);
  Timer(const Duration(minutes: 5), () {
    web.URL.revokeObjectURL(url);
  });

  if (tabHandle is _PreviewTabHandle) {
    try {
      tabHandle.window.location.href = url;
      return '';
    } catch (_) {
      closePdfPreviewTab(tabHandle);
    }
  }

  final win = web.window.open(url, '_blank');
  if (win == null) {
    _triggerPdfDownload(url, fileName);
    return 'Popup blocked — downloaded $fileName instead.';
  }
  return '';
}
