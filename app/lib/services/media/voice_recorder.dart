import 'package:record/record.dart';

import 'media_file.dart';
import 'recorded_media.dart';

/// Records a voice message from the microphone (AAC where the platform has it,
/// otherwise Opus, as in Chrome and Firefox).
class VoiceRecorder {
  final AudioRecorder _recorder = AudioRecorder();
  DateTime? _startedAt;
  String _mime = 'audio/mp4';
  String _ext = 'm4a';
  bool _started = false;

  /// Starts recording; returns an error message, or null when recording.
  Future<String?> start() async {
    if (!await _recorder.hasPermission()) {
      return 'Allow the microphone to send voice messages.';
    }
    var encoder = AudioEncoder.aacLc;
    if (!await _recorder.isEncoderSupported(AudioEncoder.aacLc)) {
      encoder = AudioEncoder.opus;
      _mime = 'audio/webm';
      _ext = 'webm';
    }
    final path = await tempRecordPath(_ext);
    await _recorder.start(
      RecordConfig(encoder: encoder, bitRate: 48000, sampleRate: 44100, numChannels: 1),
      path: path,
    );
    _started = true;
    _startedAt = DateTime.now();
    return null;
  }

  /// Stops and returns the recording (null if nothing was recorded).
  Future<RecordedMedia?> stop() async {
    if (!_started) return null;
    final durationMs = DateTime.now().difference(_startedAt!).inMilliseconds;
    final out = await _recorder.stop();
    _started = false;
    await _recorder.dispose();
    if (out == null || out.isEmpty) return null;
    final bytes = await readRecording(out);
    await deleteRecording(out);
    return RecordedMedia(
      bytes: bytes,
      mime: _mime,
      fileName: 'Voice message ${DateTime.now().millisecondsSinceEpoch}.$_ext',
      durationMs: durationMs,
    );
  }

  /// Stops and throws the recording away.
  Future<void> cancel() async {
    try {
      if (_started) await _recorder.cancel();
    } catch (_) {}
    _started = false;
    try {
      await _recorder.dispose();
    } catch (_) {}
  }
}
