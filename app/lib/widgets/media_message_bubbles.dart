import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../services/media/media_file.dart';
import '../services/media/webm_duration.dart';
import '../theme/app_theme.dart';

/// "0:07", "1:23".
String formatMediaDuration(Duration d) {
  final s = d.inSeconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// Only one voice or video message plays at a time, like WhatsApp.
class _NowPlaying {
  static VideoPlayerController? current;

  static void take(VideoPlayerController c) {
    final old = current;
    if (old != null && old != c) {
      try {
        old.pause();
      } catch (_) {}
    }
    current = c;
  }

  static void release(VideoPlayerController c) {
    if (current == c) current = null;
  }
}

/// Shared loading/playing logic for both bubbles.
mixin _MediaPlayback<T extends StatefulWidget> on State<T> {
  VideoPlayerController? controller;
  bool loading = false;
  bool failed = false;

  /// What the player said went wrong (shown small, to help find the cause).
  String? errorText;

  String get mediaId;
  String get mediaMime;
  int? get mediaDurationMs;
  Future<Uint8List> Function() get loadBytes;

  Future<void> togglePlay() async {
    // After an error, start over with a fresh player on the next tap.
    if (failed && controller != null) disposePlayback();
    final c = controller;
    if (c != null) {
      if (c.value.isPlaying) {
        await c.pause();
      } else {
        if (c.value.position >= c.value.duration - const Duration(milliseconds: 200)) {
          await c.seekTo(Duration.zero);
        }
        _NowPlaying.take(c);
        await c.play();
      }
      if (mounted) setState(() {});
      return;
    }
    if (loading) return;
    setState(() {
      loading = true;
      failed = false;
      errorText = null;
    });
    try {
      var bytes = await loadBytes();
      if (bytes.isEmpty) throw StateError('empty');
      // Browser recordings (WebM) have no length inside; add it, or the
      // player sees "Infinity" and won't start.
      final duration = mediaDurationMs ?? 0;
      if (duration > 0 && mediaMime.toLowerCase().contains('webm')) {
        bytes = fixWebmDuration(bytes, duration);
      }
      final created = await controllerForBytes(bytes, mediaMime, mediaId);
      await created.initialize();
      if (!mounted) {
        await created.dispose();
        return;
      }
      created.addListener(_onTick);
      controller = created;
      _NowPlaying.take(created);
      await created.play();
    } catch (e) {
      failed = true;
      errorText = _describe(e);
    }
    if (mounted) setState(() => loading = false);
  }

  static String _describe(Object e) {
    final s = e.toString();
    return s.length > 120 ? '${s.substring(0, 120)}…' : s;
  }

  void _onTick() {
    final c = controller;
    if (c == null || !mounted) return;
    if (c.value.hasError && !failed) {
      // e.g. the browser can't decode this file, or refused to start sound.
      failed = true;
      errorText = c.value.errorDescription;
      debugPrint('[Media] ${widget.runtimeType} $mediaId ($mediaMime): ${c.value.errorDescription}');
    }
    // Back to the start when it ends, ready to play again.
    if (!c.value.isPlaying &&
        c.value.duration > Duration.zero &&
        c.value.position >= c.value.duration - const Duration(milliseconds: 150)) {
      c.seekTo(Duration.zero);
    }
    setState(() {});
  }

  void disposePlayback() {
    final c = controller;
    controller = null;
    if (c != null) {
      c.removeListener(_onTick);
      _NowPlaying.release(c);
      c.dispose();
    }
  }
}

/// A voice message: play button, progress bar and length.
class VoiceMessageBubble extends StatefulWidget {
  const VoiceMessageBubble({
    super.key,
    required this.messageId,
    required this.mime,
    required this.durationMs,
    required this.load,
    required this.textColor,
    required this.metaColor,
  });

  final String messageId;
  final String mime;
  final int? durationMs;
  final Future<Uint8List> Function() load;
  final Color textColor;
  final Color metaColor;

  @override
  State<VoiceMessageBubble> createState() => _VoiceMessageBubbleState();
}

class _VoiceMessageBubbleState extends State<VoiceMessageBubble>
    with _MediaPlayback<VoiceMessageBubble> {
  @override
  String get mediaId => widget.messageId;
  @override
  String get mediaMime => widget.mime;
  @override
  int? get mediaDurationMs => widget.durationMs;
  @override
  Future<Uint8List> Function() get loadBytes => widget.load;

  @override
  void dispose() {
    disposePlayback();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final playing = !failed && (c?.value.isPlaying ?? false);
    final total = (c != null && c.value.duration > Duration.zero)
        ? c.value.duration
        : Duration(milliseconds: widget.durationMs ?? 0);
    final position = c?.value.position ?? Duration.zero;
    final progress = total.inMilliseconds == 0
        ? 0.0
        : (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);

    return SizedBox(
      width: 250,
      child: Row(
        children: [
          SizedBox(
            width: 42,
            height: 42,
            child: loading
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: CircularProgressIndicator(strokeWidth: 2.4, color: AppTheme.brandAccent),
                  )
                : IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: playing ? 'Pause' : 'Play',
                    icon: Icon(
                      failed
                          ? Icons.error_outline_rounded
                          : playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                      size: 34,
                      color: failed ? Colors.redAccent : widget.textColor,
                    ),
                    onPressed: togglePlay,
                  ),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                    activeTrackColor: AppTheme.brandAccent,
                    inactiveTrackColor: widget.metaColor.withValues(alpha: 0.35),
                    thumbColor: AppTheme.brandAccent,
                  ),
                  child: Slider(
                    value: progress,
                    onChanged: c == null
                        ? null
                        : (v) => c.seekTo(Duration(milliseconds: (v * total.inMilliseconds).round())),
                  ),
                ),
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 12),
                  child: Row(
                    children: [
                      Icon(Icons.mic_rounded, size: 14, color: widget.metaColor),
                      const SizedBox(width: 3),
                      Flexible(
                        child: Text(
                          failed
                              ? 'Could not play${errorText == null ? '' : ': $errorText'}'
                              : formatMediaDuration(playing || position > Duration.zero ? position : total),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: widget.metaColor),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A round video message; tap to play or pause, with a progress ring.
class VideoNoteBubble extends StatefulWidget {
  const VideoNoteBubble({
    super.key,
    required this.messageId,
    required this.mime,
    required this.durationMs,
    required this.load,
    this.size = 210,
  });

  final String messageId;
  final String mime;
  final int? durationMs;
  final Future<Uint8List> Function() load;
  final double size;

  @override
  State<VideoNoteBubble> createState() => _VideoNoteBubbleState();
}

class _VideoNoteBubbleState extends State<VideoNoteBubble> with _MediaPlayback<VideoNoteBubble> {
  @override
  String get mediaId => widget.messageId;
  @override
  String get mediaMime => widget.mime;
  @override
  int? get mediaDurationMs => widget.durationMs;
  @override
  Future<Uint8List> Function() get loadBytes => widget.load;

  @override
  void dispose() {
    disposePlayback();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final VideoPlayerController? ready = (c != null && c.value.isInitialized && !failed) ? c : null;
    final playing = !failed && (c?.value.isPlaying ?? false);
    final total = ready != null && ready.value.duration > Duration.zero
        ? ready.value.duration
        : Duration(milliseconds: widget.durationMs ?? 0);
    final position = c?.value.position ?? Duration.zero;
    final progress = total.inMilliseconds == 0
        ? 0.0
        : (position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0);
    final size = widget.size;

    return GestureDetector(
      onTap: togglePlay,
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            ClipOval(
              child: Container(
                width: size,
                height: size,
                color: const Color(0xFF10222A),
                child: ready != null
                    ? FittedBox(
                        fit: BoxFit.cover,
                        clipBehavior: Clip.hardEdge,
                        child: SizedBox(
                          width: math.max(1.0, ready.value.size.width),
                          height: math.max(1.0, ready.value.size.height),
                          child: VideoPlayer(ready),
                        ),
                      )
                    : const Icon(Icons.videocam_rounded, color: Colors.white24, size: 64),
              ),
            ),
            if (ready != null)
              SizedBox.square(
                dimension: size - 4,
                child: CircularProgressIndicator(
                  value: progress,
                  strokeWidth: 3,
                  color: AppTheme.brandAccent,
                  backgroundColor: Colors.white.withValues(alpha: 0.15),
                ),
              ),
            if (loading)
              const CircularProgressIndicator(color: Colors.white)
            else if (!playing)
              Container(
                width: 56,
                height: 56,
                decoration: const BoxDecoration(color: Colors.black45, shape: BoxShape.circle),
                child: Icon(
                  failed ? Icons.error_outline_rounded : Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 36,
                ),
              ),
            Positioned(
              bottom: 14,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(10)),
                constraints: BoxConstraints(maxWidth: size * 0.8),
                child: Text(
                  failed
                      ? 'Could not play${errorText == null ? '' : ': $errorText'}'
                      : formatMediaDuration(playing || position > Duration.zero ? position : total),
                  maxLines: 3,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 11.5),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
