package com.example.zymo_call

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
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
    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private val ringHandler = Handler(Looper.getMainLooper())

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
                        // The phone's own ringtone; the built-in chime only if
                        // the phone has none or it cannot be played.
                        if (!startSystemRingtone()) startLoopingTone(buildIncomingRingtonePcm())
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
                    "startCallService" -> {
                        CallService.start(applicationContext, (call.arguments as? Boolean) ?: false)
                        result.success(null)
                    }
                    "restartApp" -> {
                        // Fresh start after logging out: a new task with the
                        // launcher activity, then end this process so no state
                        // of the old account is left in memory.
                        stopTone()
                        CallService.stop(applicationContext)
                        KeepAliveService.stop(applicationContext)
                        val launch = packageManager.getLaunchIntentForPackage(packageName)
                        if (launch != null) {
                            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                            startActivity(launch)
                        }
                        result.success(null)
                        Handler(Looper.getMainLooper()).postDelayed({
                            android.os.Process.killProcess(android.os.Process.myPid())
                        }, 300)
                    }
                    "stopCallService" -> {
                        CallService.stop(applicationContext)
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
        CallService.stop(applicationContext)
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

    /**
     * Plays the ringtone the user picked in the phone's settings, on the ring
     * stream, so it follows the ringer volume and is silent in silent mode.
     * Vibrates too unless the phone is on silent. Returns false if there is no
     * ringtone to play.
     */
    private fun startSystemRingtone(): Boolean {
        stopTone()
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val mode = audio.ringerMode
        if (mode != AudioManager.RINGER_MODE_SILENT) startVibration()
        if (mode != AudioManager.RINGER_MODE_NORMAL) return true // vibrate or silent: no sound
        return try {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: return false
            val r = RingtoneManager.getRingtone(this, uri) ?: return false
            r.audioAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) r.isLooping = true
            r.play()
            ringtone = r
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) keepRinging()
            true
        } catch (_: Exception) {
            ringtone = null
            false
        }
    }

    // Before Android 9 a Ringtone cannot loop by itself: start it again when it ends.
    private fun keepRinging() {
        ringHandler.postDelayed({
            val r = ringtone ?: return@postDelayed
            try {
                if (!r.isPlaying) r.play()
            } catch (_: Exception) {
            }
            keepRinging()
        }, 1000)
    }

    private fun startVibration() {
        try {
            val v = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            if (!v.hasVibrator()) return
            val pattern = longArrayOf(0, 800, 1000)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                v.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(pattern, 0)
            }
            vibrator = v
        } catch (_: Exception) {
            vibrator = null
        }
    }

    private fun stopTone() {
        ringHandler.removeCallbacksAndMessages(null)
        ringtone?.let {
            try {
                it.stop()
            } catch (_: Exception) {
            }
        }
        ringtone = null
        vibrator?.let {
            try {
                it.cancel()
            } catch (_: Exception) {
            }
        }
        vibrator = null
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
