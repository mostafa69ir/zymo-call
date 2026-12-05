package com.example.zymo_call

import android.content.Intent
import android.media.AudioAttributes
import android.net.Uri
import android.os.PowerManager
import android.provider.Settings
import android.media.AudioFormat
import android.media.AudioTrack
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.PI
import kotlin.math.min
import kotlin.math.sin

class MainActivity : FlutterActivity() {
    private val ringtoneChannel = "com.example.zymo_call/ringtone"
    private var audioTrack: AudioTrack? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ringtoneChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startOutgoing" -> {
                        startLoopingTone(buildOutgoingRingbackPcm())
                        result.success(null)
                    }
                    "startIncoming" -> {
                        startLoopingTone(buildIncomingRingtonePcm())
                        result.success(null)
                    }
                    "stop" -> {
                        stopTone()
                        result.success(null)
                    }
                    "startKeepAlive" -> {
                        KeepAliveService.start(applicationContext)
                        result.success(null)
                    }
                    "stopKeepAlive" -> {
                        KeepAliveService.stop(applicationContext)
                        result.success(null)
                    }
                    "isBatteryOptimized" -> {
                        val pm = getSystemService(POWER_SERVICE) as PowerManager
                        result.success(!pm.isIgnoringBatteryOptimizations(packageName))
                    }
                    "askBatteryExemption" -> {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                                    .setData(Uri.parse("package:$packageName"))
                            )
                        } catch (_: Exception) {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                        }
                        result.success(null)
                    }
                    "setKeepScreenOn" -> {
                        val enabled = (call.arguments as? Boolean) ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        stopTone()
        super.onDestroy()
    }

    private fun startLoopingTone(samples: ShortArray) {
        stopTone()
        try {
            val bufferSizeBytes = samples.size * 2
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(SAMPLE_RATE)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setBufferSizeInBytes(bufferSizeBytes)
                .setTransferMode(AudioTrack.MODE_STATIC)
                .build()

            track.write(samples, 0, samples.size)
            track.setLoopPoints(0, samples.size, -1)
            track.play()
            audioTrack = track
        } catch (_: Exception) {
            stopTone()
        }
    }

    private fun stopTone() {
        val track = audioTrack ?: return
        audioTrack = null
        try {
            track.pause()
            track.flush()
            track.stop()
        } catch (_: Exception) {
        } finally {
            try {
                track.release()
            } catch (_: Exception) {
            }
        }
    }

    // Standard outgoing ringback: 440Hz + 480Hz for 1.4s, then 2.2s silence
    private fun buildOutgoingRingbackPcm(): ShortArray {
        val totalSamples = (SAMPLE_RATE * 3.6).toInt()
        val samples = ShortArray(totalSamples)
        mixToneBurst(samples, doubleArrayOf(440.0, 480.0), 0.0, 1.4, 0.25)
        return samples
    }

    // Clear melodic incoming ringtone: double chime pattern every 2.3s
    private fun buildIncomingRingtonePcm(): ShortArray {
        val totalSamples = (SAMPLE_RATE * 2.3).toInt()
        val samples = ShortArray(totalSamples)
        mixToneBurst(samples, doubleArrayOf(587.33, 880.0), 0.0, 0.22, 0.35)
        mixToneBurst(samples, doubleArrayOf(783.99, 1174.66), 0.24, 0.28, 0.35)
        mixToneBurst(samples, doubleArrayOf(587.33, 880.0), 0.65, 0.22, 0.35)
        mixToneBurst(samples, doubleArrayOf(783.99, 1174.66), 0.89, 0.32, 0.35)
        return samples
    }

    private fun mixToneBurst(
        buffer: ShortArray,
        freqs: DoubleArray,
        startSec: Double,
        durationSec: Double,
        amplitude: Double
    ) {
        val startIdx = (startSec * SAMPLE_RATE).toInt().coerceAtLeast(0)
        val count = (durationSec * SAMPLE_RATE).toInt()
        val endIdx = min(buffer.size, startIdx + count)
        val fadeSamples = (0.015 * SAMPLE_RATE).toInt().coerceAtLeast(1)

        for (i in startIdx until endIdx) {
            val local = i - startIdx
            val remain = endIdx - 1 - i
            val env = when {
                local < fadeSamples -> local.toDouble() / fadeSamples
                remain < fadeSamples -> remain.toDouble() / fadeSamples
                else -> 1.0
            }
            val t = local.toDouble() / SAMPLE_RATE
            var sum = 0.0
            for (f in freqs) {
                sum += sin(2.0 * PI * f * t)
            }
            val normalized = (sum / freqs.size) * amplitude * env
            val value = (normalized * Short.MAX_VALUE).toInt()
                .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            buffer[i] = value.toShort()
        }
    }

    companion object {
        private const val SAMPLE_RATE = 44100
    }
}
