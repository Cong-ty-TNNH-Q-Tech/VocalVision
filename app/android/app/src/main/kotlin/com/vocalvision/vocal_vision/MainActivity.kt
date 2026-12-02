package com.vocalvision.vocal_vision

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.view.KeyEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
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
import kotlin.math.abs

class MainActivity : FlutterActivity() {
    companion object {
        private const val TTS_CHANNEL = "vocal_vision/system_tts"
        private const val CONTROL_CHANNEL = "vocal_vision/control"
        private const val REQ_RECORD_AUDIO = 9401
        private const val DOUBLE_PRESS_WINDOW_MS = 450L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsInitFailed = false
    private val initWaiters = mutableListOf<(Boolean) -> Unit>()
    private val pendingJobs = ConcurrentHashMap<String, PendingJob>()

    private var controlChannel: MethodChannel? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var pendingVoiceLang: String? = null
    private var triedOnlineFallback = false

    private var lastVolUpMs = 0L
    private var lastVolDownMs = 0L
    private var pocketScreenActive = false
    private var savedScreenBrightness: Float = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE

    private var sensorManager: SensorManager? = null
    private var lightListener: SensorEventListener? = null
    private var lastLuxSentMs = 0L
    private var lastLuxValue = -1f

    private data class PendingJob(
        val file: File,
        val startMs: Long,
        val result: MethodChannel.Result,
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureTts {}
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TTS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> handleIsAvailable(call, result)
                    "synthesizeToWav" -> handleSynthesize(call, result)
                    else -> result.notImplemented()
                }
            }

