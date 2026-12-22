/// Files for voice and video messages: where to record, how to read a finished
/// recording, and how to play decrypted bytes. Android uses temporary files,
/// the web uses blob: URLs.
export 'media_file_io.dart' if (dart.library.js_interop) 'media_file_web.dart';
