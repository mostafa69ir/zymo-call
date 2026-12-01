import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Android / iOS: lets the user choose where to save a decrypted attachment.
class FileSaverService {
  FileSaverService._();

  /// Returns true if the file was saved.
  static Future<bool> save(Uint8List bytes, String fileName, String mimeType) async {
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save file',
      fileName: fileName,
      bytes: bytes,
    );
    return path != null;
  }
}