        val ctrl = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CONTROL_CHANNEL)
        ctrl.setMethodCallHandler { call, result ->
            when (call.method) {
                "startListening" -> handleStartListening(call, result)
                "stopListening" -> {
                    stopVoiceRecognition()
                    result.success(null)
                }
                "setPocketScreen" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    mainHandler.post { applyPocketScreen(enabled) }
                    result.success(true)
                }
                "setLightSensor" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    mainHandler.post { setLightSensorEnabled(enabled) }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        controlChannel = ctrl
    }

    // -------------------------------------------------------------------------
    // Phím cứng Âm lượng đúp & Nút tai nghe (Hardware Key Shortcuts)
    // -------------------------------------------------------------------------

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (event != null && event.repeatCount == 0) {
            val now = System.currentTimeMillis()
            when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_UP -> {
                    if (now - lastVolUpMs in 50..DOUBLE_PRESS_WINDOW_MS) {
                        lastVolUpMs = 0L
                        controlChannel?.invokeMethod("onHardwareShortcut", "volume_up_double")
                        return true
                    }
                    lastVolUpMs = now
                }
                KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    if (now - lastVolDownMs in 50..DOUBLE_PRESS_WINDOW_MS) {
                        lastVolDownMs = 0L
                        controlChannel?.invokeMethod("onHardwareShortcut", "volume_down_double")
                        return true
                    }
                    lastVolDownMs = now
                }
                KeyEvent.KEYCODE_HEADSETHOOK,
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> {
                    controlChannel?.invokeMethod("onHardwareShortcut", "headset_hook")
                    return true
                }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    // -------------------------------------------------------------------------
    // Nhận diện giọng nói Offline (SpeechRecognizer)
    // -------------------------------------------------------------------------

    private fun handleStartListening(call: MethodCall, result: MethodChannel.Result) {
        val lang = call.argument<String>("lang") ?: "vi"
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            emitVoiceStatus("error", "Thiết bị không hỗ trợ nhận diện giọng nói")
            result.success(false)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED
        ) {
            pendingVoiceLang = lang
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_RECORD_AUDIO)
            result.success(true)
            return
        }
        triedOnlineFallback = false
        startVoiceRecognitionInternal(lang, preferOffline = true)
        result.success(true)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_RECORD_AUDIO) {
            val lang = pendingVoiceLang
            pendingVoiceLang = null
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED && lang != null) {
                triedOnlineFallback = false
                startVoiceRecognitionInternal(lang, preferOffline = true)
            } else {
                emitVoiceStatus("error", "Chưa cấp quyền micro")
            }
        }
    }

    private fun startVoiceRecognitionInternal(lang: String, preferOffline: Boolean) {
        mainHandler.post {
            try {
                stopVoiceRecognition()
                val recognizer = SpeechRecognizer.createSpeechRecognizer(this)
                speechRecognizer = recognizer
                val localeTag = if (lang.lowercase(Locale.ROOT).startsWith("en")) "en-US" else "vi-VN"

                recognizer.setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) {
                        emitVoiceStatus("listening", null)
                    }

                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {}
                    override fun onBufferReceived(buffer: ByteArray?) {}

                    override fun onEndOfSpeech() {
                        emitVoiceStatus("processing", null)
                    }

                    override fun onError(error: Int) {
                        // Nếu máy chưa tải gói giọng offline mà gọi EXTRA_PREFER_OFFLINE = true
                        // bị báo lỗi, tự động thử lại 1 lần ở chế độ mặc định của hệ thống.
                        if (preferOffline && !triedOnlineFallback &&
                            (error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE ||
                                error == SpeechRecognizer.ERROR_SERVER_DISCONNECTED ||
                                error == SpeechRecognizer.ERROR_NETWORK ||
                                error == SpeechRecognizer.ERROR_CLIENT)
                        ) {
                            triedOnlineFallback = true
                            startVoiceRecognitionInternal(lang, preferOffline = false)
                            return
                        }
                        emitVoiceStatus("error", "Mã lỗi nhận diện: $error")
                    }

                    override fun onResults(results: Bundle?) {
                        val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            ?: arrayListOf()
                        emitVoiceStatus("stopped", null)
                        controlChannel?.invokeMethod(
                            "onVoiceResult",
                            hashMapOf<String, Any>(
                                "candidates" to matches,
                            ),
                        )
                    }

                    override fun onPartialResults(partialResults: Bundle?) {}
                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })

                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, localeTag)
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, localeTag)
                    putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, preferOffline)
                    putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 4)
                }
                recognizer.startListening(intent)
            } catch (e: Exception) {
                emitVoiceStatus("error", e.message ?: "Lỗi mở micro")
            }
        }
    }

    private fun stopVoiceRecognition() {
        try {
            speechRecognizer?.stopListening()
            speechRecognizer?.cancel()
            speechRecognizer?.destroy()
        } catch (_: Exception) {
        } finally {
            speechRecognizer = null
        }
    }

    private fun emitVoiceStatus(status: String, detail: String?) {
        mainHandler.post {
            controlChannel?.invokeMethod(
                "onVoiceStatus",
                hashMapOf<String, Any?>(
                    "status" to status,
                    "detail" to detail,
                ),
            )
        }
    }

    // -------------------------------------------------------------------------
    // Android System TTS Bridge
    // -------------------------------------------------------------------------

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

    // -------------------------------------------------------------------------
    // Chế độ Màn hình Đen Tiết Kiệm Pin (Black Screen / Pocket Mode)
    // -------------------------------------------------------------------------

    @Suppress("DEPRECATION")
    private fun applyPocketScreen(enabled: Boolean) {
        val win = window ?: return
        val lp = win.attributes
        if (enabled) {
            if (!pocketScreenActive) {
                savedScreenBrightness = lp.screenBrightness
            }
            pocketScreenActive = true
            lp.screenBrightness = 0.01f
            win.attributes = lp
            win.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                win.insetsController?.let { ctrl ->
                    ctrl.hide(WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars())
                    ctrl.systemBarsBehavior =
                        WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                }
            } else {
                win.decorView.systemUiVisibility = (
                    View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                        or View.SYSTEM_UI_FLAG_FULLSCREEN
                        or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    )
            }
        } else {
            pocketScreenActive = false
            lp.screenBrightness = savedScreenBrightness
            win.attributes = lp
            win.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                win.insetsController?.show(
                    WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars(),
                )
            } else {
                win.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_VISIBLE
            }
        }
    }

    // -------------------------------------------------------------------------
    // Cảm biến ánh sáng (Sensor.TYPE_LIGHT) hỗ trợ tự động bật Flash ban đêm
    // -------------------------------------------------------------------------

    private fun setLightSensorEnabled(enabled: Boolean) {
        if (!enabled) {
            lightListener?.let { listener ->
                try {
                    sensorManager?.unregisterListener(listener)
                } catch (_: Exception) {
                }
            }
            lightListener = null
            return
        }
        if (lightListener != null) return
        val sm = (sensorManager ?: getSystemService(Context.SENSOR_SERVICE) as? SensorManager)?.also {
            sensorManager = it
        } ?: return
        val sensor = sm.getDefaultSensor(Sensor.TYPE_LIGHT) ?: return
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent?) {
                val lux = event?.values?.firstOrNull() ?: return
                val now = System.currentTimeMillis()
                if (lastLuxValue < 0f || now - lastLuxSentMs >= 500L || abs(lux - lastLuxValue) >= 3f) {
                    lastLuxSentMs = now
                    lastLuxValue = lux
                    controlChannel?.invokeMethod("onAmbientLux", lux.toDouble())
                }
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        lightListener = listener
        sm.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_NORMAL)
    }

    override fun onDestroy() {
        setLightSensorEnabled(false)
        if (pocketScreenActive) {
            applyPocketScreen(false)
        }
        stopVoiceRecognition()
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
