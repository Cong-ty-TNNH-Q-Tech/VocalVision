package com.vocalvision.vocal_vision

import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "vocal_vision/system_tts"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsInitFailed = false
    private val initWaiters = mutableListOf<(Boolean) -> Unit>()
    private val pendingJobs = ConcurrentHashMap<String, PendingJob>()

    private data class PendingJob(
        val file: File,
        val startMs: Long,
        val result: MethodChannel.Result,
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureTts {}
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> handleIsAvailable(call, result)
                    "synthesizeToWav" -> handleSynthesize(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun ensureTts(onDone: (Boolean) -> Unit) {
        if (ttsReady && tts != null) {
            onDone(true)
            return
        }
        if (ttsInitFailed) {
            onDone(false)
            return
        }
        initWaiters.add(onDone)
        if (tts != null) return

        tts = TextToSpeech(applicationContext) { status ->
            mainHandler.post {
                val ok = status == TextToSpeech.SUCCESS
                ttsReady = ok
                ttsInitFailed = !ok
                if (ok) {
                    setupListener()
                }
                val waiters = initWaiters.toList()
                initWaiters.clear()
                for (w in waiters) w(ok)
            }
        }
    }

    private fun setupListener() {
        tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}

            override fun onDone(utteranceId: String?) {
                if (utteranceId == null) return
                val job = pendingJobs.remove(utteranceId) ?: return
                ioExecutor.execute {
                    try {
                        val bytes = if (job.file.exists()) job.file.readBytes() else ByteArray(0)
                        job.file.delete()
                        if (bytes.size <= 44) {
                            mainHandler.post {
                                job.result.error("EMPTY_WAV", "System TTS returned empty WAV", null)
                            }
                            return@execute
                        }
                        val (sr, sec) = inspectWav(bytes)
                        val synthMs = (System.currentTimeMillis() - job.startMs).toInt()
                        val payload = hashMapOf<String, Any>(
                            "wav" to bytes,
                            "sampleRate" to sr,
                            "seconds" to sec,
                            "synthMs" to synthMs,
                        )
                        mainHandler.post {
                            job.result.success(payload)
                        }
                    } catch (e: Exception) {
                        job.file.delete()
                        mainHandler.post {
                            job.result.error("READ_FAIL", e.message ?: "Failed reading WAV", null)
                        }
                    }
                }
            }

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) {
                failJob(utteranceId, "System TTS synthesis error")
            }

            override fun onError(utteranceId: String?, errorCode: Int) {
                failJob(utteranceId, "System TTS synthesis error ($errorCode)")
            }
        })
    }

    private fun failJob(utteranceId: String?, message: String) {
        if (utteranceId == null) return
        val job = pendingJobs.remove(utteranceId) ?: return
        ioExecutor.execute { job.file.delete() }
        mainHandler.post {
            job.result.error("SYNTH_FAIL", message, null)
        }
    }

    private fun localeFor(lang: String): Locale {
        return if (lang.lowercase(Locale.ROOT).startsWith("en")) {
            Locale.US
        } else {
            Locale.forLanguageTag("vi-VN")
        }
    }

    private fun configureVoice(engine: TextToSpeech, locale: Locale): Boolean {
        val avail = engine.isLanguageAvailable(locale)
        if (avail == TextToSpeech.LANG_MISSING_DATA || avail == TextToSpeech.LANG_NOT_SUPPORTED) {
            return false
        }
        engine.language = locale
        try {
            val voices = engine.voices
            if (voices != null) {
                val targetLang = locale.language.lowercase(Locale.ROOT)
                val best = voices
                    .filter { v ->
                        v.locale != null &&
                            v.locale.language.lowercase(Locale.ROOT) == targetLang &&
                            !v.isNetworkConnectionRequired
                    }
                    .maxByOrNull { v -> v.quality * 10 - v.latency }
                if (best != null) {
                    engine.voice = best
                }
            }
        } catch (_: Exception) {
            // Một số bản ROM Android cũ ném lỗi khi duyệt danh sách voice -> giữ mặc định locale.
        }
        return true
    }

    private fun handleIsAvailable(call: MethodCall, result: MethodChannel.Result) {
        val lang = call.argument<String>("lang") ?: "vi"
        ensureTts { ok ->
            val engine = tts
            if (!ok || engine == null) {
                result.success(false)
                return@ensureTts
            }
            result.success(configureVoice(engine, localeFor(lang)))
        }
    }

    private fun handleSynthesize(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("text")?.trim() ?: ""
        val speed = (call.argument<Number>("speed")?.toFloat() ?: 0.85f).coerceIn(0.45f, 1.6f)
        val lang = call.argument<String>("lang") ?: "vi"
        if (text.isEmpty()) {
            result.error("EMPTY_TEXT", "Text is empty", null)
            return
        }

        ensureTts { ok ->
            val engine = tts
            if (!ok || engine == null) {
                result.error("TTS_UNAVAILABLE", "Android TextToSpeech not initialized", null)
                return@ensureTts
            }
            val locale = localeFor(lang)
            if (!configureVoice(engine, locale)) {
                result.error("LANG_UNAVAILABLE", "Locale $locale not installed on device", null)
                return@ensureTts
            }
            engine.setSpeechRate(speed)
            engine.setPitch(1.0f)

            val id = "vv_${UUID.randomUUID()}"
            val outFile = File(cacheDir, "$id.wav")
            val job = PendingJob(file = outFile, startMs = System.currentTimeMillis(), result = result)
            pendingJobs[id] = job

            val params = Bundle()
            val code = engine.synthesizeToFile(text, params, outFile, id)
            if (code != TextToSpeech.SUCCESS) {
                pendingJobs.remove(id)
                outFile.delete()
                result.error("START_FAIL", "synthesizeToFile returned $code", null)
            }
        }
    }

    private fun inspectWav(bytes: ByteArray): Pair<Int, Double> {
        if (bytes.size < 44) return Pair(22050, 0.0)
        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        val channels = buf.getShort(22).toInt().coerceAtLeast(1)
        val sampleRate = buf.getInt(24).coerceIn(8000, 96000)
        val bitsPerSample = buf.getShort(34).toInt().coerceAtLeast(8)
        val bytesPerSample = (bitsPerSample / 8).coerceAtLeast(1) * channels
        val dataBytes = (bytes.size - 44).coerceAtLeast(0)
        val totalSamples = dataBytes / bytesPerSample
        val seconds = totalSamples.toDouble() / sampleRate.toDouble()
        return Pair(sampleRate, seconds)
    }

    override fun onDestroy() {
        for ((_, job) in pendingJobs) {
            job.file.delete()
        }
        pendingJobs.clear()
        tts?.stop()
        tts?.shutdown()
        tts = null
        ioExecutor.shutdownNow()
        super.onDestroy()
    }
}
