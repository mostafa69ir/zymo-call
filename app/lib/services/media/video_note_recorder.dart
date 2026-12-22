import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

import 'media_file.dart';
import 'recorded_media.dart';

/// Records a short video message with the front camera (like WhatsApp's
/// round video messages). Kept small: 480p-ish at about 1 Mbit/s.
class VideoNoteRecorder {
  CameraController? controller;
  DateTime? _startedAt;
  bool _recording = false;

  /// Starts the camera and recording; returns an error message, or null.
  Future<String?> start() async {
    final List<CameraDescription> cameras;
    try {
      cameras = await availableCameras();
    } catch (_) {
      return 'Allow the camera and microphone to send video messages.';
    }
    if (cameras.isEmpty) return 'No camera found on this device.';
    final camera = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.front,
      orElse: () => cameras.first,
    );
    final c = CameraController(
      camera,
      ResolutionPreset.medium,
      enableAudio: true,
      videoBitrate: 1000000,
      audioBitrate: 64000,
    );
    controller = c;
    try {
      await c.initialize();
      await c.startVideoRecording();
    } on CameraException catch (e) {
      await _dispose();
      if (e.code.contains('Denied') || e.code.contains('denied') || e.code.contains('Permission')) {
        return 'Allow the camera and microphone to send video messages.';
      }
      return 'Could not start the camera (${e.code}).';
    }
    _recording = true;
    _startedAt = DateTime.now();
    return null;
  }

  /// Stops and returns the recording (null if nothing was recorded).
  Future<RecordedMedia?> stop() async {
    final c = controller;
    if (c == null || !_recording) return null;
    final durationMs = DateTime.now().difference(_startedAt!).inMilliseconds;
    final file = await c.stopVideoRecording();
    _recording = false;
    final bytes = await file.readAsBytes();
    var mime = file.mimeType;
    if (mime == null || mime.isEmpty) {
      final name = file.name.toLowerCase();
      mime = name.endsWith('.webm')
          ? 'video/webm'
          : name.endsWith('.mov')
              ? 'video/quicktime'
              : 'video/mp4';
    }
    if (!kIsWeb) await deleteRecording(file.path);
    await _dispose();
    final ext = mediaExtFor(mime, video: true);
    return RecordedMedia(
      bytes: bytes,
      mime: mime,
      fileName: 'Video message ${DateTime.now().millisecondsSinceEpoch}.$ext',
      durationMs: durationMs,
    );
  }

  /// Stops and throws the recording away.
  Future<void> cancel() async {
    final c = controller;
    if (c != null && _recording) {
      try {
        final file = await c.stopVideoRecording();
        if (!kIsWeb) await deleteRecording(file.path);
      } catch (_) {}
    }
    _recording = false;
    await _dispose();
  }

  Future<void> _dispose() async {
    final c = controller;
    controller = null;
    try {
      await c?.dispose();
    } catch (_) {}
  }
}
