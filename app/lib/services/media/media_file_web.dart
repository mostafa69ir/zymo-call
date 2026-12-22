import 'dart:js_interop';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';
import 'package:web/web.dart' as web;

/// On the web the recorder keeps the recording in memory; no path is needed.
Future<String> tempRecordPath(String ext) async => '';

/// Bytes of a finished recording (a blob: URL on the web).
Future<Uint8List> readRecording(String pathOrUrl) async {
  final response = await http.get(Uri.parse(pathOrUrl));
  return response.bodyBytes;
}

/// Frees a recording's blob: URL; never throws.
Future<void> deleteRecording(String? pathOrUrl) async {
  if (pathOrUrl == null || !pathOrUrl.startsWith('blob:')) return;
  try {
    web.URL.revokeObjectURL(pathOrUrl);
  } catch (_) {}
}

final Map<String, String> _blobUrls = {};

/// A player for decrypted media bytes, through a blob: URL kept per [key].
Future<VideoPlayerController> controllerForBytes(Uint8List bytes, String mime, String key) async {
  final url = _blobUrls.putIfAbsent(key, () {
    final blob = web.Blob(<JSAny>[bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
    return web.URL.createObjectURL(blob);
  });
  return VideoPlayerController.networkUrl(Uri.parse(url));
}
