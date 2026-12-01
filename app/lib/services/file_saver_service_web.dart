import 'dart:js_interop';
import 'dart:typed_data';

@JS('zymoFiles.download')
external void _jsDownload(JSUint8Array bytes, String fileName, String mimeType);

/// Web: downloads a decrypted attachment through the browser (`web/files.js`).
class FileSaverService {
  FileSaverService._();

  static Future<bool> save(Uint8List bytes, String fileName, String mimeType) async {
    try {
      _jsDownload(bytes.toJS, fileName, mimeType);
      return true;
    } catch (_) {
      return false;
    }
  }
}
