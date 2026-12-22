import 'dart:typed_data';

/// A finished voice or video recording, ready to encrypt and send.
class RecordedMedia {
  const RecordedMedia({
    required this.bytes,
    required this.mime,
    required this.fileName,
    required this.durationMs,
  });

  final Uint8List bytes;
  final String mime;
  final String fileName;
  final int durationMs;
}

/// File extension for a recording's MIME type ("audio/webm;codecs=opus" → "webm").
String mediaExtFor(String mime, {required bool video}) {
  final m = mime.toLowerCase();
  if (m.contains('webm')) return 'webm';
  if (m.contains('ogg') || m.contains('opus')) return 'ogg';
  if (m.contains('quicktime')) return 'mov';
  if (m.contains('mp4') || m.contains('m4a') || m.contains('aac')) return video ? 'mp4' : 'm4a';
  return video ? 'mp4' : 'm4a';
}
