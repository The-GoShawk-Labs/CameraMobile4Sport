package com.goshawk.volleylive.volleylive

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.io.FileInputStream
import com.goshawk.volleylive.stream.BroadcastKeepAliveService
import com.goshawk.volleylive.stream.RootEncoderLiveStreamService
import com.goshawk.volleylive.stream.SystemPowerHelper
import com.goshawk.volleylive.stream.VolleyballScoreboardData
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class MainActivity : FlutterActivity() {
    private val YUV_CHANNEL = "com.goshawk.volleylive/yuv_converter"
    private val LIVE_STREAM_CHANNEL = "com.goshawk.volleylive/live_stream_bridge"
    private val STREAM_EVENT_CHANNEL = "com.goshawk.volleylive/stream_events"
    private val POWER_GUARD_CHANNEL = "com.goshawk.volleylive/power_guard"
    private val MEDIA_STORAGE_CHANNEL = "com.goshawk.volleylive/media_storage"
    private val NOTIFICATION_PERMISSION_REQ_CODE = 4103
    private val RECORD_AUDIO_PERMISSION_REQ_CODE = 4104

    private val backgroundScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private var streamService: RootEncoderLiveStreamService? = null
    private var previewTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var eventSink: EventChannel.EventSink? = null
    @Volatile
    private var nativeMediaKeepAlive = false
    @Volatile
    private var flutterKeepAlive = false
    @Volatile
    private var flutterKeepAliveWithCameraMic = false
    private var lastKeepAliveTitle = "VolleyLive — Transmisja aktywna"
    private var lastKeepAliveSubtitle = "Utrzymywanie ciągłości transmisji i sterowania P2P"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 1. Existing YUV converter channel (executed on Dispatchers.Default to prevent UI thread lockup)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, YUV_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "convertNv21ToJpeg" -> {
                        val nv21 = call.argument<ByteArray>("nv21") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing nv21", null)
                        val width = call.argument<Int>("width") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing width", null)
                        val height = call.argument<Int>("height") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing height", null)
                        val quality = call.argument<Int>("quality") ?: 60
                        val rotationDegrees = call.argument<Int>("rotationDegrees") ?: 0
                        val mirrorHorizontal = call.argument<Boolean>("mirrorHorizontal") ?: false

                        CoroutineScope(Dispatchers.Default).launch {
                            try {
                                val step = if (width > 960) 2 else 1
                                val outW = (width / step) and -2
                                val outH = (height / step) and -2
                                val finalNv21: ByteArray
                                if (step == 1) {
                                    val expectedSize = width * height * 3 / 2
                                    finalNv21 = if (nv21.size >= expectedSize) {
                                        nv21
                                    } else {
                                        ByteArray(expectedSize).also { System.arraycopy(nv21, 0, it, 0, nv21.size) }
                                    }
                                } else {
                                    finalNv21 = ByteArray(outW * outH * 3 / 2)
                                    var pos = 0
                                    for (row in 0 until outH) {
                                        val srcRow = (row * step) * width
                                        for (col in 0 until outW) {
                                            val idx = srcRow + col * step
                                            finalNv21[pos++] = if (idx < nv21.size) nv21[idx] else 0
                                        }
                                    }
                                    val uvBase = width * height
                                    val uvOutH = outH / 2
                                    val uvOutW = outW / 2
                                    for (row in 0 until uvOutH) {
                                        val srcRow = uvBase + (row * step) * width
                                        for (col in 0 until uvOutW) {
                                            val idx = srcRow + (col * step) * 2
                                            finalNv21[pos++] = if (idx < nv21.size) nv21[idx] else 0
                                            finalNv21[pos++] = if (idx + 1 < nv21.size) nv21[idx + 1] else 0
                                        }
                                    }
                                }
                                val jpegBytes = compressNv21ToJpegWithRotation(
                                    finalNv21, outW, outH, quality, rotationDegrees, mirrorHorizontal
                                )
                                runOnUiThread {
                                    result.success(jpegBytes)
                                }
                            } catch (e: Exception) {
                                android.util.Log.e("MainActivity", "convertNv21ToJpeg failed: ${e.message}")
                                runOnUiThread {
                                    result.error("CONVERSION_FAILED", e.message, null)
                                }
                            }
                        }
                    }
                    "convertNv21TwoPlanesToJpeg" -> {
                        val y = call.argument<ByteArray>("y") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing y", null)
                        val uv = call.argument<ByteArray>("uv") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing uv", null)
                        val width = call.argument<Int>("width") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing width", null)
                        val height = call.argument<Int>("height") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing height", null)
                        val yRowStride = call.argument<Int>("yRowStride") ?: width
                        val uvRowStride = call.argument<Int>("uvRowStride") ?: width
                        val quality = call.argument<Int>("quality") ?: 60
                        val rotationDegrees = call.argument<Int>("rotationDegrees") ?: 0
                        val mirrorHorizontal = call.argument<Boolean>("mirrorHorizontal") ?: false

                        CoroutineScope(Dispatchers.Default).launch {
                            try {
                                val step = if (width > 960) 2 else 1
                                val outW = (width / step) and -2
                                val outH = (height / step) and -2
                                val expectedSize = outW * outH * 3 / 2
                                val nv21 = ByteArray(expectedSize)
                                var pos = 0
                                if (step == 1) {
                                    for (row in 0 until outH) {
                                        val srcPos = row * yRowStride
                                        if (srcPos < y.size) {
                                            val length = minOf(outW, y.size - srcPos)
                                            if (length > 0) {
                                                System.arraycopy(y, srcPos, nv21, pos, length)
                                            }
                                        }
                                        pos += outW
                                    }
                                    val uvHeight = outH / 2
                                    for (row in 0 until uvHeight) {
                                        val srcPos = row * uvRowStride
                                        if (srcPos < uv.size) {
                                            val length = minOf(outW, uv.size - srcPos)
                                            if (length > 0) {
                                                System.arraycopy(uv, srcPos, nv21, pos, length)
                                            }
                                        }
                                        pos += outW
                                    }
                                } else {
                                    for (row in 0 until outH) {
                                        val srcRow = (row * step) * yRowStride
                                        for (col in 0 until outW) {
                                            val idx = srcRow + col * step
                                            nv21[pos++] = if (idx < y.size) y[idx] else 0
                                        }
                                    }
                                    val uvOutH = outH / 2
                                    val uvOutW = outW / 2
                                    for (row in 0 until uvOutH) {
                                        val srcRow = (row * step) * uvRowStride
                                        for (col in 0 until uvOutW) {
                                            val idx = srcRow + (col * step) * 2
                                            nv21[pos++] = if (idx < uv.size) uv[idx] else 0
                                            nv21[pos++] = if (idx + 1 < uv.size) uv[idx + 1] else 0
                                        }
                                    }
                                }
                                val jpegBytes = compressNv21ToJpegWithRotation(
                                    nv21, outW, outH, quality, rotationDegrees, mirrorHorizontal
                                )
                                runOnUiThread {
                                    result.success(jpegBytes)
                                }
                            } catch (e: Exception) {
                                android.util.Log.e("MainActivity", "convertNv21TwoPlanesToJpeg failed: ${e.message}")
                                runOnUiThread {
                                    result.error("CONVERSION_FAILED", e.message, null)
                                }
                            }
                        }
                    }
                    "convertYuvToJpeg" -> {
                        val directNv21 = call.argument<ByteArray>("nv21")
                        val width = call.argument<Int>("width") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing width", null)
                        val height = call.argument<Int>("height") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing height", null)
                        val quality = call.argument<Int>("quality") ?: 60
                        val rotationDegrees = call.argument<Int>("rotationDegrees") ?: 0
                        val mirrorHorizontal = call.argument<Boolean>("mirrorHorizontal") ?: false

                        if (directNv21 != null) {
                            CoroutineScope(Dispatchers.Default).launch {
                                try {
                                    val step = if (width > 960) 2 else 1
                                    val outW = (width / step) and -2
                                    val outH = (height / step) and -2
                                    val finalNv21: ByteArray
                                    if (step == 1) {
                                        val expectedSize = width * height * 3 / 2
                                        finalNv21 = if (directNv21.size >= expectedSize) {
                                            directNv21
                                        } else {
                                            ByteArray(expectedSize).also { System.arraycopy(directNv21, 0, it, 0, directNv21.size) }
                                        }
                                    } else {
                                        finalNv21 = ByteArray(outW * outH * 3 / 2)
                                        var pos = 0
                                        for (row in 0 until outH) {
                                            val srcRow = (row * step) * width
                                            for (col in 0 until outW) {
                                                val idx = srcRow + col * step
                                                finalNv21[pos++] = if (idx < directNv21.size) directNv21[idx] else 0
                                            }
                                        }
                                        val uvBase = width * height
                                        val uvOutH = outH / 2
                                        val uvOutW = outW / 2
                                        for (row in 0 until uvOutH) {
                                            val srcRow = uvBase + (row * step) * width
                                            for (col in 0 until uvOutW) {
                                                val idx = srcRow + (col * step) * 2
                                                finalNv21[pos++] = if (idx < directNv21.size) directNv21[idx] else 0
                                                finalNv21[pos++] = if (idx + 1 < directNv21.size) directNv21[idx + 1] else 0
                                            }
                                        }
                                    }
                                    val jpegBytes = compressNv21ToJpegWithRotation(
                                        finalNv21, outW, outH, quality, rotationDegrees, mirrorHorizontal
                                    )
                                    runOnUiThread {
                                        result.success(jpegBytes)
                                    }
                                } catch (e: Exception) {
                                    android.util.Log.e("MainActivity", "convertYuvToJpeg (direct NV21) failed: ${e.message}")
                                    runOnUiThread {
                                        result.error("CONVERSION_FAILED", e.message, null)
                                    }
                                }
                            }
                            return@setMethodCallHandler
                        }

                        val y = call.argument<ByteArray>("y") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing y", null)
                        val u = call.argument<ByteArray>("u") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing u", null)
                        val v = call.argument<ByteArray>("v") ?: return@setMethodCallHandler result.error("INVALID_ARGS", "Missing v", null)
                        val yRowStride = call.argument<Int>("yRowStride") ?: width
                        val uvRowStride = call.argument<Int>("uvRowStride") ?: width
                        val uvPixelStride = call.argument<Int>("uvPixelStride") ?: 2

                        CoroutineScope(Dispatchers.Default).launch {
                            try {
                                val step = if (width > 960) 2 else 1
                                val outW = (width / step) and -2
                                val outH = (height / step) and -2
                                val expectedSize = outW * outH * 3 / 2
                                val nv21 = ByteArray(expectedSize)
                                var pos = 0
                                if (step == 1) {
                                    for (row in 0 until outH) {
                                        val srcPos = row * yRowStride
                                        if (srcPos < y.size) {
                                            val length = minOf(outW, y.size - srcPos)
                                            if (length > 0) {
                                                System.arraycopy(y, srcPos, nv21, pos, length)
                                            }
                                        }
                                        pos += outW
                                    }
                                    val uvHeight = outH / 2
                                    val uvWidth = outW / 2
                                    for (row in 0 until uvHeight) {
                                        for (col in 0 until uvWidth) {
                                            val vIdx = row * uvRowStride + col * uvPixelStride
                                            val uIdx = row * uvRowStride + col * uvPixelStride
                                            nv21[pos++] = if (vIdx in 0 until v.size) v[vIdx] else 0
                                            nv21[pos++] = if (uIdx in 0 until u.size) u[uIdx] else 0
                                        }
                                    }
                                } else {
                                    for (row in 0 until outH) {
                                        val srcRow = (row * step) * yRowStride
                                        for (col in 0 until outW) {
                                            val idx = srcRow + col * step
                                            nv21[pos++] = if (idx < y.size) y[idx] else 0
                                        }
                                    }
                                    val uvOutH = outH / 2
                                    val uvOutW = outW / 2
                                    for (row in 0 until uvOutH) {
                                        val srcRow = (row * step) * uvRowStride
                                        for (col in 0 until uvOutW) {
                                            val idx = srcRow + (col * step) * uvPixelStride
                                            nv21[pos++] = if (idx in 0 until v.size) v[idx] else 0
                                            nv21[pos++] = if (idx in 0 until u.size) u[idx] else 0
                                        }
                                    }
                                }

                                val jpegBytes = compressNv21ToJpegWithRotation(
                                    nv21, outW, outH, quality, rotationDegrees, mirrorHorizontal
                                )
                                runOnUiThread {
                                    result.success(jpegBytes)
                                }
                            } catch (e: Exception) {
                                android.util.Log.e("MainActivity", "convertYuvToJpeg failed: ${e.message}")
                                runOnUiThread {
                                    result.error("CONVERSION_FAILED", e.message, null)
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // 2. RootEncoder Hardware Live Stream Engine & OpenGL ES Scoreboard Filter
        val textureEntry = try {
            flutterEngine.renderer.createSurfaceTexture()
        } catch (e: Exception) {
            android.util.Log.w("MainActivity", "createSurfaceTexture warning: ${e.message}")
            null
        }
        previewTextureEntry = textureEntry

        streamService = RootEncoderLiveStreamService(context = applicationContext).apply {
            setSharedPreviewSurfaceTexture(textureEntry?.surfaceTexture())
            onStatusEvent = { status, details ->
                runOnUiThread {
                    val payload = mutableMapOf<String, Any>("status" to status)
                    textureEntry?.id()?.let { payload["previewTextureId"] = it }
                    details?.let { payload.putAll(it) }
                    eventSink?.success(payload)
                }
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, STREAM_EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }
                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LIVE_STREAM_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPreviewTextureId" -> {
                        result.success(previewTextureEntry?.id())
                    }

                    "initializeStream", "initialize" -> {
                        val width = call.argument<Int>("width") ?: 1920
                        val height = call.argument<Int>("height") ?: 1080
                        val fps = call.argument<Int>("fps") ?: 30
                        val videoBitrate = call.argument<Int>("videoBitrate")
                            ?: call.argument<Int>("bitrate")
                            ?: 6_800_000
                        val audioBitrate = call.argument<Int>("audioBitrate") ?: 128_000
                        val gopSeconds = (call.argument<Double>("gopSeconds") ?: 2.0).toFloat()
                        val audioSampleRate = call.argument<Int>("audioSampleRate") ?: 48_000
                        val audioChannels = call.argument<Int>("audioChannels") ?: 2
                        val anchorPosition = call.argument<String>("anchorPosition")
                        val isPortrait = call.argument<Boolean>("isPortrait")

                        backgroundScope.launch {
                            streamService?.initialize(
                                width = width,
                                height = height,
                                fps = fps,
                                videoBitrate = videoBitrate,
                                audioBitrate = audioBitrate,
                                gopSeconds = gopSeconds,
                                audioSampleRate = audioSampleRate,
                                audioChannels = audioChannels,
                                isPortrait = isPortrait
                            )
                            if (!anchorPosition.isNullOrBlank()) {
                                streamService?.setScoreboardPosition(anchorPosition)
                            }
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "validateEncoderCapabilities" -> {
                        backgroundScope.launch {
                            val caps = streamService?.validateEncoderCapabilities() ?: emptyMap<String, Any>()
                            runOnUiThread {
                                result.success(caps)
                            }
                        }
                    }

                    "startStream" -> {
                        val rtmpUrl = call.argument<String>("rtmpUrl") ?: ""
                        val streamKey = call.argument<String>("streamKey") ?: ""
                        val width = call.argument<Int>("width") ?: 1920
                        val height = call.argument<Int>("height") ?: 1080
                        val bitrate = call.argument<Int>("bitrate")
                            ?: call.argument<Int>("videoBitrate")
                            ?: 6_800_000
                        val fps = call.argument<Int>("fps") ?: 30
                        val isPortrait = call.argument<Boolean>("isPortrait")
                        val scoreboardMap = call.argument<Map<String, Any>>("scoreboard")

                        requestRecordAudioPermissionIfNeeded()
                        backgroundScope.launch {
                            scoreboardMap?.let { updateScoreboardFromMap(it) }
                            updateKeepAliveState(
                                nativeActive = true,
                                title = "VolleyLive — Transmisja LIVE",
                                subtitle = "Aktywna transmisja wideo (${width}x${height} @ ${fps}fps)"
                            )
                            streamService?.startStream(
                                rtmpUrl = rtmpUrl,
                                streamKey = streamKey,
                                width = width,
                                height = height,
                                bitrate = bitrate,
                                fps = fps,
                                isPortrait = isPortrait,
                                onSuccess = {
                                    runOnUiThread { result.success(true) }
                                },
                                onError = { err ->
                                    val stillBusy = (streamService?.isStreaming() == true) ||
                                        (streamService?.isRecording() == true)
                                    updateKeepAliveState(nativeActive = stillBusy)
                                    runOnUiThread { result.error("STREAM_FAILED", err, null) }
                                }
                            )
                        }
                    }

                    "stopStream" -> {
                        backgroundScope.launch {
                            streamService?.stopStream()
                            val stillRecording = streamService?.isRecording() == true
                            updateKeepAliveState(
                                nativeActive = stillRecording,
                                title = if (stillRecording) "VolleyLive — Nagrywanie meczu" else null,
                                subtitle = if (stillRecording) "Trwa lokalny zapis wideo MP4" else null
                            )
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "startRecord" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        val width = call.argument<Int>("width")
                        val height = call.argument<Int>("height")
                        val fps = call.argument<Int>("fps")
                        val bitrate = call.argument<Int>("bitrate")
                            ?: call.argument<Int>("videoBitrate")
                        val isPortrait = call.argument<Boolean>("isPortrait")
                        val burnScoreboard = call.argument<Boolean>("burnScoreboard") ?: true
                        if (filePath.isEmpty()) {
                            result.error("INVALID_ARGS", "Missing filePath", null)
                            return@setMethodCallHandler
                        }
                        backgroundScope.launch {
                            updateKeepAliveState(
                                nativeActive = true,
                                title = if (streamService?.isStreaming() == true) {
                                    "VolleyLive — Transmisja LIVE + REC"
                                } else {
                                    "VolleyLive — Nagrywanie meczu"
                                },
                                subtitle = "Ochrona ciągłości zapisu i strumienia wideo"
                            )
                            streamService?.startRecord(
                                filePath = filePath,
                                width = width,
                                height = height,
                                fps = fps,
                                bitrate = bitrate,
                                isPortrait = isPortrait,
                                burnScoreboard = burnScoreboard,
                                onSuccess = {
                                    runOnUiThread { result.success(true) }
                                },
                                onError = { err ->
                                    val stillBusy = (streamService?.isStreaming() == true) ||
                                        (streamService?.isRecording() == true)
                                    updateKeepAliveState(nativeActive = stillBusy)
                                    runOnUiThread { result.error("RECORD_FAILED", err, null) }
                                }
                            )
                        }
                    }

                    "stopRecord" -> {
                        backgroundScope.launch {
                            streamService?.stopRecord(
                                onSuccess = { path ->
                                    val stillStreaming = streamService?.isStreaming() == true
                                    updateKeepAliveState(
                                        nativeActive = stillStreaming,
                                        title = if (stillStreaming) "VolleyLive — Transmisja LIVE" else null,
                                        subtitle = if (stillStreaming) "Aktywna transmisja wideo" else null
                                    )
                                    runOnUiThread { result.success(path) }
                                },
                                onError = { err ->
                                    runOnUiThread { result.error("STOP_RECORD_FAILED", err, null) }
                                }
                            )
                        }
                    }

                    "isRecording" -> {
                        result.success(streamService?.isRecording() ?: false)
                    }

                    "isStreaming" -> {
                        result.success(streamService?.isStreaming() ?: false)
                    }

                    "reconfigureFps" -> {
                        val fps = call.argument<Int>("fps") ?: 30
                        backgroundScope.launch {
                            val success = streamService?.reconfigureFps(fps) ?: false
                            runOnUiThread {
                                result.success(success)
                            }
                        }
                    }

                    "reconfigureStream" -> {
                        val width = call.argument<Int>("width")
                        val height = call.argument<Int>("height")
                        val fps = call.argument<Int>("fps") ?: 30
                        val bitrate = call.argument<Int>("bitrate")
                            ?: call.argument<Int>("videoBitrate")
                        val isPortrait = call.argument<Boolean>("isPortrait")
                        backgroundScope.launch {
                            val success = streamService?.reconfigureStream(
                                width = width,
                                height = height,
                                fps = fps,
                                bitrate = bitrate,
                                isPortrait = isPortrait
                            ) ?: false
                            runOnUiThread {
                                result.success(success)
                            }
                        }
                    }

                    "updateScoreboardData", "updateScoreboard" -> {
                        @Suppress("UNCHECKED_CAST")
                        val map = (call.argument<Map<String, Any>>("data"))
                            ?: (call.arguments as? Map<String, Any>)
                        if (map != null) {
                            backgroundScope.launch {
                                updateScoreboardFromMap(map)
                                runOnUiThread {
                                    result.success(true)
                                }
                            }
                        } else {
                            result.error("INVALID_ARGS", "Missing scoreboard data map", null)
                        }
                    }

                    "setScoreboardPosition" -> {
                        val position = call.argument<String>("position")
                            ?: (call.arguments as? String)
                            ?: "topLeft"
                        backgroundScope.launch {
                            streamService?.setScoreboardPosition(position)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "setScoreboardStyle" -> {
                        val style = call.argument<String>("style")
                            ?: (call.arguments as? String)
                            ?: "tvProBroadcast"
                        backgroundScope.launch {
                            streamService?.setScoreboardStyle(style)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "updateScoreboardOverlayBitmap" -> {
                        val bytes = call.argument<ByteArray>("bitmapBytes")
                        val width = call.argument<Int>("width") ?: 0
                        val height = call.argument<Int>("height") ?: 0
                        val anchor = call.argument<String>("anchorPosition") ?: "topLeft"
                        if (bytes != null && bytes.isNotEmpty()) {
                            backgroundScope.launch {
                                streamService?.updateScoreboardOverlayBitmap(bytes, width, height, anchor)
                                runOnUiThread {
                                    result.success(true)
                                }
                            }
                        } else {
                            result.error("INVALID_ARGS", "Missing bitmap bytes", null)
                        }
                    }

                    "switchCamera" -> {
                        backgroundScope.launch {
                            streamService?.switchCamera()
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "updateOrientation" -> {
                        val isPortrait = call.argument<Boolean>("isPortrait") ?: false
                        backgroundScope.launch {
                            streamService?.updateOrientation(isPortrait)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "setOverlayVisibility" -> {
                        val visible = call.argument<Boolean>("visible") ?: true
                        backgroundScope.launch {
                            streamService?.setOverlayVisibility(visible)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "setOverlayScale" -> {
                        val scale = (call.argument<Number>("scale")?.toFloat() ?: 1.0f).coerceIn(0.5f, 2.0f)
                        backgroundScope.launch {
                            streamService?.setOverlayScale(scale)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "setAudioMuted" -> {
                        val muted = call.argument<Boolean>("muted") ?: false
                        backgroundScope.launch {
                            streamService?.setAudioMuted(muted)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "setZoom" -> {
                        val zoom = (call.argument<Number>("zoom")?.toFloat() ?: 1.0f).coerceIn(0.4f, 10.0f)
                        backgroundScope.launch {
                            streamService?.setZoom(zoom)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "getZoomRange" -> {
                        val range = streamService?.getZoomRange()
                        if (range != null) {
                            result.success(
                                mapOf(
                                    "min" to range.first.toDouble(),
                                    "max" to range.second.toDouble()
                                )
                            )
                        } else {
                            result.success(null)
                        }
                    }

                    "getCameraZoomCapabilities" -> {
                        backgroundScope.launch {
                            val caps = queryCameraZoomCapabilities()
                            runOnUiThread { result.success(caps) }
                        }
                    }

                    "switchCameraById" -> {
                        val cameraId = call.argument<String>("cameraId")
                        if (cameraId != null && cameraId.isNotEmpty()) {
                            backgroundScope.launch {
                                streamService?.switchCameraById(cameraId)
                                runOnUiThread { result.success(true) }
                            }
                        } else {
                            result.success(false)
                        }
                    }

                    "setTorch" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        backgroundScope.launch {
                            streamService?.setTorch(enabled)
                            runOnUiThread {
                                result.success(true)
                            }
                        }
                    }

                    "setVideoStabilization" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: true
                        backgroundScope.launch {
                            streamService?.setVideoStabilization(enabled)
                            runOnUiThread { result.success(true) }
                        }
                    }

                    "setExposureCompensation" -> {
                        val steps = call.argument<Int>("steps") ?: 0
                        backgroundScope.launch {
                            streamService?.setExposureCompensation(steps)
                            runOnUiThread { result.success(true) }
                        }
                    }

                    "setExposureLock" -> {
                        val locked = call.argument<Boolean>("locked") ?: false
                        backgroundScope.launch {
                            streamService?.setExposureLock(locked)
                            runOnUiThread { result.success(true) }
                        }
                    }

                    "setFocusLock" -> {
                        val locked = call.argument<Boolean>("locked") ?: false
                        backgroundScope.launch {
                            streamService?.setFocusLock(locked)
                            runOnUiThread { result.success(true) }
                        }
                    }

                    "applyNativeCameraSettings" -> {
                        val stabilizationEnabled = call.argument<Boolean>("stabilizationEnabled")
                        val exposureSteps = call.argument<Int>("exposureSteps")
                        val exposureLocked = call.argument<Boolean>("exposureLocked")
                        val focusLocked = call.argument<Boolean>("focusLocked")
                        val zoom = call.argument<Number>("zoom")?.toFloat()
                        backgroundScope.launch {
                            streamService?.applyNativeCameraSettings(
                                stabilizationEnabled = stabilizationEnabled,
                                exposureSteps = exposureSteps,
                                exposureLocked = exposureLocked,
                                focusLocked = focusLocked,
                                zoom = zoom
                            )
                            runOnUiThread { result.success(true) }
                        }
                    }

                    "getNativeCameraCapabilities" -> {
                        backgroundScope.launch {
                            val caps = queryNativeCameraCapabilities()
                            runOnUiThread { result.success(caps) }
                        }
                    }

                    "capturePreviewJpeg" -> {
                        val quality = call.argument<Int>("quality") ?: 55
                        val maxWidth = call.argument<Int>("maxWidth") ?: 854
                        val service = streamService
                        if (service == null) {
                            result.success(null)
                        } else {
                            service.capturePreviewJpeg(quality, maxWidth) { bytes ->
                                runOnUiThread {
                                    result.success(bytes)
                                }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, POWER_GUARD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startKeepAlive" -> {
                        val withCameraMic = call.argument<Boolean>("withCameraMic") ?: false
                        val title = call.argument<String>("title") ?: "VolleyLive — Transmisja aktywna"
                        val subtitle = call.argument<String>("subtitle")
                            ?: "Utrzymywanie ciągłości transmisji i sterowania P2P"
                        requestNotificationPermissionIfNeeded()
                        updateKeepAliveState(
                            flutterActive = true,
                            flutterWithCameraMic = withCameraMic,
                            title = title,
                            subtitle = subtitle
                        )
                        result.success(true)
                    }

                    "stopKeepAlive" -> {
                        updateKeepAliveState(flutterActive = false, flutterWithCameraMic = false)
                        result.success(true)
                    }

                    "isIgnoringBatteryOptimizations" -> {
                        result.success(SystemPowerHelper.isIgnoringBatteryOptimizations(applicationContext))
                    }

                    "openBatteryOptimizationSettings" -> {
                        result.success(SystemPowerHelper.openBatteryOptimizationSettings(this))
                    }

                    "getDeviceHealth" -> {
                        result.success(SystemPowerHelper.getDeviceHealth(applicationContext))
                    }

                    "setScreenDimmed" -> {
                        val dimmed = call.argument<Boolean>("dimmed") ?: false
                        SystemPowerHelper.setScreenDimmed(this, dimmed)
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_STORAGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveVideoToMediaStore" -> {
                        val sourcePath = call.argument<String>("sourcePath") ?: ""
                        val relativePath = call.argument<String>("relativePath") ?: "Movies/CameraMobile4Sport/mecze"
                        val displayName = call.argument<String>("displayName") ?: File(sourcePath).name
                        val deleteSource = call.argument<Boolean>("deleteSource") ?: true
                        if (sourcePath.isEmpty() || !File(sourcePath).exists()) {
                            result.error("SOURCE_MISSING", "Source video file does not exist: $sourcePath", null)
                            return@setMethodCallHandler
                        }
                        backgroundScope.launch {
                            try {
                                val saved = saveVideoToPublicMediaStore(
                                    sourceFile = File(sourcePath),
                                    relativePath = relativePath,
                                    displayName = displayName,
                                    deleteSource = deleteSource
                                )
                                runOnUiThread { result.success(saved) }
                            } catch (e: Exception) {
                                android.util.Log.e("MainActivity", "saveVideoToMediaStore failed: ${e.message}", e)
                                runOnUiThread { result.error("MEDIA_STORE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "moveMediaStoreVideo" -> {
                        val uriStr = call.argument<String>("uri") ?: ""
                        val targetRelativePath = call.argument<String>("targetRelativePath") ?: "Movies/CameraMobile4Sport/mecze"
                        val displayName = call.argument<String>("displayName") ?: ""
                        if (uriStr.isEmpty()) {
                            result.error("INVALID_ARGS", "Missing uri", null)
                            return@setMethodCallHandler
                        }
                        backgroundScope.launch {
                            try {
                                val moved = movePublicMediaStoreVideo(uriStr, targetRelativePath, displayName)
                                runOnUiThread { result.success(moved) }
                            } catch (e: Exception) {
                                android.util.Log.e("MainActivity", "moveMediaStoreVideo failed: ${e.message}", e)
                                runOnUiThread { result.error("MEDIA_STORE_MOVE_ERROR", e.message, null) }
                            }
                        }
                    }

                    "deleteMediaStoreUri" -> {
                        val uriStr = call.argument<String>("uri") ?: ""
                        if (uriStr.isEmpty()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        backgroundScope.launch {
                            try {
                                val deleted = contentResolver.delete(Uri.parse(uriStr), null, null) > 0
                                runOnUiThread { result.success(deleted) }
                            } catch (e: Exception) {
                                runOnUiThread { result.success(false) }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun requestRecordAudioPermissionIfNeeded() {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            try {
                requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), RECORD_AUDIO_PERMISSION_REQ_CODE)
            } catch (_: Exception) {}
        }
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                try {
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION_REQ_CODE)
                } catch (_: Exception) {}
            }
        }
    }

    @Synchronized
    private fun updateKeepAliveState(
        nativeActive: Boolean? = null,
        flutterActive: Boolean? = null,
        flutterWithCameraMic: Boolean? = null,
        title: String? = null,
        subtitle: String? = null
    ) {
        if (nativeActive != null) {
            nativeMediaKeepAlive = nativeActive
        }
        if (flutterActive != null) {
            flutterKeepAlive = flutterActive
        }
        if (flutterWithCameraMic != null) {
            flutterKeepAliveWithCameraMic = flutterWithCameraMic
        }
        if (!title.isNullOrBlank()) {
            lastKeepAliveTitle = title
        }
        if (!subtitle.isNullOrBlank()) {
            lastKeepAliveSubtitle = subtitle
        }

        val shouldRun = nativeMediaKeepAlive || flutterKeepAlive
        if (shouldRun) {
            val withCameraMic = nativeMediaKeepAlive || flutterKeepAliveWithCameraMic
            BroadcastKeepAliveService.start(
                context = applicationContext,
                withCameraMic = withCameraMic,
                title = lastKeepAliveTitle,
                subtitle = lastKeepAliveSubtitle
            )
        } else {
            BroadcastKeepAliveService.stop(applicationContext)
        }
    }

    private fun compressNv21ToJpegWithRotation(
        nv21: ByteArray,
        width: Int,
        height: Int,
        quality: Int,
        rotationDegrees: Int,
        mirrorHorizontal: Boolean = false
    ): ByteArray {
        val rot = ((rotationDegrees % 360) + 360) % 360
        val finalNv21: ByteArray
        val finalW: Int
        val finalH: Int

        if (rot == 0 && !mirrorHorizontal) {
            finalNv21 = nv21
            finalW = width
            finalH = height
        } else {
            val swapDims = rot == 90 || rot == 270
            finalW = if (swapDims) height else width
            finalH = if (swapDims) width else height
            val dst = ByteArray(finalW * finalH * 3 / 2)

            // Y plane rotation + optional horizontal mirror
            for (y in 0 until height) {
                val srcRow = y * width
                for (x in 0 until width) {
                    var dstX: Int
                    val dstY: Int
                    when (rot) {
                        90 -> {
                            dstX = height - 1 - y
                            dstY = x
                        }
                        180 -> {
                            dstX = width - 1 - x
                            dstY = height - 1 - y
                        }
                        270 -> {
                            dstX = y
                            dstY = width - 1 - x
                        }
                        else -> {
                            dstX = x
                            dstY = y
                        }
                    }
                    if (mirrorHorizontal) {
                        dstX = finalW - 1 - dstX
                    }
                    val srcIdx = srcRow + x
                    val dstIdx = dstY * finalW + dstX
                    if (srcIdx < nv21.size && dstIdx in dst.indices) {
                        dst[dstIdx] = nv21[srcIdx]
                    }
                }
            }

            // Interleaved VU plane rotation + optional horizontal mirror
            val srcUvBase = width * height
            val dstUvBase = finalW * finalH
            val srcUvW = width / 2
            val srcUvH = height / 2
            val dstUvW = finalW / 2
            for (cy in 0 until srcUvH) {
                val srcRow = srcUvBase + cy * width
                for (cx in 0 until srcUvW) {
                    var dstCx: Int
                    val dstCy: Int
                    when (rot) {
                        90 -> {
                            dstCx = srcUvH - 1 - cy
                            dstCy = cx
                        }
                        180 -> {
                            dstCx = srcUvW - 1 - cx
                            dstCy = srcUvH - 1 - cy
                        }
                        270 -> {
                            dstCx = cy
                            dstCy = srcUvW - 1 - cx
                        }
                        else -> {
                            dstCx = cx
                            dstCy = cy
                        }
                    }
                    if (mirrorHorizontal) {
                        dstCx = dstUvW - 1 - dstCx
                    }
                    val srcIdx = srcRow + cx * 2
                    val dstIdx = dstUvBase + dstCy * finalW + dstCx * 2
                    if (srcIdx + 1 < nv21.size && dstIdx + 1 < dst.size) {
                        dst[dstIdx] = nv21[srcIdx]
                        dst[dstIdx + 1] = nv21[srcIdx + 1]
                    }
                }
            }

            finalNv21 = dst
        }

        val yuvImage = YuvImage(finalNv21, ImageFormat.NV21, finalW, finalH, null)
        val out = ByteArrayOutputStream()
        yuvImage.compressToJpeg(Rect(0, 0, finalW, finalH), quality, out)
        return out.toByteArray()
    }

    private fun updateScoreboardFromMap(map: Map<String, Any>) {
        val toast = (map["toastMessage"] as? String) ?: (map["eventTag"] as? String) ?: ""
        val colorA = (map["colorA"] as? Number)?.toInt() ?: 0xFF00B4D8.toInt()
        val colorB = (map["colorB"] as? Number)?.toInt() ?: 0xFFEF4444.toInt()
        val teamAShort = (map["teamAShort"] as? String) ?: ""
        val teamBShort = (map["teamBShort"] as? String) ?: ""
        val useShortNames = (map["useShortNames"] as? Boolean) ?: false
        val style = (map["style"] as? String) ?: (map["scoreboardStyle"] as? String) ?: "tvProBroadcast"
        val data = VolleyballScoreboardData(
            teamA = (map["teamA"] as? String) ?: (map["teamAName"] as? String) ?: "TEAM A",
            teamB = (map["teamB"] as? String) ?: (map["teamBName"] as? String) ?: "TEAM B",
            scoreA = (map["scoreA"] as? Number)?.toInt() ?: 0,
            scoreB = (map["scoreB"] as? Number)?.toInt() ?: 0,
            currentSet = (map["currentSet"] as? Number)?.toInt() ?: 1,
            setsA = (map["setsA"] as? Number)?.toInt() ?: 0,
            setsB = (map["setsB"] as? Number)?.toInt() ?: 0,
            servingTeam = map["servingTeam"] as? String ?: "NONE",
            eventTag = map["eventTag"] as? String ?: "",
            toastMessage = toast,
            anchorPosition = (map["anchorPosition"] as? String) ?: "topLeft",
            matchClock = (map["matchClock"] as? String) ?: "",
            showMatchClock = (map["showMatchClock"] as? Boolean) ?: false,
            colorA = colorA,
            colorB = colorB,
            teamAShort = teamAShort,
            teamBShort = teamBShort,
            useShortNames = useShortNames,
            style = style
        )
        streamService?.updateScoreboard(data)
    }

    private fun queryNativeCameraCapabilities(): Map<String, Any?> {
        val base = queryCameraZoomCapabilities().toMutableMap()
        var supportsVideoStabilization = false
        var supportsOpticalStabilization = false
        var minExposureOffset = -2.0
        var maxExposureOffset = 2.0
        var exposureStep = 0.1
        var supports1080p60 = false
        var supports4k30 = false
        var supports4k60 = false

        try {
            val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            for (id in manager.cameraIdList) {
                val chars = manager.getCameraCharacteristics(id)
                val facing = chars.get(CameraCharacteristics.LENS_FACING)
                if (facing != CameraCharacteristics.LENS_FACING_BACK) continue

                val eisModes = chars.get(CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES)
                if (eisModes != null && eisModes.any { it != android.hardware.camera2.CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_OFF }) {
                    supportsVideoStabilization = true
                }
                val oisModes = chars.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION)
                if (oisModes != null && oisModes.any { it != android.hardware.camera2.CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF }) {
                    supportsOpticalStabilization = true
                }

                val aeRange = chars.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
                val aeStep = chars.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)
                if (aeRange != null && aeStep != null) {
                    val stepVal = aeStep.toDouble().let { if (it > 0.0) it else 0.1 }
                    exposureStep = stepVal
                    minExposureOffset = aeRange.lower * stepVal
                    maxExposureOffset = aeRange.upper * stepVal
                }

                val streamMap = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                if (streamMap != null) {
                    val sizes = streamMap.getOutputSizes(android.media.MediaRecorder::class.java)
                    if (sizes != null) {
                        for (sz in sizes) {
                            val minDurationNs = streamMap.getOutputMinFrameDuration(
                                android.media.MediaRecorder::class.java,
                                sz
                            )
                            val maxFps = if (minDurationNs > 0L) (1_000_000_000.0 / minDurationNs) else 30.0
                            if (sz.width >= 1920 && sz.height >= 1080 && maxFps >= 55.0) {
                                supports1080p60 = true
                            }
                            if (sz.width >= 3840 && sz.height >= 2160) {
                                supports4k30 = true
                                if (maxFps >= 55.0) {
                                    supports4k60 = true
                                }
                            }
                        }
                    }
                }
                break
            }
        } catch (_: Exception) {}

        base["supportsVideoStabilization"] = supportsVideoStabilization
        base["supportsOpticalStabilization"] = supportsOpticalStabilization
        base["minExposureOffset"] = minExposureOffset
        base["maxExposureOffset"] = maxExposureOffset
        base["exposureStep"] = exposureStep
        base["supports1080p60"] = supports1080p60
        base["supports4k30"] = supports4k30
        base["supports4k60"] = supports4k60
        return base
    }

    private fun queryCameraZoomCapabilities(): Map<String, Any?> {
        var minZoom = 1.0
        var maxZoom = 8.0
        var hasUltraWide = false
        var ultraWideCameraId: String? = null
        var standardCameraId: String? = null

        try {
            val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            for (id in manager.cameraIdList) {
                val chars = manager.getCameraCharacteristics(id)
                val facing = chars.get(CameraCharacteristics.LENS_FACING)
                if (facing != CameraCharacteristics.LENS_FACING_BACK) continue

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val range = chars.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE)
                    if (range != null) {
                        minZoom = range.lower.toDouble()
                        maxZoom = range.upper.toDouble()
                        if (range.lower < 1.0f) {
                            hasUltraWide = true
                        }
                    }
                }
                if (maxZoom <= 1.0) {
                    val digitalMax = chars.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM)
                    if (digitalMax != null && digitalMax > 1.0f) {
                        maxZoom = digitalMax.toDouble()
                    }
                }
                break
            }
        } catch (_: Exception) {
        }

        return mapOf(
            "minZoom" to minZoom,
            "maxZoom" to maxZoom,
            "hasUltraWide" to hasUltraWide,
            "ultraWideCameraId" to ultraWideCameraId,
            "standardCameraId" to standardCameraId
        )
    }

    private fun normalizeMediaRelativePath(raw: String): String {
        var clean = raw.trim().replace('\\', '/')
        while (clean.startsWith("/")) clean = clean.substring(1)
        while (clean.endsWith("/")) clean = clean.substring(0, clean.length - 1)
        if (clean.isEmpty()) return "Movies/CameraMobile4Sport/mecze"
        if (!clean.startsWith("Movies/") && !clean.startsWith("DCIM/")) {
            clean = "Movies/$clean"
        }
        return clean
    }

    private fun saveVideoToPublicMediaStore(
        sourceFile: File,
        relativePath: String,
        displayName: String,
        deleteSource: Boolean
    ): Map<String, Any?> {
        val cleanRelPath = normalizeMediaRelativePath(relativePath)
        val safeName = if (displayName.endsWith(".mp4", ignoreCase = true)) displayName else "$displayName.mp4"
        val fileSize = sourceFile.length()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                put(MediaStore.Video.Media.RELATIVE_PATH, cleanRelPath)
                put(MediaStore.Video.Media.IS_PENDING, 1)
            }
            val collection = MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
            val itemUri = contentResolver.insert(collection, values)
                ?: throw IllegalStateException("MediaStore.insert zwrócił null dla $cleanRelPath/$safeName")

            try {
                contentResolver.openOutputStream(itemUri)?.use { outStream ->
                    FileInputStream(sourceFile).use { inStream ->
                        inStream.copyTo(outStream, bufferSize = 64 * 1024)
                    }
                    outStream.flush()
                } ?: throw IllegalStateException("Nie udało się otworzyć strumienia zapisu MediaStore")

                val publishValues = ContentValues().apply {
                    put(MediaStore.Video.Media.IS_PENDING, 0)
                }
                contentResolver.update(itemUri, publishValues, null, null)
            } catch (e: Exception) {
                try {
                    contentResolver.delete(itemUri, null, null)
                } catch (_: Exception) {}
                throw e
            }

            var resolvedPath = "/storage/emulated/0/$cleanRelPath/$safeName"
            try {
                contentResolver.query(
                    itemUri,
                    arrayOf(MediaStore.Video.Media.DATA),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(MediaStore.Video.Media.DATA)
                        if (idx >= 0) {
                            val dataPath = cursor.getString(idx)
                            if (!dataPath.isNullOrBlank()) {
                                resolvedPath = dataPath
                            }
                        }
                    }
                }
            } catch (_: Exception) {}

            if (deleteSource) {
                try {
                    sourceFile.delete()
                } catch (_: Exception) {}
            }

            return mapOf(
                "uri" to itemUri.toString(),
                "filePath" to resolvedPath,
                "relativePath" to "$cleanRelPath/$safeName",
                "fileSizeBytes" to fileSize
            )
        } else {
            val moviesRoot = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES)
            val subPart = if (cleanRelPath.startsWith("Movies/")) {
                cleanRelPath.removePrefix("Movies/")
            } else {
                cleanRelPath
            }
            val targetDir = if (subPart.isNotEmpty()) File(moviesRoot, subPart) else moviesRoot
            if (!targetDir.exists()) {
                targetDir.mkdirs()
            }
            val destFile = File(targetDir, safeName)
            sourceFile.copyTo(destFile, overwrite = true)
            if (deleteSource) {
                try {
                    sourceFile.delete()
                } catch (_: Exception) {}
            }
            MediaScannerConnection.scanFile(
                applicationContext,
                arrayOf(destFile.absolutePath),
                arrayOf("video/mp4"),
                null
            )
            return mapOf(
                "uri" to Uri.fromFile(destFile).toString(),
                "filePath" to destFile.absolutePath,
                "relativePath" to "$cleanRelPath/$safeName",
                "fileSizeBytes" to destFile.length()
            )
        }
    }

    private fun movePublicMediaStoreVideo(
        uriStr: String,
        targetRelativePath: String,
        displayName: String
    ): Map<String, Any?> {
        val cleanRelPath = normalizeMediaRelativePath(targetRelativePath)
        val uri = Uri.parse(uriStr)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && uri.scheme == "content") {
            val updateValues = ContentValues().apply {
                put(MediaStore.Video.Media.RELATIVE_PATH, cleanRelPath)
                if (displayName.isNotEmpty()) {
                    put(MediaStore.Video.Media.DISPLAY_NAME, displayName)
                }
            }
            val updated = contentResolver.update(uri, updateValues, null, null)
            if (updated <= 0) {
                throw IllegalStateException("Nie udało się przenieść pliku w MediaStore do $cleanRelPath")
            }
            var resolvedPath = "/storage/emulated/0/$cleanRelPath/$displayName"
            try {
                contentResolver.query(uri, arrayOf(MediaStore.Video.Media.DATA), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val idx = c.getColumnIndex(MediaStore.Video.Media.DATA)
                        if (idx >= 0) {
                            val p = c.getString(idx)
                            if (!p.isNullOrBlank()) resolvedPath = p
                        }
                    }
                }
            } catch (_: Exception) {}
            return mapOf(
                "uri" to uriStr,
                "filePath" to resolvedPath,
                "relativePath" to "$cleanRelPath/$displayName"
            )
        } else {
            val srcFile = File(uri.path ?: "")
            if (!srcFile.exists()) {
                throw IllegalStateException("Plik źródłowy nie istnieje: $uriStr")
            }
            return saveVideoToPublicMediaStore(
                sourceFile = srcFile,
                relativePath = cleanRelPath,
                displayName = displayName.ifEmpty { srcFile.name },
                deleteSource = true
            )
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        SystemPowerHelper.setScreenDimmed(this, false)
        BroadcastKeepAliveService.stop(applicationContext)
        streamService?.release()
        try {
            previewTextureEntry?.release()
        } catch (_: Exception) {}
        previewTextureEntry = null
        backgroundScope.cancel()
    }
}
