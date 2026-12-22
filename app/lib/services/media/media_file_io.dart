import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

/// A new temporary path for a recording, e.g. ".../voice_123.m4a".
Future<String> tempRecordPath(String ext) async {
  final dir = await getTemporaryDirectory();
  return '${dir.path}/rec_${DateTime.now().millisecondsSinceEpoch}.$ext';
}

/// Bytes of a finished recording (a file path on Android).
Future<Uint8List> readRecording(String pathOrUrl) => File(pathOrUrl).readAsBytes();

/// Removes a temporary recording; never throws.
Future<void> deleteRecording(String? pathOrUrl) async {
  if (pathOrUrl == null || pathOrUrl.isEmpty) return;
  try {
    final f = File(pathOrUrl);
    if (await f.exists()) await f.delete();
  } catch (_) {}
}

/// A player for decrypted media bytes. [key] names the cached copy, so the same
/// message is written to disk only once.
Future<VideoPlayerController> controllerForBytes(Uint8List bytes, String mime, String key) async {
  final dir = await getTemporaryDirectory();
  final ext = _extFor(mime);
  final safeKey = key.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  final file = File('${dir.path}/zm_$safeKey.$ext');
  if (!await file.exists() || await file.length() != bytes.length) {
    await file.writeAsBytes(bytes, flush: true);
  }
  return VideoPlayerController.file(file);
}

String _extFor(String mime) {
  final m = mime.toLowerCase();
  if (m.contains('webm')) return 'webm';
  if (m.contains('ogg') || m.contains('opus')) return 'ogg';
  if (m.startsWith('audio/mp4') || m.contains('m4a') || m.contains('aac')) return 'm4a';
  if (m.contains('mpeg')) return 'mp3';
  if (m.contains('quicktime')) return 'mov';
  return 'mp4';
}
